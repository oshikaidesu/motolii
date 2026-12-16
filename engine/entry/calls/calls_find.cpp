// calls_find.cpp: the search over the items of a shelf, motolii_find. RapidFuzz
// matches words typed wrongly or in part. Japanese WordNet and SQLite's FTS5
// match Japanese words.
#include <sqlite3.h>

#include <algorithm>
#include <cctype>
#include <cstddef>
#include <cstdio>
#include <fstream>
#include <functional>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "entry/motolii.h"
#include "shelf/shelf_folders.h"
#include "third_party/rapidfuzz/rapidfuzz_amalgamated.hpp"

using namespace motolii;

namespace motolii {

namespace {

// Decodes UTF-8 into code points and lower-cases the ASCII letters, as
// RapidFuzz's utils.default_process does. A continuation byte of the form
// 10xxxxxx belongs to the character before it, as canvas_renderables.h splits a
// text.
std::u32string find_letters(const std::string& s) {
  std::u32string out;
  for (size_t i = 0; i < s.size();) {
    const unsigned char b = (unsigned char)s[i];
    const int more = b >= 0xF0 ? 3 : b >= 0xE0 ? 2 : b >= 0xC0 ? 1 : 0;
    char32_t c = more ? b & (0x3F >> more) : b;
    for (int k = 1; k <= more && i + k < s.size(); ++k)
      c = (c << 6) | ((unsigned char)s[i + k] & 0x3F);
    out += c < 128 ? (char32_t)std::tolower((int)c) : c;
    i += 1 + more;
  }
  return out;
}
// Encodes code points as UTF-8.
std::string find_utf8(const std::u32string& s) {
  std::string out;
  for (const char32_t c : s) {
    if (c < 0x80)
      out += (char)c;
    else if (c < 0x800)
      out += (char)(0xC0 | (c >> 6)), out += (char)(0x80 | (c & 0x3F));
    else if (c < 0x10000)
      out += (char)(0xE0 | (c >> 12)), out += (char)(0x80 | ((c >> 6) & 0x3F)),
          out += (char)(0x80 | (c & 0x3F));
    else
      out += (char)(0xF0 | (c >> 18)), out += (char)(0x80 | ((c >> 12) & 0x3F)),
          out += (char)(0x80 | ((c >> 6) & 0x3F)),
          out += (char)(0x80 | (c & 0x3F));
  }
  return out;
}
// Translates the Japanese words of a query into English words. The dictionary
// is Japanese WordNet from NICT, in third_party/wordnet_ja/ja_en.tsv, cut from
// its wnjpn.db as its SOURCE.txt describes. The ja_en.tsv files in the words
// folders of the shelves add to it, see doc_folders.
// Katakana is turned into hiragana; the two Unicode blocks are 0x60 apart. At
// each position the longest dictionary word is taken, as a dictionary's longest
// match. A kana alone, such as a particle, is not a word. Letters of other
// scripts are not looked up, because an English word typed is for RapidFuzz.
// Returns one list of English words for each Japanese word found. The result is
// empty if the query is not Japanese or no word of it is known.
std::vector<std::vector<std::string>> find_english(const std::string& query) {
  struct Dict {
    std::unordered_map<std::string, std::string> words;
    size_t longest = 0;
  };
  // Reload dictionary whenever shelves/words folders change (`files_changed`).
  static std::mutex dictMutex;
  static int dictSeen = -1;
  static Dict dict;
  std::lock_guard<std::mutex> dictLock(dictMutex);
  if (doc_folder_moved(dictSeen)) {
    Dict fresh;
    for (const auto& dir : doc_folders("words")) {
      std::ifstream in(dir / "ja_en.tsv");
      for (std::string line; std::getline(in, line);)
        if (const size_t tab = line.find('\t'); tab != std::string::npos) {
          const std::string ja = line.substr(0, tab);
          std::string& en = fresh.words[ja];
          en += (en.empty() ? "" : ",") + line.substr(tab + 1);
          fresh.longest = std::max(fresh.longest, find_letters(ja).size());
        }
    }
    dict = std::move(fresh);
  }
  const auto& words = dict.words;
  const size_t longest = dict.longest;
  std::u32string q = find_letters(query);
  for (char32_t& c : q)
    if (c >= 0x30A1 && c <= 0x30F6) c -= 0x60;
  std::vector<std::vector<std::string>> said;
  // Kana, kanji and their marks.
  const auto japanese = [](char32_t c) { return c >= 0x3000 && c <= 0x9FFF; };
  const auto latin = [](char32_t c) {
    return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' ||
           c == '-';
  };
  bool anyJapanese = false;
  std::vector<std::string> asciiTokens;
  for (size_t i = 0; i < q.size();) {
    size_t took = 0;
    if (latin(q[i])) {
      size_t j = i;
      while (j < q.size() && latin(q[j])) ++j;
      asciiTokens.push_back(find_utf8(q.substr(i, j - i)));
      i = j;
      continue;
    }
    for (size_t n = std::min(longest, q.size() - i);
         n >= 1 && !took && japanese(q[i]); --n) {
      // A kana alone is a particle, not a word.
      if (n == 1 && q[i] >= 0x3041 && q[i] <= 0x3096) break;
      if (!std::all_of(q.begin() + (long)i, q.begin() + (long)(i + n),
                       japanese))
        continue;
      if (const auto w = words.find(find_utf8(q.substr(i, n)));
          w != words.end()) {
        std::vector<std::string> one;
        std::istringstream each(w->second);
        for (std::string e; std::getline(each, e, ',');)
          if (!e.empty()) one.push_back(e);
        if (!one.empty()) {
          said.push_back(std::move(one));
          anyJapanese = true;
        }
        took = n;
      }
    }
    i += took ? took : 1;
  }
  // In mixed Japanese + ASCII queries (e.g. "光 glow"), carry ASCII words into
  // the FTS5 clauses so they narrow the Japanese synonyms instead of being lost.
  if (anyJapanese) {
    for (const std::string& tok : asciiTokens) said.push_back({tok});
  }
  return said;
}

}  // namespace

}  // namespace motolii

// Searches the items of a shelf for the query and returns the best matches
// nearest first, one per line as "id\tscore\n". `items` has one item per line
// as "id\tname and label\twhat it does". At most `limit` results are returned,
// or 5 when `limit` is 0. Nothing of the project is read.
// A query with Japanese words is translated by find_english and searched as a
// search engine searches a query widened by synonyms. The English words of each
// Japanese word are joined by OR, and the words are joined by AND. If that
// finds nothing, the words are joined by OR instead. The search is SQLite's
// FTS5 with the porter tokenizer, so "melt" finds "melts", ranked by bm25. An
// English word that is in many items, such as mix or level, therefore weighs
// less than one that is in few, such as melt or afterimage.
// Any other query goes to RapidFuzz, MIT license, in third_party/rapidfuzz,
// used as its process.extract does, without a score cutoff. The name is scored
// with WRatio, which is extract's default scorer. What the item does is a
// longer text, so it is scored with partial_ratio, which RapidFuzz provides for
// finding a short string in a long one; WRatio would count a text 8 times as
// long at 0.6 of its score. The higher of the two scores is used.
const char* motolii_find(Motolii*, const char* query, const char* items,
                         int limit) {
  static thread_local std::string said;
  said.clear();
  if (!query || !items) return said.c_str();
  try {
    const size_t most = limit > 0 ? (size_t)limit : 5;
  if (const std::vector<std::vector<std::string>> english = find_english(query);
      !english.empty()) {
    struct MemDb {
      sqlite3* db = nullptr;
      ~MemDb() {
        if (db) sqlite3_close(db);
      }
    };
    static thread_local MemDb mem;
    static thread_local size_t built = 0;
    const size_t these = std::hash<std::string>{}(items);
    if (!mem.db) sqlite3_open(":memory:", &mem.db);
    sqlite3* db = mem.db;
    if (!db) return said.c_str();
    // Index the items once while they stay the same.
    if (built != these) {
      sqlite3_exec(
          db,
          "drop table if exists t; create virtual table t using fts5(id "
          "unindexed, name, about, tokenize='porter unicode61'); begin",
          nullptr, nullptr, nullptr);
      sqlite3_stmt* put = nullptr;
      sqlite3_prepare_v2(db, "insert into t values(?, ?, ?)", -1, &put,
                         nullptr);
      std::istringstream lines(items);
      for (std::string line; std::getline(lines, line);) {
        const size_t a = line.find('\t'),
                     b = a == std::string::npos ? a : line.find('\t', a + 1);
        if (a == std::string::npos) continue;
        sqlite3_bind_text(put, 1, line.substr(0, a).c_str(), -1,
                          SQLITE_TRANSIENT);
        sqlite3_bind_text(
            put, 2,
            line.substr(a + 1,
                        b == std::string::npos ? std::string::npos : b - a - 1)
                .c_str(),
            -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(
            put, 3, b == std::string::npos ? "" : line.substr(b + 1).c_str(),
            -1, SQLITE_TRANSIENT);
        sqlite3_step(put), sqlite3_reset(put);
      }
      sqlite3_finalize(put);
      sqlite3_exec(db, "commit", nullptr, nullptr, nullptr);
      built = these;
    }
    // One entry for each Japanese word of the query: its English words joined
    // by OR.
    std::vector<std::string> each;
    for (const auto& one : english) {
      std::string any;
      for (std::string w : one) {
        // Double a quote inside a word, as FTS5 reads a quoted string.
        for (size_t at = 0; (at = w.find('"', at)) != std::string::npos;
             at += 2)
          w.insert(at, "\"");
        any += (any.empty() ? "\"" : " OR \"") + w + "\"";
      }
      each.push_back("(" + any + ")");
    }
    // Try to match every word first, then any word.
    for (const char* join : {" AND ", " OR "}) {
      std::string match;
      for (const std::string& e : each)
        match += (match.empty() ? "" : join) + e;
      sqlite3_stmt* ask = nullptr;
      if (sqlite3_prepare_v2(db,
                             "select id, -bm25(t) from t where t match ? order "
                             "by bm25(t) limit ?",
                             -1, &ask, nullptr) == SQLITE_OK) {
        sqlite3_bind_text(ask, 1, match.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(ask, 2, (int)most);
        char score[32];
        while (sqlite3_step(ask) == SQLITE_ROW)
          std::snprintf(score, sizeof score, "\t%.2f\n",
                        sqlite3_column_double(ask, 1)),
              said +=
              std::string((const char*)sqlite3_column_text(ask, 0)) + score;
      }
      sqlite3_finalize(ask);
      if (!said.empty()) return said.c_str();
    }
  }
  const std::u32string q = find_letters(query);
  const rapidfuzz::fuzz::CachedWRatio<char32_t> name(q);
  const rapidfuzz::fuzz::CachedPartialRatio<char32_t> does(q);
  std::vector<std::pair<double, std::string>> found;
  std::istringstream lines(items);
  for (std::string line; std::getline(lines, line);) {
    const size_t a = line.find('\t'),
                 b = a == std::string::npos ? a : line.find('\t', a + 1);
    if (a == std::string::npos) continue;
    const std::u32string about =
        b == std::string::npos ? U"" : find_letters(line.substr(b + 1));
    found.push_back(
        {std::max(name.similarity(find_letters(line.substr(
                      a + 1,
                      b == std::string::npos ? std::string::npos : b - a - 1))),
                  about.empty() ? 0.0 : does.similarity(about)),
         line.substr(0, a)});
  }
  std::stable_sort(
      found.begin(), found.end(),
      [](const auto& a, const auto& b) { return a.first > b.first; });
  found.resize(std::min(found.size(), most));
  char score[32];
  for (const auto& [at, id] : found)
    std::snprintf(score, sizeof score, "\t%.1f\n", at), said += id + score;
  return said.c_str();
  } catch (...) {
    said.clear();
    return said.c_str();
  }
}

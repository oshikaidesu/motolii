#include "community/after_effects/lottie_slots.h"

#include <algorithm>
#include <cmath>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "base/file_read.h"
#include "base/json.h"
#include "community/quickjs/script.h"

namespace motolii {

std::vector<ScriptParameter> lottie_parameters(const std::string& file) {
  std::vector<ScriptParameter> parameters;
  const std::string text = read_text(file);
  rapidjson::Document doc;
  if (doc.Parse(text.c_str()).HasParseError() || !doc.IsObject() ||
      !doc.HasMember("slots") || !doc["slots"].IsObject())
    return parameters;
  for (auto& slot : doc["slots"].GetObject()) {
    if (!slot.value.IsObject() || !slot.value.HasMember("p") ||
        !slot.value["p"].IsObject() || !slot.value["p"].HasMember("k"))
      continue;
    const rapidjson::Value* k = &slot.value["p"]["k"];
    const bool moves = slot.value["p"].HasMember("a") &&
                       slot.value["p"]["a"].IsNumber() &&
                       slot.value["p"]["a"].GetInt() == 1;
    // An animated slot has keyframes in the file; use the value of the first
    // keyframe.
    if (moves && k->IsArray() && !k->Empty() && (*k)[0].IsObject() &&
        (*k)[0].HasMember("s"))
      k = &(*k)[0]["s"];
    const std::string sid = slot.name.GetString();
    // Text document slot: p.k is [{"t":0,"s":{"t":"Hello",...}}] or {"t":"Hello",...}.
    const rapidjson::Value* textDoc = nullptr;
    if (k->IsObject() && k->HasMember("t") && (*k)["t"].IsString()) {
      textDoc = k;
    } else if (k->IsArray() && !k->Empty() && (*k)[0].IsObject() &&
               (*k)[0].HasMember("s") && (*k)[0]["s"].IsObject() &&
               (*k)[0]["s"].HasMember("t") && (*k)[0]["s"]["t"].IsString()) {
      textDoc = &(*k)[0]["s"];
    }
    if (textDoc) {
      rapidjson::StringBuffer tb;
      rapidjson::Writer<rapidjson::StringBuffer> tw(tb);
      textDoc->Accept(tw);
      ScriptParameter one;
      one.kind = "text";
      one.name = sid;
      one.label = sid;
      one.words = "lottie_text " + sid + "\n" + std::string(tb.GetString());
      parameters.push_back(std::move(one));
      continue;
    }
    std::vector<double> v;
    if (k->IsNumber())
      v.push_back(k->GetDouble());
    else if (k->IsArray())
      for (auto& n : k->GetArray())
        if (n.IsNumber()) v.push_back(n.GetDouble());
    if (v.empty() || v.size() > 4) continue;
    static const char *const xy[] = {"x", "y"}, *const rgba[] = {"r", "g", "b",
                                                                 "a"};
    // A multi-component slot (position xy, colour rgb/rgba) folds the sliders
    // under the slot's own name so they stay together on the card.
    const bool folded = v.size() >= 2;
    const bool looksLikeColor =
        v.size() >= 3 &&
        std::all_of(v.begin(), v.end(),
                    [](double c) { return c >= 0.0 && c <= 1.0; });
    static const char* const xyz[] = {"x", "y", "z", "w"};
    for (size_t i = 0; i < v.size(); ++i) {
      ScriptParameter one;
      one.kind = "track";
      const char* comp = v.size() == 2    ? xy[i]
                         : looksLikeColor ? rgba[i]
                                          : xyz[i];
      one.name = v.size() == 1 ? sid : sid + "_" + comp;
      one.label = v.size() == 1 ? sid : comp;
      one.usual = v[i];
      if (looksLikeColor)
        one.low = 0, one.high = 1;
      else
        one.low = v[i] < 0 ? 4 * v[i] : 0,
        one.high = std::max(1.0, 4 * std::fabs(v[i]));
      one.step = 0.001;
      if (folded) one.group = sid;
      one.words = "lottie " + sid + " " + std::to_string(i) + " " +
                  std::to_string(v.size());
      parameters.push_back(one);
    }
  }
  return parameters;
}

std::string lottie_slots_json(const std::vector<ScriptParameter>& parameters,
                              const std::vector<double>& values,
                              const std::vector<std::string>& texts) {
  std::map<std::string, std::vector<double>> by;
  std::map<std::string, bool> touched;
  std::map<std::string, std::pair<std::string, std::string>> textSlots;
  for (size_t i = 0; i < parameters.size(); ++i) {
    if (parameters[i].kind == "text" &&
        parameters[i].words.rfind("lottie_text ", 0) == 0) {
      if (i < texts.size() && !texts[i].empty()) {
        const size_t nl = parameters[i].words.find('\n');
        const std::string sid =
            nl == std::string::npos
                ? parameters[i].words.substr(12)
                : parameters[i].words.substr(12, nl - 12);
        const std::string tmpl =
            nl == std::string::npos ? "{}" : parameters[i].words.substr(nl + 1);
        textSlots[sid] = {tmpl, texts[i]};
      }
      continue;
    }
    if (i >= values.size()) continue;
    std::istringstream w(parameters[i].words);
    std::string lottie, sid;
    if (w >> lottie >> sid && lottie == "lottie" &&
        values[i] != parameters[i].usual)
      touched[sid] = true;
  }
  for (size_t i = 0; i < parameters.size() && i < values.size(); ++i) {
    std::istringstream w(parameters[i].words);
    std::string lottie, sid;
    size_t at = 0, count = 0;
    if (!(w >> lottie >> sid >> at >> count) || lottie != "lottie" ||
        !touched.count(sid))
      continue;
    std::vector<double>& v = by[sid];
    v.resize(count, 0.0);
    if (at < count) v[at] = values[i];
  }
  if (by.empty() && textSlots.empty()) return std::string();
  rapidjson::StringBuffer out;
  rapidjson::Writer<rapidjson::StringBuffer> w(out);
  w.StartObject();
  for (const auto& [sid, v] : by) {
    w.Key(sid.c_str()), w.StartObject(), w.Key("p"), w.StartObject(),
        w.Key("a"), w.Int(0), w.Key("k");
    if (v.size() == 1)
      w.Double(v[0]);
    else {
      w.StartArray();
      for (double n : v) w.Double(n);
      w.EndArray();
    }
    w.EndObject(), w.EndObject();
  }
  for (const auto& [sid, pair] : textSlots) {
    rapidjson::Document td;
    if (td.Parse(pair.first.c_str()).HasParseError() || !td.IsObject())
      td.SetObject();
    auto& alloc = td.GetAllocator();
    rapidjson::Value txt;
    txt.SetString(pair.second.c_str(), (rapidjson::SizeType)pair.second.size(),
                  alloc);
    if (td.HasMember("t"))
      td["t"] = txt;
    else
      td.AddMember("t", txt, alloc);
    w.Key(sid.c_str()), w.StartObject(), w.Key("p"), w.StartObject(),
        w.Key("k"), w.StartArray(), w.StartObject(), w.Key("t"), w.Int(0),
        w.Key("s");
    td.Accept(w);
    w.EndObject(), w.EndArray(), w.EndObject(), w.EndObject();
  }
  w.EndObject();
  return std::string(out.GetString());
}

}  // namespace motolii

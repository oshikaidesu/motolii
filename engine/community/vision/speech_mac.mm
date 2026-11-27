// Apple Speech.framework implementation of Motolii's speech transcription port.
#import <Foundation/Foundation.h>
#import <Speech/Speech.h>

#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <tuple>
#include <vector>

#include "community/vision/speech_run.h"

namespace motolii {

namespace {

struct CachedTranscript {
  bool ok = false;
  std::vector<SpeechWord> words;
  std::string why;
};

}  // namespace

bool speech_transcribe_file(const std::string& file, const std::string& locale,
                            std::vector<SpeechWord>& out, std::string& why) {
  out.clear();
  why.clear();
  if (file.empty()) {
    why = "empty audio file path";
    return false;
  }
  std::error_code ec;
  if (!std::filesystem::exists(file, ec)) {
    why = "audio file does not exist: " + file;
    return false;
  }
  const auto mtime =
      std::filesystem::last_write_time(file, ec).time_since_epoch().count();
  using CacheKey = std::tuple<std::string, std::string, long long>;
  static std::mutex lock;
  static std::map<CacheKey, CachedTranscript> cache;
  const CacheKey key{file, locale, (long long)mtime};
  {
    std::lock_guard<std::mutex> guard(lock);
    if (const auto it = cache.find(key); it != cache.end()) {
      out = it->second.words;
      why = it->second.why;
      return it->second.ok;
    }
  }

  CachedTranscript result;
  @autoreleasepool {
    SFSpeechRecognizerAuthorizationStatus auth =
        [SFSpeechRecognizer authorizationStatus];
    if (auth == SFSpeechRecognizerAuthorizationStatusNotDetermined) {
      dispatch_semaphore_t authSem = dispatch_semaphore_create(0);
      __block SFSpeechRecognizerAuthorizationStatus granted = auth;
      [SFSpeechRecognizer
          requestAuthorization:^(SFSpeechRecognizerAuthorizationStatus st) {
            granted = st;
            dispatch_semaphore_signal(authSem);
          }];
      // Avoid hanging headless/CLI runs when macOS cannot display a prompt.
      dispatch_semaphore_wait(
          authSem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
      auth = granted;
    }
    if (auth != SFSpeechRecognizerAuthorizationStatusAuthorized) {
      result.why = "Speech recognition permission not granted";
    } else {
      NSString* nsLocale =
          locale.empty() ? nil : [NSString stringWithUTF8String:locale.c_str()];
      SFSpeechRecognizer* rec =
          nsLocale
              ? [[SFSpeechRecognizer alloc]
                    initWithLocale:[NSLocale localeWithLocaleIdentifier:nsLocale]]
              : [[SFSpeechRecognizer alloc] init];
      if (!rec || !rec.isAvailable) {
        result.why = "SFSpeechRecognizer unavailable for locale";
      } else {
        NSURL* url = [NSURL
            fileURLWithPath:[NSString stringWithUTF8String:file.c_str()]];
        SFSpeechURLRecognitionRequest* req =
            [[SFSpeechURLRecognitionRequest alloc] initWithURL:url];
        req.shouldReportPartialResults = NO;
        if (@available(macOS 10.15, *)) {
          if (rec.supportsOnDeviceRecognition)
            req.requiresOnDeviceRecognition = YES;
        }
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block BOOL finished = NO;
        __block std::vector<SpeechWord> collected;
        __block std::string errStr;
        SFSpeechRecognitionTask* task = [rec
            recognitionTaskWithRequest:req
                         resultHandler:^(SFSpeechRecognitionResult* res,
                                         NSError* err) {
                           if (finished) return;
                           if (res && res.bestTranscription) {
                             std::vector<SpeechWord> cur;
                             for (SFTranscriptionSegment* seg in res
                                      .bestTranscription.segments) {
                               SpeechWord w;
                               w.text = seg.substring ? seg.substring.UTF8String
                                                      : "";
                               w.start = seg.timestamp;
                               w.end = seg.timestamp + seg.duration;
                               w.confidence = seg.confidence;
                               cur.push_back(std::move(w));
                             }
                             collected = std::move(cur);
                           }
                           if (err || (res && res.isFinal)) {
                             if (err)
                               errStr = err.localizedDescription
                                            ? err.localizedDescription.UTF8String
                                            : "speech recognition error";
                             finished = YES;
                             dispatch_semaphore_signal(done);
                           }
                         }];
        const long timedOut = dispatch_semaphore_wait(
            done, dispatch_time(DISPATCH_TIME_NOW, 180LL * NSEC_PER_SEC));
        if (timedOut != 0) {
          [task cancel];
          if (collected.empty()) errStr = "speech recognition timed out";
        }
        if (!collected.empty()) {
          result.ok = true;
          result.words = std::move(collected);
        } else {
          result.why = errStr.empty() ? "no speech detected" : errStr;
        }
      }
    }
  }

  {
    std::lock_guard<std::mutex> guard(lock);
    if (cache.size() > 64) cache.clear();
    cache[key] = result;
  }
  out = std::move(result.words);
  why = std::move(result.why);
  return result.ok;
}

}  // namespace motolii

// Apple Vision.framework implementation of Motolii's generic recognition ports.
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <Vision/Vision.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>

#include "community/vision/vision_run.h"

namespace motolii {

namespace {

CGImageRef make_cg_image(const uint8_t* rgba, int w, int h) {
  if (!rgba || w <= 0 || h <= 0) return nullptr;
  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
  if (!cs) return nullptr;
  const size_t bytesPerRow = (size_t)w * 4;
  CGDataProviderRef prov = CGDataProviderCreateWithData(
      nullptr, rgba, bytesPerRow * (size_t)h, nullptr);
  if (!prov) {
    CGColorSpaceRelease(cs);
    return nullptr;
  }
  CGImageRef img = CGImageCreate(
      (size_t)w, (size_t)h, 8, 32, bytesPerRow, cs,
      (CGBitmapInfo)kCGBitmapByteOrder32Big | (CGBitmapInfo)kCGImageAlphaLast,
      prov, nullptr, false, kCGRenderingIntentDefault);
  CGDataProviderRelease(prov);
  CGColorSpaceRelease(cs);
  return img;
}

// Resamples a single-channel CVPixelBuffer (OneComponent8 or OneComponent32Float)
// to w x h floats in 0..1 with top-left origin.
bool sample_pixel_buffer(CVPixelBufferRef pb, int dstW, int dstH,
                         std::vector<float>& outMask) {
  if (!pb || dstW <= 0 || dstH <= 0) return false;
  CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  const int srcW = (int)CVPixelBufferGetWidth(pb);
  const int srcH = (int)CVPixelBufferGetHeight(pb);
  const size_t bpr = CVPixelBufferGetBytesPerRow(pb);
  const OSType fmt = CVPixelBufferGetPixelFormatType(pb);
  const uint8_t* base = (const uint8_t*)CVPixelBufferGetBaseAddress(pb);
  if (!base || srcW <= 0 || srcH <= 0) {
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    return false;
  }
  const auto read_px = [&](int x, int y) -> float {
    x = std::clamp(x, 0, srcW - 1);
    y = std::clamp(y, 0, srcH - 1);
    if (fmt == kCVPixelFormatType_OneComponent32Float) {
      const float* row = (const float*)(base + (size_t)y * bpr);
      return std::clamp(row[x], 0.f, 1.f);
    }
    const uint8_t* row = base + (size_t)y * bpr;
    return (float)row[x] / 255.f;
  };
  outMask.resize((size_t)dstW * dstH);
  for (int y = 0; y < dstH; ++y) {
    const float fy = ((float)y + 0.5f) * (float)srcH / (float)dstH - 0.5f;
    const int y0 = std::clamp((int)std::floor(fy), 0, srcH - 1);
    const int y1 = std::min(srcH - 1, y0 + 1);
    const float wy = std::clamp(fy - (float)y0, 0.f, 1.f);
    for (int x = 0; x < dstW; ++x) {
      const float fx = ((float)x + 0.5f) * (float)srcW / (float)dstW - 0.5f;
      const int x0 = std::clamp((int)std::floor(fx), 0, srcW - 1);
      const int x1 = std::min(srcW - 1, x0 + 1);
      const float wx = std::clamp(fx - (float)x0, 0.f, 1.f);
      const float v00 = read_px(x0, y0), v10 = read_px(x1, y0);
      const float v01 = read_px(x0, y1), v11 = read_px(x1, y1);
      const float top = v00 + (v10 - v00) * wx;
      const float bot = v01 + (v11 - v01) * wx;
      outMask[(size_t)y * dstW + x] = top + (bot - top) * wy;
    }
  }
  CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
  return true;
}

}  // namespace

bool vision_mask_mac(const std::string& task, const uint8_t* rgba, int w, int h,
                     std::vector<float>& outMask, std::string& why) {
  @autoreleasepool {
    CGImageRef cg = make_cg_image(rgba, w, h);
    if (!cg) {
      why = "failed to build CGImage for Vision";
      return false;
    }
    VNImageRequestHandler* handler =
        [[VNImageRequestHandler alloc] initWithCGImage:cg options:@{}];
    NSError* err = nil;
    bool ok = false;

    if (task == "foreground" || task == "subject") {
      if (@available(macOS 14.0, *)) {
        VNGenerateForegroundInstanceMaskRequest* req =
            [[VNGenerateForegroundInstanceMaskRequest alloc] init];
        if ([handler performRequests:@[ req ] error:&err] &&
            req.results.count > 0) {
          VNInstanceMaskObservation* obs = req.results.firstObject;
          if (obs.allInstances.count > 0) {
            CVPixelBufferRef maskPb =
                [obs generateScaledMaskForImageForInstances:obs.allInstances
                                         fromRequestHandler:handler
                                                      error:&err];
            if (maskPb) {
              ok = sample_pixel_buffer(maskPb, w, h, outMask);
              CVPixelBufferRelease(maskPb);
            }
          } else {
            outMask.assign((size_t)w * h, 0.f);
            ok = true;
          }
        }
      } else {
        why = "foreground instance mask requires macOS 14+";
      }
    } else if (task == "saliency") {
      VNGenerateAttentionBasedSaliencyImageRequest* req =
          [[VNGenerateAttentionBasedSaliencyImageRequest alloc] init];
      if ([handler performRequests:@[ req ] error:&err] &&
          req.results.count > 0) {
        VNSaliencyImageObservation* obs = req.results.firstObject;
        ok = sample_pixel_buffer(obs.pixelBuffer, w, h, outMask);
      }
    } else {
      // Default: "person" segmentation (Apple Neural Engine, 0 MB).
      VNGeneratePersonSegmentationRequest* req =
          [[VNGeneratePersonSegmentationRequest alloc] init];
      req.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced;
      req.outputPixelFormat = kCVPixelFormatType_OneComponent8;
      if ([handler performRequests:@[ req ] error:&err] &&
          req.results.count > 0) {
        VNPixelBufferObservation* obs = req.results.firstObject;
        ok = sample_pixel_buffer(obs.pixelBuffer, w, h, outMask);
      }
    }

    if (!ok && why.empty()) {
      why = err ? std::string(err.localizedDescription.UTF8String)
                : ("Vision returned no mask for task: " + task);
    }
    CGImageRelease(cg);
    return ok;
  }
}

bool vision_detect(const std::string& task, const uint8_t* rgba, int w, int h,
                   VisionDetections& out, std::string& why) {
  out = {};
  @autoreleasepool {
    CGImageRef cg = make_cg_image(rgba, w, h);
    if (!cg) {
      why = "failed to build CGImage for Vision detect";
      return false;
    }
    VNImageRequestHandler* handler =
        [[VNImageRequestHandler alloc] initWithCGImage:cg options:@{}];
    NSError* err = nil;
    bool ok = false;

    if (task == "face") {
      VNDetectFaceLandmarksRequest* req =
          [[VNDetectFaceLandmarksRequest alloc] init];
      if ([handler performRequests:@[ req ] error:&err]) {
        ok = true;
        for (VNFaceObservation* face in req.results) {
          CGRect b = face.boundingBox;
          // Vision uses bottom-left origin; flip Y to top-left 0..1.
          out.boxes.push_back({(float)b.origin.x,
                               (float)(1.0 - b.origin.y - b.size.height),
                               (float)b.size.width, (float)b.size.height,
                               face.confidence, "face"});
          auto addRegion = [&](VNFaceLandmarkRegion2D* reg, const char* nm) {
            if (!reg || reg.pointCount == 0) return;
            double sx = 0, sy = 0;
            const CGPoint* pts = reg.normalizedPoints;
            for (NSUInteger i = 0; i < reg.pointCount; ++i)
              sx += pts[i].x, sy += pts[i].y;
            const double rx = b.origin.x + (sx / reg.pointCount) * b.size.width;
            const double ry =
                1.0 - (b.origin.y + (sy / reg.pointCount) * b.size.height);
            out.points.push_back(
                {(float)rx, (float)ry, face.confidence, nm});
          };
          addRegion(face.landmarks.leftEye, "leftEye");
          addRegion(face.landmarks.rightEye, "rightEye");
          addRegion(face.landmarks.nose, "nose");
          addRegion(face.landmarks.outerLips, "mouth");
          addRegion(face.landmarks.leftEyebrow, "leftEyebrow");
          addRegion(face.landmarks.rightEyebrow, "rightEyebrow");
        }
      }
    } else if (task == "hand") {
      VNDetectHumanHandPoseRequest* req =
          [[VNDetectHumanHandPoseRequest alloc] init];
      req.maximumHandCount = 4;
      if ([handler performRequests:@[ req ] error:&err]) {
        ok = true;
        for (VNHumanHandPoseObservation* hand in req.results) {
          NSDictionary<VNHumanHandPoseObservationJointName, VNRecognizedPoint*>*
              pts = [hand recognizedPointsForGroupKey:
                              VNHumanHandPoseObservationJointsGroupNameAll
                                                error:nil];
          for (VNHumanHandPoseObservationJointName key in pts) {
            VNRecognizedPoint* pt = pts[key];
            if (pt.confidence < 0.1f) continue;
            out.points.push_back({(float)pt.location.x,
                                  (float)(1.0 - pt.location.y), pt.confidence,
                                  key.UTF8String});
          }
        }
      }
    } else if (task == "body") {
      VNDetectHumanBodyPoseRequest* req =
          [[VNDetectHumanBodyPoseRequest alloc] init];
      if ([handler performRequests:@[ req ] error:&err]) {
        ok = true;
        for (VNHumanBodyPoseObservation* body in req.results) {
          NSDictionary<VNHumanBodyPoseObservationJointName, VNRecognizedPoint*>*
              pts = [body recognizedPointsForGroupKey:
                              VNHumanBodyPoseObservationJointsGroupNameAll
                                                error:nil];
          for (VNHumanBodyPoseObservationJointName key in pts) {
            VNRecognizedPoint* pt = pts[key];
            if (pt.confidence < 0.1f) continue;
            out.points.push_back({(float)pt.location.x,
                                  (float)(1.0 - pt.location.y), pt.confidence,
                                  key.UTF8String});
          }
        }
      }
    } else if (task == "saliency") {
      VNGenerateAttentionBasedSaliencyImageRequest* req =
          [[VNGenerateAttentionBasedSaliencyImageRequest alloc] init];
      if ([handler performRequests:@[ req ] error:&err]) {
        ok = true;
        for (VNSaliencyImageObservation* obs in req.results) {
          for (VNRectangleObservation* box in obs.salientObjects) {
            CGRect b = box.boundingBox;
            out.boxes.push_back({(float)b.origin.x,
                                 (float)(1.0 - b.origin.y - b.size.height),
                                 (float)b.size.width, (float)b.size.height,
                                 box.confidence, "salient"});
          }
        }
      }
    } else if (task == "text") {
      VNRecognizeTextRequest* req = [[VNRecognizeTextRequest alloc] init];
      req.recognitionLevel = VNRequestTextRecognitionLevelFast;
      if ([handler performRequests:@[ req ] error:&err]) {
        ok = true;
        for (VNRecognizedTextObservation* obs in req.results) {
          VNRecognizedText* top = [obs topCandidates:1].firstObject;
          CGRect b = obs.boundingBox;
          out.boxes.push_back({(float)b.origin.x,
                               (float)(1.0 - b.origin.y - b.size.height),
                               (float)b.size.width, (float)b.size.height,
                               top ? top.confidence : obs.confidence,
                               top ? std::string(top.string.UTF8String) : ""});
        }
      }
    } else {
      why = "unknown Vision detect task: " + task;
    }

    if (!ok && why.empty() && err) why = err.localizedDescription.UTF8String;
    CGImageRelease(cg);
    return ok;
  }
}

}  // namespace motolii

// OpenCV 4.12 planar tracking, contour tracing, and tile optical flow.
#include "media/video/video_cv.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <opencv2/core.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgproc.hpp>
#include <sstream>
#include <vector>

namespace motolii {

namespace {
cv::Mat rgba_to_gray_downsampled(const uint8_t* rgba, int w, int h,
                                 int maxDim, double* outScale) {
  cv::Mat src(h, w, CV_8UC4, const_cast<uint8_t*>(rgba));
  cv::Mat gray;
  cv::cvtColor(src, gray, cv::COLOR_RGBA2GRAY);
  const int biggest = std::max(w, h);
  if (biggest > maxDim && maxDim > 0) {
    const double s = (double)maxDim / (double)biggest;
    cv::Mat small;
    cv::resize(gray, small,
               cv::Size(std::max(1, (int)std::lround(w * s)),
                        std::max(1, (int)std::lround(h * s))),
               0, 0, cv::INTER_AREA);
    if (outScale) *outScale = s;
    return small;
  }
  if (outScale) *outScale = 1.0;
  return gray;
}

double median_of(std::vector<double>& v) {
  if (v.empty()) return 0.0;
  const size_t mid = v.size() / 2;
  std::nth_element(v.begin(), v.begin() + (ptrdiff_t)mid, v.end());
  return v[mid];
}
}  // namespace

CvTrackResult cv_track_frames(const uint8_t* rgbaRef, const uint8_t* rgbaCur,
                              int w, int h) {
  CvTrackResult out;
  if (!rgbaRef || !rgbaCur || w < 8 || h < 8) return out;
  double s = 1.0;
  cv::Mat g1 = rgba_to_gray_downsampled(rgbaRef, w, h, 384, &s);
  cv::Mat g2 = rgba_to_gray_downsampled(rgbaCur, w, h, 384, &s);
  const double gw = (double)g1.cols, gh = (double)g1.rows;

  // Primary path: ORB keypoints + Hamming BFMatcher + robust median similarity.
  auto orb = cv::ORB::create(300);
  std::vector<cv::KeyPoint> kp1, kp2;
  cv::Mat d1, d2;
  orb->detectAndCompute(g1, cv::noArray(), kp1, d1);
  orb->detectAndCompute(g2, cv::noArray(), kp2, d2);
  if (!d1.empty() && !d2.empty() && kp1.size() >= 6 && kp2.size() >= 6) {
    cv::BFMatcher matcher(cv::NORM_HAMMING, true);
    std::vector<cv::DMatch> matches;
    matcher.match(d1, d2, matches);
    std::sort(matches.begin(), matches.end(),
              [](const cv::DMatch& a, const cv::DMatch& b) {
                return a.distance < b.distance;
              });
    const size_t keep = std::min<size_t>(matches.size(), 60);
    std::vector<double> dxs, dys;
    dxs.reserve(keep), dys.reserve(keep);
    for (size_t i = 0; i < keep; ++i) {
      if (matches[i].distance > 55.f) break;
      const cv::Point2f& p1 = kp1[(size_t)matches[i].queryIdx].pt;
      const cv::Point2f& p2 = kp2[(size_t)matches[i].trainIdx].pt;
      dxs.push_back((double)(p2.x - p1.x));
      dys.push_back((double)(p2.y - p1.y));
    }
    if (dxs.size() >= 4) {
      const double mdx = median_of(dxs);
      const double mdy = median_of(dys);
      // Estimate scale & rotation from inlier pairs relative to centroid.
      std::vector<cv::Point2f> in1, in2;
      for (size_t i = 0; i < keep; ++i) {
        if (matches[i].distance > 55.f) break;
        const cv::Point2f& p1 = kp1[(size_t)matches[i].queryIdx].pt;
        const cv::Point2f& p2 = kp2[(size_t)matches[i].trainIdx].pt;
        if (std::hypot((double)(p2.x - p1.x) - mdx,
                       (double)(p2.y - p1.y) - mdy) <= 16.0) {
          in1.push_back(p1), in2.push_back(p2);
        }
      }
      out.matches = (int)in1.size();
      out.dx = mdx / std::max(1.0, gw);
      out.dy = mdy / std::max(1.0, gh);
      out.confidence = std::clamp((double)in1.size() / 24.0, 0.0, 1.0);
      if (in1.size() >= 4) {
        std::vector<double> scales, rots;
        for (size_t i = 0; i + 1 < in1.size() && scales.size() < 40; ++i) {
          const cv::Point2f v1 = in1[i + 1] - in1[i];
          const cv::Point2f v2 = in2[i + 1] - in2[i];
          const double l1 = std::hypot(v1.x, v1.y);
          const double l2 = std::hypot(v2.x, v2.y);
          if (l1 > 10.0 && l2 > 2.0) {
            scales.push_back(l2 / l1);
            double da = std::atan2(v2.y, v2.x) - std::atan2(v1.y, v1.x);
            while (da > 3.141592653589793) da -= 6.283185307179586;
            while (da < -3.141592653589793) da += 6.283185307179586;
            rots.push_back(da * 180.0 / 3.141592653589793);
          }
        }
        if (!scales.empty()) out.scale = std::clamp(median_of(scales), 0.1, 10.0);
        if (!rots.empty()) out.rotation = median_of(rots);
      }
      return out;
    }
  }

  // Fallback for low-feature/smooth frames: FFT phase correlation.
  cv::Mat f1, f2, hann;
  g1.convertTo(f1, CV_32F);
  g2.convertTo(f2, CV_32F);
  cv::createHanningWindow(hann, g1.size(), CV_32F);
  double resp = 0.0;
  const cv::Point2d shift = cv::phaseCorrelate(f1, f2, hann, &resp);
  out.dx = shift.x / std::max(1.0, gw);
  out.dy = shift.y / std::max(1.0, gh);
  out.confidence = std::clamp(resp, 0.0, 1.0);
  return out;
}

CvContoursResult cv_trace_contours(const uint8_t* rgba, int w, int h,
                                   double threshold, double epsilon) {
  CvContoursResult out;
  if (!rgba || w < 2 || h < 2) return out;
  cv::Mat src(h, w, CV_8UC4, const_cast<uint8_t*>(rgba));
  // Use alpha channel when the image has transparency; otherwise luminance.
  std::vector<cv::Mat> ch;
  cv::split(src, ch);
  double minA = 255.0, maxA = 255.0;
  cv::minMaxLoc(ch[3], &minA, &maxA);
  cv::Mat maskSrc;
  if (minA < 250.0) {
    maskSrc = ch[3];
  } else {
    cv::cvtColor(src, maskSrc, cv::COLOR_RGBA2GRAY);
  }
  const int maxDim = 512;
  const int biggest = std::max(w, h);
  if (biggest > maxDim) {
    const double s = (double)maxDim / (double)biggest;
    cv::Mat small;
    cv::resize(maskSrc, small,
               cv::Size(std::max(1, (int)std::lround(w * s)),
                        std::max(1, (int)std::lround(h * s))),
               0, 0, cv::INTER_AREA);
    maskSrc = small;
  }
  const double mw = (double)maskSrc.cols, mh = (double)maskSrc.rows;
  cv::Mat bin;
  const double threshVal = std::clamp(threshold, 0.0, 1.0) * 255.0;
  cv::threshold(maskSrc, bin, threshVal, 255.0, cv::THRESH_BINARY);

  std::vector<std::vector<cv::Point>> raw;
  cv::findContours(bin, raw, cv::RETR_EXTERNAL, cv::CHAIN_APPROX_SIMPLE);
  std::sort(raw.begin(), raw.end(),
            [](const auto& a, const auto& b) {
              return cv::contourArea(a) > cv::contourArea(b);
            });

  const double epsPx = std::max(0.5, epsilon * std::max(mw, mh));
  std::ostringstream svg;
  svg.precision(4);
  const size_t limit = std::min<size_t>(raw.size(), 64);
  for (size_t i = 0; i < limit; ++i) {
    if (raw[i].size() < 3) continue;
    std::vector<cv::Point> poly;
    cv::approxPolyDP(raw[i], poly, epsPx, true);
    if (poly.size() < 3) continue;
    std::vector<std::pair<double, double>> pts;
    pts.reserve(poly.size());
    for (size_t k = 0; k < poly.size(); ++k) {
      const double nx = (double)poly[k].x / mw;
      const double ny = (double)poly[k].y / mh;
      pts.emplace_back(nx, ny);
      svg << (k == 0 ? "M" : "L") << nx << ' ' << ny << ' ';
    }
    svg << "Z ";
    out.contours.push_back(std::move(pts));
  }
  out.svgPath = svg.str();
  return out;
}

CvFlowGrid cv_motion_flow(const uint8_t* rgbaPrev, const uint8_t* rgbaCur,
                          int w, int h, int cols, int rows) {
  CvFlowGrid out;
  cols = std::clamp(cols, 1, 32);
  rows = std::clamp(rows, 1, 32);
  out.cols = cols, out.rows = rows;
  out.vectors.assign((size_t)cols * (size_t)rows, {0.0, 0.0});
  if (!rgbaPrev || !rgbaCur || w < 16 || h < 16) return out;
  try {
    double s = 1.0;
    cv::Mat g1 = rgba_to_gray_downsampled(rgbaPrev, w, h, 320, &s);
    cv::Mat g2 = rgba_to_gray_downsampled(rgbaCur, w, h, 320, &s);
    if (g1.cols < 4 || g1.rows < 4 || g2.cols != g1.cols || g2.rows != g1.rows)
      return out;
    // Lucas-Kanade Structure Tensor optical flow over smoothed intensity fields:
    // handles both textured video and smooth/flat vector/p5.js shapes reliably.
    cv::Mat f1, f2, b1, b2;
    g1.convertTo(f1, CV_32F, 1.0 / 255.0);
    g2.convertTo(f2, CV_32F, 1.0 / 255.0);
    cv::GaussianBlur(f1, b1, cv::Size(9, 9), 2.5);
    cv::GaussianBlur(f2, b2, cv::Size(9, 9), 2.5);

    cv::Mat avg = 0.5f * (b1 + b2);
    cv::Mat ix, iy;
    cv::Sobel(avg, ix, CV_32F, 1, 0, 3, 0.125);
    cv::Sobel(avg, iy, CV_32F, 0, 1, 3, 0.125);
    cv::Mat it = b2 - b1;

    cv::Mat ixx = ix.mul(ix);
    cv::Mat iyy = iy.mul(iy);
    cv::Mat ixy = ix.mul(iy);
    cv::Mat ixt = ix.mul(it);
    cv::Mat iyt = iy.mul(it);

    const int tw = std::min(f1.cols, std::max(8, f1.cols / cols));
    const int th = std::min(f1.rows, std::max(8, f1.rows / rows));
    const double invW = 1.0 / (double)f1.cols;
    const double invH = 1.0 / (double)f1.rows;
    const double maxShift = 0.5 * (double)std::max(tw, th);
    for (int r = 0; r < rows; ++r) {
      const int y0 = std::max(0, std::min(r * th, f1.rows - th));
      for (int c = 0; c < cols; ++c) {
        const int x0 = std::max(0, std::min(c * tw, f1.cols - tw));
        const cv::Rect roi(x0, y0, tw, th);
        const double sxx = cv::sum(ixx(roi))[0];
        const double syy = cv::sum(iyy(roi))[0];
        const double sxy = cv::sum(ixy(roi))[0];
        const double sxt = cv::sum(ixt(roi))[0];
        const double syt = cv::sum(iyt(roi))[0];
        // Regularized 2x2 Lucas-Kanade normal equations (Tikhonov damping).
        const double reg = 1e-2;
        const double a = sxx + reg;
        const double d = syy + reg;
        const double det = a * d - sxy * sxy;
        if (det > 1e-6 && (sxx + syy) > 0.02) {
          const double vx = std::clamp((-d * sxt + sxy * syt) / det, -maxShift,
                                       maxShift);
          const double vy = std::clamp((sxy * sxt - a * syt) / det, -maxShift,
                                       maxShift);
          out.vectors[(size_t)r * (size_t)cols + (size_t)c] = {vx * invW,
                                                               vy * invH};
        }
      }
    }
  } catch (const cv::Exception&) {
  }
  return out;
}

}  // namespace motolii

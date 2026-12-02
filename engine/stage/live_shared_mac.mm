// The live buffers on macOS: CVPixelBuffers on IOSurfaces, which a Flutter external texture reads
// (app/macos/Runner/MainFlutterWindow.swift) and Dawn shares by its IOSurface (see live.h).
#include <CoreVideo/CoreVideo.h>
#include <Foundation/Foundation.h>
#include <IOSurface/IOSurface.h>
#include <webgpu/webgpu.h>

#include "stage/live.h"

namespace motolii {

bool live_buffers(Live* l) {
  @autoreleasepool {
    NSDictionary* like = @{
      (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
      (id)kCVPixelBufferMetalCompatibilityKey : @YES
    };
    for (void*& b : l->buffer)
      if (CVPixelBufferCreate(kCFAllocatorDefault, (size_t)l->w, (size_t)l->h,
                              kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)like,
                              (CVPixelBufferRef*)&b) != kCVReturnSuccess)
        return false;
    return true;
  }
}

WGPUSharedTextureMemory live_share(Live* l, int i, void* device) {
  if (!l || i < 0 || i >= Live::N || !l->buffer[i] || !device) return nullptr;
  IOSurfaceRef surf = CVPixelBufferGetIOSurface((CVPixelBufferRef)l->buffer[i]);
  if (!surf) return nullptr;
  WGPUSharedTextureMemoryIOSurfaceDescriptor from{};
  from.chain.sType = WGPUSType_SharedTextureMemoryIOSurfaceDescriptor;
  from.ioSurface = surf;
  WGPUSharedTextureMemoryDescriptor what{};
  what.nextInChain = &from.chain;
  return wgpuDeviceImportSharedTextureMemory((WGPUDevice)device, &what);
}

void* live_surface(Live* l, int i) {
  if (!l || i < 0 || i >= Live::N || !l->buffer[i]) return nullptr;
  return (void*)CVPixelBufferGetIOSurface((CVPixelBufferRef)l->buffer[i]);
}

void live_unshare(Live* l) {
  // An app that still holds a buffer keeps it alive until it releases it.
  for (void*& b : l->buffer)
    if (b) CVPixelBufferRelease((CVPixelBufferRef)b), b = nullptr;
}

void* live_front(Live* l) {
  if (!l) return nullptr;
  const int i = l->front;
  if (i < 0 || i >= Live::N || !l->buffer[i]) return nullptr;
  return (void*)CVPixelBufferRetain((CVPixelBufferRef)l->buffer[i]);
}

}  // namespace motolii

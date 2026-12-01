import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // the window opens filling the screen, all but the menu bar and the Dock (NSScreen.visibleFrame), as a desktop
    // editor's does: the stage, the shelves and the timeline each at their real size
    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 900)
    self.setFrame(screen, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    GlassTexture.attach(to: flutterViewController)
    StageTexture.attach(to: flutterViewController)
    ColourSampler.attach(to: flutterViewController)
    PasteboardFiles.attach(to: flutterViewController)
    RecentDocuments.attach(to: flutterViewController)
    WindowShade.attach(to: flutterViewController, window: self)
    self.appearance = NSAppearance(named: .darkAqua)

    super.awakeFromNib()
    // after the xib has restored its own frame
    self.setFrame(screen, display: true)
  }
}

/// A library's own picture as a Flutter texture, without a copy: the library draws each frame into a pixel buffer on
/// the GPU, and its last finished buffer is handed to Flutter as it is. Flutter is told whenever another is finished.
/// front: the last finished buffer, retained (Flutter releases it); frames: how many have been finished. Whoever knows
/// another is finished says so (check).
final class LiveTexture: NSObject, FlutterTexture {
  private let front: () -> UnsafeMutableRawPointer?
  private let frames: () -> UInt64
  private let textures: FlutterTextureRegistry
  private let callLock = NSLock()
  private var stopped = false
  private(set) var id: Int64 = -1
  private var seen: UInt64 = 0

  init(textures: FlutterTextureRegistry, front: @escaping () -> UnsafeMutableRawPointer?, frames: @escaping () -> UInt64) {
    self.front = front
    self.frames = frames
    self.textures = textures
    super.init()
    id = textures.register(self)
  }

  func check() {
    let notify: Bool = {
      callLock.lock()
      defer { callLock.unlock() }
      if stopped { return false }
      let now = frames()
      if now != seen {
        seen = now
        return true
      }
      return false
    }()
    if notify { textures.textureFrameAvailable(id) }
  }

  func stop() {
    // Serialize with any in-flight copyPixelBuffer()/check() before caller closes the engine.
    callLock.lock()
    stopped = true
    callLock.unlock()
    textures.unregisterTexture(id)
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    callLock.lock()
    defer { callLock.unlock() }
    if stopped { return nil }
    guard let p = front() else { return nil }
    return Unmanaged<CVPixelBuffer>.fromOpaque(p)
  }
}

/// The live glass (motolii/engine/out/libglass_live.dylib).
/// Channel "motolii/glass", method "start" {lib, base, width, height, env: {name: value}} -> texture id, or -1.
/// Everything else (sun, camera, pace) the Dart side sets through the library's own C functions.
enum GlassTexture {
  private typealias FrontFn = @convention(c) () -> UnsafeMutableRawPointer?
  private typealias FramesFn = @convention(c) () -> UInt64
  private typealias EnvFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Void
  private typealias StartFn = @convention(c) (UnsafePointer<CChar>, Int32, Int32) -> Int32

  private static var shared: LiveTexture?
  private static var start: StartFn?
  private static var timer: Timer?   // (the glass study keeps its own clock: it says nothing when a picture is finished)

  static func attach(to controller: FlutterViewController) {
    let registrar = controller.registrar(forPlugin: "MotoliiGlass")
    let channel = FlutterMethodChannel(name: "motolii/glass", binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "start", let a = call.arguments as? [String: Any], let lib = a["lib"] as? String, let base = a["base"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      if shared != nil {
        _ = start?(base, 0, 0)
      } else if let h = dlopen(lib, RTLD_NOW), let f = dlsym(h, "glass_front"), let n = dlsym(h, "glass_frames"), let e = dlsym(h, "glass_env"),
        let s = dlsym(h, "glass_start")
      {
        let front = unsafeBitCast(f, to: FrontFn.self), frames = unsafeBitCast(n, to: FramesFn.self), setEnv = unsafeBitCast(e, to: EnvFn.self)
        start = unsafeBitCast(s, to: StartFn.self)
        for (name, value) in a["env"] as? [String: String] ?? [:] { setEnv(name, value) }
        _ = start?(base, Int32(a["width"] as? Int ?? 1920), Int32(a["height"] as? Int ?? 1080))
        shared = LiveTexture(textures: registrar.textures, front: { front() }, frames: { frames() })
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120.0, repeats: true) { _ in shared?.check() }
        RunLoop.main.add(timer!, forMode: .common)
      }
      result(shared?.id ?? -1)
    }
  }
}

/// The present inside's stage (motolii/engine/out/libmotolii.dylib, motolii.h). The Dart side opens the document
/// itself (dart:ffi) and makes it live; here the library is only asked for its last finished picture and how many
/// there have been (the inside keeps the clock).
/// Channel "motolii/stage", method "start" {lib, handle (the Motolii* as a number), and which picture: front and frames,
/// the names of its two calls ("motolii_front" and "motolii_frames", the stage's own, unless told)} -> texture id, or -1.
/// Each picture its own texture: the stage's, and a card's small one of a thing alone ("motolii_solo_front").
/// The inside tells when a picture is finished (motolii_finished, on its own thread); Flutter is told then, on the main thread.
enum StageTexture {
  private typealias FrontFn = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
  private typealias FramesFn = @convention(c) (UnsafeMutableRawPointer?) -> UInt64
  private typealias FinishedFn = @convention(c) (UnsafeMutableRawPointer?, @convention(c) (UnsafeMutableRawPointer?) -> Void, UnsafeMutableRawPointer?) -> Void
  private typealias CloseFn = @convention(c) (UnsafeMutableRawPointer?) -> Void

  private static var shared: [String: LiveTexture] = [:]
  private static var activeLib: UnsafeMutableRawPointer?
  private static var activeHandle: UnsafeMutableRawPointer?

  private static func stopAllTextures() {
    for tex in shared.values { tex.stop() }
    shared.removeAll()
  }

  static func attach(to controller: FlutterViewController) {
    let registrar = controller.registrar(forPlugin: "MotoliiStage")
    let channel = FlutterMethodChannel(name: "motolii/stage", binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { call, result in
      if call.method == "stop" {
        let target: UnsafeMutableRawPointer? = {
          if let a = call.arguments as? [String: Any], let handle = a["handle"] as? Int {
            return UnsafeMutableRawPointer(bitPattern: handle)
          }
          return nil
        }()
        if target == nil || activeHandle == target {
          stopAllTextures()
          if let lib = activeLib, let cur = activeHandle, let t = dlsym(lib, "motolii_finished") {
            unsafeBitCast(t, to: FinishedFn.self)(cur, { _ in }, nil)
          }
          activeHandle = nil
          activeLib = nil
        }
        result(nil)
        return
      }
      if call.method == "releaseLeaked" {
        stopAllTextures()
        guard let prevLib = activeLib, let prevHandle = activeHandle else {
          result(false)
          return
        }
        activeLib = nil
        activeHandle = nil
        if let t = dlsym(prevLib, "motolii_finished") {
          unsafeBitCast(t, to: FinishedFn.self)(prevHandle, { _ in }, nil)
        }
        if let c = dlsym(prevLib, "motolii_close") {
          let closeFn = unsafeBitCast(c, to: CloseFn.self)
          DispatchQueue.global(qos: .userInitiated).async {
            closeFn(prevHandle)
            DispatchQueue.main.async { result(true) }
          }
        } else {
          result(false)
        }
        return
      }
      guard call.method == "start", let a = call.arguments as? [String: Any], let lib = a["lib"] as? String, let handle = a["handle"] as? Int else {
        result(FlutterMethodNotImplemented)
        return
      }
      let frontName = a["front"] as? String ?? "motolii_front", framesName = a["frames"] as? String ?? "motolii_frames"
      let inside = UnsafeMutableRawPointer(bitPattern: handle)
      if let prevHandle = activeHandle, prevHandle != inside {
        stopAllTextures()
        if let prevLib = activeLib, let t = dlsym(prevLib, "motolii_finished") {
          unsafeBitCast(t, to: FinishedFn.self)(prevHandle, { _ in }, nil)
        }
        activeHandle = nil
        activeLib = nil
      } else {
        shared[frontName]?.stop()
        shared[frontName] = nil
      }
      if let h = dlopen(lib, RTLD_NOLOAD | RTLD_NOW) ?? dlopen(lib, RTLD_NOW), let f = dlsym(h, frontName), let n = dlsym(h, framesName) {
        let front = unsafeBitCast(f, to: FrontFn.self), frames = unsafeBitCast(n, to: FramesFn.self)
        activeLib = h
        activeHandle = inside
        shared[frontName] = LiveTexture(textures: registrar.textures, front: { front(inside) }, frames: { frames(inside) })
        if let t = dlsym(h, "motolii_finished") {
          unsafeBitCast(t, to: FinishedFn.self)(inside, { _ in DispatchQueue.main.async { StageTexture.shared.values.forEach { $0.check() } } }, nil)
        }
        shared[frontName]?.check()   // (a picture finished before the listener above was set would otherwise wait for the next one)
      }
      result(shared[frontName]?.id ?? -1)
    }
  }
}

/// A colour taken from anywhere on the screen by the Mac's own eyedropper (NSColorSampler, as Keynote's and Pages'
/// colour wells take one): "sample" answers it as six hex digits in sRGB, or nil when the hand let it be (Esc).
enum ColourSampler {
  private static var sampler: NSColorSampler?

  static func attach(to controller: FlutterViewController) {
    let channel = FlutterMethodChannel(name: "motolii/sampler", binaryMessenger: controller.registrar(forPlugin: "MotoliiSampler").messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "sample" else { return result(FlutterMethodNotImplemented) }
      sampler = NSColorSampler()
      sampler?.show { picked in
        sampler = nil
        guard let c = picked?.usingColorSpace(.sRGB) else { return result(nil) }
        result(String(format: "%02x%02x%02x", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded())))
      }
    }
  }
}

/// Registers a document path with the system's recent documents list (Apple menu > Recent Items).
enum RecentDocuments {
  static func attach(to controller: FlutterViewController) {
    let channel = FlutterMethodChannel(name: "motolii/recent", binaryMessenger: controller.registrar(forPlugin: "MotoliiRecent").messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "note", let path = call.arguments as? String else {
        return result(FlutterMethodNotImplemented)
      }
      NSDocumentController.shared.noteNewRecentDocumentURL(URL(fileURLWithPath: path))
      result(nil)
    }
  }
}

/// Keeps the native macOS title bar appearance aligned with Motolii's Light/Dark shade.
enum WindowShade {
  static func attach(to controller: FlutterViewController, window: NSWindow) {
    let channel = FlutterMethodChannel(name: "motolii/shade", binaryMessenger: controller.registrar(forPlugin: "MotoliiShade").messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "set", let args = call.arguments as? [String: Any], let light = args["light"] as? Bool else {
        return result(FlutterMethodNotImplemented)
      }
      DispatchQueue.main.async {
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      }
      result(nil)
    }
  }
}

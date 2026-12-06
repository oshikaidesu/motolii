// Main macOS window setup and native Flutter platform channels (stage texture, sampler, recent docs, shade).
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // Open filling the visible screen so stage, shelves, and timeline start at full editor scale.
    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 900)
    self.setFrame(screen, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    StageTexture.attach(to: flutterViewController)
    ColourSampler.attach(to: flutterViewController)
    PasteboardFiles.attach(to: flutterViewController)
    RecentDocuments.attach(to: flutterViewController)
    WindowShade.attach(to: flutterViewController, window: self)
    self.appearance = NSAppearance(named: .darkAqua)

    super.awakeFromNib()
    // Reapply after the xib restores its archived frame.
    self.setFrame(screen, display: true)
  }
}

/// Zero-copy GPU pixel buffer bridge for FlutterTexture: hands the engine's latest retained CVPixelBuffer directly to Flutter.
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
    let alreadyStopped = stopped
    stopped = true
    callLock.unlock()
    if !alreadyStopped && id >= 0 {
      textures.unregisterTexture(id)
    }
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    callLock.lock()
    defer { callLock.unlock() }
    if stopped { return nil }
    guard let p = front() else { return nil }
    return Unmanaged<CVPixelBuffer>.fromOpaque(p)
  }
}

/// Bridges libmotolii.dylib's zero-copy IOSurface textures onto channel "motolii/stage" (start/stop/releaseLeaked).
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

  private static func clearFinishedCallback(lib: UnsafeMutableRawPointer, handle: UnsafeMutableRawPointer) {
    if let sym = dlsym(lib, "motolii_finished") {
      unsafeBitCast(sym, to: FinishedFn.self)(handle, { _ in }, nil)
    }
  }

  private static func detachActiveEngine() {
    stopAllTextures()
    if let lib = activeLib, let handle = activeHandle {
      clearFinishedCallback(lib: lib, handle: handle)
    }
    activeHandle = nil
    activeLib = nil
  }

  static func attach(to controller: FlutterViewController) {
    let registrar = controller.registrar(forPlugin: "MotoliiStage")
    let channel = FlutterMethodChannel(name: "motolii/stage", binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "stop":
        let target: UnsafeMutableRawPointer? = {
          if let a = call.arguments as? [String: Any], let handle = a["handle"] as? Int {
            return UnsafeMutableRawPointer(bitPattern: handle)
          }
          return nil
        }()
        if target == nil || activeHandle == target {
          detachActiveEngine()
        }
        result(nil)

      case "releaseLeaked":
        stopAllTextures()
        guard let prevLib = activeLib, let prevHandle = activeHandle else {
          result(false)
          return
        }
        activeLib = nil
        activeHandle = nil
        clearFinishedCallback(lib: prevLib, handle: prevHandle)
        if let c = dlsym(prevLib, "motolii_close") {
          let closeFn = unsafeBitCast(c, to: CloseFn.self)
          DispatchQueue.global(qos: .userInitiated).async {
            closeFn(prevHandle)
            DispatchQueue.main.async { result(true) }
          }
        } else {
          result(false)
        }

      case "start":
        guard let a = call.arguments as? [String: Any],
              let lib = a["lib"] as? String,
              let handle = a["handle"] as? Int,
              let inside = UnsafeMutableRawPointer(bitPattern: handle) else {
          result(-1)
          return
        }
        let frontName = a["front"] as? String ?? "motolii_front"
        let framesName = a["frames"] as? String ?? "motolii_frames"
        if let prevHandle = activeHandle, prevHandle != inside {
          detachActiveEngine()
        } else {
          shared[frontName]?.stop()
          shared[frontName] = nil
        }
        if let h = dlopen(lib, RTLD_NOLOAD | RTLD_NOW) ?? dlopen(lib, RTLD_NOW),
           let f = dlsym(h, frontName),
           let n = dlsym(h, framesName) {
          let front = unsafeBitCast(f, to: FrontFn.self)
          let frames = unsafeBitCast(n, to: FramesFn.self)
          activeLib = h
          activeHandle = inside
          shared[frontName] = LiveTexture(textures: registrar.textures, front: { front(inside) }, frames: { frames(inside) })
          if let t = dlsym(h, "motolii_finished") {
            unsafeBitCast(t, to: FinishedFn.self)(inside, { _ in
              DispatchQueue.main.async { StageTexture.shared.values.forEach { $0.check() } }
            }, nil)
          }
          // Notify immediately in case a frame finished before the callback was attached.
          shared[frontName]?.check()
        }
        result(shared[frontName]?.id ?? -1)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

/// Samples any on-screen colour via macOS NSColorSampler ("motolii/sampler", method "sample") -> 6-digit sRGB hex or nil.
enum ColourSampler {
  private static var sampler: NSColorSampler?

  private static func byte(_ component: CGFloat) -> Int {
    min(255, max(0, Int((component * 255).rounded())))
  }

  static func attach(to controller: FlutterViewController) {
    let channel = FlutterMethodChannel(name: "motolii/sampler", binaryMessenger: controller.registrar(forPlugin: "MotoliiSampler").messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "sample" else { return result(FlutterMethodNotImplemented) }
      sampler = NSColorSampler()
      sampler?.show { picked in
        sampler = nil
        guard let c = picked?.usingColorSpace(.sRGB) else { return result(nil) }
        result(String(format: "%02x%02x%02x", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent)))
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
    channel.setMethodCallHandler { [weak window] call, result in
      guard call.method == "set", let args = call.arguments as? [String: Any], let light = args["light"] as? Bool else {
        return result(FlutterMethodNotImplemented)
      }
      DispatchQueue.main.async {
        window?.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      }
      result(nil)
    }
  }
}

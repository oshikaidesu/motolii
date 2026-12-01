import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// Reads file paths from the clipboard and from drops onto the window.
///
/// - Channel "motolii/pasteboard", method "read": returns the current
///   clipboard's file paths. If the clipboard holds image or pdf data instead
///   of files, the bytes are written to a temp file and that path is returned.
/// - Channel "motolii/drops", event stream: each drop sends one message
///   { "paths": [String...] }. The Dart side listens and places each path as
///   a layer.
///
/// No third-party plugin, no Rust: only Cocoa's own NSPasteboard and NSView
/// dragging destination, so it can't fight the engine's dylib loader.
enum PasteboardFiles {
  private static var dropChannel: FlutterMethodChannel?
  private static var dropTarget: DropTarget?
  private static var pendingOpened: [String] = []
  private static var dartReady = false

  static func deliverOpenedFiles(_ paths: [String]) {
    guard !paths.isEmpty else { return }
    if dartReady, let ch = dropChannel {
      DispatchQueue.main.async {
        ch.invokeMethod("paths", arguments: ["paths": paths])
      }
    } else {
      pendingOpened.append(contentsOf: paths)
    }
  }

  static func attach(to controller: FlutterViewController) {
    let r = controller.registrar(forPlugin: "MotoliiPasteboard")
    let read = FlutterMethodChannel(name: "motolii/pasteboard", binaryMessenger: r.messenger)
    read.setMethodCallHandler { call, result in
      switch call.method {
      case "read":
        result(readClipboardPaths())
      case "drainOpened":
        dartReady = true
        let queued = pendingOpened
        pendingOpened.removeAll()
        result(queued)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    dropChannel = FlutterMethodChannel(name: "motolii/drops", binaryMessenger: r.messenger)
    // (install the dragging destination next tick, when the window is up)
    DispatchQueue.main.async {
      if let v = controller.view as? NSView {
        let t = DropTarget(view: v) { paths, urls, loc in
          var args: [String: Any] = ["paths": paths]
          if !urls.isEmpty { args["urls"] = urls }
          if let loc = loc {
            args["x"] = Double(loc.x)
            args["y"] = Double(loc.y)
          }
          dropChannel?.invokeMethod("paths", arguments: args)
        }
        dropTarget = t
      }
    }
  }

  // Returns file paths on the pasteboard, writing any image/pdf bytes to a
  // temp file first (converting TIFF to PNG so Vision & standard image decoders
  // read it cleanly). Empty if the clipboard holds neither.
  private static func readClipboardPaths() -> [String] {
    let pb = NSPasteboard.general
    var paths: [String] = []
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
      for u in urls where u.isFileURL { paths.append(u.path) }
    }
    if paths.isEmpty {
      if let png = pb.data(forType: .png) {
        if let p = writeTemp(png, ext: "png") { paths.append(p) }
      } else if let tiff = pb.data(forType: .tiff) {
        if let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
          if let p = writeTemp(png, ext: "png") { paths.append(p) }
        } else if let p = writeTemp(tiff, ext: "tiff") {
          paths.append(p)
        }
      } else if let pdf = pb.data(forType: .pdf) {
        if let p = writeTemp(pdf, ext: "pdf") { paths.append(p) }
      }
    }
    return paths
  }

  fileprivate static func writeTemp(_ data: Data, ext: String) -> String? {
    let stamp = Int(Date().timeIntervalSince1970 * 1000)
    let nonce = UUID().uuidString.prefix(8)
    let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("motolii_pasted_\(stamp)_\(nonce)")
    do {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    } catch { return nil }
    let path = (dir as NSString).appendingPathComponent("pasted.\(ext)")
    do {
      try data.write(to: URL(fileURLWithPath: path))
      return path
    } catch { return nil }
  }
}

/// A dragging destination registered on the Flutter view: handles Finder files,
/// dragged browser images (PNG/TIFF), and dragged web URLs (e.g. Pinterest pins),
/// forwarding both paths/URLs and the top-left window drop coordinate to Dart.
final class DropTarget: NSObject {
  private let onDrop: ([String], [String], CGPoint?) -> Void
  private weak var view: NSView?

  init(view: NSView, onDrop: @escaping ([String], [String], CGPoint?) -> Void) {
    self.onDrop = onDrop
    self.view = view
    super.init()
    let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .png, .tiff]
    view.registerForDraggedTypes(types)
    // (Swizzle-free: wrap the view's drop by subclassing it would mean
    // replacing FlutterView, which we don't own. Instead, install a child
    // NSView over the content that forwards the drop. This is the standard
    // pattern desktop_drop takes too.)
    let overlay = DropOverlay(onDrop: onDrop)
    overlay.frame = view.bounds
    overlay.autoresizingMask = [.width, .height]
    view.addSubview(overlay)
    overlay.registerForDraggedTypes(types)
  }
}

/// Transparent NSView on top of the Flutter view that handles file/image/URL drops
/// and otherwise lets every mouse / scroll event through to the view below.
final class DropOverlay: NSView {
  private let onDrop: ([String], [String], CGPoint?) -> Void

  init(onDrop: @escaping ([String], [String], CGPoint?) -> Void) {
    self.onDrop = onDrop
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError() }

  // (events pass through: this view handles only drag-and-drop)
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    canAccept(sender) ? .copy : []
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    canAccept(sender) ? .copy : []
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let (paths, urls) = extractPayload(sender)
    if paths.isEmpty && urls.isEmpty { return false }
    let local = convert(sender.draggingLocation, from: nil)
    // Convert AppKit bottom-left origin to Flutter top-left logical coordinates.
    let flutterPoint = CGPoint(x: local.x, y: max(0, bounds.height - local.y))
    onDrop(paths, urls, flutterPoint)
    return true
  }

  private func canAccept(_ sender: NSDraggingInfo) -> Bool {
    let pb = sender.draggingPasteboard
    if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
      return true
    }
    if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
      return true
    }
    if let url = pb.string(forType: .URL), url.hasPrefix("http") {
      return true
    }
    return false
  }

  private func extractPayload(_ sender: NSDraggingInfo) -> ([String], [String]) {
    let pb = sender.draggingPasteboard
    var paths: [String] = []
    var webUrls: [String] = []
    if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
      for u in urls where u.isFileURL { paths.append(u.path) }
    }
    if paths.isEmpty {
      if let png = pb.data(forType: .png), let p = PasteboardFiles.writeTemp(png, ext: "png") {
        paths.append(p)
      } else if let tiff = pb.data(forType: .tiff) {
        if let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           let p = PasteboardFiles.writeTemp(png, ext: "png") {
          paths.append(p)
        } else if let p = PasteboardFiles.writeTemp(tiff, ext: "tiff") {
          paths.append(p)
        }
      }
    }
    if let raw = pb.string(forType: .URL), raw.hasPrefix("http") {
      webUrls.append(raw)
    }
    return (paths, webUrls)
  }
}

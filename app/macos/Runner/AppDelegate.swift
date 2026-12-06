import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override init() {
    super.init()
    Self.configureBundledGStreamer()
  }

  private static func configureBundledGStreamer() {
    guard let gstDir = Bundle.main.resourceURL?.appendingPathComponent("gstreamer-1.0").path else {
      return
    }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: gstDir, isDirectory: &isDir), isDir.boolValue else {
      return
    }
    // Point GStreamer at bundled plugins and disable external gst-plugin-scanner to prevent host libgstreamer double-load.
    setenv("GST_PLUGIN_PATH_1_0", gstDir, 1)
    setenv("GST_PLUGIN_SYSTEM_PATH_1_0", gstDir, 1)
    setenv("GST_REGISTRY_FORK", "no", 1)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter { $0.isFileURL }.map { $0.path }
    if !paths.isEmpty {
      PasteboardFiles.deliverOpenedFiles(paths)
    }
  }
}

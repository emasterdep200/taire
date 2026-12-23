import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    self.delegate = self

    super.awakeFromNib()
  }

  /// Closing the window quits the app, but the app may ask first (processes
  /// still running). By default AppKit closes the window before asking: the
  /// question was left unseen and Taire stayed alive with no window. Quit
  /// instead, with the window still open; it goes away with the process.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    NSApp.terminate(sender)
    return false
  }
}

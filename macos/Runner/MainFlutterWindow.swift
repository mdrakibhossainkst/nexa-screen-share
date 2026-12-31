import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    NexaScreenSharePlugin.launchBreadcrumb("MainFlutterWindow.awakeFromNib")
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    // Always open fully on screen and centred, so the left navigation
    // rail is never clipped off the edge on smaller displays.
    if let visible = (self.screen ?? NSScreen.main)?.visibleFrame {
      let width = min(1180, visible.width - 40)
      let height = min(760, visible.height - 40)
      let frame = NSRect(
        x: visible.midX - width / 2,
        y: visible.midY - height / 2,
        width: width,
        height: height)
      self.setFrame(frame, display: true)
    }
    self.contentMinSize = NSSize(width: 900, height: 600)

    RegisterGeneratedPlugins(registry: flutterViewController)
    NexaScreenSharePlugin.register(with: flutterViewController.engine)

    super.awakeFromNib()
  }

  // Close button / Cmd+W hides the window; the app keeps running in the
  // background. Real quit only from the menu bar icon.
  override func close() {
    if NexaScreenSharePlugin.allowQuit {
      super.close()
    } else {
      orderOut(nil)
    }
  }
}

import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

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

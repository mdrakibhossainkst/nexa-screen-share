import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {

  override func applicationDidFinishLaunching(_ notification: Notification) {
    NexaScreenSharePlugin.launchBreadcrumb("applicationDidFinishLaunching")
    super.applicationDidFinishLaunching(notification)
    NexaScreenSharePlugin.installMenuBarIcon()
    // Never rely only on Dart/window_manager to reveal the window: if the
    // engine or Dart startup stalls on an old Mac, a visible window (even
    // blank) proves the process launched instead of looking dead in Dock.
    NexaScreenSharePlugin.showMainWindow()
    NexaScreenSharePlugin.launchBreadcrumb("window shown, menu bar installed")
  }

  override func applicationShouldTerminate(
    _ sender: NSApplication
  ) -> NSApplication.TerminateReply {
    if NexaScreenSharePlugin.shouldAllowTerminate() {
      return .terminateNow
    }
    NexaScreenSharePlugin.hideMainWindow()
    return .terminateCancel
  }

  override func applicationShouldTerminateAfterLastWindowClosed(
    _ sender: NSApplication
  ) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      NexaScreenSharePlugin.showMainWindow()
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(
    _ app: NSApplication
  ) -> Bool {
    return true
  }
}

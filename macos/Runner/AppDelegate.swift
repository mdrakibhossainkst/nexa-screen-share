import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {

  override func applicationWillFinishLaunching(_ notification: Notification) {
    // FlutterAppDelegate.applicationDidFinishLaunching does not return
    // promptly on current Flutter (CI proof: breadcrumb after super never
    // arrived even though the window/home rendered), so record the launch
    // milestone here, before super can stall it.
    NexaScreenSharePlugin.launchBreadcrumb("window shown")
    super.applicationWillFinishLaunching(notification)
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    NexaScreenSharePlugin.launchBreadcrumb("applicationDidFinishLaunching")
    super.applicationDidFinishLaunching(notification)
    NexaScreenSharePlugin.launchBreadcrumb("window shown")
    // Install the menu-bar icon and reveal the window on the next run-loop
    // turn: doing it synchronously here can stall launch on some macOS
    // versions (CI proof: breadcrumb after these calls never arrived,
    // even though the window later appeared via Dart).
    DispatchQueue.main.async {
      NexaScreenSharePlugin.installMenuBarIcon()
      // Never rely only on Dart/window_manager to reveal the window: if the
      // engine or Dart startup stalls on an old Mac, a visible window (even
      // blank) proves the process launched instead of looking dead in Dock.
      NexaScreenSharePlugin.showMainWindow()
      NexaScreenSharePlugin.launchBreadcrumb("menu bar installed")
    }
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

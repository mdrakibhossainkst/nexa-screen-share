#pragma once

// Nexa Screen Share — Windows native bridge.
//
// Channel contract (must match the Dart side exactly):
//   MethodChannel : "nexa/screen_share"
//   EventChannel  : "nexa/screen_share/events"
//
// Call RegisterNexaScreenShare() once from FlutterWindow::OnCreate(),
// after RegisterPlugins(), on the platform (UI) thread. See NOTES.md
// for the exact integration steps.

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace flutter {
class BinaryMessenger;
}  // namespace flutter

// Registers the method channel and the event channel on |messenger|.
// |hwnd| is the Flutter window handle (FlutterWindow::GetHandle()).
// Safe to call only once; a second call is ignored (the handle is kept
// up to date). The channels live for the lifetime of the process.
void RegisterNexaScreenShare(flutter::BinaryMessenger* messenger, HWND hwnd);

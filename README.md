# Nexa Screen Share

Share and control screens **with sound** between mobile, Windows and Mac on the
same network — at the screen's original resolution.

A product of [Nexa Software Hub](https://nexasoftwarehub.pages.dev/).
Making everyday work easier.

## What it does

- **Find devices by name** — every device with the app open on the same
  network shows up in the list. Tap one and the other device gets a connect
  request.
- **Accept only the first time** — after you accept once, that trusted device
  connects directly. Remove it any time in Settings and it will ask again.
- **QR code connects directly** — scan the code on the other device and you
  are in, no accept prompt. The code changes every minute, so an old photo
  of it will not work.
- **Screen + sound** — the other device's screen and audio come to your
  phone and play there. Mobile-to-mobile works too.
- **Original quality** — the picture comes at the screen's real resolution.
  Quality is never lowered silently; if the network is weak the app tells
  you and you choose Balanced or Smooth yourself.
- **Two-way live control** — mouse movement and work on the desktop show
  live on the phone; tap = click, long-press = right click, scroll and
  keyboard typing from the phone work on the desktop.
- **Multiple displays** — switch between displays, or place them side by
  side / stacked and drag them into your own arrangement. Double-tap a
  display to see it full screen.
- **Runs in the background on desktop** — closing the window or quitting
  from the Dock/taskbar keeps it running with only the menu bar (Mac) or
  tray (Windows) icon; it quits only from that icon and starts by itself
  when the computer turns on.
- **Dark and light** — follows the device automatically, dark by default,
  changeable in Settings.
- **Clipboard sync, auto-reconnect**, and a clear sharing indicator with a
  one-tap Stop.
- **Updates inside the app** — checks on open, shows what's new, downloads
  with progress and installs. Report a problem from inside the app.

No account, no login, nothing leaves your own network in this version.

## Download

**Latest version: 0.1.2** — https://github.com/mdrakibhossainkst/nexa-screen-share/releases/latest

- Android: `Nexa-Screen-Share-0.1.2.apk`
- Windows: `Nexa-Screen-Share-0.1.2-Setup.exe` (or the `.zip`)
- Mac (Universal, Intel + Apple silicon): `Nexa-Screen-Share-0.1.2-Mac-Universal.dmg`

Or download from the website: https://nexascreenshare.pages.dev/

New in 0.1.2: the Mac app opens on older Macs too, Android updates install
directly over the previous version (uninstall 0.1.0/0.1.1 once, then install
0.1.2), and opening the app shows the update popup with a notification.

## Screenshots

<p>
  <img src="screenshots/android.png" alt="Nexa Screen Share on Android" width="260">
  <img src="screenshots/windows.png" alt="Nexa Screen Share on Windows" width="560">
</p>

Android settings and the Windows home screen. Mac looks the same as Windows.

## Security

Every device has its own identity key. The first connection asks for Accept,
and that creates trust: later, a trusted device must prove it holds the same
key — just claiming a name or ID is not enough. Each session then uses a fresh
X25519 key exchange and ChaCha20-Poly1305 authenticated encryption, so the
screen, sound, control and clipboard all travel sealed on your own network.
QR codes carry a one-time token and the device key fingerprint, old QR codes
stop working, replayed or tampered messages are rejected, and repeated
connection attempts are rate-limited.

## Platforms

- Android (phone and tablet)
- Windows 10/11 64-bit
- macOS (one Universal build for Intel and Apple Silicon)

## How to use

1. Install Nexa Screen Share on both devices and open it.
2. Keep both on the same Wi-Fi network.
3. Tap the device name, or scan its QR code.
4. The first time, accept on the other device. After that it just connects.

On Android, controlling the phone from another device needs the
"Nexa Screen Share control" accessibility service switched on once in
Settings. Some apps (banking, DRM video) block their sound or screen from
being captured — that is an Android rule.

On Mac, allow Screen Recording (and Accessibility for control) when macOS
asks, in System Settings → Privacy & Security.

## Building from source

This is open source under the MIT licence. It is a Flutter app with native
capture/control code per platform (Kotlin on Android, C++ on Windows,
Swift on macOS).

```bash
python3 tools/decode_assets.py   # restore binary icons/assets from .b64
flutter pub get
flutter run                      # or build apk / windows / macos
```

Binary assets are stored as base64 text (`*.b64`) so the repository stays
text-only; the decode script restores them before building. GitHub Actions
builds the Android APK, the Windows installer and the Mac Universal DMG on
every push; tagged builds become a draft release.

## Nexa Software Hub

<p align="center">
  <a href="https://nexasoftwarehub.pages.dev/"><img src="https://raw.githubusercontent.com/mdrakibhossainkst/nexa-keyboard/main/assets/nexa-software-hub.png" width="96" alt="Nexa Software Hub logo"></a><br>
  <b><a href="https://nexasoftwarehub.pages.dev/">Nexa Software Hub</a></b> — Making everyday work easier.<br>
  <sub><a href="https://nexasoftwarehub.pages.dev/">nexasoftwarehub.pages.dev</a></sub>
</p>

<br>

<p align="center">
  <img src="https://raw.githubusercontent.com/mdrakibhossainkst/nexa-keyboard/main/assets/developer.png" width="80" alt="Md. Rakib Hossain"><br>
  <sub>Developed by</sub><br><b>Md. Rakib Hossain</b>
</p>

<p align="center"><sub>© 2026 Md. Rakib Hossain. All rights reserved. · <a href="LICENSE">License</a></sub></p>

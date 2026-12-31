//
//  NexaScreenSharePlugin.swift
//  Nexa Screen Share — macOS native side (Flutter, embedded in Runner)
//
//  Channel contract (do not rename):
//    MethodChannel : "nexa/screen_share"
//    EventChannel  : "nexa/screen_share/events"
//
//  Requires macOS 13.0+ (ScreenCaptureKit system-audio capture).
//  No external dependencies: AppKit, FlutterMacOS, ScreenCaptureKit,
//  AVFoundation, CoreImage, ImageIO, ServiceManagement only.
//
//  Integration: see NOTES.md next to this file. Short version —
//  add this file to the Runner target, then in MainFlutterWindow.swift:
//
//      NexaScreenSharePlugin.register(with: flutterViewController.engine)
//

import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import FlutterMacOS
import Foundation
import ImageIO
import QuartzCore
import ScreenCaptureKit
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Plugin

public final class NexaScreenSharePlugin: NSObject {

    // MARK: Shared state used by AppDelegate (see NOTES.md)

    /// The one live instance. Retained here so the channels, streams and
    /// menu-bar item survive for the whole life of the app.
    public private(set) static var shared: NexaScreenSharePlugin?

    /// Quit gate. `false` (default) means Dock Quit / Cmd+Q only hide the
    /// window and the app keeps running in the background. It becomes
    /// `true` only from the menu-bar Quit item, from Dart via
    /// `setAllowQuit`, or for a system logout/shutdown/restart.
    /// AppDelegate reads this in `applicationShouldTerminate`.
    public static var allowQuit = false

    /// True when the pending quit came from macOS itself (logout, restart,
    /// shutdown). Those must never be blocked, otherwise the user could
    /// not log out while Nexa Screen Share is running in the background.
    public static func isSystemQuitEvent() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        // kAEQuitReason ('why?') carries kAELogOut ('logo'),
        // kAEShutDown ('shut') or kAERestart ('rest') for system quits.
        // Raw FourCharCodes are used so this does not depend on Carbon
        // symbol availability in Swift.
        func fourCC(_ s: String) -> UInt32 {
            s.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        guard let reason = event.attributeDescriptor(forKeyword: fourCC("why?")) else {
            return false
        }
        let code = reason.enumCodeValue
        return code == fourCC("logo") || code == fourCC("shut") || code == fourCC("rest")
    }

    /// One-line answer for AppDelegate.applicationShouldTerminate.
    public static func shouldAllowTerminate() -> Bool {
        allowQuit || isSystemQuitEvent()
    }

    // MARK: Registration

    /// Register with a plugin registrar (the form a real Flutter plugin
    /// would use).
    public static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = NexaScreenSharePlugin(messenger: registrar.messenger)
        shared = plugin
    }

    /// Register straight from the engine / registry, which is what
    /// MainFlutterWindow has at hand:
    /// `NexaScreenSharePlugin.register(with: flutterViewController.engine)`
    public static func register(with registry: FlutterPluginRegistry) {
        register(with: registry.registrar(forPlugin: "NexaScreenSharePlugin"))
    }

    // MARK: Channels

    private let methodChannel: FlutterMethodChannel
    private let eventChannel: FlutterEventChannel
    private var eventSink: FlutterEventSink?

    // MARK: Capture state

    private struct CaptureSettings {
        var quality: Int = 70      // JPEG quality 1...100
        var fps: Int = 30          // frames per second cap
        var scale: Double = 1.0    // 1.0 = full native pixel resolution
        var audio: Bool = false
    }

    private var settings = CaptureSettings()
    private let captureQueue = DispatchQueue(label: "com.nexa.screenshare.capture",
                                             qos: .userInteractive)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// One SCStream per display. Keyed by CGDirectDisplayID.
    private var streams: [CGDirectDisplayID: Any] = [:] // values are SCStream (macOS 13+)
    private var streamPixelSizes: [CGDirectDisplayID: (width: Int, height: Int)] = [:]
    private var lastFrameTime: [CGDirectDisplayID: CFTimeInterval] = [:]
    private var isCapturing = false
    /// Guards streams / lastFrameTime / settings, which are touched from
    /// both the main queue and the capture queue.
    private let stateLock = NSLock()
    /// Bumped on every start/stop so a slow async start cannot resurrect
    /// streams after the user already stopped capture.
    private var captureGeneration = 0

    // MARK: Control state

    private var pressedButtons: Set<Int> = []   // 0 = left, 1 = right, 2 = middle
    // Double/triple-click detection: macOS apps read clickState, so two
    // quick taps at the same place must report 2, not 1 twice.
    private var lastClickTime: CFTimeInterval = 0
    private var lastClickPoint = CGPoint.zero
    private var lastClickButton = -1
    private var clickCount = 0
    private var didPromptAccessibility = false

    // MARK: Audio playback state

    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var playbackFormat: AVAudioFormat?
    private var isPlayingAudio = false
    /// Frames scheduled but not yet played; used to drop audio instead of
    /// letting latency grow without bound on a slow network.
    private var pendingPlaybackFrames = 0
    private let playbackLock = NSLock()

    // MARK: Menu bar

    private var statusItem: NSStatusItem?

    // MARK: Init

    private init(messenger: FlutterBinaryMessenger) {
        methodChannel = FlutterMethodChannel(name: "nexa/screen_share",
                                             binaryMessenger: messenger)
        eventChannel = FlutterEventChannel(name: "nexa/screen_share/events",
                                           binaryMessenger: messenger)
        super.init()
        methodChannel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
        eventChannel.setStreamHandler(self)
        audioEngine.attach(playerNode)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(audioEngineConfigurationChanged),
            name: .AVAudioEngineConfigurationChange,
            object: audioEngine)
        // Tell Dart when displays are plugged/unplugged/mode-changed so it
        // can restart capture with the new display list.
        CGDisplayRegisterReconfigurationCallback(
            displayReconfigurationCallback,
            Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        CGDisplayRemoveReconfigurationCallback(
            displayReconfigurationCallback,
            Unmanaged.passUnretained(self).toOpaque())
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Event helper (always delivered on the main queue)

    private func sendEvent(_ event: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(event)
        }
    }

    private func sendError(_ message: String) {
        sendEvent(["kind": "error", "message": message])
    }

    // MARK: Method dispatch

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {

        case "getDisplays":
            result(Self.displays())

        case "startCapture":
            settings.quality = Self.clampQuality(Self.intArg(args, "quality") ?? settings.quality)
            settings.fps = Self.clampFps(Self.intArg(args, "fps") ?? settings.fps)
            settings.scale = Self.clampScale(Self.doubleArg(args, "scale") ?? settings.scale)
            settings.audio = Self.boolArg(args, "audio") ?? settings.audio
            startCapture(result: result)

        case "stopCapture":
            stopCapture(reason: "stopped")
            result(true)

        case "setCaptureQuality":
            if let q = Self.intArg(args, "quality") { settings.quality = Self.clampQuality(q) }
            if let f = Self.intArg(args, "fps") { settings.fps = Self.clampFps(f) }
            if let s = Self.doubleArg(args, "scale") { settings.scale = Self.clampScale(s) }
            applySettingsToRunningStreams()
            result(true)

        case "injectControl":
            result(injectControl(args))

        case "playAudio":
            let sampleRate = Self.doubleArg(args, "sampleRate") ?? 48_000
            let channels = Self.intArg(args, "channels") ?? 2
            result(startAudioPlayback(sampleRate: sampleRate, channels: channels))

        case "feedAudio":
            if let typed = args["pcm"] as? FlutterStandardTypedData {
                feedAudio(typed.data)
                result(true)
            } else {
                result(false)
            }

        case "stopAudio":
            stopAudioPlayback()
            result(true)

        case "getDeviceName":
            result(Host.current().localizedName ?? ProcessInfo.processInfo.hostName)

        case "checkIntegrity":
            result(Self.integrity())

        case "setAllowQuit":
            Self.allowQuit = Self.boolArg(args, "allow") ?? false
            result(true)

        // ---- Extra helpers (not in the core contract, safe to ignore) ----

        case "quitApp":
            // The only Dart-side way to really quit: opens the quit gate
            // and terminates. Used e.g. before installing an update.
            Self.allowQuit = true
            DispatchQueue.main.async { NSApp.terminate(nil) }
            result(true)

        case "checkPermissions":
            result([
                "screenRecording": CGPreflightScreenCaptureAccess(),
                "accessibility": AXIsProcessTrusted(),
            ])

        case "requestScreenRecordingPermission":
            result(CGRequestScreenCaptureAccess())

        case "requestAccessibilityPermission":
            result(promptAccessibility())

        case "setLaunchAtLogin":
            result(setLaunchAtLogin(Self.boolArg(args, "enabled") ?? false))

        case "getLaunchAtLogin":
            result(launchAtLoginEnabled())

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: Argument helpers (Dart numbers arrive as NSNumber)

    private static func intArg(_ args: [String: Any], _ key: String) -> Int? {
        (args[key] as? NSNumber)?.intValue
    }

    private static func doubleArg(_ args: [String: Any], _ key: String) -> Double? {
        (args[key] as? NSNumber)?.doubleValue
    }

    private static func boolArg(_ args: [String: Any], _ key: String) -> Bool? {
        (args[key] as? NSNumber)?.boolValue
    }

    private static func clampQuality(_ q: Int) -> Int { min(100, max(1, q)) }
    private static func clampFps(_ f: Int) -> Int { min(60, max(1, f)) }
    /// scale is capped at 1.0: 1.0 already means every native pixel.
    private static func clampScale(_ s: Double) -> Double { min(1.0, max(0.1, s)) }

    // MARK: Displays

    /// [{id, name, width, height, x, y, primary, scaleFactor,
    ///   pointWidth, pointHeight}]
    /// width/height are real pixels (Retina included). x/y are the
    /// display origin in points in the global CG coordinate space
    /// (top-left origin), which is what injectControl maps onto.
    private static func displays() -> [[String: Any]] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return []
        }
        let mainID = CGMainDisplayID()
        return ids.prefix(Int(count)).map { id in
            let bounds = CGDisplayBounds(id) // points
            let pixelWidth = Int(CGDisplayPixelsWide(id))
            let pixelHeight = Int(CGDisplayPixelsHigh(id))
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                    as? NSNumber)?.uint32Value == id
            }
            return [
                "id": Int(id),
                "name": screen?.localizedName ?? "Display \(id)",
                "width": pixelWidth,
                "height": pixelHeight,
                "x": Double(bounds.origin.x),
                "y": Double(bounds.origin.y),
                "primary": id == mainID,
                // Extra, Dart may ignore:
                "scaleFactor": bounds.width > 0
                    ? Double(pixelWidth) / Double(bounds.width) : 1.0,
                "pointWidth": Double(bounds.width),
                "pointHeight": Double(bounds.height),
            ]
        }
    }

    private func handleDisplaysChanged(_ flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.beginConfigurationFlag) { return }
        sendEvent(["kind": "displaysChanged"])
    }

    // MARK: Integrity

    private static func integrity() -> [String: Any] {
        let expected = "com.nexa.screenshare"
        let actual = Bundle.main.bundleIdentifier ?? ""
        if actual == expected {
            return ["ok": true, "reason": ""]
        }
        return ["ok": false,
                "reason": "bundle identifier mismatch: \(actual)"]
    }
}

// C callback for display reconfiguration; userInfo is the plugin.
private func displayReconfigurationCallback(
    _ display: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let plugin = Unmanaged<NexaScreenSharePlugin>
        .fromOpaque(userInfo).takeUnretainedValue()
    plugin.handleDisplaysChangedFromCallback(flags)
}

extension NexaScreenSharePlugin {
    fileprivate func handleDisplaysChangedFromCallback(_ flags: CGDisplayChangeSummaryFlags) {
        handleDisplaysChanged(flags)
    }
}

// MARK: - Event channel

extension NexaScreenSharePlugin: FlutterStreamHandler {
    public func onListen(withArguments arguments: Any?,
                         eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }
}

// MARK: - Screen capture (ScreenCaptureKit)

extension NexaScreenSharePlugin {

    private func startCapture(result: @escaping FlutterResult) {
        guard #available(macOS 13.0, *) else {
            sendError("Screen capture needs macOS 13 or newer.")
            result(false)
            return
        }
        // Screen Recording permission (TCC). Without it SCStream would
        // deliver a black/empty picture, so ask up front and tell Dart.
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
            sendError("Screen Recording permission is not granted. "
                + "Allow Nexa Screen Share in System Settings > Privacy & "
                + "Security > Screen Recording, then start sharing again.")
            result(false)
            return
        }
        // Restart cleanly if capture was already running.
        stopStreams(sendEvent: false)
        captureGeneration += 1
        let generation = captureGeneration
        let currentSettings = settings

        SCShareableContent.getExcludingDesktopWindows(false,
                                                     onScreenWindowsOnly: true) {
            [weak self] content, error in
            // Everything below touches capture state: main queue only.
            DispatchQueue.main.async {
            guard let self else { result(false); return }
            if let error {
                self.sendError("Could not list displays: \(error.localizedDescription)")
                result(false)
                return
            }
            guard let content, !content.displays.isEmpty else {
                self.sendError("No display found to capture.")
                result(false)
                return
            }
            // Audio is taken from the primary display's stream only, so
            // multi-monitor setups do not send the same sound twice.
            let primaryID = content.displays.contains { $0.displayID == CGMainDisplayID() }
                ? CGMainDisplayID() : content.displays[0].displayID
            var pending = content.displays.count
            var anyStarted = false
            var firstError: String?

            for display in content.displays {
                let displayID = display.displayID
                let pixelWidth = Int(CGDisplayPixelsWide(displayID))
                let pixelHeight = Int(CGDisplayPixelsHigh(displayID))
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = Self.streamConfiguration(
                    pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                    settings: currentSettings,
                    withAudio: currentSettings.audio && displayID == primaryID)
                let stream = SCStream(filter: filter, configuration: config,
                                      delegate: self)
                do {
                    try stream.addStreamOutput(self, type: .screen,
                                               sampleHandlerQueue: self.captureQueue)
                    if currentSettings.audio && displayID == primaryID {
                        try stream.addStreamOutput(self, type: .audio,
                                                   sampleHandlerQueue: self.captureQueue)
                    }
                } catch {
                    firstError = firstError ?? error.localizedDescription
                    pending -= 1
                    if pending == 0 {
                        self.finishStart(generation: generation,
                                         anyStarted: anyStarted,
                                         firstError: firstError, result: result)
                    }
                    continue
                }
                self.streams[displayID] = stream
                self.streamPixelSizes[displayID] = (pixelWidth, pixelHeight)
                stream.startCapture { [weak self] startError in
                    guard let self else { return }
                    DispatchQueue.main.async {
                        if let startError {
                            firstError = firstError ?? startError.localizedDescription
                            self.streams[displayID] = nil
                            self.streamPixelSizes[displayID] = nil
                        } else {
                            anyStarted = true
                        }
                        pending -= 1
                        if pending == 0 {
                            self.finishStart(generation: generation,
                                             anyStarted: anyStarted,
                                             firstError: firstError,
                                             result: result)
                        }
                    }
                }
            }
            }
        }
    }

    private func finishStart(generation: Int, anyStarted: Bool,
                             firstError: String?,
                             result: @escaping FlutterResult) {
        // A stop (or a newer start) happened while we were starting:
        // tear down whatever came up and report failure.
        if generation != captureGeneration {
            stopStreams(sendEvent: false)
            result(false)
            return
        }
        isCapturing = anyStarted
        if !anyStarted {
            sendError("Screen capture could not start"
                + (firstError.map { ": \($0)" } ?? "."))
        }
        result(anyStarted)
    }

    @available(macOS 13.0, *)
    private static func streamConfiguration(pixelWidth: Int, pixelHeight: Int,
                                            settings: CaptureSettings,
                                            withAudio: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        // scale = 1.0 -> full native pixel resolution, nothing shrunk.
        config.width = max(2, Int((Double(pixelWidth) * settings.scale).rounded()))
        config.height = max(2, Int((Double(pixelHeight) * settings.scale).rounded()))
        config.minimumFrameInterval = CMTime(value: 1,
                                             timescale: CMTimeScale(settings.fps))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = true
        config.queueDepth = 3 // small queue = low latency, frames drop not pile up
        config.capturesAudio = withAudio
        if withAudio {
            config.sampleRate = 48_000
            config.channelCount = 2
            // Do not capture our own playback, or the received sound
            // would echo back to the other side.
            config.excludesCurrentProcessAudio = true
        }
        return config
    }

    private func stopCapture(reason: String) {
        let wasCapturing = isCapturing
        stopStreams(sendEvent: false)
        if wasCapturing {
            sendEvent(["kind": "captureStopped", "reason": reason])
        }
    }

    private func stopStreams(sendEvent: Bool) {
        captureGeneration += 1
        isCapturing = false
        stateLock.lock()
        lastFrameTime.removeAll()
        stateLock.unlock()
        stateLock.lock()
        let running = streams
        streams.removeAll()
        streamPixelSizes.removeAll()
        stateLock.unlock()
        if #available(macOS 13.0, *) {
            for (_, value) in running {
                (value as? SCStream)?.stopCapture { _ in }
            }
        }
        if sendEvent {
            self.sendEvent(["kind": "captureStopped", "reason": "stopped"])
        }
    }

    private func applySettingsToRunningStreams() {
        guard isCapturing, #available(macOS 13.0, *) else { return }
        let primaryID = CGMainDisplayID()
        stateLock.lock()
        let current = streams
        let sizes = streamPixelSizes
        stateLock.unlock()
        for (displayID, value) in current {
            guard let stream = value as? SCStream,
                  let size = sizes[displayID] else { continue }
            let config = Self.streamConfiguration(
                pixelWidth: size.width, pixelHeight: size.height,
                settings: settings,
                withAudio: settings.audio && displayID == primaryID)
            stream.updateConfiguration(config) { [weak self] error in
                if let error {
                    self?.sendError("Could not apply capture settings: "
                        + error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - SCStream output / delegate

@available(macOS 13.0, *)
extension NexaScreenSharePlugin: SCStreamOutput, SCStreamDelegate {

    public func stream(_ stream: SCStream,
                       didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                       of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        switch type {
        case .screen:
            handleVideoFrame(sampleBuffer, from: stream)
        case .audio:
            handleAudioBuffer(sampleBuffer)
        @unknown default:
            break
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Drop the dead stream; if none are left, capture is over.
            self.stateLock.lock()
            self.streams = self.streams.filter { ($0.value as? SCStream) !== stream }
            let empty = self.streams.isEmpty
            self.stateLock.unlock()
            if empty && self.isCapturing {
                self.isCapturing = false
                self.sendEvent(["kind": "captureStopped",
                                "reason": error.localizedDescription])
            }
            self.sendError("Capture stopped: \(error.localizedDescription)")
        }
    }

    private func displayID(for stream: SCStream) -> CGDirectDisplayID? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return streams.first { ($0.value as? SCStream) === stream }?.key
    }

    private func handleVideoFrame(_ sampleBuffer: CMSampleBuffer, from stream: SCStream) {
        // Only complete frames carry a new picture; idle/blank frames
        // would waste bandwidth re-sending the same screen.
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
                sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let statusRaw = attachments[SCStreamFrameInfo.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let displayID = displayID(for: stream)
        else { return }

        // fps throttle (minimumFrameInterval already caps the stream;
        // this guards against bursts after a stall).
        let now = CACurrentMediaTime()
        stateLock.lock()
        let fps = settings.fps
        let quality = settings.quality
        let last = lastFrameTime[displayID]
        if last == nil || now - last! >= (1.0 / Double(fps)) * 0.9 {
            lastFrameTime[displayID] = now
        }
        stateLock.unlock()
        if let last, now - last < (1.0 / Double(fps)) * 0.9 {
            return
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard let jpeg = encodeJPEG(pixelBuffer, quality: quality) else {
            return
        }
        sendEvent([
            "kind": "video",
            "displayId": Int(displayID),
            "width": width,
            "height": height,
            "jpeg": FlutterStandardTypedData(bytes: jpeg),
        ])
    }

    private func encodeJPEG(_ pixelBuffer: CVPixelBuffer, quality: Int) -> Data? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent)
        else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
                data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: Double(quality) / 100.0,
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// ScreenCaptureKit delivers Float32 audio (usually non-interleaved);
    /// the wire format is PCM16 interleaved, so convert here.
    private func handleAudioBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(
                formatDescription)?.pointee
        else { return }
        let channels = Int(asbd.mChannelsPerFrame)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard channels > 0, frames > 0 else { return }

        // AudioBufferList with room for one buffer per channel.
        let listSize = MemoryLayout<AudioBufferList>.size
            + max(0, channels - 1) * MemoryLayout<AudioBuffer>.size
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: listSize,
            alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPointer = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPointer,
            bufferListSize: listSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer)
        guard status == noErr else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(listPointer)
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isNonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        var pcm = Data(count: frames * channels * MemoryLayout<Int16>.size)

        pcm.withUnsafeMutableBytes { (outRaw: UnsafeMutableRawBufferPointer) in
            guard let out = outRaw.baseAddress?
                .bindMemory(to: Int16.self, capacity: frames * channels)
            else { return }
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let sample: Float
                    if isFloat {
                        if isNonInterleaved, channel < buffers.count,
                           let data = buffers[channel].mData {
                            sample = data.bindMemory(to: Float.self,
                                                     capacity: frames)[frame]
                        } else if let data = buffers.first?.mData {
                            sample = data.bindMemory(
                                to: Float.self,
                                capacity: frames * channels)[frame * channels + channel]
                        } else {
                            sample = 0
                        }
                    } else if asbd.mBitsPerChannel == 16 {
                        if isNonInterleaved, channel < buffers.count,
                           let data = buffers[channel].mData {
                            sample = Float(data.bindMemory(
                                to: Int16.self, capacity: frames)[frame]) / 32768.0
                        } else if let data = buffers.first?.mData {
                            sample = Float(data.bindMemory(
                                to: Int16.self,
                                capacity: frames * channels)[frame * channels + channel]) / 32768.0
                        } else {
                            sample = 0
                        }
                    } else {
                        sample = 0
                    }
                    let clamped = min(1.0, max(-1.0, sample))
                    out[frame * channels + channel] = Int16(clamped * 32767.0)
                }
            }
        }

        sendEvent([
            "kind": "audio",
            "pcm": FlutterStandardTypedData(bytes: pcm),
            "sampleRate": Int(asbd.mSampleRate),
            "channels": channels,
        ])
    }
}

// MARK: - Remote control injection (CGEvent)
//
// Needs the Accessibility permission (System Settings > Privacy &
// Security > Accessibility). Without it CGEvent.post silently does
// nothing, so every call checks first and asks once.

extension NexaScreenSharePlugin {

    @discardableResult
    fileprivate func promptAccessibility() -> Bool {
        if AXIsProcessTrusted() { return true }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// args: {type, displayId, x (0...1), y (0...1), button, delta,
    ///        key, text}
    /// button: 0 = left, 1 = right, 2 = middle (also accepts
    /// "left"/"right"/"middle"). delta: number = vertical scroll,
    /// positive = scroll down (web convention); or {x, y} / {dx, dy}.
    fileprivate func injectControl(_ args: [String: Any]) -> Bool {
        guard let type = args["type"] as? String else { return false }
        if !AXIsProcessTrusted() {
            if !didPromptAccessibility {
                didPromptAccessibility = true
                _ = promptAccessibility()
            }
            sendError("Accessibility permission is not granted. Allow Nexa "
                + "Screen Share in System Settings > Privacy & Security > "
                + "Accessibility so the other device can control this Mac.")
            return false
        }

        switch type {
        case "move", "down", "up", "scroll":
            guard let point = controlPoint(args) else { return false }
            switch type {
            case "move": return injectMove(to: point)
            case "down": return injectButton(args, at: point, down: true)
            case "up": return injectButton(args, at: point, down: false)
            default: return injectScroll(args, at: point)
            }
        case "key":
            guard let key = args["key"] as? String else { return false }
            let action = (args["action"] as? String)?.lowercased()
            return injectKey(key, action: action)
        case "text":
            guard let text = args["text"] as? String else { return false }
            return injectText(text)
        default:
            return false
        }
    }

    /// x/y are fractions (0...1) of the named display; convert to a
    /// global CG point (top-left origin, points — Retina-safe because
    /// CGDisplayBounds is in points, matching CGEvent coordinates).
    private func controlPoint(_ args: [String: Any]) -> CGPoint? {
        let x = Self.doubleArg(args, "x") ?? 0
        let y = Self.doubleArg(args, "y") ?? 0
        let displayID: CGDirectDisplayID
        if let id = Self.intArg(args, "displayId") {
            displayID = CGDirectDisplayID(id)
        } else {
            displayID = CGMainDisplayID()
        }
        let bounds = CGDisplayBounds(displayID)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        return CGPoint(
            x: bounds.origin.x + CGFloat(min(1, max(0, x))) * bounds.width,
            y: bounds.origin.y + CGFloat(min(1, max(0, y))) * bounds.height)
    }

    private func buttonIndex(_ args: [String: Any]) -> Int {
        if let n = Self.intArg(args, "button") { return min(2, max(0, n)) }
        switch (args["button"] as? String)?.lowercased() {
        case "right": return 1
        case "middle": return 2
        default: return 0
        }
    }

    private func cgButton(_ index: Int) -> CGMouseButton {
        switch index {
        case 1: return .right
        case 2: return .center
        default: return .left
        }
    }

    private func injectMove(to point: CGPoint) -> Bool {
        // While a button is held, a move must be a drag event or apps
        // will not follow the drag (window moving, text selection...).
        let type: CGEventType
        let button: CGMouseButton
        if pressedButtons.contains(0) {
            type = .leftMouseDragged; button = .left
        } else if pressedButtons.contains(1) {
            type = .rightMouseDragged; button = .right
        } else if pressedButtons.contains(2) {
            type = .otherMouseDragged; button = .center
        } else {
            type = .mouseMoved; button = .left
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: point,
                                  mouseButton: button)
        else { return false }
        event.post(tap: .cghidEventTap)
        return true
    }

    private func injectButton(_ args: [String: Any], at point: CGPoint,
                              down: Bool) -> Bool {
        let index = buttonIndex(args)
        let type: CGEventType
        switch (index, down) {
        case (0, true): type = .leftMouseDown
        case (0, false): type = .leftMouseUp
        case (1, true): type = .rightMouseDown
        case (1, false): type = .rightMouseUp
        case (_, true): type = .otherMouseDown
        case (_, false): type = .otherMouseUp
        }
        if down {
            let now = CACurrentMediaTime()
            let near = abs(point.x - lastClickPoint.x) < 5
                && abs(point.y - lastClickPoint.y) < 5
            if index == lastClickButton && near
                && now - lastClickTime < NSEvent.doubleClickInterval {
                clickCount += 1
            } else {
                clickCount = 1
            }
            lastClickTime = now
            lastClickPoint = point
            lastClickButton = index
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                  mouseCursorPosition: point,
                                  mouseButton: cgButton(index))
        else { return false }
        event.setIntegerValueField(.mouseEventClickState,
                                   value: Int64(max(1, clickCount)))
        event.post(tap: .cghidEventTap)
        if down { pressedButtons.insert(index) } else { pressedButtons.remove(index) }
        return true
    }

    private func injectScroll(_ args: [String: Any], at point: CGPoint) -> Bool {
        var deltaX = 0.0
        var deltaY = 0.0
        if let delta = args["delta"] as? [String: Any] {
            deltaX = Self.doubleArg(delta, "x") ?? Self.doubleArg(delta, "dx") ?? 0
            deltaY = Self.doubleArg(delta, "y") ?? Self.doubleArg(delta, "dy") ?? 0
        } else if let delta = Self.doubleArg(args, "delta") {
            deltaY = delta
        }
        if let dx = Self.doubleArg(args, "deltaX") { deltaX = dx }
        if let dy = Self.doubleArg(args, "deltaY") { deltaY = dy }
        if deltaX == 0 && deltaY == 0 { return true }

        // Move first so the scroll lands on the window under the
        // remote cursor, then scroll. Sign: the contract says positive
        // delta = scroll down; CG wheel values are positive = up.
        _ = injectMove(to: point)
        guard let event = CGEvent(scrollWheelEvent2Source: nil,
                                  units: .pixel,
                                  wheelCount: deltaX != 0 ? 2 : 1,
                                  wheel1: Int32(-deltaY.rounded()),
                                  wheel2: Int32(-deltaX.rounded()),
                                  wheel3: 0)
        else { return false }
        event.location = point
        event.post(tap: .cghidEventTap)
        return true
    }

    /// Key names (case-insensitive), combos with "+" such as
    /// "cmd+c", "ctrl+shift+z", "alt+tab". action: "down"/"up" to hold
    /// a key, anything else (or missing) = tap (down + up).
    private func injectKey(_ key: String, action: String?) -> Bool {
        let parts = key.lowercased()
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let main = parts.last, !main.isEmpty else { return false }

        var flags: CGEventFlags = []
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command", "meta", "super", "win": flags.insert(.maskCommand)
            case "ctrl", "control": flags.insert(.maskControl)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            case "fn": flags.insert(.maskSecondaryFn)
            default: return false
            }
        }
        // A bare modifier name ("shift") is a flagsChanged event.
        if parts.count == 1, let modifierFlag = Self.modifierFlags[main],
           let code = Self.keyCodes[main] {
            let isDown = action != "up"
            guard let event = CGEvent(keyboardEventSource: nil,
                                      virtualKey: code, keyDown: isDown)
            else { return false }
            event.type = .flagsChanged
            event.flags = isDown ? modifierFlag : []
            event.post(tap: .cghidEventTap)
            return true
        }
        guard let code = Self.keyCodes[main] else {
            // Unknown key name: if it is a single character, type it.
            if main.count == 1 { return injectText(main) }
            return false
        }
        func post(_ keyDown: Bool) -> Bool {
            guard let event = CGEvent(keyboardEventSource: nil,
                                      virtualKey: code, keyDown: keyDown)
            else { return false }
            event.flags = flags
            event.post(tap: .cghidEventTap)
            return true
        }
        switch action {
        case "down": return post(true)
        case "up": return post(false)
        default: return post(true) && post(false)
        }
    }

    /// Types arbitrary text (Bangla included) via Unicode keyboard
    /// events, chunked so no surrogate pair is split.
    private func injectText(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        var chunk: [UniChar] = []
        func flush() -> Bool {
            guard !chunk.isEmpty else { return true }
            defer { chunk.removeAll(keepingCapacity: true) }
            for keyDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: nil,
                                          virtualKey: 0, keyDown: keyDown)
                else { return false }
                event.keyboardSetUnicodeString(stringLength: chunk.count,
                                               unicodeString: chunk)
                event.post(tap: .cghidEventTap)
            }
            return true
        }
        for scalar in text.unicodeScalars {
            let utf16 = Array(String(scalar).utf16)
            if chunk.count + utf16.count > 20, !flush() { return false }
            chunk.append(contentsOf: utf16)
        }
        return flush()
    }

    private static let modifierFlags: [String: CGEventFlags] = [
        "shift": .maskShift,
        "ctrl": .maskControl, "control": .maskControl,
        "alt": .maskAlternate, "option": .maskAlternate,
        "cmd": .maskCommand, "command": .maskCommand, "meta": .maskCommand,
        "fn": .maskSecondaryFn,
    ]

    /// ANSI virtual key codes (kVK_* values).
    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
        "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22,
        "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40,
        ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "tab": 48, "space": 49, "`": 50,
        "backspace": 51, "delete": 51,
        "escape": 53, "esc": 53,
        "command": 55, "cmd": 55, "meta": 55,
        "shift": 56, "capslock": 57, "caps": 57,
        "option": 58, "alt": 58, "control": 59, "ctrl": 59,
        "rightshift": 60, "rightoption": 61, "rightcontrol": 62,
        "fn": 63,
        "f17": 64, "f18": 79, "f19": 80, "f20": 90,
        "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101,
        "f11": 103, "f13": 105, "f16": 106, "f14": 107, "f10": 109,
        "f12": 111, "f15": 113, "help": 114, "home": 115,
        "pageup": 116, "forwarddelete": 117, "del": 117,
        "f4": 118, "end": 119, "f2": 120, "pagedown": 121,
        "f1": 122, "left": 123, "arrowleft": 123,
        "right": 124, "arrowright": 124,
        "down": 125, "arrowdown": 125,
        "up": 126, "arrowup": 126,
    ]
}

// MARK: - Audio playback (received PCM16)

extension NexaScreenSharePlugin {

    fileprivate func startAudioPlayback(sampleRate: Double, channels: Int) -> Bool {
        let channelCount = AVAudioChannelCount(min(2, max(1, channels)))
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                         sampleRate: sampleRate > 0 ? sampleRate : 48_000,
                                         channels: channelCount,
                                         interleaved: true)
        else { return false }
        if isPlayingAudio, playbackFormat == format { return true }
        stopAudioPlayback()
        playbackFormat = format
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
        do {
            try audioEngine.start()
        } catch {
            sendError("Audio playback could not start: \(error.localizedDescription)")
            return false
        }
        playerNode.play()
        isPlayingAudio = true
        return true
    }

    fileprivate func feedAudio(_ pcm: Data) {
        if !isPlayingAudio {
            // Be forgiving if Dart feeds before calling playAudio.
            guard startAudioPlayback(sampleRate: 48_000, channels: 2) else { return }
        }
        guard let format = playbackFormat else { return }
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return }
        let frames = pcm.count / bytesPerFrame
        guard frames > 0 else { return }

        // Drop instead of queueing forever: more than ~1 second of
        // unplayed audio means the network is ahead of the speaker.
        playbackLock.lock()
        let pending = pendingPlaybackFrames
        playbackLock.unlock()
        if pending > Int(format.sampleRate) { return }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(frames)),
              let channelData = buffer.int16ChannelData
        else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(channelData[0], base, frames * bytesPerFrame)
            }
        }
        playbackLock.lock()
        pendingPlaybackFrames += frames
        playbackLock.unlock()
        playerNode.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.playbackLock.lock()
            self.pendingPlaybackFrames = max(0, self.pendingPlaybackFrames - frames)
            self.playbackLock.unlock()
        }
    }

    fileprivate func stopAudioPlayback() {
        playerNode.stop()
        if audioEngine.isRunning { audioEngine.stop() }
        isPlayingAudio = false
        playbackLock.lock()
        pendingPlaybackFrames = 0
        playbackLock.unlock()
    }

    @objc private func audioEngineConfigurationChanged() {
        // Output device changed (headphones plugged in etc.): the engine
        // stops itself, so restart playback with the same format.
        guard isPlayingAudio, let format = playbackFormat else { return }
        isPlayingAudio = false
        _ = startAudioPlayback(sampleRate: format.sampleRate,
                               channels: Int(format.channelCount))
    }
}

// MARK: - Menu bar icon + launch at login

extension NexaScreenSharePlugin {

    /// Append one line to ~/Library/Logs/NexaScreenShare/launch.log.
    /// Launch diagnosis on old Macs: no log line at all means the process
    /// died before our code ran (dyld/Gatekeeper); "awakeFromNib" without
    /// "window shown" means the Flutter engine/Dart startup stalled.
    public static func launchBreadcrumb(_ message: String) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let line = "\(Date()) macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) \(message)\n"
        NSLog("NexaScreenShare: %@", message)
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NexaScreenShare", isDirectory: true)
        let file = dir.appendingPathComponent("launch.log")
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    /// Installs the menu-bar icon with Open / Quit. Call once from
    /// AppDelegate.applicationDidFinishLaunching. Quit here is the ONLY
    /// normal way to really quit the app (see NOTES.md).
    public static func installMenuBarIcon() {
        shared?.installMenuBarIcon()
    }

    private func installMenuBarIcon() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            // The app's own logo, small, in the menu bar.
            let icon = NSApp.applicationIconImage.copy() as? NSImage
            icon?.size = NSSize(width: 18, height: 18)
            button.image = icon
            button.toolTip = "Nexa Screen Share"
        }
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Nexa Screen Share",
                              action: #selector(menuOpenClicked),
                              keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Nexa Screen Share",
                              action: #selector(menuQuitClicked),
                              keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    @objc private func menuOpenClicked() {
        Self.showMainWindow()
    }

    @objc private func menuQuitClicked() {
        Self.allowQuit = true
        NSApp.terminate(nil)
    }

    /// Bring the (possibly hidden) main window back. Also used from
    /// AppDelegate.applicationShouldHandleReopen (Dock icon click).
    public static func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.canBecomeMain {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Hide every window; the app keeps running in the background.
    public static func hideMainWindow() {
        for window in NSApp.windows {
            window.orderOut(nil)
        }
    }

    fileprivate func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            sendError("Launch at login could not be changed: "
                + error.localizedDescription)
            return false
        }
    }

    fileprivate func launchAtLoginEnabled() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        return SMAppService.mainApp.status == .enabled
    }
}

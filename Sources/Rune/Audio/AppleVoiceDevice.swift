#if os(macOS) || (os(iOS) && !targetEnvironment(macCatalyst))
import AudioToolbox
import CRuneVoice
import Foundation
#if os(macOS)
import CoreAudio
import Dispatch
#else
import AVFoundation
#endif

/// Hardware is acquired only when start() runs. The notification registrations survive a
/// route change, while each restart replaces the VoiceProcessingIO instance and its callbacks.
internal final class AppleVoiceDevice: VoiceDevice, @unchecked Sendable {
    private let streams: VoiceStreams
    private let signal: VoiceSignal
    private var unit: OpaquePointer?
    #if os(macOS)
    private var listeners: [(AudioObjectPropertySelector, AudioObjectPropertyListenerBlock)] = []
    private let queue = DispatchQueue(label: "rune.voice.devices")
    #else
    private var observers: [NSObjectProtocol] = []
    private var active = false
    #endif

    init(streams: VoiceStreams, signal: @escaping VoiceSignal) {
        self.streams = streams
        self.signal = signal
    }

    static var componentAvailable: Bool { rune_voice_unit_available() != 0 }

    static func preflight() throws(VoiceError) {
        if Bundle.main.bundleURL.pathExtension == "app",
           Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") == nil {
            throw .permissionDenied("The app's Info.plist has no NSMicrophoneUsageDescription")
        }
    }

    func start() -> String? {
        if unit != nil { return nil }
        observe()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker])
            try? session.setPreferredSampleRate(Double(streams.sampleRate))
            try session.setActive(true)
            active = true
        } catch {
            return "AVAudioSession activation failed: \(error.localizedDescription)"
        }
        #endif
        var detail = [CChar](repeating: 0, count: 256)
        let capacity = detail.count
        unit = rune_voice_unit_start(streams.raw, streams.sampleRate, streams.channels, &detail, capacity)
        guard unit != nil else {
            stop()
            return detail.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
        return nil
    }

    private func closeUnit() {
        if let unit {
            rune_voice_unit_dispose(unit)
            self.unit = nil
        }
    }

    func stop() {
        closeUnit()
        #if os(iOS)
        if active {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
        #endif
    }

    func rebuild() -> String? {
        closeUnit()
        return start()
    }

    func applyMute(_ muted: Bool) { rune_voice_unit_update(unit) }
    func applyEcho(_ enabled: Bool) { rune_voice_unit_update(unit) }

    func dispose() {
        stop()
        #if os(macOS)
        for (selector, block) in listeners {
            var address = CoreAudioHardware.address(selector)
            AudioObjectRemovePropertyListenerBlock(CoreAudioHardware.system, &address, queue, block)
        }
        listeners.removeAll()
        #else
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        #endif
    }

    deinit { dispose() }

    private func observe() {
        let notify = signal
        #if os(macOS)
        guard listeners.isEmpty else { return }
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = CoreAudioHardware.address(selector)
            let block: AudioObjectPropertyListenerBlock = { _, _ in
                notify(.deviceChanged(now: defaultAudioMonotonicNow()))
            }
            if AudioObjectAddPropertyListenerBlock(CoreAudioHardware.system, &address, queue, block) == noErr {
                listeners.append((selector, block))
            }
        }
        #else
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        func listen(_ name: Notification.Name, _ body: @escaping @Sendable (Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil, using: body))
        }
        listen(AVAudioSession.interruptionNotification) { notification in
            guard let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue else {
                return
            }
            switch type {
            case AVAudioSession.InterruptionType.began.rawValue:
                notify(.interruptionBegan)
            case AVAudioSession.InterruptionType.ended.rawValue:
                let raw = (notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: raw)
                notify(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
            default: break
            }
        }
        listen(AVAudioSession.routeChangeNotification) { notification in
            guard let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue else {
                return
            }
            switch AVAudioSession.RouteChangeReason(rawValue: reason) {
            case .newDeviceAvailable, .oldDeviceUnavailable, .override, .wakeFromSleep, .routeConfigurationChange:
                notify(.deviceChanged(now: defaultAudioMonotonicNow()))
            default: break
            }
        }
        listen(AVAudioSession.mediaServicesWereResetNotification) { _ in notify(.mediaServerReset) }
        listen(.init("UIApplicationDidEnterBackgroundNotification")) { _ in notify(.enterBackground) }
        listen(.init("UIApplicationWillEnterForegroundNotification")) { _ in notify(.enterForeground) }
        #endif
    }
}
#endif

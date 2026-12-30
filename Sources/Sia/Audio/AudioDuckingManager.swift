import Foundation
import CoreAudio
import AudioToolbox

/// Smoothly ducks playing video/media and system volume when Sia is summoned,
/// then restores the exact original volume when Sia disappears or finishes speaking.
/// Uses 100% pure CoreAudio HAL (<1ms, zero AppleScript popups, works universally across
/// YouTube in Chrome/Safari/Arc/Brave/Firefox, Netflix, VLC, Spotify, Apple Music, and all apps).
@MainActor
final class AudioDuckingManager {
    static let shared = AudioDuckingManager()

    private var isDucked = false
    private var savedSystemVolume: Float?
    private var lastAppliedSystemVolume: Float?
    private var userExplicitlyChangedVolume = false
    private var rampTask: Task<Void, Never>?

    private init() {}

    // MARK: - Public Lifecycle

    /// Immediately ducks active video/media & system volume smoothly down before/as Sia appears.
    func duckForListening() {
        rampTask?.cancel()
        userExplicitlyChangedVolume = false

        guard !isDucked else { return }
        isDucked = true

        // If system is already muted, don't touch volume
        if CoreAudioVolume.isOutputMuted() == true {
            return
        }

        guard let current = CoreAudioVolume.getOutputVolume() else { return }
        // Only duck if current volume is clearly audible (> 14%)
        guard current > 0.14 else { return }

        savedSystemVolume = current
        // Reduce smoothly down to ~18% of current volume (clamped 6%..14%) so mic hears user clearly
        let target = max(0.06, min(0.14, current * 0.18))
        lastAppliedSystemVolume = target
        animateSystemVolume(from: current, to: target, durationMs: 110)
    }

    /// Gently raises output volume from listening whisper so Sia's spoken reply is crisp and clear,
    /// while keeping background video quieter until Sia finishes speaking.
    func prepareForSiaSpeech() {
        rampTask?.cancel()
        rampTask = nil
        guard isDucked, !userExplicitlyChangedVolume else { return }
        guard let original = savedSystemVolume else { return }

        let current = CoreAudioVolume.getOutputVolume() ?? 0.12
        let speechLevel = min(original, max(0.32, original * 0.58))
        if speechLevel > current + 0.03 {
            lastAppliedSystemVolume = speechLevel
            animateSystemVolume(from: current, to: speechLevel, durationMs: 140)
        }
    }

    /// Smoothly restores system volume back to its exact original level when Sia disappears or finishes speaking.
    func restoreVolume(animated: Bool = true) {
        rampTask?.cancel()
        guard isDucked else { return }
        isDucked = false

        defer {
            savedSystemVolume = nil
            lastAppliedSystemVolume = nil
            userExplicitlyChangedVolume = false
        }

        guard !userExplicitlyChangedVolume, let original = savedSystemVolume else { return }

        let current = CoreAudioVolume.getOutputVolume() ?? original
        // Bluetooth devices like AirPods step volume in ~6.25% increments; allow slightly wider tolerance
        let manualTolerance: Float = CoreAudioVolume.isDefaultOutputBluetooth() ? 0.18 : 0.12
        if let applied = lastAppliedSystemVolume, abs(current - applied) > manualTolerance, abs(current - original) > 0.08 {
            return
        }

        if animated {
            animateSystemVolume(from: current, to: original, durationMs: 240)
        } else {
            CoreAudioVolume.setOutputVolume(original)
        }
    }

    /// Synchronous immediate restore for app termination (`applicationWillTerminate`) so Mac is never left ducked.
    func restoreImmediatelyOnShutdown() {
        rampTask?.cancel()
        guard isDucked else { return }
        isDucked = false
        if !userExplicitlyChangedVolume, let original = savedSystemVolume {
            CoreAudioVolume.setOutputVolume(original)
        }
        savedSystemVolume = nil
        lastAppliedSystemVolume = nil
    }

    /// Call when the user explicitly asks Sia to change volume or mute ("set volume to 60", "mute", etc.)
    /// so Sia won't overwrite the user's requested volume when dismissing.
    func markUserExplicitlyChangedVolume() {
        userExplicitlyChangedVolume = true
        savedSystemVolume = nil
        lastAppliedSystemVolume = nil
    }

    // MARK: - Smooth CoreAudio Volume Ramp

    private func animateSystemVolume(from start: Float, to end: Float, durationMs: Int) {
        rampTask?.cancel()
        let steps = max(1, durationMs / 18)
        rampTask = Task.detached(priority: .userInitiated) {
            for i in 1...steps {
                if Task.isCancelled { return }
                let progress = Float(i) / Float(steps)
                let eased = 1.0 - pow(1.0 - progress, 2.0)
                let val = start + (end - start) * eased
                CoreAudioVolume.setOutputVolume(val)
                if i < steps {
                    try? await Task.sleep(nanoseconds: 18_000_000)
                }
            }
        }
    }
}

// MARK: - Ultra-Fast CoreAudio Volume Helper (<1ms, Zero Shell Overhead)

enum CoreAudioVolume {
    static func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return (status == noErr && deviceID != kAudioObjectUnknown) ? deviceID : nil
    }

    static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return (status == noErr && deviceID != kAudioObjectUnknown) ? deviceID : nil
    }

    /// Returns true only when BOTH default input and output are built-in MacBook hardware (not Bluetooth AirPods),
    /// so enabling hardware 6-speaker Acoustic Echo Cancellation never downgrades Bluetooth A2DP stereo to mono HFP!
    static func isUsingBuiltInSpeakersAndMic() -> Bool {
        guard let inID = defaultInputDeviceID(), let outID = defaultOutputDeviceID() else {
            return false
        }
        return transportType(of: inID) == kAudioDeviceTransportTypeBuiltIn &&
               transportType(of: outID) == kAudioDeviceTransportTypeBuiltIn
    }

    static func isDeviceBluetooth(_ deviceID: AudioDeviceID) -> Bool {
        let t = transportType(of: deviceID)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    static func isDefaultOutputBluetooth() -> Bool {
        guard let outID = defaultOutputDeviceID() else { return false }
        return isDeviceBluetooth(outID)
    }

    static func isDefaultInputBluetooth() -> Bool {
        guard let inID = defaultInputDeviceID() else { return false }
        return isDeviceBluetooth(inID)
    }

    /// Finds the built-in MacBook microphone AudioDeviceID (if available) so Sia can keep AirPods
    /// in high-quality A2DP stereo output while recording crisp 48kHz voice input!
    static func builtInMicrophoneDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return nil
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return nil
        }

        for id in deviceIDs where id != kAudioObjectUnknown {
            guard transportType(of: id) == kAudioDeviceTransportTypeBuiltIn else { continue }
            if hasInputChannels(deviceID: id) {
                return id
            }
        }
        return nil
    }

    static func deviceName(of deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfName)
        if status == noErr, let name = cfName?.takeRetainedValue() as String? {
            return name
        }
        return "Audio Device"
    }

    @discardableResult
    static func setInputDevice(_ deviceID: AudioDeviceID, on audioUnit: AudioUnit) -> Bool {
        var id = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &id,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        return status == noErr
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= MemoryLayout<AudioBufferList>.size else {
            return false
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPtr) == noErr else {
            return false
        }
        let bufferList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
    }

    private static func transportType(of deviceID: AudioDeviceID) -> UInt32 {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        return status == noErr ? transport : 0
    }

    static func isOutputMuted() -> Bool? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted)
        return status == noErr ? (muted != 0) : nil
    }

    static func getOutputVolume() -> Float? {
        guard let deviceID = defaultOutputDeviceID() else { return nil }

        // 1. Prefer VirtualMainVolume (works across MacBook speakers, AirPods, USB DACs)
        var virtualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualAddr) {
            var volume: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &virtualAddr, 0, nil, &size, &volume) == noErr {
                return volume
            }
        }

        // 2. Fallback to channel scalar volume
        for element: UInt32 in [0, 1] {
            var scalarAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &scalarAddr) {
                var volume: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &scalarAddr, 0, nil, &size, &volume) == noErr {
                    return volume
                }
            }
        }
        return nil
    }

    @discardableResult
    static func setOutputVolume(_ level: Float) -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        var clamped = Float32(max(0.0, min(1.0, level)))
        let size = UInt32(MemoryLayout<Float32>.size)

        var virtualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &virtualAddr) {
            var settable: DarwinBoolean = false
            AudioObjectIsPropertySettable(deviceID, &virtualAddr, &settable)
            if settable.boolValue {
                return AudioObjectSetPropertyData(deviceID, &virtualAddr, 0, nil, size, &clamped) == noErr
            }
        }

        var succeeded = false
        for element: UInt32 in [0, 1, 2] {
            var scalarAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &scalarAddr) {
                var settable: DarwinBoolean = false
                AudioObjectIsPropertySettable(deviceID, &scalarAddr, &settable)
                if settable.boolValue {
                    if AudioObjectSetPropertyData(deviceID, &scalarAddr, 0, nil, size, &clamped) == noErr {
                        succeeded = true
                    }
                }
            }
        }
        return succeeded
    }
}

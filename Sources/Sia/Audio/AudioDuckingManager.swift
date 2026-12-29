import Foundation
import AppKit
import CoreAudio
import AudioToolbox

/// Smoothly ducks playing video/media and system volume when Sia is summoned,
/// then restores the exact original volume when Sia disappears or finishes speaking.
/// Uses ultra-fast CoreAudio HAL calls (<1ms) plus targeted player ducking for Spotify/Music/VLC/QuickTime/Safari/Chrome.
@MainActor
final class AudioDuckingManager {
    static let shared = AudioDuckingManager()

    private var isDucked = false
    private var savedSystemVolume: Float?
    private var lastAppliedSystemVolume: Float?
    private var userExplicitlyChangedVolume = false

    // Targeted media app volumes saved before ducking
    private var savedSpotifyVolume: Int?
    private var savedMusicVolume: Int?
    private var savedVLCVolume: Int?
    private var duckedSafariVideo = false
    private var duckedChromeVideo = false

    private var rampTask: Task<Void, Never>?

    private init() {}

    // MARK: - Public Lifecycle

    /// Immediately ducks active media & system volume smoothly down before/as Sia appears.
    func duckForListening() {
        rampTask?.cancel()
        userExplicitlyChangedVolume = false

        // Always duck targeted media apps asynchronously so YouTube/Spotify/VLC drop cleanly
        duckTargetedMediaPlayers()

        guard !isDucked else { return }
        isDucked = true

        // Check if system is already muted — don't touch volume if muted
        if CoreAudioVolume.isOutputMuted() == true {
            return
        }

        guard let current = CoreAudioVolume.getOutputVolume() else { return }
        // Only duck if current volume is audible (> 14%)
        guard current > 0.14 else { return }

        savedSystemVolume = current
        // Reduce smoothly down to ~18% of current volume (clamped between 6% and 16%) so mic hears user clearly
        let target = max(0.06, min(0.16, current * 0.20))
        lastAppliedSystemVolume = target
        animateSystemVolume(from: current, to: target, durationMs: 130)
    }

    /// Adjusts audio slightly before Sia speaks so Sia's own voice is clear while background media stays quiet.
    func prepareForSiaSpeech() {
        guard isDucked, !userExplicitlyChangedVolume else { return }
        guard let original = savedSystemVolume else { return }

        // If we successfully ducked the specific media player (Spotify / Music / VLC / Safari / Chrome JS),
        // we can bring system volume right back up so Sia's Kokoro voice is crisp at full normal volume
        // while the video/music stays softly ducked underneath!
        let hasDirectMediaDuck = (savedSpotifyVolume != nil || savedMusicVolume != nil || savedVLCVolume != nil || duckedSafariVideo || duckedChromeVideo)
        if hasDirectMediaDuck {
            let current = CoreAudioVolume.getOutputVolume() ?? original
            lastAppliedSystemVolume = original
            animateSystemVolume(from: current, to: original, durationMs: 150)
        } else {
            // System volume is what's keeping the background video quiet (e.g. Chrome without JS-AppleEvents or Firefox).
            // Lift slightly from listening whisper (~12%) to a comfortable mid-low level (~45% of original, min 28%)
            // so Sia's voice is easily heard while the video remains noticeably quieter until Sia finishes.
            let current = CoreAudioVolume.getOutputVolume() ?? 0.12
            let speechLevel = min(original, max(0.28, original * 0.48))
            if speechLevel > current + 0.03 {
                lastAppliedSystemVolume = speechLevel
                animateSystemVolume(from: current, to: speechLevel, durationMs: 140)
            }
        }
    }

    /// Smoothly restores system volume and any ducked media players back to their original levels.
    func restoreVolume(animated: Bool = true) {
        rampTask?.cancel()
        guard isDucked else { return }
        isDucked = false

        restoreTargetedMediaPlayers()

        defer {
            savedSystemVolume = nil
            lastAppliedSystemVolume = nil
            userExplicitlyChangedVolume = false
        }

        guard !userExplicitlyChangedVolume, let original = savedSystemVolume else { return }

        let current = CoreAudioVolume.getOutputVolume() ?? original
        // If the user manually moved the Mac's volume keys significantly while Sia was open, respect their manual change
        if let applied = lastAppliedSystemVolume, abs(current - applied) > 0.10, abs(current - original) > 0.05 {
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
        restoreTargetedMediaPlayersSync()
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
        let steps = max(1, durationMs / 20)
        rampTask = Task.detached(priority: .userInitiated) {
            for i in 1...steps {
                if Task.isCancelled { return }
                let progress = Float(i) / Float(steps)
                // Smooth ease-out curve
                let eased = 1.0 - pow(1.0 - progress, 2.0)
                let val = start + (end - start) * eased
                CoreAudioVolume.setOutputVolume(val)
                if i < steps {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
            }
        }
    }

    // MARK: - Targeted Media Player Ducking (Spotify, Apple Music, VLC, Safari, Chrome)

    private func duckTargetedMediaPlayers() {
        let runningNames = Set(NSWorkspace.shared.runningApplications.compactMap { $0.localizedName?.lowercased() })
        let needSpotify = runningNames.contains("spotify") && savedSpotifyVolume == nil
        let needMusic = runningNames.contains("music") && savedMusicVolume == nil
        let needVLC = runningNames.contains("vlc") && savedVLCVolume == nil
        let needSafari = runningNames.contains("safari") && !duckedSafariVideo
        let needChrome = runningNames.contains("google chrome") && !duckedChromeVideo

        guard needSpotify || needMusic || needVLC || needSafari || needChrome else { return }

        Task.detached(priority: .userInitiated) { [weak self] in
            var spVol: Int?
            var muVol: Int?
            var vlcVol: Int?
            var safariOK = false
            var chromeOK = false

            if needSpotify {
                let script = """
                tell application "Spotify"
                    if player state is playing then
                        set v to sound volume
                        if v > 20 then
                            set sound volume to 15
                            return v as text
                        end if
                    end if
                end tell
                """
                let out = Self.runFastAppleScript(script)
                spVol = Int(out.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            if needMusic {
                let script = """
                tell application "Music"
                    if player state is playing then
                        set v to sound volume
                        if v > 20 then
                            set sound volume to 15
                            return v as text
                        end if
                    end if
                end tell
                """
                let out = Self.runFastAppleScript(script)
                muVol = Int(out.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            if needVLC {
                let script = """
                tell application "VLC"
                    if playing then
                        set v to audio volume
                        if v > 40 then
                            set audio volume to 30
                            return v as text
                        end if
                    end if
                end tell
                """
                let out = Self.runFastAppleScript(script)
                vlcVol = Int(out.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            // Duck HTML5 <video>/<audio> (YouTube, etc.) in Safari if running & permitted
            let duckJS = "(() => { let c = 0; document.querySelectorAll('video,audio').forEach(e => { if (!e.paused && e.volume > 0.18) { if (e.dataset.siaOrigVol === undefined) e.dataset.siaOrigVol = String(e.volume); e.volume = Math.max(0.08, e.volume * 0.15); c++; } }); return c; })()"

            if needSafari {
                let script = """
                tell application "Safari"
                    if (count of windows) > 0 then
                        set r to do JavaScript "\(duckJS)" in current tab of front window
                        return r as text
                    end if
                end tell
                """
                let out = Self.runFastAppleScript(script).trimmingCharacters(in: .whitespacesAndNewlines)
                if let count = Int(out), count > 0 { safariOK = true }
            }

            if needChrome {
                let script = """
                tell application "Google Chrome"
                    if (count of windows) > 0 then
                        set r to execute active tab of front window javascript "\(duckJS)"
                        return r as text
                    end if
                end tell
                """
                let out = Self.runFastAppleScript(script).trimmingCharacters(in: .whitespacesAndNewlines)
                if let count = Int(out), count > 0 { chromeOK = true }
            }

            let finalSpVol = spVol
            let finalMuVol = muVol
            let finalVlcVol = vlcVol
            let finalSafariOK = safariOK
            let finalChromeOK = chromeOK

            await MainActor.run { [weak self] in
                guard let self, self.isDucked else {
                    // Already dismissed before async player duck finished — restore immediately!
                    Self.restorePlayersDirect(spotify: finalSpVol, music: finalMuVol, vlc: finalVlcVol, safari: finalSafariOK, chrome: finalChromeOK)
                    return
                }
                if let finalSpVol { self.savedSpotifyVolume = finalSpVol }
                if let finalMuVol { self.savedMusicVolume = finalMuVol }
                if let finalVlcVol { self.savedVLCVolume = finalVlcVol }
                if finalSafariOK { self.duckedSafariVideo = true }
                if finalChromeOK { self.duckedChromeVideo = true }
            }
        }
    }

    private func restoreTargetedMediaPlayers() {
        let sp = savedSpotifyVolume
        let mu = savedMusicVolume
        let vlc = savedVLCVolume
        let safari = duckedSafariVideo
        let chrome = duckedChromeVideo

        savedSpotifyVolume = nil
        savedMusicVolume = nil
        savedVLCVolume = nil
        duckedSafariVideo = false
        duckedChromeVideo = false

        guard sp != nil || mu != nil || vlc != nil || safari || chrome else { return }

        Task.detached(priority: .userInitiated) {
            Self.restorePlayersDirect(spotify: sp, music: mu, vlc: vlc, safari: safari, chrome: chrome)
        }
    }

    private func restoreTargetedMediaPlayersSync() {
        let sp = savedSpotifyVolume
        let mu = savedMusicVolume
        let vlc = savedVLCVolume
        let safari = duckedSafariVideo
        let chrome = duckedChromeVideo
        savedSpotifyVolume = nil
        savedMusicVolume = nil
        savedVLCVolume = nil
        duckedSafariVideo = false
        duckedChromeVideo = false
        Self.restorePlayersDirect(spotify: sp, music: mu, vlc: vlc, safari: safari, chrome: chrome)
    }

    private nonisolated static func restorePlayersDirect(spotify: Int?, music: Int?, vlc: Int?, safari: Bool, chrome: Bool) {
        if let v = spotify {
            _ = runFastAppleScript("tell application \"Spotify\" to set sound volume to \(v)")
        }
        if let v = music {
            _ = runFastAppleScript("tell application \"Music\" to set sound volume to \(v)")
        }
        if let v = vlc {
            _ = runFastAppleScript("tell application \"VLC\" to set audio volume to \(v)")
        }
        let restoreJS = "document.querySelectorAll('video,audio').forEach(e => { if (e.dataset.siaOrigVol !== undefined) { e.volume = Math.min(1, Math.max(0, parseFloat(e.dataset.siaOrigVol))); delete e.dataset.siaOrigVol; } });"
        if safari {
            let script = """
            tell application "Safari"
                if (count of windows) > 0 then
                    do JavaScript "\(restoreJS)" in current tab of front window
                end if
            end tell
            """
            _ = runFastAppleScript(script)
        }
        if chrome {
            let script = """
            tell application "Google Chrome"
                if (count of windows) > 0 then
                    execute active tab of front window javascript "\(restoreJS)"
                end if
            end tell
            """
            _ = runFastAppleScript(script)
        }
    }

    private nonisolated static func runFastAppleScript(_ source: String) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", source]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}

// MARK: - Ultra-Fast CoreAudio Volume & Transport Helper (<1ms, Zero Shell Overhead)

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
    /// so enabling hardware Acoustic Echo Cancellation never downgrades Bluetooth A2DP stereo to mono HFP!
    static func isUsingBuiltInSpeakersAndMic() -> Bool {
        guard let inID = defaultInputDeviceID(), let outID = defaultOutputDeviceID() else {
            return false
        }
        return transportType(of: inID) == kAudioDeviceTransportTypeBuiltIn &&
               transportType(of: outID) == kAudioDeviceTransportTypeBuiltIn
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

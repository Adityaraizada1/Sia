import Foundation
@preconcurrency import AVFoundation
import Speech
import Combine

/// Thread-safe bridge between the CoreAudio real-time tap thread and @MainActor recognition lifecycle.
/// Simultaneously feeds Apple's live SFSpeechRecognizer (for zero-latency wake & live captions)
/// AND captures clean mono Float32 PCM audio for NVIDIA Parakeet MLX transcription!
private final class AudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var feedingEnabled: Bool = false

    // Raw Float32 mono capture buffers for NVIDIA Parakeet STT
    private var captureSampleRate: Int = 16000
    private var isCapturingActive: Bool = false
    private var activeSamples: [Float] = []
    private var preRollSamples: [Float] = []
    private let maxPreRollSeconds: Double = 2.6
    private let maxActiveSeconds: Double = 25.0

    func setRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?, feeding: Bool) {
        lock.lock()
        request = newRequest
        feedingEnabled = feeding
        lock.unlock()
    }

    func setFeeding(_ enabled: Bool) {
        lock.lock()
        feedingEnabled = enabled
        lock.unlock()
    }

    func beginActiveCapture(preservePreRoll: Bool) {
        lock.lock()
        if preservePreRoll {
            activeSamples = preRollSamples
        } else {
            activeSamples.removeAll(keepingCapacity: true)
        }
        isCapturingActive = true
        lock.unlock()
    }

    func stopAndDrainCapturedPCM() -> (data: Data, sampleRate: Int) {
        lock.lock()
        isCapturingActive = false
        let samples = activeSamples
        let sr = captureSampleRate
        activeSamples.removeAll(keepingCapacity: true)
        lock.unlock()

        guard !samples.isEmpty else { return (Data(), sr) }
        let byteCount = samples.count * MemoryLayout<Float>.size
        let data = samples.withUnsafeBufferPointer { ptr -> Data in
            guard let base = ptr.baseAddress else { return Data() }
            return Data(bytes: base, count: byteCount)
        }
        return (data, sr)
    }

    func clearPreRoll() {
        lock.lock()
        preRollSamples.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func appendIfActive(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let activeReq = feedingEnabled ? request : nil
        let sr = Int(buffer.format.sampleRate.rounded())
        if sr > 0 { captureSampleRate = sr }

        if let ch0 = buffer.floatChannelData?[0] {
            let count = Int(buffer.frameLength)
            if count > 0 {
                let slice = UnsafeBufferPointer(start: ch0, count: count)
                if isCapturingActive {
                    let maxCount = Int(Double(max(8000, captureSampleRate)) * maxActiveSeconds)
                    if activeSamples.count < maxCount {
                        activeSamples.append(contentsOf: slice)
                    }
                } else if feedingEnabled {
                    preRollSamples.append(contentsOf: slice)
                    let maxPre = Int(Double(max(8000, captureSampleRate)) * maxPreRollSeconds)
                    if preRollSamples.count > maxPre {
                        preRollSamples.removeFirst(preRollSamples.count - maxPre)
                    }
                }
            }
        }
        lock.unlock()
        activeReq?.append(buffer)
    }
}

/// First-try, zero-delay MacBook microphone & Speech Recognition engine.
/// Root-cause optimizations for instant wake detection:
/// 1. Matches your Mac's native English accent locale (e.g. en_IN, en_GB, en_US) with automatic fallback.
/// 2. Uses Apple's `.confirmation` taskHint in standby for single-word / short wake-name responsiveness.
/// 3. Inspects ALL transcription hypotheses AND `SFTranscriptionSegment.alternativeSubstrings` + fuzzy phonetics.
/// 4. Voice-activity-aware smart task recycling (refreshes silent/stale tasks cleanly every ~15s when quiet,
///    preventing Apple's on-device STT hibernation without ever cutting off active speech).
/// 5. Keeps AVAudioEngine warm in standby (0ms hardware wake delay) and fully releases mic when wake is disabled.
@MainActor
final class AudioVoiceEngine: ObservableObject {
    enum EngineMode: Equatable {
        case stopped
        case wakeWordStandby
        case bargeInMonitor
        case activeListening(pushToTalk: Bool)
    }

    @Published private(set) var mode: EngineMode = .stopped
    @Published private(set) var audioLevel: Float = 0.0
    @Published private(set) var spectrumBands: [Float] = Array(repeating: 0.12, count: 5)
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var hasDetectedSpeech: Bool = false
    @Published private(set) var micStatusMessage: String = "Mic off"
    @Published private(set) var activeLocaleIdentifier: String = "en-US"
    @Published private(set) var lastHeardStandbySnippet: String = ""
    @Published private(set) var activeInputDeviceName: String = "Default Mic"

    var onWakeWordDetected: ((String?) -> Void)?
    var onBargeInDetected: ((String?, Bool) -> Void)?
    var onActiveTranscriptFinished: ((String) -> Void)?
    var onActiveListeningCancelled: (() -> Void)?

    /// True when Apple's hardware Acoustic Echo Cancellation (VoiceProcessingIO) is active on built-in mic+speakers.
    var isHardwareAECActive: Bool { voiceProcessingActive }

    private var audioEngine = AVAudioEngine()
    private var silentOutputSource: AVAudioSourceNode?
    private var voiceProcessingActive = false
    private var usingBuiltInMicOverride = false
    private var engineLastStartedAt: Date = .distantPast
    private var configChangeWorkItem: DispatchWorkItem?
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isTapInstalled = false
    private let tapBridge = AudioTapBridge()

    private var silenceTimer: Timer?
    private var noSpeechTimeoutTimer: Timer?
    private var standbyHealthTimer: Timer?
    private var configChangeObserver: NSObjectProtocol?

    private var currentActiveUtterance = ""
    private var lastWakeTriggerDate: Date = .distantPast
    private var isOneShotFromWake = false
    private var wakeMatchedPrefixNormalized = ""
    private var wakeMatchedCharCount = 0
    private var forceCloudFallback = false
    private var consecutiveStandbyErrors = 0
    private var sessionToken = UUID()

    // Voice-activity & media-playback tracking to keep standby STT permanently fresh (zero hibernation lag)
    private var standbyTaskStartedAt: Date = Date()
    private var lastStandbyVoiceActivity: Date = .distantPast
    private var lastStandbyTranscriptChangeAt: Date = Date()
    private var standbyTranscriptWordCount: Int = 0
    private var standbySawNonWakeText: Bool = false
    private var lastStandbyRMS: Float = 0.0

    private let settings = SiaSettings.shared

    private static let continuationTailWords: Set<String> = [
        "and", "or", "to", "in", "on", "for", "with", "at", "from", "of",
        "called", "named", "saying", "about", "the", "a", "an", "my", "is", "are",
        "web", "internet", "online", "google", "search", "youtube", "that",
        "what", "who", "how", "why", "where", "when"
    ]

    private static let fastCommandPrefixes: [String] = [
        "open ", "close ", "quit ", "mute", "unmute", "volume ", "turn volume",
        "brightness ", "dark mode", "light mode", "toggle dark", "pause", "play music",
        "resume", "next track", "next song", "previous ", "screenshot", "take a screenshot",
        "lock screen", "show desktop", "hide windows", "what time", "what's the time",
        "what date", "what's my battery", "battery", "cancel timer", "stop timer"
    ]

    init() {
        speechRecognizer = Self.selectBestEnglishRecognizer()
        activeLocaleIdentifier = speechRecognizer?.locale.identifier ?? "en-US"

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleAudioConfigurationChange()
            }
        }
    }

    deinit {
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// Selects the user's native English locale (e.g. en_IN, en_GB, en_US) when available so
    /// names like "Sia" are recognized accurately on the very first try!
    private static func selectBestEnglishRecognizer() -> SFSpeechRecognizer? {
        let current = Locale.autoupdatingCurrent
        var candidates: [Locale] = []
        if current.language.languageCode?.identifier.lowercased() == "en" {
            candidates.append(current)
        }
        candidates.append(Locale(identifier: "en-US"))
        candidates.append(Locale(identifier: "en-GB"))
        candidates.append(Locale(identifier: "en-IN"))

        // Prefer first candidate that is available AND supports on-device recognition
        for loc in candidates {
            if let rec = SFSpeechRecognizer(locale: loc), rec.isAvailable, rec.supportsOnDeviceRecognition {
                return rec
            }
        }
        // Fallback to any available English recognizer
        for loc in candidates {
            if let rec = SFSpeechRecognizer(locale: loc), rec.isAvailable {
                return rec
            }
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
    }

    // MARK: - Public Controls

    func startWakeWordStandby() {
        guard settings.wakeWordEnabled else {
            stopAll()
            return
        }
        guard PermissionsManager.shared.microphoneGranted,
              PermissionsManager.shared.speechRecognitionGranted else {
            stopAll()
            micStatusMessage = "Grant Mic & Speech access"
            return
        }

        // Refresh recognizer if it became available after startup
        if speechRecognizer == nil || speechRecognizer?.isAvailable == false {
            speechRecognizer = Self.selectBestEnglishRecognizer()
            activeLocaleIdentifier = speechRecognizer?.locale.identifier ?? "en-US"
        }

        teardownRecognitionOnly()
        tapBridge.clearPreRoll()
        mode = .wakeWordStandby
        liveTranscript = ""
        hasDetectedSpeech = false
        isOneShotFromWake = false
        wakeMatchedPrefixNormalized = ""
        wakeMatchedCharCount = 0
        standbyTaskStartedAt = Date()
        lastStandbyTranscriptChangeAt = Date()
        standbyTranscriptWordCount = 0
        standbySawNonWakeText = false
        micStatusMessage = settings.instantNameWake
            ? "Listening for “Sia” or “\(settings.wakePhrase)”"
            : "Listening for “\(settings.wakePhrase)”"

        startRecognitionSession(forStandby: true)
    }

    func startActiveListening(pushToTalk: Bool = false, initialRemainder: String? = nil, customTimeout: Double? = nil) {
        guard PermissionsManager.shared.microphoneGranted,
              PermissionsManager.shared.speechRecognitionGranted else {
            micStatusMessage = "Grant Microphone & Speech access"
            onActiveListeningCancelled?()
            return
        }

        if speechRecognizer == nil || speechRecognizer?.isAvailable == false {
            speechRecognizer = Self.selectBestEnglishRecognizer()
            activeLocaleIdentifier = speechRecognizer?.locale.identifier ?? "en-US"
        }

        teardownRecognitionOnly()
        tapBridge.beginActiveCapture(preservePreRoll: false)
        mode = .activeListening(pushToTalk: pushToTalk)
        hasDetectedSpeech = false
        currentActiveUtterance = ""
        isOneShotFromWake = false
        wakeMatchedPrefixNormalized = ""
        wakeMatchedCharCount = 0
        liveTranscript = initialRemainder ?? ""
        micStatusMessage = pushToTalk ? "Push-to-Talk" : "Listening"

        startRecognitionSession(forStandby: false)

        if !pushToTalk {
            scheduleNoSpeechTimeout(customDuration: customTimeout)
        }
    }

    /// Lightweight barge-in listener while Sia is speaking.
    /// Enabled when built-in Hardware AEC is active OR when output is AirPods/Bluetooth headphones
    /// paired with the built-in MacBook mic (zero speaker bleed into the mic!).
    func startBargeInMonitor() {
        let acousticIsolationOK = CoreAudioVolume.isUsingBuiltInSpeakersAndMic() ||
            (CoreAudioVolume.isDefaultOutputBluetooth() && usingBuiltInMicOverride)
        guard settings.voiceBargeInEnabled,
              PermissionsManager.shared.microphoneGranted,
              PermissionsManager.shared.speechRecognitionGranted,
              acousticIsolationOK else {
            return
        }
        if speechRecognizer == nil || speechRecognizer?.isAvailable == false {
            speechRecognizer = Self.selectBestEnglishRecognizer()
            activeLocaleIdentifier = speechRecognizer?.locale.identifier ?? "en-US"
        }
        teardownRecognitionOnly()
        mode = .bargeInMonitor
        liveTranscript = ""
        hasDetectedSpeech = false
        startRecognitionSession(forStandby: true)
    }

    func finishPushToTalkAndSubmit() {
        guard case .activeListening = mode else { return }
        let captured = currentActiveUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedToken = sessionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, self.sessionToken == expectedToken, case .activeListening = self.mode else { return }
            let latest = self.currentActiveUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalPrompt = latest.isEmpty ? captured : latest
            self.finalizeActiveUtterance(finalPrompt)
        }
    }

    /// Pauses speech recognition while Sia thinks or speaks.
    /// Keeps the audio engine warm if wake-word standby is enabled (0ms restart lag!),
    /// or releases mic hardware completely if wake-word is off.
    func stopListeningForProcessing() {
        teardownRecognitionOnly()
        if !settings.wakeWordEnabled {
            stopAudioEngineCompletely()
        }
        mode = .stopped
        audioLevel = 0
        spectrumBands = Array(repeating: 0.12, count: 5)
    }

    /// Fully stops listening and releases the MacBook microphone hardware (turns off macOS mic indicator).
    func stopAll() {
        teardownRecognitionOnly()
        stopAudioEngineCompletely()
        mode = .stopped
        liveTranscript = ""
        hasDetectedSpeech = false
        audioLevel = 0
        spectrumBands = Array(repeating: 0.12, count: 5)
        micStatusMessage = "Mic off · Click Dock or ⌥⌥"
    }

    // MARK: - Audio Engine & Hardware Lifecycle

    private func ensureAudioEngineRunning() throws {
        if audioEngine.isRunning && isTapInstalled {
            return
        }

        stopAudioEngineCompletely()
        audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode

        // AirPods / Bluetooth Stereo Protection:
        // When wearing AirPods on a MacBook, opening the AirPods Bluetooth mic forces AirPods out of
        // high-quality A2DP stereo into muffled 16kHz mono HFP/SCO and triggers audio route glitches.
        // Binding input to the built-in MacBook mic keeps AirPods in crisp stereo while capturing 48kHz voice!
        usingBuiltInMicOverride = false
        let bluetoothActive = CoreAudioVolume.isDefaultOutputBluetooth() || CoreAudioVolume.isDefaultInputBluetooth()
        if bluetoothActive,
           settings.preferBuiltInMicWithBluetooth,
           let builtInMicID = CoreAudioVolume.builtInMicrophoneDeviceID(),
           let inputAU = inputNode.audioUnit {
            if CoreAudioVolume.setInputDevice(builtInMicID, on: inputAU) {
                usingBuiltInMicOverride = true
                activeInputDeviceName = "\(CoreAudioVolume.deviceName(of: builtInMicID)) (AirPods Stereo)"
            }
        }
        if !usingBuiltInMicOverride {
            if let defIn = CoreAudioVolume.defaultInputDeviceID() {
                activeInputDeviceName = CoreAudioVolume.deviceName(of: defIn)
            } else {
                activeInputDeviceName = "Default Mic"
            }
        }

        // Enable Apple's factory-calibrated 3-mic beamforming + 6-speaker system-wide Hardware Acoustic
        // Echo Cancellation (VoiceProcessingIO) ONLY when using built-in MacBook speakers & mic!
        // Skip on Bluetooth headphones so A2DP stereo quality is never downgraded to mono HFP.
        voiceProcessingActive = false
        if !bluetoothActive && CoreAudioVolume.isUsingBuiltInSpeakersAndMic() {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
                if #available(macOS 14.0, *) {
                    inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                        AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                            enableAdvancedDucking: false,
                            duckingLevel: .min
                        )
                }

                let mainMixer = audioEngine.mainMixerNode
                let outputNode = audioEngine.outputNode
                let outFormat = outputNode.inputFormat(forBus: 0)
                if outFormat.sampleRate > 0, outFormat.channelCount > 0 {
                    let silent = AVAudioSourceNode(format: outFormat) { _, _, _, audioBufferList -> OSStatus in
                        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                        for buf in abl {
                            if let ptr = buf.mData {
                                memset(ptr, 0, Int(buf.mDataByteSize))
                            }
                        }
                        return noErr
                    }
                    audioEngine.attach(silent)
                    audioEngine.connect(silent, to: mainMixer, format: outFormat)
                    audioEngine.connect(mainMixer, to: outputNode, format: outFormat)
                    mainMixer.outputVolume = 0.0
                    silentOutputSource = silent
                    voiceProcessingActive = true
                } else {
                    try? inputNode.setVoiceProcessingEnabled(false)
                }
            } catch {
                try? inputNode.setVoiceProcessingEnabled(false)
                voiceProcessingActive = false
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "SiaAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Microphone format unavailable during route switch."])
        }

        let bridge = tapBridge
        let useSingleChannelExtract = voiceProcessingActive
        // Pre-build a format converter if Bluetooth HFP delivers non-Float32 or interleaved buffers
        let monoTargetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate,
            channels: 1,
            interleaved: false
        )
        let needsConverter = (inputFormat.commonFormat != .pcmFormatFloat32 || inputFormat.isInterleaved)
        let formatConverter: AVAudioConverter? = (needsConverter && monoTargetFormat != nil)
            ? AVAudioConverter(from: inputFormat, to: monoTargetFormat!)
            : nil

        // Install 1024-frame tap and always extract a clean 1-channel mono Float32 PCM buffer for SFSpeechRecognizer.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            let monoBuffer = Self.makeMonoBuffer(
                from: buffer,
                channelZeroOnly: useSingleChannelExtract,
                converter: formatConverter,
                targetFormat: monoTargetFormat
            )
            bridge.appendIfActive(monoBuffer)
            let (rms, bands) = Self.computeAudioMetrics(from: monoBuffer)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch self.mode {
                case .activeListening:
                    self.audioLevel = self.audioLevel * 0.50 + rms * 0.50
                    for i in 0..<min(self.spectrumBands.count, bands.count) {
                        self.spectrumBands[i] = self.spectrumBands[i] * 0.46 + bands[i] * 0.54
                    }
                case .wakeWordStandby, .bargeInMonitor:
                    self.lastStandbyRMS = rms
                    if rms > 0.04 {
                        self.lastStandbyVoiceActivity = Date()
                    }
                case .stopped:
                    break
                }
            }
        }
        isTapInstalled = true

        audioEngine.prepare()
        try audioEngine.start()
        engineLastStartedAt = Date()
        NSLog("[Sia Audio] Engine started cleanly: %@ (%dch -> 1ch mono @ %.0f Hz) | Hardware AEC: %@ (locale: %@)",
              activeInputDeviceName, inputFormat.channelCount, inputFormat.sampleRate, voiceProcessingActive ? "ON" : "OFF", activeLocaleIdentifier)
    }

    private func stopAudioEngineCompletely() {
        tapBridge.setRequest(nil, feeding: false)
        if isTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if let silent = silentOutputSource {
            audioEngine.detach(silent)
            silentOutputSource = nil
        }
        voiceProcessingActive = false
        audioEngine.reset()
    }

    private func teardownRecognitionOnly() {
        sessionToken = UUID()
        silenceTimer?.invalidate()
        silenceTimer = nil
        noSpeechTimeoutTimer?.invalidate()
        noSpeechTimeoutTimer = nil
        standbyHealthTimer?.invalidate()
        standbyHealthTimer = nil

        tapBridge.setRequest(nil, feeding: false)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    private func startRecognitionSession(forStandby: Bool, isRetry: Bool = false) {
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            micStatusMessage = "Speech recognizer unavailable"
            if !forStandby {
                onActiveListeningCancelled?()
            }
            return
        }

        do {
            try ensureAudioEngineRunning()
        } catch {
            // During AirPods/Bluetooth SCO handoff, sampleRate can briefly report 0 for ~300ms;
            // retry cleanly once before cancelling so AirPods work reliably on the first try!
            if !isRetry {
                let retryToken = sessionToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard let self, self.sessionToken == retryToken, self.mode != .stopped else { return }
                    self.startRecognitionSession(forStandby: forStandby, isRetry: true)
                }
                return
            }
            micStatusMessage = "Mic error: \(error.localizedDescription)"
            if !forStandby {
                onActiveListeningCancelled?()
            }
            return
        }

        let token = UUID()
        sessionToken = token

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // `.search` is Apple's voice-assistant decoder mode: responds immediately to short names like
        // "Sia" / "Hey Sia" AND continues transcribing reliably even over playing videos or speech!
        request.taskHint = .search
        if recognizer.supportsOnDeviceRecognition && !forceCloudFallback {
            request.requiresOnDeviceRecognition = true
        }
        if forStandby {
            // Keep standby contextual strings laser-focused on the wake name so Apple boosts its score heavily!
            request.contextualStrings = [
                "Sia", "Hey Sia", "Hi Sia", "OK Sia", "Siya", "Hey Siya",
                settings.wakePhrase, settings.coreWakeName,
                "open", "play", "search", "pause", "timer", "volume", "screenshot"
            ]
        } else {
            request.contextualStrings = [
                "Sia", "Hey Sia", "Siya",
                settings.wakePhrase, settings.coreWakeName,
                "search on web", "search the web", "Google", "YouTube", "Google Chrome", "Safari",
                "Spotify", "WhatsApp", "VS Code", "Notion", "Terminal", "Finder", "Notes", "Slack", "Discord",
                "Documents", "Desktop", "Downloads", "Folder",
                "timer", "remind me", "screenshot", "clipboard", "summarize", "weather",
                "brightness", "volume", "dark mode", "battery", "pause", "next track"
            ]
        }

        recognitionRequest = request
        tapBridge.setRequest(request, feeding: true)

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.sessionToken == token else { return }

                if let result {
                    self.consecutiveStandbyErrors = 0
                    self.handleRecognitionResult(result)
                }

                if let error {
                    let nsErr = error as NSError
                    // IMPORTANT: Error 1110 is "No speech detected" (normal silence!) and 203/216 are normal cancel/retry.
                    // Never disable on-device recognition for normal silence — only for genuine asset/on-device failures (1101/1107).
                    if !self.forceCloudFallback && (nsErr.code == 1101 || nsErr.code == 1107) {
                        self.forceCloudFallback = true
                    }
                    if case .wakeWordStandby = self.mode {
                        self.consecutiveStandbyErrors += 1
                        let backoff = min(1.0, 0.12 * Double(self.consecutiveStandbyErrors))
                        self.scheduleStandbyRestart(after: backoff)
                    } else if case .bargeInMonitor = self.mode {
                        // Auto-recover barge-in monitor after silence/no-speech errors (e.g., 1110)
                        let expectedToken = token
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
                            guard let self, self.sessionToken == expectedToken, case .bargeInMonitor = self.mode else { return }
                            self.startBargeInMonitor()
                        }
                    } else if case .activeListening = self.mode {
                        let trimmed = self.currentActiveUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            self.finalizeActiveUtterance(trimmed)
                        } else if nsErr.code != 216 && nsErr.code != 203 {
                            self.onActiveListeningCancelled?()
                        }
                    }
                }
            }
        }

        if forStandby {
            standbyTaskStartedAt = Date()
            lastStandbyTranscriptChangeAt = Date()
            standbyTranscriptWordCount = 0
            standbyHealthTimer?.invalidate()
            // Voice-activity & media-aware freshness monitor:
            // Keeps Apple's STT sharp without creating frequent blind restart windows!
            standbyHealthTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, case .wakeWordStandby = self.mode else { return }
                    let now = Date()
                    let taskAge = now.timeIntervalSince(self.standbyTaskStartedAt)
                    let quietFor = now.timeIntervalSince(self.lastStandbyVoiceActivity)
                    let currentlyQuiet = self.lastStandbyRMS < 0.035 && quietFor >= 2.0
                    let transcriptStaleFor = now.timeIntervalSince(self.lastStandbyTranscriptChangeAt)

                    // 1. Flush non-wake room chatter once room has been quiet for 2s
                    if self.standbySawNonWakeText && currentlyQuiet {
                        self.startWakeWordStandby()
                        return
                    }
                    // 2. During continuous video/YouTube playback, recycle before the buffer bloats & lags
                    if self.standbyTranscriptWordCount >= 28 && taskAge >= 8.0 {
                        self.startWakeWordStandby()
                        return
                    }
                    // 3. If background audio is active but STT stopped updating partials for 9s, refresh
                    if self.standbySawNonWakeText && transcriptStaleFor >= 9.0 && taskAge >= 10.0 {
                        self.startWakeWordStandby()
                        return
                    }
                    // 4. Keep silent standby task warm (< 36s old) without cutting off active speech
                    if taskAge >= 36.0 && currentlyQuiet {
                        self.startWakeWordStandby()
                        return
                    }
                    // 5. Hard ceiling before Apple's 60s task timeout
                    if taskAge >= 48.0 {
                        self.startWakeWordStandby()
                    }
                }
            }
        }
    }

    private func scheduleStandbyRestart(after seconds: Double) {
        let token = sessionToken
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.sessionToken == token, case .wakeWordStandby = self.mode else { return }
            self.startWakeWordStandby()
        }
    }

    private func handleAudioConfigurationChange() {
        // Ignore self-induced route change notifications immediately after starting AVAudioEngine
        // (eliminates the Bluetooth AirPods A2DP <-> HFP infinite restart loop!).
        if Date().timeIntervalSince(engineLastStartedAt) < 0.9 {
            return
        }

        configChangeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            switch self.mode {
            case .wakeWordStandby:
                self.stopAudioEngineCompletely()
                self.startWakeWordStandby()
            case .bargeInMonitor:
                self.stopAudioEngineCompletely()
                self.startBargeInMonitor()
            case .activeListening(let ptt):
                self.stopAudioEngineCompletely()
                self.startActiveListening(pushToTalk: ptt)
            case .stopped:
                self.stopAudioEngineCompletely()
            }
        }
        configChangeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.50, execute: work)
    }

    // MARK: - First-Try Instant Wake Detection & Active Transcript Logic

    private func handleRecognitionResult(_ result: SFSpeechRecognitionResult) {
        switch mode {
        case .wakeWordStandby:
            let bestText = result.bestTranscription.formattedString
            let trimmedBest = bestText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedBest.isEmpty {
                standbySawNonWakeText = true
                let newWords = trimmedBest.split(separator: " ").count
                if newWords != standbyTranscriptWordCount || String(trimmedBest.suffix(42)) != lastHeardStandbySnippet {
                    lastStandbyTranscriptChangeAt = Date()
                }
                standbyTranscriptWordCount = newWords
                lastHeardStandbySnippet = String(trimmedBest.suffix(42))
            }

            // 1. Check ALL transcription hypotheses (often hypothesis #2/#3 has "Sia" 300ms earlier!)
            for transcription in result.transcriptions.prefix(6) {
                if let match = matchWakePhrase(in: transcription.formattedString, preferLastOccurrence: true) {
                    triggerInstantWake(rawMatchedText: transcription.formattedString, match: match)
                    return
                }
            }

            // 2. Check per-word `alternativeSubstrings` on the most recent spoken segments (up to 8 so
            //    fast speech or trailing background words never push "Sia" out of the window!)
            let recentSegments = Array(result.bestTranscription.segments.suffix(8))
            for (idx, seg) in recentSegments.enumerated() {
                let prevWord = idx > 0 ? recentSegments[idx - 1].substring.lowercased() : ""
                let hasGreetingPrefix = ["hey", "hi", "ok", "okay", "hello", "yo"].contains(prevWord)
                let alts = [seg.substring] + seg.alternativeSubstrings
                for alt in alts {
                    let normAlt = normalizeForWake(alt)
                    if isDirectAlternativeWakeMatch(normAlt, precededByGreeting: hasGreetingPrefix) {
                        // Compute trailing text after this segment
                        let tailSegments = recentSegments.dropFirst(idx + 1).map(\.substring).joined(separator: " ")
                        let prefixNorm = normalizeForWake(bestText)
                        let fakeMatch = WakeMatch(
                            prefixBeforeRemainder: tailSegments.isEmpty ? prefixNorm : "",
                            remainder: tailSegments
                        )
                        triggerInstantWake(rawMatchedText: bestText, match: fakeMatch)
                        return
                    }
                }
            }

        case .bargeInMonitor:
            let bestText = result.bestTranscription.formattedString
            let norm = SiaIntentParsers.normalizeForWake(bestText)
            guard !norm.isEmpty else { return }

            // Explicit dismiss / stop commands close Sia immediately instead of re-entering listening!
            // Keep phrases specific enough so Sia's own spoken reply bleeding into the mic won't self-dismiss.
            let dismissPhrases = [
                "stop talking", "stop listening", "stop sia", "cancel sia", "close popup",
                "close pop up", "close sia", "dismiss sia", "be quiet", "shut up",
                "never mind", "nevermind", "goodbye sia", "bye sia", "thank you sia", "thanks sia"
            ]
            let exactSingleWordDismiss: Set<String> = ["stop", "cancel", "quiet", "dismiss", "bye", "goodbye"]
            let words = norm.split(separator: " ").map(String.init)
            let matchedDismiss = (words.count <= 2 && words.contains(where: { exactSingleWordDismiss.contains($0) })) ||
                dismissPhrases.contains(where: { norm.contains($0) })
            if matchedDismiss {
                teardownRecognitionOnly()
                mode = .stopped
                onBargeInDetected?(nil, true)
                return
            }

            if words.contains("wait") || norm.contains("hold on") {
                teardownRecognitionOnly()
                mode = .stopped
                onBargeInDetected?(nil, false)
                return
            }

            if let match = matchWakePhrase(in: bestText, preferLastOccurrence: true) {
                teardownRecognitionOnly()
                mode = .stopped
                let rem = match.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
                onBargeInDetected?(rem.isEmpty ? nil : rem, false)
                return
            }

        case .activeListening(let pushToTalk):
            let text = result.bestTranscription.formattedString
            var utterance = text

            if isOneShotFromWake {
                let normalizedFull = normalizeForWake(text)
                if !wakeMatchedPrefixNormalized.isEmpty,
                   normalizedFull.hasPrefix(wakeMatchedPrefixNormalized) {
                    utterance = String(normalizedFull.dropFirst(wakeMatchedPrefixNormalized.count))
                } else if let match = matchWakePhrase(in: text, preferLastOccurrence: true) {
                    utterance = match.remainder
                } else if text.count >= wakeMatchedCharCount {
                    utterance = String(text.dropFirst(wakeMatchedCharCount))
                }
            }

            let cleaned = utterance
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            guard !cleaned.isEmpty else { return }

            liveTranscript = cleaned
            currentActiveUtterance = cleaned
            hasDetectedSpeech = true
            noSpeechTimeoutTimer?.invalidate()
            noSpeechTimeoutTimer = nil

            if result.isFinal && !pushToTalk {
                finalizeActiveUtterance(cleaned)
            } else if !pushToTalk {
                scheduleAdaptiveSilenceEndpoint(for: cleaned)
            }

        case .stopped:
            break
        }
    }

    private func triggerInstantWake(rawMatchedText: String, match: WakeMatch) {
        guard Date().timeIntervalSince(lastWakeTriggerDate) > 0.9 else { return }
        lastWakeTriggerDate = Date()

        standbyHealthTimer?.invalidate()
        standbyHealthTimer = nil
        standbySawNonWakeText = false
        standbyTranscriptWordCount = 0

        let cleanRemainder = match.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        NSLog("[Sia Audio] Wake word detected! raw='%@' remainder='%@'", rawMatchedText, cleanRemainder)

        // If user just called "Sia" / "Hey Sia" with no trailing command yet:
        // notify coordinator FIRST (ducks volume & shows HUD immediately), then IMMEDIATELY open
        // a brand-new active recognition session with ZERO ms gap so no spoken words are dropped!
        if cleanRemainder.isEmpty {
            onWakeWordDetected?(nil)
            startActiveListening(pushToTalk: false)
            return
        }

        // One-shot command ("Hey Sia open Spotify") — keep capturing smoothly with pre-roll for NVIDIA Parakeet!
        tapBridge.beginActiveCapture(preservePreRoll: true)
        mode = .activeListening(pushToTalk: false)
        isOneShotFromWake = true
        wakeMatchedPrefixNormalized = match.prefixBeforeRemainder
        wakeMatchedCharCount = max(0, rawMatchedText.count - match.remainder.count)
        liveTranscript = cleanRemainder
        currentActiveUtterance = cleanRemainder
        hasDetectedSpeech = true

        onWakeWordDetected?(cleanRemainder)
        scheduleAdaptiveSilenceEndpoint(for: cleanRemainder)
    }

    private func isDirectAlternativeWakeMatch(_ normWord: String, precededByGreeting: Bool) -> Bool {
        guard !normWord.isEmpty else { return false }
        let core = settings.coreWakeName
        if normWord == core { return true }
        if core == "sia" {
            let directAlts: Set<String> = ["sia", "siya", "siah", "sya", "seia", "shia", "shiya", "shea", "sira", "syra", "zia", "thea", "tia", "heysia", "hayesia", "haisia", "heysiya"]
            if settings.instantNameWake && directAlts.contains(normWord) {
                return true
            }
            if precededByGreeting {
                let prefixedAlts: Set<String> = ["see", "sea", "she", "c", "cia", "cya", "dia", "diya", "ria", "riya", "lia", "mia", "sierra", "sienna"]
                if directAlts.contains(normWord) || prefixedAlts.contains(normWord) {
                    return true
                }
            }
        }
        return false
    }

    private struct WakeMatch {
        let prefixBeforeRemainder: String
        let remainder: String
    }

    private func normalizeForWake(_ raw: String) -> String {
        SiaIntentParsers.normalizeForWake(raw)
    }

    /// Strict word-boundary wake-phrase matching ("Sia", "Hey Sia", phonetic variants).
    /// Never false-triggers on substrings inside words like "Asia", "amnesia", or "fantasia".
    private func matchWakePhrase(in rawText: String, preferLastOccurrence: Bool) -> WakeMatch? {
        guard let matched = SiaIntentParsers.matchWakePhrase(
            in: rawText,
            variants: settings.wakePhraseVariants,
            preferLastOccurrence: preferLastOccurrence
        ) else { return nil }
        return WakeMatch(prefixBeforeRemainder: matched.prefixBeforeRemainder, remainder: matched.remainder)
    }

    /// Adaptive endpointing: crisp short actions execute ~0.65s after you stop speaking;
    /// longer thoughts or dangling prepositions get more breathing room (~1.18s).
    private func scheduleAdaptiveSilenceEndpoint(for transcript: String) {
        silenceTimer?.invalidate()

        let lower = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = lower.split(separator: " ")
        let lastWord = String(words.last ?? "")

        let delay: TimeInterval
        if Self.continuationTailWords.contains(lastWord) {
            delay = 1.35
        } else if words.count <= 4 && Self.fastCommandPrefixes.contains(where: { lower.hasPrefix($0) }) {
            delay = 0.72
        } else {
            delay = 1.05
        }

        silenceTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .activeListening(let ptt) = self.mode, !ptt else { return }
                let finalPrompt = self.currentActiveUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
                self.finalizeActiveUtterance(finalPrompt)
            }
        }
    }

    private func scheduleNoSpeechTimeout(customDuration: Double? = nil) {
        noSpeechTimeoutTimer?.invalidate()
        let duration = customDuration ?? max(2.5, min(12.0, settings.listeningTimeoutSeconds))
        noSpeechTimeoutTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .activeListening(let ptt) = self.mode, !ptt, !self.hasDetectedSpeech else { return }
                self.teardownRecognitionOnly()
                self.onActiveListeningCancelled?()
            }
        }
    }

    private func finalizeActiveUtterance(_ prompt: String) {
        let wasOneShot = isOneShotFromWake
        let captured = tapBridge.stopAndDrainCapturedPCM()
        teardownRecognitionOnly()

        let appleTrimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let minSamples = Int(Double(max(8000, captured.sampleRate)) * 0.25)
        let hasUsableAudio = captured.data.count >= (minSamples * MemoryLayout<Float>.size)

        // Hybrid NVIDIA Parakeet MLX refinement:
        // Apple STT gives instant 60fps captions & endpointing; NVIDIA Parakeet TDT 0.6B refines the final
        // transcript locally on Apple Silicon Metal (~70ms) for dramatically higher accuracy on accents & commands!
        if settings.useNvidiaParakeetSTT && hasUsableAudio {
            let fallbackText = appleTrimmed
            let wakeVariants = settings.wakePhraseVariants
            let pcmData = captured.data
            let sr = captured.sampleRate

            Task { [weak self] in
                guard let self else { return }
                let refined = await Self.transcribeWithNvidiaParakeet(pcmFloat32: pcmData, sampleRate: sr)
                var finalPrompt = fallbackText

                if let rawParakeet = refined?.trimmingCharacters(in: .whitespacesAndNewlines), !rawParakeet.isEmpty {
                    var candidate = rawParakeet
                    if wasOneShot,
                       let wakeMatch = SiaIntentParsers.matchWakePhrase(in: rawParakeet, variants: wakeVariants, preferLastOccurrence: false) {
                        let rem = wakeMatch.remainder.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                        if !rem.isEmpty {
                            candidate = rem
                        }
                    } else if !wasOneShot,
                              let wakeMatch = SiaIntentParsers.matchWakePhrase(in: rawParakeet, variants: wakeVariants, preferLastOccurrence: false),
                              wakeMatch.prefixBeforeRemainder.split(separator: " ").count <= 2,
                              !wakeMatch.remainder.isEmpty {
                        candidate = wakeMatch.remainder
                    }
                    candidate = candidate.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
                    if !candidate.isEmpty {
                        NSLog("[Sia STT] NVIDIA Parakeet refined: '%@' (Apple: '%@')", candidate, fallbackText)
                        finalPrompt = candidate
                        self.liveTranscript = candidate
                    }
                }

                if finalPrompt.isEmpty {
                    self.onActiveListeningCancelled?()
                } else {
                    self.onActiveTranscriptFinished?(finalPrompt)
                }
            }
            return
        }

        if appleTrimmed.isEmpty {
            onActiveListeningCancelled?()
        } else {
            onActiveTranscriptFinished?(appleTrimmed)
        }
    }

    /// Calls Sia's local NVIDIA Parakeet MLX endpoint (`127.0.0.1:18421/transcribe`).
    /// Returns `nil` cleanly if Parakeet isn't ready or times out so Apple STT seamlessly takes over.
    private static func transcribeWithNvidiaParakeet(pcmFloat32: Data, sampleRate: Int) async -> String? {
        guard let url = URL(string: "http://127.0.0.1:18421/transcribe") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("\(sampleRate)", forHTTPHeaderField: "X-Sample-Rate")
        req.timeoutInterval = 2.5
        req.httpBody = pcmFloat32

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["text"] as? String else {
                return nil
            }
            return text
        } catch {
            return nil
        }
    }

    // MARK: - Clean Multi-Channel -> Mono Downmix & Real-Time Audio Level

    /// Extracts a clean 1-channel mono Float32 PCM buffer for maximum SFSpeechRecognizer accuracy.
    /// Supports Built-In multi-channel mics, VPIO echo-cancelled output, AND Bluetooth/AirPods HFP formats
    /// (16kHz/24kHz/Int16/interleaved) via AVAudioConverter fallback.
    private static func makeMonoBuffer(
        from buffer: AVAudioPCMBuffer,
        channelZeroOnly: Bool,
        converter: AVAudioConverter? = nil,
        targetFormat: AVAudioFormat? = nil
    ) -> AVAudioPCMBuffer {
        if let converter, let targetFormat,
           let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: buffer.frameLength) {
            var error: NSError?
            var provided = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }
            if error == nil, converted.frameLength > 0 {
                return converted
            }
        }

        let chCount = Int(buffer.format.channelCount)
        guard chCount > 1,
              let src = buffer.floatChannelData,
              let monoFormat = targetFormat ?? AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: buffer.format.sampleRate,
                  channels: 1,
                  interleaved: false
              ),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength) else {
            return buffer
        }
        mono.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        if let dst = mono.floatChannelData?[0] {
            if channelZeroOnly {
                memcpy(dst, src[0], frames * MemoryLayout<Float>.size)
            } else {
                let scale: Float = 1.0 / Float(chCount)
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<chCount {
                        sum += src[c][i]
                    }
                    dst[i] = sum * scale
                }
            }
        }
        return mono
    }

    private static func computeAudioMetrics(from buffer: AVAudioPCMBuffer) -> (Float, [Float]) {
        guard let channelData = buffer.floatChannelData?[0] else {
            return (0, Array(repeating: 0.12, count: 5))
        }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else {
            return (0, Array(repeating: 0.12, count: 5))
        }

        var sumSq: Float = 0
        for i in 0..<frameCount {
            let s = channelData[i]
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(frameCount))
        let normalized = min(1.0, max(0.0, (rms - 0.0025) * 11.5))

        let bandCount = 5
        let chunk = max(1, frameCount / bandCount)
        let weights: [Float] = [0.76, 1.08, 1.38, 1.08, 0.76]
        var bands = [Float](repeating: 0.12, count: bandCount)
        for b in 0..<bandCount {
            let start = b * chunk
            let end = min(frameCount, start + chunk)
            var bandSum: Float = 0
            for i in start..<end {
                bandSum += abs(channelData[i])
            }
            let avg = bandSum / Float(max(1, end - start))
            bands[b] = min(1.0, max(0.12, avg * 15.0 * weights[b]))
        }

        return (normalized, bands)
    }
}

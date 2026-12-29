import Foundation
import AVFoundation
import Speech
import Combine

/// Thread-safe bridge between the CoreAudio real-time tap thread and @MainActor recognition lifecycle.
private final class AudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var feedingEnabled: Bool = false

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

    func appendIfActive(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let activeReq = feedingEnabled ? request : nil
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

    var onWakeWordDetected: ((String?) -> Void)?
    var onActiveTranscriptFinished: ((String) -> Void)?
    var onActiveListeningCancelled: (() -> Void)?

    private var audioEngine = AVAudioEngine()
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

    // Voice-activity tracking to keep standby STT permanently fresh (zero hibernation lag)
    private var standbyTaskStartedAt: Date = Date()
    private var lastStandbyVoiceActivity: Date = .distantPast
    private var standbySawNonWakeText: Bool = false
    private var lastStandbyRMS: Float = 0.0

    private let settings = SiaSettings.shared

    private static let continuationTailWords: Set<String> = [
        "and", "or", "to", "in", "on", "for", "with", "at", "from", "of",
        "called", "named", "saying", "about", "the", "a", "an", "my", "is", "are"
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
        mode = .wakeWordStandby
        liveTranscript = ""
        hasDetectedSpeech = false
        isOneShotFromWake = false
        wakeMatchedPrefixNormalized = ""
        wakeMatchedCharCount = 0
        standbyTaskStartedAt = Date()
        standbySawNonWakeText = false
        micStatusMessage = settings.instantNameWake
            ? "Listening for “Sia” or “\(settings.wakePhrase)”"
            : "Listening for “\(settings.wakePhrase)”"

        startRecognitionSession(forStandby: true)
    }

    func startActiveListening(pushToTalk: Bool = false, initialRemainder: String? = nil) {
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
            scheduleNoSpeechTimeout()
        }
    }

    func finishPushToTalkAndSubmit() {
        guard case .activeListening = mode else { return }
        let captured = currentActiveUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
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
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "SiaAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Default MacBook microphone unavailable."])
        }

        let bridge = tapBridge
        // Small 512-frame tap (~10.6ms at 48kHz) minimizes audio capture delay
        inputNode.installTap(onBus: 0, bufferSize: 512, format: inputFormat) { [weak self] buffer, _ in
            bridge.appendIfActive(buffer)
            let (rms, bands) = Self.computeAudioMetrics(from: buffer)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch self.mode {
                case .activeListening:
                    self.audioLevel = self.audioLevel * 0.50 + rms * 0.50
                    for i in 0..<min(self.spectrumBands.count, bands.count) {
                        self.spectrumBands[i] = self.spectrumBands[i] * 0.46 + bands[i] * 0.54
                    }
                case .wakeWordStandby:
                    self.lastStandbyRMS = rms
                    if rms > 0.055 {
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

    private func startRecognitionSession(forStandby: Bool) {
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
        // `.confirmation` in standby optimizes Apple's decoder for instant short wake names ("Sia" / "Hey Sia"),
        // while `.search` in active mode handles full voice queries crisply.
        request.taskHint = forStandby ? .confirmation : .search
        if recognizer.supportsOnDeviceRecognition && !forceCloudFallback {
            request.requiresOnDeviceRecognition = true
        }
        if forStandby {
            // Keep standby contextual strings laser-focused on the wake name so Apple boosts its score heavily!
            request.contextualStrings = [
                "Sia", "Hey Sia", "Hi Sia", "OK Sia", "Siya", "Hey Siya",
                settings.wakePhrase, settings.coreWakeName,
                "open", "play", "timer", "volume", "screenshot"
            ]
        } else {
            request.contextualStrings = [
                "Sia", "Hey Sia", "Siya",
                settings.wakePhrase, settings.coreWakeName,
                "Google Chrome", "YouTube", "Safari", "Spotify", "WhatsApp",
                "VS Code", "Notion", "Terminal", "Finder", "Notes", "Slack", "Discord",
                "Documents", "Desktop", "Downloads", "Folder",
                "timer", "remind me", "screenshot", "clipboard", "summarize",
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
                    if !self.forceCloudFallback && (nsErr.code == 1101 || nsErr.code == 1110) {
                        self.forceCloudFallback = true
                    }
                    if case .wakeWordStandby = self.mode {
                        self.consecutiveStandbyErrors += 1
                        let backoff = min(1.0, 0.12 * Double(self.consecutiveStandbyErrors))
                        self.scheduleStandbyRestart(after: backoff)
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
            standbyHealthTimer?.invalidate()
            // Voice-activity-aware freshness monitor: silently recycles during quiet pauses
            // so Apple's speech recognizer NEVER hibernates or gets bogged down by old room chatter!
            standbyHealthTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, case .wakeWordStandby = self.mode else { return }
                    let now = Date()
                    let taskAge = now.timeIntervalSince(self.standbyTaskStartedAt)
                    let quietFor = now.timeIntervalSince(self.lastStandbyVoiceActivity)
                    let currentlyQuiet = self.lastStandbyRMS < 0.045 && quietFor >= 1.6

                    // 1. Flush non-wake room chatter promptly once room goes quiet
                    if self.standbySawNonWakeText && currentlyQuiet {
                        self.startWakeWordStandby()
                        return
                    }
                    // 2. Keep silent standby task permanently warm (< 16s old) without ever interrupting speech
                    if taskAge >= 16.0 && currentlyQuiet {
                        self.startWakeWordStandby()
                        return
                    }
                    // 3. Hard ceiling before Apple's 60s task timeout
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
        switch mode {
        case .wakeWordStandby:
            stopAudioEngineCompletely()
            startWakeWordStandby()
        case .activeListening(let ptt):
            stopAudioEngineCompletely()
            startActiveListening(pushToTalk: ptt)
        case .stopped:
            stopAudioEngineCompletely()
        }
    }

    // MARK: - First-Try Instant Wake Detection & Active Transcript Logic

    private func handleRecognitionResult(_ result: SFSpeechRecognitionResult) {
        switch mode {
        case .wakeWordStandby:
            let bestText = result.bestTranscription.formattedString
            if !bestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                standbySawNonWakeText = true
                lastHeardStandbySnippet = String(bestText.suffix(42))
            }

            // 1. Check ALL transcription hypotheses (often hypothesis #2/#3 has "Sia" 300ms earlier!)
            for transcription in result.transcriptions.prefix(6) {
                if let match = matchWakePhrase(in: transcription.formattedString, preferLastOccurrence: true) {
                    triggerInstantWake(rawMatchedText: transcription.formattedString, match: match)
                    return
                }
            }

            // 2. Check per-word `alternativeSubstrings` on the most recent spoken segments!
            //    Apple frequently keeps "Sia"/"Siya" inside alternativeSubstrings even when bestTranscription guesses "see"/"siri"!
            let recentSegments = Array(result.bestTranscription.segments.suffix(3))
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

        case .activeListening(let pushToTalk):
            let text = result.bestTranscription.formattedString
            var utterance = text

            if isOneShotFromWake {
                let normalizedFull = normalizeForWake(text)
                if !wakeMatchedPrefixNormalized.isEmpty,
                   normalizedFull.hasPrefix(wakeMatchedPrefixNormalized) {
                    utterance = String(normalizedFull.dropFirst(wakeMatchedPrefixNormalized.count))
                } else if let match = matchWakePhrase(in: text, preferLastOccurrence: false) {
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

        mode = .activeListening(pushToTalk: false)
        isOneShotFromWake = true
        wakeMatchedPrefixNormalized = match.prefixBeforeRemainder
        wakeMatchedCharCount = max(0, rawMatchedText.count - match.remainder.count)
        standbyHealthTimer?.invalidate()
        standbyHealthTimer = nil
        standbySawNonWakeText = false

        let cleanRemainder = match.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = cleanRemainder
        currentActiveUtterance = cleanRemainder
        hasDetectedSpeech = !cleanRemainder.isEmpty

        onWakeWordDetected?(cleanRemainder.isEmpty ? nil : cleanRemainder)

        if hasDetectedSpeech {
            scheduleAdaptiveSilenceEndpoint(for: cleanRemainder)
        } else {
            scheduleNoSpeechTimeout()
        }
    }

    private func isDirectAlternativeWakeMatch(_ normWord: String, precededByGreeting: Bool) -> Bool {
        guard !normWord.isEmpty else { return false }
        let core = settings.coreWakeName
        if normWord == core { return true }
        if core == "sia" {
            let directAlts: Set<String> = ["sia", "siya", "siah", "sya", "seia", "shia", "shiya", "shea", "sira", "syra", "zia", "thea", "tia"]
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
        raw.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strict word-boundary wake-phrase matching ("Sia", "Hey Sia", phonetic variants).
    /// Never false-triggers on substrings inside words like "Asia", "amnesia", or "fantasia".
    private func matchWakePhrase(in rawText: String, preferLastOccurrence: Bool) -> WakeMatch? {
        let normalized = normalizeForWake(rawText)
        guard !normalized.isEmpty else { return nil }

        let variants = settings.wakePhraseVariants // already sorted longest-first
        let fullRange = NSRange(normalized.startIndex..., in: normalized)

        for phrase in variants {
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            let pattern = "(?:^|\\s)(\(escaped))(?=\\s|$)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let matches = regex.matches(in: normalized, range: fullRange)
            guard let chosen = preferLastOccurrence ? matches.last : matches.first,
                  let matchRange = Range(chosen.range(at: 1), in: normalized) else {
                continue
            }

            let prefix = String(normalized[..<matchRange.upperBound])
            let trailing = String(normalized[matchRange.upperBound...])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            return WakeMatch(prefixBeforeRemainder: prefix, remainder: trailing)
        }
        return nil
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
            delay = 1.18
        } else if words.count <= 4 && Self.fastCommandPrefixes.contains(where: { lower.hasPrefix($0) }) {
            delay = 0.65
        } else {
            delay = 0.88
        }

        silenceTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .activeListening(let ptt) = self.mode, !ptt else { return }
                let finalPrompt = self.currentActiveUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
                self.finalizeActiveUtterance(finalPrompt)
            }
        }
    }

    private func scheduleNoSpeechTimeout() {
        noSpeechTimeoutTimer?.invalidate()
        let duration = max(2.5, min(12.0, settings.listeningTimeoutSeconds))
        noSpeechTimeoutTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .activeListening(let ptt) = self.mode, !ptt, !self.hasDetectedSpeech else { return }
                self.teardownRecognitionOnly()
                self.onActiveListeningCancelled?()
            }
        }
    }

    private func finalizeActiveUtterance(_ prompt: String) {
        teardownRecognitionOnly()
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            onActiveListeningCancelled?()
        } else {
            onActiveTranscriptFinished?(trimmed)
        }
    }

    // MARK: - Real-Time Audio Level & Symmetrical 5-Band Equalizer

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

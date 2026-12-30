import Foundation
import AVFoundation

struct NeuralVoiceOption: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String

    static let curated: [NeuralVoiceOption] = [
        NeuralVoiceOption(id: "af_heart", name: "Heart (Female · US)", description: "Warm, expressive, ultra-natural voice (Default)"),
        NeuralVoiceOption(id: "af_bella", name: "Bella (Female · US)", description: "Bright, smooth, engaging conversational voice"),
        NeuralVoiceOption(id: "af_sky", name: "Sky (Female · US)", description: "Airy, calm, modern Siri-like assistant"),
        NeuralVoiceOption(id: "af_sarah", name: "Sarah (Female · US)", description: "Clear, gentle, balanced tone"),
        NeuralVoiceOption(id: "bf_emma", name: "Emma (Female · UK)", description: "Polished, intelligent British female voice"),
        NeuralVoiceOption(id: "bf_isabella", name: "Isabella (Female · UK)", description: "Soft, refined British voice"),
        NeuralVoiceOption(id: "bm_george", name: "George (Male · UK)", description: "Calm British Jarvis-style male voice"),
        NeuralVoiceOption(id: "am_fenrir", name: "Fenrir (Male · US)", description: "Deep, cinematic male AI voice")
    ]

    static func displayName(for id: String) -> String {
        curated.first(where: { $0.id == id })?.name.components(separatedBy: " (").first ?? "Heart"
    }
}

/// Natural human-like neural voice synthesizer powered by local Kokoro-82M
/// with sentence-level streaming prefetch (ultra-low first-word latency),
/// real-time acoustic metering, and automatic macOS AVSpeechSynthesizer fallback.
@MainActor
final class VoiceSynthesizer: NSObject, ObservableObject, @preconcurrency AVSpeechSynthesizerDelegate, @preconcurrency AVAudioPlayerDelegate {
    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var speakingLevel: Float = 0.0
    @Published private(set) var neuralEngineReady: Bool = false
    @Published private(set) var engineLabel: String = "Warming up Neural Voice..."
    @Published private(set) var sttInstalled: Bool = false
    @Published private(set) var sttEngineReady: Bool = false
    @Published private(set) var sttEngineLabel: String = "Apple On-Device Speech"

    var onFinishedSpeaking: (() -> Void)?

    private let voiceServerPort = 18421
    private var voiceServerProcess: Process?
    private var audioPlayer: AVAudioPlayer?
    private var fallbackSynthesizer = AVSpeechSynthesizer()
    private var meterTimer: Timer?
    private var fallbackPhase: Double = 0
    private let settings = SiaSettings.shared

    // Streaming / sentence-pipelined playback queue
    private var speechGeneration: Int = 0
    private var pendingSentences: [String] = []
    private var prefetchedTasks: [Task<Data?, Never>] = []
    private var isStreamOpen: Bool = false
    private var isPlayingSentence: Bool = false
    private var isStartingNeuralEngine: Bool = false
    private var queueDriverTask: Task<Void, Never>?
    private var playbackContinuation: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        fallbackSynthesizer.delegate = self
    }

    // MARK: - Local Kokoro-82M Daemon Lifecycle

    func startNeuralEngineIfInstalled() {
        guard !isStartingNeuralEngine else { return }
        isStartingNeuralEngine = true
        Task {
            defer { self.isStartingNeuralEngine = false }
            if await checkNeuralHealth() {
                neuralEngineReady = true
                engineLabel = "Kokoro-82M Neural Voice"
                return
            }

            if let existing = voiceServerProcess, existing.isRunning {
                existing.terminate()
                voiceServerProcess = nil
            }

            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? home.appendingPathComponent("Library/Application Support")

            var rootPaths: [String] = []
            let customPath = settings.customVoiceEnginePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !customPath.isEmpty {
                rootPaths.append((customPath as NSString).expandingTildeInPath)
            }
            if let envPath = ProcessInfo.processInfo.environment["SIA_VOICE_ENGINE_DIR"], !envPath.isEmpty {
                rootPaths.append((envPath as NSString).expandingTildeInPath)
            }
            if let resURL = Bundle.main.resourceURL {
                rootPaths.append(resURL.appendingPathComponent("voice-engine").path)
            }
            rootPaths.append(appSupport.appendingPathComponent("Sia/voice-engine").path)
            rootPaths.append(Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("voice-engine").path)
            rootPaths.append(Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("voice-engine").path)
            rootPaths.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("voice-engine").path)
            rootPaths.append(home.appendingPathComponent("Documents/Sia/voice-engine").path)

            guard let engineDir = rootPaths.first(where: {
                fm.fileExists(atPath: "\($0)/.venv/bin/python") &&
                fm.fileExists(atPath: "\($0)/models/kokoro-v1.0.onnx")
            }) else {
                neuralEngineReady = false
                engineLabel = "System Voice"
                return
            }

            engineLabel = "Warming up Neural Voice..."
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "\(engineDir)/.venv/bin/python")
            proc.arguments = ["\(engineDir)/server.py"]
            proc.currentDirectoryURL = URL(fileURLWithPath: engineDir)
            var env = ProcessInfo.processInfo.environment
            env["SIA_STT_MODEL"] = settings.nvidiaParakeetModel
            proc.environment = env
            // Use nullDevice instead of unread Pipe() so the OS pipe buffer can NEVER fill and deadlock Python!
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice

            do {
                try proc.run()
                voiceServerProcess = proc
            } catch {
                engineLabel = "System Voice"
                return
            }

            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 280_000_000)
                if await checkNeuralHealth() {
                    neuralEngineReady = true
                    engineLabel = "Kokoro-82M Neural Voice"
                    pollParakeetWarmupIfNeeded()
                    return
                }
            }
            engineLabel = "System Voice"
        }
    }

    private func pollParakeetWarmupIfNeeded() {
        Task {
            for _ in 0..<45 {
                if sttEngineReady || !sttInstalled { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                _ = await checkNeuralHealth()
            }
        }
    }

    func switchParakeetModel(_ modelID: String) {
        guard let url = URL(string: "http://127.0.0.1:\(voiceServerPort)/stt/model") else { return }
        Task {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 3.0
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": modelID])
            _ = try? await URLSession.shared.data(for: req)
            sttEngineReady = false
            sttEngineLabel = "Loading NVIDIA Parakeet…"
            pollParakeetWarmupIfNeeded()
        }
    }

    func shutdownNeuralEngine() {
        stop()
        if let proc = voiceServerProcess, proc.isRunning {
            proc.terminate()
        }
        voiceServerProcess = nil
    }

    func checkNeuralHealth() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(voiceServerPort)/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.0
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let installed = (obj["stt_installed"] as? Bool) ?? false
                let ready = (obj["stt_ready"] as? Bool) ?? false
                let loading = (obj["stt_loading"] as? Bool) ?? false
                let model = (obj["stt_model"] as? String) ?? ""
                let shortModel = model.contains("v3") ? "Parakeet TDT 0.6B v3" : "Parakeet TDT 0.6B v2"
                self.sttInstalled = installed
                self.sttEngineReady = ready
                if !settings.useNvidiaParakeetSTT {
                    self.sttEngineLabel = "Apple On-Device Speech"
                } else if ready {
                    self.sttEngineLabel = "NVIDIA \(shortModel) (MLX)"
                } else if loading {
                    self.sttEngineLabel = "Warming up NVIDIA Parakeet…"
                } else if installed {
                    self.sttEngineLabel = "NVIDIA Parakeet (Starting…)"
                } else {
                    self.sttEngineLabel = "Apple On-Device Speech"
                }
            }
            return true
        } catch {
            self.sttEngineReady = false
            return false
        }
    }

    // MARK: - Full-Text & Streaming Sentence Speech

    func speak(_ rawText: String) {
        guard settings.speakResponses else {
            onFinishedSpeaking?()
            return
        }
        let cleaned = sanitizeForSpeech(rawText)
        guard !cleaned.isEmpty else {
            onFinishedSpeaking?()
            return
        }

        beginStreamingSpeech()
        let sentences = splitIntoSentences(cleaned)
        for s in sentences {
            enqueueSentence(s)
        }
        finishStreamingSpeech()
    }

    /// Starts a live streaming speech session — call `enqueueSentence` as LLM sentences complete,
    /// then `finishStreamingSpeech()` when the stream ends.
    func beginStreamingSpeech() {
        stop()
        guard settings.speakResponses else { return }
        isStreamOpen = true
        isSpeaking = true
        let gen = speechGeneration
        startQueueDriver(generation: gen)
    }

    func enqueueSentence(_ rawSentence: String) {
        guard settings.speakResponses, isStreamOpen else { return }
        let cleaned = sanitizeForSpeech(rawSentence)
        guard !cleaned.isEmpty else { return }

        pendingSentences.append(cleaned)
        // Immediately kick off Kokoro synthesis in parallel (prefetch pipeline!)
        let task = Task<Data?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.synthesizeWithKokoro(text: cleaned)
        }
        prefetchedTasks.append(task)
    }

    func finishStreamingSpeech() {
        isStreamOpen = false
    }

    func stop() {
        speechGeneration &+= 1
        isStreamOpen = false
        queueDriverTask?.cancel()
        queueDriverTask = nil

        for t in prefetchedTasks { t.cancel() }
        prefetchedTasks.removeAll()
        pendingSentences.removeAll()

        audioPlayer?.stop()
        audioPlayer = nil

        if fallbackSynthesizer.isSpeaking {
            fallbackSynthesizer.stopSpeaking(at: .immediate)
        }

        resumePlaybackContinuationIfNeeded()
        stopMetering()
        isPlayingSentence = false
        isSpeaking = false
    }

    // MARK: - Pipelined Queue Driver

    private func startQueueDriver(generation: Int) {
        queueDriverTask?.cancel()
        queueDriverTask = Task { [weak self] in
            guard let self else { return }

            while true {
                guard !Task.isCancelled, self.speechGeneration == generation else { return }

                if self.pendingSentences.isEmpty {
                    if !self.isStreamOpen {
                        break
                    }
                    try? await Task.sleep(nanoseconds: 35_000_000)
                    continue
                }

                let sentence = self.pendingSentences.removeFirst()
                let synthTask = self.prefetchedTasks.removeFirst()
                let wavData = await synthTask.value

                guard !Task.isCancelled, self.speechGeneration == generation else { return }

                if let wavData {
                    self.neuralEngineReady = true
                    self.engineLabel = "Kokoro-82M Neural Voice"
                    await self.playWAVAndWait(data: wavData, generation: generation)
                } else {
                    await self.speakFallbackAndWait(sentence, generation: generation)
                }
            }

            guard !Task.isCancelled, self.speechGeneration == generation else { return }
            self.stopMetering()
            self.isSpeaking = false
            self.isPlayingSentence = false
            self.onFinishedSpeaking?()
        }
    }

    private func playWAVAndWait(data: Data, generation: Int) async {
        guard speechGeneration == generation else { return }
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.isMeteringEnabled = true
            player.prepareToPlay()
            audioPlayer = player
            isPlayingSentence = true
            startRealAudioMetering()

            await withCheckedContinuation { continuation in
                self.playbackContinuation = continuation
                if !player.play() {
                    self.resumePlaybackContinuationIfNeeded()
                }
            }
        } catch {
            audioPlayer = nil
            isPlayingSentence = false
        }
    }

    private func speakFallbackAndWait(_ text: String, generation: Int) async {
        guard speechGeneration == generation, !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.name == "Samantha" })
            ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = settings.speechRate
        isPlayingSentence = true
        startFallbackPulse()

        await withCheckedContinuation { continuation in
            self.playbackContinuation = continuation
            self.fallbackSynthesizer.speak(utterance)
        }
    }

    private func resumePlaybackContinuationIfNeeded() {
        if let cont = playbackContinuation {
            playbackContinuation = nil
            cont.resume()
        }
    }

    // MARK: - Kokoro-82M HTTP Synthesis + Acoustic Metering

    private func synthesizeWithKokoro(text: String) async -> Data? {
        guard let url = URL(string: "http://127.0.0.1:\(voiceServerPort)/speak") else { return nil }

        let speed = 1.03 + Double(settings.speechRate - 0.51) * 1.4
        let voice = settings.neuralVoiceID.isEmpty ? "af_heart" : settings.neuralVoiceID

        let bodyObj: [String: Any] = [
            "text": text,
            "voice": voice,
            "speed": max(0.85, min(1.28, speed))
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 14.0
        req.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count > 100 else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private func startRealAudioMetering() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let player = self.audioPlayer, player.isPlaying else { return }
                player.updateMeters()
                let avg = player.averagePower(forChannel: 0)
                let peak = player.peakPower(forChannel: 0)
                // Blend average & peak dB with natural syllable curve so the orb breathes with speech cadence
                let blendedDB = avg * 0.72 + peak * 0.28
                let linear = max(0.0, min(1.0, (blendedDB + 46.0) / 38.0))
                let shaped = pow(linear, 1.35)
                let alpha: Float = shaped > self.speakingLevel ? 0.32 : 0.18
                self.speakingLevel = self.speakingLevel * (1.0 - alpha) + shaped * alpha
            }
        }
    }

    private func startFallbackPulse() {
        meterTimer?.invalidate()
        fallbackPhase = 0
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isSpeaking else { return }
                self.fallbackPhase += 0.28
                let w = 0.32 + 0.22 * sin(self.fallbackPhase) + 0.14 * cos(self.fallbackPhase * 2.4)
                self.speakingLevel = Float(max(0.10, min(0.88, w)))
            }
        }
    }

    private func stopMetering() {
        meterTimer?.invalidate()
        meterTimer = nil
        speakingLevel = 0.0
    }

    private func splitIntoSentences(_ text: String) -> [String] {
        // Short replies stay single-shot for lowest overhead
        if text.count <= 130 { return [text] }
        let pattern = #"[^.!?]+[.!?]+(?:\s+|$)|[^.!?]+$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [text] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let raw = matches.compactMap { m -> String? in
            guard let r = Range(m.range, in: text) else { return nil }
            let piece = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            return piece.isEmpty ? nil : piece
        }
        return raw.isEmpty ? [text] : raw
    }

    private func sanitizeForSpeech(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"\*\*(.*?)\*\*"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^#+\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^[\-\*•]\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n+"#, with: ". ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\.\s*\."#, with: ".", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Delegates

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        audioPlayer = nil
        isPlayingSentence = false
        resumePlaybackContinuationIfNeeded()
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayer = nil
        isPlayingSentence = false
        resumePlaybackContinuationIfNeeded()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        isPlayingSentence = false
        resumePlaybackContinuationIfNeeded()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        isPlayingSentence = false
        resumePlaybackContinuationIfNeeded()
    }
}

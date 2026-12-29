import Foundation
import AVFoundation

/// Synthesizes crisp, ultra-subtle macOS chimes programmatically with pre-warmed audio buffers (< 5ms latency).
final class SoundFX {
    static let shared = SoundFX()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let queue = DispatchQueue(label: "com.sia.soundfx", qos: .userInteractive)
    private var isSetup = false
    private var configObserver: NSObjectProtocol?

    private var wakeBuffer: AVAudioPCMBuffer?
    private var endListenBuffer: AVAudioPCMBuffer?
    private var errorBuffer: AVAudioPCMBuffer?
    private var timerDoneBuffer: AVAudioPCMBuffer?

    private init() {
        self.format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        self.wakeBuffer = Self.renderNotes(
            [(freq: 659.25, dur: 0.055, gain: 0.34), (freq: 987.77, dur: 0.105, gain: 0.40)],
            format: format
        )
        self.endListenBuffer = Self.renderNotes(
            [(freq: 659.25, dur: 0.06, gain: 0.22), (freq: 493.88, dur: 0.09, gain: 0.20)],
            format: format
        )
        self.errorBuffer = Self.renderNotes(
            [(freq: 330.0, dur: 0.08, gain: 0.24), (freq: 261.63, dur: 0.12, gain: 0.22)],
            format: format
        )
        self.timerDoneBuffer = Self.renderNotes(
            [
                (freq: 783.99, dur: 0.10, gain: 0.36),
                (freq: 987.77, dur: 0.10, gain: 0.38),
                (freq: 1174.66, dur: 0.18, gain: 0.42)
            ],
            format: format
        )

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.queue.async {
                self?.isSetup = false
            }
        }
    }

    deinit {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// Pre-warms the audio output engine on app startup so the very first wake chime has zero cold-start lag.
    func prewarm() {
        queue.async { [weak self] in
            self?.ensureEngineRunning()
        }
    }

    private func ensureEngineRunning() {
        if !isSetup {
            if player.isPlaying { player.stop() }
            if engine.isRunning { engine.stop() }
            engine.reset()
            if !engine.attachedNodes.contains(player) {
                engine.attach(player)
            }
            // Connect player -> mainMixerNode using buffer's 44.1kHz mono format; mainMixerNode handles
            // automatic sample-rate conversion to whatever AirPods / Bluetooth / Built-in output rate is active!
            engine.connect(player, to: engine.mainMixerNode, format: format)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            engine.mainMixerNode.outputVolume = 0.26
            engine.prepare()
            isSetup = true
        }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                // Force clean rebuild on next chime (handles AirPods A2DP/HFP route transitions)
                isSetup = false
                return
            }
        }
        if !player.isPlaying {
            player.play()
        }
    }

    func playWakeChime() {
        playPreRendered(wakeBuffer)
    }

    func playEndListenChime() {
        playPreRendered(endListenBuffer)
    }

    func playErrorTone() {
        playPreRendered(errorBuffer)
    }

    func playTimerCompleteChime() {
        playPreRendered(timerDoneBuffer)
    }

    private func playPreRendered(_ buffer: AVAudioPCMBuffer?) {
        guard let buffer else { return }
        guard UserDefaults.standard.object(forKey: "sia.soundEffectsEnabled") as? Bool ?? true else {
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.ensureEngineRunning()
            self.player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        }
    }

    private static func renderNotes(
        _ notes: [(freq: Double, dur: Double, gain: Double)],
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let totalSamples = notes.reduce(0) { $0 + Int($1.dur * sr) }
        guard totalSamples > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalSamples)),
              let channel = buffer.floatChannelData?[0] else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(totalSamples)
        var cursor = 0

        for note in notes {
            let count = Int(note.dur * sr)
            for i in 0..<count {
                let t = Double(i) / sr
                let progress = Double(i) / Double(max(1, count))
                let attack = min(1.0, progress * 16.0)
                let decay = pow(1.0 - progress, 1.85)
                let env = attack * decay
                let sample = (sin(2.0 * .pi * note.freq * t) + 0.16 * sin(4.0 * .pi * note.freq * t)) * env * note.gain
                channel[cursor + i] = Float(sample)
            }
            cursor += count
        }

        return buffer
    }
}

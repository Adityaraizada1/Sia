import Foundation
import SwiftUI
import AppKit
import Combine

/// Central orchestrator linking Dock Click, Instant Wake ("Sia" / "Hey Sia"), Smart Option Hotkey,
/// Zero-Delay Mic STT, Local Streaming AI Brain, Pipelined Neural TTS, Timers/Notes, and Floating Liquid Glass HUD.
@MainActor
final class SiaCoordinator: ObservableObject {
    static let shared = SiaCoordinator()

    @Published var phase: AssistantPhase = .idle
    @Published var activeUserPrompt: String = ""
    @Published var latestEntry: ConversationEntry? = nil
    @Published var history: [ConversationEntry] = []
    @Published var isHUDVisible: Bool = false
    /// Drives SwiftUI's silky spring appear / disappear transition independently of NSPanel visibility.
    @Published var hudPresented: Bool = false
    @Published var showingCompactOnly: Bool = true
    @Published var isTypingMode: Bool = false
    @Published var globalHotkeyActive: Bool = false

    let settings = SiaSettings.shared
    let permissions = PermissionsManager.shared
    let voiceEngine = AudioVoiceEngine()
    let synthesizer = VoiceSynthesizer()
    let brain = SiaBrain()
    let productivity = SiaProductivityStore.shared
    let hotkeyMonitor = OptionKeyMonitor()

    private var hudPanel: FloatingHUDPanel?
    private var autoDismissTimer: Timer?
    private var listeningWatchdogTimer: Timer?
    private var pendingQuickDismissDelay: Double?
    private var isHUDHovered: Bool = false
    private var isHUDInputFocused: Bool = false
    private var currentTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        wireCallbacks()
    }

    func start() {
        permissions.refresh()
        SoundFX.shared.prewarm()
        setupHUDPanelIfNeeded()
        startHotkeyMonitor()
        synthesizer.startNeuralEngineIfInstalled()

        Task {
            await brain.refreshOllamaStatus()
        }

        if permissions.microphoneGranted && permissions.speechRecognitionGranted && settings.wakeWordEnabled {
            voiceEngine.startWakeWordStandby()
        } else {
            voiceEngine.stopAll()
        }
    }

    func shutdown() {
        cancelAllTimers()
        voiceEngine.stopAll()
        hotkeyMonitor.stop()
        synthesizer.shutdownNeuralEngine()
        AudioDuckingManager.shared.restoreImmediatelyOnShutdown()
    }

    func restartHotkeyMonitor() {
        startHotkeyMonitor()
    }

    func refreshWakeWordState() {
        if phase == .idle {
            if settings.wakeWordEnabled && permissions.microphoneGranted && permissions.speechRecognitionGranted {
                voiceEngine.startWakeWordStandby()
            } else {
                voiceEngine.stopAll()
            }
        }
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        voiceEngine.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        synthesizer.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        brain.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        productivity.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        productivity.onTimerCompleted = { [weak self] timer in
            self?.handleTimerCompleted(timer)
        }

        // Automatically attach global Option hotkey the moment Accessibility permission is granted
        permissions.$accessibilityGranted
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] granted in
                guard let self, granted, !self.globalHotkeyActive else { return }
                self.restartHotkeyMonitor()
            }
            .store(in: &cancellables)

        voiceEngine.onWakeWordDetected = { [weak self] remainder in
            guard let self else { return }
            self.handleWakeWordTriggered(remainder: remainder)
        }

        voiceEngine.onActiveTranscriptFinished = { [weak self] transcript in
            guard let self else { return }
            self.listeningWatchdogTimer?.invalidate()
            self.listeningWatchdogTimer = nil
            self.handleSubmittedQuery(transcript)
        }

        voiceEngine.onActiveListeningCancelled = { [weak self] in
            guard let self else { return }
            SoundFX.shared.playEndListenChime()
            self.dismissHUD()
        }

        synthesizer.onFinishedSpeaking = { [weak self] in
            guard let self else { return }
            // Restore any ducked video/system volume once Sia finishes speaking!
            AudioDuckingManager.shared.restoreVolume(animated: true)
            if case .speaking = self.phase {
                self.scheduleAutoDismiss(overrideDelay: self.pendingQuickDismissDelay)
                // Resume wake-word standby promptly once TTS audio finishes
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                    guard let self, !self.synthesizer.isSpeaking else { return }
                    if self.settings.wakeWordEnabled {
                        if case .speaking = self.phase {
                            self.voiceEngine.startWakeWordStandby()
                        } else if case .idle = self.phase {
                            self.voiceEngine.startWakeWordStandby()
                        }
                    } else {
                        self.voiceEngine.stopAll()
                    }
                }
            }
        }

        hotkeyMonitor.modeProvider = { [weak self] in
            self?.settings.optionKeyMode ?? .smart
        }
        hotkeyMonitor.isHUDVisibleProvider = { [weak self] in
            self?.isHUDVisible ?? false
        }
        hotkeyMonitor.onToggleListening = { [weak self] in
            guard let self else { return }
            self.handleOptionToggle()
        }
        hotkeyMonitor.onPushToTalkStart = { [weak self] in
            guard let self else { return }
            self.summonListening(pushToTalk: true)
        }
        hotkeyMonitor.onPushToTalkEnd = { [weak self] in
            guard let self else { return }
            if case .listening = self.phase {
                SoundFX.shared.playEndListenChime()
                self.voiceEngine.finishPushToTalkAndSubmit()
            }
        }
        hotkeyMonitor.onEscapePressed = { [weak self] in
            self?.dismissHUD()
        }
    }

    private func startHotkeyMonitor() {
        hotkeyMonitor.start()
        globalHotkeyActive = hotkeyMonitor.isRunningGlobalTap
    }

    private func setupHUDPanelIfNeeded() {
        guard hudPanel == nil else { return }
        let view = AssistantHUDView(coordinator: self)
        hudPanel = FloatingHUDPanel(rootView: AnyView(view))
    }

    // MARK: - User Interactions

    private func handleOptionToggle() {
        switch phase {
        case .listening:
            dismissHUD()
        case .speaking:
            summonListening(pushToTalk: false)
        case .thinking:
            currentTask?.cancel()
            summonListening(pushToTalk: false)
        case .idle, .error:
            summonListening(pushToTalk: false)
        }
    }

    private func handleWakeWordTriggered(remainder: String?) {
        cancelAllTimers()
        currentTask?.cancel()
        synthesizer.stop()

        // Step 1: Smoothly duck any playing YouTube/video/system volume FIRST, then appear!
        if settings.autoDuckMedia {
            AudioDuckingManager.shared.duckForListening()
        }

        SoundFX.shared.playWakeChime()
        isTypingMode = false
        showingCompactOnly = true
        pendingQuickDismissDelay = nil
        activeUserPrompt = remainder ?? ""
        phase = .listening
        presentHUD(expanded: false)
        if remainder == nil || remainder?.isEmpty == true {
            armListeningWatchdog(pushToTalk: false)
        }
    }

    private func handleTimerCompleted(_ timer: SiaTimerItem) {
        cancelAllTimers()
        SoundFX.shared.playTimerCompleteChime()

        let message = timer.label.lowercased() == "timer"
            ? "Your \(SiaProductivityStore.spokenDuration(timer.durationSeconds)) timer is done."
            : "Reminder: \(timer.label). Your \(SiaProductivityStore.spokenDuration(timer.durationSeconds)) timer is up."

        let entry = ConversationEntry(
            timestamp: Date(),
            userPrompt: "Timer Finished",
            assistantReply: message,
            toolsUsed: ["timer"],
            actionBadges: ["Timer Complete"]
        )
        latestEntry = entry
        history.insert(entry, at: 0)
        if history.count > 25 { history.removeLast() }

        isTypingMode = false
        showingCompactOnly = false
        phase = .speaking
        presentHUD(expanded: true)

        if settings.speakResponses {
            synthesizer.speak(message)
        } else {
            scheduleAutoDismiss(overrideDelay: 8.0)
        }
    }

    func summonListening(pushToTalk: Bool) {
        cancelAllTimers()
        currentTask?.cancel()
        synthesizer.stop()

        permissions.refresh()
        if !permissions.microphoneGranted || !permissions.speechRecognitionGranted {
            Task {
                let micOK = await permissions.requestMicrophone()
                let speechOK = await permissions.requestSpeechRecognition()
                if micOK && speechOK {
                    self.summonListening(pushToTalk: pushToTalk)
                } else {
                    self.isTypingMode = false
                    self.showingCompactOnly = true
                    self.phase = .error("Enable Microphone & Speech in Settings")
                    self.presentHUD(expanded: false)
                    SoundFX.shared.playErrorTone()
                    self.scheduleAutoDismiss(overrideDelay: 3.5)
                }
            }
            return
        }

        // Smoothly duck any playing YouTube/video/system audio before appearing & listening
        if settings.autoDuckMedia {
            AudioDuckingManager.shared.duckForListening()
        }

        SoundFX.shared.playWakeChime()
        isTypingMode = false
        showingCompactOnly = true
        pendingQuickDismissDelay = nil
        activeUserPrompt = ""
        phase = .listening
        presentHUD(expanded: false)
        voiceEngine.startActiveListening(pushToTalk: pushToTalk)
        armListeningWatchdog(pushToTalk: pushToTalk)
    }

    /// Opens the sleek floating pill directly in Spotlight-style typing mode.
    func summonTypingMode() {
        cancelAllTimers()
        currentTask?.cancel()
        synthesizer.stop()
        voiceEngine.stopListeningForProcessing()

        if settings.autoDuckMedia {
            AudioDuckingManager.shared.duckForListening()
        }

        isTypingMode = true
        showingCompactOnly = true
        phase = .listening
        presentHUD(expanded: false, typingBar: true)
        hudPanel?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }

    func submitTypedPrompt(_ prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cancelAllTimers()
        synthesizer.stop()
        voiceEngine.stopListeningForProcessing()
        isTypingMode = false
        handleSubmittedQuery(trimmed)
    }

    func showHistoryEntry(_ entry: ConversationEntry) {
        cancelAllTimers()
        synthesizer.stop()
        isTypingMode = false
        latestEntry = entry
        showingCompactOnly = false
        phase = .speaking
        presentHUD(expanded: true, hasRichContent: entry.snapshot != nil || !entry.webResults.isEmpty)
        scheduleAutoDismiss(overrideDelay: 8.0)
    }

    func runQuickMacInspection() {
        submitTypedPrompt("What all tasks are running on my laptop right now?")
    }

    func stopSpeaking() {
        synthesizer.stop()
        AudioDuckingManager.shared.restoreVolume(animated: true)
        scheduleAutoDismiss()
        if settings.wakeWordEnabled {
            voiceEngine.startWakeWordStandby()
        } else {
            voiceEngine.stopAll()
        }
    }

    func dismissHUD() {
        cancelAllTimers()
        currentTask?.cancel()
        synthesizer.stop()
        isHUDHovered = false
        isHUDInputFocused = false
        isTypingMode = false
        pendingQuickDismissDelay = nil
        phase = .idle
        showingCompactOnly = true

        // Smoothly bring ducked video/system volume right back up when Sia disappears!
        AudioDuckingManager.shared.restoreVolume(animated: true)

        if isHUDVisible {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.90)) {
                hudPresented = false
            }
            hudPanel?.scheduleOrderOut(after: 0.24) { [weak self] in
                Task { @MainActor in
                    guard let self, !self.hudPresented else { return }
                    self.isHUDVisible = false
                }
            }
        }

        if settings.wakeWordEnabled && permissions.microphoneGranted && permissions.speechRecognitionGranted {
            voiceEngine.startWakeWordStandby()
        } else {
            voiceEngine.stopAll()
        }
    }

    func setHUDHovered(_ hovering: Bool) {
        isHUDHovered = hovering
        if hovering {
            autoDismissTimer?.invalidate()
            autoDismissTimer = nil
        } else if isHUDVisible && !isHUDInputFocused && !synthesizer.isSpeaking && phase == .speaking {
            scheduleAutoDismiss()
        }
    }

    func setHUDInputFocused(_ focused: Bool) {
        isHUDInputFocused = focused
        if focused {
            autoDismissTimer?.invalidate()
            autoDismissTimer = nil
        } else if isHUDVisible && !isHUDHovered && !synthesizer.isSpeaking && phase == .speaking {
            scheduleAutoDismiss()
        }
    }

    // MARK: - Brain Execution Pipeline (Streaming Text + Pipelined Neural Speech!)

    private func handleSubmittedQuery(_ prompt: String) {
        cancelAllTimers()
        currentTask?.cancel()
        voiceEngine.stopListeningForProcessing()

        activeUserPrompt = prompt
        isTypingMode = false
        showingCompactOnly = true
        pendingQuickDismissDelay = nil
        phase = .thinking(status: "Thinking")
        presentHUD(expanded: false)

        let entryID = UUID()
        var startedStreamingSpeech = false

        currentTask = Task { [weak self] in
            guard let self else { return }

            let result = await self.brain.process(
                userPrompt: prompt,
                onStatusUpdate: { status in
                    Task { @MainActor in
                        guard !Task.isCancelled else { return }
                        if case .thinking = self.phase {
                            self.phase = .thinking(status: status)
                        }
                    }
                },
                onPartialReply: { partialText, badges, snap, webResults, webURL in
                    guard !Task.isCancelled else { return }
                    let liveEntry = ConversationEntry(
                        id: entryID,
                        timestamp: Date(),
                        userPrompt: prompt,
                        assistantReply: partialText,
                        toolsUsed: [],
                        actionBadges: badges,
                        snapshot: snap,
                        webResults: webResults,
                        webSearchURL: webURL,
                        usedOfflineFallback: false,
                        isStreaming: true
                    )
                    self.latestEntry = liveEntry
                    if self.showingCompactOnly {
                        self.showingCompactOnly = false
                        self.phase = .speaking
                        self.presentHUD(expanded: true, hasRichContent: snap != nil || !webResults.isEmpty)
                    }
                },
                onCompleteSentence: self.settings.speakResponses ? { sentence in
                    guard !Task.isCancelled else { return }
                    if !startedStreamingSpeech {
                        startedStreamingSpeech = true
                        AudioDuckingManager.shared.prepareForSiaSpeech()
                        self.synthesizer.beginStreamingSpeech()
                    }
                    self.synthesizer.enqueueSentence(sentence)
                } : nil
            )

            guard !Task.isCancelled else {
                if startedStreamingSpeech { self.synthesizer.stop() }
                return
            }

            let finalEntry = ConversationEntry(
                id: entryID,
                timestamp: Date(),
                userPrompt: prompt,
                assistantReply: result.reply,
                toolsUsed: result.toolsUsed,
                actionBadges: result.actionBadges,
                snapshot: result.snapshot,
                webResults: result.webResults,
                webSearchURL: result.webSearchURL,
                usedOfflineFallback: result.usedOfflineFallback,
                isStreaming: false,
                isCompactConfirmation: result.isCompactConfirmation,
                quickDismissDelay: result.quickDismissDelay
            )
            self.latestEntry = finalEntry
            self.history.insert(finalEntry, at: 0)
            if self.history.count > 25 {
                self.history.removeLast()
            }

            let hasRich = result.snapshot != nil || !result.webResults.isEmpty
            let useCompactCaption = result.isCompactConfirmation && !hasRich
            self.pendingQuickDismissDelay = result.quickDismissDelay
            self.showingCompactOnly = useCompactCaption
            self.phase = .speaking
            self.presentHUD(expanded: !useCompactCaption, hasRichContent: hasRich)

            if startedStreamingSpeech && result.alreadyStreamedSpeech {
                self.synthesizer.finishStreamingSpeech()
            } else if self.settings.speakResponses {
                if startedStreamingSpeech { self.synthesizer.stop() }
                AudioDuckingManager.shared.prepareForSiaSpeech()
                self.synthesizer.speak(result.reply)
            } else {
                AudioDuckingManager.shared.restoreVolume(animated: true)
                let delay = result.quickDismissDelay ?? (hasRich ? max(8.5, self.settings.autoDismissSeconds) : nil)
                self.scheduleAutoDismiss(overrideDelay: delay)
                if self.settings.wakeWordEnabled {
                    self.voiceEngine.startWakeWordStandby()
                } else {
                    self.voiceEngine.stopAll()
                }
            }
        }
    }

    /// Allows the expanded HUD card to grow taller when user expands additional web results.
    func updateExpandedHUDHeight(extraTall: Bool) {
        guard isHUDVisible, !showingCompactOnly else { return }
        hudPanel?.resizeTopCenter(width: 528, height: extraTall ? 650 : 575, animated: true)
    }

    // MARK: - Panel Layout, Listening Watchdog & Auto-Dismiss

    private func presentHUD(expanded: Bool, hasRichContent: Bool = false, typingBar: Bool = false) {
        setupHUDPanelIfNeeded()
        let width: CGFloat = expanded ? 528 : (typingBar ? 500 : 496)
        let height: CGFloat = expanded ? (hasRichContent ? 575 : 385) : 148

        if !isHUDVisible || !hudPresented {
            isHUDHovered = false
            isHUDVisible = true
            hudPresented = false
            hudPanel?.prepareAndShow(width: width, height: height)
            // Trigger smooth spring entrance on next render tick
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isHUDVisible else { return }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                    self.hudPresented = true
                }
            }
        } else {
            hudPanel?.resizeTopCenter(width: width, height: height, animated: true)
        }
    }

    private func armListeningWatchdog(pushToTalk: Bool) {
        listeningWatchdogTimer?.invalidate()
        guard !pushToTalk else { return }
        let timeout = max(2.5, min(12.0, settings.listeningTimeoutSeconds)) + 0.35
        listeningWatchdogTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, case .listening = self.phase, !self.isTypingMode else { return }
                if !self.voiceEngine.hasDetectedSpeech {
                    SoundFX.shared.playEndListenChime()
                    self.dismissHUD()
                }
            }
        }
    }

    private func scheduleAutoDismiss(overrideDelay: Double? = nil) {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        let delay = overrideDelay ?? settings.autoDismissSeconds
        guard delay > 0, !isHUDHovered, !isHUDInputFocused else { return }
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isHUDHovered, !self.isHUDInputFocused, !self.synthesizer.isSpeaking else { return }
                self.dismissHUD()
            }
        }
    }

    private func cancelAllTimers() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        listeningWatchdogTimer?.invalidate()
        listeningWatchdogTimer = nil
    }
}

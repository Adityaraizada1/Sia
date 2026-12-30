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
    @Published var pendingConfirmation: PendingConfirmation? = nil
    @Published var isFollowUpListening: Bool = false
    @Published var activeAgentRun: AgentRunState? = nil
    @Published var isMenuPopoverOpen: Bool = false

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
    private var lastResponseSuppressedFollowUp: Bool = false
    private var lastExternalApp: NSRunningApplication?
    private var appActivationObserver: NSObjectProtocol?
    private var isHUDHovered: Bool = false
    private var isHUDInputFocused: Bool = false
    private var currentTask: Task<Void, Never>?
    private var queryGeneration: Int = 0
    private var agentConfirmationContinuation: CheckedContinuation<Bool, Never>?
    private var cancellables = Set<AnyCancellable>()
    private let historyFileURL: URL

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("Sia", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.historyFileURL = dir.appendingPathComponent("history.json")
        loadHistory()
        startTrackingExternalApps()
        wireCallbacks()
    }

    /// Continuously tracks the last active non-Sia app AND the most recently used browser so Menu Bar / Dock /
    /// voice summons always know which browser or editor window you're using!
    private func startTrackingExternalApps() {
        captureFrontmostExternalApp()
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let myPID = ProcessInfo.processInfo.processIdentifier
            if app.processIdentifier != myPID {
                Task { @MainActor in
                    self?.lastExternalApp = app
                    NativeBrowserController.shared.recordActiveBrowserIfApplicable(app)
                }
            }
        }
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

        voiceEngine.onBargeInDetected = { [weak self] remainder, shouldDismiss in
            guard let self else { return }
            self.handleVoiceBargeIn(remainder: remainder, shouldDismiss: shouldDismiss)
        }

        voiceEngine.onActiveTranscriptFinished = { [weak self] transcript in
            guard let self else { return }
            self.listeningWatchdogTimer?.invalidate()
            self.listeningWatchdogTimer = nil
            self.isFollowUpListening = false
            self.handleSubmittedQuery(transcript)
        }

        voiceEngine.onActiveListeningCancelled = { [weak self] in
            guard let self else { return }
            let wasFollowUp = self.isFollowUpListening
            self.isFollowUpListening = false
            if !wasFollowUp {
                SoundFX.shared.playEndListenChime()
            }
            self.dismissHUD()
        }

        synthesizer.onFinishedSpeaking = { [weak self] in
            guard let self else { return }
            guard case .speaking = self.phase else { return }

            // 1. If waiting for a destructive confirmation, immediately listen for "Yes" / "No"
            if self.pendingConfirmation != nil,
               self.permissions.microphoneGranted,
               self.permissions.speechRecognitionGranted {
                self.beginFollowUpWindow(timeout: 6.0)
                return
            }

            // 2. Continuous Conversation Mode: open a brief hands-free follow-up window without needing "Sia" again!
            let canFollowUp = self.settings.continuousConversation &&
                !self.lastResponseSuppressedFollowUp &&
                !self.showingCompactOnly &&
                !self.isHUDInputFocused &&
                self.permissions.microphoneGranted &&
                self.permissions.speechRecognitionGranted

            if canFollowUp {
                self.beginFollowUpWindow(timeout: max(3.0, min(10.0, self.settings.followUpWindowSeconds)))
                return
            }

            // 3. Normal finish: restore ducked video/system volume & schedule auto-dismiss
            AudioDuckingManager.shared.restoreVolume(animated: true)
            self.scheduleAutoDismiss(overrideDelay: self.pendingQuickDismissDelay)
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

        hotkeyMonitor.modeProvider = { [weak self] in
            self?.settings.optionKeyMode ?? .smart
        }
        hotkeyMonitor.isHUDVisibleProvider = { [weak self] in
            self?.isHUDVisible ?? false
        }
        hotkeyMonitor.globalQuickTypeEnabledProvider = { [weak self] in
            self?.settings.globalQuickTypeEnabled ?? true
        }
        hotkeyMonitor.onToggleListening = { [weak self] in
            guard let self else { return }
            self.handleOptionToggle()
        }
        hotkeyMonitor.onQuickTypeSummon = { [weak self] in
            guard let self else { return }
            if self.isHUDVisible && self.isTypingMode {
                self.dismissHUD()
            } else {
                self.summonTypingMode()
            }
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
        NativeComputerController.shared.onToggleHUDClickThrough = { [weak self] enabled in
            self?.hudPanel?.setClickThrough(enabled)
        }
    }

    // MARK: - User Interactions

    private func handleOptionToggle() {
        switch phase {
        case .listening:
            dismissHUD()
        case .speaking:
            summonListening(pushToTalk: false)
        case .thinking, .acting:
            stopActiveAgent()
            summonListening(pushToTalk: false)
        case .idle, .error:
            summonListening(pushToTalk: false)
        }
    }

    /// Immediately aborts any running Computer-Use Agent task, child shell process, or mid-run confirmation.
    func stopActiveAgent() {
        queryGeneration &+= 1
        currentTask?.cancel()
        currentTask = nil
        NativeTerminalController.shared.terminateActiveProcess()
        if let cont = agentConfirmationContinuation {
            agentConfirmationContinuation = nil
            cont.resume(returning: false)
        }
        pendingConfirmation = nil
        if var run = activeAgentRun, run.isRunning {
            run.isRunning = false
            run.currentStatus = "Stopped"
            activeAgentRun = run
        }
    }

    private func captureFrontmostExternalApp() {
        if let ext = SelectedTextService.shared.frontmostExternalApp() {
            lastExternalApp = ext
            NativeBrowserController.shared.recordActiveBrowserIfApplicable(ext)
        }
    }

    private func handleWakeWordTriggered(remainder: String?) {
        cancelAllTimers()
        currentTask?.cancel()
        synthesizer.stop()
        captureFrontmostExternalApp()
        isFollowUpListening = false
        pendingConfirmation = nil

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

    private func handleVoiceBargeIn(remainder: String?, shouldDismiss: Bool) {
        cancelAllTimers()
        currentTask?.cancel()
        synthesizer.stop()
        isFollowUpListening = false

        if shouldDismiss {
            SoundFX.shared.playEndListenChime()
            dismissHUD()
            return
        }

        if let remainder, !remainder.isEmpty {
            handleSubmittedQuery(remainder)
        } else {
            // Interrupted speech ("Wait" / "Hold on" / "Sia"): stop talking and listen for the next thought!
            if settings.autoDuckMedia {
                AudioDuckingManager.shared.duckForListening()
            }
            SoundFX.shared.playWakeChime()
            isTypingMode = false
            showingCompactOnly = true
            activeUserPrompt = ""
            phase = .listening
            presentHUD(expanded: false)
            voiceEngine.startActiveListening(pushToTalk: false)
            armListeningWatchdog(pushToTalk: false)
        }
    }

    private func beginFollowUpWindow(timeout: Double) {
        cancelAllTimers()
        isFollowUpListening = true
        voiceEngine.startActiveListening(pushToTalk: false, customTimeout: timeout)
    }

    func confirmPendingAction() {
        guard let confirmation = pendingConfirmation else { return }
        pendingConfirmation = nil
        isFollowUpListening = false
        voiceEngine.stopListeningForProcessing()
        synthesizer.stop()

        // If an autonomous NOCA agent step is paused awaiting exact-call approval, resume it cleanly!
        if let cont = agentConfirmationContinuation {
            agentConfirmationContinuation = nil
            cont.resume(returning: true)
            return
        }

        currentTask?.cancel()
        let gen = queryGeneration &+ 1
        queryGeneration = gen
        currentTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.brain.executeConfirmedAction(confirmation)
            guard !Task.isCancelled, self.queryGeneration == gen else { return }
            self.finishBrainResult(prompt: confirmation.confirmLabel, entryID: UUID(), result: result, startedStreamingSpeech: false)
        }
    }

    func cancelPendingAction() {
        guard pendingConfirmation != nil else { return }
        pendingConfirmation = nil
        isFollowUpListening = false
        voiceEngine.stopListeningForProcessing()
        synthesizer.stop()

        // If an autonomous NOCA agent step is paused awaiting exact-call approval, deny and resume!
        if let cont = agentConfirmationContinuation {
            agentConfirmationContinuation = nil
            cont.resume(returning: false)
            return
        }

        let entry = ConversationEntry(
            userPrompt: "Cancelled",
            assistantReply: "Cancelled. Nothing was changed.",
            actionBadges: ["Cancelled"],
            isCompactConfirmation: true,
            quickDismissDelay: 1.4
        )
        latestEntry = entry
        showingCompactOnly = true
        pendingQuickDismissDelay = 1.4
        lastResponseSuppressedFollowUp = true
        phase = .speaking
        presentHUD(expanded: false)
        if settings.speakResponses {
            synthesizer.speak(entry.assistantReply)
        } else {
            scheduleAutoDismiss(overrideDelay: 1.4)
        }
    }

    func insertLatestReplyIntoActiveApp() {
        guard let entry = latestEntry, let text = entry.replacementText ?? Optional(entry.assistantReply), !text.isEmpty else {
            return
        }
        let target = lastExternalApp
        dismissHUD()
        Task {
            _ = await SelectedTextService.shared.replaceSelection(with: text, in: target)
        }
    }

    func clearHistory() {
        history.removeAll()
        latestEntry = nil
        saveHistory()
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyFileURL),
              let decoded = try? JSONDecoder().decode([ConversationEntry].self, from: data) else {
            history = []
            return
        }
        history = Array(decoded.prefix(50))
    }

    private func saveHistory() {
        let toSave = Array(history.prefix(50))
        if let data = try? JSONEncoder().encode(toSave) {
            try? data.write(to: historyFileURL, options: .atomic)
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
        if history.count > 50 { history.removeLast() }
        saveHistory()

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
        captureFrontmostExternalApp()
        isFollowUpListening = false
        pendingConfirmation = nil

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
        captureFrontmostExternalApp()
        isFollowUpListening = false
        pendingConfirmation = nil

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
        // Yield key focus back so computer-use actions (scroll/type/hotkey) target the user's app cleanly
        hudPanel?.resignKey()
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
        stopActiveAgent()
        synthesizer.stop()
        isHUDHovered = false
        isHUDInputFocused = false
        isTypingMode = false
        isFollowUpListening = false
        pendingConfirmation = nil
        activeAgentRun = nil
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
        isFollowUpListening = false

        // If awaiting a destructive confirmation, intercept spoken/typed Yes/No cleanly!
        if pendingConfirmation != nil {
            if SiaIntentParsers.isAffirmativeConfirmation(prompt) {
                confirmPendingAction()
                return
            } else if SiaIntentParsers.isNegativeConfirmation(prompt) {
                cancelPendingAction()
                return
            } else {
                pendingConfirmation = nil
            }
        }

        // Instant Voice Dismiss ("close", "close popup", "dismiss", "hide", "stop listening",
        // "never mind", "thanks", "that's all", "bye", "done") — closes HUD immediately!
        if SiaIntentParsers.isVoiceDismissCommand(prompt) {
            SoundFX.shared.playEndListenChime()
            dismissHUD()
            return
        }

        activeUserPrompt = prompt
        isTypingMode = false
        showingCompactOnly = true
        pendingQuickDismissDelay = nil
        lastResponseSuppressedFollowUp = false
        activeAgentRun = nil
        phase = .thinking(status: "Thinking")
        presentHUD(expanded: false)

        let entryID = UUID()
        let capturedTargetApp = lastExternalApp
        let gen = queryGeneration &+ 1
        queryGeneration = gen
        var startedStreamingSpeech = false

        currentTask = Task { [weak self] in
            guard let self else { return }

            let result = await self.brain.process(
                userPrompt: prompt,
                targetApp: capturedTargetApp,
                onStatusUpdate: { [weak self] status in
                    Task { @MainActor in
                        guard let self, self.queryGeneration == gen else { return }
                        if case .thinking = self.phase {
                            self.phase = .thinking(status: status)
                        }
                    }
                },
                onPartialReply: { [weak self] partialText, badges, snap, webResults, webURL in
                    guard let self, !Task.isCancelled, self.queryGeneration == gen else { return }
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
                onCompleteSentence: self.settings.speakResponses ? { [weak self] sentence in
                    guard let self, !Task.isCancelled, self.queryGeneration == gen else { return }
                    if !startedStreamingSpeech {
                        startedStreamingSpeech = true
                        AudioDuckingManager.shared.prepareForSiaSpeech()
                        self.synthesizer.beginStreamingSpeech()
                        self.voiceEngine.startBargeInMonitor()
                    }
                    self.synthesizer.enqueueSentence(sentence)
                } : nil,
                onAgentUpdate: { [weak self] runState in
                    guard let self, !Task.isCancelled, self.queryGeneration == gen else { return }
                    self.cancelAllTimers()
                    self.activeAgentRun = runState
                    if runState.isRunning {
                        self.phase = .acting(
                            status: runState.currentStatus,
                            step: runState.currentStep,
                            maxSteps: runState.maxSteps
                        )
                        // Show compact non-intrusive live pill while acting so desktop stays visible,
                        // expanding automatically if a confirmation is requested or once finished.
                        if self.pendingConfirmation == nil && self.showingCompactOnly {
                            self.presentHUD(expanded: false)
                        }
                    }
                },
                onRequestConfirmation: { [weak self] confirmation in
                    guard let self, !Task.isCancelled, self.queryGeneration == gen else { return false }
                    self.cancelAllTimers()
                    self.pendingConfirmation = confirmation
                    let liveEntry = ConversationEntry(
                        id: entryID,
                        timestamp: Date(),
                        userPrompt: prompt,
                        assistantReply: "Approval needed before continuing: \(confirmation.detail)",
                        actionBadges: ["Exact-Call Approval"],
                        agentSteps: self.activeAgentRun?.steps ?? [],
                        isStreaming: false
                    )
                    self.latestEntry = liveEntry
                    self.showingCompactOnly = false
                    self.phase = .speaking
                    self.presentHUD(expanded: true, hasRichContent: true)

                    if self.settings.speakResponses {
                        AudioDuckingManager.shared.prepareForSiaSpeech()
                        self.synthesizer.speak("\(confirmation.title) Say yes to approve, or cancel.")
                    } else if self.permissions.microphoneGranted && self.permissions.speechRecognitionGranted {
                        self.beginFollowUpWindow(timeout: 8.0)
                    }

                    return await withCheckedContinuation { continuation in
                        self.agentConfirmationContinuation = continuation
                    }
                }
            )

            guard !Task.isCancelled, self.queryGeneration == gen else {
                if startedStreamingSpeech { self.synthesizer.stop() }
                return
            }

            self.finishBrainResult(
                prompt: prompt,
                entryID: entryID,
                result: result,
                startedStreamingSpeech: startedStreamingSpeech
            )
        }
    }

    private func finishBrainResult(
        prompt: String,
        entryID: UUID,
        result: BrainResponse,
        startedStreamingSpeech: Bool
    ) {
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
            agentSteps: result.agentSteps,
            usedOfflineFallback: result.usedOfflineFallback,
            isStreaming: false,
            isCompactConfirmation: result.isCompactConfirmation,
            quickDismissDelay: result.quickDismissDelay,
            canInsertIntoActiveApp: result.canInsertIntoActiveApp,
            replacementText: result.replacementText
        )
        self.latestEntry = finalEntry
        self.pendingConfirmation = result.pendingConfirmation
        if result.agentSteps.isEmpty {
            self.activeAgentRun = nil
        }
        self.lastResponseSuppressedFollowUp = result.suppressFollowUp || result.isCompactConfirmation
        self.history.insert(finalEntry, at: 0)
        if self.history.count > 50 {
            self.history.removeLast()
        }
        self.saveHistory()

        // Only expand the card below when there is genuinely rich content to read;
        // quick single-step actions (scroll, switch tab, close tab, hotkey, type, click, volume, etc.)
        // stay right inside the sleek compact Sia pill!
        let hasRich = result.snapshot != nil
            || !result.webResults.isEmpty
            || result.pendingConfirmation != nil
            || (!result.agentSteps.isEmpty && !result.isCompactConfirmation)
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
            if !useCompactCaption {
                self.voiceEngine.startBargeInMonitor()
            }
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

import SwiftUI
import AppKit

// MARK: - Minimalist, Sculptural Menu Bar Pop-Up

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @ObservedObject var settings: SiaSettings
    @ObservedObject var permissions: PermissionsManager

    var onOpenSettings: () -> Void
    var onOpenOnboarding: () -> Void
    var onClosePopover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            // Minimal Header: Live Orb + Sia + Subtle Status
            HStack(spacing: 11) {
                MetalOrbView(
                    audioLevel: coordinator.phase.isActive ? 0.50 : 0.16,
                    mode: coordinator.phase.isActive ? coordinator.phase.shaderMode : 1.0,
                    isActive: coordinator.isMenuPopoverOpen
                )
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Sia")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.56))
                        .lineLimit(1)
                }

                Spacer()

                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: statusColor.opacity(0.7), radius: 4)
            }

            // Primary Action Row: Talk to Sia + Quick Type
            HStack(spacing: 8) {
                Button(action: {
                    onClosePopover()
                    coordinator.summonListening(pushToTalk: false)
                }) {
                    HStack(spacing: 7) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Talk to Sia")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        Spacer()
                        Text(hotkeyBadge)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.70))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.14, green: 0.58, blue: 0.98).opacity(0.88),
                                        Color(red: 0.46, green: 0.30, blue: 0.96).opacity(0.88)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6))
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button(action: {
                    onClosePopover()
                    coordinator.summonTypingMode()
                }) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 38, height: 38)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(0.09))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7))
                        )
                }
                .buttonStyle(.plain)
                .help("Type to Sia (⌥Space / ⌘K)")
            }

            // Clean Side-by-Side Control Tiles
            HStack(spacing: 9) {
                // Tile 1: Instant Wake Word Toggle
                Button(action: {
                    settings.wakeWordEnabled.toggle()
                    coordinator.refreshWakeWordState()
                }) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: settings.wakeWordEnabled ? "waveform" : "waveform.slash")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(settings.wakeWordEnabled ? .cyan : .white.opacity(0.45))
                            Spacer()
                            Text(settings.wakeWordEnabled ? "On" : "Off")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(settings.wakeWordEnabled ? .cyan : .white.opacity(0.4))
                        }
                        Text(settings.instantNameWake ? "“Sia” Wake" : "Hey Sia")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(settings.wakeWordEnabled ? Color.cyan.opacity(0.12) : Color.white.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(settings.wakeWordEnabled ? Color.cyan.opacity(0.28) : Color.white.opacity(0.08), lineWidth: 0.7)
                            )
                    )
                }
                .buttonStyle(.plain)

                // Tile 2: Quick Mac Status
                Button(action: {
                    onClosePopover()
                    coordinator.runQuickMacInspection()
                }) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: "macbook")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.4))
                        }
                        Text("Mac Status")
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7)
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            // Active Timers Live Section (only when running)
            if !coordinator.productivity.activeTimers.isEmpty {
                VStack(spacing: 5) {
                    ForEach(coordinator.productivity.activeTimers.prefix(2)) { timer in
                        HStack(spacing: 8) {
                            Image(systemName: "timer")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.orange)
                            Text(timer.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                            Spacer()
                            Text(timer.formattedRemaining)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.orange)
                            Button(action: { coordinator.productivity.cancelTimer(id: timer.id) }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.orange.opacity(0.11))
                                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.6))
                        )
                    }
                }
            }

            // Recent Persisted Exchanges Quick-Recall (up to 3)
            if !coordinator.history.isEmpty {
                VStack(spacing: 4) {
                    ForEach(coordinator.history.prefix(3)) { item in
                        Button(action: {
                            onClosePopover()
                            coordinator.showHistoryEntry(item)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.48))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.userPrompt)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.84))
                                        .lineLimit(1)
                                    Text(item.assistantReply)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.46))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.35))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.white.opacity(0.05))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Permissions nudge only when needed
            if !permissions.allCorePermissionsGranted {
                Button(action: {
                    onClosePopover()
                    onOpenOnboarding()
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Text("Finish Permissions Setup")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.orange.opacity(0.14))
                    )
                }
                .buttonStyle(.plain)
            }

            // Quiet, Single-Row Footer
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text(NeuralVoiceOption.displayName(for: settings.neuralVoiceID))
                    Text("·")
                    Text(coordinator.brain.ollamaOnline ? (coordinator.brain.activeModelName.isEmpty ? "Ollama" : coordinator.brain.activeModelName) : "Mac Mode")
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.44))
                .lineLimit(1)

                Spacer()

                Button(action: {
                    onClosePopover()
                    onOpenSettings()
                }) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.68))
                }
                .buttonStyle(.plain)
                .help("Settings")

                Button(action: { NSApp.terminate(nil) }) {
                    Image(systemName: "power")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.52))
                }
                .buttonStyle(.plain)
                .help("Quit Sia")
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(width: 288)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [
                        Color(red: 0.06, green: 0.10, blue: 0.18).opacity(0.76),
                        Color(red: 0.04, green: 0.06, blue: 0.12).opacity(0.84)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .preferredColorScheme(.dark)
    }

    private var statusSubtitle: String {
        if !permissions.microphoneGranted {
            return "Microphone permission needed"
        }
        if settings.wakeWordEnabled {
            return settings.instantNameWake ? "Say “Sia” or “Hey Sia”" : "Say “Hey Sia” anytime"
        }
        return "Press \(hotkeyBadge) to summon"
    }

    private var statusColor: Color {
        if !permissions.microphoneGranted { return .orange }
        return settings.wakeWordEnabled ? .cyan : .gray
    }

    private var hotkeyBadge: String {
        switch settings.optionKeyMode {
        case .smart: return "⌥⌥"
        case .singleTap: return "⌥"
        case .holdOnly: return "Hold ⌥"
        }
    }
}

// MARK: - Settings Window

struct SettingsView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @ObservedObject var settings: SiaSettings
    @ObservedObject var permissions: PermissionsManager

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("Wake & Hotkey", systemImage: "waveform") }

            voiceTab
                .tabItem { Label("Voice", systemImage: "speaker.wave.2") }

            brainTab
                .tabItem { Label("Local AI", systemImage: "cpu") }

            notesTab
                .tabItem { Label("Notes & Timers", systemImage: "checklist") }

            permissionsTab
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
        }
        .padding(18)
        .frame(width: 540, height: 470)
        .onAppear {
            permissions.startPolling()
            Task { await coordinator.brain.refreshOllamaStatus() }
        }
        .onDisappear {
            permissions.stopPolling()
        }
    }

    private var generalTab: some View {
        Form {
            Section("Instant Hands-Free Wake") {
                Toggle("Listen continuously for wake phrase", isOn: Binding(
                    get: { settings.wakeWordEnabled },
                    set: {
                        settings.wakeWordEnabled = $0
                        coordinator.refreshWakeWordState()
                    }
                ))

                Toggle("Instant Name Wake (respond immediately to “Sia”)", isOn: Binding(
                    get: { settings.instantNameWake },
                    set: {
                        settings.instantNameWake = $0
                        coordinator.refreshWakeWordState()
                    }
                ))

                Toggle("Auto-lower YouTube & video volume when summoned", isOn: $settings.autoDuckMedia)

                Toggle("AirPods Stereo Mode (use MacBook mic to keep AirPods in stereo)", isOn: Binding(
                    get: { settings.preferBuiltInMicWithBluetooth },
                    set: {
                        settings.preferBuiltInMicWithBluetooth = $0
                        coordinator.voiceEngine.stopAll()
                        coordinator.refreshWakeWordState()
                    }
                ))

                TextField("Wake Phrase", text: $settings.wakePhrase)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 6) {
                    Text("Input:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(coordinator.voiceEngine.activeInputDeviceName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(coordinator.voiceEngine.activeLocaleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.primary)
                    if !coordinator.voiceEngine.lastHeardStandbySnippet.isEmpty {
                        Spacer()
                        Text("Last: “\(coordinator.voiceEngine.lastHeardStandbySnippet)”")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text("Responds on the first try when you call “Sia” or “Hey Sia” using your Mac's native English locale. Turn wake listening off to keep the mic 100% off until you press ⌥⌥.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Continuous Conversation & Barge-In") {
                Toggle("Hands-free follow-up window after speaking", isOn: $settings.continuousConversation)
                if settings.continuousConversation {
                    Slider(value: $settings.followUpWindowSeconds, in: 3...10, step: 0.5) {
                        Text("Follow-up listen window: \(String(format: "%.1f", settings.followUpWindowSeconds))s")
                    }
                }
                Toggle("Voice Barge-In (say “Stop” or “Sia” while speaking)", isOn: $settings.voiceBargeInEnabled)
                Text("Uses built-in MacBook hardware echo cancellation so you can interrupt Sia naturally without false triggers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Option (⌥) Key Global Trigger") {
                Picker("Trigger Behavior", selection: $settings.optionKeyMode) {
                    ForEach(OptionKeyTriggerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Toggle("Global Quick Type shortcut (⌥ + Space from any app)", isOn: $settings.globalQuickTypeEnabled)

                Text(settings.optionKeyMode.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Image(systemName: coordinator.globalHotkeyActive ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(coordinator.globalHotkeyActive ? .green : .orange)
                    Text(coordinator.globalHotkeyActive ? "Global Option key monitor active across all apps." : "Grant Accessibility permission so ⌥ works in all apps.")
                        .font(.caption)
                    Spacer()
                    Button("Reconnect") {
                        coordinator.restartHotkeyMonitor()
                    }
                    .controlSize(.small)
                }
            }

            Section("App Behavior & Auto-Hide") {
                Toggle("Launch Sia at Login", isOn: $settings.launchAtLogin)
                Toggle("Menu Bar Only (hide Sia from Dock & Cmd+Tab)", isOn: $settings.menuBarOnlyMode)
                Slider(value: $settings.listeningTimeoutSeconds, in: 3...10, step: 0.5) {
                    Text("Listening timeout: \(String(format: "%.1f", settings.listeningTimeoutSeconds))s")
                }
                Slider(value: $settings.autoDismissSeconds, in: 2...12, step: 0.5) {
                    Text("Hide reply card after: \(String(format: "%.1f", settings.autoDismissSeconds))s")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var voiceTab: some View {
        Form {
            Section("Sia Neural Voice (Kokoro-82M · 100% Local)") {
                HStack {
                    Circle()
                        .fill(coordinator.synthesizer.neuralEngineReady ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(coordinator.synthesizer.engineLabel)
                        .font(.callout)
                    Spacer()
                    if !coordinator.synthesizer.neuralEngineReady {
                        Button("Reconnect") {
                            coordinator.synthesizer.startNeuralEngineIfInstalled()
                        }
                        .controlSize(.small)
                    }
                }

                Toggle("Speak responses aloud (sentence-streamed)", isOn: $settings.speakResponses)
                Toggle("Subtle wake & timer chimes", isOn: $settings.soundEffectsEnabled)

                Picker("Voice", selection: $settings.neuralVoiceID) {
                    ForEach(NeuralVoiceOption.curated) { v in
                        Text("\(v.name) — \(v.description)").tag(v.id)
                    }
                }

                Slider(value: $settings.speechRate, in: 0.38...0.62) {
                    Text("Speaking Pace")
                }

                Button("Preview Sia's Voice") {
                    coordinator.synthesizer.speak("Hi, I'm Sia. I respond right away when you call my name, and I can open apps, set timers, read your clipboard, or play anything on YouTube.")
                }
            }

            Section("Custom Voice Engine Folder (Optional)") {
                HStack {
                    TextField("Auto-detect (leave blank)", text: $settings.customVoiceEnginePath)
                        .textFieldStyle(.roundedBorder)
                    Button("Reconnect") {
                        coordinator.synthesizer.startNeuralEngineIfInstalled()
                    }
                    .controlSize(.small)
                }
                Text("Automatically searches Application Support, App Resources, and ~/Documents/Sia/voice-engine. Set a custom path only if you placed voice-engine elsewhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var brainTab: some View {
        Form {
            Section("Local Ollama Server (Streaming + 15m Memory Keep-Alive)") {
                HStack {
                    TextField("Ollama Base URL", text: $settings.ollamaURL)
                        .textFieldStyle(.roundedBorder)
                    Button("Check") {
                        Task { await coordinator.brain.refreshOllamaStatus() }
                    }
                }

                HStack {
                    Circle()
                        .fill(coordinator.brain.ollamaOnline ? .green : .orange)
                        .frame(width: 8, height: 8)
                    Text(coordinator.brain.statusSummary)
                        .font(.callout)
                    Spacer()
                }

                if !coordinator.brain.installedModels.isEmpty {
                    Picker("Active Local Model", selection: $settings.selectedModel) {
                        ForEach(coordinator.brain.installedModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                    .onChange(of: settings.selectedModel) { _, _ in
                        coordinator.brain.syncSelectedModel()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Pull a fast local model for open-ended conversation:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Text("ollama pull qwen2.5:7b")
                                .font(.system(size: 12, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("ollama pull qwen2.5:7b", forType: .string)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("Screen-Aware Vision") {
                if !coordinator.brain.installedModels.isEmpty {
                    Picker("Vision Model", selection: $settings.visionModelOverride) {
                        Text("Auto (Best local VLM, else Apple Vision OCR)").tag("")
                        ForEach(coordinator.brain.installedModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                }
                Text("Ask “Look at my screen” or “What error is on my screen?”. Uses local vision models (like qwen2.5vl / gemma3) if installed, and always extracts crisp on-device Apple Vision OCR text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Computer-Use Agent (NOCA-Style Harness)") {
                Toggle("Enable multi-step Computer, Browser & Terminal Agent", isOn: $settings.computerUseAgentEnabled)
                Toggle("Require Exact-Call Approval for risky shell, file & UI actions", isOn: $settings.agentConfirmDestructiveActions)
                    .disabled(!settings.computerUseAgentEnabled)
                Stepper("Max agent steps: \(settings.agentMaxSteps)", value: $settings.agentMaxSteps, in: 4...20)
                    .disabled(!settings.computerUseAgentEnabled)
                Text("Uses observation-bound Accessibility snapshots (state_id), live reconciliation, and evidence-gated completion to operate apps, browser tabs, files, and Terminal safely on your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Live Web Search & Accuracy") {
                Toggle("Automatic live web search (news, weather, real-time facts)", isOn: $settings.autoWebSearch)
                Text("Ask “search on web for ...” anytime, or let Sia automatically check live web sources for current events, weather, and facts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Conversation Memory & History") {
                HStack {
                    Button("Clear Short-Term Memory") {
                        coordinator.brain.resetConversation()
                    }
                    Button("Clear Saved History (\(coordinator.history.count))", role: .destructive) {
                        coordinator.clearHistory()
                    }
                    .disabled(coordinator.history.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var notesTab: some View {
        Form {
            Section("Active Timers") {
                if coordinator.productivity.activeTimers.isEmpty {
                    Text("No active timers. Say “Sia, set a timer for 5 minutes” or “Remind me in 10 minutes to stretch”.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(coordinator.productivity.activeTimers) { timer in
                        HStack {
                            Image(systemName: "timer").foregroundStyle(.orange)
                            Text(timer.label)
                            Spacer()
                            Text(timer.formattedRemaining).monospacedDigit()
                            Button("Cancel") {
                                coordinator.productivity.cancelTimer(id: timer.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section("Sia Quick Notes") {
                if coordinator.productivity.notes.isEmpty {
                    Text("No saved notes yet. Say “Sia, note down buy coffee” to save anything hands-free.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(coordinator.productivity.notes) { note in
                        HStack {
                            Text(note.text)
                                .font(.callout)
                            Spacer()
                            Button(role: .destructive) {
                                coordinator.productivity.deleteNote(id: note.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button("Clear All Notes") {
                        _ = coordinator.productivity.clearNotes()
                    }
                }
            }

            Section("Apple Notes & Markdown Sync") {
                Toggle("Also append quick notes to Apple Notes (“Sia Notes”)", isOn: $settings.syncNotesToAppleNotes)
                TextField("Markdown / Obsidian folder (optional, e.g. ~/Documents/Vault)", text: $settings.markdownNotesFolderPath)
                    .textFieldStyle(.roundedBorder)
                Text("Timers now persist automatically across restarts. Quick notes stay local and can optionally mirror to Apple Notes or a Markdown file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var permissionsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text("Sia runs 100% locally on your MacBook. Core permissions enable voice & hotkeys; optional permissions unlock Screen Vision, Calendar, and Apple Reminders:")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                permissionRow(
                    title: "Default MacBook Microphone",
                    subtitle: "Listens when you say “Sia”, “Hey Sia”, or press ⌥.",
                    granted: permissions.microphoneGranted,
                    buttonTitle: "Allow Mic"
                ) {
                    Task {
                        let ok = await permissions.requestMicrophone()
                        if !ok { permissions.openSystemSettings(pane: .microphone) }
                        coordinator.refreshWakeWordState()
                    }
                }

                permissionRow(
                    title: "On-Device Speech Recognition",
                    subtitle: "Converts your voice into live captions privately on Apple Silicon.",
                    granted: permissions.speechRecognitionGranted,
                    buttonTitle: "Allow Speech"
                ) {
                    Task {
                        let ok = await permissions.requestSpeechRecognition()
                        if !ok { permissions.openSystemSettings(pane: .speech) }
                        coordinator.refreshWakeWordState()
                    }
                }

                permissionRow(
                    title: "Accessibility (Global ⌥ Hotkey & Selection)",
                    subtitle: "Enables ⌥ / ⌥Space shortcuts and Selected-Text inline writing actions.",
                    granted: permissions.accessibilityGranted,
                    buttonTitle: "Open Accessibility"
                ) {
                    permissions.requestAccessibilityPrompt()
                    permissions.openSystemSettings(pane: .accessibility)
                }

                permissionRow(
                    title: "Screen Recording (Screen-Aware Vision)",
                    subtitle: "Optional. Lets Sia see errors or summarize your active window locally.",
                    granted: permissions.screenRecordingGranted,
                    buttonTitle: "Allow Screen"
                ) {
                    let ok = permissions.requestScreenRecordingPrompt()
                    if !ok { permissions.openSystemSettings(pane: .screenRecording) }
                }

                permissionRow(
                    title: "Apple Calendar",
                    subtitle: "Optional. Ask “What's on my calendar today?” or schedule meetings.",
                    granted: permissions.calendarGranted,
                    buttonTitle: "Allow Calendar"
                ) {
                    Task {
                        let ok = await permissions.requestCalendarAccess()
                        if !ok { permissions.openSystemSettings(pane: .calendars) }
                    }
                }

                permissionRow(
                    title: "Apple Reminders",
                    subtitle: "Optional. Sync reminders with iCloud & iPhone via EventKit.",
                    granted: permissions.remindersGranted,
                    buttonTitle: "Allow Reminders"
                ) {
                    Task {
                        let ok = await permissions.requestRemindersAccess()
                        if !ok { permissions.openSystemSettings(pane: .reminders) }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Tip: If a permission toggle already looks ON in System Settings after rebuilding Sia, click Reset Stale Entries, re-enable Sia, and click Relaunch Sia.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Button("Reset Stale Entries") {
                            permissions.resetStaleTCCEntries()
                        }
                        .controlSize(.small)

                        Button("Relaunch Sia") {
                            permissions.relaunchApp()
                        }
                        .controlSize(.small)

                        Spacer()

                        Button("Re-check & Restart Monitors") {
                            permissions.refresh()
                            coordinator.restartHotkeyMonitor()
                            coordinator.refreshWakeWordState()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.top, 4)
        }
    }

    private func permissionRow(title: String, subtitle: String, granted: Bool, buttonTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("Granted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button(buttonTitle, action: action)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

// MARK: - First-Launch Onboarding Sheet

struct OnboardingView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @ObservedObject var permissions: PermissionsManager
    var onFinish: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            MetalOrbView(audioLevel: 0.35, mode: 1.0, isActive: true)
                .frame(width: 82, height: 82)
                .padding(.top, 8)

            VStack(spacing: 5) {
                Text("Meet Sia")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Your private, instant voice-first Mac assistant.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                setupCard(
                    icon: "mic.fill",
                    title: "1. MacBook Microphone",
                    detail: "Listens on your default mic for “Sia” and voice requests.",
                    granted: permissions.microphoneGranted
                ) {
                    Task {
                        let ok = await permissions.requestMicrophone()
                        if !ok { permissions.openSystemSettings(pane: .microphone) }
                    }
                }

                setupCard(
                    icon: "waveform.badge.mic",
                    title: "2. On-Device Speech Recognition",
                    detail: "Real-time captions running privately on your Mac.",
                    granted: permissions.speechRecognitionGranted
                ) {
                    Task {
                        let ok = await permissions.requestSpeechRecognition()
                        if !ok { permissions.openSystemSettings(pane: .speech) }
                    }
                }

                setupCard(
                    icon: "option",
                    title: "3. Accessibility for Option (⌥) Key",
                    detail: "Double-tap ⌥ or hold ⌥ from any app to summon Sia.",
                    granted: permissions.accessibilityGranted
                ) {
                    permissions.requestAccessibilityPrompt()
                    permissions.openSystemSettings(pane: .accessibility)
                }
            }

            Spacer()

            HStack {
                Text("Sia lives quietly in your top Menu Bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(permissions.allCorePermissionsGranted ? "Start Using Sia" : "Continue") {
                    SiaSettings.shared.hasCompletedOnboarding = true
                    coordinator.restartHotkeyMonitor()
                    coordinator.refreshWakeWordState()
                    onFinish()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(24)
        .frame(width: 470, height: 460)
        .onAppear { permissions.startPolling() }
        .onDisappear { permissions.stopPolling() }
    }

    private func setupCard(icon: String, title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(granted ? .green : .cyan)
                .frame(width: 32, height: 32)
                .background(Circle().fill((granted ? Color.green : Color.cyan).opacity(0.14)))

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()

            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
            } else {
                Button("Enable", action: action)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

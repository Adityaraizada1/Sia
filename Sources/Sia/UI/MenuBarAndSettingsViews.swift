import SwiftUI
import AppKit

// MARK: - Minimalist, One-Click Menu Bar Control Center

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @ObservedObject var settings: SiaSettings
    @ObservedObject var permissions: PermissionsManager

    var onOpenSettings: () -> Void
    var onOpenOnboarding: () -> Void
    var onClosePopover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            // Header: Live Orb + Sia + Version + Status Dot
            HStack(spacing: 11) {
                MetalOrbView(
                    audioLevel: coordinator.phase.isActive ? 0.50 : 0.16,
                    mode: coordinator.phase.isActive ? coordinator.phase.shaderMode : 1.0,
                    isActive: coordinator.isMenuPopoverOpen
                )
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Sia")
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("v2.3")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.cyan.opacity(0.9))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.cyan.opacity(0.14)))
                    }
                    Text(statusSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }

                Spacer()

                Circle()
                    .fill(statusColor)
                    .frame(width: 7.5, height: 7.5)
                    .shadow(color: statusColor.opacity(0.75), radius: 5)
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
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.12, green: 0.60, blue: 0.98).opacity(0.92),
                                        Color(red: 0.42, green: 0.30, blue: 0.96).opacity(0.92)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.65))
                            .shadow(color: Color(red: 0.16, green: 0.56, blue: 0.98).opacity(0.32), radius: 8, y: 3)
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
                        .foregroundStyle(.white.opacity(0.90))
                        .frame(width: 38, height: 38)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(0.10))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7))
                        )
                }
                .buttonStyle(.plain)
                .help("Quick Type (⌥Space / ⌘K)")
            }

            // 2x2 One-Click Control Center Grid
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                popoverToggleTile(
                    icon: settings.wakeWordEnabled ? "waveform" : "waveform.slash",
                    title: settings.instantNameWake ? "“Sia” Wake" : "Hey Sia",
                    isOn: settings.wakeWordEnabled,
                    accent: .cyan
                ) {
                    settings.wakeWordEnabled.toggle()
                    coordinator.refreshWakeWordState()
                }

                popoverToggleTile(
                    icon: settings.speakResponses ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    title: "Voice Reply",
                    isOn: settings.speakResponses,
                    accent: Color(red: 0.54, green: 0.56, blue: 1.0)
                ) {
                    settings.speakResponses.toggle()
                }

                popoverToggleTile(
                    icon: "cpu.fill",
                    title: "Mac Agent",
                    isOn: settings.computerUseAgentEnabled,
                    accent: Color(red: 0.24, green: 0.90, blue: 0.70)
                ) {
                    settings.computerUseAgentEnabled.toggle()
                }

                Button(action: {
                    onClosePopover()
                    coordinator.runQuickMacInspection()
                }) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: "macbook")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.86))
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.42))
                        }
                        Text("Mac Status")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .padding(10.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color.white.opacity(0.065))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            // Active Timers (only when running)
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
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.45))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.userPrompt)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.86))
                                        .lineLimit(1)
                                    Text(item.assistantReply)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.46))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(.white.opacity(0.32))
                            }
                            .padding(.horizontal, 9.5)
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
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.orange.opacity(0.16))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.7))
                    )
                }
                .buttonStyle(.plain)
            }

            Divider().opacity(0.16)

            // One-Click Settings Footer
            HStack(spacing: 8) {
                Button(action: {
                    onClosePopover()
                    onOpenSettings()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Sia Settings")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6.5)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(0.09))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.65))
                    )
                }
                .buttonStyle(.plain)
                .help("Open Sia Settings (⌘,)")

                Spacer()

                Text(coordinator.brain.ollamaOnline ? (coordinator.brain.activeModelName.isEmpty ? "Ollama" : coordinator.brain.activeModelName) : "Mac Mode")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)

                Button(action: { NSApp.terminate(nil) }) {
                    Image(systemName: "power")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.58))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Quit Sia")
            }
        }
        .padding(16)
        .frame(width: 304)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [
                        Color(red: 0.05, green: 0.09, blue: 0.16).opacity(0.80),
                        Color(red: 0.04, green: 0.06, blue: 0.11).opacity(0.88)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .preferredColorScheme(.dark)
    }

    private func popoverToggleTile(
        icon: String,
        title: String,
        isOn: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isOn ? accent : .white.opacity(0.42))
                    Spacer()
                    Text(isOn ? "ON" : "OFF")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(isOn ? accent : .white.opacity(0.38))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(isOn ? accent.opacity(0.16) : Color.white.opacity(0.06))
                        )
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(isOn ? 0.94 : 0.62))
            }
            .padding(10.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(isOn ? accent.opacity(0.12) : Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(isOn ? accent.opacity(0.32) : Color.white.opacity(0.08), lineWidth: 0.7)
                    )
            )
        }
        .buttonStyle(.plain)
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
        if !permissions.allCorePermissionsGranted { return .orange }
        return settings.wakeWordEnabled ? Color(red: 0.24, green: 0.90, blue: 0.72) : .gray
    }

    private var hotkeyBadge: String {
        switch settings.optionKeyMode {
        case .smart: return "⌥⌥"
        case .singleTap: return "⌥"
        case .holdOnly: return "Hold ⌥"
        }
    }
}

// MARK: - Modern Native Sidebar Settings App (One-Click Toggles + Liquid Glass Cards)

enum SiaSettingsSection: String, CaseIterable, Identifiable {
    case wakeAndControls = "Wake & Controls"
    case voiceAndAudio = "Voice & Audio"
    case aiAndAgent = "AI & Mac Agent"
    case notesAndTimers = "Notes & Timers"
    case permissions = "Permissions"
    case commands = "Commands"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .wakeAndControls: return "waveform"
        case .voiceAndAudio: return "speaker.wave.2.fill"
        case .aiAndAgent: return "cpu.fill"
        case .notesAndTimers: return "checklist"
        case .permissions: return "lock.shield.fill"
        case .commands: return "sparkles"
        }
    }

    var color: Color {
        switch self {
        case .wakeAndControls: return Color(red: 0.20, green: 0.78, blue: 1.0)
        case .voiceAndAudio: return Color(red: 0.56, green: 0.46, blue: 1.0)
        case .aiAndAgent: return Color(red: 0.22, green: 0.88, blue: 0.68)
        case .notesAndTimers: return Color(red: 1.0, green: 0.62, blue: 0.22)
        case .permissions: return Color(red: 0.26, green: 0.58, blue: 1.0)
        case .commands: return Color(red: 0.98, green: 0.42, blue: 0.68)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @ObservedObject var settings: SiaSettings
    @ObservedObject var permissions: PermissionsManager

    @State private var selectedSection: SiaSettingsSection = .wakeAndControls
    @State private var copiedCommand: Bool = false

    var body: some View {
        HStack(spacing: 0) {
            // Left Frosted Sidebar
            sidebar

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)

            // Right Spacious Detail Pane
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    sectionHeader
                    sectionContent
                }
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.06, green: 0.09, blue: 0.14),
                        Color(red: 0.04, green: 0.06, blue: 0.10)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .frame(minWidth: 680, idealWidth: 720, minHeight: 500, idealHeight: 550)
        .preferredColorScheme(.dark)
        .onAppear {
            permissions.startPolling()
            Task { await coordinator.brain.refreshOllamaStatus() }
        }
        .onDisappear {
            permissions.stopPolling()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            // App Identity Header (pushed below traffic lights cleanly)
            HStack(spacing: 10) {
                MetalOrbView(audioLevel: 0.24, mode: 1.0, isActive: true)
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sia")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("v2.3 · Local Mac AI")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 34)

            // Navigation Pills
            VStack(spacing: 4) {
                ForEach(SiaSettingsSection.allCases) { section in
                    let isSelected = (selectedSection == section)
                    Button(action: {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            selectedSection = section
                        }
                    }) {
                        HStack(spacing: 10) {
                            Image(systemName: section.icon)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(section.color.opacity(isSelected ? 0.95 : 0.72))
                                )

                            Text(section.rawValue)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium, design: .rounded))
                                .foregroundStyle(.white.opacity(isSelected ? 0.98 : 0.74))

                            Spacer()

                            if section == .permissions && !permissions.allCorePermissionsGranted {
                                Circle()
                                    .fill(.orange)
                                    .frame(width: 7, height: 7)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? Color.white.opacity(0.11) : Color.clear)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(isSelected ? Color.white.opacity(0.14) : Color.clear, lineWidth: 0.6)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            // Bottom Live Health Status Badge
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(coordinator.brain.ollamaOnline ? Color(red: 0.24, green: 0.90, blue: 0.68) : .orange)
                        .frame(width: 6.5, height: 6.5)
                    Text(coordinator.brain.statusSummary)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.70))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(coordinator.synthesizer.neuralEngineReady ? Color.cyan : .orange)
                        .frame(width: 6.5, height: 6.5)
                    Text(coordinator.synthesizer.engineLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(coordinator.synthesizer.sttEngineReady && settings.useNvidiaParakeetSTT ? Color(red: 0.46, green: 0.90, blue: 0.28) : .cyan.opacity(0.75))
                        .frame(width: 6.5, height: 6.5)
                    Text(coordinator.synthesizer.sttEngineLabel)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6))
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .frame(width: 204)
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color(red: 0.04, green: 0.06, blue: 0.11).opacity(0.68)
            }
        )
    }

    private var sectionHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: selectedSection.icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selectedSection.color.opacity(0.90))
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(selectedSection.rawValue)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(sectionSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.52))
            }
            Spacer()
        }
    }

    private var sectionSubtitle: String {
        switch selectedSection {
        case .wakeAndControls: return "Hands-free wake phrase, Option key shortcuts, and HUD timing"
        case .voiceAndAudio: return "Local Kokoro-82M neural voice, pace, and sound effects"
        case .aiAndAgent: return "Local Ollama model, Screen Vision, and NOCA-style Mac Agent"
        case .notesAndTimers: return "Active countdown timers, quick voice notes, and Apple Notes sync"
        case .permissions: return "100% local macOS privacy grants — zero cloud telemetry"
        case .commands: return "Everything you can say or type to control your Mac"
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch selectedSection {
        case .wakeAndControls: wakeAndControlsSection
        case .voiceAndAudio: voiceAndAudioSection
        case .aiAndAgent: aiAndAgentSection
        case .notesAndTimers: notesAndTimersSection
        case .permissions: permissionsSection
        case .commands: commandsSection
        }
    }

    // MARK: - 1. Wake & Controls

    private var wakeAndControlsSection: some View {
        VStack(spacing: 12) {
            SettingsCard(title: "Instant Hands-Free Wake") {
                SettingsToggleRow(
                    title: "Listen continuously for wake phrase",
                    subtitle: "Turn off to keep the mic 100% off until you press ⌥⌥.",
                    isOn: Binding(
                        get: { settings.wakeWordEnabled },
                        set: {
                            settings.wakeWordEnabled = $0
                            coordinator.refreshWakeWordState()
                        }
                    )
                )
                cardDivider
                SettingsToggleRow(
                    title: "Instant Name Wake (“Sia”)",
                    subtitle: "Respond immediately to “Sia” as well as “Hey Sia”.",
                    isOn: Binding(
                        get: { settings.instantNameWake },
                        set: {
                            settings.instantNameWake = $0
                            coordinator.refreshWakeWordState()
                        }
                    )
                )
                cardDivider
                SettingsToggleRow(
                    title: "Auto-duck YouTube & media volume",
                    subtitle: "Smoothly lowers playing video/music while listening and restores it after.",
                    isOn: $settings.autoDuckMedia
                )
                cardDivider
                SettingsToggleRow(
                    title: "AirPods Stereo Mode",
                    subtitle: "Uses MacBook mic so Bluetooth headphones stay in crystal-clear stereo.",
                    isOn: Binding(
                        get: { settings.preferBuiltInMicWithBluetooth },
                        set: {
                            settings.preferBuiltInMicWithBluetooth = $0
                            coordinator.voiceEngine.stopAll()
                            coordinator.refreshWakeWordState()
                        }
                    )
                )
                cardDivider
                HStack(spacing: 10) {
                    Text("Wake Phrase")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    TextField("hey sia", text: $settings.wakePhrase)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 170)
                }
                HStack(spacing: 6) {
                    Text(coordinator.voiceEngine.activeInputDeviceName)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.cyan.opacity(0.85))
                    Text("·")
                        .foregroundStyle(.white.opacity(0.3))
                    Text(coordinator.voiceEngine.activeLocaleIdentifier)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                    if !coordinator.voiceEngine.lastHeardStandbySnippet.isEmpty {
                        Spacer()
                        Text("Heard: “\(coordinator.voiceEngine.lastHeardStandbySnippet)”")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
            }

            SettingsCard(title: "Option (⌥) Key & Quick Type") {
                Picker("Trigger Mode", selection: $settings.optionKeyMode) {
                    ForEach(OptionKeyTriggerMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)

                cardDivider
                SettingsToggleRow(
                    title: "Global Quick Type (⌥ + Space)",
                    subtitle: "Summon the floating Sia bar from any app on your Mac.",
                    isOn: $settings.globalQuickTypeEnabled
                )
                cardDivider
                HStack {
                    Image(systemName: coordinator.globalHotkeyActive ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(coordinator.globalHotkeyActive ? .green : .orange)
                    Text(coordinator.globalHotkeyActive ? "Global Option key monitor active." : "Grant System & App Protection Override so ⌥ works everywhere.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                    Button("Reconnect") {
                        coordinator.restartHotkeyMonitor()
                    }
                    .controlSize(.small)
                }
            }

            SettingsCard(title: "Conversation & App Behavior") {
                SettingsToggleRow(
                    title: "Hands-free follow-up listening",
                    subtitle: "Brief window after Sia speaks so you can reply naturally.",
                    isOn: $settings.continuousConversation
                )
                cardDivider
                SettingsToggleRow(
                    title: "Voice Barge-In",
                    subtitle: "Say “Stop” or “Sia” while speaking to interrupt immediately.",
                    isOn: $settings.voiceBargeInEnabled
                )
                cardDivider
                SettingsToggleRow(
                    title: "Launch Sia at Login",
                    subtitle: "Start Sia automatically when you log into your Mac.",
                    isOn: $settings.launchAtLogin
                )
                cardDivider
                SettingsToggleRow(
                    title: "Menu Bar Only Mode",
                    subtitle: "Hide Sia from the Dock and Cmd+Tab switcher.",
                    isOn: $settings.menuBarOnlyMode
                )
                cardDivider
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Listening timeout")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("\(String(format: "%.1f", settings.listeningTimeoutSeconds))s")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                    Slider(value: $settings.listeningTimeoutSeconds, in: 3...10, step: 0.5)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Auto-hide expanded card after")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("\(String(format: "%.1f", settings.autoDismissSeconds))s")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                    Slider(value: $settings.autoDismissSeconds, in: 2...12, step: 0.5)
                }
            }
        }
    }

    // MARK: - 2. Voice & Audio

    private var voiceAndAudioSection: some View {
        VStack(spacing: 12) {
            SettingsCard(title: "NVIDIA Parakeet Speech Recognition (Local Apple Silicon MLX)") {
                HStack {
                    Circle()
                        .fill(coordinator.synthesizer.sttEngineReady && settings.useNvidiaParakeetSTT ? Color(red: 0.46, green: 0.90, blue: 0.28) : .orange)
                        .frame(width: 8, height: 8)
                    Text(coordinator.synthesizer.sttEngineLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button("Refresh") {
                        Task { _ = await coordinator.synthesizer.checkNeuralHealth() }
                    }
                    .controlSize(.small)
                }
                cardDivider
                SettingsToggleRow(
                    title: "Use NVIDIA Parakeet TDT 0.6B for voice commands",
                    subtitle: "Hybrid mode: Apple STT handles instant wake & live captions; NVIDIA Parakeet refines your final command on Apple Silicon MLX (~70ms) for much higher accuracy.",
                    isOn: Binding(
                        get: { settings.useNvidiaParakeetSTT },
                        set: { newVal in
                            settings.useNvidiaParakeetSTT = newVal
                            Task { _ = await coordinator.synthesizer.checkNeuralHealth() }
                        }
                    )
                )
                cardDivider
                Picker("Parakeet Model", selection: Binding(
                    get: { settings.nvidiaParakeetModel },
                    set: { newModel in
                        settings.nvidiaParakeetModel = newModel
                        coordinator.synthesizer.switchParakeetModel(newModel)
                    }
                )) {
                    Text("NVIDIA Parakeet TDT 0.6B v2 (Best English)").tag("mlx-community/parakeet-tdt-0.6b-v2")
                    Text("NVIDIA Parakeet TDT 0.6B v3 (Multilingual)").tag("mlx-community/parakeet-tdt-0.6b-v3")
                }
                .pickerStyle(.menu)
                .disabled(!settings.useNvidiaParakeetSTT)
            }

            SettingsCard(title: "Kokoro-82M Local Neural Voice") {
                HStack {
                    Circle()
                        .fill(coordinator.synthesizer.neuralEngineReady ? Color(red: 0.24, green: 0.90, blue: 0.68) : .orange)
                        .frame(width: 8, height: 8)
                    Text(coordinator.synthesizer.engineLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if !coordinator.synthesizer.neuralEngineReady {
                        Button("Reconnect") {
                            coordinator.synthesizer.startNeuralEngineIfInstalled()
                        }
                        .controlSize(.small)
                    }
                    Button("Preview Voice") {
                        coordinator.synthesizer.speak("Hi, I'm Sia. Everything runs privately on your Mac, and I can scroll, switch tabs, search the web, or run commands right away.")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                cardDivider
                SettingsToggleRow(
                    title: "Speak responses aloud",
                    subtitle: "Streams neural speech sentence-by-sentence with low latency.",
                    isOn: $settings.speakResponses
                )
                cardDivider
                SettingsToggleRow(
                    title: "Subtle wake & timer chimes",
                    subtitle: "Soft procedural audio cues when Sia starts or finishes listening.",
                    isOn: $settings.soundEffectsEnabled
                )
                cardDivider
                Picker("Voice", selection: $settings.neuralVoiceID) {
                    ForEach(NeuralVoiceOption.curated) { v in
                        Text("\(v.name) — \(v.description)").tag(v.id)
                    }
                }
                .pickerStyle(.menu)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Speaking Pace")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("\(Int(settings.speechRate * 100))%")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.cyan)
                    }
                    Slider(value: $settings.speechRate, in: 0.38...0.62)
                }
            }

            SettingsCard(title: "Custom Voice Engine Path (Optional)") {
                HStack(spacing: 8) {
                    TextField("Auto-detect (leave blank)", text: $settings.customVoiceEnginePath)
                        .textFieldStyle(.roundedBorder)
                    Button("Reconnect") {
                        coordinator.synthesizer.startNeuralEngineIfInstalled()
                    }
                    .controlSize(.small)
                }
                Text("Searches Application Support, App Resources, and ~/Documents/Sia/voice-engine automatically.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.48))
            }
        }
    }

    // MARK: - 3. AI & Mac Agent

    private var aiAndAgentSection: some View {
        VStack(spacing: 12) {
            SettingsCard(title: "Computer-Use Agent (NOCA-Style Harness)") {
                SettingsToggleRow(
                    title: "Enable Mac Computer, Browser & Terminal Agent",
                    subtitle: "Controls scrolling, clicking, typing, browser tabs, files, and Terminal safely.",
                    isOn: $settings.computerUseAgentEnabled
                )
                cardDivider
                SettingsToggleRow(
                    title: "Exact-Call Approvals for high-impact actions",
                    subtitle: "Pauses for Yes/No confirmation before risky shell commands, overwrites, or Send/Delete clicks.",
                    isOn: $settings.agentConfirmDestructiveActions
                )
                .disabled(!settings.computerUseAgentEnabled)
                cardDivider
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Max autonomous steps per task")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Limits multi-step planning loops so tasks stay crisp and bounded.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.48))
                    }
                    Spacer()
                    Stepper("\(settings.agentMaxSteps)", value: $settings.agentMaxSteps, in: 4...20)
                        .fixedSize()
                }
                .disabled(!settings.computerUseAgentEnabled)
            }

            SettingsCard(title: "Local Ollama Server") {
                HStack(spacing: 8) {
                    TextField("http://127.0.0.1:11434", text: $settings.ollamaURL)
                        .textFieldStyle(.roundedBorder)
                    Button("Refresh") {
                        Task { await coordinator.brain.refreshOllamaStatus() }
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 7) {
                    Circle()
                        .fill(coordinator.brain.ollamaOnline ? Color(red: 0.24, green: 0.90, blue: 0.68) : .orange)
                        .frame(width: 8, height: 8)
                    Text(coordinator.brain.statusSummary)
                        .font(.system(size: 12, weight: .medium))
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

                    Picker("Vision Model", selection: $settings.visionModelOverride) {
                        Text("Auto (Best local VLM, else Apple Vision OCR)").tag("")
                        ForEach(coordinator.brain.installedModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("Recommended for complex multi-step tasks:")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.55))
                    Text("ollama pull qwen2.5:7b")
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                    Spacer()
                    Button(copiedCommand ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("ollama pull qwen2.5:7b", forType: .string)
                        copiedCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedCommand = false }
                    }
                    .controlSize(.small)
                }
            }

            SettingsCard(title: "Live Web Search & Memory") {
                SettingsToggleRow(
                    title: "Automatic live web search",
                    subtitle: "Checks live news, weather, and current facts automatically.",
                    isOn: $settings.autoWebSearch
                )
                cardDivider
                HStack(spacing: 10) {
                    Button("Clear Short-Term Memory") {
                        coordinator.brain.resetConversation()
                    }
                    .controlSize(.small)

                    Button("Clear Saved History (\(coordinator.history.count))", role: .destructive) {
                        coordinator.clearHistory()
                    }
                    .controlSize(.small)
                    .disabled(coordinator.history.isEmpty)
                    Spacer()
                }
            }
        }
    }

    // MARK: - 4. Notes & Timers

    private var notesAndTimersSection: some View {
        VStack(spacing: 12) {
            SettingsCard(title: "Active Timers") {
                if coordinator.productivity.activeTimers.isEmpty {
                    Text("No active timers. Say “Sia, set a timer for coffee for 5 minutes” or “Remind me in 10 minutes to stretch”.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.52))
                } else {
                    ForEach(coordinator.productivity.activeTimers) { timer in
                        HStack {
                            Image(systemName: "timer").foregroundStyle(.orange)
                            Text(timer.label).font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            Text(timer.formattedRemaining).font(.system(size: 12, design: .monospaced)).foregroundStyle(.orange)
                            Button("Cancel") {
                                coordinator.productivity.cancelTimer(id: timer.id)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            SettingsCard(title: "Quick Voice Notes") {
                if coordinator.productivity.notes.isEmpty {
                    Text("No saved notes yet. Say “Sia, note down call Alex at 5” to capture thoughts hands-free.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.52))
                } else {
                    ForEach(coordinator.productivity.notes) { note in
                        HStack {
                            Text(note.text).font(.system(size: 12.5))
                            Spacer()
                            Button(role: .destructive) {
                                coordinator.productivity.deleteNote(id: note.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.white.opacity(0.6))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button("Clear All Notes", role: .destructive) {
                        _ = coordinator.productivity.clearNotes()
                    }
                    .controlSize(.small)
                }
            }

            SettingsCard(title: "Apple Notes & Markdown Sync") {
                SettingsToggleRow(
                    title: "Mirror quick notes to Apple Notes",
                    subtitle: "Appends voice notes to a “Sia Notes” note automatically.",
                    isOn: $settings.syncNotesToAppleNotes
                )
                cardDivider
                TextField("Optional Markdown / Obsidian folder (e.g. ~/Documents/Vault)", text: $settings.markdownNotesFolderPath)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: - 5. Permissions

    private var permissionsSection: some View {
        VStack(spacing: 10) {
            permissionCard(
                title: "MacBook Microphone",
                subtitle: "Listens for “Sia”, “Hey Sia”, and your voice commands locally.",
                granted: permissions.microphoneGranted,
                buttonTitle: "Allow Mic"
            ) {
                Task {
                    let ok = await permissions.requestMicrophone()
                    if !ok { permissions.openSystemSettings(pane: .microphone) }
                    coordinator.refreshWakeWordState()
                }
            }

            permissionCard(
                title: "On-Device Speech Recognition",
                subtitle: "Private Apple Silicon speech-to-text with live HUD captions.",
                granted: permissions.speechRecognitionGranted,
                buttonTitle: "Allow Speech"
            ) {
                Task {
                    let ok = await permissions.requestSpeechRecognition()
                    if !ok { permissions.openSystemSettings(pane: .speech) }
                    coordinator.refreshWakeWordState()
                }
            }

            permissionCard(
                title: "Accessibility / System & App Protection Override",
                subtitle: "Required for scrolling, clicking, typing, tabs & global ⌥ hotkeys. Set Sia to “Control your entire Mac and all apps”.",
                granted: permissions.accessibilityGranted,
                buttonTitle: "Open Settings"
            ) {
                permissions.requestAccessibilityPrompt()
                permissions.openSystemSettings(pane: .accessibility)
            }

            permissionCard(
                title: "Screen Recording (Screen Vision)",
                subtitle: "Optional. Lets Sia read errors or summarize your active window.",
                granted: permissions.screenRecordingGranted,
                buttonTitle: "Allow Screen"
            ) {
                let ok = permissions.requestScreenRecordingPrompt()
                if !ok { permissions.openSystemSettings(pane: .screenRecording) }
            }

            permissionCard(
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

            permissionCard(
                title: "Apple Reminders",
                subtitle: "Optional. Sync tasks with Apple Reminders across Mac & iPhone.",
                granted: permissions.remindersGranted,
                buttonTitle: "Allow Reminders"
            ) {
                Task {
                    let ok = await permissions.requestRemindersAccess()
                    if !ok { permissions.openSystemSettings(pane: .reminders) }
                }
            }

            SettingsCard(title: "Troubleshooting") {
                Text("After rebuilding Sia, if macOS still blocks clicks or scrolls, open System & App Protection Override → Sia (i) → choose “Control your entire Mac and all apps”, then relaunch Sia.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.60))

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

                    Button("Re-check All") {
                        permissions.refresh()
                        coordinator.restartHotkeyMonitor()
                        coordinator.refreshWakeWordState()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - 6. Commands Cheat Sheet

    private var commandsSection: some View {
        VStack(spacing: 12) {
            SettingsCard(title: "Browser & Page Control (Auto-Detects Active Browser)") {
                commandRow("Open & manage tabs", "“Open a new tab” · “Close this tab” · “Reopen closed tab” · “Switch to tab 2” · “Next tab”")
                cardDivider
                commandRow("Navigate & scroll", "“Scroll down the page” · “Scroll to bottom” · “Refresh page” · “Go back” · “Go forward”")
                cardDivider
                commandRow("Type & click", "“Type hello world in search box” · “Click Settings” · “List my browser tabs”")
            }

            SettingsCard(title: "Files, Terminal & Multi-Step Agent") {
                commandRow("Browse files", "“List files in Downloads” · “Read file ~/Documents/notes.txt”")
                cardDivider
                commandRow("Developer tools", "“Check git status” · “Search inside my Documents folder for invoice”")
                cardDivider
                commandRow("Safety guardrails", "Risky shell commands & Send/Delete clicks always pause for Yes/No approval")
            }

            SettingsCard(title: "Mac Controls, Vision & Everyday") {
                commandRow("Instant Mac controls", "“Turn volume down by 20” · “Turn on dark mode” · “Mute” · “Take a screenshot”")
                cardDivider
                commandRow("Screen Vision & Text", "“Summarize this page” · “What error is on my screen?” · “Rewrite this email”")
                cardDivider
                commandRow("Calendar, Timers & Web", "“Show my Apple Reminders” · “Set a timer for coffee for 5 minutes” · “Weather like in Tokyo?”")
            }
        }
    }

    private func commandRow(_ title: String, _ examples: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.94))
            Text(examples)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.58))
        }
    }

    private func permissionCard(title: String, subtitle: String, granted: Bool, buttonTitle: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(granted ? Color(red: 0.24, green: 0.90, blue: 0.68) : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted {
                Text("Granted")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(red: 0.28, green: 0.92, blue: 0.68))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(red: 0.24, green: 0.90, blue: 0.68).opacity(0.14)))
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.white.opacity(0.055))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(granted ? Color.white.opacity(0.09) : Color.orange.opacity(0.28), lineWidth: 0.7)
                )
        )
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.07))
            .frame(height: 0.6)
    }
}

// MARK: - Reusable Glass Settings Components

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.45))

            VStack(alignment: .leading, spacing: 11) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.7)
                    )
            )
        }
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.94))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.50))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Color(red: 0.20, green: 0.78, blue: 1.0))
        }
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
                    title: "3. Accessibility / Protection Override",
                    detail: "Choose “Control your entire Mac and all apps” for ⌥ hotkeys, scrolling & typing.",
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
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

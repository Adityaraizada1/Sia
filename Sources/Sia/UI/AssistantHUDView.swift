import SwiftUI
import AppKit

// MARK: - Pure Liquid Glass Surfaces

struct LiquidGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Color(red: 0.05, green: 0.06, blue: 0.12).opacity(0.52)), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.38),
                                    Color.white.opacity(0.08),
                                    Color.cyan.opacity(0.18)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: Color.black.opacity(0.34), radius: 18, x: 0, y: 8)
        } else {
            content
                .background(
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        Capsule().fill(Color(red: 0.05, green: 0.06, blue: 0.12).opacity(0.60))
                    }
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.34), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: Color.black.opacity(0.36), radius: 18, x: 0, y: 8)
        }
    }
}

struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 26

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(Color(red: 0.05, green: 0.06, blue: 0.12).opacity(0.62)), in: shape)
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.32),
                                    Color.white.opacity(0.07),
                                    Color.cyan.opacity(0.14)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: Color.black.opacity(0.38), radius: 22, x: 0, y: 10)
        } else {
            content
                .background(
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color(red: 0.05, green: 0.06, blue: 0.12).opacity(0.68))
                    }
                )
                .overlay(
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.07)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: Color.black.opacity(0.40), radius: 22, x: 0, y: 10)
        }
    }
}

// MARK: - Main Floating HUD View (Clean Orb, Zero Ring, Silky Spring Entrance/Exit)

struct AssistantHUDView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @State private var followUpText: String = ""
    @State private var quickTypeText: String = ""
    @State private var isHoveringPill: Bool = false
    @State private var justCopied: Bool = false
    @FocusState private var isInputFocused: Bool
    @FocusState private var isQuickTypeFocused: Bool

    private var isExpanded: Bool {
        coordinator.latestEntry != nil && (coordinator.phase == .speaking || !coordinator.showingCompactOnly)
    }

    private var orbLevel: Float {
        switch coordinator.phase {
        case .listening:
            return max(0.10, coordinator.voiceEngine.audioLevel)
        case .speaking:
            return max(0.16, coordinator.synthesizer.speakingLevel)
        case .thinking:
            return 0.40
        case .error:
            return 0.22
        case .idle:
            return 0.06
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isExpanded, let entry = coordinator.latestEntry {
                expandedCard(entry: entry)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)),
                        removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top))
                    ))
            } else if coordinator.isTypingMode {
                quickTypePill
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)),
                        removal: .opacity
                    ))
            } else {
                minimalPill
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.90, anchor: .top)),
                        removal: .opacity
                    ))
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 32)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Buttery ProMotion-ready Dynamic-Island-style appear & disappear physics
        .scaleEffect(coordinator.hudPresented ? 1.0 : 0.86, anchor: .top)
        .offset(y: coordinator.hudPresented ? 0 : -20)
        .opacity(coordinator.hudPresented ? 1.0 : 0.0)
        .blur(radius: coordinator.hudPresented ? 0 : 5)
        .animation(.spring(response: 0.34, dampingFraction: 0.80), value: coordinator.hudPresented)
        .animation(.spring(response: 0.36, dampingFraction: 0.84), value: isExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: coordinator.isTypingMode)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: coordinator.phase)
        .animation(.spring(response: 0.26, dampingFraction: 0.86), value: livePillText)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHoveringPill = hovering
            }
            coordinator.setHUDHovered(hovering)
        }
        .onChange(of: isInputFocused) { _, focused in
            coordinator.setHUDInputFocused(focused)
        }
        .onChange(of: isQuickTypeFocused) { _, focused in
            coordinator.setHUDInputFocused(focused)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Clean Sculptural Listening / Thinking Capsule (No Ring / No Time Outline!)

    private var minimalPill: some View {
        HStack(spacing: 12) {
            // Pure jewel-like Metal Orb with soft reactive ambient glow — NO countdown ring or outline!
            MetalOrbView(
                audioLevel: orbLevel,
                mode: coordinator.phase.shaderMode,
                isActive: coordinator.isHUDVisible
            )
            .frame(width: 38, height: 38)

            Text(livePillText)
                .font(.system(size: 13.5, weight: hasSpokenText ? .regular : .medium, design: .rounded))
                .foregroundStyle(hasSpokenText ? .white.opacity(0.96) : .white.opacity(0.88))
                .lineLimit(2)
                .truncationMode(.head)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 6)

            if isHoveringPill {
                HStack(spacing: 6) {
                    Button(action: {
                        coordinator.summonTypingMode()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            isQuickTypeFocused = true
                        }
                    }) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help("Type to Sia")

                    Button(action: { coordinator.dismissHUD() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss (Esc)")
                }
                .transition(.opacity.combined(with: .scale(scale: 0.88)))
            } else if case .listening = coordinator.phase {
                SymmetricalWaveformView(bands: coordinator.voiceEngine.spectrumBands)
                    .frame(width: 28, height: 20)
            } else if case .thinking = coordinator.phase {
                ThinkingDotsView()
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 15)
        .padding(.vertical, 8)
        .frame(minWidth: 218, maxWidth: hasSpokenText ? 430 : 244)
        .modifier(LiquidGlassCapsuleModifier())
    }

    // MARK: - Spotlight-Style Quick Type Capsule

    private var quickTypePill: some View {
        HStack(spacing: 11) {
            MetalOrbView(
                audioLevel: 0.24,
                mode: 1.0,
                isActive: coordinator.isHUDVisible
            )
            .frame(width: 36, height: 36)

            TextField("Ask Sia anything or run a Mac command...", text: $quickTypeText)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, design: .rounded))
                .foregroundStyle(.white)
                .focused($isQuickTypeFocused)
                .onSubmit {
                    let trimmed = quickTypeText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    quickTypeText = ""
                    coordinator.submitTypedPrompt(trimmed)
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        isQuickTypeFocused = true
                    }
                }

            if !quickTypeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: {
                    let trimmed = quickTypeText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    quickTypeText = ""
                    coordinator.submitTypedPrompt(trimmed)
                }) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(
                            LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                }
                .buttonStyle(.plain)
            } else {
                Button(action: { coordinator.summonListening(pushToTalk: false) }) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Switch to Voice")
            }

            Button(action: { coordinator.dismissHUD() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .help("Dismiss (Esc)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .frame(width: 436)
        .modifier(LiquidGlassCapsuleModifier())
    }

    private var hasSpokenText: Bool {
        if case .listening = coordinator.phase {
            return !coordinator.voiceEngine.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    private var livePillText: String {
        switch coordinator.phase {
        case .listening:
            let live = coordinator.voiceEngine.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            return live.isEmpty ? "Listening" : live
        case .thinking(let status):
            return status.replacingOccurrences(of: "...", with: "")
        case .error(let msg):
            return msg
        default:
            return "Sia"
        }
    }

    // MARK: - Refined Expanded Response Card

    private func expandedCard(entry: ConversationEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header: Pure Orb + User Prompt + Action Controls
            HStack(spacing: 10) {
                MetalOrbView(
                    audioLevel: orbLevel,
                    mode: coordinator.phase.shaderMode,
                    isActive: coordinator.isHUDVisible
                )
                .frame(width: 32, height: 32)

                Text(entry.userPrompt)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(1)

                Spacer()

                // Copy Reply Button
                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.assistantReply, forType: .string)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        justCopied = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation(.easeOut(duration: 0.2)) { justCopied = false }
                    }
                }) {
                    Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(justCopied ? .green : .white.opacity(0.70))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .help("Copy Reply")

                if coordinator.synthesizer.isSpeaking {
                    Button(action: { coordinator.stopSpeaking() }) {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.white.opacity(0.11)))
                    }
                    .buttonStyle(.plain)
                    .help("Stop Speaking")
                }

                Button(action: { coordinator.summonListening(pushToTalk: false) }) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.13)))
                }
                .buttonStyle(.plain)
                .help("Speak Follow-Up")

                Button(action: { coordinator.dismissHUD() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Dismiss (Esc)")
            }

            // Crisp Action Confirmation Pills
            if !entry.actionBadges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(entry.actionBadges, id: \.self) { badge in
                            HStack(spacing: 5) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.cyan)
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.88))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(Color.cyan.opacity(0.12))
                                    .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.24), lineWidth: 0.6))
                            )
                        }
                    }
                }
            }

            // Live Reply Body + Optional Mac System Snapshot
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .bottom, spacing: 0) {
                        Text(entry.assistantReply + (entry.isStreaming ? " ▍" : ""))
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.96))
                            .lineSpacing(4.2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if let snapshot = entry.snapshot {
                        CleanSystemWidget(snapshot: snapshot) { appName in
                            Task { _ = await MacSystemInspector.shared.openApplication(named: appName) }
                        }
                    }
                }
            }
            .frame(maxHeight: entry.snapshot != nil ? 280 : 155)

            // Active Timers Live Strip (only shown if a timer is ticking)
            if !coordinator.productivity.activeTimers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(coordinator.productivity.activeTimers) { timer in
                            HStack(spacing: 6) {
                                Image(systemName: "timer")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.orange)
                                Text(timer.label.lowercased() == "timer" ? timer.formattedRemaining : "\(timer.label) · \(timer.formattedRemaining)")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.92))
                                Button(action: { coordinator.productivity.cancelTimer(id: timer.id) }) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule()
                                    .fill(Color.orange.opacity(0.14))
                                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.6))
                            )
                        }
                    }
                }
            }

            // Follow-Up Input Bar
            HStack(spacing: 8) {
                TextField("Ask a follow-up...", text: $followUpText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white)
                    .focused($isInputFocused)
                    .onSubmit { submitTypedFollowUp() }

                if !followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: submitTypedFollowUp) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(
                                LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.075))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(isInputFocused ? 0.24 : 0.10), lineWidth: 0.7))
            )
        }
        .padding(16)
        .frame(width: 454)
        .modifier(LiquidGlassCardModifier(cornerRadius: 26))
    }

    private func submitTypedFollowUp() {
        let trimmed = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        followUpText = ""
        coordinator.submitTypedPrompt(trimmed)
    }
}

// MARK: - Subtle Pulsing Thinking Dots

struct ThinkingDotsView: View {
    @State private var animate = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 4.5, height: 4.5)
                    .scaleEffect(animate ? 1.0 : 0.45)
                    .opacity(animate ? 0.95 : 0.30)
                    .animation(
                        .easeInOut(duration: 0.55)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i) * 0.14),
                        value: animate
                    )
            }
        }
        .onAppear { animate = true }
    }
}

// MARK: - Symmetrical 5-Bar Breathing Waveform

struct SymmetricalWaveformView: View {
    var bands: [Float]

    private var fiveBands: [Float] {
        guard bands.count >= 5 else { return [0.16, 0.24, 0.34, 0.24, 0.16] }
        return Array(bands.prefix(5))
    }

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.95), .cyan.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 2.6, height: max(4, CGFloat(fiveBands[i]) * 20))
                    .animation(.easeOut(duration: 0.07), value: fiveBands[i])
            }
        }
    }
}

// MARK: - Refined, Uncluttered Mac System Widget

struct CleanSystemWidget: View {
    let snapshot: MacSystemSnapshot
    let onFocusApp: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                statItem(label: "CPU", value: String(format: "%.0f%%", snapshot.cpuUsagePercent))
                divider
                statItem(label: "Memory", value: String(format: "%.1f / %.0f GB", snapshot.memoryUsedGB, snapshot.memoryTotalGB))
                if let batt = snapshot.batteryPercent {
                    divider
                    statItem(label: snapshot.isCharging ? "Charging" : "Battery", value: "\(batt)%")
                }
            }
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))

            VStack(spacing: 3) {
                ForEach(snapshot.runningApps.prefix(5)) { app in
                    Button(action: { onFocusApp(app.name) }) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(app.isActive ? Color.cyan : Color.white.opacity(0.25))
                                .frame(width: 5, height: 5)
                            Text(app.name)
                                .font(.system(size: 12, weight: app.isActive ? .semibold : .regular))
                                .foregroundStyle(.white.opacity(0.90))
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.0f%%", app.cpuPercent))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.52))
                            Text(String(format: "%.0f MB", app.memoryMB))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .frame(width: 52, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(app.isActive ? 0.08 : 0.0)))
                    }
                    .buttonStyle(.plain)
                    .help("Focus \(app.name)")
                }
            }

            if !snapshot.devServers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(snapshot.devServers.prefix(5)) { srv in
                            HStack(spacing: 5) {
                                Circle().fill(Color.green.opacity(0.85)).frame(width: 5, height: 5)
                                Text("\(srv.processName) :\(srv.port)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.07)))
                        }
                    }
                }
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.10))
            .frame(width: 0.7, height: 22)
    }

    private func statItem(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.48))
        }
        .frame(maxWidth: .infinity)
    }
}

import SwiftUI
import AppKit

// MARK: - Obsidian Smoked-Glass Surfaces with Subtle State-Aware Rim Glow

struct ObsidianGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let accentColors: [Color]
    let shadowRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.055, green: 0.062, blue: 0.105).opacity(0.86),
                                Color(red: 0.028, green: 0.032, blue: 0.058).opacity(0.92)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    // Subtle top-edge specular glass reflection
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.08),
                                Color.white.opacity(0.0)
                            ],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                }
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.28),
                            accentColors.first?.opacity(0.32) ?? Color.cyan.opacity(0.25),
                            accentColors.last?.opacity(0.18) ?? Color.purple.opacity(0.16),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
            )
            .shadow(color: (accentColors.first ?? .cyan).opacity(0.12), radius: 14, x: 0, y: 2)
            .shadow(color: Color.black.opacity(0.48), radius: shadowRadius, x: 0, y: 10)
    }
}

// MARK: - Main Floating HUD View (Dynamic-Island Hug, Zero Text Ghosting, Obsidian Glass)

struct AssistantHUDView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @State private var followUpText: String = ""
    @State private var quickTypeText: String = ""
    @State private var isHoveringHUD: Bool = false
    @State private var justCopied: Bool = false
    @FocusState private var isInputFocused: Bool
    @FocusState private var isQuickTypeFocused: Bool

    private var isExpanded: Bool {
        coordinator.latestEntry != nil && (coordinator.phase == .speaking || !coordinator.showingCompactOnly)
    }

    private var orbLevel: Float {
        switch coordinator.phase {
        case .listening:
            return max(0.08, coordinator.voiceEngine.audioLevel)
        case .speaking:
            return max(0.14, coordinator.synthesizer.speakingLevel)
        case .thinking:
            return 0.42
        case .error:
            return 0.24
        case .idle:
            return 0.05
        }
    }

    private var phaseAccents: [Color] {
        switch coordinator.phase {
        case .listening:
            return [Color(red: 0.08, green: 0.86, blue: 1.0), Color(red: 0.42, green: 0.36, blue: 1.0)]
        case .thinking:
            return [Color(red: 0.98, green: 0.34, blue: 0.74), Color(red: 0.62, green: 0.34, blue: 1.0)]
        case .speaking:
            return [Color(red: 0.12, green: 0.94, blue: 0.80), Color(red: 0.22, green: 0.58, blue: 1.0)]
        case .error:
            return [Color(red: 1.0, green: 0.36, blue: 0.38), Color(red: 1.0, green: 0.62, blue: 0.26)]
        case .idle:
            return [Color.cyan, Color.blue]
        }
    }

    private var phaseTransitionKey: String {
        switch coordinator.phase {
        case .listening:
            return hasSpokenText ? "listening-live" : "listening-idle"
        case .thinking(let s):
            return "thinking-\(s)"
        case .error(let m):
            return "error-\(m)"
        case .speaking:
            return "speaking"
        case .idle:
            return "idle"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isExpanded, let entry = coordinator.latestEntry {
                expandedCard(entry: entry)
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)),
                            removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                        )
                    )
            } else if coordinator.isTypingMode {
                quickTypePill
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)),
                            removal: .opacity
                        )
                    )
            } else {
                compactIslandPill
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .top)),
                            removal: .opacity
                        )
                    )
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 26)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Buttery Dynamic-Island drop-in & snap-up retraction
        .scaleEffect(coordinator.hudPresented ? 1.0 : 0.88, anchor: .top)
        .offset(y: coordinator.hudPresented ? 0 : -16)
        .opacity(coordinator.hudPresented ? 1.0 : 0.0)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: coordinator.hudPresented)
        .animation(.spring(response: 0.36, dampingFraction: 0.84), value: isExpanded)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: coordinator.isTypingMode)
        .animation(.spring(response: 0.30, dampingFraction: 0.86), value: phaseTransitionKey)
        .onHover { hovering in
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                isHoveringHUD = hovering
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

    // MARK: - Compact Dynamic-Island Pill (Hugs Content Tightly, Zero Empty Gap, Zero Text Overlap!)

    private var compactIslandPill: some View {
        HStack(spacing: 11) {
            // Sculptural Obsidian-Core Braided Light Emblem (No Ring / No Time Outline!)
            MetalOrbView(
                audioLevel: orbLevel,
                mode: coordinator.phase.shaderMode,
                isActive: coordinator.isHUDVisible
            )
            .frame(width: 36, height: 36)

            // Crisp Phase-Keyed Text Area (Guarantees Zero Overlapping Ghost Text!)
            ZStack(alignment: .leading) {
                switch coordinator.phase {
                case .listening:
                    if hasSpokenText {
                        Text(liveTranscriptText)
                            .font(.system(size: 13.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.96))
                            .lineLimit(2)
                            .truncationMode(.head)
                            .fixedSize(horizontal: false, vertical: true)
                            .animation(nil, value: liveTranscriptText)
                            .id("listening-live")
                            .transition(.opacity)
                    } else {
                        Text("Listening")
                            .font(.system(size: 13.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.86))
                            .fixedSize()
                            .id("listening-idle")
                            .transition(.opacity)
                    }

                case .thinking(let status):
                    ShimmerStatusText(text: status.replacingOccurrences(of: "...", with: ""))
                        .fixedSize()
                        .id("thinking-\(status)")
                        .transition(.opacity.combined(with: .offset(y: 3)))

                case .error(let msg):
                    Text(msg)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.70))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .id("error-\(msg)")
                        .transition(.opacity)

                default:
                    Text("Sia")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize()
                        .id("idle")
                }
            }
            .frame(maxWidth: 310, alignment: .leading)

            // Trailing Indicator: Smoothly switches between Living Voice Wave, Thinking Pulse, or Hover Micro-Controls
            Group {
                if isHoveringHUD {
                    HStack(spacing: 5) {
                        HUDCircleIconButton(systemName: "keyboard", size: 24, iconSize: 10.5) {
                            coordinator.summonTypingMode()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                isQuickTypeFocused = true
                            }
                        }
                        .help("Type to Sia (⌘K)")

                        HUDCircleIconButton(systemName: "xmark", size: 24, iconSize: 9.5) {
                            coordinator.dismissHUD()
                        }
                        .help("Dismiss (Esc)")
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                } else if case .listening = coordinator.phase {
                    LivingWaveformView(
                        bands: coordinator.voiceEngine.spectrumBands,
                        audioLevel: coordinator.voiceEngine.audioLevel,
                        isActive: coordinator.isHUDVisible
                    )
                    .frame(width: 28, height: 22)
                    .transition(.opacity)
                } else if case .thinking = coordinator.phase {
                    ThinkingPulseBars(accent: phaseAccents.first ?? .pink)
                        .frame(width: 24, height: 18)
                        .transition(.opacity)
                }
            }
            .padding(.leading, 2)
        }
        .padding(.leading, 7)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 50)
        .modifier(ObsidianGlassSurface(shape: Capsule(), accentColors: phaseAccents, shadowRadius: 20))
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: liveTranscriptText.count)
    }

    // MARK: - Spotlight-Style Quick Type Capsule

    private var quickTypePill: some View {
        HStack(spacing: 11) {
            MetalOrbView(
                audioLevel: 0.22,
                mode: 1.0,
                isActive: coordinator.isHUDVisible
            )
            .frame(width: 36, height: 36)

            TextField("Ask Sia anything or run a Mac command...", text: $quickTypeText)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, design: .rounded))
                .foregroundStyle(.white)
                .focused($isQuickTypeFocused)
                .onSubmit { submitQuickType() }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        isQuickTypeFocused = true
                    }
                }

            if !quickTypeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: submitQuickType) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(
                            LinearGradient(colors: phaseAccents, startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                }
                .buttonStyle(.plain)
            } else {
                HUDCircleIconButton(systemName: "mic.fill", size: 26, iconSize: 11) {
                    coordinator.summonListening(pushToTalk: false)
                }
                .help("Switch to Voice")
            }

            HUDCircleIconButton(systemName: "xmark", size: 24, iconSize: 9.5) {
                coordinator.dismissHUD()
            }
            .help("Dismiss (Esc)")
        }
        .padding(.leading, 7)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .frame(width: 440, height: 50)
        .modifier(ObsidianGlassSurface(shape: Capsule(), accentColors: phaseAccents, shadowRadius: 22))
    }

    private func submitQuickType() {
        let trimmed = quickTypeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        quickTypeText = ""
        coordinator.submitTypedPrompt(trimmed)
    }

    private var liveTranscriptText: String {
        coordinator.voiceEngine.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSpokenText: Bool {
        if case .listening = coordinator.phase {
            return !liveTranscriptText.isEmpty
        }
        return false
    }

    // MARK: - Elevated Obsidian Glass Expanded Response Card

    private func expandedCard(entry: ConversationEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header: Sculptural Emblem + Prompt + Tactile Action Buttons
            HStack(spacing: 10) {
                MetalOrbView(
                    audioLevel: orbLevel,
                    mode: coordinator.phase.shaderMode,
                    isActive: coordinator.isHUDVisible
                )
                .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(entry.userPrompt)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                    Text(coordinator.synthesizer.isSpeaking ? "Speaking" : (entry.isStreaming ? "Responding…" : "Sia"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle((phaseAccents.first ?? .cyan).opacity(0.80))
                }

                Spacer(minLength: 8)

                // Copy Reply
                HUDCircleIconButton(
                    systemName: justCopied ? "checkmark" : "doc.on.doc",
                    size: 26,
                    iconSize: 10,
                    tint: justCopied ? .green : .white.opacity(0.75)
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.assistantReply, forType: .string)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        justCopied = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation(.easeOut(duration: 0.2)) { justCopied = false }
                    }
                }
                .help("Copy Reply")

                if coordinator.synthesizer.isSpeaking {
                    HUDCircleIconButton(systemName: "speaker.slash.fill", size: 26, iconSize: 10.5, tint: .white.opacity(0.86)) {
                        coordinator.stopSpeaking()
                    }
                    .help("Stop Speaking")
                }

                HUDCircleIconButton(systemName: "mic.fill", size: 26, iconSize: 10.5, tint: phaseAccents.first ?? .cyan) {
                    coordinator.summonListening(pushToTalk: false)
                }
                .help("Speak Follow-Up")

                HUDCircleIconButton(systemName: "xmark", size: 26, iconSize: 9.5, tint: .white.opacity(0.65)) {
                    coordinator.dismissHUD()
                }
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
                                    .foregroundStyle(phaseAccents.first ?? .cyan)
                                Text(badge)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule()
                                    .fill((phaseAccents.first ?? .cyan).opacity(0.12))
                                    .overlay(Capsule().strokeBorder((phaseAccents.first ?? .cyan).opacity(0.26), lineWidth: 0.65))
                            )
                        }
                    }
                }
            }

            // Subtle Hairline Divider
            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: 0.6)

            // Live Reply Body + Optional Mac System Snapshot
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(entry.assistantReply + (entry.isStreaming ? " ▍" : ""))
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineSpacing(4.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let snapshot = entry.snapshot {
                        CleanSystemWidget(snapshot: snapshot) { appName in
                            Task { _ = await MacSystemInspector.shared.openApplication(named: appName) }
                        }
                    }
                }
            }
            .frame(maxHeight: entry.snapshot != nil ? 280 : 160)

            // Active Timers Live Strip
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

            // Sleek Floating Follow-Up Composer
            HStack(spacing: 8) {
                TextField("Ask a follow-up...", text: $followUpText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5, design: .rounded))
                    .foregroundStyle(.white)
                    .focused($isInputFocused)
                    .onSubmit { submitTypedFollowUp() }

                if !followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: submitTypedFollowUp) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(
                                LinearGradient(colors: phaseAccents, startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8.5)
            .background(
                Capsule()
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isInputFocused ? (phaseAccents.first ?? .cyan).opacity(0.45) : Color.white.opacity(0.10),
                                lineWidth: 0.75
                            )
                    )
            )
        }
        .padding(16)
        .frame(width: 456)
        .modifier(
            ObsidianGlassSurface(
                shape: RoundedRectangle(cornerRadius: 24, style: .continuous),
                accentColors: phaseAccents,
                shadowRadius: 24
            )
        )
    }

    private func submitTypedFollowUp() {
        let trimmed = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        followUpText = ""
        coordinator.submitTypedPrompt(trimmed)
    }
}

// MARK: - Tactile Hover-Responsive Circular Icon Button

struct HUDCircleIconButton: View {
    let systemName: String
    var size: CGFloat = 26
    var iconSize: CGFloat = 10.5
    var tint: Color = .white.opacity(0.80)
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(hovered ? .white : tint)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(Color.white.opacity(hovered ? 0.18 : 0.08))
                        .overlay(Circle().strokeBorder(Color.white.opacity(hovered ? 0.20 : 0.06), lineWidth: 0.6))
                )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.14)) { hovered = h }
        }
    }
}

// MARK: - Luminous Shimmer Status Text (Apple-Intelligence-Grade Thinking Indicator)

struct ShimmerStatusText: View {
    let text: String
    @State private var phase: CGFloat = -0.8

    var body: some View {
        Text(text)
            .font(.system(size: 13.5, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.56))
            .overlay(
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.95), Color.cyan.opacity(0.85), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.75)
                    .offset(x: phase * geo.size.width)
                }
                .mask(
                    Text(text)
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                )
            )
            .onAppear {
                phase = -0.8
                withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                    phase = 1.4
                }
            }
    }
}

// MARK: - Living Fluid Voice Waveform (Breathes Smoothly at Rest, Surges with Voice — Never Static Dots!)

struct LivingWaveformView: View {
    var bands: [Float]
    var audioLevel: Float
    var isActive: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isActive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3) {
                ForEach(0..<5, id: \.self) { i in
                    let rawBand = i < bands.count ? CGFloat(bands[i]) : 0.14
                    // Gentle organic sinusoidal idle breathing so bars feel alive even in silence
                    let centerWeight: CGFloat = [0.55, 0.82, 1.0, 0.82, 0.55][i]
                    let breathe = 0.24 + 0.16 * CGFloat(sin(t * 4.2 + Double(i) * 0.92)) * centerWeight
                    let voiceHeight = rawBand * (0.65 + CGFloat(audioLevel) * 0.65)
                    let finalNorm = min(1.0, max(breathe, voiceHeight))

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.95),
                                    Color(red: 0.12, green: 0.86, blue: 1.0).opacity(0.88)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 2.6, height: max(5.5, finalNorm * 20.0))
                }
            }
        }
    }
}

// MARK: - Synchronized Thinking Pulse Bars

struct ThinkingPulseBars: View {
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 3.2) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = 0.5 + 0.5 * sin(t * 6.4 - Double(i) * 0.85)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.92), accent.opacity(0.88)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 3, height: 5 + CGFloat(wave) * 11)
                }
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
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.055)))

            VStack(spacing: 3) {
                ForEach(snapshot.runningApps.prefix(5)) { app in
                    Button(action: { onFocusApp(app.name) }) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(app.isActive ? Color.cyan : Color.white.opacity(0.25))
                                .frame(width: 5, height: 5)
                            Text(app.name)
                                .font(.system(size: 12, weight: app.isActive ? .semibold : .regular))
                                .foregroundStyle(.white.opacity(0.92))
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
                                    .foregroundStyle(.white.opacity(0.82))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.065)))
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

import SwiftUI
import AppKit

// MARK: - True Apple Liquid Glass Surface (Isolated Backdrop Layer = Zero Text Ghosting!)

struct LiquidGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let accentColors: [Color]
    let tintOpacity: Double
    let shadowRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                if #available(macOS 26.0, *) {
                    // Isolated Liquid Glass backdrop: gives authentic macOS 26 refractive Liquid Glass
                    // WITHOUT ever crossfade-ghosting foreground SwiftUI text!
                    Color.clear
                        .glassEffect(
                            .regular.tint(Color(red: 0.05, green: 0.08, blue: 0.15).opacity(tintOpacity)),
                            in: shape
                        )
                        .overlay(
                            shape.fill(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.14),
                                        Color.white.opacity(0.02),
                                        (accentColors.first ?? .cyan).opacity(0.06)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        )
                } else {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(tintOpacity + 0.16))
                        shape.fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.14), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.46),
                            (accentColors.first ?? .cyan).opacity(0.28),
                            Color.white.opacity(0.12),
                            (accentColors.last ?? .blue).opacity(0.22)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.9
                )
            )
            .shadow(color: (accentColors.first ?? .cyan).opacity(0.16), radius: 14, x: 0, y: 2)
            .shadow(color: Color.black.opacity(0.32), radius: shadowRadius, x: 0, y: 9)
    }
}

// MARK: - Main Floating HUD View (Liquid Glass + ChatGPT Fluid Voice Sphere + Smooth Dynamic-Island Morphing)

struct AssistantHUDView: View {
    @ObservedObject var coordinator: SiaCoordinator
    @State private var followUpText: String = ""
    @State private var quickTypeText: String = ""
    @State private var isHoveringHUD: Bool = false
    @State private var justCopied: Bool = false
    @State private var showAllWebResults: Bool = false
    @FocusState private var isInputFocused: Bool
    @FocusState private var isQuickTypeFocused: Bool

    private var isExpanded: Bool {
        if coordinator.pendingConfirmation != nil, coordinator.latestEntry != nil {
            return true
        }
        guard let entry = coordinator.latestEntry else { return false }
        // Quick action confirmations (scroll, switch tab, close tab, hotkey, type, click, volume, etc.)
        // ALWAYS stay in the sleek compact Sia pill — never opening a pop-up card below!
        if entry.isCompactConfirmation && entry.snapshot == nil && entry.webResults.isEmpty {
            return false
        }
        return coordinator.phase == .speaking || !coordinator.showingCompactOnly
    }

    private var orbLevel: Float {
        if coordinator.isFollowUpListening {
            return max(0.06, coordinator.voiceEngine.audioLevel)
        }
        switch coordinator.phase {
        case .listening:
            return max(0.04, coordinator.voiceEngine.audioLevel)
        case .speaking:
            // Move expressively ONLY while Sia is actively speaking; settle calmly once finished
            return coordinator.synthesizer.isSpeaking ? max(0.08, coordinator.synthesizer.speakingLevel) : 0.03
        case .thinking:
            return 0.32
        case .acting:
            return 0.44
        case .error:
            return 0.20
        case .idle:
            return 0.03
        }
    }

    private var phaseAccents: [Color] {
        switch coordinator.phase {
        case .listening:
            return [Color(red: 0.22, green: 0.78, blue: 1.0), Color(red: 0.10, green: 0.48, blue: 0.98)]
        case .thinking:
            return [Color(red: 0.46, green: 0.66, blue: 1.0), Color(red: 0.36, green: 0.34, blue: 0.96)]
        case .acting:
            return [Color(red: 0.24, green: 0.90, blue: 0.76), Color(red: 0.14, green: 0.56, blue: 0.98)]
        case .speaking:
            if coordinator.latestEntry?.isCompactConfirmation == true {
                return [Color(red: 0.24, green: 0.92, blue: 0.68), Color(red: 0.14, green: 0.72, blue: 0.92)]
            }
            return [Color(red: 0.16, green: 0.86, blue: 0.98), Color(red: 0.12, green: 0.56, blue: 0.98)]
        case .error:
            return [Color(red: 1.0, green: 0.46, blue: 0.42), Color(red: 0.98, green: 0.64, blue: 0.46)]
        case .idle:
            return [Color(red: 0.24, green: 0.78, blue: 1.0), Color.blue]
        }
    }

    private var phaseTransitionKey: String {
        switch coordinator.phase {
        case .listening:
            return hasSpokenText ? "listening-live" : "listening-idle"
        case .thinking(let s):
            return "thinking-\(s)"
        case .acting(let s, let step, _):
            return "acting-\(step)-\(s)"
        case .error(let m):
            return "error-\(m)"
        case .speaking:
            if let entry = coordinator.latestEntry, entry.isCompactConfirmation {
                return "confirm-\(entry.id.uuidString)"
            }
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
                compactLiquidPill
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
        // Buttery ProMotion Dynamic-Island glide-in & retraction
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
        .onChange(of: coordinator.latestEntry?.id) { _, _ in
            showAllWebResults = false
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Compact Liquid Glass Pill (Petite Dynamic-Island Fit, Smoothly Expands When Needed!)

    private var compactLiquidPill: some View {
        HStack(spacing: 10) {
            // ChatGPT-Voice-inspired Living Sky-Cloud Fluid Sphere
            MetalOrbView(
                audioLevel: orbLevel,
                mode: coordinator.phase.shaderMode,
                isActive: coordinator.isHUDVisible
            )
            .frame(width: 32, height: 32)

            // Tightly-hugging Phase-Keyed Text Area (no greedy maxWidth — expands smoothly only as text grows!)
            Group {
                switch coordinator.phase {
                case .listening:
                    if hasSpokenText {
                        Text(liveTranscriptText)
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.98))
                            .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
                            .lineLimit(2)
                            .truncationMode(.head)
                            .fixedSize(horizontal: false, vertical: true)
                            .animation(nil, value: liveTranscriptText)
                            .id("listening-live")
                            .transition(.opacity)
                    } else {
                        Text("Listening")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 1)
                            .fixedSize()
                            .id("listening-idle")
                            .transition(.opacity)
                    }

                case .thinking(let status):
                    ShimmerStatusText(text: status.replacingOccurrences(of: "...", with: ""))
                        .fixedSize()
                        .id("thinking-\(status)")
                        .transition(.opacity.combined(with: .offset(y: 2)))

                case .acting(let status, let step, let maxSteps):
                    HStack(spacing: 6) {
                        if step > 0 {
                            Text("\(step)/\(maxSteps)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color(red: 0.30, green: 0.94, blue: 0.78))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(Color(red: 0.24, green: 0.90, blue: 0.76).opacity(0.16))
                                        .overlay(Capsule().strokeBorder(Color(red: 0.24, green: 0.90, blue: 0.76).opacity(0.32), lineWidth: 0.6))
                                )
                        }
                        ShimmerStatusText(text: status)
                            .lineLimit(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .id("acting-\(step)-\(status)")
                    .transition(.opacity.combined(with: .offset(y: 2)))

                case .error(let msg):
                    Text(msg)
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.74))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .id("error-\(msg)")
                        .transition(.opacity)

                case .speaking:
                    if let entry = coordinator.latestEntry {
                        Text(entry.assistantReply)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.98))
                            .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .id("confirm-\(entry.id.uuidString)")
                            .transition(.opacity)
                    } else {
                        Text("Sia")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.95))
                            .fixedSize()
                            .id("speaking-fallback")
                    }

                default:
                    Text("Sia")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.95))
                        .fixedSize()
                        .id("idle")
                }
            }

            // Trailing Indicator: Always-visible Stop button when acting, Voice Wave, Thinking Pulse, Checkmark, or Hover Controls
            Group {
                if case .acting = coordinator.phase {
                    Button(action: {
                        coordinator.stopActiveAgent()
                        coordinator.dismissHUD()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("Stop")
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color(red: 0.90, green: 0.28, blue: 0.28).opacity(0.90)))
                    }
                    .buttonStyle(.plain)
                    .help("Stop Agent (Esc)")
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
                } else if isHoveringHUD {
                    HStack(spacing: 5) {
                        HUDCircleIconButton(systemName: "keyboard", size: 22, iconSize: 10) {
                            coordinator.summonTypingMode()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                isQuickTypeFocused = true
                            }
                        }
                        .help("Type to Sia (⌘K)")

                        HUDCircleIconButton(systemName: "xmark", size: 22, iconSize: 9) {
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
                    .frame(width: 26, height: 20)
                    .transition(.opacity)
                } else if case .thinking = coordinator.phase {
                    ThinkingPulseBars(accent: phaseAccents.first ?? .cyan)
                        .frame(width: 22, height: 16)
                        .transition(.opacity)
                } else if case .speaking = coordinator.phase, coordinator.latestEntry?.isCompactConfirmation == true {
                    ZStack {
                        Circle()
                            .fill(Color(red: 0.22, green: 0.88, blue: 0.62).opacity(0.22))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(red: 0.30, green: 0.95, blue: 0.70).opacity(0.55), lineWidth: 0.8)
                            )
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(red: 0.34, green: 0.98, blue: 0.72))
                    }
                    .shadow(color: Color(red: 0.22, green: 0.90, blue: 0.64).opacity(0.45), radius: 6, x: 0, y: 0)
                    .transition(.opacity.combined(with: .scale(scale: 0.72)))
                }
            }
            .padding(.leading, 3)
        }
        .padding(.leading, 7)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .modifier(LiquidGlassSurface(shape: Capsule(), accentColors: phaseAccents, tintOpacity: 0.44, shadowRadius: 18))
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: liveTranscriptText)
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: phaseTransitionKey)
    }

    // MARK: - Spotlight-Style Liquid Glass Quick Type Capsule

    private var quickTypePill: some View {
        HStack(spacing: 11) {
            MetalOrbView(
                audioLevel: 0.22,
                mode: 1.0,
                isActive: coordinator.isHUDVisible
            )
            .frame(width: 34, height: 34)

            TextField("Ask Sia, scroll, switch tab, or run a command…", text: $quickTypeText)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.98))
                .focused($isQuickTypeFocused)
                .onSubmit { submitQuickType() }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        isQuickTypeFocused = true
                    }
                }

            if !quickTypeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: submitQuickType) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(
                        Circle()
                            .fill(
                                LinearGradient(colors: phaseAccents, startPoint: .topLeading, endPoint: .bottomTrailing)
                            )
                            .shadow(color: (phaseAccents.first ?? .cyan).opacity(0.45), radius: 6, x: 0, y: 1)
                    )
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                HUDCircleIconButton(systemName: "mic.fill", size: 26, iconSize: 11, tint: phaseAccents.first ?? .cyan) {
                    coordinator.summonListening(pushToTalk: false)
                }
                .help("Switch to Voice")
            }

            HUDCircleIconButton(systemName: "xmark", size: 24, iconSize: 9.5) {
                coordinator.dismissHUD()
            }
            .help("Dismiss (Esc)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 11)
        .padding(.vertical, 7)
        .frame(width: 468, height: 50)
        .modifier(LiquidGlassSurface(shape: Capsule(), accentColors: phaseAccents, tintOpacity: 0.48, shadowRadius: 22))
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

    // MARK: - Airy Apple Liquid Glass Expanded Response Card

    private func expandedCard(entry: ConversationEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header: Living Fluid Orb + Prompt + Tactile Action Buttons
            HStack(spacing: 10) {
                MetalOrbView(
                    audioLevel: orbLevel,
                    mode: coordinator.phase.shaderMode,
                    isActive: coordinator.isHUDVisible
                )
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(entry.userPrompt)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                    if coordinator.isFollowUpListening {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color(red: 0.28, green: 0.90, blue: 0.80))
                                .frame(width: 5.5, height: 5.5)
                            Text(liveTranscriptText.isEmpty ? "Listening for follow-up…" : liveTranscriptText)
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(red: 0.42, green: 0.92, blue: 1.0))
                                .lineLimit(1)
                        }
                    } else {
                        Text(coordinator.synthesizer.isSpeaking ? "Speaking" : (entry.isStreaming ? "Responding…" : "Sia"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle((phaseAccents.first ?? .cyan).opacity(0.92))
                    }
                }

                Spacer(minLength: 8)

                HUDCircleIconButton(
                    systemName: justCopied ? "checkmark" : "doc.on.doc",
                    size: 26,
                    iconSize: 10,
                    tint: justCopied ? .green : .white.opacity(0.80)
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
                    HUDCircleIconButton(systemName: "speaker.slash.fill", size: 26, iconSize: 10.5, tint: .white.opacity(0.88)) {
                        coordinator.stopSpeaking()
                    }
                    .help("Stop Speaking")
                }

                HUDCircleIconButton(systemName: "mic.fill", size: 26, iconSize: 10.5, tint: phaseAccents.first ?? .cyan) {
                    coordinator.summonListening(pushToTalk: false)
                }
                .help("Speak Follow-Up")

                HUDCircleIconButton(systemName: "xmark", size: 26, iconSize: 9.5, tint: .white.opacity(0.70)) {
                    coordinator.dismissHUD()
                }
                .help("Dismiss (Esc)")
            }

            // Action Confirmation Pills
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
                                    .foregroundStyle(.white.opacity(0.94))
                            }
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule()
                                    .fill((phaseAccents.first ?? .cyan).opacity(0.16))
                                    .overlay(Capsule().strokeBorder((phaseAccents.first ?? .cyan).opacity(0.32), lineWidth: 0.65))
                            )
                        }
                    }
                }
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.6)

            // Live Reply Body + Optional Mac System Snapshot
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(entry.assistantReply + (entry.isStreaming ? " ▍" : ""))
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.98))
                        .shadow(color: .black.opacity(0.24), radius: 1.5, x: 0, y: 1)
                        .lineSpacing(4.5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let snapshot = entry.snapshot {
                        CleanSystemWidget(snapshot: snapshot) { appName in
                            Task { _ = await MacSystemInspector.shared.openApplication(named: appName) }
                        }
                    }

                    if !entry.agentSteps.isEmpty {
                        AgentTimelineWidget(steps: entry.agentSteps)
                    }

                    if !entry.webResults.isEmpty {
                        WebResultsWidget(
                            results: entry.webResults,
                            searchPageURL: entry.webSearchURL,
                            showAll: showAllWebResults,
                            onToggleExpand: {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                    showAllWebResults.toggle()
                                }
                                coordinator.updateExpandedHUDHeight(extraTall: showAllWebResults)
                            }
                        )
                    }
                }
            }
            .frame(maxHeight: (entry.snapshot != nil || !entry.webResults.isEmpty || !entry.agentSteps.isEmpty) ? (showAllWebResults ? 360 : 280) : 165)

            // Destructive Action Confirmation Strip (Confirm / Cancel)
            if let confirmation = coordinator.pendingConfirmation {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(confirmation.title)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                        Text(confirmation.detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.66))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button("Cancel") {
                        coordinator.cancelPendingAction()
                    }
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .buttonStyle(.plain)

                    Button(confirmation.confirmLabel) {
                        coordinator.confirmPendingAction()
                    }
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color(red: 0.90, green: 0.28, blue: 0.28)))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.orange.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.36), lineWidth: 0.7)
                        )
                )
            }

            // One-Click In-Place Replacement Bar (Selected-Text Writing Assistant)
            if entry.canInsertIntoActiveApp && !entry.isStreaming {
                HStack(spacing: 8) {
                    Button(action: { coordinator.insertLatestReplyIntoActiveApp() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "text.insert")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Replace Selection in Active App")
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.16, green: 0.66, blue: 0.98), Color(red: 0.24, green: 0.44, blue: 0.96)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                        )
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
            }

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
                                    .foregroundStyle(.white.opacity(0.94))
                                Button(action: { coordinator.productivity.cancelTimer(id: timer.id) }) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.6))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule()
                                    .fill(Color.orange.opacity(0.18))
                                    .overlay(Capsule().strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.6))
                            )
                        }
                    }
                }
            }

            // Glass Follow-Up Composer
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
                    .fill(Color.white.opacity(0.10))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isInputFocused ? (phaseAccents.first ?? .cyan).opacity(0.55) : Color.white.opacity(0.16),
                                lineWidth: 0.75
                            )
                    )
            )
        }
        .padding(16)
        .frame(width: 456)
        .modifier(
            LiquidGlassSurface(
                shape: RoundedRectangle(cornerRadius: 26, style: .continuous),
                accentColors: phaseAccents,
                tintOpacity: 0.50,
                shadowRadius: 22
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
    var tint: Color = .white.opacity(0.84)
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
                        .fill(Color.white.opacity(hovered ? 0.22 : 0.11))
                        .overlay(Circle().strokeBorder(Color.white.opacity(hovered ? 0.30 : 0.12), lineWidth: 0.6))
                )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.14)) { hovered = h }
        }
    }
}

// MARK: - Luminous Shimmer Status Text

struct ShimmerStatusText: View {
    let text: String
    @State private var phase: CGFloat = -0.8

    var body: some View {
        Text(text)
            .font(.system(size: 13.5, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.66))
            .overlay(
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.98), Color(red: 0.42, green: 0.88, blue: 1.0), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.78)
                    .offset(x: phase * geo.size.width)
                }
                .mask(
                    Text(text)
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                )
            )
            .onAppear {
                phase = -0.8
                withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) {
                    phase = 1.4
                }
            }
    }
}

// MARK: - Silky 60fps Frame-Interpolated Voice Waveform (Zero Jerkiness!)

private final class SmoothWaveformBuffer {
    var smoothedHeights: [CGFloat] = [0.22, 0.26, 0.30, 0.26, 0.22]
    var smoothedLevel: CGFloat = 0.0
    var lastTime: TimeInterval = 0
}

struct LivingWaveformView: View {
    var bands: [Float]
    var audioLevel: Float
    var isActive: Bool

    @State private var buffer = SmoothWaveformBuffer()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isActive)) { timeline in
            let now = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let dt: Double
                if buffer.lastTime == 0 {
                    dt = 1.0 / 60.0
                } else {
                    dt = min(0.05, max(0.001, now - buffer.lastTime))
                }
                buffer.lastTime = now

                // Smooth the 9Hz mic audio level into a fluid 60fps envelope (eliminates stair-step jumps!)
                let targetLevel = CGFloat(min(1.0, max(0.0, audioLevel)))
                let envRate: Double = targetLevel > buffer.smoothedLevel ? 14.0 : 8.5
                buffer.smoothedLevel += (targetLevel - buffer.smoothedLevel) * CGFloat(1.0 - exp(-dt * envRate))

                let barCount = 5
                let barWidth: CGFloat = 2.5
                let spacing: CGFloat = 3.0
                let totalW = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * spacing
                let startX = (size.width - totalW) * 0.5
                let centerWeights: [CGFloat] = [0.56, 0.84, 1.0, 0.84, 0.56]
                let phaseOffsets: [Double] = [0.0, 0.85, 1.7, 2.55, 3.4]

                let gradient = Gradient(colors: [
                    Color.white.opacity(0.98),
                    Color(red: 0.34, green: 0.84, blue: 1.0).opacity(0.92)
                ])

                for i in 0..<barCount {
                    let rawBand = i < bands.count ? CGFloat(min(1.0, max(0.0, bands[i]))) : 0.12
                    // Smooth additive wave (no sharp max() kinks!): calm gentle sine wave + organic voice swell
                    let gentleWave = 0.24 + 0.11 * CGFloat(sin(now * 3.2 + phaseOffsets[i])) * centerWeights[i]
                    let voiceMod = 0.5 + 0.5 * CGFloat(sin(now * 6.8 + phaseOffsets[i] * 1.4))
                    let voiceDrive = (buffer.smoothedLevel * 0.68 + rawBand * 0.32) * centerWeights[i] * (0.68 + 0.32 * voiceMod)
                    let targetNorm = min(1.0, max(0.18, gentleWave + voiceDrive * 0.88))

                    // Per-bar exponential smoothing at 60fps for liquid-smooth rise & fall
                    let barRate: Double = targetNorm > buffer.smoothedHeights[i] ? 16.0 : 10.0
                    buffer.smoothedHeights[i] += (targetNorm - buffer.smoothedHeights[i]) * CGFloat(1.0 - exp(-dt * barRate))

                    let barHeight = max(4.5, buffer.smoothedHeights[i] * size.height)
                    let x = startX + CGFloat(i) * (barWidth + spacing)
                    let y = (size.height - barHeight) * 0.5
                    let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                    let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)

                    context.fill(
                        path,
                        with: .linearGradient(
                            gradient,
                            startPoint: CGPoint(x: rect.midX, y: rect.minY),
                            endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                        )
                    )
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
                    let wave = 0.5 + 0.5 * sin(t * 6.2 - Double(i) * 0.85)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.96), accent.opacity(0.90)],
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
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))

            VStack(spacing: 3) {
                ForEach(snapshot.runningApps.prefix(5)) { app in
                    Button(action: { onFocusApp(app.name) }) {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(app.isActive ? Color(red: 0.34, green: 0.86, blue: 1.0) : Color.white.opacity(0.32))
                                .frame(width: 5, height: 5)
                            Text(app.name)
                                .font(.system(size: 12, weight: app.isActive ? .semibold : .regular))
                                .foregroundStyle(.white.opacity(0.94))
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.0f%%", app.cpuPercent))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.58))
                            Text(String(format: "%.0f MB", app.memoryMB))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.50))
                                .frame(width: 52, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(app.isActive ? 0.11 : 0.0)))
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
                                Circle().fill(Color.green.opacity(0.88)).frame(width: 5, height: 5)
                                Text("\(srv.processName) :\(srv.port)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.86))
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.09)))
                        }
                    }
                }
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 0.7, height: 22)
    }

    private func statItem(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.56))
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Expandable Live Web Search Results Widget (Clickable Sources + Open in Browser)

struct WebResultsWidget: View {
    let results: [WebSearchResult]
    let searchPageURL: String?
    let showAll: Bool
    let onToggleExpand: () -> Void

    private var visibleResults: [WebSearchResult] {
        showAll ? results : Array(results.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                Text("Web Results")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.82))
                Text("· \(results.count)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))

                Spacer()

                if let urlStr = searchPageURL, let url = URL(string: urlStr) {
                    Button(action: { NSWorkspace.shared.open(url) }) {
                        HStack(spacing: 4) {
                            Text("Open on Web")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Color(red: 0.42, green: 0.88, blue: 1.0))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(Color(red: 0.22, green: 0.78, blue: 1.0).opacity(0.14))
                                .overlay(Capsule().strokeBorder(Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.28), lineWidth: 0.6))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Open full web search in your browser")
                }
            }

            VStack(spacing: 6) {
                ForEach(visibleResults) { item in
                    WebResultRow(item: item)
                }
            }

            if results.count > 3 {
                Button(action: onToggleExpand) {
                    HStack(spacing: 5) {
                        Text(showAll ? "Show fewer results" : "Expand all \(results.count) results")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                        Image(systemName: showAll ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.07))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }
}

private struct WebResultRow: View {
    let item: WebSearchResult
    @State private var hovered = false

    var body: some View {
        Button(action: {
            if let url = URL(string: item.url) {
                NSWorkspace.shared.open(url)
            }
        }) {
            VStack(alignment: .leading, spacing: 3.5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.96))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(hovered ? 0.85 : 0.36))
                }

                HStack(spacing: 5) {
                    Text(item.displayDomain)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color(red: 0.42, green: 0.86, blue: 1.0).opacity(0.92))
                        .lineLimit(1)
                    if item.source != "Web" {
                        Text("· \(item.source)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.50))
                    }
                }

                if !item.snippet.isEmpty {
                    Text(item.snippet)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white.opacity(hovered ? 0.14 : 0.08))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.white.opacity(hovered ? 0.24 : 0.09), lineWidth: 0.6)
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.14)) { hovered = h }
        }
        .help("Open \(item.displayDomain)")
    }
}

// MARK: - NOCA-Style Computer-Use Agent Timeline Widget

private struct AgentTimelineWidget: View {
    let steps: [AgentStepRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "cpu")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.90, blue: 0.76))
                Text("Agent Trajectory (\(steps.count) \(steps.count == 1 ? "step" : "steps"))")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.86))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(steps) { step in
                    HStack(alignment: .top, spacing: 7) {
                        statusIcon(for: step.status)
                            .frame(width: 13, height: 13)
                            .padding(.top, 1.5)

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                Text(step.summary)
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.94))
                                    .lineLimit(1)
                                Text(step.controller)
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.white.opacity(0.08)))
                                Spacer()
                                if let ms = step.durationMs {
                                    Text(ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000.0) : "\(ms)ms")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.42))
                                }
                            }
                            if !step.detail.isEmpty {
                                Text(step.detail)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.62))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.white.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                )
        )
    }

    @ViewBuilder
    private func statusIcon(for status: AgentStepStatus) -> some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .awaitingApproval:
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 10.5))
                .foregroundStyle(.orange)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color(red: 0.28, green: 0.90, blue: 0.66))
        case .rejectedStale:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.yellow)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.42))
        case .cancelled:
            Image(systemName: "slash.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
    }
}

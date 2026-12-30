import Foundation
import SwiftUI

// MARK: - Assistant State Machine

enum AssistantPhase: Equatable {
    case idle
    case listening
    case thinking(status: String)
    case acting(status: String, step: Int, maxSteps: Int)
    case speaking
    case error(String)

    var label: String {
        switch self {
        case .idle: return "Ready"
        case .listening: return "Listening"
        case .thinking(let status): return status
        case .acting(let status, let step, let maxSteps):
            return step > 0 ? "Step \(step)/\(maxSteps) · \(status)" : status
        case .speaking: return "Sia"
        case .error: return "Attention"
        }
    }

    var isActive: Bool {
        if case .idle = self { return false }
        return true
    }

    var shaderMode: Float {
        switch self {
        case .idle: return 0.0
        case .listening: return 1.0
        case .thinking: return 2.0
        case .acting: return 2.0
        case .speaking: return 3.0
        case .error: return 4.0
        }
    }
}

enum OptionKeyTriggerMode: String, CaseIterable, Identifiable, Codable {
    case smart = "smart"
    case singleTap = "singleTap"
    case holdOnly = "holdOnly"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: return "Smart Option (Double-Tap or Hold ⌥)"
        case .singleTap: return "Single-Tap Option (Solo ⌥)"
        case .holdOnly: return "Hold Option Only (Push-to-Talk ⌥)"
        }
    }

    var subtitle: String {
        switch self {
        case .smart: return "Double-tap ⌥ to toggle listening, or hold ⌥ alone for Push-to-Talk. Zero shortcut conflicts."
        case .singleTap: return "A clean solo tap of ⌥ toggles listening. Automatically ignored when used with another key."
        case .holdOnly: return "Hold ⌥ while speaking and release to send immediately."
        }
    }
}

// MARK: - System Snapshot Data Models

struct RunningAppSummary: Identifiable, Codable, Hashable {
    var id: Int { pid }
    let pid: Int
    let name: String
    let bundleIdentifier: String
    let isActive: Bool
    let cpuPercent: Double
    let memoryMB: Double
}

struct ProcessMetric: Identifiable, Codable, Hashable {
    var id: Int { pid }
    let pid: Int
    let name: String
    let cpuPercent: Double
    let memoryMB: Double
    let category: String
}

struct ListeningPortInfo: Identifiable, Codable, Hashable {
    var id: String { "\(pid)-\(port)" }
    let pid: Int
    let processName: String
    let port: String
}

struct MacSystemSnapshot: Codable, Equatable {
    let capturedAt: Date
    let frontmostApp: String
    let activeWindowTitle: String
    let cpuUsagePercent: Double
    let memoryUsedGB: Double
    let memoryTotalGB: Double
    let memoryPressure: String
    let batteryPercent: Int?
    let isCharging: Bool
    let diskFreeGB: Double
    let diskTotalGB: Double
    let uptimeSummary: String
    let runningApps: [RunningAppSummary]
    let topProcesses: [ProcessMetric]
    let devServers: [ListeningPortInfo]
}

// MARK: - Native Timers & Quick Notes Models

struct SiaTimerItem: Identifiable, Codable, Equatable {
    let id: UUID
    let label: String
    let durationSeconds: TimeInterval
    let fireDate: Date

    var remainingSeconds: TimeInterval {
        max(0, fireDate.timeIntervalSinceNow)
    }

    var formattedRemaining: String {
        let total = Int(ceil(remainingSeconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Destructive Action Confirmation

struct PendingConfirmation: Identifiable, Equatable {
    let id: UUID
    let actionID: String
    let title: String
    let detail: String
    let confirmLabel: String
    let payload: String?

    init(
        id: UUID = UUID(),
        actionID: String,
        title: String,
        detail: String,
        confirmLabel: String = "Confirm",
        payload: String? = nil
    ) {
        self.id = id
        self.actionID = actionID
        self.title = title
        self.detail = detail
        self.confirmLabel = confirmLabel
        self.payload = payload
    }
}

struct SiaNoteItem: Identifiable, Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let text: String

    init(id: UUID = UUID(), createdAt: Date = Date(), text: String) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
    }
}

// MARK: - Web Search Data Models

struct WebSearchResult: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    let title: String
    let url: String
    let displayDomain: String
    let snippet: String
    let source: String

    init(
        id: UUID = UUID(),
        title: String,
        url: String,
        displayDomain: String,
        snippet: String,
        source: String = "Web"
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.displayDomain = displayDomain
        self.snippet = snippet
        self.source = source
    }
}

struct WebSearchBundle: Equatable {
    let query: String
    let instantAnswer: String?
    let results: [WebSearchResult]
    let searchPageURL: String
}

// MARK: - Conversation Model

struct ConversationEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let userPrompt: String
    var assistantReply: String
    let toolsUsed: [String]
    let actionBadges: [String]
    let snapshot: MacSystemSnapshot?
    let webResults: [WebSearchResult]
    let webSearchURL: String?
    let agentSteps: [AgentStepRecord]
    let usedOfflineFallback: Bool
    let isStreaming: Bool
    let isCompactConfirmation: Bool
    let quickDismissDelay: Double?
    let canInsertIntoActiveApp: Bool
    let replacementText: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        userPrompt: String,
        assistantReply: String,
        toolsUsed: [String] = [],
        actionBadges: [String] = [],
        snapshot: MacSystemSnapshot? = nil,
        webResults: [WebSearchResult] = [],
        webSearchURL: String? = nil,
        agentSteps: [AgentStepRecord] = [],
        usedOfflineFallback: Bool = false,
        isStreaming: Bool = false,
        isCompactConfirmation: Bool = false,
        quickDismissDelay: Double? = nil,
        canInsertIntoActiveApp: Bool = false,
        replacementText: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.userPrompt = userPrompt
        self.assistantReply = assistantReply
        self.toolsUsed = toolsUsed
        self.actionBadges = actionBadges
        self.snapshot = snapshot
        self.webResults = webResults
        self.webSearchURL = webSearchURL
        self.agentSteps = agentSteps
        self.usedOfflineFallback = usedOfflineFallback
        self.isStreaming = isStreaming
        self.isCompactConfirmation = isCompactConfirmation
        self.quickDismissDelay = quickDismissDelay
        self.canInsertIntoActiveApp = canInsertIntoActiveApp
        self.replacementText = replacementText
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        self.userPrompt = try c.decodeIfPresent(String.self, forKey: .userPrompt) ?? ""
        self.assistantReply = try c.decodeIfPresent(String.self, forKey: .assistantReply) ?? ""
        self.toolsUsed = try c.decodeIfPresent([String].self, forKey: .toolsUsed) ?? []
        self.actionBadges = try c.decodeIfPresent([String].self, forKey: .actionBadges) ?? []
        self.snapshot = try c.decodeIfPresent(MacSystemSnapshot.self, forKey: .snapshot)
        self.webResults = try c.decodeIfPresent([WebSearchResult].self, forKey: .webResults) ?? []
        self.webSearchURL = try c.decodeIfPresent(String.self, forKey: .webSearchURL)
        self.agentSteps = try c.decodeIfPresent([AgentStepRecord].self, forKey: .agentSteps) ?? []
        self.usedOfflineFallback = try c.decodeIfPresent(Bool.self, forKey: .usedOfflineFallback) ?? false
        self.isStreaming = try c.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false
        self.isCompactConfirmation = try c.decodeIfPresent(Bool.self, forKey: .isCompactConfirmation) ?? false
        self.quickDismissDelay = try c.decodeIfPresent(Double.self, forKey: .quickDismissDelay)
        self.canInsertIntoActiveApp = try c.decodeIfPresent(Bool.self, forKey: .canInsertIntoActiveApp) ?? false
        self.replacementText = try c.decodeIfPresent(String.self, forKey: .replacementText)
    }
}

// MARK: - Persisted Settings

@MainActor
final class SiaSettings: ObservableObject {
    static let shared = SiaSettings()

    @Published var wakeWordEnabled: Bool {
        didSet { UserDefaults.standard.set(wakeWordEnabled, forKey: "sia.wakeWordEnabled") }
    }
    @Published var instantNameWake: Bool {
        didSet { UserDefaults.standard.set(instantNameWake, forKey: "sia.instantNameWake") }
    }
    @Published var wakePhrase: String {
        didSet { UserDefaults.standard.set(wakePhrase, forKey: "sia.wakePhrase") }
    }
    @Published var optionKeyMode: OptionKeyTriggerMode {
        didSet { UserDefaults.standard.set(optionKeyMode.rawValue, forKey: "sia.optionKeyMode") }
    }
    @Published var ollamaURL: String {
        didSet { UserDefaults.standard.set(ollamaURL, forKey: "sia.ollamaURL") }
    }
    @Published var selectedModel: String {
        didSet { UserDefaults.standard.set(selectedModel, forKey: "sia.selectedModel") }
    }
    @Published var neuralVoiceID: String {
        didSet { UserDefaults.standard.set(neuralVoiceID, forKey: "sia.neuralVoiceID") }
    }
    @Published var speechRate: Float {
        didSet { UserDefaults.standard.set(speechRate, forKey: "sia.speechRate") }
    }
    @Published var speakResponses: Bool {
        didSet { UserDefaults.standard.set(speakResponses, forKey: "sia.speakResponses") }
    }
    @Published var soundEffectsEnabled: Bool {
        didSet { UserDefaults.standard.set(soundEffectsEnabled, forKey: "sia.soundEffectsEnabled") }
    }
    @Published var autoDuckMedia: Bool {
        didSet { UserDefaults.standard.set(autoDuckMedia, forKey: "sia.autoDuckMedia") }
    }
    @Published var autoWebSearch: Bool {
        didSet { UserDefaults.standard.set(autoWebSearch, forKey: "sia.autoWebSearch") }
    }
    @Published var listeningTimeoutSeconds: Double {
        didSet { UserDefaults.standard.set(listeningTimeoutSeconds, forKey: "sia.listeningTimeoutSeconds") }
    }
    @Published var autoDismissSeconds: Double {
        didSet { UserDefaults.standard.set(autoDismissSeconds, forKey: "sia.autoDismissSeconds") }
    }
    @Published var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: "sia.hasCompletedOnboarding") }
    }
    @Published var continuousConversation: Bool {
        didSet { UserDefaults.standard.set(continuousConversation, forKey: "sia.continuousConversation") }
    }
    @Published var followUpWindowSeconds: Double {
        didSet { UserDefaults.standard.set(followUpWindowSeconds, forKey: "sia.followUpWindowSeconds") }
    }
    @Published var voiceBargeInEnabled: Bool {
        didSet { UserDefaults.standard.set(voiceBargeInEnabled, forKey: "sia.voiceBargeInEnabled") }
    }
    @Published var globalQuickTypeEnabled: Bool {
        didSet { UserDefaults.standard.set(globalQuickTypeEnabled, forKey: "sia.globalQuickTypeEnabled") }
    }
    @Published var menuBarOnlyMode: Bool {
        didSet { UserDefaults.standard.set(menuBarOnlyMode, forKey: "sia.menuBarOnlyMode") }
    }
    @Published var launchAtLogin: Bool {
        didSet { UserDefaults.standard.set(launchAtLogin, forKey: "sia.launchAtLogin") }
    }
    @Published var customVoiceEnginePath: String {
        didSet { UserDefaults.standard.set(customVoiceEnginePath, forKey: "sia.customVoiceEnginePath") }
    }
    @Published var visionModelOverride: String {
        didSet { UserDefaults.standard.set(visionModelOverride, forKey: "sia.visionModelOverride") }
    }
    @Published var syncNotesToAppleNotes: Bool {
        didSet { UserDefaults.standard.set(syncNotesToAppleNotes, forKey: "sia.syncNotesToAppleNotes") }
    }
    @Published var markdownNotesFolderPath: String {
        didSet { UserDefaults.standard.set(markdownNotesFolderPath, forKey: "sia.markdownNotesFolderPath") }
    }
    /// Keeps AirPods / Bluetooth headphones in crystal-clear A2DP stereo by using the built-in MacBook mic
    /// for voice input instead of forcing AirPods into muffled mono HFP/SCO mode.
    @Published var preferBuiltInMicWithBluetooth: Bool {
        didSet { UserDefaults.standard.set(preferBuiltInMicWithBluetooth, forKey: "sia.preferBuiltInMicWithBluetooth") }
    }
    /// Native NOCA-style autonomous multi-step Computer/Browser/Terminal agent.
    @Published var computerUseAgentEnabled: Bool {
        didSet { UserDefaults.standard.set(computerUseAgentEnabled, forKey: "sia.computerUseAgentEnabled") }
    }
    @Published var agentMaxSteps: Int {
        didSet { UserDefaults.standard.set(agentMaxSteps, forKey: "sia.agentMaxSteps") }
    }
    @Published var agentContextLength: Int {
        didSet { UserDefaults.standard.set(agentContextLength, forKey: "sia.agentContextLength") }
    }
    @Published var agentConfirmDestructiveActions: Bool {
        didSet { UserDefaults.standard.set(agentConfirmDestructiveActions, forKey: "sia.agentConfirmDestructiveActions") }
    }
    /// Uses NVIDIA Parakeet TDT 0.6B (via local Apple Silicon MLX) to refine active voice commands for higher accuracy.
    @Published var useNvidiaParakeetSTT: Bool {
        didSet { UserDefaults.standard.set(useNvidiaParakeetSTT, forKey: "sia.useNvidiaParakeetSTT") }
    }
    @Published var nvidiaParakeetModel: String {
        didSet { UserDefaults.standard.set(nvidiaParakeetModel, forKey: "sia.nvidiaParakeetModel") }
    }

    private init() {
        let d = UserDefaults.standard
        self.wakeWordEnabled = d.object(forKey: "sia.wakeWordEnabled") as? Bool ?? true
        self.instantNameWake = d.object(forKey: "sia.instantNameWake") as? Bool ?? true
        self.wakePhrase = d.string(forKey: "sia.wakePhrase") ?? "hey sia"
        let modeRaw = d.string(forKey: "sia.optionKeyMode") ?? OptionKeyTriggerMode.smart.rawValue
        self.optionKeyMode = OptionKeyTriggerMode(rawValue: modeRaw) ?? .smart
        self.ollamaURL = d.string(forKey: "sia.ollamaURL") ?? "http://127.0.0.1:11434"
        self.selectedModel = d.string(forKey: "sia.selectedModel") ?? ""
        self.neuralVoiceID = d.string(forKey: "sia.neuralVoiceID") ?? "af_heart"
        let storedRate = d.object(forKey: "sia.speechRate") as? Float
        self.speechRate = storedRate ?? 0.51
        self.speakResponses = d.object(forKey: "sia.speakResponses") as? Bool ?? true
        self.soundEffectsEnabled = d.object(forKey: "sia.soundEffectsEnabled") as? Bool ?? true
        self.autoDuckMedia = d.object(forKey: "sia.autoDuckMedia") as? Bool ?? true
        self.autoWebSearch = d.object(forKey: "sia.autoWebSearch") as? Bool ?? true
        let storedListenTimeout = d.object(forKey: "sia.listeningTimeoutSeconds") as? Double
        self.listeningTimeoutSeconds = storedListenTimeout ?? 4.5
        let storedDismiss = d.object(forKey: "sia.autoDismissSeconds") as? Double
        self.autoDismissSeconds = storedDismiss ?? 5.0
        self.hasCompletedOnboarding = d.bool(forKey: "sia.hasCompletedOnboarding")
        self.continuousConversation = d.object(forKey: "sia.continuousConversation") as? Bool ?? true
        let storedFollowUp = d.object(forKey: "sia.followUpWindowSeconds") as? Double
        self.followUpWindowSeconds = storedFollowUp ?? 5.0
        self.voiceBargeInEnabled = d.object(forKey: "sia.voiceBargeInEnabled") as? Bool ?? true
        self.globalQuickTypeEnabled = d.object(forKey: "sia.globalQuickTypeEnabled") as? Bool ?? true
        self.menuBarOnlyMode = d.bool(forKey: "sia.menuBarOnlyMode")
        self.launchAtLogin = d.bool(forKey: "sia.launchAtLogin")
        self.customVoiceEnginePath = d.string(forKey: "sia.customVoiceEnginePath") ?? ""
        self.visionModelOverride = d.string(forKey: "sia.visionModelOverride") ?? ""
        self.syncNotesToAppleNotes = d.bool(forKey: "sia.syncNotesToAppleNotes")
        self.markdownNotesFolderPath = d.string(forKey: "sia.markdownNotesFolderPath") ?? ""
        self.preferBuiltInMicWithBluetooth = d.object(forKey: "sia.preferBuiltInMicWithBluetooth") as? Bool ?? true
        self.computerUseAgentEnabled = d.object(forKey: "sia.computerUseAgentEnabled") as? Bool ?? true
        let storedMaxSteps = d.object(forKey: "sia.agentMaxSteps") as? Int
        self.agentMaxSteps = storedMaxSteps ?? 10
        let storedCtx = d.object(forKey: "sia.agentContextLength") as? Int
        self.agentContextLength = storedCtx ?? 16384
        self.agentConfirmDestructiveActions = d.object(forKey: "sia.agentConfirmDestructiveActions") as? Bool ?? true
        self.useNvidiaParakeetSTT = d.object(forKey: "sia.useNvidiaParakeetSTT") as? Bool ?? true
        self.nvidiaParakeetModel = d.string(forKey: "sia.nvidiaParakeetModel") ?? "mlx-community/parakeet-tdt-0.6b-v2"
    }

    /// Extracted core AI name from wakePhrase (e.g. "hey sia" -> "sia").
    var coreWakeName: String {
        let base = wakePhrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stripped = base
            .replacingOccurrences(of: #"^(hey|hi|ok|okay|hello|yo)\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? "sia" : stripped
    }

    /// Phonetic variants matched with strict word-boundaries so calling "Sia" or "Hey Sia" triggers
    /// on the very first try across US, UK, and Indian English accents without false-triggering on
    /// substrings like "Asia" or "amnesia".
    var wakePhraseVariants: [String] {
        let base = wakePhrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let name = coreWakeName
        var variants: [String] = []
        if !base.isEmpty { variants.append(base) }

        if name == "sia" {
            let prefixes = ["hey ", "hi ", "ok ", "okay ", "hello ", "yo "]
            // With an explicit wake prefix ("hey ..."), Apple's on-device STT frequently emits close
            // phonetic renderings like "hey see", "hey sea", "hey shia", "hey sira", "hey diya", etc.
            let prefixedNameForms = [
                "sia", "siya", "siah", "sya", "seia", "siyah",
                "see ya", "see a", "seeya", "sea ya", "see", "sea", "say",
                "shia", "shiya", "shea", "sheer", "she",
                "sira", "syra", "sierra", "sienna", "sita", "seema", "sim", "sir",
                "cya", "cia", "c a", "c",
                "thea", "tia", "zia", "ria", "riya", "dia", "diya", "jiya", "piya", "lia", "mia", "nia"
            ]
            for p in prefixes {
                for n in prefixedNameForms {
                    variants.append(p + n)
                }
            }
            // Standalone direct name calling ("Sia"!) — tight list with strict word boundaries
            // so everyday words like "see" or "she" never false-trigger without a prefix.
            if instantNameWake {
                variants.append(contentsOf: [
                    "sia", "siya", "siah", "sya", "seia", "siyah",
                    "shia", "shiya", "shea", "sira", "syra", "sierra",
                    "see ya", "seeya", "zia", "thea", "tia", "cia", "cya"
                ])
            }
        } else {
            variants.append("hey \(name)")
            variants.append("hi \(name)")
            variants.append("ok \(name)")
            variants.append("okay \(name)")
            variants.append("hello \(name)")
            if instantNameWake {
                variants.append(name)
            }
        }
        return Array(Set(variants)).sorted { $0.count > $1.count }
    }
}

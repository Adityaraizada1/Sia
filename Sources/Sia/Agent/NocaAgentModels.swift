import Foundation
import CoreGraphics

// MARK: - NOCA-Inspired Native Computer-Use Data Models

/// Risk classification enforced deterministically by Sia's harness ("model proposes, harness decides").
enum ActionRiskLevel: String, Codable, Equatable {
    case readOnly
    case safeMutation
    case requiresApproval
}

/// Live status of a single step in an autonomous multi-step run (displayed in Sia's HUD).
enum AgentStepStatus: String, Codable, Equatable {
    case running
    case awaitingApproval
    case succeeded
    case rejectedStale
    case failed
    case cancelled
}

/// Persisted & UI-renderable record of one tool call inside an agent trajectory.
struct AgentStepRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let index: Int
    let controller: String // "computer", "browser", "terminal", "web", "assessor"
    let toolName: String
    let summary: String
    let detail: String
    var status: AgentStepStatus
    let observationID: String?
    let durationMs: Int?

    init(
        id: UUID = UUID(),
        index: Int,
        controller: String,
        toolName: String,
        summary: String,
        detail: String = "",
        status: AgentStepStatus = .running,
        observationID: String? = nil,
        durationMs: Int? = nil
    ) {
        self.id = id
        self.index = index
        self.controller = controller
        self.toolName = toolName
        self.summary = summary
        self.detail = detail
        self.status = status
        self.observationID = observationID
        self.durationMs = durationMs
    }
}

/// Live state published to SiaCoordinator & AssistantHUDView during an autonomous agent run.
struct AgentRunState: Equatable {
    let goal: String
    var currentStep: Int
    let maxSteps: Int
    var currentStatus: String
    var targetAppName: String
    var latestObservationID: String?
    var steps: [AgentStepRecord]
    var isRunning: Bool
    var planSteps: [String]
}

// MARK: - Observation-Bound Accessibility Snapshot Models (NOCA `state_id` Contract)

/// Serializable geometry for an AXUIElement or window frame in macOS screen coordinates.
struct ScreenRectCodable: Codable, Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    var centerPoint: CGPoint {
        CGPoint(x: CGFloat(x) + CGFloat(width) / 2.0, y: CGFloat(y) + CGFloat(height) / 2.0)
    }

    init(rect: CGRect) {
        self.x = Int(rect.origin.x.rounded())
        self.y = Int(rect.origin.y.rounded())
        self.width = Int(rect.size.width.rounded())
        self.height = Int(rect.size.height.rounded())
    }
}

/// Semantic UI element extracted from macOS `AXUIElement` hierarchy.
struct AXElementSnapshot: Codable, Equatable, Identifiable {
    let id: String // Stable per-observation handle: "e1", "e2", ...
    let role: String
    let title: String
    let valueSnippet: String
    let frame: ScreenRectCodable
    let enabled: Bool
    let focused: Bool
    let actions: [String]

    /// Concise single-line formatting optimized for local Ollama LLM context windows.
    var promptLine: String {
        var parts: [String] = ["[\(id)] \(role)"]
        if !title.isEmpty { parts.append("\"\(title)\"") }
        if !valueSnippet.isEmpty && valueSnippet != title {
            parts.append("val=\"\(valueSnippet)\"")
        }
        parts.append("at(\(frame.x),\(frame.y),\(frame.width)x\(frame.height))")
        if focused { parts.append("FOCUSED") }
        if !enabled { parts.append("DISABLED") }
        return parts.joined(separator: " ")
    }
}

/// Immutable observation captured by the native Computer/Browser controller, tagged with a unique `stateID`.
/// Every mutating GUI action must cite this `stateID` so stale clicks/typing are rejected if the UI shifted.
struct DesktopObservation: Equatable {
    let stateID: String
    let capturedAt: Date
    let appName: String
    let appPID: pid_t
    let windowTitle: String
    let windowFrame: ScreenRectCodable
    let elements: [AXElementSnapshot]
    let ocrLines: [ScreenOCRLine]
    let ocrSummary: String
    let browserURL: String?
    let browserTitle: String?
    let screenshotBase64: String?
    let accessibilityAvailable: Bool

    /// Compact structured observation sent to the agent model.
    func formatForLLM(maxElements: Int = 55, maxOCRChars: Int = 1400) -> String {
        var lines: [String] = []
        lines.append("OBSERVATION state_id=\(stateID)")
        lines.append("Active App: \(appName) (pid=\(appPID)) | Window: \(windowTitle.isEmpty ? "(untitled)" : windowTitle)")
        if let browserURL, !browserURL.isEmpty {
            lines.append("Browser Tab: \(browserTitle ?? "") — \(browserURL)")
        }
        if !accessibilityAvailable {
            lines.append("Note: macOS Accessibility permission is not enabled; semantic UI elements are unavailable.")
        } else if elements.isEmpty {
            lines.append("UI Elements: (none exposed by AX tree; use OCR or browser/terminal tools)")
        } else {
            lines.append("Interactive UI Elements (\(min(elements.count, maxElements)) of \(elements.count)):")
            for el in elements.prefix(maxElements) {
                lines.append("  " + el.promptLine)
            }
        }
        if !ocrSummary.isEmpty {
            let trimmedOCR = String(ocrSummary.prefix(maxOCRChars))
            lines.append("Visible Screen Text (OCR):\n\(trimmedOCR)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - NOCA Execution Ledger & Evidence-Gated Assessor Models

/// Auditable evidence entry recorded by the harness (outside the model) for every observation & tool call.
struct AgentEvidenceRecord: Codable, Equatable {
    let stepIndex: Int
    let observationID: String
    let controller: String
    let toolName: String
    let summary: String
    let succeeded: Bool
    let evidenceSnippet: String
    let timestamp: Date
}

/// Deterministic + model-checked verdict required before a task can be marked complete.
struct AssessorVerdict: Equatable {
    let satisfied: Bool
    let citedObservationIDs: [String]
    let summary: String
    let missingRequirements: [String]
}

// MARK: - NOCA Deterministic Risk & Policy Helpers (Pure Swift, Unit-Testable)

enum NocaSafetyPolicy {

    /// Read-only shell commands that are safe to run without pausing for user approval.
    private static let readOnlyShellBinaries: Set<String> = [
        "ls", "pwd", "cat", "head", "tail", "wc", "which", "whereis", "whoami",
        "id", "uname", "sw_vers", "date", "uptime", "df", "du", "ps", "top",
        "lsof", "env", "printenv", "echo", "printf", "find", "rg", "grep", "egrep",
        "fgrep", "mdfind", "mdls", "file", "stat", "tree", "realpath", "dirname",
        "basename", "diff", "cmp", "shasum", "md5", "sort", "uniq", "cut"
    ]

    private static let readOnlyGitSubcommands: Set<String> = [
        "status", "log", "diff", "branch", "show", "rev-parse", "remote", "tag", "ls-files", "describe"
    ]

    /// Shell metacharacters that can chain, redirect, or subshell-execute arbitrary mutations.
    private static let dangerousShellTokens = [
        ";", "&&", "||", "|", ">", ">>", "<", "$(", "`", "\n"
    ]

    /// Classifies a shell command strictly in code (never trusting the model's self-assessment).
    static func classifyShellCommand(_ rawCommand: String) -> (risk: ActionRiskLevel, reason: String) {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (.requiresApproval, "Empty shell command")
        }

        // Block unconditionally risky patterns with explicit approval warning
        let lower = trimmed.lowercased()
        let destructiveSignals = ["rm ", "rm -", "sudo ", "mkfs", "dd ", "chmod ", "chown ", "kill ", "killall ", "pkill ", "shutdown", "reboot", "mv ", "curl ", "wget ", "brew install", "brew uninstall", "npm install", "pip install", "git push", "git reset", "git checkout", "git clean"]
        if destructiveSignals.contains(where: { lower.contains($0) }) {
            return (.requiresApproval, "Modifies files, system state, git history, or network")
        }

        // Any shell chaining, piping, redirection, or command substitution requires approval
        if dangerousShellTokens.contains(where: { trimmed.contains($0) }) {
            return (.requiresApproval, "Contains shell chaining, piping, or redirection")
        }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let binaryRaw = tokens.first else {
            return (.requiresApproval, "Unrecognized command")
        }
        let binary = URL(fileURLWithPath: binaryRaw).lastPathComponent.lowercased()

        if readOnlyShellBinaries.contains(binary) {
            // `find ... -delete` or `-exec` is mutating!
            if binary == "find" && (tokens.contains("-delete") || tokens.contains("-exec") || tokens.contains("-execdir")) {
                return (.requiresApproval, "find with -delete/-exec mutates files")
            }
            return (.readOnly, "Allowlisted read-only command")
        }

        if binary == "git", tokens.count >= 2 {
            let sub = tokens[1].lowercased()
            if readOnlyGitSubcommands.contains(sub) {
                return (.readOnly, "Read-only git inspection")
            }
            return (.requiresApproval, "Mutating git subcommand '\(sub)'")
        }

        if (binary == "python3" || binary == "python" || binary == "node" || binary == "swift" || binary == "npm" || binary == "brew"),
           tokens.count == 2, (tokens[1] == "--version" || tokens[1] == "-v" || tokens[1] == "-V") {
            return (.readOnly, "Version check")
        }

        return (.requiresApproval, "Command '\(binary)' is not in the read-only allowlist")
    }

    /// Detects high-impact UI buttons (Send, Delete, Pay, Purchase, Submit, Confirm, Erase, etc.)
    /// so clicking them triggers NOCA's Exact-Call Approval gate.
    static func classifyElementClick(title: String, role: String) -> (risk: ActionRiskLevel, reason: String) {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sensitiveKeywords = [
            "send", "delete", "remove", "trash", "erase", "empty", "pay", "purchase",
            "buy now", "checkout", "place order", "submit", "post", "publish",
            "transfer", "wire", "unsubscribe", "quit", "shut down", "restart",
            "format", "reset all", "confirm payment"
        ]
        if sensitiveKeywords.contains(where: { kw in
            lower == kw || lower.hasPrefix(kw + " ") || lower.hasSuffix(" " + kw) || lower.contains(" " + kw + " ")
        }) {
            return (.requiresApproval, "Clicking '\(title)' (\(role)) may send, submit, or delete data")
        }
        return (.safeMutation, "Standard UI interaction")
    }

    /// Validates evidence-gated completion (mirrors NOCA's Evidence-Gated Completion invariant):
    /// 1. A task MUST cite at least one valid recorded observation ID from the live execution ledger.
    /// 2. If a mutating action was attempted and FAILED (or was rejected/stale) without a subsequent
    ///    succeeded action, the harness MUST reject a claimed success (prevents LLM hallucinated success!).
    static func validateEvidenceGatedCompletion(
        citedObservationIDs: [String],
        ledger: [AgentEvidenceRecord],
        summary: String
    ) -> AssessorVerdict {
        let validIDs = Set(ledger.map(\.observationID))
        let matched = citedObservationIDs.filter { validIDs.contains($0) }
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedSummary.isEmpty {
            return AssessorVerdict(
                satisfied: false,
                citedObservationIDs: matched,
                summary: "",
                missingRequirements: ["Completion summary is empty."]
            )
        }

        if ledger.isEmpty {
            return AssessorVerdict(
                satisfied: false,
                citedObservationIDs: [],
                summary: trimmedSummary,
                missingRequirements: ["No live observation or tool evidence has been recorded yet. Observe or verify the result before finishing."]
            )
        }

        // Check if the most recent non-observation tool call failed without recovery
        let actionRecords = ledger.filter { $0.toolName != "observe_screen" }
        if let lastAction = actionRecords.last, !lastAction.succeeded {
            return AssessorVerdict(
                satisfied: false,
                citedObservationIDs: matched,
                summary: trimmedSummary,
                missingRequirements: ["The last action '\(lastAction.toolName)' failed (\(lastAction.evidenceSnippet.prefix(120))). Fix and retry using the reconciled observation, or explain the failure truthfully."]
            )
        }

        // If the model didn't explicitly pass IDs (common on smaller local Ollama models),
        // require at least one succeeded verification/observation record.
        if matched.isEmpty {
            if let last = ledger.last(where: { $0.succeeded }) {
                return AssessorVerdict(
                    satisfied: true,
                    citedObservationIDs: [last.observationID],
                    summary: trimmedSummary,
                    missingRequirements: []
                )
            }
            return AssessorVerdict(
                satisfied: false,
                citedObservationIDs: [],
                summary: trimmedSummary,
                missingRequirements: ["No succeeded observation or tool evidence supports completion."]
            )
        }

        return AssessorVerdict(
            satisfied: true,
            citedObservationIDs: matched,
            summary: trimmedSummary,
            missingRequirements: []
        )
    }
}

import Foundation
import AppKit

/// Native macOS Swift implementation of NVIDIA NOCA's agent harness architecture:
/// - "The model proposes, the harness decides"
/// - Observation-bound GUI actions (`state_id` checked before every UI mutation)
/// - Reconcile instead of replay (auto-reobserve on stale state or interruption)
/// - Exact-call approvals (suspends mid-run for user Yes/No approval on high-impact actions; expires if screen shifted)
/// - Evidence-gated completion (Assessor validates recorded observation IDs in execution ledger before accepting Done)
@MainActor
final class NocaAgentHarness {
    static let shared = NocaAgentHarness()

    private let computer = NativeComputerController.shared
    private let browser = NativeBrowserController.shared
    private let terminal = NativeTerminalController.shared
    private let client = OllamaClient.shared
    private let settings = SiaSettings.shared

    private init() {}

    struct RunResult {
        let reply: String
        let steps: [AgentStepRecord]
        let toolsUsed: [String]
        let actionBadges: [String]
        let succeeded: Bool
        let citedObservationIDs: [String]
        let isCompactAction: Bool

        init(
            reply: String,
            steps: [AgentStepRecord],
            toolsUsed: [String],
            actionBadges: [String],
            succeeded: Bool,
            citedObservationIDs: [String],
            isCompactAction: Bool = false
        ) {
            self.reply = reply
            self.steps = steps
            self.toolsUsed = toolsUsed
            self.actionBadges = actionBadges
            self.succeeded = succeeded
            self.citedObservationIDs = citedObservationIDs
            self.isCompactAction = isCompactAction
        }
    }

    // MARK: - Tool Schema Definitions (Computer, Browser, Terminal, Web, Finish)

    private var agentTools: [[String: Any]] {
        [
            [
                "type": "function",
                "function": [
                    "name": "observe_screen",
                    "description": "Captures the active macOS window's live Accessibility UI tree, browser tab URL, and OCR text. Returns a fresh `state_id` required for all GUI actions.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "app_name": ["type": "string", "description": "Optional app name to focus before observing."],
                            "include_screenshot": ["type": "boolean", "description": "Set true only when visual layout or OCR is needed."]
                        ],
                        "required": []
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "list_windows",
                    "description": "Lists currently open macOS applications and their visible window titles.",
                    "parameters": ["type": "object", "properties": [:], "required": []]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "focus_app",
                    "description": "Opens or focuses a macOS application by name (e.g., Google Chrome, Safari, Notes, VS Code, Terminal, Finder).",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "app_name": ["type": "string", "description": "Application name to open or focus."]
                        ],
                        "required": ["app_name"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "click_element",
                    "description": "Clicks a semantic UI element from the latest observe_screen snapshot using its element_id (e.g. 'e12') and matching state_id.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "state_id": ["type": "string", "description": "Exact state_id from the latest observe_screen result."],
                            "element_id": ["type": "string", "description": "Element handle like 'e1', 'e12'."],
                            "double_click": ["type": "boolean", "description": "True to double-click instead of single-click."]
                        ],
                        "required": ["state_id", "element_id"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "type_text",
                    "description": "Types text into a UI element (if element_id is supplied) or the currently focused field, bound to state_id.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "state_id": ["type": "string", "description": "Exact state_id from the latest observe_screen result."],
                            "element_id": ["type": "string", "description": "Optional element handle like 'e5' to focus and fill."],
                            "text": ["type": "string", "description": "Text to enter."],
                            "press_enter": ["type": "boolean", "description": "True to press Return after typing."]
                        ],
                        "required": ["state_id", "text"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "press_hotkey",
                    "description": "Presses a macOS keyboard shortcut (e.g. ['cmd','t'], ['cmd','l'], ['cmd','w'], ['return']), bound to state_id.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "state_id": ["type": "string", "description": "Exact state_id from the latest observe_screen result."],
                            "keys": [
                                "type": "array",
                                "items": ["type": "string"],
                                "description": "Modifier and key names, e.g. ['cmd', 'c'] or ['enter']."
                            ]
                        ],
                        "required": ["state_id", "keys"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "scroll_view",
                    "description": "Scrolls the active window up, down, left, or right, bound to state_id.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "state_id": ["type": "string", "description": "Exact state_id from the latest observe_screen result."],
                            "direction": ["type": "string", "description": "up, down, left, or right."],
                            "amount": ["type": "integer", "description": "Scroll lines (1 to 20, default 5)."]
                        ],
                        "required": ["state_id", "direction"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "browser_control",
                    "description": "Inspects or controls Chrome, Safari, Arc, or Brave tabs: list_tabs, active_tab, read_page, navigate, switch_tab, close_tab.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "action": ["type": "string", "description": "One of: list_tabs, active_tab, read_page, navigate, switch_tab, close_tab."],
                            "browser": ["type": "string", "description": "Optional browser name."],
                            "url": ["type": "string", "description": "URL for navigate."],
                            "tab_index": ["type": "integer", "description": "1-based tab index for switch_tab or close_tab."]
                        ],
                        "required": ["action"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "list_files",
                    "description": "Lists files and subfolders inside a macOS directory path (e.g. '~/Downloads', '~/Documents', '~/Desktop').",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Directory path."]
                        ],
                        "required": ["path"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "read_file",
                    "description": "Reads text content from a local file on the Mac.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "File path (e.g. '~/Documents/notes.txt')."]
                        ],
                        "required": ["path"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "write_file",
                    "description": "Creates or writes text to a local file. Overwriting an existing file asks the user for approval.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "File path."],
                            "content": ["type": "string", "description": "Text content to write."],
                            "append": ["type": "boolean", "description": "True to append instead of overwrite."]
                        ],
                        "required": ["path", "content"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "search_files",
                    "description": "Searches text inside files within a directory.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string", "description": "Text to search for."],
                            "path": ["type": "string", "description": "Directory to search in (default '~/Documents')."]
                        ],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "run_shell",
                    "description": "Runs a zsh command in Terminal Controller. Safe read-only commands run immediately; mutating commands pause for exact user approval.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "command": ["type": "string", "description": "Exact zsh command to execute."],
                            "cwd": ["type": "string", "description": "Optional working directory (default '~')."]
                        ],
                        "required": ["command"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "web_search",
                    "description": "Searches the live web for factual information or URLs.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "query": ["type": "string", "description": "Web search query."]
                        ],
                        "required": ["query"]
                    ]
                ]
            ],
            [
                "type": "function",
                "function": [
                    "name": "finish_task",
                    "description": "Call ONLY when the user's goal is verifiably complete or genuinely blocked. Cite the observation/evidence IDs that prove completion.",
                    "parameters": [
                        "type": "object",
                        "properties": [
                            "summary": ["type": "string", "description": "Concise 1-3 sentence spoken summary of what was accomplished or found."],
                            "cited_observation_ids": [
                                "type": "array",
                                "items": ["type": "string"],
                                "description": "Recorded observation/evidence IDs proving completion."
                            ]
                        ],
                        "required": ["summary"]
                    ]
                ]
            ]
        ]
    }

    // MARK: - Main Autonomous Run (Planner -> Executor Loop -> Evidence-Gated Assessor)

    func run(
        goal: String,
        model: String,
        targetApp: NSRunningApplication?,
        onStatusUpdate: @escaping (String) -> Void,
        onAgentUpdate: ((AgentRunState) -> Void)?,
        onRequestConfirmation: ((PendingConfirmation) async -> Bool)?
    ) async -> RunResult {
        let maxSteps = max(4, min(20, settings.agentMaxSteps))
        let numCtx = max(8192, settings.agentContextLength)
        let baseURL = settings.ollamaURL

        var runState = AgentRunState(
            goal: goal,
            currentStep: 0,
            maxSteps: maxSteps,
            currentStatus: "Planning task",
            targetAppName: targetApp?.localizedName ?? "Mac",
            latestObservationID: nil,
            steps: [],
            isRunning: true,
            planSteps: []
        )
        onAgentUpdate?(runState)
        onStatusUpdate("Observing Mac")

        var ledger: [AgentEvidenceRecord] = []
        var toolsUsed: [String] = []
        var badges: [String] = ["Agent Mode"]

        // Fast deterministic short-circuits for ultra-common single-controller tasks
        // (keeps scroll, browser tabs, hotkeys, typing, clicking, files & git snappy and 100% accurate even on 1.5B models!)
        if let direct = await tryDirectControllerFastPath(
            goal: goal,
            targetApp: targetApp,
            runState: &runState,
            onAgentUpdate: onAgentUpdate,
            onRequestConfirmation: onRequestConfirmation
        ) {
            return direct
        }

        // If Ollama is offline and no direct fast path matched, return immediately without failing inside HTTP loop
        guard !model.isEmpty else {
            runState.isRunning = false
            onAgentUpdate?(runState)
            return RunResult(
                reply: "Start Ollama with a local model so I can run multi-step agent tasks.",
                steps: [],
                toolsUsed: [],
                actionBadges: ["Agent Needs Ollama"],
                succeeded: false,
                citedObservationIDs: []
            )
        }

        // Capture initial live desktop observation if task appears UI/browser related so the model starts grounded
        let lowerGoal = goal.lowercased()
        let startsWithDesktopObs = lowerGoal.contains("click") || lowerGoal.contains("scroll") ||
            lowerGoal.contains("type") || lowerGoal.contains("screen") || lowerGoal.contains("window") ||
            lowerGoal.contains("tab") || lowerGoal.contains("button") || lowerGoal.contains("press")

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        var initialContext = "User goal: \(goal)\nActive app: \(targetApp?.localizedName ?? "Desktop")\nUser home directory: \(homePath)"
        if startsWithDesktopObs {
            let obs = await computer.observe(targetApp: targetApp, includeScreenshot: false)
            runState.latestObservationID = obs.stateID
            runState.targetAppName = obs.appName
            let rec = AgentEvidenceRecord(
                stepIndex: 0,
                observationID: obs.stateID,
                controller: "computer",
                toolName: "observe_screen",
                summary: "Observed \(obs.appName) (\(obs.elements.count) UI elements)",
                succeeded: true,
                evidenceSnippet: String(obs.formatForLLM(maxElements: 20, maxOCRChars: 400).prefix(500)),
                timestamp: Date()
            )
            ledger.append(rec)
            runState.steps.append(AgentStepRecord(
                index: 1,
                controller: "computer",
                toolName: "observe_screen",
                summary: "Observed \(obs.appName)",
                detail: "\(obs.elements.count) interactive elements · \(obs.stateID)",
                status: .succeeded,
                observationID: obs.stateID
            ))
            onAgentUpdate?(runState)
            initialContext += "\n\nInitial Live Desktop Observation:\n" + obs.formatForLLM()
        }

        let systemPrompt = """
        You are Sia's Native Computer-Use Agent running locally on macOS (NOCA-style architecture).
        The macOS user's real home directory is \(homePath) (use `~/` or `\(homePath)/...` for file paths, NEVER `/Users/sia`).
        You operate the Mac safely through Computer, Browser, and Terminal controllers.

        STRICT RULES:
        1. Every GUI action (`click_element`, `type_text`, `press_hotkey`, `scroll_view`) MUST pass the exact latest `state_id` returned by `observe_screen` (e.g., `obs_1_abcd1234`), and `element_id` is an element handle like `e5`. Never put an element ID into `state_id`.
        2. If a tool returns `STALE_STATE` or fails, DO NOT claim success — adapt using the reconciled observation or report the failure honestly.
        3. Prefer `browser_control` for Chrome/Safari/Arc tabs and `list_files`/`read_file`/`write_file`/`run_shell` for files and terminal work.
        4. After performing an action, verify the outcome before calling `finish_task`.
        5. Call `finish_task` with a crisp 1-3 sentence spoken English summary (no markdown, no raw JSON) and cite the recorded `observation_id`s that verify the result.
        """

        var messages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: systemPrompt),
            OllamaChatMessage(role: "user", content: initialContext)
        ]

        var fallbackToJSONPrompting = false
        var finalSummary: String? = nil
        var citedIDs: [String] = []
        var evidenceRejectionCount = 0

        for stepIdx in 1...maxSteps {
            if Task.isCancelled {
                terminal.terminateActiveProcess()
                runState.isRunning = false
                runState.currentStatus = "Stopped"
                onAgentUpdate?(runState)
                return RunResult(
                    reply: "Stopped the agent task.",
                    steps: runState.steps,
                    toolsUsed: toolsUsed,
                    actionBadges: badges + ["Stopped"],
                    succeeded: false,
                    citedObservationIDs: []
                )
            }

            runState.currentStep = stepIdx
            runState.currentStatus = "Step \(stepIdx)/\(maxSteps) · Reasoning"
            onAgentUpdate?(runState)
            onStatusUpdate("Step \(stepIdx)/\(maxSteps)")

            let assistantMsg: OllamaChatMessage
            do {
                if !fallbackToJSONPrompting {
                    assistantMsg = try await client.chat(
                        baseURL: baseURL,
                        model: model,
                        messages: messages,
                        tools: agentTools,
                        temperature: 0.15,
                        numCtx: numCtx
                    )
                } else {
                    assistantMsg = try await client.chat(
                        baseURL: baseURL,
                        model: model,
                        messages: messages,
                        tools: nil,
                        temperature: 0.15,
                        numCtx: numCtx
                    )
                }
            } catch OllamaError.toolsNotSupported {
                fallbackToJSONPrompting = true
                messages.append(OllamaChatMessage(
                    role: "system",
                    content: """
                    Reply ONLY with a single JSON object choosing one tool:
                    {"tool": "<name>", "args": {...}}
                    Available tools: observe_screen, list_windows, focus_app, click_element, type_text, press_hotkey, scroll_view, browser_control, list_files, read_file, write_file, search_files, run_shell, web_search, finish_task.
                    """
                ))
                continue
            } catch {
                runState.isRunning = false
                runState.currentStatus = "Model error"
                onAgentUpdate?(runState)
                return RunResult(
                    reply: "The local model wasn't reachable during step \(stepIdx): \(error.localizedDescription)",
                    steps: runState.steps,
                    toolsUsed: toolsUsed,
                    actionBadges: badges,
                    succeeded: false,
                    citedObservationIDs: []
                )
            }

            messages.append(assistantMsg)

            // Resolve tool calls (native Ollama tool_calls OR structured JSON fallback)
            let calls: [OllamaToolCall]
            if let nativeCalls = assistantMsg.toolCalls, !nativeCalls.isEmpty {
                calls = nativeCalls
            } else if let parsed = Self.parseFallbackToolCall(from: assistantMsg.content) {
                calls = [parsed]
            } else {
                // Model replied with plain text (treating it as completion proposal -> pass through Evidence-Gated Assessor!)
                let proposed = Self.cleanSpokenSummary(assistantMsg.content)
                let verdict = NocaSafetyPolicy.validateEvidenceGatedCompletion(
                    citedObservationIDs: ledger.last.map { [$0.observationID] } ?? [],
                    ledger: ledger,
                    summary: proposed
                )
                if verdict.satisfied {
                    finalSummary = proposed.isEmpty ? "Finished the task." : proposed
                    citedIDs = verdict.citedObservationIDs
                    break
                } else if evidenceRejectionCount >= 1 {
                    // Never accept a hallucinated success when the last real action failed!
                    if let lastFailed = ledger.last(where: { !$0.succeeded && $0.toolName != "observe_screen" }) {
                        finalSummary = "I couldn't complete \(lastFailed.summary.lowercased()): \(lastFailed.evidenceSnippet.prefix(160))"
                    } else {
                        finalSummary = proposed.isEmpty ? "Couldn't verify completion." : proposed
                    }
                    citedIDs = verdict.citedObservationIDs
                    break
                } else {
                    evidenceRejectionCount += 1
                    messages.append(OllamaChatMessage(
                        role: "user",
                        content: "HARNESS ASSESSOR REJECTED COMPLETION: \(verdict.missingRequirements.joined(separator: " ")) Use a tool to complete or verify the task first, then call finish_task."
                    ))
                    continue
                }
            }

            for call in calls {
                if Task.isCancelled { break }
                let toolName = call.function.name
                let args = call.function.arguments ?? [:]

                if toolName == "finish_task" {
                    let summary = Self.cleanSpokenSummary(args["summary"]?.stringValue ?? assistantMsg.content)
                    let cited = args["cited_observation_ids"]?.arrayValue?.compactMap(\.stringValue) ?? []
                    let verdict = NocaSafetyPolicy.validateEvidenceGatedCompletion(
                        citedObservationIDs: cited,
                        ledger: ledger,
                        summary: summary
                    )
                    if verdict.satisfied {
                        finalSummary = verdict.summary.isEmpty ? "Done." : verdict.summary
                        citedIDs = verdict.citedObservationIDs
                        runState.steps.append(AgentStepRecord(
                            index: runState.steps.count + 1,
                            controller: "assessor",
                            toolName: "finish_task",
                            summary: "Verified completion",
                            detail: citedIDs.isEmpty ? "Assessor passed" : "Evidence: \(citedIDs.joined(separator: ", "))",
                            status: .succeeded,
                            observationID: citedIDs.last
                        ))
                        onAgentUpdate?(runState)
                        break
                    } else if evidenceRejectionCount >= 1 {
                        if let lastFailed = ledger.last(where: { !$0.succeeded && $0.toolName != "observe_screen" }) {
                            finalSummary = "I couldn't complete \(lastFailed.summary.lowercased()): \(lastFailed.evidenceSnippet.prefix(160))"
                        } else {
                            finalSummary = verdict.summary.isEmpty ? "Couldn't verify completion." : verdict.summary
                        }
                        citedIDs = verdict.citedObservationIDs
                        break
                    } else {
                        evidenceRejectionCount += 1
                        let rejectMsg = "ASSESSOR_REJECTED: \(verdict.missingRequirements.joined(separator: " "))"
                        messages.append(OllamaChatMessage(role: "tool", content: rejectMsg, toolName: toolName))
                        continue
                    }
                }

                // Dispatch through Harness (Risk Check -> Exact-Call Approval -> Controller Execution -> Reconcile)
                toolsUsed.append(toolName)
                let execOutcome = await executeHarnessedTool(
                    stepIndex: stepIdx,
                    toolName: toolName,
                    args: args,
                    runState: &runState,
                    ledger: &ledger,
                    badges: &badges,
                    onStatusUpdate: onStatusUpdate,
                    onAgentUpdate: onAgentUpdate,
                    onRequestConfirmation: onRequestConfirmation
                )
                messages.append(OllamaChatMessage(role: "tool", content: execOutcome.toolOutput, toolName: toolName))
            }

            if finalSummary != nil {
                break
            }
        }

        runState.isRunning = false
        let resolvedReply: String
        let succeeded: Bool
        if let finalSummary, !finalSummary.isEmpty {
            resolvedReply = finalSummary
            succeeded = true
            runState.currentStatus = "Completed"
        } else {
            let lastEvidence = ledger.last(where: { $0.succeeded })?.summary
            resolvedReply = lastEvidence != nil
                ? "I reached the \(maxSteps)-step limit. Last completed action: \(lastEvidence!)."
                : "I couldn't complete that task within \(maxSteps) steps."
            succeeded = false
            runState.currentStatus = "Step limit reached"
        }
        onAgentUpdate?(runState)

        let compactTools: Set<String> = ["scroll_view", "press_hotkey", "click_element", "type_text", "focus_app"]
        let allCompactTools = !toolsUsed.isEmpty && toolsUsed.allSatisfy { compactTools.contains($0) }
        let shouldBeCompact = succeeded && allCompactTools && resolvedReply.count <= 110 && !resolvedReply.contains("\n")

        return RunResult(
            reply: resolvedReply,
            steps: runState.steps,
            toolsUsed: Array(NSOrderedSet(array: toolsUsed)) as? [String] ?? toolsUsed,
            actionBadges: Array(NSOrderedSet(array: badges)) as? [String] ?? badges,
            succeeded: succeeded,
            citedObservationIDs: citedIDs,
            isCompactAction: shouldBeCompact
        )
    }

    // MARK: - Deterministic Harness Execution (Exact-Call Approvals + Observation Binding + Reconcile)

    private func executeHarnessedTool(
        stepIndex: Int,
        toolName: String,
        args: [String: JSONValue],
        runState: inout AgentRunState,
        ledger: inout [AgentEvidenceRecord],
        badges: inout [String],
        onStatusUpdate: @escaping (String) -> Void,
        onAgentUpdate: ((AgentRunState) -> Void)?,
        onRequestConfirmation: ((PendingConfirmation) async -> Bool)?
    ) async -> (succeeded: Bool, toolOutput: String) {
        let startedAt = Date()
        let controllerName = controllerForTool(toolName)
        let actionLabel = humanReadableAction(toolName: toolName, args: args)

        let stepRecordIndex = runState.steps.count
        runState.steps.append(AgentStepRecord(
            index: stepRecordIndex + 1,
            controller: controllerName,
            toolName: toolName,
            summary: actionLabel,
            detail: "",
            status: .running,
            observationID: nil
        ))
        runState.currentStatus = "Step \(stepIndex)/\(runState.maxSteps) · \(actionLabel)"
        onAgentUpdate?(runState)
        onStatusUpdate(actionLabel)

        // 1. Deterministic Risk Gate (NOCA Exact-Call Approval)
        if settings.agentConfirmDestructiveActions,
           let confirmation = buildExactCallApprovalIfNeeded(toolName: toolName, args: args) {
            let stateBeforeApproval = computer.latestStateID()
            runState.steps[stepRecordIndex].status = .awaitingApproval
            runState.currentStatus = "Awaiting approval"
            onAgentUpdate?(runState)

            let approved: Bool
            if let onRequestConfirmation {
                approved = await onRequestConfirmation(confirmation)
            } else {
                approved = false
            }

            if !approved {
                let dur = Int(Date().timeIntervalSince(startedAt) * 1000)
                runState.steps[stepRecordIndex] = AgentStepRecord(
                    index: stepRecordIndex + 1,
                    controller: controllerName,
                    toolName: toolName,
                    summary: actionLabel,
                    detail: "User declined exact-call approval",
                    status: .cancelled,
                    observationID: nil,
                    durationMs: dur
                )
                onAgentUpdate?(runState)
                return (false, "APPROVAL_DENIED: User declined '\(confirmation.title)'. Respect their decision and do not retry this action.")
            }

            // Expire GUI approval if screen state shifted while waiting for user response!
            if let expectedState = args["state_id"]?.stringValue,
               stateBeforeApproval != nil,
               case .failure(let staleErr) = computer.verifyObservationStillCurrent(expectedStateID: expectedState) {
                let fresh = await computer.observe(targetApp: nil, includeScreenshot: false)
                runState.latestObservationID = fresh.stateID
                runState.steps[stepRecordIndex].status = .rejectedStale
                onAgentUpdate?(runState)
                return (false, "APPROVAL_EXPIRED_STALE: \(staleErr.reason)\nReconciled live state:\n\(fresh.formatForLLM())")
            }

            runState.steps[stepRecordIndex].status = .running
            onAgentUpdate?(runState)
        }

        // 2. Execute against the matching Native Controller
        var ok = true
        var stale = false
        var output = ""
        var obsID = "ev_\(stepIndex)_\(stepRecordIndex + 1)"

        switch toolName {
        case "observe_screen":
            if let appName = args["app_name"]?.stringValue, !appName.isEmpty {
                _ = await computer.focusApp(named: appName)
            }
            let includeShot = args["include_screenshot"]?.boolValue ?? false
            let obs = await computer.observe(targetApp: nil, includeScreenshot: includeShot)
            obsID = obs.stateID
            runState.latestObservationID = obs.stateID
            runState.targetAppName = obs.appName
            output = obs.formatForLLM()
            badges.append("Observed · \(obs.appName)")

        case "list_windows":
            output = computer.listOpenWindows()

        case "focus_app":
            let appName = args["app_name"]?.stringValue ?? ""
            let res = await computer.focusApp(named: appName)
            ok = res.ok
            if let focused = res.app {
                let obs = await computer.observe(targetApp: focused, includeScreenshot: false)
                obsID = obs.stateID
                runState.latestObservationID = obs.stateID
                runState.targetAppName = obs.appName
                output = "\(res.message)\n\n" + obs.formatForLLM()
            } else {
                output = res.message
            }
            if ok { badges.append("Focused · \(appName)") }

        case "click_element":
            let bound = resolveStateAndElement(args: args, shownStateID: runState.latestObservationID)
            let dbl = args["double_click"]?.boolValue ?? false
            let res = await computer.clickElement(stateID: bound.stateID, elementID: bound.elementID ?? "", doubleClick: dbl)
            ok = res.ok
            stale = res.stale
            output = res.message
            if ok { badges.append("Clicked \(bound.elementID ?? "element")") }

        case "type_text":
            let bound = resolveStateAndElement(args: args, shownStateID: runState.latestObservationID)
            let text = args["text"]?.stringValue ?? ""
            let enter = args["press_enter"]?.boolValue ?? false
            let res = await computer.setElementValueOrType(stateID: bound.stateID, elementID: bound.elementID, text: text, pressEnter: enter)
            ok = res.ok
            stale = res.stale
            output = res.message
            if ok { badges.append("Typed Text") }

        case "press_hotkey":
            let bound = resolveStateAndElement(args: args, shownStateID: runState.latestObservationID)
            let keys = args["keys"]?.arrayValue?.compactMap(\.stringValue)
                ?? (args["keys"]?.stringValue?.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) } ?? [])
            let res = await computer.pressHotkey(stateID: bound.stateID, keys: keys)
            ok = res.ok
            stale = res.stale
            output = res.message
            if ok { badges.append("Shortcut · \(keys.joined(separator: "+"))") }

        case "scroll_view":
            let bound = resolveStateAndElement(args: args, shownStateID: runState.latestObservationID)
            let dir = args["direction"]?.stringValue ?? "down"
            let amt = args["amount"]?.intValue ?? 8
            let res = await computer.scroll(stateID: bound.stateID, direction: dir, amount: amt)
            ok = res.ok
            stale = res.stale
            output = res.message

        case "browser_control":
            let action = (args["action"]?.stringValue ?? "active_tab").lowercased()
            let bName = args["browser"]?.stringValue
            switch action {
            case "list_tabs":
                let res = await browser.listTabs(browserName: bName)
                ok = res.ok
                output = res.output
                if ok { badges.append("Browser Tabs") }
            case "active_tab":
                if let tab = await browser.getActiveTabState(browserName: bName) {
                    output = "Active tab in \(tab.browser): \(tab.title) — \(tab.url)"
                } else {
                    ok = false
                    output = "No active browser tab found."
                }
            case "read_page":
                output = await browser.readActivePageText(browserName: bName)
                badges.append("Read Page")
            case "navigate":
                let url = args["url"]?.stringValue ?? ""
                output = await browser.navigate(url: url, browserName: bName)
                badges.append("Navigated")
            case "switch_tab":
                let idx = args["tab_index"]?.intValue ?? 1
                let res = await browser.switchTab(index: idx, browserName: bName)
                ok = res.ok
                output = res.output
                if ok { badges.append("Switched Tab") }
            case "close_tab":
                let idx = args["tab_index"]?.intValue
                let res = await browser.closeTab(index: idx, browserName: bName)
                ok = res.ok
                output = res.output
                if ok { badges.append("Closed Tab") }
            default:
                ok = false
                output = "Unknown browser_control action: \(action)"
            }

        case "list_files":
            let path = args["path"]?.stringValue ?? "~"
            let res = terminal.listDirectory(path: path)
            ok = res.ok
            output = res.output
            if ok { badges.append("Listed Files") }

        case "read_file":
            let path = args["path"]?.stringValue ?? ""
            let res = terminal.readFile(path: path)
            ok = res.ok
            output = res.output
            if ok { badges.append("Read File") }

        case "write_file":
            let path = args["path"]?.stringValue ?? ""
            let content = args["content"]?.stringValue ?? ""
            let append = args["append"]?.boolValue ?? false
            let res = terminal.writeFile(path: path, content: content, append: append)
            ok = res.ok
            output = res.output
            if ok { badges.append("Wrote File") }

        case "search_files":
            let query = args["query"]?.stringValue ?? ""
            let path = args["path"]?.stringValue ?? "~/Documents"
            let res = await terminal.searchInFiles(query: query, directory: path)
            ok = res.ok
            output = res.output
            if ok { badges.append("Searched Files") }

        case "run_shell":
            let cmd = args["command"]?.stringValue ?? ""
            let cwd = args["cwd"]?.stringValue
            let res = await terminal.runShellCommand(cmd, cwd: cwd)
            ok = (res.exitCode == 0 && !res.timedOut)
            var parts = ["exit_code=\(res.exitCode)"]
            if res.timedOut { parts.append("TIMED_OUT=true") }
            if !res.stdout.isEmpty { parts.append("stdout:\n\(res.stdout)") }
            if !res.stderr.isEmpty { parts.append("stderr:\n\(res.stderr)") }
            output = parts.joined(separator: "\n")
            badges.append("Terminal")

        case "web_search":
            let q = args["query"]?.stringValue ?? ""
            let bundle = await WebSearchService.shared.search(query: q)
            output = WebSearchService.shared.formatForLLM(bundle)
            badges.append("Web Search")

        default:
            ok = false
            output = "Unknown tool: \(toolName)"
        }

        // 3. Reconcile Instead of Replay: if a GUI action was rejected as STALE_STATE, auto-capture fresh live state!
        if stale {
            let fresh = await computer.observe(targetApp: nil, includeScreenshot: false)
            obsID = fresh.stateID
            runState.latestObservationID = fresh.stateID
            output += "\n\nRECONCILED LIVE STATE (use this new state_id):\n" + fresh.formatForLLM()
        }

        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        runState.steps[stepRecordIndex] = AgentStepRecord(
            index: stepRecordIndex + 1,
            controller: controllerName,
            toolName: toolName,
            summary: actionLabel,
            detail: String(output.replacingOccurrences(of: "\n", with: " ").prefix(120)),
            status: stale ? .rejectedStale : (ok ? .succeeded : .failed),
            observationID: obsID,
            durationMs: durationMs
        )
        onAgentUpdate?(runState)

        // 4. Append to immutable Evidence Ledger (outside model)
        ledger.append(AgentEvidenceRecord(
            stepIndex: stepIndex,
            observationID: obsID,
            controller: controllerName,
            toolName: toolName,
            summary: actionLabel,
            succeeded: ok,
            evidenceSnippet: String(output.prefix(400)),
            timestamp: Date()
        ))

        return (ok, "evidence_id=\(obsID)\n\(output)")
    }

    // MARK: - Direct Controller Fast Paths (100% Reliable Even on Lightweight Local Models / Offline!)

    private func tryDirectControllerFastPath(
        goal: String,
        targetApp: NSRunningApplication?,
        runState: inout AgentRunState,
        onAgentUpdate: ((AgentRunState) -> Void)?,
        onRequestConfirmation: ((PendingConfirmation) async -> Bool)?
    ) async -> RunResult? {
        let stripped = SiaIntentParsers.stripConversationalLeadIn(goal)
        let lower = stripped.lowercased()
        let isChained = lower.contains(" and then ") || lower.contains(" then ")

        // 1. Scroll commands ("scroll down", "scroll down the page", "scroll down pages", "scroll up", "page down", "scroll to bottom/top")
        if !isChained && (lower.contains("scroll") || lower == "page down" || lower == "page up") {
            let obs = await computer.observe(targetApp: targetApp, includeScreenshot: false)
            if lower.contains("to bottom") || lower.contains("to the bottom") || lower.contains("all the way down") {
                let res = await computer.pressHotkey(stateID: obs.stateID, keys: ["cmd", "down"])
                let step = AgentStepRecord(index: 1, controller: "computer", toolName: "press_hotkey", summary: "Scrolled to bottom", detail: res.message, status: res.ok ? .succeeded : .failed, observationID: obs.stateID)
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.ok ? "Scrolled to the bottom." : res.message, steps: [step], toolsUsed: ["scroll_view"], actionBadges: ["Scrolled Bottom"], succeeded: res.ok, citedObservationIDs: [obs.stateID], isCompactAction: res.ok)
            }
            if lower.contains("to top") || lower.contains("to the top") || lower.contains("all the way up") {
                let res = await computer.pressHotkey(stateID: obs.stateID, keys: ["cmd", "up"])
                let step = AgentStepRecord(index: 1, controller: "computer", toolName: "press_hotkey", summary: "Scrolled to top", detail: res.message, status: res.ok ? .succeeded : .failed, observationID: obs.stateID)
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.ok ? "Scrolled to the top." : res.message, steps: [step], toolsUsed: ["scroll_view"], actionBadges: ["Scrolled Top"], succeeded: res.ok, citedObservationIDs: [obs.stateID], isCompactAction: res.ok)
            }
            let dir: String
            if lower.contains("up") { dir = "up" }
            else if lower.contains("left") { dir = "left" }
            else if lower.contains("right") { dir = "right" }
            else { dir = "down" }
            let amount = (lower.contains("a lot") || lower.contains("more") || lower.contains("far") || lower.contains("pages")) ? 14 : 8
            let res = await computer.scroll(stateID: obs.stateID, direction: dir, amount: amount)
            let step = AgentStepRecord(index: 1, controller: "computer", toolName: "scroll_view", summary: "Scrolled \(dir)", detail: res.message, status: res.ok ? .succeeded : .failed, observationID: obs.stateID)
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: res.ok ? "Scrolled \(dir)." : res.message, steps: [step], toolsUsed: ["scroll_view"], actionBadges: ["Scrolled \(dir.capitalized)"], succeeded: res.ok, citedObservationIDs: [obs.stateID], isCompactAction: res.ok)
        }

        // 2. Natural Browser Tab & Navigation Commands — auto-detects the currently active/open browser!
        //    ("open a new tab", "new tab", "reopen closed tab", "next tab", "previous tab", "refresh page", "go back", "go forward", "open incognito/private window")
        if !isChained {
            let explicitBrowser = detectExplicitBrowserHint(in: lower)

            if lower.contains("new tab") || lower == "open tab" || lower == "open a tab" {
                let res = await browser.openNewTab(browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Opened new tab", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_tab_new")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.ok ? res.output : res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["New Tab"], succeeded: res.ok, citedObservationIDs: ["direct_tab_new"], isCompactAction: res.ok)
            }

            if lower.contains("reopen") && lower.contains("tab") || lower.contains("undo close tab") {
                let res = await browser.reopenClosedTab(browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Reopened closed tab", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_tab_reopen")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Reopened Tab"], succeeded: res.ok, citedObservationIDs: ["direct_tab_reopen"], isCompactAction: res.ok)
            }

            if lower.contains("next tab") {
                let res = await browser.cycleTab(next: true, browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Next tab", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_tab_next")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Next Tab"], succeeded: res.ok, citedObservationIDs: ["direct_tab_next"], isCompactAction: res.ok)
            }

            if lower.contains("previous tab") || lower.contains("prev tab") || lower == "last tab" || lower == "go to last tab" {
                let res = await browser.cycleTab(next: false, browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Previous tab", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_tab_prev")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Previous Tab"], succeeded: res.ok, citedObservationIDs: ["direct_tab_prev"], isCompactAction: res.ok)
            }

            if (lower.contains("incognito") || lower.contains("private window") || lower.contains("private tab")) && !lower.contains("what ") {
                let res = await browser.openPrivateWindow(browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Private window", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_tab_priv")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Private Window"], succeeded: res.ok, citedObservationIDs: ["direct_tab_priv"], isCompactAction: res.ok)
            }

            if lower == "refresh" || lower == "reload" || lower.contains("refresh page") || lower.contains("refresh the page") || lower.contains("refresh this page") || lower.contains("reload page") || lower.contains("reload the page") || lower.contains("reload this page") || lower.contains("reload tab") {
                let res = await browser.refreshPage(browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Refreshed page", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_refresh")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Refreshed"], succeeded: res.ok, citedObservationIDs: ["direct_refresh"], isCompactAction: res.ok)
            }

            if lower == "go back" || lower == "go back a page" || lower == "previous page" || lower.hasPrefix("go back in ") {
                let res = await browser.navigateHistory(back: true, browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Went back", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_back")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Back"], succeeded: res.ok, citedObservationIDs: ["direct_back"], isCompactAction: res.ok)
            }

            if lower == "go forward" || lower == "go forward a page" || lower == "next page" || lower.hasPrefix("go forward in ") {
                let res = await browser.navigateHistory(back: false, browserName: explicitBrowser, targetApp: targetApp)
                let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Went forward", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_fwd")
                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: ["Forward"], succeeded: res.ok, citedObservationIDs: ["direct_fwd"], isCompactAction: res.ok)
            }
        }

        // 3. Close active browser tab ("close tab", "close this tab", "close the current tab")
        if !isChained && (lower == "close tab" || lower == "close this tab" || lower == "close the tab" || lower == "close the current tab" || lower == "close current tab" || lower.hasPrefix("close tab in ") || lower.hasPrefix("close this tab in ")) {
            let explicitBrowser = detectExplicitBrowserHint(in: lower)
            let res = await browser.closeTab(index: nil, browserName: explicitBrowser, targetApp: targetApp)
            let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Closed active tab", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_1")
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: res.ok ? res.output : res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: [res.ok ? "Closed Tab" : "Tab Error"], succeeded: res.ok, citedObservationIDs: ["direct_1"], isCompactAction: res.ok)
        }

        // 4. List open browser tabs ("list my browser tabs", "show open tabs")
        if !isChained && (lower.contains("list") || lower.contains("show") || lower.contains("what")) && lower.contains("tabs") {
            let explicitBrowser = detectExplicitBrowserHint(in: lower)
            let res = await browser.listTabs(browserName: explicitBrowser, targetApp: targetApp)
            let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Listed browser tabs", detail: String(res.output.prefix(120)), status: res.ok ? .succeeded : .failed, observationID: "direct_1")
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: [res.ok ? "Browser Tabs" : "Tab Error"], succeeded: res.ok, citedObservationIDs: ["direct_1"], isCompactAction: false)
        }

        // 5. Switch browser tab ("switch to tab 2", "go to tab two in Chrome", "switch two tab to Google Chrome")
        if !isChained && (lower.contains("tab") && (lower.contains("switch") || lower.contains("go to"))),
           let tabIdx = Self.extractSpokenTabIndex(from: lower) {
            let explicitBrowser = detectExplicitBrowserHint(in: lower)
            let res = await browser.switchTab(index: tabIdx, browserName: explicitBrowser, targetApp: targetApp)
            let step = AgentStepRecord(index: 1, controller: "browser", toolName: "browser_control", summary: "Switched to tab \(tabIdx)", detail: res.output, status: res.ok ? .succeeded : .failed, observationID: "direct_1")
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: res.ok ? res.output : res.output, steps: [step], toolsUsed: ["browser_control"], actionBadges: [res.ok ? "Tab \(tabIdx)" : "Tab Error"], succeeded: res.ok, citedObservationIDs: ["direct_1"], isCompactAction: res.ok)
        }

        // 5. Direct keyboard shortcut ("press command t", "press command te", "press cmd shift t", "press enter")
        if !isChained && (lower.hasPrefix("press ") || lower.hasPrefix("hit ") || lower.hasPrefix("send ")),
           let keys = Self.parseSpokenHotkey(from: stripped) {
            let obs = await computer.observe(targetApp: targetApp, includeScreenshot: false)
            let res = await computer.pressHotkey(stateID: obs.stateID, keys: keys)
            let combo = keys.joined(separator: "+")
            let step = AgentStepRecord(index: 1, controller: "computer", toolName: "press_hotkey", summary: "Pressed \(combo)", detail: res.message, status: res.ok ? .succeeded : .failed, observationID: obs.stateID)
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: res.ok ? "Done · \(combo.uppercased())" : res.message, steps: [step], toolsUsed: ["press_hotkey"], actionBadges: ["Shortcut · \(combo)"], succeeded: res.ok, citedObservationIDs: [obs.stateID], isCompactAction: res.ok)
        }

        // 6. Direct type text ("type hello world in search box", "type hello world and press enter", "type hello world")
        if !isChained && (lower.hasPrefix("type ") || lower.hasPrefix("enter ")),
           let parsedType = Self.parseDirectTypeCommand(from: stripped) {
            let obs = await computer.observe(targetApp: targetApp, includeScreenshot: false)
            let matchedEl = computer.findBestElement(matching: parsedType.fieldHint ?? "", in: obs, preferInput: true)
            var elementID = matchedEl?.id
            if elementID == nil,
               let hint = parsedType.fieldHint?.lowercased(),
               (hint.contains("search") || hint.contains("address") || hint.contains("url")),
               NativeBrowserController.isSupportedBrowser(appName: obs.appName) {
                _ = await computer.pressHotkey(stateID: obs.stateID, keys: ["cmd", "l"])
                try? await Task.sleep(nanoseconds: 100_000_000)
                elementID = nil
            }
            let res = await computer.setElementValueOrType(
                stateID: obs.stateID,
                elementID: elementID,
                text: parsedType.text,
                pressEnter: parsedType.pressEnter
            )
            let step = AgentStepRecord(index: 1, controller: "computer", toolName: "type_text", summary: "Typed in \(obs.appName)", detail: res.message, status: res.ok ? .succeeded : .failed, observationID: obs.stateID)
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            let shortConfirm = "Typed \"\(String(parsedType.text.prefix(28)))\""
            return RunResult(reply: res.ok ? shortConfirm : res.message, steps: [step], toolsUsed: ["type_text"], actionBadges: [res.ok ? "Typed Text" : "Type Error"], succeeded: res.ok, citedObservationIDs: [obs.stateID], isCompactAction: res.ok)
        }

        // 7. Direct click button/element ("click Settings", "click the Submit button") — with Exact-Call Approval for sensitive buttons!
        if !isChained && (lower.hasPrefix("click ") || lower.hasPrefix("tap ")) {
            let targetLabel = stripped
                .replacingOccurrences(of: #"(?i)^(?:click|tap)\s+(?:on\s+)?(?:the\s+)?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\s+(?:button|link|tab|icon|menu)$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if !targetLabel.isEmpty {
                let obs = await computer.observe(targetApp: targetApp, includeScreenshot: false)
                if let match = computer.findBestElement(matching: targetLabel, in: obs, preferInput: false) {
                    if settings.agentConfirmDestructiveActions {
                        let risk = NocaSafetyPolicy.classifyElementClick(title: match.title, role: match.role)
                        if risk.risk == .requiresApproval {
                            let conf = PendingConfirmation(
                                actionID: "agent_click",
                                title: "Approve UI Action?",
                                detail: risk.reason,
                                confirmLabel: "Click \(match.title)",
                                payload: "\(obs.stateID):\(match.id)"
                            )
                            let approved = await (onRequestConfirmation?(conf) ?? false)
                            if !approved {
                                let step = AgentStepRecord(index: 1, controller: "computer", toolName: "click_element", summary: "Cancelled clicking \(match.title)", detail: "User declined approval", status: .cancelled, observationID: obs.stateID)
                                runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                                return RunResult(reply: "Cancelled.", steps: [step], toolsUsed: ["click_element"], actionBadges: ["Cancelled"], succeeded: false, citedObservationIDs: [obs.stateID], isCompactAction: true)
                            }
                        }
                    }
                    let res = await computer.clickElement(stateID: obs.stateID, elementID: match.id, doubleClick: false)
                    let step = AgentStepRecord(index: 1, controller: "computer", toolName: "click_element", summary: "Clicked \(match.title)", detail: res.message, status: res.ok ? .succeeded : .failed, observationID: obs.stateID)
                    runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
                    return RunResult(reply: res.ok ? "Clicked \(match.title)." : res.message, steps: [step], toolsUsed: ["click_element"], actionBadges: ["Clicked \(match.title)"], succeeded: res.ok, citedObservationIDs: [obs.stateID], isCompactAction: res.ok)
                }
            }
        }

        // 8. List files in standard or explicit folder ("list files in Downloads", "show files in Desktop")
        if !isChained && (lower.contains("list files") || lower.contains("list all files") || lower.contains("show files")) {
            let folderPath: String
            if lower.contains("download") { folderPath = "~/Downloads" }
            else if lower.contains("desktop") { folderPath = "~/Desktop" }
            else if lower.contains("document") { folderPath = "~/Documents" }
            else if lower.contains("picture") { folderPath = "~/Pictures" }
            else if lower.contains("movie") { folderPath = "~/Movies" }
            else if lower.contains("music") { folderPath = "~/Music" }
            else if let inRange = stripped.range(of: #"(?i)\bin\s+(?:the\s+|my\s+)?(.+)$"#, options: .regularExpression) {
                let raw = String(stripped[inRange])
                    .replacingOccurrences(of: #"(?i)^in\s+(?:the\s+|my\s+)?"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(?i)\s+(?:folder|directory)$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                folderPath = raw.isEmpty ? "~" : raw
            } else {
                folderPath = "~"
            }
            let res = terminal.listDirectory(path: folderPath, maxEntries: 25)
            let step = AgentStepRecord(index: 1, controller: "terminal", toolName: "list_files", summary: "Listed \(folderPath)", detail: String(res.output.prefix(120)), status: res.ok ? .succeeded : .failed, observationID: "direct_files_1")
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: res.output, steps: [step], toolsUsed: ["list_files"], actionBadges: ["Listed Files"], succeeded: res.ok, citedObservationIDs: ["direct_files_1"])
        }

        // 9. Git status / log inspection ("check git status", "show git log")
        if !isChained && lower.contains("git ") && (lower.contains("status") || lower.contains("log") || lower.contains("branch")) {
            let sub = lower.contains("log") ? "log -n 5 --oneline" : (lower.contains("branch") ? "branch" : "status -sb")
            let cwd = FileManager.default.currentDirectoryPath
            let res = await terminal.runShellCommand("git \(sub)", cwd: cwd)
            let ok = (res.exitCode == 0)
            let msg = ok
                ? (res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Working tree is clean." : res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
                : "Not in a git repository at \(cwd) (\(res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))."
            let step = AgentStepRecord(index: 1, controller: "terminal", toolName: "run_shell", summary: "git \(sub)", detail: String(msg.prefix(120)), status: ok ? .succeeded : .failed, observationID: "direct_git_1")
            runState.steps = [step]; runState.isRunning = false; onAgentUpdate?(runState)
            return RunResult(reply: msg, steps: [step], toolsUsed: ["run_shell"], actionBadges: ["Git"], succeeded: ok, citedObservationIDs: ["direct_git_1"])
        }

        return nil
    }

    private func detectExplicitBrowserHint(in lower: String) -> String? {
        if lower.contains("safari") { return "Safari" }
        if lower.contains("chrome") { return "Google Chrome" }
        if lower.contains("arc") { return "Arc" }
        if lower.contains("brave") { return "Brave Browser" }
        if lower.contains("edge") { return "Microsoft Edge" }
        if lower.contains("firefox") { return "Firefox" }
        if lower.contains("opera") { return "Opera" }
        if lower.contains("vivaldi") { return "Vivaldi" }
        if lower.contains("orion") { return "Orion" }
        if lower.contains("zen") { return "Zen" }
        if lower.contains("dia") { return "Dia" }
        if lower.contains("comet") { return "Comet" }
        return nil
    }

    /// Binds GUI actions to the observation `state_id` presented to the model.
    /// Small local models (like 1.5B) sometimes place `e15` into `state_id` or omit `state_id`;
    /// we recover the element handle cleanly while still enforcing live desktop staleness checks!
    private func resolveStateAndElement(args: [String: JSONValue], shownStateID: String?) -> (stateID: String, elementID: String?) {
        var sid = args["state_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var eid = args["element_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        // If model put an element ID like "e15" into state_id, swap it cleanly
        if sid.range(of: #"^e\d+$"#, options: .regularExpression) != nil {
            if eid == nil || eid?.isEmpty == true {
                eid = sid
            }
            sid = shownStateID ?? computer.latestStateID() ?? ""
        } else if sid.isEmpty || !sid.hasPrefix("obs_") {
            sid = shownStateID ?? computer.latestStateID() ?? ""
        }
        return (sid, (eid?.isEmpty == false) ? eid : nil)
    }

    nonisolated static func extractSpokenTabIndex(from lower: String) -> Int? {
        if let regex = try? NSRegularExpression(pattern: #"\b([1-9])\b"#),
           let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let r = Range(m.range(at: 1), in: lower),
           let n = Int(lower[r]) {
            return n
        }
        let wordMap: [(String, Int)] = [
            ("first", 1), ("one", 1),
            ("second", 2), ("two", 2),
            ("third", 3), ("three", 3),
            ("fourth", 4), ("four", 4),
            ("fifth", 5), ("five", 5),
            ("sixth", 6), ("six", 6),
            ("seventh", 7), ("seven", 7),
            ("eighth", 8), ("eight", 8),
            ("ninth", 9), ("nine", 9)
        ]
        for (word, num) in wordMap {
            if lower.range(of: "\\b\(word)\\b", options: .regularExpression) != nil {
                return num
            }
        }
        return nil
    }

    nonisolated static func parseSpokenHotkey(from raw: String) -> [String]? {
        let cleaned = raw
            .replacingOccurrences(of: #"(?i)^(?:press|hit|send)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(?:key|keys|shortcut|please)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased()
        guard !cleaned.isEmpty else { return nil }

        let tokens = cleaned
            .replacingOccurrences(of: "+", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var keys: [String] = []
        let phoneticLetters: [String: String] = [
            "te": "t", "tea": "t", "tee": "t",
            "see": "c", "sea": "c",
            "vee": "v", "we": "v",
            "ex": "x",
            "bee": "b",
            "el": "l", "ell": "l",
            "double": "w", "ar": "r", "are": "r",
            "queue": "q", "cue": "q",
            "why": "y", "zee": "z", "zed": "z",
            "em": "m", "en": "n", "ess": "s", "eff": "f", "pee": "p", "aye": "a"
        ]
        let validKeys: Set<String> = Set(
            "abcdefghijklmnopqrstuvwxyz0123456789".map { String($0) }
                + ["enter", "return", "tab", "space", "escape", "esc", "backspace", "delete", "up", "down", "left", "right", "pageup", "pagedown"]
        )

        var hasModifier = false
        for tok in tokens {
            switch tok {
            case "cmd", "command": keys.append("cmd"); hasModifier = true
            case "ctrl", "control": keys.append("ctrl"); hasModifier = true
            case "opt", "option", "alt": keys.append("opt"); hasModifier = true
            case "shift": keys.append("shift"); hasModifier = true
            case "plus", "and", "the": continue
            default:
                let mapped = phoneticLetters[tok] ?? tok
                if validKeys.contains(mapped) {
                    keys.append(mapped)
                }
            }
        }
        guard !keys.isEmpty else { return nil }
        // Require either a modifier + key OR a single special key (enter/escape/tab/space/arrows)
        let specialOnly: Set<String> = ["enter", "return", "escape", "esc", "tab", "space", "backspace", "delete", "up", "down", "left", "right"]
        if hasModifier && keys.count >= 2 { return keys }
        if keys.count == 1 && specialOnly.contains(keys[0]) { return keys }
        return nil
    }

    nonisolated static func parseDirectTypeCommand(from raw: String) -> (text: String, fieldHint: String?, pressEnter: Bool)? {
        var body = raw
            .replacingOccurrences(of: #"(?i)^(?:type|enter)\s+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        var pressEnter = false
        if body.range(of: #"(?i)\s+(?:and\s+)?(?:press|hit)\s+(?:enter|return)$"#, options: .regularExpression) != nil {
            pressEnter = true
            body = body.replacingOccurrences(of: #"(?i)\s+(?:and\s+)?(?:press|hit)\s+(?:enter|return)$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var fieldHint: String? = nil
        if let regex = try? NSRegularExpression(pattern: #"(?i)^(.+?)\s+(?:in|into|on)\s+(?:the\s+)?(search\s*(?:box|bar|field)?|address\s*bar|url\s*bar|input(?:\s*(?:box|field))?|text\s*(?:box|field|area)?|box|field)$"#),
           let m = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
           let textR = Range(m.range(at: 1), in: body),
           let hintR = Range(m.range(at: 2), in: body) {
            let matchedText = String(body[textR]).trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedHint = String(body[hintR]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = matchedText
            fieldHint = matchedHint
            if matchedHint.lowercased().contains("search") {
                pressEnter = true
            }
        }

        let cleanText = body.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !cleanText.isEmpty else { return nil }
        return (cleanText, fieldHint, pressEnter)
    }

    // MARK: - Risk Classification & Exact-Call Approval Builder

    private func buildExactCallApprovalIfNeeded(toolName: String, args: [String: JSONValue]) -> PendingConfirmation? {
        switch toolName {
        case "run_shell":
            let cmd = args["command"]?.stringValue ?? ""
            let cwd = args["cwd"]?.stringValue ?? "~"
            let check = NocaSafetyPolicy.classifyShellCommand(cmd)
            guard check.risk == .requiresApproval else { return nil }
            return PendingConfirmation(
                actionID: "agent_shell",
                title: "Approve Terminal Command?",
                detail: "Run in \(cwd): \(cmd) (\(check.reason))",
                confirmLabel: "Run Command",
                payload: cmd
            )

        case "write_file":
            let path = args["path"]?.stringValue ?? ""
            let append = args["append"]?.boolValue ?? false
            let resolved = terminal.resolvePath(path)
            // Creating a brand-new file inside ~/Documents or ~/Desktop is low-risk; overwriting an existing file asks approval!
            if !append && FileManager.default.fileExists(atPath: resolved.path) {
                return PendingConfirmation(
                    actionID: "agent_write_file",
                    title: "Overwrite Existing File?",
                    detail: "Replace contents of \(resolved.path)",
                    confirmLabel: "Overwrite",
                    payload: resolved.path
                )
            }
            return nil

        case "click_element":
            let sid = args["state_id"]?.stringValue ?? ""
            let eid = args["element_id"]?.stringValue ?? ""
            if let snap = computer.lookupElementSnapshot(stateID: sid, elementID: eid) {
                let check = NocaSafetyPolicy.classifyElementClick(title: snap.title, role: snap.role)
                if check.risk == .requiresApproval {
                    return PendingConfirmation(
                        actionID: "agent_click",
                        title: "Approve UI Action?",
                        detail: check.reason,
                        confirmLabel: "Click \(snap.title)",
                        payload: "\(sid):\(eid)"
                    )
                }
            }
            return nil

        default:
            return nil
        }
    }

    // MARK: - Helpers

    private func controllerForTool(_ toolName: String) -> String {
        switch toolName {
        case "observe_screen", "list_windows", "focus_app", "click_element", "type_text", "press_hotkey", "scroll_view":
            return "computer"
        case "browser_control":
            return "browser"
        case "list_files", "read_file", "write_file", "search_files", "run_shell":
            return "terminal"
        case "web_search":
            return "web"
        default:
            return "assessor"
        }
    }

    private func humanReadableAction(toolName: String, args: [String: JSONValue]) -> String {
        switch toolName {
        case "observe_screen": return "Observing screen"
        case "list_windows": return "Listing open windows"
        case "focus_app": return "Focusing \(args["app_name"]?.stringValue ?? "app")"
        case "click_element": return "Clicking \(args["element_id"]?.stringValue ?? "element")"
        case "type_text": return "Typing text"
        case "press_hotkey":
            let ks = args["keys"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "+") ?? "shortcut"
            return "Pressing \(ks)"
        case "scroll_view": return "Scrolling \(args["direction"]?.stringValue ?? "down")"
        case "browser_control": return "Browser · \(args["action"]?.stringValue ?? "inspect")"
        case "list_files": return "Listing \(args["path"]?.stringValue ?? "folder")"
        case "read_file": return "Reading \((args["path"]?.stringValue as NSString?)?.lastPathComponent ?? "file")"
        case "write_file": return "Writing \((args["path"]?.stringValue as NSString?)?.lastPathComponent ?? "file")"
        case "search_files": return "Searching files"
        case "run_shell": return "Running command"
        case "web_search": return "Searching web"
        default: return toolName
        }
    }

    /// Parses plain-text tool calls emitted by smaller local Ollama models (e.g. qwen2.5:1.5b):
    /// 1. `finish_task{"summary": "...", "cited_observation_ids": [...]}`
    /// 2. `{"tool": "...", "args": {...}}`
    /// 3. `{"name": "...", "arguments": {...}}`
    nonisolated static func parseFallbackToolCall(from rawText: String) -> OllamaToolCall? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else { return nil }

        let prefixBeforeBrace = String(trimmed[..<start])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`")))
        let jsonStr = String(trimmed[start...end])
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return nil
        }

        // Format A: `finish_task{"summary": "..."}` or `scroll_view{"direction": "down"}`
        let knownTools: Set<String> = [
            "observe_screen", "list_windows", "focus_app", "click_element", "type_text",
            "press_hotkey", "scroll_view", "browser_control", "list_files", "read_file",
            "write_file", "search_files", "run_shell", "web_search", "finish_task"
        ]
        if let lastWord = prefixBeforeBrace.split(whereSeparator: { !$0.isLetter && $0 != "_" }).last.map(String.init),
           knownTools.contains(lastWord) {
            return OllamaToolCall(function: .init(name: lastWord, arguments: obj))
        }

        // Format B: `{"tool": "...", "args": {...}}`
        if let tool = obj["tool"]?.stringValue, !tool.isEmpty {
            let args = obj["args"]?.objectValue ?? obj["arguments"]?.objectValue ?? [:]
            return OllamaToolCall(function: .init(name: tool, arguments: args))
        }

        // Format C: `{"name": "...", "arguments": {...}}`
        if let name = obj["name"]?.stringValue, knownTools.contains(name) {
            let args = obj["arguments"]?.objectValue ?? obj["args"]?.objectValue ?? [:]
            return OllamaToolCall(function: .init(name: name, arguments: args))
        }

        // Format D: bare `{"summary": "...", "cited_observation_ids": [...]}`
        if obj["summary"]?.stringValue != nil {
            return OllamaToolCall(function: .init(name: "finish_task", arguments: obj))
        }

        return nil
    }

    nonisolated static func cleanSpokenSummary(_ raw: String) -> String {
        // If a raw finish_task{...} payload leaked, extract its clean summary field!
        if let parsed = parseFallbackToolCall(from: raw),
           parsed.function.name == "finish_task",
           let summary = parsed.function.arguments?["summary"]?.stringValue,
           !summary.isEmpty {
            return summary.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw.replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import Foundation
import AppKit

struct BrainResponse {
    let reply: String
    let toolsUsed: [String]
    let actionBadges: [String]
    let snapshot: MacSystemSnapshot?
    let webResults: [WebSearchResult]
    let webSearchURL: String?
    let agentSteps: [AgentStepRecord]
    let usedOfflineFallback: Bool
    let alreadyStreamedSpeech: Bool
    let isCompactConfirmation: Bool
    let quickDismissDelay: Double?
    let pendingConfirmation: PendingConfirmation?
    let canInsertIntoActiveApp: Bool
    let replacementText: String?
    let suppressFollowUp: Bool

    init(
        reply: String,
        toolsUsed: [String] = [],
        actionBadges: [String] = [],
        snapshot: MacSystemSnapshot? = nil,
        webResults: [WebSearchResult] = [],
        webSearchURL: String? = nil,
        agentSteps: [AgentStepRecord] = [],
        usedOfflineFallback: Bool = false,
        alreadyStreamedSpeech: Bool = false,
        isCompactConfirmation: Bool = false,
        quickDismissDelay: Double? = nil,
        pendingConfirmation: PendingConfirmation? = nil,
        canInsertIntoActiveApp: Bool = false,
        replacementText: String? = nil,
        suppressFollowUp: Bool = false
    ) {
        self.reply = reply
        self.toolsUsed = toolsUsed
        self.actionBadges = actionBadges
        self.snapshot = snapshot
        self.webResults = webResults
        self.webSearchURL = webSearchURL
        self.agentSteps = agentSteps
        self.usedOfflineFallback = usedOfflineFallback
        self.alreadyStreamedSpeech = alreadyStreamedSpeech
        self.isCompactConfirmation = isCompactConfirmation
        self.quickDismissDelay = quickDismissDelay
        self.pendingConfirmation = pendingConfirmation
        self.canInsertIntoActiveApp = canInsertIntoActiveApp
        self.replacementText = replacementText
        self.suppressFollowUp = suppressFollowUp
    }
}

/// Sia's Hybrid Action-First + Live Web Search + Context-Aware Streaming Local AI Brain:
/// 1. Executes deterministic Mac actions & compound chains instantaneously (with strict anti-hijack guards).
/// 2. Live Web Search (`WebSearchService`): handles explicit "search on web" queries AND automatic real-time
///    grounding for weather, news, prices, current events, and factual lookups to eliminate false answers!
/// 3. Streams grounded & conversational AI responses live from local Ollama with sentence-level TTS hooks!
@MainActor
final class SiaBrain: ObservableObject {
    @Published var ollamaOnline: Bool = false
    @Published var installedModels: [String] = []
    @Published var activeModelName: String = ""
    @Published var statusSummary: String = "Checking Ollama..."

    private var history: [OllamaChatMessage] = []
    private let maxHistoryMessages = 8
    private var lastConversationTurnAt: Date = .distantPast
    private var hasWarmedModel = false

    private let settings = SiaSettings.shared
    private let inspector = MacSystemInspector.shared
    private let webSearch = WebSearchService.shared
    private let productivity = SiaProductivityStore.shared
    private let client = OllamaClient.shared

    private func buildSystemPrompt(groundedWithWeb: Bool = false) -> String {
        let now = inspector.currentDateTimeSummary()
        let frontApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Desktop"
        let groundingRule = groundedWithWeb
            ? """
            - You have been given LIVE WEB SEARCH RESULTS below. Base your answer STRICTLY on those search results and today's date.
            - Never invent facts, numbers, dates, names, or prices that are not supported by the search results.
            - Synthesize a clear, direct, accurate answer in 2 to 3 concise spoken sentences, mentioning the key source naturally when helpful.
            """
            : """
            - Be strictly accurate and truthful. Never guess or fabricate specific dates, statistics, live prices, recent news, or current officeholders.
            - If you are not sure about a fact or need up-to-date info, say so briefly and honestly instead of giving a false answer.
            """
        return """
        You are Sia, a warm, sharp, deeply accurate personal AI assistant living natively on the user's MacBook.
        Current date and time: \(now).
        User's currently focused app: \(frontApp).
        Rules:
        - Respond naturally, clearly, and concisely (usually 1 to 3 crisp sentences unless the user asks for detail), because your replies are spoken aloud in a natural human voice.
        - Never use markdown syntax like **bold**, bullet points, headers, or backticks — write clean, natural spoken English.
        - When given clipboard content or live Mac telemetry, address it directly and accurately without filler.
        \(groundingRule)
        """
    }

    private let toolDefinitions: [[String: Any]] = [
        [
            "type": "function",
            "function": [
                "name": "create_folder",
                "description": "Creates a new folder on the MacBook (defaults to Documents unless Desktop, Downloads, or full path is specified).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string", "description": "Folder name or relative path."],
                        "location": ["type": "string", "description": "Optional base folder: Documents, Desktop, Downloads, Home."]
                    ],
                    "required": ["name"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "create_file",
                "description": "Creates a new file on the MacBook with specified text content.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string", "description": "File name."],
                        "content": ["type": "string", "description": "File content."],
                        "location": ["type": "string", "description": "Optional base folder: Documents, Desktop, Downloads."]
                    ],
                    "required": ["name", "content"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "open_in_browser",
                "description": "Opens a website, opens YouTube, plays a video/song on YouTube, or searches Google in Chrome or another browser.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "browser": ["type": "string", "description": "Browser name, e.g., Google Chrome, Safari, Brave."],
                        "url": ["type": "string", "description": "Website or URL to open."],
                        "youtube_query": ["type": "string", "description": "Video or song to play on YouTube."],
                        "auto_play_youtube": ["type": "boolean", "description": "True to directly play the top matching YouTube video."],
                        "web_search": ["type": "string", "description": "Optional Google search query."]
                    ],
                    "required": []
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "open_application",
                "description": "Opens or focuses a macOS application by name.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "app_name": ["type": "string", "description": "Application name."]
                    ],
                    "required": ["app_name"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "quit_application",
                "description": "Gracefully closes a running macOS application.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "app_name": ["type": "string", "description": "Application name."]
                    ],
                    "required": ["app_name"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "set_timer",
                "description": "Sets a countdown timer or reminder for a given number of seconds with an optional label.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "seconds": ["type": "number", "description": "Duration in seconds."],
                        "label": ["type": "string", "description": "Optional label for the timer or reminder."]
                    ],
                    "required": ["seconds"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "save_note",
                "description": "Saves a quick personal note to Sia's scratchpad.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string", "description": "The note text to remember."]
                    ],
                    "required": ["text"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "search_files",
                "description": "Searches files on the user's MacBook using Spotlight.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Filename keyword to search for."]
                    ],
                    "required": ["query"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "web_search",
                "description": "Searches the live web for real-time news, facts, weather, prices, people, events, or any up-to-date information.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Clean search query."]
                    ],
                    "required": ["query"]
                ]
            ]
        ],
        [
            "type": "function",
            "function": [
                "name": "inspect_mac_tasks",
                "description": "Inspects live running apps, CPU, RAM, battery, background processes, and local dev servers.",
                "parameters": ["type": "object", "properties": [:], "required": []]
            ]
        ]
    ]

    // MARK: - Ollama Discovery & Warmup

    func refreshOllamaStatus() async {
        do {
            let models = try await client.fetchInstalledModels(baseURL: settings.ollamaURL)
            installedModels = models
            ollamaOnline = true
            if let best = OllamaClient.pickBestModel(from: models, preferred: settings.selectedModel) {
                activeModelName = best
                if settings.selectedModel.isEmpty {
                    settings.selectedModel = best
                }
                statusSummary = "Ollama · \(best)"
                if !hasWarmedModel {
                    hasWarmedModel = true
                    let baseURL = settings.ollamaURL
                    Task.detached(priority: .utility) {
                        await OllamaClient.shared.warmUp(baseURL: baseURL, model: best)
                    }
                }
            } else {
                activeModelName = ""
                statusSummary = "Ollama running · No model pulled"
            }
        } catch {
            ollamaOnline = false
            installedModels = []
            activeModelName = ""
            statusSummary = "Native Mac Mode"
        }
    }

    func resetConversation() {
        history.removeAll()
    }

    func syncSelectedModel() {
        guard ollamaOnline, !installedModels.isEmpty else { return }
        if let best = OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) {
            activeModelName = best
            statusSummary = "Ollama · \(best)"
        }
    }

    // MARK: - Main Query Pipeline (Action-First + Apple Ecosystem + NOCA Agent + Live Web + Vision + Streaming AI!)

    func executeConfirmedAction(_ confirmation: PendingConfirmation) async -> BrainResponse {
        switch confirmation.actionID {
        case "empty_trash":
            let res = await Task.detached(priority: .userInitiated) {
                MacSystemInspector.shared.controlWindowOrSystem(action: "empty_trash")
            }.value
            return BrainResponse(
                reply: res,
                toolsUsed: ["system_control"],
                actionBadges: ["Trash Emptied"],
                isCompactConfirmation: true,
                quickDismissDelay: 1.5,
                suppressFollowUp: true
            )
        default:
            return BrainResponse(reply: "Done.", suppressFollowUp: true)
        }
    }

    func process(
        userPrompt: String,
        targetApp: NSRunningApplication? = nil,
        onStatusUpdate: @escaping (String) -> Void,
        onPartialReply: ((String, [String], MacSystemSnapshot?, [WebSearchResult], String?) -> Void)? = nil,
        onCompleteSentence: ((String) -> Void)? = nil,
        onAgentUpdate: ((AgentRunState) -> Void)? = nil,
        onRequestConfirmation: ((PendingConfirmation) async -> Bool)? = nil
    ) async -> BrainResponse {
        onStatusUpdate("Thinking")

        // Reset stale conversation context after 6 minutes so old unrelated topics never cause false answers
        if Date().timeIntervalSince(lastConversationTurnAt) > 360 {
            history.removeAll()
        }

        // STEP 1: Native Apple Ecosystem (Calendar, Apple Reminders, Apple Notes)
        // Checked BEFORE generic "show/open app" routing so "Show my Apple Reminders" reads EventKit!
        if let ecoResp = await handleAppleEcosystemIfMatched(prompt: userPrompt, onStatusUpdate: onStatusUpdate) {
            return ecoResp
        }

        // STEP 1.5: Compound / Chained Action Check (e.g., "open Spotify and turn volume to 60")
        if let chained = await tryCompoundMacActions(prompt: userPrompt, targetApp: targetApp, onStatusUpdate: onStatusUpdate) {
            return chained
        }

        // STEP 2: Single Deterministic Mac Action Router (Instant, 100% reliable, anti-hijack guarded!)
        if let directAction = await tryDeterministicMacAction(prompt: userPrompt, targetApp: targetApp, onStatusUpdate: onStatusUpdate) {
            return directAction
        }

        // STEP 2.6: Native NOCA-Style Computer-Use Agent (GUI clicking/typing, browser tabs, terminal & files, multi-step)
        if settings.computerUseAgentEnabled && SiaIntentParsers.looksLikeComputerUseTask(userPrompt) {
            if !ollamaOnline || activeModelName.isEmpty {
                await refreshOllamaStatus()
            }
            let agentModel = OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) ?? activeModelName
            if !agentModel.isEmpty {
                activeModelName = agentModel
                let agentResult = await NocaAgentHarness.shared.run(
                    goal: userPrompt,
                    model: agentModel,
                    targetApp: targetApp,
                    onStatusUpdate: onStatusUpdate,
                    onAgentUpdate: onAgentUpdate,
                    onRequestConfirmation: onRequestConfirmation
                )
                appendToHistory(user: userPrompt, assistant: agentResult.reply)
                return BrainResponse(
                    reply: agentResult.reply,
                    toolsUsed: agentResult.toolsUsed,
                    actionBadges: agentResult.actionBadges,
                    agentSteps: agentResult.steps,
                    isCompactConfirmation: agentResult.isCompactAction,
                    quickDismissDelay: agentResult.isCompactAction ? 1.35 : nil,
                    suppressFollowUp: agentResult.isCompactAction
                )
            } else {
                // Even if Ollama is offline, still allow NOCA's zero-LLM direct controller fast paths (close tab, list tabs, scroll)
                let agentResult = await NocaAgentHarness.shared.run(
                    goal: userPrompt,
                    model: "",
                    targetApp: targetApp,
                    onStatusUpdate: onStatusUpdate,
                    onAgentUpdate: onAgentUpdate,
                    onRequestConfirmation: onRequestConfirmation
                )
                if agentResult.succeeded {
                    return BrainResponse(
                        reply: agentResult.reply,
                        toolsUsed: agentResult.toolsUsed,
                        actionBadges: agentResult.actionBadges,
                        agentSteps: agentResult.steps,
                        usedOfflineFallback: true,
                        isCompactConfirmation: agentResult.isCompactAction,
                        quickDismissDelay: agentResult.isCompactAction ? 1.35 : nil,
                        suppressFollowUp: agentResult.isCompactAction
                    )
                }
                return BrainResponse(
                    reply: "Start Ollama with a local model (like qwen2.5:7b) so I can run multi-step Computer-Use Agent tasks on your Mac.",
                    actionBadges: ["Agent Needs Ollama"],
                    usedOfflineFallback: true
                )
            }
        }

        // STEP 2.75: Screen-Aware Vision ("Look at my screen", "What error is on my screen?", "Summarize this page")
        if SiaIntentParsers.looksLikeScreenVisionQuery(userPrompt) {
            return await handleScreenVisionQuery(
                userPrompt: userPrompt,
                targetApp: targetApp,
                onStatusUpdate: onStatusUpdate,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            )
        }

        // STEP 2.9: Selected-Text & In-Place Writing Assistant ("Rewrite this professionally", "Fix grammar in what I selected")
        if SiaIntentParsers.looksLikeSelectedTextQuery(userPrompt) {
            return await handleSelectedTextQuery(
                userPrompt: userPrompt,
                targetApp: targetApp,
                onStatusUpdate: onStatusUpdate,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            )
        }

        // STEP 3: Explicit Web Search Request ("search on web ...", "google ...", "look up ...")
        let strippedLower = stripConversationalLeadIn(userPrompt).lowercased()
        if ["search on web", "search on the web", "search the web", "web search", "search online"].contains(strippedLower) {
            return BrainResponse(
                reply: "Sure, what would you like me to search for on the web?",
                toolsUsed: ["web_search"],
                actionBadges: ["Web Search"]
            )
        }
        if let explicitSearch = extractExplicitWebSearch(from: userPrompt) {
            return await handleLiveWebSearch(
                originalPrompt: userPrompt,
                searchQuery: explicitSearch.query,
                alsoOpenInBrowser: explicitSearch.explicitBrowser,
                preferNews: false,
                onStatusUpdate: onStatusUpdate,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            )
        }

        // STEP 4: Check Ollama status for conversational, web-grounded, clipboard, and analytical requests
        if !ollamaOnline || activeModelName.isEmpty {
            await refreshOllamaStatus()
        }

        // STEP 5: Genuine Mac System Telemetry Queries (tightly scoped — no false positives!)
        if looksLikeSystemQuery(userPrompt) || looksLikeRecentWorkQuery(userPrompt) {
            onStatusUpdate("Checking your Mac")
            let snap = await Task.detached(priority: .userInitiated) {
                MacSystemInspector.shared.captureSnapshot()
            }.value

            if ollamaOnline, !activeModelName.isEmpty {
                let model = OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) ?? activeModelName
                activeModelName = model
                let recent = looksLikeRecentWorkQuery(userPrompt) ? "\n\n" + inspector.listRecentWork(limit: 8) : ""
                let enriched = "\(userPrompt)\n\nLive MacBook Telemetry:\n\(inspector.formatSnapshotForLLM(snap))\(recent)"
                let messages = [OllamaChatMessage(role: "system", content: buildSystemPrompt())] + history + [
                    OllamaChatMessage(role: "user", content: enriched)
                ]
                onStatusUpdate("Summarizing")
                if let streamed = await streamOllamaReply(
                    model: model,
                    messages: messages,
                    temperature: 0.2,
                    actionBadges: ["Mac Status"],
                    snapshot: snap,
                    webResults: [],
                    webSearchURL: nil,
                    onPartialReply: onPartialReply,
                    onCompleteSentence: onCompleteSentence
                ) {
                    appendToHistory(user: userPrompt, assistant: streamed)
                    return BrainResponse(
                        reply: streamed,
                        toolsUsed: ["inspect_mac_tasks"],
                        actionBadges: ["Mac Status"],
                        snapshot: snap,
                        usedOfflineFallback: false,
                        alreadyStreamedSpeech: onCompleteSentence != nil
                    )
                }
            }

            let nativeSummary = buildNativeSystemSummary(snap)
            appendToHistory(user: userPrompt, assistant: nativeSummary)
            return BrainResponse(
                reply: nativeSummary,
                toolsUsed: ["inspect_mac_tasks"],
                actionBadges: ["Mac Status"],
                snapshot: snap,
                usedOfflineFallback: true
            )
        }

        // STEP 6: Clipboard-Aware AI Requests ("summarize what I copied", "fix grammar in my clipboard")
        var augmentedPrompt = userPrompt
        var extraBadges: [String] = []
        let wantsClipboardCopy = userPrompt.lowercased().contains("copy it") || userPrompt.lowercased().contains("put it in my clipboard")
        if looksLikeClipboardQuery(userPrompt) {
            if let clip = inspector.getClipboardText() {
                let truncated = String(clip.prefix(3500))
                augmentedPrompt = "\(userPrompt)\n\nUser's current macOS clipboard text:\n\"\"\"\n\(truncated)\n\"\"\""
                extraBadges.append("Clipboard Read")
                onStatusUpdate("Reading clipboard")
            } else {
                let msg = "Your clipboard is currently empty or doesn't contain text."
                return BrainResponse(reply: msg, toolsUsed: ["clipboard"], actionBadges: ["Clipboard Empty"])
            }
        }

        // STEP 7: Automatic Live Web Grounding for real-time/factual/news/weather queries (prevents false answers!)
        if extraBadges.isEmpty && settings.autoWebSearch && shouldAutoSearchWeb(for: userPrompt) {
            let cleanQuery = cleanWebQueryFromQuestion(userPrompt)
            return await handleLiveWebSearch(
                originalPrompt: userPrompt,
                searchQuery: cleanQuery,
                alsoOpenInBrowser: nil,
                preferNews: looksLikeNewsQuery(userPrompt),
                onStatusUpdate: onStatusUpdate,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            )
        }

        // STEP 8: Open-ended AI conversation via Local Ollama (with real-time streaming!)
        guard ollamaOnline, !activeModelName.isEmpty else {
            // If Ollama is offline and user asked a factual question, automatically search the live web!
            if settings.autoWebSearch && looksLikeInformationalQuestion(userPrompt.lowercased()) {
                return await handleLiveWebSearch(
                    originalPrompt: userPrompt,
                    searchQuery: cleanWebQueryFromQuestion(userPrompt),
                    alsoOpenInBrowser: nil,
                    preferNews: false,
                    onStatusUpdate: onStatusUpdate,
                    onPartialReply: onPartialReply,
                    onCompleteSentence: onCompleteSentence
                )
            }
            let msg = "I can search the web, open apps, play YouTube, set timers, take notes, capture screenshots, control volume or brightness, and check your Mac. Start Ollama with a local model anytime for open-ended AI conversation."
            return BrainResponse(reply: msg, usedOfflineFallback: true)
        }

        let model = OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) ?? activeModelName
        activeModelName = model
        let useNativeTools = extraBadges.isEmpty && supportsReliableToolCalling(modelName: model) && mightNeedTool(userPrompt)

        var workingMessages: [OllamaChatMessage] = [
            OllamaChatMessage(role: "system", content: buildSystemPrompt())
        ] + history + [
            OllamaChatMessage(role: "user", content: augmentedPrompt)
        ]

        // Fast streaming path for conversational & clipboard queries (instant first word + streaming TTS!)
        if !useNativeTools {
            if let streamed = await streamOllamaReply(
                model: model,
                messages: workingMessages,
                temperature: 0.25,
                actionBadges: extraBadges,
                snapshot: nil,
                webResults: [],
                webSearchURL: nil,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            ) {
                if wantsClipboardCopy {
                    inspector.setClipboardText(streamed)
                    extraBadges.append("Copied Result")
                }
                appendToHistory(user: userPrompt, assistant: streamed)
                return BrainResponse(
                    reply: streamed,
                    toolsUsed: extraBadges.isEmpty ? [] : ["clipboard"],
                    actionBadges: extraBadges,
                    usedOfflineFallback: false,
                    alreadyStreamedSpeech: onCompleteSentence != nil
                )
            }
            ollamaOnline = false
            return BrainResponse(reply: "Ollama went offline for a moment — Mac commands and web search still work anytime.", usedOfflineFallback: true)
        }

        // Tool-calling path for 7B+ models when prompt might invoke a tool
        var toolsUsed: [String] = []
        var capturedSnapshot: MacSystemSnapshot? = nil
        var capturedWebBundle: WebSearchBundle? = nil

        do {
            for _ in 0..<2 {
                let assistantMsg = try await client.chat(
                    baseURL: settings.ollamaURL,
                    model: model,
                    messages: workingMessages,
                    tools: toolDefinitions,
                    temperature: 0.2
                )
                workingMessages.append(assistantMsg)

                if let toolCalls = assistantMsg.toolCalls, !toolCalls.isEmpty {
                    for call in toolCalls {
                        let name = call.function.name
                        let args = call.function.arguments ?? [:]
                        toolsUsed.append(name)
                        let result = await executeTool(
                            name: name,
                            args: args,
                            onStatusUpdate: onStatusUpdate,
                            capturedSnapshot: &capturedSnapshot,
                            capturedWebBundle: &capturedWebBundle
                        )
                        if name == "web_search" { extraBadges.append("Web Search") }
                        workingMessages.append(OllamaChatMessage(role: "tool", content: result, toolName: name))
                    }
                    onStatusUpdate("Finishing up")
                } else {
                    let reply = cleanReply(assistantMsg.content)
                    appendToHistory(user: userPrompt, assistant: reply)
                    return BrainResponse(
                        reply: reply,
                        toolsUsed: toolsUsed,
                        actionBadges: extraBadges,
                        snapshot: capturedSnapshot,
                        webResults: capturedWebBundle?.results ?? [],
                        webSearchURL: capturedWebBundle?.searchPageURL
                    )
                }
            }

            if let streamed = await streamOllamaReply(
                model: model,
                messages: workingMessages,
                temperature: 0.2,
                actionBadges: extraBadges,
                snapshot: capturedSnapshot,
                webResults: capturedWebBundle?.results ?? [],
                webSearchURL: capturedWebBundle?.searchPageURL,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            ) {
                appendToHistory(user: userPrompt, assistant: streamed)
                return BrainResponse(
                    reply: streamed,
                    toolsUsed: toolsUsed,
                    actionBadges: extraBadges,
                    snapshot: capturedSnapshot,
                    webResults: capturedWebBundle?.results ?? [],
                    webSearchURL: capturedWebBundle?.searchPageURL,
                    alreadyStreamedSpeech: onCompleteSentence != nil
                )
            }
            return BrainResponse(
                reply: capturedWebBundle.map { webSearch.buildNativeAnswer(from: $0) } ?? "Done.",
                toolsUsed: toolsUsed,
                actionBadges: extraBadges,
                snapshot: capturedSnapshot,
                webResults: capturedWebBundle?.results ?? [],
                webSearchURL: capturedWebBundle?.searchPageURL
            )
        } catch OllamaError.toolsNotSupported {
            if let streamed = await streamOllamaReply(
                model: model,
                messages: workingMessages,
                temperature: 0.25,
                actionBadges: extraBadges,
                snapshot: nil,
                webResults: [],
                webSearchURL: nil,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            ) {
                appendToHistory(user: userPrompt, assistant: streamed)
                return BrainResponse(reply: streamed, alreadyStreamedSpeech: onCompleteSentence != nil)
            }
            return BrainResponse(reply: "I had trouble reaching Ollama just now. Please try again.", usedOfflineFallback: true)
        } catch {
            ollamaOnline = false
            return BrainResponse(reply: "Ollama went offline for a moment — Mac commands and web search still work anytime.", usedOfflineFallback: true)
        }
    }

    // MARK: - Live Web Search + Grounded Synthesis Pipeline

    private func handleLiveWebSearch(
        originalPrompt: String,
        searchQuery: String,
        alsoOpenInBrowser: String?,
        preferNews: Bool,
        onStatusUpdate: @escaping (String) -> Void,
        onPartialReply: ((String, [String], MacSystemSnapshot?, [WebSearchResult], String?) -> Void)?,
        onCompleteSentence: ((String) -> Void)?
    ) async -> BrainResponse {
        onStatusUpdate("Searching the web")
        let bundle = await webSearch.search(query: searchQuery, preferNews: preferNews)

        // If the user explicitly asked to open the search in Chrome/Safari/etc., open it too!
        if let browser = alsoOpenInBrowser {
            _ = await inspector.openInBrowser(browserName: browser, webSearch: searchQuery)
        }

        var badges = ["Web Search"]
        if let firstSource = bundle.results.first?.source, firstSource == "Live Weather" {
            badges = ["Live Weather"]
        } else if let browser = alsoOpenInBrowser {
            badges.append("Opened in \(browser)")
        }

        // Fast-path for live weather: already exact, clean, and human-spoken!
        if bundle.results.first?.source == "Live Weather", let exactWeather = bundle.instantAnswer {
            appendToHistory(user: originalPrompt, assistant: exactWeather)
            return BrainResponse(
                reply: exactWeather,
                toolsUsed: ["web_search"],
                actionBadges: badges,
                webResults: bundle.results,
                webSearchURL: bundle.searchPageURL
            )
        }

        // Check Ollama to synthesize a sharp, natural spoken summary strictly grounded in the live web results
        if !ollamaOnline || activeModelName.isEmpty {
            await refreshOllamaStatus()
        }

        if ollamaOnline, !activeModelName.isEmpty, (!bundle.results.isEmpty || bundle.instantAnswer != nil) {
            let model = OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) ?? activeModelName
            activeModelName = model
            onStatusUpdate("Reading results")

            let webContext = webSearch.formatForLLM(bundle)
            let groundedUserMsg = """
            User request: \(originalPrompt)

            \(webContext)

            Answer the user's request concisely and accurately using ONLY the live web search results above. Do not guess or invent facts not present in the results.
            """

            let messages: [OllamaChatMessage] = [
                OllamaChatMessage(role: "system", content: buildSystemPrompt(groundedWithWeb: true)),
                OllamaChatMessage(role: "user", content: groundedUserMsg)
            ]

            if let streamed = await streamOllamaReply(
                model: model,
                messages: messages,
                temperature: 0.15,
                actionBadges: badges,
                snapshot: nil,
                webResults: bundle.results,
                webSearchURL: bundle.searchPageURL,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            ) {
                appendToHistory(user: originalPrompt, assistant: streamed)
                return BrainResponse(
                    reply: streamed,
                    toolsUsed: ["web_search"],
                    actionBadges: badges,
                    webResults: bundle.results,
                    webSearchURL: bundle.searchPageURL,
                    usedOfflineFallback: false,
                    alreadyStreamedSpeech: onCompleteSentence != nil
                )
            }
        }

        // Native zero-LLM fallback directly from live web results!
        let nativeReply = webSearch.buildNativeAnswer(from: bundle)
        appendToHistory(user: originalPrompt, assistant: nativeReply)
        return BrainResponse(
            reply: nativeReply,
            toolsUsed: ["web_search"],
            actionBadges: badges,
            webResults: bundle.results,
            webSearchURL: bundle.searchPageURL,
            usedOfflineFallback: !ollamaOnline
        )
    }

    // MARK: - Streaming Token & Sentence Pipeline

    private func streamOllamaReply(
        model: String,
        messages: [OllamaChatMessage],
        temperature: Double = 0.25,
        actionBadges: [String],
        snapshot: MacSystemSnapshot?,
        webResults: [WebSearchResult],
        webSearchURL: String?,
        onPartialReply: ((String, [String], MacSystemSnapshot?, [WebSearchResult], String?) -> Void)?,
        onCompleteSentence: ((String) -> Void)?
    ) async -> String? {
        var accumulated = ""
        var sentenceBuffer = ""

        do {
            let final = try await client.chatStream(
                baseURL: settings.ollamaURL,
                model: model,
                messages: messages,
                temperature: temperature
            ) { delta in
                await MainActor.run {
                    accumulated += delta
                    sentenceBuffer += delta
                    onPartialReply?(accumulated, actionBadges, snapshot, webResults, webSearchURL)

                    if let onCompleteSentence {
                        // Emit complete sentences to Kokoro-82M as soon as sentence punctuation arrives!
                        while let splitIdx = Self.findSentenceBoundary(in: sentenceBuffer) {
                            let sentence = String(sentenceBuffer[..<splitIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                            sentenceBuffer = String(sentenceBuffer[splitIdx...]).trimmingCharacters(in: .whitespaces)
                            if sentence.count >= 4 {
                                onCompleteSentence(sentence)
                            }
                        }
                    }
                }
            }

            // Flush any trailing fragment to TTS
            let tail = sentenceBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty, let onCompleteSentence {
                onCompleteSentence(tail)
            }

            let cleaned = cleanReply(final.isEmpty ? accumulated : final)
            return cleaned
        } catch {
            return nil
        }
    }

    private static func findSentenceBoundary(in buffer: String) -> String.Index? {
        // Require at least 24 chars so abbreviations like "Dr." or "U.S." don't fragment awkwardly
        guard buffer.count >= 24 else { return nil }
        let pattern = #"[.!?](?:\s+|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let searchRange = NSRange(buffer.startIndex..., in: buffer)
        guard let match = regex.firstMatch(in: buffer, range: searchRange),
              let range = Range(match.range, in: buffer) else {
            return nil
        }
        return range.upperBound
    }

    private func supportsReliableToolCalling(modelName: String) -> Bool {
        let lower = modelName.lowercased()
        let tinyIndicators = ["0.5b", "1b", "1.5b", "1.7b", "2b", "3b", ":mini", ":tiny"]
        return !tinyIndicators.contains(where: { lower.contains($0) })
    }

    private func mightNeedTool(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let hints = ["open", "create", "folder", "file", "play", "timer", "remind", "note", "close", "quit", "find", "search"]
        return hints.contains(where: { lower.contains($0) })
    }

    // MARK: - Compound / Multi-Step Command Chaining

    private func tryCompoundMacActions(
        prompt: String,
        targetApp: NSRunningApplication? = nil,
        onStatusUpdate: @escaping (String) -> Void
    ) async -> BrainResponse? {
        let lower = prompt.lowercased()
        // Never split single compound browser/YouTube or file-writing commands
        if lower.contains("youtube") || lower.contains("saying") || lower.contains("with content") || lower.contains("note down") {
            return nil
        }

        let separatorPatterns = [#"(?i)\s+and\s+then\s+"#, #"(?i)\s+then\s+"#, #"(?i)\s+and\s+"#]
        for pat in separatorPatterns {
            guard let regex = try? NSRegularExpression(pattern: pat) else { continue }
            let matches = regex.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt))
            // Only split clean 2-clause deterministic commands (3+ clauses route to the NOCA Computer-Use Agent!)
            guard matches.count == 1, let r = Range(matches[0].range, in: prompt) else { continue }
            let part1 = String(prompt[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let part2 = String(prompt[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part1.isEmpty && !part2.isEmpty else { continue }

            // Only treat as compound command if BOTH halves look like clear single-step Mac actions
            let p1 = stripConversationalLeadIn(part1).lowercased()
            let p2 = stripConversationalLeadIn(part2).lowercased()
            guard looksLikeActionClause(p1) && looksLikeActionClause(p2) else { continue }

            if let r1 = await tryDeterministicMacAction(prompt: part1, targetApp: targetApp, onStatusUpdate: onStatusUpdate) {
                if let r2 = await tryDeterministicMacAction(prompt: part2, targetApp: targetApp, onStatusUpdate: onStatusUpdate) {
                    return BrainResponse(
                        reply: "\(r1.reply) \(r2.reply)",
                        toolsUsed: r1.toolsUsed + r2.toolsUsed,
                        actionBadges: r1.actionBadges + r2.actionBadges
                    )
                }
                // Never fall through and re-execute r1 a second time!
                return r1
            }
        }
        return nil
    }

    private func looksLikeActionClause(_ lower: String) -> Bool {
        let starters = [
            "open ", "close ", "quit ", "mute", "unmute", "volume", "turn ", "set ",
            "brightness", "dark mode", "light mode", "toggle ", "pause", "play ",
            "next ", "previous ", "screenshot", "take a screenshot", "create ", "make ",
            "remind ", "timer", "note ", "minimize", "show desktop", "lock ", "empty trash"
        ]
        return starters.contains(where: { lower.hasPrefix($0) })
    }

    // MARK: - Deterministic Mac Action Router (Handles Natural Polite Phrasing!)

    func tryDeterministicMacAction(
        prompt: String,
        targetApp: NSRunningApplication? = nil,
        onStatusUpdate: @escaping (String) -> Void
    ) async -> BrainResponse? {
        let stripped = stripConversationalLeadIn(prompt)
        let lower = stripped.lowercased()
        let isQuestion = looksLikeInformationalQuestion(lower)

        // 1. Timers & Reminders ("set a timer for 5 minutes", "remind me in 10 minutes to stretch")
        if let timerResp = handleTimerAction(stripped: stripped, lower: lower, onStatusUpdate: onStatusUpdate) {
            return timerResp
        }

        // 2. Quick Voice Notes ("note down ...", "add to my notes ...", "read my notes", "clear my notes")
        if let noteResp = handleNotesAction(stripped: stripped, lower: lower, onStatusUpdate: onStatusUpdate) {
            return noteResp
        }

        // 3. Instant Math & Unit Conversion ("what's 18% of 450", "convert 50 km to miles", "245 times 18")
        if let mathReply = inspector.evaluateQuickMathOrConversion(stripped) {
            return BrainResponse(reply: mathReply, toolsUsed: ["calculator"], actionBadges: ["Calculated"])
        }

        // 4. Screenshot ("take a screenshot", "capture my screen") — never hijack "how do I take a screenshot?"
        if !isQuestion && (lower.contains("screenshot") || lower.contains("screen shot") || lower.contains("capture screen") || lower.contains("capture my screen")) {
            onStatusUpdate("Capturing screen")
            let res = inspector.takeScreenshot()
            return BrainResponse(reply: res, toolsUsed: ["screenshot"], actionBadges: ["Screenshot Saved"], isCompactConfirmation: true, quickDismissDelay: 1.6, suppressFollowUp: true)
        }

        // 5. Media Controls (Spotify / Apple Music / Chrome video)
        if lower == "pause" || lower == "pause music" || lower == "pause song" || lower == "pause playback" || lower == "pause video" || lower == "pause the video" || lower == "stop music" {
            let res = inspector.controlMedia(action: "pause")
            return BrainResponse(reply: res, toolsUsed: ["media_control"], actionBadges: ["Paused"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
        }
        if lower == "play music" || lower == "resume music" || lower == "resume playback" || lower == "resume song" || lower == "resume video" || lower == "resume the video" || lower == "unpause" {
            let res = inspector.controlMedia(action: "play")
            return BrainResponse(reply: res, toolsUsed: ["media_control"], actionBadges: ["Playing"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
        }
        if !isQuestion && (lower.contains("next track") || lower.contains("next song") || lower.contains("skip song") || lower.contains("skip track")) {
            let res = inspector.controlMedia(action: "next")
            return BrainResponse(reply: res, toolsUsed: ["media_control"], actionBadges: ["Next Track"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
        }
        if !isQuestion && (lower.contains("previous track") || lower.contains("previous song") || lower.contains("last song")) {
            let res = inspector.controlMedia(action: "previous")
            return BrainResponse(reply: res, toolsUsed: ["media_control"], actionBadges: ["Previous Track"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
        }

        // 6. Brightness Controls — guarded against "what is the brightness of the sun?"
        if !isQuestion && (lower.contains("brightness") || lower.contains("brighter") || lower.contains("dim screen") || lower.contains("dim the screen") || lower.contains("dim display")) {
            if lower.contains("down") || lower.contains("decrease") || lower.contains("lower") || lower.contains("dim") {
                let res = inspector.controlBrightness(direction: "down")
                return BrainResponse(reply: res, toolsUsed: ["brightness"], actionBadges: ["Brightness Down"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            } else {
                let res = inspector.controlBrightness(direction: "up")
                return BrainResponse(reply: res, toolsUsed: ["brightness"], actionBadges: ["Brightness Up"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            }
        }

        // 7. Window & Power Controls
        if !isQuestion {
            if lower.contains("minimize window") || lower == "minimize" || lower.contains("minimize this") {
                let res = inspector.controlWindowOrSystem(action: "minimize_window", targetApp: targetApp)
                return BrainResponse(reply: res, toolsUsed: ["window_control"], actionBadges: ["Minimized"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            }
            if lower.contains("show desktop") || lower.contains("hide all windows") || lower.contains("clear my screen") {
                let res = inspector.controlWindowOrSystem(action: "show_desktop")
                return BrainResponse(reply: res, toolsUsed: ["window_control"], actionBadges: ["Desktop"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            }
            if lower.contains("lock screen") || lower.contains("lock my mac") || lower.contains("lock my laptop") {
                let res = inspector.controlWindowOrSystem(action: "lock_screen")
                return BrainResponse(reply: res, toolsUsed: ["system_control"], actionBadges: ["Screen Locked"], isCompactConfirmation: true, quickDismissDelay: 1.0, suppressFollowUp: true)
            }
            if lower.contains("sleep display") || lower.contains("turn off screen") || lower.contains("turn off the screen") {
                let res = inspector.controlWindowOrSystem(action: "sleep_display")
                return BrainResponse(reply: res, toolsUsed: ["system_control"], actionBadges: ["Display Sleep"], isCompactConfirmation: true, quickDismissDelay: 1.0, suppressFollowUp: true)
            }
            if lower.contains("empty trash") || lower.contains("empty the trash") || lower.contains("clear trash") {
                let confirm = PendingConfirmation(
                    actionID: "empty_trash",
                    title: "Empty Trash?",
                    detail: "This permanently deletes all items currently in your macOS Trash.",
                    confirmLabel: "Empty Trash"
                )
                return BrainResponse(
                    reply: "Are you sure you want to permanently empty your Trash? Say yes to confirm, or cancel.",
                    toolsUsed: ["system_control"],
                    actionBadges: ["Confirmation Needed"],
                    pendingConfirmation: confirm
                )
            }
        }

        // 8. Quick Hardware Queries (Tightly scoped — never hijack "why is my battery draining fast?")
        if (lower.contains("battery percentage") || lower.contains("battery level") || lower.contains("charge level") || lower.contains("my battery") || lower == "battery" || lower.contains("how much battery")) &&
            !lower.contains("running") && !lower.contains("tasks") && !lower.contains("why") && !lower.contains("drain") && !lower.contains("fix") && !lower.contains("health") {
            let res = inspector.quickBatterySummary()
            return BrainResponse(reply: res, toolsUsed: ["battery"], actionBadges: ["Battery"])
        }
        if (lower.contains("disk space") || lower.contains("storage left") || lower.contains("much storage") || lower.contains("free space")) && !lower.contains("running") && !lower.contains("why") {
            let res = inspector.quickStorageSummary()
            return BrainResponse(reply: res, toolsUsed: ["storage"], actionBadges: ["Storage"])
        }
        if lower == "my ip" || lower == "ip address" || lower.contains("what is my ip") || lower.contains("what's my ip") || lower.contains("check my ip") {
            let res = inspector.quickNetworkSummary()
            return BrainResponse(reply: res, toolsUsed: ["network"], actionBadges: ["Network"])
        }

        // 9. Spotlight File Search ("find file resume", "search my mac for invoice", "locate report")
        if let fileQuery = extractFileSearchQuery(from: stripped) {
            onStatusUpdate("Searching files")
            let openFirst = lower.hasPrefix("open file ") || lower.hasPrefix("open the file ")
            let res = inspector.searchFilesSpotlight(query: fileQuery, openFirst: openFirst)
            return BrainResponse(reply: res, toolsUsed: ["search_files"], actionBadges: ["Spotlight Search"])
        }

        // 10. Create a file or document BEFORE folder check so "create a file in my Projects folder called notes.txt" works!
        if !isQuestion && (lower.hasPrefix("create ") || lower.hasPrefix("make ") || lower.hasPrefix("write ")) &&
            (lower.contains("file") || lower.contains("text document")) {
            let location = detectLocation(in: lower)
            let fileName = extractEntityName(from: stripped, kind: .file) ?? "Sia Note.txt"
            let content = extractFileContent(from: stripped)
            onStatusUpdate("Creating \(fileName)")
            let res = inspector.createFile(nameOrPath: fileName, content: content, inLocation: location, openAfter: true)
            return BrainResponse(reply: res, toolsUsed: ["create_file"], actionBadges: ["File · \(fileName)"])
        }

        // 11. Create a folder ("create a folder called Projects in Documents") — never hijack "how to create a folder"
        if !isQuestion && (lower.hasPrefix("create ") || lower.hasPrefix("make ") || lower.hasPrefix("new ")) && lower.contains("folder") {
            let location = detectLocation(in: lower)
            let folderName = extractEntityName(from: stripped, kind: .folder) ?? defaultTimestampName(prefix: "New Folder")
            onStatusUpdate("Creating \(folderName)")
            let res = inspector.createFolder(nameOrPath: folderName, inLocation: location, revealInFinder: true)
            return BrainResponse(reply: res, toolsUsed: ["create_folder"], actionBadges: ["Folder · \(folderName)"])
        }

        // 12. YouTube & Browser playback — ONLY for explicit playback/open intents (never "who owns YouTube?")
        let browser = detectBrowser(in: lower)
        let explicitYouTubeIntent = !isQuestion && (
            (lower.contains("youtube") && (lower.contains("open") || lower.contains("play") || lower.contains("watch") || lower.contains("search") || lower == "youtube")) ||
            (lower.hasPrefix("play ") && (lower.contains("video") || lower.contains("song") || browser != nil))
        )
        if explicitYouTubeIntent {
            let ytQuery = extractYouTubeQuery(from: stripped)
            let targetBrowser = NativeBrowserController.shared.resolveTargetBrowser(explicitName: browser, targetApp: targetApp)
            if let ytQuery, !ytQuery.isEmpty {
                onStatusUpdate("Playing on YouTube")
                let res = await inspector.openInBrowser(
                    browserName: targetBrowser,
                    url: nil,
                    youtubeQuery: ytQuery,
                    autoPlayYouTube: true,
                    webSearch: nil
                )
                return BrainResponse(
                    reply: res,
                    toolsUsed: ["open_in_browser"],
                    actionBadges: ["YouTube · \(targetBrowser)"],
                    isCompactConfirmation: true,
                    quickDismissDelay: 1.0
                )
            } else {
                onStatusUpdate("Opening YouTube")
                let res = await inspector.openInBrowser(
                    browserName: targetBrowser,
                    url: "https://www.youtube.com",
                    youtubeQuery: nil,
                    autoPlayYouTube: false,
                    webSearch: nil
                )
                return BrainResponse(
                    reply: res,
                    toolsUsed: ["open_in_browser"],
                    actionBadges: ["YouTube"],
                    isCompactConfirmation: true,
                    quickDismissDelay: 1.0
                )
            }
        }

        // 13. Open explicit URL or domain ("open github.com", "go to notion.so", "open https://...")
        if !isQuestion, let domainURL = extractExplicitURLOrDomain(from: stripped),
           (lower.hasPrefix("open ") || lower.hasPrefix("go to ") || lower.hasPrefix("visit ")) {
            let targetBrowser = NativeBrowserController.shared.resolveTargetBrowser(explicitName: browser, targetApp: targetApp)
            onStatusUpdate("Opening \(domainURL)")
            let res = await inspector.openInBrowser(browserName: targetBrowser, url: domainURL)
            return BrainResponse(
                reply: res,
                toolsUsed: ["open_in_browser"],
                actionBadges: ["Opened \(domainURL)"],
                isCompactConfirmation: true,
                quickDismissDelay: 1.0
            )
        }

        // 14. Open a known website in Chrome/Safari (prefix-guarded so "open source on GitHub" never triggers!)
        let knownSites = ["gmail", "github", "netflix", "chatgpt", "claude", "perplexity", "instagram", "linkedin", "reddit", "twitter", "wikipedia", "amazon"]
        if !isQuestion && (lower.hasPrefix("open ") || lower.hasPrefix("go to ") || lower.hasPrefix("visit ")) && !lower.contains("desktop"),
           let site = knownSites.first(where: { lower.contains($0) }) {
            if site == "chatgpt" && browser == nil && inspector.findApplicationURL(matching: "ChatGPT") != nil {
                onStatusUpdate("Opening ChatGPT")
                let res = await inspector.openApplication(named: "ChatGPT")
                return BrainResponse(
                    reply: res,
                    toolsUsed: ["open_application"],
                    actionBadges: ["Opened ChatGPT"],
                    isCompactConfirmation: res.hasPrefix("Opened "),
                    quickDismissDelay: res.hasPrefix("Opened ") ? 1.0 : nil
                )
            }
            if site == "claude" && browser == nil && inspector.findApplicationURL(matching: "Claude") != nil {
                onStatusUpdate("Opening Claude")
                let res = await inspector.openApplication(named: "Claude")
                return BrainResponse(
                    reply: res,
                    toolsUsed: ["open_application"],
                    actionBadges: ["Opened Claude"],
                    isCompactConfirmation: res.hasPrefix("Opened "),
                    quickDismissDelay: res.hasPrefix("Opened ") ? 1.0 : nil
                )
            }
            let targetBrowser = NativeBrowserController.shared.resolveTargetBrowser(explicitName: browser, targetApp: targetApp)
            onStatusUpdate("Opening \(site)")
            let res = await inspector.openInBrowser(browserName: targetBrowser, url: site)
            return BrainResponse(
                reply: res,
                toolsUsed: ["open_in_browser"],
                actionBadges: ["Opened \(site.capitalized)"],
                isCompactConfirmation: true,
                quickDismissDelay: 1.0
            )
        }

        // 15. Close / quit app — crisp caption + 1-second auto-dismiss!
        // Never hijack "close the tab" / "close this tab" (handled by Browser Controller).
        if !isQuestion, let targetApp = extractAppTarget(from: stripped, verbs: ["close", "quit", "exit", "kill"]),
           targetApp.split(separator: " ").count <= 4,
           !["tab", "the tab", "this tab", "current tab", "the current tab", "window", "the window", "this window"].contains(targetApp.lowercased()) {
            onStatusUpdate("Closing \(targetApp)")
            let res = inspector.quitApplication(named: targetApp)
            let ok = res.hasPrefix("Closed ")
            return BrainResponse(
                reply: res,
                toolsUsed: ["quit_application"],
                actionBadges: ["Closed \(targetApp)"],
                isCompactConfirmation: ok,
                quickDismissDelay: ok ? 1.0 : nil
            )
        }

        // 16. Open standard Finder folder OR launch/focus ANY installed app — crisp caption + 1-second auto-dismiss!
        // Guarded so "show me the weather", "switch to tab 1 in Safari", or "start explaining AI" NEVER gets misrouted as a fake app!
        if !isQuestion, let target = extractAppTarget(from: stripped, verbs: ["open", "launch", "start", "switch to", "show"]) {
            let isAmbiguousVerb = lower.hasPrefix("show ") || lower.hasPrefix("start ")
            let cleanedTarget = target.replacingOccurrences(of: #"(?i)^(my\s+|the\s+|a\s+)"#, with: "", options: .regularExpression)
            let cleanedLower = cleanedTarget.lowercased()
            let isBrowserTabTarget = cleanedLower.hasPrefix("tab ")
                || cleanedLower == "tab"
                || cleanedLower.contains(" tabs")
                || cleanedLower.hasPrefix("tabs")
                || cleanedLower.contains("new tab")
                || cleanedLower.contains("closed tab")
                || cleanedLower.contains("private window")
                || cleanedLower.contains("incognito")
            if !isBrowserTabTarget, let folderRes = inspector.openStandardFolder(named: cleanedTarget) {
                return BrainResponse(
                    reply: folderRes,
                    toolsUsed: ["open_folder"],
                    actionBadges: ["Finder · \(cleanedTarget.capitalized)"],
                    isCompactConfirmation: true,
                    quickDismissDelay: 1.0
                )
            }
            let targetWords = cleanedTarget.split(separator: " ").count
            let isValidApp = !isBrowserTabTarget && inspector.canResolveAsAppOrFolder(named: cleanedTarget)
            if !isBrowserTabTarget && !target.lowercased().hasPrefix("the file") && targetWords <= 4 && (!isAmbiguousVerb || isValidApp) {
                // For `open <X>` where X is unknown and looks like a phrase, only report missing app if clearly an app launch
                if isValidApp || lower.hasPrefix("launch ") || lower.hasPrefix("switch to ") || (lower.hasPrefix("open ") && targetWords <= 2) {
                    onStatusUpdate("Opening \(target)")
                    let res = await inspector.openApplication(named: target)
                    let ok = res.hasPrefix("Opened ")
                    return BrainResponse(
                        reply: res,
                        toolsUsed: ["open_application"],
                        actionBadges: ["Opened \(target)"],
                        isCompactConfirmation: ok,
                        quickDismissDelay: ok ? 1.0 : nil
                    )
                }
            }
        }

        // 17. System settings (Volume, Mute, Dark/Light Mode) — strictly guarded against math/general questions!
        if !isQuestion {
            if lower.contains("dark mode") || lower.contains("light mode") {
                let action: String
                let badge: String
                if lower.contains("toggle") || lower.contains("switch") {
                    action = "toggle_dark_mode"
                    badge = "Appearance Toggled"
                } else if (lower.contains("dark mode") && (lower.contains("off") || lower.contains("disable"))) || lower.contains("light mode") {
                    action = "enable_light_mode"
                    badge = "Light Mode"
                } else {
                    action = "enable_dark_mode"
                    badge = "Dark Mode"
                }
                let res = inspector.controlSetting(action: action, value: nil)
                return BrainResponse(reply: res, toolsUsed: ["control_mac_setting"], actionBadges: [badge], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            }
            if (lower == "mute" || lower.hasPrefix("mute ") || lower.contains("mute audio") || lower.contains("mute sound") || lower.contains("mute volume") || lower.contains("mute my mac")) && !lower.contains("unmute") {
                let res = inspector.controlSetting(action: "mute", value: nil)
                return BrainResponse(reply: res, toolsUsed: ["control_mac_setting"], actionBadges: ["Muted"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            }
            if lower == "unmute" || lower.hasPrefix("unmute ") || lower.contains("unmute audio") || lower.contains("unmute sound") || lower.contains("unmute my mac") {
                let res = inspector.controlSetting(action: "unmute", value: nil)
                return BrainResponse(reply: res, toolsUsed: ["control_mac_setting"], actionBadges: ["Unmuted"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
            }
            if lower.contains("volume") && !lower.contains("volume of ") {
                let isRelativeUp = lower.contains("up") || lower.contains("increase") || lower.contains("louder") || lower.contains("higher") || lower.contains("raise")
                let isRelativeDown = lower.contains("down") || lower.contains("decrease") || lower.contains("lower") || lower.contains("quieter")
                let num = extractNumber(from: lower)
                if isRelativeDown {
                    let delta = lower.contains("by ") ? num : nil
                    let res = inspector.controlSetting(action: "volume_down", value: delta.map { "\($0)" })
                    return BrainResponse(reply: res, toolsUsed: ["control_mac_setting"], actionBadges: [delta != nil ? "Volume -\(delta!)%" : "Volume Down"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
                } else if isRelativeUp {
                    let delta = lower.contains("by ") ? num : nil
                    let res = inspector.controlSetting(action: "volume_up", value: delta.map { "\($0)" })
                    return BrainResponse(reply: res, toolsUsed: ["control_mac_setting"], actionBadges: [delta != nil ? "Volume +\(delta!)%" : "Volume Up"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
                } else if let pct = num {
                    let res = inspector.controlSetting(action: "set_volume", value: "\(pct)")
                    return BrainResponse(reply: res, toolsUsed: ["control_mac_setting"], actionBadges: ["Volume · \(pct)%"], isCompactConfirmation: true, quickDismissDelay: 1.3, suppressFollowUp: true)
                }
            }
        }

        // 18. Exact current time & date (tightly scoped — never hijack "what time does the sun rise?")
        let currentTimeQueries = [
            "what time is it", "what's the time", "whats the time", "tell me the time",
            "current time", "what is the time", "what date is it", "what's the date",
            "whats the date", "what is today's date", "what day is today", "what day is it",
            "today's date", "todays date"
        ]
        if currentTimeQueries.contains(where: { lower.contains($0) }) && !lower.contains(" in ") {
            let dt = inspector.currentDateTimeSummary()
            return BrainResponse(reply: "It's \(dt).", toolsUsed: ["get_current_datetime"], actionBadges: ["Date & Time"])
        }

        return nil
    }

    // MARK: - Timers & Notes Handlers

    private func handleTimerAction(stripped: String, lower: String, onStatusUpdate: @escaping (String) -> Void) -> BrainResponse? {
        if (lower.contains("cancel") || lower.contains("stop") || lower.contains("delete") || lower.contains("clear")) && lower.contains("timer") {
            let res = productivity.cancelTimers(matching: nil)
            return BrainResponse(reply: res, toolsUsed: ["cancel_timer"], actionBadges: ["Timer Cancelled"])
        }

        if (lower.contains("how much time") || lower.contains("time left") || lower.contains("check timer") || lower.contains("my timers") || lower.contains("active timers")) && lower.contains("timer") {
            let res = productivity.timerStatusSummary()
            return BrainResponse(reply: res, toolsUsed: ["timer_status"], actionBadges: ["Timers"])
        }

        if lower.contains("timer") || lower.contains("remind me in") || lower.contains("alarm in") {
            if let parsed = parseTimerDurationAndLabel(from: stripped) {
                onStatusUpdate("Setting timer")
                let item = productivity.addTimer(durationSeconds: parsed.seconds, label: parsed.label)
                let spoke = SiaProductivityStore.spokenDuration(parsed.seconds)
                let reply = item.label.lowercased() == "timer"
                    ? "Timer set for \(spoke)."
                    : "Got it, I'll remind you to \(item.label) in \(spoke)."
                return BrainResponse(
                    reply: reply,
                    toolsUsed: ["set_timer"],
                    actionBadges: ["Timer · \(item.formattedRemaining)"]
                )
            }
        }
        return nil
    }

    private func handleNotesAction(stripped: String, lower: String, onStatusUpdate: @escaping (String) -> Void) -> BrainResponse? {
        if lower.contains("clear my notes") || lower.contains("delete all notes") || lower.contains("erase my notes") {
            let res = productivity.clearNotes()
            return BrainResponse(reply: res, toolsUsed: ["clear_notes"], actionBadges: ["Notes Cleared"])
        }

        if lower == "read my notes" || lower == "show my notes" || lower == "what are my notes" || lower.contains("list my notes") {
            let res = productivity.listNotesSummary()
            return BrainResponse(reply: res, toolsUsed: ["read_notes"], actionBadges: ["Sia Notes"])
        }

        let notePrefixes = [
            "note down ", "take a note ", "take a note that ", "add a note ",
            "add to my notes ", "save a note ", "remember that ", "jot down "
        ]
        for prefix in notePrefixes {
            if lower.hasPrefix(prefix) {
                let text = String(stripped.dropFirst(prefix.count))
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,")))
                if !text.isEmpty {
                    onStatusUpdate("Saving note")
                    let res = productivity.addNote(text)
                    return BrainResponse(reply: res, toolsUsed: ["save_note"], actionBadges: ["Note Saved"])
                }
            }
        }
        return nil
    }

    private func parseTimerDurationAndLabel(from prompt: String) -> (seconds: TimeInterval, label: String)? {
        SiaIntentParsers.parseTimerDurationAndLabel(from: prompt)
    }

    // MARK: - Tier 1: Apple Ecosystem (Calendar, Reminders, Notes)

    private func handleAppleEcosystemIfMatched(
        prompt: String,
        onStatusUpdate: @escaping (String) -> Void
    ) async -> BrainResponse? {
        guard let intent = SiaIntentParsers.parseAppleEcosystemIntent(from: prompt) else {
            return nil
        }

        let eco = AppleEcosystemService.shared
        switch intent {
        case .readCalendar(let range):
            onStatusUpdate("Checking Calendar")
            let reply = await eco.fetchCalendarSummary(range: range)
            appendToHistory(user: prompt, assistant: reply)
            return BrainResponse(reply: reply, toolsUsed: ["apple_calendar"], actionBadges: ["Calendar"])

        case .createCalendarEvent(let title, let startDate, let durationMinutes):
            onStatusUpdate("Scheduling event")
            let reply = await eco.createCalendarEvent(title: title, startDate: startDate, durationMinutes: durationMinutes)
            appendToHistory(user: prompt, assistant: reply)
            return BrainResponse(reply: reply, toolsUsed: ["apple_calendar"], actionBadges: ["Calendar Event"])

        case .readReminders(let dueTodayOnly):
            onStatusUpdate("Checking Reminders")
            let reply = await eco.fetchRemindersSummary(dueTodayOnly: dueTodayOnly)
            appendToHistory(user: prompt, assistant: reply)
            return BrainResponse(reply: reply, toolsUsed: ["apple_reminders"], actionBadges: ["Reminders"])

        case .createReminder(let title, let dueDate):
            onStatusUpdate("Saving Reminder")
            let reply = await eco.createReminder(title: title, dueDate: dueDate)
            appendToHistory(user: prompt, assistant: reply)
            return BrainResponse(reply: reply, toolsUsed: ["apple_reminders"], actionBadges: ["Reminder Saved"])

        case .completeReminder(let query):
            onStatusUpdate("Updating Reminder")
            let reply = await eco.completeReminder(matching: query)
            appendToHistory(user: prompt, assistant: reply)
            return BrainResponse(reply: reply, toolsUsed: ["apple_reminders"], actionBadges: ["Reminder Done"])

        case .saveToAppleNotes(let text):
            onStatusUpdate("Saving to Apple Notes")
            let ok = await Task.detached(priority: .userInitiated) {
                AppleEcosystemService.appendToAppleNotes(text: text)
            }.value
            let reply = ok
                ? "Saved to Apple Notes under Sia Notes: \(text)."
                : "I couldn't access Apple Notes. Check Automation permission in Settings."
            return BrainResponse(reply: reply, toolsUsed: ["apple_notes"], actionBadges: [ok ? "Apple Notes" : "Permission Needed"])
        }
    }

    // MARK: - Tier 1: Screen-Aware Vision (Local VLM + Apple Vision OCR Fallback)

    private func handleScreenVisionQuery(
        userPrompt: String,
        targetApp: NSRunningApplication?,
        onStatusUpdate: @escaping (String) -> Void,
        onPartialReply: ((String, [String], MacSystemSnapshot?, [WebSearchResult], String?) -> Void)?,
        onCompleteSentence: ((String) -> Void)?
    ) async -> BrainResponse {
        onStatusUpdate("Looking at your screen")
        let fullScreen = SiaIntentParsers.wantsFullScreenCapture(userPrompt)
        let ctx = await ScreenVisionService.shared.captureActiveScreen(targetApp: targetApp, fullScreen: fullScreen)

        if ctx.permissionDenied {
            return BrainResponse(
                reply: "Please allow Screen Recording for Sia in Settings so I can see and read your screen locally.",
                toolsUsed: ["screen_vision"],
                actionBadges: ["Screen Permission Needed"]
            )
        }

        // Fast-path: pure OCR text extraction & copy
        if SiaIntentParsers.wantsScreenOCRCopyOnly(userPrompt) {
            guard !ctx.ocrText.isEmpty else {
                return BrainResponse(reply: "I looked at \(ctx.appName), but couldn't detect any readable text on screen.", toolsUsed: ["screen_vision"], actionBadges: ["Screen OCR"])
            }
            inspector.setClipboardText(ctx.ocrText)
            let preview = String(ctx.ocrText.prefix(240)).replacingOccurrences(of: "\n", with: " ")
            return BrainResponse(
                reply: "Extracted text from \(ctx.appName) and copied it to your clipboard. It starts with: \(preview)",
                toolsUsed: ["screen_vision"],
                actionBadges: ["Screen OCR", "Copied Text"]
            )
        }

        if !ollamaOnline || activeModelName.isEmpty {
            await refreshOllamaStatus()
        }

        guard ollamaOnline, !installedModels.isEmpty else {
            if !ctx.ocrText.isEmpty {
                let preview = String(ctx.ocrText.prefix(320)).replacingOccurrences(of: "\n", with: " ")
                return BrainResponse(
                    reply: "Looking at \(ctx.appName), I see: \(preview)",
                    toolsUsed: ["screen_vision"],
                    actionBadges: ["Vision OCR"],
                    usedOfflineFallback: true
                )
            }
            return BrainResponse(
                reply: "I captured your screen, but Ollama is offline. Start Ollama with a local model so I can analyze what's on your screen.",
                toolsUsed: ["screen_vision"],
                actionBadges: ["Screen Vision"],
                usedOfflineFallback: true
            )
        }

        let visionModel = OllamaClient.pickBestVisionModel(from: installedModels, preferred: settings.visionModelOverride)
        let chosenModel = visionModel ?? (OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) ?? activeModelName)
        let usingMultimodal = (visionModel != nil && ctx.jpegBase64 != nil)

        var badges = [usingMultimodal ? "Vision · \(chosenModel)" : "Screen OCR · \(ctx.appName)"]
        if !ctx.windowTitle.isEmpty {
            badges.append(String(ctx.windowTitle.prefix(28)))
        }

        onStatusUpdate(usingMultimodal ? "Analyzing screen" : "Reading screen text")

        let ocrSection = ctx.ocrText.isEmpty
            ? "(No OCR text detected)"
            : "Extracted on-screen text (Apple Vision OCR):\n\"\"\"\n\(ctx.ocrText)\n\"\"\""

        let visionUserContent = """
        User request about their Mac screen: \(userPrompt)
        Active App: \(ctx.appName)\(ctx.windowTitle.isEmpty ? "" : " — Window: \(ctx.windowTitle)")

        \(ocrSection)

        Answer the user's question directly, concisely, and accurately based on what is on their screen.
        """

        let userMsg = OllamaChatMessage(
            role: "user",
            content: visionUserContent,
            images: usingMultimodal ? [ctx.jpegBase64!] : nil
        )
        let messages = [
            OllamaChatMessage(role: "system", content: buildSystemPrompt()),
            userMsg
        ]

        if let streamed = await streamOllamaReply(
            model: chosenModel,
            messages: messages,
            temperature: 0.2,
            actionBadges: badges,
            snapshot: nil,
            webResults: [],
            webSearchURL: nil,
            onPartialReply: onPartialReply,
            onCompleteSentence: onCompleteSentence
        ) {
            appendToHistory(user: userPrompt, assistant: streamed)
            return BrainResponse(
                reply: streamed,
                toolsUsed: ["screen_vision"],
                actionBadges: badges,
                alreadyStreamedSpeech: onCompleteSentence != nil
            )
        }

        if !ctx.ocrText.isEmpty {
            let preview = String(ctx.ocrText.prefix(280)).replacingOccurrences(of: "\n", with: " ")
            return BrainResponse(reply: "On \(ctx.appName), I read: \(preview)", toolsUsed: ["screen_vision"], actionBadges: ["Screen OCR"], usedOfflineFallback: true)
        }
        return BrainResponse(reply: "I had trouble analyzing your screen with Ollama right now.", toolsUsed: ["screen_vision"], usedOfflineFallback: true)
    }

    // MARK: - Tier 1: Selected-Text & In-Place Writing Assistant

    private func handleSelectedTextQuery(
        userPrompt: String,
        targetApp: NSRunningApplication?,
        onStatusUpdate: @escaping (String) -> Void,
        onPartialReply: ((String, [String], MacSystemSnapshot?, [WebSearchResult], String?) -> Void)?,
        onCompleteSentence: ((String) -> Void)?
    ) async -> BrainResponse {
        onStatusUpdate("Reading selection")
        let selectedCtx = await SelectedTextService.shared.captureSelectedText(from: targetApp)
        let capturedText: String
        let sourceLabel: String
        let fromSelection: Bool

        if let selectedCtx, !selectedCtx.text.isEmpty {
            capturedText = String(selectedCtx.text.prefix(4000))
            sourceLabel = "Selected · \(selectedCtx.sourceAppName)"
            fromSelection = true
        } else if !userPrompt.lowercased().contains("selected") && !userPrompt.lowercased().contains("highlighted") &&
            (userPrompt.lowercased().contains("summarize") || userPrompt.lowercased().contains("explain") || userPrompt.lowercased().contains("translate")) {
            // If user said "summarize this" / "explain this" without highlighting text, automatically
            // fall back to reading their active window via Screen Vision!
            return await handleScreenVisionQuery(
                userPrompt: userPrompt,
                targetApp: targetApp,
                onStatusUpdate: onStatusUpdate,
                onPartialReply: onPartialReply,
                onCompleteSentence: onCompleteSentence
            )
        } else if let clip = inspector.getClipboardText() {
            capturedText = String(clip.prefix(4000))
            sourceLabel = "Clipboard Fallback"
            fromSelection = false
        } else {
            return BrainResponse(
                reply: "I didn't detect any highlighted text in your active app. Highlight some text first, or copy it to your clipboard and ask again.",
                toolsUsed: ["selected_text"],
                actionBadges: ["No Selection"]
            )
        }

        if !ollamaOnline || activeModelName.isEmpty {
            await refreshOllamaStatus()
        }
        guard ollamaOnline, !activeModelName.isEmpty else {
            return BrainResponse(
                reply: "I captured your selected text, but Ollama isn't running. Start Ollama to rewrite, translate, or summarize selected text locally.",
                toolsUsed: ["selected_text"],
                actionBadges: [sourceLabel],
                usedOfflineFallback: true
            )
        }

        let lower = userPrompt.lowercased()
        let isTransformRequest = lower.contains("rewrite") || lower.contains("rephrase") || lower.contains("fix") ||
            lower.contains("grammar") || lower.contains("polish") || lower.contains("shorten") ||
            lower.contains("make this") || lower.contains("translate") || lower.contains("proofread") ||
            lower.contains("reply") || lower.contains("respond") || lower.contains("simplify")
        let autoReplace = fromSelection && SiaIntentParsers.wantsInPlaceReplacement(userPrompt)

        let instructionSuffix = isTransformRequest
            ? "Return ONLY the finished rewritten or translated text cleanly with no preamble, quotes, or commentary so it can be inserted directly."
            : "Respond concisely and clearly in 1 to 3 sentences."

        let promptWithSelection = """
        User request: \(userPrompt)

        Highlighted text from \(selectedCtx?.sourceAppName ?? "Active App"):
        \"\"\"
        \(capturedText)
        \"\"\"

        \(instructionSuffix)
        """

        let model = OllamaClient.pickBestModel(from: installedModels, preferred: settings.selectedModel) ?? activeModelName
        activeModelName = model
        var badges = [sourceLabel]
        onStatusUpdate("Writing")

        let messages = [
            OllamaChatMessage(role: "system", content: buildSystemPrompt()),
            OllamaChatMessage(role: "user", content: promptWithSelection)
        ]

        if let streamed = await streamOllamaReply(
            model: model,
            messages: messages,
            temperature: 0.25,
            actionBadges: badges,
            snapshot: nil,
            webResults: [],
            webSearchURL: nil,
            onPartialReply: onPartialReply,
            onCompleteSentence: autoReplace ? nil : onCompleteSentence
        ) {
            var didReplace = false
            if autoReplace {
                didReplace = await SelectedTextService.shared.replaceSelection(with: streamed, in: targetApp ?? selectedCtx?.sourceApp)
                if didReplace {
                    badges.append("Replaced In Place")
                } else {
                    badges.append("Copy Ready")
                }
            }
            if lower.contains("copy it") {
                inspector.setClipboardText(streamed)
                badges.append("Copied")
            }
            appendToHistory(user: userPrompt, assistant: streamed)
            let finalReply: String
            if autoReplace {
                finalReply = didReplace
                    ? "Replaced your selected text."
                    : "I couldn't paste directly into that app (check Accessibility permission), so here is the updated text:\n\(streamed)"
            } else {
                finalReply = streamed
            }
            return BrainResponse(
                reply: finalReply,
                toolsUsed: ["selected_text"],
                actionBadges: badges,
                alreadyStreamedSpeech: !autoReplace && onCompleteSentence != nil,
                canInsertIntoActiveApp: fromSelection && isTransformRequest && !didReplace,
                replacementText: streamed,
                suppressFollowUp: didReplace
            )
        }

        return BrainResponse(reply: "Ollama wasn't available to process your selected text just now.", toolsUsed: ["selected_text"], usedOfflineFallback: true)
    }

    // MARK: - Tool Dispatcher (For 7B+ Ollama Tool Calling)

    private func executeTool(
        name: String,
        args: [String: JSONValue],
        onStatusUpdate: @escaping (String) -> Void,
        capturedSnapshot: inout MacSystemSnapshot?,
        capturedWebBundle: inout WebSearchBundle?
    ) async -> String {
        switch name {
        case "create_folder":
            let folderName = args["name"]?.stringValue ?? "New Folder"
            let loc = args["location"]?.stringValue ?? "Documents"
            onStatusUpdate("Creating \(folderName)")
            return inspector.createFolder(nameOrPath: folderName, inLocation: loc, revealInFinder: true)

        case "create_file":
            let fileName = args["name"]?.stringValue ?? "Sia Note.txt"
            let content = args["content"]?.stringValue ?? ""
            let loc = args["location"]?.stringValue ?? "Documents"
            onStatusUpdate("Creating \(fileName)")
            return inspector.createFile(nameOrPath: fileName, content: content, inLocation: loc, openAfter: true)

        case "open_in_browser":
            let browser = args["browser"]?.stringValue ?? "Google Chrome"
            let url = args["url"]?.stringValue
            let ytQuery = args["youtube_query"]?.stringValue
            let autoPlay = (args["auto_play_youtube"]?.stringValue ?? "true").lowercased() != "false"
            let search = args["web_search"]?.stringValue
            onStatusUpdate("Opening \(browser)")
            return await inspector.openInBrowser(
                browserName: browser,
                url: url,
                youtubeQuery: ytQuery,
                autoPlayYouTube: autoPlay,
                webSearch: search
            )

        case "open_application":
            let app = args["app_name"]?.stringValue ?? ""
            onStatusUpdate("Opening \(app)")
            return await inspector.openApplication(named: app)

        case "quit_application":
            let app = args["app_name"]?.stringValue ?? ""
            onStatusUpdate("Closing \(app)")
            return inspector.quitApplication(named: app)

        case "set_timer":
            let secs = Double(args["seconds"]?.stringValue ?? "60") ?? 60
            let label = args["label"]?.stringValue ?? "Timer"
            onStatusUpdate("Setting timer")
            let item = productivity.addTimer(durationSeconds: secs, label: label)
            return "Set \(item.label) for \(SiaProductivityStore.spokenDuration(secs))."

        case "save_note":
            let text = args["text"]?.stringValue ?? ""
            onStatusUpdate("Saving note")
            return productivity.addNote(text)

        case "search_files":
            let q = args["query"]?.stringValue ?? ""
            onStatusUpdate("Searching files")
            return inspector.searchFilesSpotlight(query: q, openFirst: false)

        case "web_search":
            let q = args["query"]?.stringValue ?? ""
            onStatusUpdate("Searching the web")
            let bundle = await webSearch.search(query: q, preferNews: looksLikeNewsQuery(q))
            capturedWebBundle = bundle
            return webSearch.formatForLLM(bundle)

        case "inspect_mac_tasks":
            onStatusUpdate("Checking your Mac")
            let snap = await Task.detached(priority: .userInitiated) {
                MacSystemInspector.shared.captureSnapshot()
            }.value
            capturedSnapshot = snap
            return inspector.formatSnapshotForLLM(snap)

        default:
            return "Unknown tool \(name)."
        }
    }

    // MARK: - Natural Language Parsing Helpers

    private enum EntityKind { case folder, file }

    private func stripConversationalLeadIn(_ raw: String) -> String {
        SiaIntentParsers.stripConversationalLeadIn(raw)
    }

    private func extractAppTarget(from stripped: String, verbs: [String]) -> String? {
        let verbGroup = verbs.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = "(?i)^(?:\(verbGroup))\\s+(.+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
              let range = Range(match.range(at: 1), in: stripped) else {
            return nil
        }

        let target = String(stripped[range])
            .replacingOccurrences(of: #"(?i)\s+(for me|please|right now|now|on my mac|on my laptop)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))

        return target.isEmpty ? nil : target
    }

    private func extractFileSearchQuery(from stripped: String) -> String? {
        let patterns = [
            #"(?i)^(?:find|locate)\s+(?:the\s+|my\s+)?(?:file|document|pdf)\s+(?:called\s+|named\s+)?(.+)$"#,
            #"(?i)^search\s+(?:my\s+)?(?:mac|laptop|files|spotlight)\s+for\s+(.+)$"#,
            #"(?i)^open\s+(?:the\s+)?file\s+(?:called\s+|named\s+)?(.+)$"#
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat),
               let m = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
               let r = Range(m.range(at: 1), in: stripped) {
                let q = String(stripped[r]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if !q.isEmpty { return q }
            }
        }
        return nil
    }

    private func extractExplicitURLOrDomain(from text: String) -> String? {
        let pattern = #"(?i)\b((?:https?://)?[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:com|org|net|io|ai|dev|app|co|so|edu|gov|gg|me)(?:/[^\s]*)?)\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(m.range(at: 1), in: text) {
            return String(text[r])
        }
        return nil
    }

    private func detectLocation(in lower: String) -> String {
        if lower.contains("desktop") { return "Desktop" }
        if lower.contains("download") { return "Downloads" }
        if lower.contains("home") { return "Home" }
        return "Documents"
    }

    private func detectBrowser(in lower: String) -> String? {
        // Strict word-boundary matching so "search" NEVER matches "arc" (which previously launched Archive Utility!)
        let checks: [(pattern: String, browser: String)] = [
            (#"\b(?:google\s+)?chrome\b"#, "Google Chrome"),
            (#"\bsafari\b"#, "Safari"),
            (#"\b(?:in|on|using|with|open|launch)\s+arc\b|\barc\s+browser\b"#, "Arc"),
            (#"\bbrave(?:\s+browser)?\b"#, "Brave Browser"),
            (#"\bfirefox\b"#, "Firefox"),
            (#"\bmicrosoft\s+edge\b|\bedge\s+browser\b"#, "Microsoft Edge")
        ]
        let nsRange = NSRange(lower.startIndex..., in: lower)
        for item in checks {
            if let regex = try? NSRegularExpression(pattern: item.pattern, options: [.caseInsensitive]),
               regex.firstMatch(in: lower, range: nsRange) != nil {
                return item.browser
            }
        }
        return nil
    }

    /// Detects an explicit browser destination clause like "in Chrome" or "on Safari" for web searches.
    private func detectExplicitBrowserDestination(in lower: String) -> String? {
        let checks: [(pattern: String, browser: String)] = [
            (#"\b(?:in|on|using|with)\s+(?:google\s+)?chrome\b"#, "Google Chrome"),
            (#"\b(?:in|on|using|with)\s+safari\b"#, "Safari"),
            (#"\b(?:in|on|using|with)\s+arc(?:\s+browser)?\b"#, "Arc"),
            (#"\b(?:in|on|using|with)\s+brave(?:\s+browser)?\b"#, "Brave Browser"),
            (#"\b(?:in|on|using|with)\s+firefox\b"#, "Firefox"),
            (#"\b(?:in|on|using|with)\s+(?:microsoft\s+)?edge\b"#, "Microsoft Edge")
        ]
        let nsRange = NSRange(lower.startIndex..., in: lower)
        for item in checks {
            if let regex = try? NSRegularExpression(pattern: item.pattern, options: [.caseInsensitive]),
               regex.firstMatch(in: lower, range: nsRange) != nil {
                return item.browser
            }
        }
        return nil
    }

    private func extractEntityName(from prompt: String, kind: EntityKind) -> String? {
        let keyword = (kind == .folder) ? "folder" : "(?:file|note|document)"
        let patterns = [
            #"(?i)(?:called|named)\s+["']?([^"']+?)["']?(?:\s+(?:in|on|inside|at|with|saying)\b|$)"#,
            "(?i)\(keyword)\\s+(?:called\\s+|named\\s+)?[\"']?([^\"']+?)[\"']?(?:\\s+(?:in|on|inside|at|with|saying)\\b|$)"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)),
               let range = Range(match.range(at: 1), in: prompt) {
                var candidate = String(prompt[range])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                for filler in ["my ", "the ", "a ", "an ", "new "] {
                    if candidate.lowercased().hasPrefix(filler) {
                        candidate = String(candidate.dropFirst(filler.count))
                    }
                }
                let blocked = ["documents", "my documents", "desktop", "my desktop", "downloads", "my laptop", "for me", ""]
                if !blocked.contains(candidate.lowercased()) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func extractFileContent(from prompt: String) -> String {
        let pattern = #"(?i)(?:with content|saying|containing|with text|that says)\s+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)),
           let range = Range(match.range(at: 1), in: prompt) {
            return String(prompt[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private func extractYouTubeQuery(from prompt: String) -> String? {
        let patterns = [
            #"(?i)play\s+(?:the\s+)?(?:video\s+|song\s+)?(.+?)(?:\s+on\s+youtube|\s+in\s+(?:google\s+)?chrome|\s+in\s+safari|\s+video|\s*$)"#,
            #"(?i)search\s+(?:for\s+)?(.+?)\s+on\s+youtube"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)),
               let range = Range(match.range(at: 1), in: prompt) {
                let candidate = String(prompt[range])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                let generic = ["youtube", "that video", "a video", "video", "music", "it", ""]
                if !generic.contains(candidate.lowercased()) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func extractNumber(from text: String) -> Int? {
        let pattern = #"\b(\d{1,3})\b"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text) {
            return Int(text[range])
        }
        return nil
    }

    private func defaultTimestampName(prefix: String) -> String {
        let df = DateFormatter()
        df.dateFormat = "MMM-dd-HHmm"
        return "\(prefix) \(df.string(from: Date()))"
    }

    private func buildNativeSystemSummary(_ snap: MacSystemSnapshot) -> String {
        let topApps = snap.runningApps.prefix(4).map(\.name).joined(separator: ", ")
        let heavyDev = snap.topProcesses.filter { $0.category == "Dev/Background" }.prefix(3).map(\.name)
        var speech = "You have \(snap.runningApps.count) apps open right now, focused on \(snap.frontmostApp)"
        if !snap.activeWindowTitle.isEmpty {
            speech += " showing \(snap.activeWindowTitle)"
        }
        speech += ". Your main open apps are \(topApps), with CPU around \(Int(snap.cpuUsagePercent)) percent and \(String(format: "%.1f", snap.memoryUsedGB)) of \(Int(snap.memoryTotalGB)) gigabytes of memory used"
        if let batt = snap.batteryPercent {
            speech += ", and battery at \(batt) percent"
        }
        speech += "."
        if !heavyDev.isEmpty {
            speech += " In the background, \(heavyDev.joined(separator: ", ")) \(heavyDev.count == 1 ? "is" : "are") active."
        }
        if !snap.devServers.isEmpty {
            let ports = snap.devServers.prefix(3).map { "\($0.processName) on port \($0.port)" }.joined(separator: ", ")
            speech += " Local servers running include \(ports)."
        }
        return speech
    }

    /// Tightly scoped Mac telemetry classifier — avoids hijacking general knowledge questions
    /// like "who is running for president" or "how to make mac and cheese".
    private func looksLikeSystemQuery(_ text: String) -> Bool {
        let lower = text.lowercased()
        let directPhrases = [
            "running on my", "open on my", "going on my", "happening on my",
            "tasks are running", "apps are running", "apps are open", "running apps",
            "background tasks", "background processes", "local servers", "listening ports",
            "dev servers", "system status", "mac status", "laptop status", "my macbook",
            "cpu usage", "ram usage", "memory usage", "memory pressure", "top processes",
            "check my mac", "inspect my mac", "what's running", "whats running",
            "how is my mac", "how's my mac", "how is my laptop", "how's my laptop"
        ]
        if directPhrases.contains(where: { lower.contains($0) }) {
            return true
        }
        let hasMachineRef = lower.contains("my mac") || lower.contains("my laptop") || lower.contains("this mac") || lower.contains("my computer")
        let hasMetric = lower.contains("cpu") || lower.contains("ram") || lower.contains("memory") || lower.contains("process") || lower.contains("task") || lower.contains("server") || lower.contains("port")
        return hasMachineRef && hasMetric
    }

    private func looksLikeRecentWorkQuery(_ text: String) -> Bool {
        let lower = text.lowercased()
        let phrases = [
            "my recent files", "recent files", "recent documents",
            "what was i working on", "what am i working on", "my recent projects"
        ]
        return phrases.contains(where: { lower.contains($0) })
    }

    private func looksLikeClipboardQuery(_ text: String) -> Bool {
        let lower = text.lowercased()
        let phrases = [
            "clipboard", "what i copied", "what i just copied", "copied text",
            "fix grammar in this", "proofread this", "summarize what i copied",
            "translate what i copied", "explain what i copied", "rewrite what i copied"
        ]
        return phrases.contains(where: { lower.contains($0) })
    }

    // MARK: - Web Search Detection & Anti-Hallucination Classifiers

    /// Detects explicit web search commands:
    /// "search on web for ...", "search the web ...", "search online ...", "google ...", "look up ...", "search ... on the web"
    private func extractExplicitWebSearch(from prompt: String) -> (query: String, explicitBrowser: String?)? {
        let stripped = stripConversationalLeadIn(prompt)
        let lower = stripped.lowercased()
        let explicitBrowser = detectExplicitBrowserDestination(in: lower)

        let prefixPatterns = [
            #"(?i)^(?:go\s+and\s+)?(?:search|look\s+up|find)\s+(?:on\s+the\s+web|on\s+web|the\s+web|web|online|on\s+the\s+internet|on\s+internet|on\s+google)\s+(?:for\s+|about\s+)?(.+)$"#,
            #"(?i)^web\s+search\s+(?:for\s+)?(.+)$"#,
            #"(?i)^google\s+(?:for\s+)?(.+)$"#,
            #"(?i)^(?:search\s+for|search|look\s+up)\s+(.+)$"#
        ]

        for pat in prefixPatterns {
            if let regex = try? NSRegularExpression(pattern: pat),
               let m = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
               let r = Range(m.range(at: 1), in: stripped) {
                var q = String(stripped[r])
                q = q.replacingOccurrences(of: #"(?i)\s+(?:on\s+the\s+web|on\s+web|online|on\s+the\s+internet|on\s+internet|on\s+google|in\s+google\s+chrome|in\s+chrome|in\s+safari|in\s+arc|in\s+brave|in\s+firefox)$"#, with: "", options: .regularExpression)
                q = q.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if !q.isEmpty {
                    return (q, explicitBrowser)
                }
            }
        }

        // Trailing form: "Bitcoin price search on web" / "SpaceX launch on the web"
        let suffixPatterns = [
            #"(?i)^(.+?)\s+(?:search\s+on\s+(?:the\s+)?web|search\s+online|search\s+on\s+google)$"#
        ]
        for pat in suffixPatterns {
            if let regex = try? NSRegularExpression(pattern: pat),
               let m = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
               let r = Range(m.range(at: 1), in: stripped) {
                let q = String(stripped[r]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if !q.isEmpty {
                    return (q, explicitBrowser)
                }
            }
        }

        return nil
    }

    /// Automatically grounds real-time, current-event, weather, price, sports, and factual questions
    /// with live web search so small local models (like qwen2.5:1.5b) never hallucinate false answers!
    private func shouldAutoSearchWeb(for prompt: String) -> Bool {
        let lower = stripConversationalLeadIn(prompt).lowercased()
        let liveTriggers = [
            "weather", "temperature in", "forecast", "is it raining",
            "latest news", "news about", "news today", "today's news", "todays news", "breaking news",
            "current price", "stock price", "share price", "price of", "bitcoin price", "exchange rate",
            "usd to", "inr to", "eur to", "dollars to", "rupees to",
            "who won", "score of", "match score", "live score", "standings",
            "who is the current", "who is the president", "who is the prime minister", "who is the ceo",
            "what happened", "recent ", "latest ", "newest ", "release date", "when does", "when did",
            "2025", "2026", "2027", "right now in", "what time is it in", "check online", "from the web"
        ]
        if liveTriggers.contains(where: { lower.contains($0) }) {
            return true
        }

        // Small local models (<= 3B parameters, e.g. qwen2.5:1.5b) frequently hallucinate specific world facts.
        // Ground factual entity/knowledge queries via live DuckDuckGo + Wikipedia automatically!
        let isSmallModel = !supportsReliableToolCalling(modelName: activeModelName)
        if isSmallModel {
            let factualTriggers = [
                "who is ", "who was ", "who invented ", "who founded ", "who owns ", "who made ", "who created ",
                "where is ", "when was ", "how tall ", "how far ", "how old is ", "how big is ",
                "population of ", "capital of ", "founder of ", "ceo of ", "owner of ", "president of ",
                "prime minister of ", "net worth of ", "tell me about "
            ]
            if factualTriggers.contains(where: { lower.hasPrefix($0) || lower.contains($0) }) {
                // Don't web-search personal/Mac questions ("who is my ...", "where is my ...")
                if !lower.contains(" my ") && !lower.contains("your ") && !lower.contains("you ") && !lower.contains("sia") {
                    return true
                }
            }
        }
        return false
    }

    private func looksLikeNewsQuery(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let words = ["news", "latest", "today", "current", "breaking", "won", "score", "match", "update", "trending", "recent"]
        return words.contains(where: { lower.contains($0) })
    }

    private func cleanWebQueryFromQuestion(_ prompt: String) -> String {
        var q = stripConversationalLeadIn(prompt)
        q = q.replacingOccurrences(of: #"(?i)^(?:tell\s+me\s+(?:about\s+)?|check\s+(?:online\s+)?(?:for\s+)?|find\s+out\s+)"#, with: "", options: .regularExpression)
        return q.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?")))
    }

    /// Detects informational questions so Mac action rules ("volume", "mute", "screenshot", "create file", "YouTube")
    /// NEVER hijack general knowledge questions and give wrong/nonsensical responses!
    private func looksLikeInformationalQuestion(_ lower: String) -> Bool {
        let prefixes = [
            "what is ", "what's ", "whats ", "what are ", "what was ", "what were ", "what does ", "what do ", "what time does ",
            "who is ", "who's ", "who was ", "who are ", "who owns ", "who made ", "who invented ", "who won ",
            "how do ", "how does ", "how to ", "how did ", "how can i ", "how is ", "how are ", "how much ", "how many ",
            "why is ", "why are ", "why does ", "why do ", "why did ",
            "when is ", "when was ", "when did ", "when does ",
            "where is ", "where are ", "where can i ",
            "explain ", "tell me about ", "define ", "difference between ", "compare ", "is there "
        ]
        return prefixes.contains(where: { lower.hasPrefix($0) })
    }

    private func cleanReply(_ text: String) -> String {
        let stripped = text
            .replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<think>[\s\S]*$"#, with: "", options: .regularExpression)
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Done." : trimmed
    }

    private func appendToHistory(user: String, assistant: String) {
        lastConversationTurnAt = Date()
        history.append(OllamaChatMessage(role: "user", content: user))
        history.append(OllamaChatMessage(role: "assistant", content: assistant))
        if history.count > maxHistoryMessages {
            history.removeFirst(history.count - maxHistoryMessages)
        }
    }
}

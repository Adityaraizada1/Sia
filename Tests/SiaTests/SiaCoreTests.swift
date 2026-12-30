import XCTest
@testable import Sia

final class SiaCoreTests: XCTestCase {

    // MARK: - SafeMathEvaluator Tests

    func testSafeMathEvaluatorPrecedenceAndParentheses() {
        XCTAssertEqual(SafeMathEvaluator.evaluate("2 + 3 * 4"), 14)
        XCTAssertEqual(SafeMathEvaluator.evaluate("(2 + 3) * 4"), 20)
        XCTAssertEqual(SafeMathEvaluator.evaluate("2 ^ 3 ^ 2"), 512) // right-associative power
        XCTAssertEqual(SafeMathEvaluator.evaluate("-10 + 25.5"), 15.5)
        XCTAssertEqual(SafeMathEvaluator.evaluate("1200 / 15"), 80)
    }

    func testSafeMathEvaluatorRejectsInvalidOrDivideByZero() {
        XCTAssertNil(SafeMathEvaluator.evaluate("10 / 0"))
        XCTAssertNil(SafeMathEvaluator.evaluate("(2 + 3"))
        XCTAssertNil(SafeMathEvaluator.evaluate("2 + * 3"))
        XCTAssertNil(SafeMathEvaluator.evaluate(""))
    }

    // MARK: - Wake-Phrase Boundary Safety Tests

    func testWakePhraseWordBoundarySafety() {
        let variants = ["hey sia", "sia"]

        // Substrings inside real words must NEVER false-trigger
        XCTAssertNil(SiaIntentParsers.matchWakePhrase(in: "I traveled across Asia last summer", variants: variants))
        XCTAssertNil(SiaIntentParsers.matchWakePhrase(in: "He suffered from amnesia and fantasia", variants: variants))

        // Direct wake & one-shot command MUST trigger cleanly
        let direct = SiaIntentParsers.matchWakePhrase(in: "Sia", variants: variants)
        XCTAssertEqual(direct?.remainder, "")

        let oneShot = SiaIntentParsers.matchWakePhrase(in: "Hey Sia, open Spotify and play jazz", variants: variants)
        XCTAssertEqual(oneShot?.remainder, "open spotify and play jazz")
    }

    // MARK: - Timer Parser Tests

    func testTimerDurationAndLabelParsing() {
        let t1 = SiaIntentParsers.parseTimerDurationAndLabel(from: "Set a timer for 5 minutes")
        XCTAssertEqual(t1?.seconds, 300)
        XCTAssertEqual(t1?.label, "Timer")

        let t2 = SiaIntentParsers.parseTimerDurationAndLabel(from: "Remind me in 1 hour 30 minutes to stretch")
        XCTAssertEqual(t2?.seconds, 5400)
        XCTAssertEqual(t2?.label, "stretch")

        let t3 = SiaIntentParsers.parseTimerDurationAndLabel(from: "Set a half an hour timer called Deep Work")
        XCTAssertEqual(t3?.seconds, 1800)
        XCTAssertEqual(t3?.label, "Deep Work")
    }

    // MARK: - Screen Vision Classifier Tests

    func testScreenVisionClassifier() {
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Hey Sia, look at my screen and explain this error"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Summarize this page"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Summarize the window"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Summarize the article"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Summarize the current page"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("What is this article about?"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Explain the code in this window"))
        XCTAssertTrue(SiaIntentParsers.looksLikeScreenVisionQuery("Extract text from my screen"))
        XCTAssertTrue(SiaIntentParsers.wantsScreenOCRCopyOnly("Copy text from my screen"))

        // Explicit screenshot capture & notes must NOT be hijacked by Vision Q&A
        XCTAssertFalse(SiaIntentParsers.looksLikeScreenVisionQuery("Take a screenshot"))
        XCTAssertFalse(SiaIntentParsers.looksLikeScreenVisionQuery("Capture my screen"))
        XCTAssertFalse(SiaIntentParsers.looksLikeScreenVisionQuery("Read my notes"))
    }

    // MARK: - Voice Dismiss Command Tests

    func testVoiceDismissCommands() {
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("close"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("close the popup"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("close pop up"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("dismiss"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("stop listening"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("never mind"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("that's all"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("thanks Sia"))
        XCTAssertTrue(SiaIntentParsers.isVoiceDismissCommand("bye"))

        // Closing another app must NOT be treated as dismissing Sia
        XCTAssertFalse(SiaIntentParsers.isVoiceDismissCommand("close Spotify"))
        XCTAssertFalse(SiaIntentParsers.isVoiceDismissCommand("close Google Chrome"))
        XCTAssertFalse(SiaIntentParsers.isVoiceDismissCommand("summarize the article"))
    }

    // MARK: - Selected-Text Assistant Tests

    func testSelectedTextClassifier() {
        XCTAssertTrue(SiaIntentParsers.looksLikeSelectedTextQuery("Rewrite this more professionally"))
        XCTAssertTrue(SiaIntentParsers.looksLikeSelectedTextQuery("Fix grammar in what I selected"))
        XCTAssertTrue(SiaIntentParsers.looksLikeSelectedTextQuery("Translate this paragraph to Spanish"))
        XCTAssertTrue(SiaIntentParsers.wantsInPlaceReplacement("Fix grammar in what I selected and replace it"))

        // Clipboard commands stay on clipboard path
        XCTAssertFalse(SiaIntentParsers.looksLikeSelectedTextQuery("Summarize what I copied to my clipboard"))
    }

    // MARK: - Apple Ecosystem Intent Parser Tests

    func testAppleCalendarAndRemindersIntents() {
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "What's on my calendar today?"),
            .readCalendar(.today)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "What is my schedule tomorrow?"),
            .readCalendar(.tomorrow)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "What's my next meeting?"),
            .readCalendar(.nextEvent)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Show my Apple Reminders"),
            .readReminders(dueTodayOnly: false)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Add buy coffee beans to my reminders"),
            .createReminder(title: "buy coffee beans", dueDate: nil)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Remind me to buy milk"),
            .createReminder(title: "buy milk", dueDate: nil)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Save to Apple Notes call Alex about the release"),
            .saveToAppleNotes(text: "call Alex about the release")
        )

        // Relative countdown ("remind me in 10 minutes") must stay with Sia's instant countdown timers
        XCTAssertNil(SiaIntentParsers.parseAppleEcosystemIntent(from: "Remind me in 10 minutes to take a break"))

        // Creating a dated calendar event
        if case .createCalendarEvent(let title, _, let duration) =
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Schedule a meeting called Design Review tomorrow at 3 PM for 45 minutes") {
            XCTAssertEqual(title, "Design Review")
            XCTAssertEqual(duration, 45)
        } else {
            XCTFail("Expected createCalendarEvent intent")
        }
    }

    // MARK: - Confirmation & Vision Model Selection Tests

    func testDestructiveConfirmations() {
        XCTAssertTrue(SiaIntentParsers.isAffirmativeConfirmation("Yes, go ahead"))
        XCTAssertTrue(SiaIntentParsers.isAffirmativeConfirmation("confirm"))
        XCTAssertTrue(SiaIntentParsers.isNegativeConfirmation("No, cancel"))
        XCTAssertFalse(SiaIntentParsers.isAffirmativeConfirmation("Open Safari"))
    }

    func testVisionModelPicker() {
        XCTAssertNil(OllamaClient.pickBestVisionModel(from: ["qwen2.5:1.5b", "gemma3:1b", "llama3.2:3b"]))
        XCTAssertEqual(
            OllamaClient.pickBestVisionModel(from: ["qwen2.5:7b", "qwen2.5vl:7b", "gemma3:4b"]),
            "qwen2.5vl:7b"
        )
        XCTAssertEqual(
            OllamaClient.pickBestVisionModel(from: ["qwen2.5:7b", "gemma3:4b"]),
            "gemma3:4b"
        )
        XCTAssertEqual(
            OllamaClient.pickBestVisionModel(from: ["qwen2.5:7b", "llava:latest"], preferred: "llava:latest"),
            "llava:latest"
        )
    }

    // MARK: - Bug-Fix Regression Tests

    func testBugFixTimerAndReminderParsing() {
        let coffee = SiaIntentParsers.parseTimerDurationAndLabel(from: "Set a timer for coffee for 5 minutes")
        XCTAssertEqual(coffee?.seconds, 300)
        XCTAssertEqual(coffee?.label, "coffee")

        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Add a reminder to buy milk"),
            .createReminder(title: "buy milk", dueDate: nil)
        )
        XCTAssertEqual(
            SiaIntentParsers.parseAppleEcosystemIntent(from: "Mark buy milk reminder as done"),
            .completeReminder(query: "buy milk")
        )

        // Selected-text editing of "this email" / "this code" should not be hijacked by Screen Vision
        XCTAssertTrue(SiaIntentParsers.looksLikeSelectedTextQuery("Translate this code to Python"))
        XCTAssertFalse(SiaIntentParsers.looksLikeScreenVisionQuery("Translate this code to Python"))
    }

    func testOllamaNullContentAndRecursiveJSONValueDecoding() throws {
        let rawJSON = """
        {
          "message": {
            "role": "assistant",
            "content": null,
            "tool_calls": [
              {
                "function": {
                  "name": "press_hotkey",
                  "arguments": {
                    "state_id": "obs_1_abcd1234",
                    "keys": ["cmd", "t"],
                    "meta": { "retry": false, "count": 2 }
                  }
                }
              }
            ]
          },
          "done": true
        }
        """
        let decoded = try JSONDecoder().decode(OllamaChatResponse.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(decoded.message.content, "")
        let call = try XCTUnwrap(decoded.message.toolCalls?.first)
        XCTAssertEqual(call.function.name, "press_hotkey")
        let keys = call.function.arguments?["keys"]?.arrayValue?.compactMap(\.stringValue)
        XCTAssertEqual(keys, ["cmd", "t"])
        let meta = call.function.arguments?["meta"]?.objectValue
        XCTAssertEqual(meta?["retry"]?.boolValue, false)
        XCTAssertEqual(meta?["count"]?.intValue, 2)
    }

    // MARK: - NOCA-Style Computer-Use Classifier & Safety Policy Tests

    func testComputerUseTaskClassifier() {
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Click the Submit button"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("List my browser tabs"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Close the current tab"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Check git status in my project"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("List files in Downloads"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Scroll down"))

        // Pure factual questions must stay out of Computer-Use Agent
        XCTAssertFalse(SiaIntentParsers.looksLikeComputerUseTask("What is the capital of France?"))
        XCTAssertFalse(SiaIntentParsers.looksLikeComputerUseTask("Who is the CEO of NVIDIA?"))
    }

    func testNocaShellRiskClassification() {
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("ls -la ~/Downloads").risk, .readOnly)
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("git status").risk, .readOnly)
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("git log -n 5").risk, .readOnly)

        // Mutating, chained, piped, or destructive commands MUST require exact-call approval
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("rm -rf ~/Downloads/old").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("ls && rm foo.txt").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("echo hi > out.txt").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("git push origin main").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyShellCommand("find . -name '*.tmp' -delete").risk, .requiresApproval)
    }

    func testNocaUIElementRiskAndEvidenceGatedCompletion() {
        XCTAssertEqual(NocaSafetyPolicy.classifyElementClick(title: "Send", role: "Button").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyElementClick(title: "Delete Account", role: "Button").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyElementClick(title: "Pay Now", role: "Button").risk, .requiresApproval)
        XCTAssertEqual(NocaSafetyPolicy.classifyElementClick(title: "Settings", role: "Button").risk, .safeMutation)

        // Evidence-gated completion rejects unverified completion with empty ledger
        let rejected = NocaSafetyPolicy.validateEvidenceGatedCompletion(
            citedObservationIDs: ["fake_obs"],
            ledger: [],
            summary: "All done!"
        )
        XCTAssertFalse(rejected.satisfied)

        // Accepts completion citing a real recorded observation from the ledger
        let evidence = AgentEvidenceRecord(
            stepIndex: 1,
            observationID: "obs_2_deadbeef",
            controller: "computer",
            toolName: "observe_screen",
            summary: "Observed Chrome",
            succeeded: true,
            evidenceSnippet: "Tab closed",
            timestamp: Date()
        )
        let accepted = NocaSafetyPolicy.validateEvidenceGatedCompletion(
            citedObservationIDs: ["obs_2_deadbeef"],
            ledger: [evidence],
            summary: "Closed the requested tab."
        )
        XCTAssertTrue(accepted.satisfied)
        XCTAssertEqual(accepted.citedObservationIDs, ["obs_2_deadbeef"])

        // Must REJECT completion if the last real action failed (even if initial observe_screen succeeded!)
        let failedAction = AgentEvidenceRecord(
            stepIndex: 1,
            observationID: "obs_3_33f07508",
            controller: "computer",
            toolName: "type_text",
            summary: "Typing text",
            succeeded: false,
            evidenceSnippet: "STALE_STATE",
            timestamp: Date()
        )
        let rejectedAfterFail = NocaSafetyPolicy.validateEvidenceGatedCompletion(
            citedObservationIDs: ["obs_2_deadbeef"],
            ledger: [evidence, failedAction],
            summary: "Successfully typed hello world!"
        )
        XCTAssertFalse(rejectedAfterFail.satisfied)
    }

    func testRealWorldAgentVoiceAndFallbackParsers() {
        // Real prompts observed in Sia history.json & natural browser commands
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Scroll down the page"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Scroll down pages"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Switch two tab to Google Chrome"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Type hello World in search box"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Press command Te"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Open a new tab"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("New tab"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Reopen closed tab"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Next tab"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Previous tab"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Refresh page"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Go back"))
        XCTAssertTrue(SiaIntentParsers.looksLikeComputerUseTask("Open a private window"))

        XCTAssertEqual(NocaAgentHarness.extractSpokenTabIndex(from: "switch two tab to google chrome"), 2)
        XCTAssertEqual(NocaAgentHarness.extractSpokenTabIndex(from: "go to tab 3"), 3)
        XCTAssertEqual(NocaAgentHarness.parseSpokenHotkey(from: "Press command Te"), ["cmd", "t"])
        XCTAssertEqual(NocaAgentHarness.parseSpokenHotkey(from: "Press command shift t"), ["cmd", "shift", "t"])

        let typed = NocaAgentHarness.parseDirectTypeCommand(from: "Type hello World in search box")
        XCTAssertEqual(typed?.text, "hello World")
        XCTAssertEqual(typed?.fieldHint, "search box")
        XCTAssertEqual(typed?.pressEnter, true)

        // Raw finish_task{...} output from 1.5B models must parse cleanly and never leak JSON
        let rawLeak = #"finish_task{"cited_observation_ids":["obs_2_049eabe8"],"summary":"Successfully scrolled down the page."}"#
        let parsedCall = NocaAgentHarness.parseFallbackToolCall(from: rawLeak)
        XCTAssertEqual(parsedCall?.function.name, "finish_task")
        XCTAssertEqual(parsedCall?.function.arguments?["summary"]?.stringValue, "Successfully scrolled down the page.")
        XCTAssertEqual(NocaAgentHarness.cleanSpokenSummary(rawLeak), "Successfully scrolled down the page.")

        // Hallucinated /Users/sia/Downloads must remap to actual user home directory
        let resolved = NativeTerminalController.shared.resolvePath("/Users/sia/Downloads")
        let expected = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").standardizedFileURL
        XCTAssertEqual(resolved, expected)
    }
}

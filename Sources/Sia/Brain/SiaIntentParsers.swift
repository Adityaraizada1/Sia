import Foundation

/// Modular, pure-Swift intent classifiers and natural-language parsers for Sia.
/// Kept stateless and side-effect free so every heuristic is directly unit-testable.
enum SiaIntentParsers {

    // MARK: - Lead-In Stripping

    static func stripConversationalLeadIn(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let leadInRegex = #"(?i)^(?:hey\s+sia|hi\s+sia|ok\s+sia|okay\s+sia|sia|please|can\s+you|could\s+you|would\s+you|will\s+you|i\s+want\s+you\s+to|i\s+need\s+you\s+to|go\s+ahead\s+and|just|help\s+me)\b[\s,]*"#
        for _ in 0..<4 {
            let next = s.replacingOccurrences(of: leadInRegex, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            if next == s { break }
            s = next
        }
        return s
    }

    // MARK: - Wake Word Word-Boundary Matcher

    struct WakeMatch: Equatable {
        let prefixBeforeRemainder: String
        let remainder: String
    }

    static func normalizeForWake(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func matchWakePhrase(
        in rawText: String,
        variants: [String],
        preferLastOccurrence: Bool = true
    ) -> WakeMatch? {
        let normalized = normalizeForWake(rawText)
        guard !normalized.isEmpty else { return nil }

        let fullRange = NSRange(normalized.startIndex..., in: normalized)
        for phrase in variants {
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
            let pattern = "(?:^|\\s)(\(escaped))(?=\\s|$)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let matches = regex.matches(in: normalized, range: fullRange)
            guard let chosen = preferLastOccurrence ? matches.last : matches.first,
                  let matchRange = Range(chosen.range(at: 1), in: normalized) else {
                continue
            }
            let prefix = String(normalized[..<matchRange.upperBound])
            let trailing = String(normalized[matchRange.upperBound...])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            return WakeMatch(prefixBeforeRemainder: prefix, remainder: trailing)
        }
        return nil
    }

    // MARK: - Timer Duration & Label Parser

    static func parseTimerDurationAndLabel(from prompt: String) -> (seconds: TimeInterval, label: String)? {
        let lower = prompt.lowercased()
            .replacingOccurrences(of: "half an hour", with: "30 minutes")
            .replacingOccurrences(of: "half hour", with: "30 minutes")
            .replacingOccurrences(of: "a minute", with: "1 minute")
            .replacingOccurrences(of: "an hour", with: "1 hour")

        let unitPattern = #"(\d+(?:\.\d+)?)\s*(hours?|hrs?|hr|minutes?|mins?|min|seconds?|secs?|sec)"#
        guard let regex = try? NSRegularExpression(pattern: unitPattern) else { return nil }
        let matches = regex.matches(in: lower, range: NSRange(lower.startIndex..., in: lower))
        guard !matches.isEmpty else { return nil }

        var totalSeconds: TimeInterval = 0
        for m in matches {
            guard let numRange = Range(m.range(at: 1), in: lower),
                  let unitRange = Range(m.range(at: 2), in: lower),
                  let val = Double(lower[numRange]) else { continue }
            let unit = String(lower[unitRange])
            if unit.hasPrefix("h") {
                totalSeconds += val * 3600
            } else if unit.hasPrefix("m") {
                totalSeconds += val * 60
            } else {
                totalSeconds += val
            }
        }

        guard totalSeconds >= 1 else { return nil }

        var label = "Timer"
        // Strip duration phrases before extracting the human label so
        // "Set a timer for coffee for 5 minutes" yields "coffee" instead of "coffee for 5 minutes".
        let durationRemoved = prompt
            .replacingOccurrences(
                of: #"(?i)\b(?:for\s+|in\s+)?(?:half\s+an?\s+hour|an?\s+(?:hour|minute)|\d+(?:\.\d+)?\s*(?:hours?|hrs?|hr|minutes?|mins?|min|seconds?|secs?|sec)(?:\s+(?:and\s+)?\d+(?:\.\d+)?\s*(?:hours?|hrs?|hr|minutes?|mins?|min|seconds?|secs?|sec))*)\b"#,
                with: " ",
                options: .regularExpression
            )
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let labelPatterns = [
            #"(?i)\bcalled\s+(.+)$"#,
            #"(?i)\bnamed\s+(.+)$"#,
            #"(?i)\bto\s+(.+)$"#,
            #"(?i)\bfor\s+(?!\d)(.+?)(?:\s+timer)?$"#
        ]
        for pat in labelPatterns {
            if let lRegex = try? NSRegularExpression(pattern: pat),
               let m = lRegex.firstMatch(in: durationRemoved, range: NSRange(durationRemoved.startIndex..., in: durationRemoved)),
               let r = Range(m.range(at: 1), in: durationRemoved) {
                let candidate = String(durationRemoved[r])
                    .replacingOccurrences(of: #"(?i)\s+timer$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if !candidate.isEmpty && candidate.lowercased() != "timer" && candidate.range(of: #"^\d"#, options: .regularExpression) == nil {
                    label = candidate
                    break
                }
            }
        }

        return (totalSeconds, label)
    }

    // MARK: - Destructive Confirmation Classifiers

    static func isAffirmativeConfirmation(_ raw: String) -> Bool {
        let lower = normalizeForWake(raw)
        let yesWords: Set<String> = [
            "yes", "yeah", "yep", "yup", "sure", "confirm", "do it",
            "go ahead", "ok", "okay", "proceed", "yes please", "yes do it", "affirmative"
        ]
        return yesWords.contains(lower) || lower.hasPrefix("yes ") || lower.hasPrefix("confirm ")
    }

    static func isNegativeConfirmation(_ raw: String) -> Bool {
        let lower = normalizeForWake(raw)
        let noWords: Set<String> = [
            "no", "nope", "nah", "cancel", "stop", "dont", "don t",
            "never mind", "nevermind", "abort", "no thanks", "skip"
        ]
        return noWords.contains(lower) || lower.hasPrefix("no ") || lower.hasPrefix("cancel")
    }

    // MARK: - Voice Dismiss / Close HUD Classifier

    /// Detects natural voice commands to dismiss Sia's HUD and stop listening immediately
    /// (especially useful during Continuous Conversation follow-up or accidental wakes).
    static func isVoiceDismissCommand(_ raw: String) -> Bool {
        let stripped = stripConversationalLeadIn(raw)
        let norm = normalizeForWake(stripped)
        guard !norm.isEmpty else { return false }

        let exactDismiss: Set<String> = [
            "close", "close it", "close popup", "close pop up", "close the popup", "close the pop up",
            "close sia", "close yourself", "close this", "close hud", "close overlay",
            "dismiss", "dismiss sia", "dismiss popup", "dismiss pop up",
            "hide", "hide sia", "hide popup", "hide pop up", "hide yourself",
            "go away", "go to sleep", "sleep", "standby", "stand by",
            "stop", "stop listening", "stop talking", "quiet", "be quiet", "shut up", "silence",
            "cancel", "never mind", "nevermind", "nothing", "no nothing", "none", "nope", "no",
            "that s all", "thats all", "that is all", "that will be all", "all done", "done",
            "i m done", "im done", "all good", "we re good", "were good", "no thanks", "no thank you",
            "thank you", "thanks", "thanks sia", "thank you sia", "okay thanks", "ok thanks",
            "bye", "bye sia", "goodbye", "goodbye sia", "see you", "see ya", "exit"
        ]
        if exactDismiss.contains(norm) {
            return true
        }

        // Prefix patterns with short trailing words ("never mind sia", "close the pop up please", "thanks a lot")
        let words = norm.split(separator: " ")
        if words.count <= 5 {
            let patterns = [
                #"^(?:close|hide|dismiss)\s+(?:the\s+)?(?:pop\s*up|popup|hud|assistant|sia|overlay|panel|card)(?:\s+please)?$"#,
                #"^(?:stop\s+listening|go\s+away|go\s+to\s+sleep|never\s*mind|that'?s\s+all|i'?m\s+done)(?:\s+sia|\s+please|\s+now)?$"#,
                #"^(?:ok|okay|alright|cool|great|got it)?\s*(?:thanks|thank you)(?:\s+so\s+much|\s+a\s+lot|\s+sia)*$"#,
                #"^(?:good\s*bye|bye)(?:\s+sia|\s+for\s+now)?$"#
            ]
            for pat in patterns {
                if norm.range(of: pat, options: .regularExpression) != nil {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Screen-Aware Vision Intent Classifier

    static func looksLikeScreenVisionQuery(_ prompt: String) -> Bool {
        let lower = stripConversationalLeadIn(prompt).lowercased()
        // Never intercept explicit screenshot-saving commands ("take a screenshot")
        if lower.contains("take a screenshot") || lower.contains("capture screen") || lower.contains("capture my screen") || lower == "screenshot" {
            return false
        }

        let directPhrases = [
            "on my screen", "on the screen", "at my screen", "at the screen", "look at my screen",
            "look at the screen", "see my screen", "read my screen", "read the screen",
            "scan my screen", "analyze my screen", "analyze the screen", "check my screen",
            "what's on screen", "whats on screen", "what is on screen",
            "what's on my screen", "whats on my screen", "what is on my screen",
            "what's on the screen", "whats on the screen", "what is on the screen",
            "what am i looking at", "what i'm looking at", "what im looking at",
            "what error is this", "what is this error", "what is the error", "what's the error",
            "fix this error", "fix the error", "debug this error",
            "extract text from", "copy text from my screen", "copy text from the screen",
            "ocr my screen", "ocr the screen", "describe my screen", "describe the screen"
        ]
        if directPhrases.contains(where: { lower.contains($0) }) {
            return true
        }

        // Let explicit selected-text editing/rewriting queries go to SelectedTextService first
        // (which automatically falls back to Screen Vision if nothing is highlighted).
        if looksLikeSelectedTextQuery(prompt) {
            return false
        }

        // Flexible verb + (the/this/my/current/active) + screen/window/article/page/tab/document/code/etc.
        let visionRegex = #"(?i)\b(?:summarize|summarise|explain|describe|read|analyze|analyse|check|inspect|review|translate|tldr|tl;dr|what(?:'s| is)\s+(?:in|on)|tell me about|walk me through)\s+(?:the\s+|this\s+|my\s+|current\s+|active\s+|open\s+|front\s+)*(?:window|article|page|webpage|web page|screen|display|tab|browser|document|doc|pdf|email|mail|post|blog|code|terminal|console|error|warning|chart|graph|diagram|slide|image|picture|photo)\b"#
        if lower.range(of: visionRegex, options: .regularExpression) != nil {
            // Make sure we don't hijack "read my notes" or "check my calendar"
            if lower.contains("my notes") || lower.contains("calendar") || lower.contains("reminders") {
                return false
            }
            return true
        }

        // Also catch trailing forms: "what is this article about", "give me a summary of the article/page/window"
        let trailingRegex = #"(?i)\b(?:summary\s+of|about)\s+(?:the\s+|this\s+|my\s+|current\s+)?(?:window|article|page|webpage|screen|tab|document|pdf|email|post)\b|\b(?:this|the)\s+(?:article|page|window|screen|webpage|document|email)\s+about\b"#
        if lower.range(of: trailingRegex, options: .regularExpression) != nil {
            return true
        }

        return false
    }

    static func wantsScreenOCRCopyOnly(_ prompt: String) -> Bool {
        let lower = stripConversationalLeadIn(prompt).lowercased()
        return lower.contains("extract text") || lower.contains("copy text from my screen") || lower.contains("ocr")
    }

    static func wantsFullScreenCapture(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return lower.contains("entire screen") || lower.contains("whole screen") || lower.contains("full screen")
    }

    // MARK: - Selected-Text Inline Writing Assistant Classifiers

    static func looksLikeSelectedTextQuery(_ prompt: String) -> Bool {
        let lower = stripConversationalLeadIn(prompt).lowercased()
        // Explicit selection references
        let explicitPhrases = [
            "what i selected", "what i highlighted", "selected text", "highlighted text",
            "this selection", "my selection", "this highlighted", "the text i selected"
        ]
        if explicitPhrases.contains(where: { lower.contains($0) }) {
            return true
        }
        // Natural inline writing actions referencing "this" without mentioning clipboard
        if lower.contains("clipboard") || lower.contains("copied") || lower.contains("screen") {
            return false
        }
        let inlinePatterns = [
            #"^(?:rewrite|rephrase|polish|improve|shorten|expand|simplify|proofread|fix grammar in|fix the grammar in|make)\s+(?:this|it)\b"#,
            #"^(?:translate|summarize|explain|reply to|respond to|draft a reply to)\s+(?:this\s+(?:text|email|message|paragraph|code|document)|this(?!\s+(?:page|webpage|web\s+page|article|window|screen|tab|slide|chart|graph|diagram|error|image|photo)))\b"#,
            #"^make\s+this\s+(?:more\s+)?(?:professional|formal|casual|concise|shorter|longer|polite|friendly|clearer)\b"#
        ]
        for pat in inlinePatterns {
            if lower.range(of: pat, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    static func wantsInPlaceReplacement(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let signals = [
            "replace it", "replace this", "in place", "and replace",
            "paste it back", "insert it", "overwrite it", "update it directly"
        ]
        return signals.contains(where: { lower.contains($0) })
    }

    // MARK: - Apple Calendar & Reminders Classifiers & Parsers

    enum AppleEcosystemIntent: Equatable {
        case readCalendar(CalendarQueryRange)
        case createCalendarEvent(title: String, startDate: Date, durationMinutes: Int)
        case readReminders(dueTodayOnly: Bool)
        case createReminder(title: String, dueDate: Date?)
        case completeReminder(query: String)
        case saveToAppleNotes(text: String)
    }

    static func parseAppleEcosystemIntent(from rawPrompt: String, referenceDate: Date = Date()) -> AppleEcosystemIntent? {
        let stripped = stripConversationalLeadIn(rawPrompt)
        let lower = stripped.lowercased()

        // 1. Explicit Apple Notes save
        let appleNotesPrefixes = [
            "save to apple notes ", "add to apple notes ", "note in apple notes ",
            "write in apple notes ", "put in apple notes "
        ]
        for prefix in appleNotesPrefixes {
            if lower.hasPrefix(prefix) {
                let body = String(stripped.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty { return .saveToAppleNotes(text: body) }
            }
        }

        // 2. Complete an Apple Reminder
        let completePatterns = [
            #"(?i)^(?:mark|complete|check off|finish)\s+(?:my\s+|the\s+)?(?:reminder\s+)?(.+?)(?:\s+reminder)?(?:\s+as\s+(?:done|complete|completed))?$"#
        ]
        if lower.contains("reminder") && (lower.hasPrefix("mark ") || lower.hasPrefix("complete ") || lower.hasPrefix("check off ")) {
            for pat in completePatterns {
                if let regex = try? NSRegularExpression(pattern: pat),
                   let m = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
                   let r = Range(m.range(at: 1), in: stripped) {
                    let q = String(stripped[r])
                        .replacingOccurrences(of: #"(?i)\s+reminder$"#, with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !q.isEmpty { return .completeReminder(query: q) }
                }
            }
        }

        // 3. Read Calendar ("what's on my calendar today?", "my schedule tomorrow", "next meeting", "do I have any meetings?")
        if (lower.contains("calendar") || lower.contains("schedule") || lower.contains("agenda") || lower.contains("meetings") || lower.contains("next meeting") || lower.contains("next event")) &&
            !lower.hasPrefix("schedule ") && !lower.hasPrefix("add ") && !lower.hasPrefix("create ") && !lower.hasPrefix("book ") && !lower.hasPrefix("open ") {
            if lower.contains("next meeting") || lower.contains("next event") || lower.contains("upcoming meeting") {
                return .readCalendar(.nextEvent)
            }
            if lower.contains("tomorrow") {
                return .readCalendar(.tomorrow)
            }
            if lower.contains("this week") || lower.contains("next 7 days") || lower.contains("week") {
                return .readCalendar(.thisWeek)
            }
            return .readCalendar(.today)
        }

        // 4. Create Calendar Event ("schedule a meeting called Design Review tomorrow at 3 PM")
        if (lower.hasPrefix("schedule ") || lower.hasPrefix("book ") ||
            ((lower.hasPrefix("add ") || lower.hasPrefix("create ")) && (lower.contains("calendar") || lower.contains("event") || lower.contains("meeting")))) {
            if let detectedDate = detectNaturalDate(in: stripped, referenceDate: referenceDate) {
                let durationMins = extractDurationMinutes(from: lower) ?? 60
                let title = cleanEventTitle(from: stripped)
                return .createCalendarEvent(title: title, startDate: detectedDate, durationMinutes: durationMins)
            }
        }

        // 5. Read Apple Reminders ("what are my reminders", "show my apple reminders", "reminders due today")
        if (lower.contains("my reminders") || lower.contains("apple reminders") || lower.contains("reminders list") || lower == "reminders") &&
            !lower.hasPrefix("add ") && !lower.hasPrefix("create ") && !lower.hasPrefix("open ") {
            return .readReminders(dueTodayOnly: lower.contains("today"))
        }

        // 6. Add to Apple Reminders ("add buy milk to my reminders", "add a reminder to buy milk")
        if lower.hasPrefix("add ") && lower.contains("reminder") {
            let cleaned = stripped
                .replacingOccurrences(of: #"(?i)^add\s+(?:an?\s+)?(?:apple\s+)?reminders?\s+(?:to\s+|for\s+)?"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)^add\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\s+to\s+(?:my\s+)?(?:apple\s+)?reminders?(?:\s+list)?$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                let due = detectNaturalDate(in: cleaned, referenceDate: referenceDate)
                let title = stripDateExpressions(from: cleaned)
                return .createReminder(title: title.isEmpty ? cleaned : title, dueDate: due)
            }
        }

        // "Remind me tomorrow at 9 AM to ..." OR "Remind me to buy milk" -> Apple Reminders
        // (relative "remind me in 10 minutes" stays with Sia's instant countdown timers!)
        if (lower.hasPrefix("remind me ") || lower.hasPrefix("create a reminder ") || lower.hasPrefix("set a reminder ")) && !lower.contains("remind me in ") {
            let dueDate = detectNaturalDate(in: stripped, referenceDate: referenceDate)
            let body = stripped
                .replacingOccurrences(of: #"(?i)^(?:remind\s+me|create\s+a\s+reminder|set\s+a\s+reminder)\s+"#, with: "", options: .regularExpression)
            var title = body
            if let toRange = body.range(of: #"(?i)\bto\s+(.+)$"#, options: .regularExpression) {
                let afterTo = String(body[toRange]).replacingOccurrences(of: #"(?i)^to\s+"#, with: "", options: .regularExpression)
                let strippedTitle = stripDateExpressions(from: afterTo)
                title = strippedTitle.isEmpty ? afterTo : strippedTitle
            } else {
                title = stripDateExpressions(from: body)
            }
            let finalTitle = title.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if !finalTitle.isEmpty {
                return .createReminder(title: finalTitle, dueDate: dueDate)
            }
        }

        return nil
    }

    static func detectNaturalDate(in text: String, referenceDate: Date = Date()) -> Date? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        let matches = detector.matches(in: text, options: [], range: range)
        guard var date = matches.first?.date else { return nil }
        // Rebase relative NSDataDetector result if caller supplied a custom referenceDate
        let now = Date()
        let delta = referenceDate.timeIntervalSince(now)
        if abs(delta) > 60 {
            date = date.addingTimeInterval(delta)
        }
        // If user said a time like "at 3 PM" without day and it already passed today, bump to tomorrow
        if date < referenceDate.addingTimeInterval(-60),
           !text.lowercased().contains("yesterday"),
           Calendar.current.isDate(date, inSameDayAs: referenceDate) {
            return Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date
        }
        return date
    }

    // MARK: - NOCA-Style Computer-Use Agent Classifier

    /// Detects tasks that require multi-step desktop GUI interaction, browser control,
    /// terminal/shell execution, file editing/inspection, or cross-app automation.
    static func looksLikeComputerUseTask(_ rawPrompt: String) -> Bool {
        let stripped = stripConversationalLeadIn(rawPrompt)
        let lower = stripped.lowercased()
        guard !lower.isEmpty else { return false }

        // Never route pure informational questions to the computer-use agent
        let questionPrefixes = [
            "what is ", "what are ", "what's ", "whats ", "who is ", "who was ",
            "when was ", "when is ", "where is ", "why is ", "why does ", "how does ",
            "how do ", "how many ", "tell me about ", "explain ", "define "
        ]
        if questionPrefixes.contains(where: { lower.hasPrefix($0) }) &&
            !lower.contains("in my ") && !lower.contains("on my mac") && !lower.contains("in this folder") &&
            !lower.contains("terminal") && !lower.contains("git ") && !lower.contains("tabs") {
            return false
        }

        // 1. Direct GUI interaction verbs (clicking buttons/links, typing into apps, scrolling, shortcuts, natural browser tab/page commands)
        let guiPatterns = [
            #"(?i)\b(?:click|tap|press|hit)\s+(?:on\s+)?(?:the\s+)?[a-z0-9\"']+"#,
            #"(?i)\b(?:type|enter|fill\s+in|fill\s+out)\s+.+"#,
            #"(?i)\b(?:scroll\s+(?:up|down|left|right|to\s+top|to\s+bottom)|page\s+(?:up|down))\b"#,
            #"(?i)\b(?:open\s+(?:a\s+)?new\s+tab|new\s+tab|reopen\s+(?:the\s+)?(?:last\s+|closed\s+)?tab|undo\s+close\s+tab)\b"#,
            #"(?i)\b(?:open\s+(?:a\s+)?(?:new\s+)?(?:private|incognito)\s+(?:window|tab)|(?:new\s+)?(?:private|incognito)\s+(?:window|tab))\b"#,
            #"(?i)\b(?:next|previous|prev|last)\s+tab\b"#,
            #"(?i)\b(?:close|switch|go\s+to|list|show)\s+(?:(?:the|my|this|current|active|all|open|to|first|second|third|fourth|fifth|one|two|three|four|five|\d+)\s+)*(?:browser\s+)?tabs?\b"#,
            #"(?i)\b(?:switch|go)\s+(?:to\s+)?tab\s+(?:\d+|one|two|three|four|five|six|seven|eight|nine|first|second|third)\b"#,
            #"(?i)\b(?:press|send|hit)\s+(?:command|cmd|control|ctrl|option|alt|shift|enter|return|escape|tab)\b"#,
            #"(?i)\b(?:go\s+back|go\s+forward|reload|refresh)(?:\s+(?:the\s+|this\s+)?(?:page|tab|browser|window))?\b"#,
            #"(?i)\b(?:automate|use\s+agent|agent\s+mode|do\s+this\s+for\s+me)\b"#
        ]
        for pat in guiPatterns {
            if lower.range(of: pat, options: .regularExpression) != nil {
                return true
            }
        }

        // 2. Terminal / shell / developer / file-system inspection & editing tasks
        let terminalAndFilePatterns = [
            #"(?i)\b(?:run|execute)\s+(?:command|shell|bash|zsh|script|git|npm|pnpm|yarn|python|swift|brew|docker|curl|ls|cat)\b"#,
            #"(?i)\b(?:check|show|run)\s+git\s+(?:status|diff|log|branch)\b"#,
            #"(?i)\b(?:read|inspect|open\s+and\s+read|check|edit|modify|update|append\s+to|rename|move|copy|delete|organize|list\s+files\s+in|list\s+all\s+files)\s+(?:the\s+|my\s+)?(?:file|files|folder|directory|downloads|desktop|documents|code|repo|project)\b"#,
            #"(?i)\bsearch\s+(?:inside|in|through)\s+(?:my\s+)?(?:files|folder|project|code|documents|desktop)\b"#
        ]
        for pat in terminalAndFilePatterns {
            if lower.range(of: pat, options: .regularExpression) != nil {
                return true
            }
        }

        // 3. Multi-step workflows (3+ clauses or cross-app "open X, then do Y, and Z")
        let chainCount = lower.components(separatedBy: " and then ").count
            + lower.components(separatedBy: " then ").count
            + lower.components(separatedBy: ", then ").count - 3
        if chainCount >= 1 && (lower.contains("click") || lower.contains("type") || lower.contains("search") || lower.contains("save") || lower.contains("copy") || lower.contains("open") || lower.contains("run")) {
            return true
        }

        return false
    }

    private static func extractDurationMinutes(from lower: String) -> Int? {
        let pattern = #"for\s+(\d+(?:\.\d+)?)\s*(hours?|hrs?|hr|minutes?|mins?|min)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let nRange = Range(m.range(at: 1), in: lower),
              let uRange = Range(m.range(at: 2), in: lower),
              let val = Double(lower[nRange]) else {
            return nil
        }
        let unit = String(lower[uRange])
        return unit.hasPrefix("h") ? Int(val * 60) : Int(val)
    }

    private static func cleanEventTitle(from raw: String) -> String {
        var s = raw
        // If user explicitly used "called <Title>" or "named <Title>", prefer that
        if let regex = try? NSRegularExpression(pattern: #"(?i)(?:called|named)\s+(.+?)(?:\s+(?:on|at|tomorrow|today|next|this|for\s+\d)|\s*$)"#),
           let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let r = Range(m.range(at: 1), in: s) {
            let candidate = String(s[r]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            if !candidate.isEmpty { return candidate }
        }

        s = s.replacingOccurrences(of: #"(?i)^(?:schedule|book|add|create)\s+(?:a\s+|an\s+)?(?:calendar\s+)?(?:event|meeting|appointment)?\s*(?:called\s+|named\s+|for\s+)?"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)\s+(?:to|on|in)\s+(?:my\s+)?calendar\b"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)\s+for\s+\d+(?:\.\d+)?\s*(?:hours?|hrs?|hr|minutes?|mins?|min)\b"#, with: "", options: .regularExpression)
        s = stripDateExpressions(from: s)
        let cleaned = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return cleaned.isEmpty ? "Meeting" : cleaned
    }

    private static func stripDateExpressions(from text: String) -> String {
        var result = text
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) {
            let matches = detector.matches(in: result, options: [], range: NSRange(result.startIndex..., in: result))
            for m in matches.reversed() {
                if let range = Range(m.range, in: result) {
                    result.removeSubrange(range)
                }
            }
        }
        result = result
            .replacingOccurrences(of: #"(?i)\b(?:at|on|by)\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return result
    }
}

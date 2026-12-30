import Foundation
import AppKit
import CoreGraphics
import IOKit.ps

/// Bulletproof macOS system inspector, app launcher, browser/YouTube controller, and file/folder creator for Sia.
final class MacSystemInspector {
    static let shared = MacSystemInspector()

    private let devProcessKeywords: Set<String> = [
        "node", "python", "python3", "ruby", "go", "cargo", "rustc", "swift",
        "swift-frontend", "clang", "xcodebuild", "java", "gradle", "mvn",
        "docker", "com.docker", "ollama", "postgres", "mysqld", "redis-server",
        "mongod", "nginx", "uvicorn", "gunicorn", "vite", "next-server", "bun", "deno", "npm", "pnpm", "yarn", "ffmpeg"
    ]

    private let appAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "google": "Google Chrome",
        "browser": "Google Chrome",
        "safari": "Safari",
        "arc": "Arc",
        "brave": "Brave Browser",
        "brave browser": "Brave Browser",
        "firefox": "Firefox",
        "vscode": "Visual Studio Code",
        "vs code": "Visual Studio Code",
        "visual studio": "Visual Studio Code",
        "visual studio code": "Visual Studio Code",
        "code": "Visual Studio Code",
        "terminal": "Terminal",
        "iterm": "iTerm",
        "finder": "Finder",
        "notes": "Notes",
        "music": "Music",
        "apple music": "Music",
        "spotify": "Spotify",
        "whatsapp": "WhatsApp",
        "whats app": "WhatsApp",
        "messages": "Messages",
        "mail": "Mail",
        "calendar": "Calendar",
        "settings": "System Settings",
        "system settings": "System Settings",
        "system preferences": "System Settings",
        "calculator": "Calculator",
        "xcode": "Xcode",
        "slack": "Slack",
        "discord": "Discord",
        "notion": "Notion",
        "figma": "Figma",
        "blender": "Blender",
        "vlc": "VLC",
        "chatgpt": "ChatGPT",
        "chat gpt": "ChatGPT",
        "claude": "Claude",
        "docker": "Docker",
        "excel": "Microsoft Excel",
        "word": "Microsoft Word",
        "powerpoint": "Microsoft PowerPoint",
        "github": "GitHub Desktop",
        "github desktop": "GitHub Desktop",
        "davinci": "DaVinci Resolve",
        "davinci resolve": "DaVinci Resolve",
        "raycast": "Raycast",
        "activity monitor": "Activity Monitor",
        "preview": "Preview",
        "photos": "Photos",
        "facetime": "FaceTime",
        "app store": "App Store",
        "zoom": "zoom.us",
        "reminders": "Reminders",
        "pages": "Pages",
        "keynote": "Keynote",
        "numbers": "Numbers",
        "maps": "Maps",
        "weather": "Weather",
        "clock": "Clock",
        "stocks": "Stocks",
        "podcasts": "Podcasts",
        "books": "Books",
        "cursor": "Cursor",
        "zed": "Zed",
        "postman": "Postman",
        "obsidian": "Obsidian",
        "linear": "Linear",
        "telegram": "Telegram",
        "antigravity": "Antigravity"
    ]

    private var cachedApps: [(name: String, url: URL)] = []
    private var cachedAppsTimestamp: Date = .distantPast
    private let appCacheLock = NSLock()

    private init() {}

    // MARK: - Real Installed macOS Application Discovery & Launching

    /// Scans standard macOS Application folders (with 60s cache) so Sia can reliably find and open ANY installed app.
    func discoverInstalledApps(forceRefresh: Bool = false) -> [(name: String, url: URL)] {
        appCacheLock.lock()
        if !forceRefresh, !cachedApps.isEmpty, Date().timeIntervalSince(cachedAppsTimestamp) < 60.0 {
            let snapshot = cachedApps
            appCacheLock.unlock()
            return snapshot
        }
        appCacheLock.unlock()

        let fm = FileManager.default
        // NOTE: Do NOT scan /System/Library/CoreServices — it contains internal helpers like
        // Archive Utility.app that should never be fuzzy-matched when launching user apps!
        let searchRoots: [URL] = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]

        var found: [(name: String, url: URL)] = []
        var seenPaths = Set<String>()

        // Explicitly include Finder (safe user-facing CoreServices app)
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if fm.fileExists(atPath: finderURL.path) {
            seenPaths.insert(finderURL.path)
            found.append(("Finder", finderURL))
        }

        for root in searchRoots {
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                continue
            }
            for item in items {
                if item.pathExtension.lowercased() == "app" {
                    if seenPaths.insert(item.path).inserted {
                        let baseName = item.deletingPathExtension().lastPathComponent
                        found.append((baseName, item))
                    }
                } else {
                    // One level deeper for subfolders (e.g., /Applications/Utilities, /Applications/Setapp)
                    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir, let subItems = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            if seenPaths.insert(sub.path).inserted {
                                let baseName = sub.deletingPathExtension().lastPathComponent
                                found.append((baseName, sub))
                            }
                        }
                    }
                }
            }
        }
        appCacheLock.lock()
        cachedApps = found
        cachedAppsTimestamp = Date()
        appCacheLock.unlock()
        return found
    }

    /// Returns true if `rawQuery` matches a standard macOS folder, known app alias, or installed `.app` bundle.
    func canResolveAsAppOrFolder(named rawQuery: String) -> Bool {
        let cleaned = rawQuery
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"(?i)^(my\s+|the\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(app|application)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.split(separator: " ").count <= 4 else { return false }
        let lower = cleaned.lowercased()
        let folderKeys: Set<String> = [
            "downloads", "download", "downloads folder", "desktop", "desktop folder",
            "documents", "document", "documents folder", "pictures", "photos folder",
            "pictures folder", "movies", "movies folder", "applications", "applications folder",
            "apps folder", "home", "home folder"
        ]
        if folderKeys.contains(lower) { return true }
        if appAliases[lower] != nil { return true }
        return findApplicationURL(matching: cleaned) != nil
    }

    func findApplicationURL(matching rawQuery: String) -> (name: String, url: URL)? {
        let cleaned = rawQuery
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"(?i)\s+app$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+application$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return nil }
        let targetName = appAliases[cleaned.lowercased()] ?? cleaned
        let targetLower = targetName.lowercased()
        let compactTarget = targetLower.replacingOccurrences(of: " ", with: "")

        let apps = discoverInstalledApps()

        // 1. Exact case-insensitive match
        if let exact = apps.first(where: { $0.name.lowercased() == targetLower }) {
            return exact
        }
        // 2. Compact match (e.g. "whatsapp" == "WhatsApp", "ilovepdf" == "iLovePDF")
        if let compact = apps.first(where: { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == compactTarget }) {
            return compact
        }
        // For fuzzy matches below, require at least 3 characters AND word-boundary alignment
        // so short words like "arc" NEVER fuzzy-match "Archive Utility" or unrelated apps!
        guard targetLower.count >= 3 else { return nil }

        // 3. Whole-word prefix match (e.g. "Visual Studio" -> "Visual Studio Code", "Arc" -> "Arc Browser", NOT "Archive")
        if let prefix = apps.first(where: { app in
            let lower = app.name.lowercased()
            return lower.hasPrefix(targetLower + " ") || lower.hasPrefix(targetLower + ".")
        }) {
            return prefix
        }
        // 4. Whole-word contains match (e.g. "Chrome" -> "Google Chrome", "Resolve" -> "DaVinci Resolve")
        let escaped = NSRegularExpression.escapedPattern(for: targetLower)
        if let wordRegex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive]),
           let contains = apps.first(where: { app in
               wordRegex.firstMatch(in: app.name, range: NSRange(app.name.startIndex..., in: app.name)) != nil
           }) {
            return contains
        }
        // 5. Reverse whole-word contains match (if user spoke a slightly longer phrase)
        if let reverse = apps.first(where: { app in
            guard app.name.count >= 4 else { return false }
            let appEsc = NSRegularExpression.escapedPattern(for: app.name.lowercased())
            guard let r = try? NSRegularExpression(pattern: "\\b\(appEsc)\\b", options: [.caseInsensitive]) else { return false }
            return r.firstMatch(in: targetLower, range: NSRange(targetLower.startIndex..., in: targetLower)) != nil
        }) {
            return reverse
        }
        return nil
    }

    /// Reliably launches or focuses any macOS app using native NSWorkspace.openApplication with `/usr/bin/open` fallback.
    func openApplication(named rawName: String) async -> String {
        let cleaned = rawName
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"(?i)^(the\s+|my\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\s+(app|application|please|for me|now)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return "Tell me which app you'd like me to open." }
        let resolvedName = appAliases[cleaned.lowercased()] ?? cleaned

        // 1. If already running, activate immediately on main thread
        let focusedRunning: String? = await MainActor.run {
            if let existing = NSWorkspace.shared.runningApplications.first(where: { app in
                guard let name = app.localizedName else { return false }
                return name.localizedCaseInsensitiveCompare(resolvedName) == .orderedSame ||
                    name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame
            }) {
                existing.unhide()
                existing.activate(options: [.activateAllWindows])
                return existing.localizedName ?? resolvedName
            }
            return nil
        }

        if let focused = focusedRunning {
            // Also run `open -a` off main thread to reopen a window if all windows of the app were closed (e.g., Chrome/Safari)
            _ = await runProcessAsync("/usr/bin/open", arguments: ["-a", focused])
            return "Opened \(focused)."
        }

        // 2. Locate actual .app bundle on disk & launch via native NSWorkspace API
        if let match = findApplicationURL(matching: cleaned) {
            let launched: Bool = await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    config.addsToRecentItems = true
                    NSWorkspace.shared.openApplication(at: match.url, configuration: config) { app, error in
                        if let app {
                            app.activate(options: [.activateAllWindows])
                            continuation.resume(returning: true)
                        } else if error == nil {
                            continuation.resume(returning: true)
                        } else {
                            continuation.resume(returning: false)
                        }
                    }
                }
            }
            if launched {
                return "Opened \(match.name)."
            }
            // Direct fallback with bundle path
            let res = await runProcessAsync("/usr/bin/open", arguments: [match.url.path])
            if res.exitCode == 0 {
                return "Opened \(match.name)."
            }
        }

        // 3. Final LaunchServices fallback by name
        let fallback = await runProcessAsync("/usr/bin/open", arguments: ["-a", resolvedName])
        if fallback.exitCode == 0 {
            return "Opened \(resolvedName)."
        }

        return "I couldn't find an installed app named \(cleaned) on your Mac."
    }

    func quitApplication(named rawName: String) -> String {
        let cleaned = rawName
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"(?i)\s+(app|application|please)$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else { return "Tell me which app you'd like me to close." }

        let resolved = appAliases[cleaned.lowercased()] ?? cleaned
        guard resolved.localizedCaseInsensitiveCompare("Finder") != .orderedSame,
              resolved.localizedCaseInsensitiveCompare("Sia") != .orderedSame else {
            return "I'll keep \(resolved) running."
        }

        let regularApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }

        // 1. Exact case-insensitive match first (e.g. "Notes" -> "Notes", never "Keynote")
        let exact = regularApps.first {
            ($0.localizedName ?? "").localizedCaseInsensitiveCompare(resolved) == .orderedSame
        }

        // 2. Whole-word boundary match (e.g. "Chrome" -> "Google Chrome", never "note" -> "Keynote")
        let escaped = NSRegularExpression.escapedPattern(for: resolved)
        let wordRegex = try? NSRegularExpression(pattern: "\\b\(escaped)\\b", options: [.caseInsensitive])
        let wordMatch = exact ?? regularApps.first { app in
            guard let name = app.localizedName, let wordRegex else { return false }
            return wordRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }

        if let target = wordMatch {
            let name = target.localizedName ?? resolved
            let ok = target.terminate()
            return ok ? "Closed \(name)." : "I couldn't close \(name) cleanly."
        }
        return "\(resolved) isn't open right now."
    }

    // MARK: - File & Folder Creation

    func resolveNaturalPath(_ rawPath: String, defaultLocation: String? = "Documents") -> URL {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        var cleaned = rawPath.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        if cleaned.hasPrefix("~/") {
            return home.appendingPathComponent(String(cleaned.dropFirst(2)))
        }
        if cleaned.hasPrefix("/") {
            return URL(fileURLWithPath: cleaned)
        }

        let knownRoots = ["Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music"]
        for root in knownRoots {
            if cleaned.lowercased() == root.lowercased() {
                return home.appendingPathComponent(root)
            }
            if cleaned.lowercased().hasPrefix("\(root.lowercased())/") {
                let suffix = String(cleaned.dropFirst(root.count + 1))
                return home.appendingPathComponent(root).appendingPathComponent(suffix)
            }
        }

        let locLower = (defaultLocation ?? "Documents").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let baseURL: URL
        if locLower.contains("desktop") {
            baseURL = home.appendingPathComponent("Desktop")
        } else if locLower.contains("download") {
            baseURL = home.appendingPathComponent("Downloads")
        } else if locLower == "home" || locLower == "~" {
            baseURL = home
        } else if locLower.hasPrefix("/") {
            baseURL = URL(fileURLWithPath: defaultLocation ?? "Documents")
        } else {
            baseURL = home.appendingPathComponent("Documents")
        }

        cleaned = cleaned.replacingOccurrences(of: "^/+", with: "", options: .regularExpression)
        return baseURL.appendingPathComponent(cleaned)
    }

    func createFolder(nameOrPath: String, inLocation: String? = "Documents", revealInFinder: Bool = true) -> String {
        let trimmed = nameOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Tell me what you'd like to name the folder." }

        let targetURL = resolveNaturalPath(trimmed, defaultLocation: inLocation)
        let fm = FileManager.default

        var isDir: ObjCBool = false
        let alreadyExists = fm.fileExists(atPath: targetURL.path, isDirectory: &isDir)

        do {
            if !alreadyExists {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
            }
            if revealInFinder {
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                }
            }
            let prettyLoc = prettyPath(targetURL.deletingLastPathComponent())
            if alreadyExists && isDir.boolValue {
                return "The folder \(targetURL.lastPathComponent) already exists in \(prettyLoc), and I opened it in Finder."
            }
            return "Created the folder \(targetURL.lastPathComponent) in \(prettyLoc)."
        } catch {
            return "I couldn't create that folder: \(error.localizedDescription)"
        }
    }

    func createFile(nameOrPath: String, content: String, inLocation: String? = "Documents", openAfter: Bool = true) -> String {
        let trimmed = nameOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Tell me what to name the file." }

        let fileName = trimmed.contains(".") ? trimmed : "\(trimmed).txt"
        let targetURL = resolveNaturalPath(fileName, defaultLocation: inLocation)
        let fm = FileManager.default

        do {
            let parent = targetURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try content.write(to: targetURL, atomically: true, encoding: .utf8)
            DispatchQueue.main.async {
                if openAfter {
                    NSWorkspace.shared.open(targetURL)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([targetURL])
                }
            }
            return "Created \(targetURL.lastPathComponent) in \(prettyPath(parent))."
        } catch {
            return "I couldn't create that file: \(error.localizedDescription)"
        }
    }

    private func prettyPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if url.path.hasPrefix(home) {
            let rel = String(url.path.dropFirst(home.count))
            return rel.hasPrefix("/") ? String(rel.dropFirst()) : (rel.isEmpty ? "Home" : rel)
        }
        return url.path
    }

    // MARK: - Browser & YouTube Playback Automation

    func openInBrowser(
        browserName: String? = "Google Chrome",
        url: String? = nil,
        youtubeQuery: String? = nil,
        autoPlayYouTube: Bool = true,
        webSearch: String? = nil
    ) async -> String {
        let resolvedBrowser = resolveBrowserName(browserName)

        if let ytQuery = youtubeQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !ytQuery.isEmpty {
            if autoPlayYouTube, let videoURL = await fetchTopYouTubeVideoURL(query: ytQuery) {
                let opened = await openURL(videoURL, inBrowser: resolvedBrowser)
                return opened
                    ? "Playing \(ytQuery) on YouTube in \(resolvedBrowser)."
                    : "Opened YouTube for \(ytQuery)."
            } else {
                let encoded = ytQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ytQuery
                let searchURL = "https://www.youtube.com/results?search_query=\(encoded)"
                _ = await openURL(searchURL, inBrowser: resolvedBrowser)
                return "Opened YouTube search for \(ytQuery) in \(resolvedBrowser)."
            }
        }

        if let query = webSearch?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            let searchURL = "https://www.google.com/search?q=\(encoded)"
            _ = await openURL(searchURL, inBrowser: resolvedBrowser)
            return "Searched for \(query) in \(resolvedBrowser)."
        }

        if let rawURL = url?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
            let finalURL = normalizeURL(rawURL)
            let opened = await openURL(finalURL, inBrowser: resolvedBrowser)
            let host = URL(string: finalURL)?.host?.replacingOccurrences(of: "www.", with: "") ?? finalURL
            return opened
                ? "Opened \(host) in \(resolvedBrowser)."
                : "Opened \(host)."
        }

        return await openApplication(named: resolvedBrowser)
    }

    private func resolveBrowserName(_ raw: String?) -> String {
        let cleaned = (raw ?? "Google Chrome").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleaned.isEmpty || cleaned.contains("chrome") { return "Google Chrome" }
        if cleaned.contains("safari") { return "Safari" }
        if cleaned.contains("arc") { return "Arc" }
        if cleaned.contains("brave") { return "Brave Browser" }
        if cleaned.contains("firefox") { return "Firefox" }
        if cleaned.contains("edge") { return "Microsoft Edge" }
        return "Google Chrome"
    }

    private func normalizeURL(_ raw: String) -> String {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let shortcuts: [String: String] = [
            "youtube": "https://www.youtube.com",
            "google": "https://www.google.com",
            "gmail": "https://mail.google.com",
            "github": "https://github.com",
            "netflix": "https://www.netflix.com",
            "spotify": "https://open.spotify.com",
            "chatgpt": "https://chatgpt.com",
            "claude": "https://claude.ai",
            "perplexity": "https://www.perplexity.ai",
            "notion": "https://www.notion.so",
            "figma": "https://www.figma.com",
            "linear": "https://linear.app",
            "twitter": "https://x.com",
            "x": "https://x.com",
            "instagram": "https://www.instagram.com",
            "linkedin": "https://www.linkedin.com",
            "reddit": "https://www.reddit.com",
            "wikipedia": "https://en.wikipedia.org",
            "maps": "https://maps.google.com",
            "amazon": "https://www.amazon.com"
        ]
        if let direct = shortcuts[lower] { return direct }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return raw }
        if lower.contains(".") { return "https://\(raw)" }
        return "https://www.\(lower).com"
    }

    private func openURL(_ urlString: String, inBrowser browser: String) async -> Bool {
        guard let targetURL = URL(string: urlString) else { return false }

        // Only open with a verified installed web browser — NEVER pass an https:// URL to a non-browser app!
        let knownBrowserBundleHints = ["chrome", "safari", "arc", "brave", "firefox", "edge", "opera", "vivaldi", "zen", "chromium"]
        if let browserMatch = findApplicationURL(matching: browser),
           knownBrowserBundleHints.contains(where: { browserMatch.name.lowercased().contains($0) }) {
            let ok: Bool = await withCheckedContinuation { continuation in
                DispatchQueue.main.async {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.open([targetURL], withApplicationAt: browserMatch.url, configuration: config) { app, error in
                        if let app {
                            app.activate(options: [.activateAllWindows])
                            continuation.resume(returning: true)
                        } else {
                            continuation.resume(returning: error == nil)
                        }
                    }
                }
            }
            if ok { return true }
        }

        // Clean fallback to user's macOS default web browser
        return await MainActor.run {
            NSWorkspace.shared.open(targetURL)
        }
    }

    private func fetchTopYouTubeVideoURL(query: String) async -> String? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://www.youtube.com/results?search_query=\(encoded)") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.5
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let html = String(data: data, encoding: .utf8) else {
                return nil
            }
            let pattern = #""videoId":"([a-zA-Z0-9_-]{11})""#
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let range = Range(match.range(at: 1), in: html) {
                let videoId = String(html[range])
                return "https://www.youtube.com/watch?v=\(videoId)"
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Full Live System Snapshot

    func captureSnapshot() -> MacSystemSnapshot {
        let now = Date()
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontAppName = frontApp?.localizedName ?? "Finder"
        let activeWindowTitle = getFrontmostWindowTitle(for: frontApp?.processIdentifier)

        let rawProcesses = fetchRawProcesses()
        let (runningApps, topProcesses) = buildAppAndProcessSummaries(rawProcesses: rawProcesses, frontmostPID: frontApp?.processIdentifier)
        let devServers = fetchListeningDevPorts()

        let coreCount = max(1, Double(ProcessInfo.processInfo.processorCount))
        let totalCPURaw = rawProcesses.reduce(0.0) { $0 + $1.cpu }
        let normalizedCPU = min(100.0, totalCPURaw / coreCount)

        let (memUsedGB, memTotalGB, pressure) = fetchMemoryMetrics()
        let (batteryPercent, isCharging) = fetchBatteryMetrics()
        let (diskFreeGB, diskTotalGB) = fetchDiskMetrics()
        let uptimeSummary = formatUptime(ProcessInfo.processInfo.systemUptime)

        return MacSystemSnapshot(
            capturedAt: now,
            frontmostApp: frontAppName,
            activeWindowTitle: activeWindowTitle,
            cpuUsagePercent: (normalizedCPU * 10).rounded() / 10,
            memoryUsedGB: (memUsedGB * 10).rounded() / 10,
            memoryTotalGB: (memTotalGB * 10).rounded() / 10,
            memoryPressure: pressure,
            batteryPercent: batteryPercent,
            isCharging: isCharging,
            diskFreeGB: (diskFreeGB * 10).rounded() / 10,
            diskTotalGB: (diskTotalGB * 10).rounded() / 10,
            uptimeSummary: uptimeSummary,
            runningApps: runningApps,
            topProcesses: topProcesses,
            devServers: devServers
        )
    }

    func formatSnapshotForLLM(_ s: MacSystemSnapshot) -> String {
        var lines: [String] = []
        lines.append("=== LIVE MACBOOK STATUS ===")
        lines.append("Active App: \(s.frontmostApp)" + (s.activeWindowTitle.isEmpty ? "" : " (Window: \(s.activeWindowTitle))"))
        lines.append(String(format: "CPU Load: %.1f%% | Memory: %.1f / %.1f GB (%@ pressure) | Disk Free: %.1f / %.1f GB | Uptime: %@",
                            s.cpuUsagePercent, s.memoryUsedGB, s.memoryTotalGB, s.memoryPressure, s.diskFreeGB, s.diskTotalGB, s.uptimeSummary))
        if let batt = s.batteryPercent {
            lines.append("Battery: \(batt)% (\(s.isCharging ? "Charging/Plugged in" : "On Battery"))")
        }

        lines.append("\nOpen User Apps (\(s.runningApps.count)):")
        for app in s.runningApps.prefix(14) {
            let activeTag = app.isActive ? " [ACTIVE]" : ""
            lines.append(String(format: "- %@%@ (CPU: %.1f%%, RAM: %.0f MB)", app.name, activeTag, app.cpuPercent, app.memoryMB))
        }

        let heavyBg = s.topProcesses.filter { $0.category == "Dev/Background" || $0.cpuPercent >= 5.0 || $0.memoryMB >= 300 }
        if !heavyBg.isEmpty {
            lines.append("\nNotable Heavy & Background Tasks:")
            for p in heavyBg.prefix(10) {
                lines.append(String(format: "- %@ [%@] (PID %d, CPU: %.1f%%, RAM: %.0f MB)", p.name, p.category, p.pid, p.cpuPercent, p.memoryMB))
            }
        }

        if !s.devServers.isEmpty {
            lines.append("\nActive Local Servers / Listening Ports:")
            for srv in s.devServers.prefix(8) {
                lines.append("- \(srv.processName) listening on port \(srv.port) (PID \(srv.pid))")
            }
        } else {
            lines.append("\nActive Local Servers: None detected.")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Recent Files & System Controls

    func listRecentWork(limit: Int = 10) -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let folders = ["Documents", "Desktop", "Downloads"]
        var items: [(name: String, folder: String, modified: Date, isDir: Bool)] = []

        for folder in folders {
            let dirURL = home.appendingPathComponent(folder)
            guard let contents = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in contents {
                guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                      let modDate = values.contentModificationDate else { continue }
                items.append((url.lastPathComponent, folder, modDate, values.isDirectory ?? false))
            }
        }

        items.sort { $0.modified > $1.modified }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short

        let lines = items.prefix(limit).map { item in
            let kind = item.isDir ? "Folder" : "File"
            let rel = formatter.localizedString(for: item.modified, relativeTo: Date())
            return "- \(item.name) (\(kind) in \(item.folder), updated \(rel))"
        }
        return lines.isEmpty ? "No recent files found." : "Recent work across Documents, Desktop & Downloads:\n" + lines.joined(separator: "\n")
    }

    func controlSetting(action: String, value: String?) -> String {
        switch action.lowercased() {
        case "set_volume":
            let level = max(0, min(100, Int(value ?? "50") ?? 50))
            Task { @MainActor in AudioDuckingManager.shared.markUserExplicitlyChangedVolume() }
            if !CoreAudioVolume.setOutputVolume(Float(level) / 100.0) {
                _ = runProcess("/usr/bin/osascript", arguments: ["-e", "set volume output volume \(level)"])
            }
            return "Set your volume to \(level) percent."
        case "volume_up":
            Task { @MainActor in AudioDuckingManager.shared.markUserExplicitlyChangedVolume() }
            let delta = max(1, min(100, Int(value ?? "15") ?? 15))
            if let cur = CoreAudioVolume.getOutputVolume() {
                CoreAudioVolume.setOutputVolume(min(1.0, cur + Float(delta) / 100.0))
            } else {
                _ = runProcess("/usr/bin/osascript", arguments: ["-e", "set volume output volume ((output volume of (get volume settings)) + \(delta))"])
            }
            return value == nil ? "Turned the volume up." : "Turned the volume up by \(delta) percent."
        case "volume_down":
            Task { @MainActor in AudioDuckingManager.shared.markUserExplicitlyChangedVolume() }
            let delta = max(1, min(100, Int(value ?? "15") ?? 15))
            if let cur = CoreAudioVolume.getOutputVolume() {
                CoreAudioVolume.setOutputVolume(max(0.0, cur - Float(delta) / 100.0))
            } else {
                _ = runProcess("/usr/bin/osascript", arguments: ["-e", "set volume output volume ((output volume of (get volume settings)) - \(delta))"])
            }
            return value == nil ? "Turned the volume down." : "Turned the volume down by \(delta) percent."
        case "mute":
            Task { @MainActor in AudioDuckingManager.shared.markUserExplicitlyChangedVolume() }
            _ = runProcess("/usr/bin/osascript", arguments: ["-e", "set volume with output muted"])
            return "Muted your audio."
        case "unmute":
            Task { @MainActor in AudioDuckingManager.shared.markUserExplicitlyChangedVolume() }
            _ = runProcess("/usr/bin/osascript", arguments: ["-e", "set volume without output muted"])
            return "Unmuted your audio."
        case "enable_dark_mode":
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to true"])
            return res.exitCode == 0 ? "Switched to dark mode." : "I need Automation permission for System Events to change appearance."
        case "enable_light_mode":
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to false"])
            return res.exitCode == 0 ? "Switched to light mode." : "I need Automation permission for System Events to change appearance."
        case "toggle_dark_mode":
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"])
            return res.exitCode == 0 ? "Switched appearance mode." : "I need Automation permission for System Events to switch appearance."
        case "open_url":
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return "No URL provided."
            }
            let normalized = normalizeURL(raw)
            if let url = URL(string: normalized) {
                NSWorkspace.shared.open(url)
                return "Opened \(normalized)."
            }
            return "Invalid URL: \(raw)."
        default:
            return "Unsupported action: \(action)."
        }
    }

    func currentDateTimeSummary() -> String {
        let df = DateFormatter()
        df.dateStyle = .full
        df.timeStyle = .short
        return df.string(from: Date())
    }

    // MARK: - Power Tools: Clipboard, Media, Brightness, Windows, Screenshot, Spotlight & Instant Math

    func getClipboardText() -> String? {
        let str = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (str?.isEmpty == false) ? str : nil
    }

    func setClipboardText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func openStandardFolder(named rawName: String) -> String? {
        let lower = rawName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let map: [(keys: [String], url: URL, label: String)] = [
            (["downloads", "download", "downloads folder"], home.appendingPathComponent("Downloads"), "Downloads"),
            (["desktop", "desktop folder"], home.appendingPathComponent("Desktop"), "Desktop"),
            (["documents", "document", "documents folder"], home.appendingPathComponent("Documents"), "Documents"),
            (["pictures", "photos folder", "pictures folder"], home.appendingPathComponent("Pictures"), "Pictures"),
            (["movies", "movies folder"], home.appendingPathComponent("Movies"), "Movies"),
            (["applications", "applications folder", "apps folder"], URL(fileURLWithPath: "/Applications"), "Applications"),
            (["home", "home folder"], home, "Home")
        ]
        for entry in map {
            if entry.keys.contains(lower) {
                DispatchQueue.main.async {
                    NSWorkspace.shared.open(entry.url)
                }
                return "Opened \(entry.label)."
            }
        }
        return nil
    }

    func searchFilesSpotlight(query: String, openFirst: Bool = false) -> String {
        let cleaned = query.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        guard !cleaned.isEmpty else { return "Tell me the file name you want me to search for." }
        let escaped = cleaned.replacingOccurrences(of: "'", with: "\\'")
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let res = runProcess("/usr/bin/mdfind", arguments: [
            "-onlyin", homePath,
            "kMDItemFSName == '*\(escaped)*'cd"
        ])
        let paths = res.stdout
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.contains("/Library/") && !$0.contains("/.") && !$0.contains("/node_modules/") }

        guard !paths.isEmpty else {
            return "I couldn't find any files matching \(cleaned) in your home folder."
        }

        let topURLs = paths.prefix(4).map { URL(fileURLWithPath: $0) }
        if openFirst, let first = topURLs.first {
            DispatchQueue.main.async {
                NSWorkspace.shared.open(first)
            }
            return "Opened \(first.lastPathComponent) from \(prettyPath(first.deletingLastPathComponent()))."
        } else if let first = topURLs.first {
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([first])
            }
        }

        let names = topURLs.map { "\($0.lastPathComponent) in \(prettyPath($0.deletingLastPathComponent()))" }
        if names.count == 1 {
            return "Found \(names[0]) and revealed it in Finder."
        }
        return "Found \(paths.count) matches. Top results: \(names.joined(separator: ", ")). I revealed the first one in Finder."
    }

    func takeScreenshot() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmmss"
        let filename = "Sia-Screenshot-\(df.string(from: Date())).png"
        let dest = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        let res = runProcess("/usr/sbin/screencapture", arguments: ["-x", dest.path])
        if res.exitCode == 0, FileManager.default.fileExists(atPath: dest.path) {
            if let image = NSImage(contentsOf: dest) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            }
            return "Captured a screenshot, saved it to Desktop as \(filename), and copied it to your clipboard."
        }
        return "I couldn't take a screenshot. Make sure Screen Recording permission is allowed if prompted."
    }

    func controlMedia(action: String) -> String {
        let runningNames = Set(NSWorkspace.shared.runningApplications.compactMap { $0.localizedName?.lowercased() })
        let scriptAction: String
        let spoken: String

        switch action {
        case "play":
            scriptAction = "play"
            spoken = "Resumed playback."
        case "pause":
            scriptAction = "pause"
            spoken = "Paused playback."
        case "playpause":
            scriptAction = "playpause"
            spoken = "Toggled playback."
        case "next":
            scriptAction = "next track"
            spoken = "Skipped to the next track."
        case "previous":
            scriptAction = "previous track"
            spoken = "Went back to the previous track."
        default:
            return "Unsupported media action."
        }

        if runningNames.contains("spotify") {
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", "tell application \"Spotify\" to \(scriptAction)"])
            if res.exitCode == 0 { return spoken }
        }
        if runningNames.contains("music") {
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", "tell application \"Music\" to \(scriptAction)"])
            if res.exitCode == 0 { return spoken }
        }
        // Fallback for YouTube / Chrome tab play/pause via space or system media control
        if runningNames.contains("google chrome"), (action == "pause" || action == "play" || action == "playpause") {
            let js = action == "pause"
                ? "document.querySelectorAll('video,audio').forEach(e=>e.pause())"
                : (action == "play"
                    ? "document.querySelectorAll('video,audio').forEach(e=>e.play())"
                    : "const v=document.querySelector('video,audio'); if(v){ v.paused?v.play():v.pause(); }")
            let script = """
            tell application "Google Chrome"
                if (count of windows) > 0 then
                    execute active tab of front window javascript "\(js)"
                end if
            end tell
            """
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", script])
            if res.exitCode == 0 { return spoken }
        }

        return "No active Spotify or Music player was found to control."
    }

    func controlBrightness(direction: String) -> String {
        // Key code 144 = brightness up, 145 = brightness down on macOS
        let code = direction == "up" ? 144 : 145
        let script = """
        tell application "System Events"
            repeat 3 times
                key code \(code)
            end repeat
        end tell
        """
        let res = runProcess("/usr/bin/osascript", arguments: ["-e", script])
        if res.exitCode != 0 {
            return "I need Accessibility and System Events permission to adjust display brightness."
        }
        return direction == "up" ? "Turned the screen brightness up." : "Turned the screen brightness down."
    }

    func controlWindowOrSystem(action: String, targetApp: NSRunningApplication? = nil) -> String {
        switch action {
        case "minimize_window":
            if let targetApp, !targetApp.isTerminated {
                DispatchQueue.main.async {
                    targetApp.activate(options: [])
                }
            }
            let script = """
            tell application "System Events"
                keystroke "m" using command down
            end tell
            """
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", script])
            return res.exitCode == 0 ? "Minimized the active window." : "I need Accessibility permission to minimize windows."
        case "show_desktop":
            let script = """
            tell application "Finder" to activate
            tell application "System Events" to keystroke "h" using {command down, option down}
            """
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", script])
            return res.exitCode == 0 ? "Hid background windows to show your desktop." : "I need Accessibility permission to hide background windows."
        case "lock_screen":
            let script = """
            tell application "System Events" to keystroke "q" using {control down, command down}
            """
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", script])
            return res.exitCode == 0 ? "Locking your Mac." : "I need Accessibility permission to lock your screen."
        case "sleep_display":
            let res = runProcess("/usr/bin/pmset", arguments: ["displaysleepnow"])
            return res.exitCode == 0 ? "Putting your display to sleep." : "I couldn't put the display to sleep."
        case "empty_trash":
            let script = """
            tell application "Finder"
                if (count of items in trash) > 0 then
                    empty trash
                    return "emptied"
                else
                    return "empty"
                end if
            end tell
            """
            let res = runProcess("/usr/bin/osascript", arguments: ["-e", script])
            if res.exitCode != 0 {
                return "I need Finder Automation permission to empty your Trash."
            }
            return res.stdout.contains("emptied") ? "Emptied your Trash." : "Your Trash is already empty."
        default:
            return "Done."
        }
    }

    func quickBatterySummary() -> String {
        let (pct, charging) = fetchBatteryMetrics()
        guard let pct else { return "Your Mac is plugged into desktop power." }
        return charging
            ? "Your battery is at \(pct) percent and currently charging."
            : "Your battery is at \(pct) percent on battery power."
    }

    func quickStorageSummary() -> String {
        let (free, total) = fetchDiskMetrics()
        guard total > 0 else { return "I couldn't read disk storage right now." }
        let used = max(0, total - free)
        return String(format: "You have %.1f gigabytes free out of %.0f gigabytes total, with %.1f gigabytes used.", free, total, used)
    }

    func quickNetworkSummary() -> String {
        let en0 = runProcess("/usr/sbin/ipconfig", arguments: ["getifaddr", "en0"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let en1 = en0.isEmpty ? runProcess("/usr/sbin/ipconfig", arguments: ["getifaddr", "en1"]).stdout.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let ip = !en0.isEmpty ? en0 : en1
        if !ip.isEmpty {
            return "You're connected to the network with local IP address \(ip)."
        }
        return "I couldn't detect an active Wi-Fi or Ethernet IP address right now."
    }

    /// Instant zero-latency calculator & unit converter for spoken math / conversions.
    func evaluateQuickMathOrConversion(_ prompt: String) -> String? {
        let lower = prompt.lowercased()
            .replacingOccurrences(of: "?", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Percentage: "what is 18% of 450" / "18 percent of 450"
        let pctPattern = #"(?:what(?:'s| is)\s+|calculate\s+)?(-?\d+(?:\.\d+)?)\s*(?:%|percent)\s+of\s+(-?\d+(?:\.\d+)?)"#
        if let regex = try? NSRegularExpression(pattern: pctPattern),
           let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let r1 = Range(m.range(at: 1), in: lower), let r2 = Range(m.range(at: 2), in: lower),
           let p = Double(lower[r1]), let total = Double(lower[r2]) {
            let val = (p / 100.0) * total
            return "\(formatNum(p)) percent of \(formatNum(total)) is \(formatNum(val))."
        }

        // 2. Unit conversions: "convert 100 km to miles", "32 celsius to fahrenheit", "70 kg in lbs"
        let convPattern = #"(?:^|\b)(?:convert\s+|what(?:'s| is)\s+)?(-?\d+(?:\.\d+)?)\s*(°?c|celsius|°?f|fahrenheit|km|kilometers?|mi|miles?|kg|kilograms?|lbs?|pounds?|cm|centimeters?|inch|inches|ft|feet|foot|meters?|gb|gigabytes?|mb|megabytes?)\b\s+(?:to|in|into)\s+(°?c|celsius|°?f|fahrenheit|km|kilometers?|mi|miles?|kg|kilograms?|lbs?|pounds?|cm|centimeters?|inch|inches|ft|feet|foot|meters?|gb|gigabytes?|mb|megabytes?)\b"#
        if let regex = try? NSRegularExpression(pattern: convPattern),
           let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let rVal = Range(m.range(at: 1), in: lower),
           let rFrom = Range(m.range(at: 2), in: lower),
           let rTo = Range(m.range(at: 3), in: lower),
           let value = Double(lower[rVal]) {
            let from = normalizeUnit(String(lower[rFrom]))
            let to = normalizeUnit(String(lower[rTo]))
            if let converted = convertUnits(value: value, from: from, to: to) {
                return "\(formatNum(value)) \(from) is \(formatNum(converted)) \(to)."
            }
        }

        // 3. Spoken or symbolic arithmetic: "what is 245 times 18", "1200 / 15", "48 plus 73"
        // Uses a 100% crash-safe pure-Swift recursive-descent parser (never NSExpression which can throw ObjC exceptions!)
        var expr = lower
        expr = expr.replacingOccurrences(of: #"^(?:what(?:'s| is)|calculate|compute|how much is)\s+"#, with: "", options: .regularExpression)
        expr = expr.replacingOccurrences(of: " multiplied by ", with: " * ")
        expr = expr.replacingOccurrences(of: " times ", with: " * ")
        expr = expr.replacingOccurrences(of: " x ", with: " * ")
        expr = expr.replacingOccurrences(of: " divided by ", with: " / ")
        expr = expr.replacingOccurrences(of: " over ", with: " / ")
        expr = expr.replacingOccurrences(of: " plus ", with: " + ")
        expr = expr.replacingOccurrences(of: " minus ", with: " - ")
        expr = expr.replacingOccurrences(of: " to the power of ", with: " ^ ")
        expr = expr.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "=")))

        let strictMathPattern = #"^[\d\.\s\(\)\+\-\*\/\^]+$"#
        if expr.range(of: strictMathPattern, options: .regularExpression) != nil,
           expr.rangeOfCharacter(from: CharacterSet(charactersIn: "+-*/^")) != nil,
           expr.rangeOfCharacter(from: .decimalDigits) != nil {
            if let val = SafeMathEvaluator.evaluate(expr), val.isFinite {
                return "That equals \(formatNum(val))."
            }
        }

        return nil
    }

    private func normalizeUnit(_ u: String) -> String {
        switch u.replacingOccurrences(of: "°", with: "") {
        case "c", "celsius": return "celsius"
        case "f", "fahrenheit": return "fahrenheit"
        case "km", "kilometer", "kilometers": return "kilometers"
        case "mi", "mile", "miles": return "miles"
        case "kg", "kilogram", "kilograms": return "kilograms"
        case "lb", "lbs", "pound", "pounds": return "pounds"
        case "cm", "centimeter", "centimeters": return "centimeters"
        case "in", "inch", "inches": return "inches"
        case "ft", "feet", "foot": return "feet"
        case "m", "meter", "meters": return "meters"
        case "gb", "gigabyte", "gigabytes": return "gigabytes"
        case "mb", "megabyte", "megabytes": return "megabytes"
        default: return u
        }
    }

    private func convertUnits(value: Double, from: String, to: String) -> Double? {
        switch (from, to) {
        case ("celsius", "fahrenheit"): return value * 9.0 / 5.0 + 32.0
        case ("fahrenheit", "celsius"): return (value - 32.0) * 5.0 / 9.0
        case ("kilometers", "miles"): return value * 0.621371
        case ("miles", "kilometers"): return value / 0.621371
        case ("kilograms", "pounds"): return value * 2.20462
        case ("pounds", "kilograms"): return value / 2.20462
        case ("centimeters", "inches"): return value / 2.54
        case ("inches", "centimeters"): return value * 2.54
        case ("meters", "feet"): return value * 3.28084
        case ("feet", "meters"): return value / 3.28084
        case ("gigabytes", "megabytes"): return value * 1024.0
        case ("megabytes", "gigabytes"): return value / 1024.0
        default: return nil
        }
    }

    private func formatNum(_ v: Double) -> String {
        if abs(v.rounded() - v) < 0.0001 {
            return String(Int(v.rounded()))
        }
        return String(format: "%.2f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    // MARK: - Low-Level System Probes

    private struct RawProc {
        let pid: Int
        let cpu: Double
        let rssKB: Double
        let command: String
    }

    private func fetchRawProcesses() -> [RawProc] {
        let res = runProcess("/bin/ps", arguments: ["-axo", "pid=,pcpu=,rss=,comm="])
        guard res.exitCode == 0 else { return [] }

        var list: [RawProc] = []
        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 4,
                  let pid = Int(parts[0]),
                  let cpu = Double(parts[1]),
                  let rss = Double(parts[2]) else { continue }

            let rawPath = String(parts[3])
            let shortName = URL(fileURLWithPath: rawPath).lastPathComponent
            list.append(RawProc(pid: pid, cpu: cpu, rssKB: rss, command: shortName))
        }
        return list
    }

    private func buildAppAndProcessSummaries(rawProcesses: [RawProc], frontmostPID: pid_t?) -> ([RunningAppSummary], [ProcessMetric]) {
        let procByPID = Dictionary(uniqueKeysWithValues: rawProcesses.map { ($0.pid, $0) })

        let guiApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let guiPIDs = Set(guiApps.map { Int($0.processIdentifier) })

        var appSummaries: [RunningAppSummary] = guiApps.map { app in
            let pid = Int(app.processIdentifier)
            let name = app.localizedName ?? "App"
            let raw = procByPID[pid]
            let helpers = rawProcesses.filter { p in
                p.pid != pid && p.command.localizedCaseInsensitiveContains(name) && name.count >= 4
            }
            let totalCPU = (raw?.cpu ?? 0) + helpers.reduce(0) { $0 + $1.cpu }
            let totalMB = ((raw?.rssKB ?? 0) + helpers.reduce(0) { $0 + $1.rssKB }) / 1024.0

            return RunningAppSummary(
                pid: pid,
                name: name,
                bundleIdentifier: app.bundleIdentifier ?? "",
                isActive: app.processIdentifier == frontmostPID,
                cpuPercent: (totalCPU * 10).rounded() / 10,
                memoryMB: totalMB.rounded()
            )
        }

        appSummaries.sort { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            if abs(lhs.cpuPercent - rhs.cpuPercent) > 1.5 { return lhs.cpuPercent > rhs.cpuPercent }
            return lhs.memoryMB > rhs.memoryMB
        }

        let topProcs: [ProcessMetric] = rawProcesses
            .filter { $0.cpu >= 1.0 || $0.rssKB >= 150_000 || devProcessKeywords.contains($0.command.lowercased()) }
            .sorted { ($0.cpu * 10 + $0.rssKB / 50_000) > ($1.cpu * 10 + $1.rssKB / 50_000) }
            .prefix(14)
            .map { p in
                let lower = p.command.lowercased()
                let category: String
                if guiPIDs.contains(p.pid) {
                    category = "App"
                } else if devProcessKeywords.contains(where: { lower.contains($0) }) {
                    category = "Dev/Background"
                } else {
                    category = "System"
                }
                return ProcessMetric(
                    pid: p.pid,
                    name: p.command,
                    cpuPercent: (p.cpu * 10).rounded() / 10,
                    memoryMB: (p.rssKB / 1024.0).rounded(),
                    category: category
                )
            }

        return (appSummaries, topProcs)
    }

    private func getFrontmostWindowTitle(for pid: pid_t?) -> String {
        guard let pid else { return "" }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return ""
        }
        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let title = info[kCGWindowName as String] as? String,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return title
        }
        return ""
    }

    private func fetchListeningDevPorts() -> [ListeningPortInfo] {
        let res = runProcess("/usr/sbin/lsof", arguments: ["-nP", "-iTCP", "-sTCP:LISTEN"])
        guard res.exitCode == 0 else { return [] }

        var seen = Set<String>()
        var servers: [ListeningPortInfo] = []

        for line in res.stdout.split(separator: "\n").dropFirst() {
            let cols = line.split(omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard cols.count >= 9, let pid = Int(cols[1]) else { continue }
            let procName = String(cols[0])
            let addr = String(cols[8])
            guard let colonIdx = addr.lastIndex(of: ":") else { continue }
            let port = String(addr[addr.index(after: colonIdx)...])
            if ["ControlCe", "rapportd", "AirPlayXP", "sharingd"].contains(where: { procName.hasPrefix($0) }) {
                continue
            }
            let key = "\(procName)-\(port)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            servers.append(ListeningPortInfo(pid: pid, processName: procName, port: port))
        }
        return servers
    }

    private func fetchMemoryMetrics() -> (usedGB: Double, totalGB: Double, pressure: String) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / (1024 * 1024 * 1024)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        guard kr == KERN_SUCCESS else {
            return (0, totalGB, "Unknown")
        }

        let pageSize = Double(vm_kernel_page_size)
        let active = Double(stats.active_count) * pageSize
        let wired = Double(stats.wire_count) * pageSize
        let compressed = Double(stats.compressor_page_count) * pageSize
        let usedGB = (active + wired + compressed) / (1024 * 1024 * 1024)

        let ratio = usedGB / max(1, totalGB)
        let pressure = ratio > 0.85 ? "High" : (ratio > 0.68 ? "Moderate" : "Normal")
        return (min(totalGB, usedGB), totalGB, pressure)
    }

    private func fetchBatteryMetrics() -> (percent: Int?, isCharging: Bool) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, false)
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey as String] as? Int,
                  let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                  maxCap > 0 else { continue }
            let pct = Int((Double(current) / Double(maxCap)) * 100.0)
            let state = (desc[kIOPSPowerSourceStateKey as String] as? String) ?? ""
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? (state == kIOPSACPowerValue)
            return (pct, isCharging)
        }
        return (nil, false)
    }

    private func fetchDiskMetrics() -> (freeGB: Double, totalGB: Double) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) else {
            return (0, 0)
        }
        let free = Double(values.volumeAvailableCapacityForImportantUsage ?? 0) / 1_000_000_000.0
        let total = Double(values.volumeTotalCapacity ?? 0) / 1_000_000_000.0
        return (free, total)
    }

    private func formatUptime(_ seconds: TimeInterval) -> String {
        let totalMins = Int(seconds / 60)
        let days = totalMins / (60 * 24)
        let hours = (totalMins % (60 * 24)) / 60
        let mins = totalMins % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }

    func runProcessAsync(_ launchPath: String, arguments: [String]) async -> (stdout: String, exitCode: Int32) {
        await Task.detached(priority: .userInitiated) {
            self.runProcess(launchPath, arguments: arguments)
        }.value
    }

    private func runProcess(_ launchPath: String, arguments: [String]) -> (stdout: String, exitCode: Int32) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = arguments

        let pipe = Pipe()
        proc.standardOutput = pipe
        // Send stderr to nullDevice so an unread stderr pipe buffer can NEVER fill and deadlock!
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (String(data: data, encoding: .utf8) ?? "", proc.terminationStatus)
        } catch {
            return ("", -1)
        }
    }
}

// MARK: - Crash-Safe Pure-Swift Arithmetic Evaluator (Replaces Unsafe NSExpression)

struct SafeMathEvaluator {
    private let chars: [Character]
    private var idx: Int = 0

    static func evaluate(_ input: String) -> Double? {
        var parser = SafeMathEvaluator(chars: Array(input.filter { !$0.isWhitespace }))
        guard let value = parser.parseExpression(), parser.idx == parser.chars.count, value.isFinite else {
            return nil
        }
        return value
    }

    private mutating func parseExpression() -> Double? {
        guard var left = parseTerm() else { return nil }
        while idx < chars.count {
            let op = chars[idx]
            if op == "+" || op == "-" {
                idx += 1
                guard let right = parseTerm() else { return nil }
                left = (op == "+") ? (left + right) : (left - right)
            } else {
                break
            }
        }
        return left
    }

    private mutating func parseTerm() -> Double? {
        guard var left = parsePower() else { return nil }
        while idx < chars.count {
            let op = chars[idx]
            if op == "*" || op == "/" {
                idx += 1
                guard let right = parsePower() else { return nil }
                if op == "/" {
                    guard abs(right) > 1e-12 else { return nil }
                    left /= right
                } else {
                    left *= right
                }
            } else {
                break
            }
        }
        return left
    }

    private mutating func parsePower() -> Double? {
        guard let base = parseUnary() else { return nil }
        if idx < chars.count && chars[idx] == "^" {
            idx += 1
            guard let exp = parsePower() else { return nil }
            return pow(base, exp)
        }
        return base
    }

    private mutating func parseUnary() -> Double? {
        if idx < chars.count && chars[idx] == "+" {
            idx += 1
            return parseUnary()
        }
        if idx < chars.count && chars[idx] == "-" {
            idx += 1
            guard let v = parseUnary() else { return nil }
            return -v
        }
        return parsePrimary()
    }

    private mutating func parsePrimary() -> Double? {
        guard idx < chars.count else { return nil }
        if chars[idx] == "(" {
            idx += 1
            guard let inner = parseExpression(), idx < chars.count, chars[idx] == ")" else { return nil }
            idx += 1
            return inner
        }
        let start = idx
        var sawDot = false
        while idx < chars.count {
            let c = chars[idx]
            if c.isNumber {
                idx += 1
            } else if c == "." && !sawDot {
                sawDot = true
                idx += 1
            } else {
                break
            }
        }
        guard idx > start else { return nil }
        return Double(String(chars[start..<idx]))
    }
}

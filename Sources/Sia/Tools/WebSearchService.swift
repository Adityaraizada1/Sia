import Foundation

/// Live, zero-API-key Web Search & Real-Time Knowledge Engine for Sia.
/// Combines DuckDuckGo Instant Answer JSON, DuckDuckGo organic web results,
/// Google News RSS (for fresh/current events), Wikipedia MediaWiki API (for encyclopedic facts),
/// and Open-Meteo (for live real-time weather).
final class WebSearchService: @unchecked Sendable {
    static let shared = WebSearchService()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6.0
        config.timeoutIntervalForResource = 10.0
        config.httpAdditionalHeaders = [
            "Accept-Language": "en-US,en;q=0.9"
        ]
        self.session = URLSession(configuration: config)
    }

    // MARK: - Public Search API

    func search(query rawQuery: String, preferNews: Bool = false) async -> WebSearchBundle {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        let googleURL = "https://www.google.com/search?q=\(encoded)"

        guard !query.isEmpty else {
            return WebSearchBundle(query: query, instantAnswer: nil, results: [], searchPageURL: googleURL)
        }

        // Fast-path for live weather queries ("weather in Mumbai", "temperature in Tokyo")
        if let weatherCity = extractWeatherCity(from: query),
           let weatherBundle = await fetchLiveWeather(city: weatherCity, originalQuery: query, searchPageURL: googleURL) {
            return weatherBundle
        }

        let isNewsQuery = preferNews || looksLikeNewsOrCurrentEvent(query)

        async let instantTask = fetchDuckDuckGoInstant(query: query)
        async let htmlTask = fetchDuckDuckGoOrganic(query: query)
        async let wikiTask = fetchWikipediaResults(query: query)
        async let newsTask = isNewsQuery ? fetchGoogleNewsRSS(query: query) : []

        let (instantAnswer, instantResults) = await instantTask
        let organicResults = await htmlTask
        let wikiResults = await wikiTask
        let newsResults = await newsTask

        var merged: [WebSearchResult] = []
        if isNewsQuery {
            merged.append(contentsOf: newsResults.prefix(5))
            merged.append(contentsOf: organicResults.prefix(4))
            merged.append(contentsOf: instantResults.prefix(2))
            merged.append(contentsOf: wikiResults.prefix(2))
        } else {
            merged.append(contentsOf: organicResults.prefix(5))
            merged.append(contentsOf: instantResults.prefix(3))
            merged.append(contentsOf: wikiResults.prefix(3))
        }

        // If general search returned nothing (e.g. brand-new breaking topic), try News RSS as fallback
        if merged.isEmpty && !isNewsQuery {
            let fallbackNews = await fetchGoogleNewsRSS(query: query)
            merged.append(contentsOf: fallbackNews.prefix(5))
        }

        // Deduplicate by normalized URL or title
        var seenURLs = Set<String>()
        var seenTitles = Set<String>()
        var deduped: [WebSearchResult] = []
        for item in merged {
            let normURL = item.url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let normTitle = item.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normURL.isEmpty, !normTitle.isEmpty else { continue }
            if seenURLs.insert(normURL).inserted && seenTitles.insert(normTitle).inserted {
                deduped.append(item)
            }
            if deduped.count >= 8 { break }
        }

        return WebSearchBundle(
            query: query,
            instantAnswer: instantAnswer,
            results: deduped,
            searchPageURL: googleURL
        )
    }

    func formatForLLM(_ bundle: WebSearchBundle) -> String {
        var lines: [String] = []
        lines.append("LIVE WEB SEARCH RESULTS FOR: \"\(bundle.query)\"")
        if let instant = bundle.instantAnswer, !instant.isEmpty {
            lines.append("Direct Summary: \(instant)")
        }
        if bundle.results.isEmpty {
            lines.append("No web snippets were retrieved.")
        } else {
            for (idx, item) in bundle.results.prefix(6).enumerated() {
                lines.append("[\(idx + 1)] \(item.title) (\(item.displayDomain))")
                if !item.snippet.isEmpty {
                    lines.append("    \(item.snippet)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    func buildNativeAnswer(from bundle: WebSearchBundle) -> String {
        if let instant = bundle.instantAnswer, !instant.isEmpty {
            return trimToSpokenLength(instant, maxChars: 340)
        }
        if let first = bundle.results.first {
            if !first.snippet.isEmpty {
                let lead = "According to \(first.displayDomain), \(first.snippet)"
                return trimToSpokenLength(lead, maxChars: 340)
            }
            let topTitles = bundle.results.prefix(3).map(\.title).joined(separator: "; ")
            return "Here are the top web results for \(bundle.query): \(topTitles)."
        }
        return "I couldn't reach web results for \(bundle.query) right now, but you can open the search directly in your browser."
    }

    // MARK: - Live Weather via Open-Meteo (Zero Key, Accurate Real-Time Data)

    private func extractWeatherCity(from query: String) -> String? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lower.contains("weather") || lower.contains("temperature") || lower.contains("forecast") || lower.contains("how hot") || lower.contains("how cold") || lower.contains("is it raining") else {
            return nil
        }
        let patterns = [
            #"(?i)(?:weather|temperature|forecast|raining|hot|cold)(?:\s+like)?\s+(?:in|at|for|of)\s+([a-zA-Z\s,.-]{2,40}?)(?:\s+(?:today|tomorrow|now|right now|this week)|\?|$)"#,
            #"(?i)^([a-zA-Z\s.-]{2,35}?)\s+(?:weather|temperature|forecast)(?:\s+today|\s+now|\?|$)"#
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat),
               let m = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
               let r = Range(m.range(at: 1), in: query) {
                let city = String(query[r])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                let blocked = ["the", "current", "today", "todays", "local", "my", "outside", "what", "whats", "what is"]
                if !city.isEmpty && !blocked.contains(city.lowercased()) {
                    return city
                }
            }
        }
        return nil
    }

    private func fetchLiveWeather(city: String, originalQuery: String, searchPageURL: String) async -> WebSearchBundle? {
        guard let encodedCity = city.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let geoURL = URL(string: "https://geocoding-api.open-meteo.com/v1/search?name=\(encodedCity)&count=1&language=en&format=json") else {
            return nil
        }

        do {
            let (geoData, geoResp) = try await session.data(from: geoURL)
            guard (geoResp as? HTTPURLResponse)?.statusCode == 200,
                  let geoJSON = try JSONSerialization.jsonObject(with: geoData) as? [String: Any],
                  let results = geoJSON["results"] as? [[String: Any]],
                  let place = results.first,
                  let lat = place["latitude"] as? Double,
                  let lon = place["longitude"] as? Double else {
                return nil
            }

            let placeName = (place["name"] as? String) ?? city
            let country = (place["country"] as? String) ?? ""
            let fullPlace = country.isEmpty ? placeName : "\(placeName), \(country)"

            guard let forecastURL = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m&daily=temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=1") else {
                return nil
            }

            let (wData, wResp) = try await session.data(from: forecastURL)
            guard (wResp as? HTTPURLResponse)?.statusCode == 200,
                  let wJSON = try JSONSerialization.jsonObject(with: wData) as? [String: Any],
                  let current = wJSON["current"] as? [String: Any],
                  let tempC = current["temperature_2m"] as? Double else {
                return nil
            }

            let feelsC = (current["apparent_temperature"] as? Double) ?? tempC
            let humidity = (current["relative_humidity_2m"] as? Double) ?? 0
            let wind = (current["wind_speed_10m"] as? Double) ?? 0
            let code = (current["weather_code"] as? Int) ?? 0
            let condition = describeWMOCode(code)

            var highLow = ""
            if let daily = wJSON["daily"] as? [String: Any],
               let maxArr = daily["temperature_2m_max"] as? [Double],
               let minArr = daily["temperature_2m_min"] as? [Double],
               let hi = maxArr.first, let lo = minArr.first {
                highLow = String(format: " Today's high is %.0f°C and low is %.0f°C.", hi, lo)
            }

            let tempF = tempC * 9.0 / 5.0 + 32.0
            let summary = String(
                format: "Right now in %@, it's %.0f°C (%.0f°F) with %@, feeling like %.0f°C. Humidity is %.0f%% and wind is %.0f km/h.%@",
                fullPlace, tempC, tempF, condition, feelsC, humidity, wind, highLow
            )

            let card = WebSearchResult(
                title: "Live Weather in \(fullPlace)",
                url: searchPageURL,
                displayDomain: "open-meteo.com",
                snippet: summary,
                source: "Live Weather"
            )
            return WebSearchBundle(
                query: originalQuery,
                instantAnswer: summary,
                results: [card],
                searchPageURL: searchPageURL
            )
        } catch {
            return nil
        }
    }

    private func describeWMOCode(_ code: Int) -> String {
        switch code {
        case 0: return "clear skies"
        case 1, 2: return "partly cloudy skies"
        case 3: return "overcast skies"
        case 45, 48: return "foggy conditions"
        case 51, 53, 55: return "light drizzle"
        case 61, 63, 65: return "rain"
        case 66, 67: return "freezing rain"
        case 71, 73, 75, 77: return "snow"
        case 80, 81, 82: return "rain showers"
        case 85, 86: return "snow showers"
        case 95, 96, 99: return "thunderstorms"
        default: return "mixed weather"
        }
    }

    // MARK: - Provider 1: DuckDuckGo Instant Answer JSON API

    private func fetchDuckDuckGoInstant(query: String) async -> (String?, [WebSearchResult]) {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.duckduckgo.com/?q=\(encoded)&format=json&no_html=1&skip_disambig=1") else {
            return (nil, [])
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        req.setValue("SiaAssistant/1.7 (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (nil, [])
            }

            var instant: String? = nil
            var results: [WebSearchResult] = []

            if let answer = (json["Answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty {
                instant = decodeHTMLEntities(answer)
            }

            let abstractText = decodeHTMLEntities((json["AbstractText"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let abstractURL = (json["AbstractURL"] as? String) ?? ""
            let heading = decodeHTMLEntities((json["Heading"] as? String) ?? query)

            if !abstractText.isEmpty {
                if instant == nil { instant = abstractText }
                if !abstractURL.isEmpty {
                    results.append(WebSearchResult(
                        title: heading.isEmpty ? query : heading,
                        url: abstractURL,
                        displayDomain: extractDomain(from: abstractURL),
                        snippet: trimToSpokenLength(abstractText, maxChars: 200),
                        source: (json["AbstractSource"] as? String) ?? "Instant"
                    ))
                }
            }

            if let related = json["RelatedTopics"] as? [[String: Any]] {
                for topic in related.prefix(4) {
                    if let text = topic["Text"] as? String,
                       let firstURL = topic["FirstURL"] as? String,
                       !text.isEmpty, !firstURL.isEmpty {
                        let cleanText = decodeHTMLEntities(text)
                        let parts = cleanText.components(separatedBy: " - ")
                        let title = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? query
                        let snippet = parts.count > 1 ? parts.dropFirst().joined(separator: " - ") : cleanText
                        results.append(WebSearchResult(
                            title: String(title.prefix(90)),
                            url: firstURL,
                            displayDomain: extractDomain(from: firstURL),
                            snippet: trimToSpokenLength(snippet, maxChars: 180),
                            source: "Web"
                        ))
                    }
                }
            }

            return (instant, results)
        } catch {
            return (nil, [])
        }
    }

    // MARK: - Provider 2: DuckDuckGo Organic Web Search

    private func fetchDuckDuckGoOrganic(query: String) async -> [WebSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://html.duckduckgo.com/html/?q=\(encoded)") else {
            return []
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.8
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let html = String(data: data, encoding: .utf8) else {
                return []
            }

            // Respectfully bail out if an anti-bot or challenge page is returned
            let lowerHTML = html.lowercased()
            if lowerHTML.contains("anomaly-modal") || lowerHTML.contains("captcha") || lowerHTML.contains("confirm you are human") {
                return []
            }

            return parseDuckDuckGoHTML(html)
        } catch {
            return []
        }
    }

    private func parseDuckDuckGoHTML(_ html: String) -> [WebSearchResult] {
        // Parse per-result block so title, URL, and snippet NEVER become misaligned even if ads or empty snippets exist!
        let linkPattern = #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#
        let snippetPattern = #"class="result__snippet"[^>]*>([\s\S]*?)</(?:a|div|span)>"#

        guard let linkRegex = try? NSRegularExpression(pattern: linkPattern, options: [.caseInsensitive]),
              let snippetRegex = try? NSRegularExpression(pattern: snippetPattern, options: [.caseInsensitive]) else {
            return []
        }

        let blocks = html.components(separatedBy: "class=\"result results_links")
        var results: [WebSearchResult] = []

        for block in blocks.dropFirst() {
            let blockRange = NSRange(block.startIndex..., in: block)
            guard let linkMatch = linkRegex.firstMatch(in: block, range: blockRange),
                  let hrefRange = Range(linkMatch.range(at: 1), in: block),
                  let titleRange = Range(linkMatch.range(at: 2), in: block) else {
                continue
            }

            let rawHref = decodeHTMLEntities(String(block[hrefRange]))
            let resolvedURL = unwrapDuckDuckGoURL(rawHref)
            guard resolvedURL.hasPrefix("http://") || resolvedURL.hasPrefix("https://") else { continue }
            if resolvedURL.contains("duckduckgo.com/y.js") || resolvedURL.contains("duckduckgo.com/l/?") { continue }

            let title = stripHTMLTags(decodeHTMLEntities(String(block[titleRange])))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            var snippet = ""
            if let sMatch = snippetRegex.firstMatch(in: block, range: blockRange),
               let sRange = Range(sMatch.range(at: 1), in: block) {
                snippet = stripHTMLTags(decodeHTMLEntities(String(block[sRange])))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }

            results.append(WebSearchResult(
                title: title,
                url: resolvedURL,
                displayDomain: extractDomain(from: resolvedURL),
                snippet: trimToSpokenLength(snippet, maxChars: 220),
                source: "Web"
            ))
            if results.count >= 7 { break }
        }
        return results
    }

    private func unwrapDuckDuckGoURL(_ raw: String) -> String {
        var str = raw
        if str.hasPrefix("//") { str = "https:" + str }
        if let comps = URLComponents(string: str),
           let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value,
           !uddg.isEmpty {
            return uddg
        }
        return str
    }

    // MARK: - Provider 3: Wikipedia MediaWiki API (Ultra-Reliable Factual Grounding)

    private func fetchWikipediaResults(query: String) async -> [WebSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://en.wikipedia.org/w/api.php?action=query&list=search&srsearch=\(encoded)&srlimit=3&format=json&utf8=1") else {
            return []
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        req.setValue("SiaAssistant/1.7 (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let queryObj = json["query"] as? [String: Any],
                  let items = queryObj["search"] as? [[String: Any]] else {
                return []
            }

            var results: [WebSearchResult] = []
            for item in items.prefix(3) {
                guard let title = item["title"] as? String else { continue }
                let rawSnippet = (item["snippet"] as? String) ?? ""
                let cleanSnippet = stripHTMLTags(decodeHTMLEntities(rawSnippet))
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let slug = title.replacingOccurrences(of: " ", with: "_")
                    .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
                let pageURL = "https://en.wikipedia.org/wiki/\(slug)"

                results.append(WebSearchResult(
                    title: title,
                    url: pageURL,
                    displayDomain: "en.wikipedia.org",
                    snippet: cleanSnippet,
                    source: "Wikipedia"
                ))
            }
            return results
        } catch {
            return []
        }
    }

    // MARK: - Provider 4: Google News RSS (Real-Time Breaking News & Current Events)

    private func fetchGoogleNewsRSS(query: String) async -> [WebSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://news.google.com/rss/search?q=\(encoded)&hl=en-US&gl=US&ceid=US:en") else {
            return []
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 4.5
        req.setValue("SiaAssistant/1.7 (macOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            let parser = SimpleRSSParser(data: data)
            return parser.parse(limit: 5)
        } catch {
            return []
        }
    }

    // MARK: - Helpers

    private func looksLikeNewsOrCurrentEvent(_ query: String) -> Bool {
        let lower = query.lowercased()
        let signals = [
            "news", "latest", "today", "yesterday", "this week", "this month",
            "current", "recent", "update", "updates", "score", "match", "won",
            "winner", "election", "price", "stock", "bitcoin", "crypto", "release",
            "2025", "2026", "2027", "happening", "trending", "breaking"
        ]
        return signals.contains(where: { lower.contains($0) })
    }

    private func extractDomain(from urlString: String) -> String {
        guard let host = URL(string: urlString)?.host else { return "web" }
        return host.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
    }

    private func stripHTMLTags(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private func decodeHTMLEntities(_ raw: String) -> String {
        var s = raw
        let map: [(String, String)] = [
            ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&#x27;", "'"),
            ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "...")
        ]
        for (entity, char) in map {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s
    }

    private func trimToSpokenLength(_ text: String, maxChars: Int) -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > maxChars else { return cleaned }
        let prefix = String(cleaned.prefix(maxChars))
        if let lastDot = prefix.lastIndex(of: ".") {
            return String(prefix[...lastDot])
        }
        return prefix + "..."
    }
}

// MARK: - Lightweight Foundation XMLParser for Google News RSS

private final class SimpleRSSParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var results: [WebSearchResult] = []
    private var limit: Int = 5

    private var insideItem = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentPubDate = ""
    private var currentSource = ""

    init(data: Data) {
        self.data = data
    }

    func parse(limit: Int) -> [WebSearchResult] {
        self.limit = limit
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return results
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        if elementName == "item" {
            insideItem = true
            currentTitle = ""
            currentLink = ""
            currentPubDate = ""
            currentSource = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        switch currentElement {
        case "title": currentTitle += string
        case "link": currentLink += string
        case "pubDate": currentPubDate += string
        case "source": currentSource += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "item" && insideItem {
            insideItem = false
            guard results.count < limit else {
                parser.abortParsing()
                return
            }
            let title = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let link = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = currentSource.trimmingCharacters(in: .whitespacesAndNewlines)
            let pubDate = currentPubDate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !link.isEmpty else { return }

            let shortDate = Self.formatShortDate(pubDate)
            let snippet = [source.isEmpty ? nil : source, shortDate.isEmpty ? nil : shortDate]
                .compactMap { $0 }
                .joined(separator: " · ")

            results.append(WebSearchResult(
                title: title,
                url: link,
                displayDomain: source.isEmpty ? "news.google.com" : source,
                snippet: snippet.isEmpty ? "Latest news result" : snippet,
                source: "News"
            ))
        }
    }

    private static func formatShortDate(_ rfc822: String) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        guard let date = df.date(from: rfc822) else { return "" }
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        return rel.localizedString(for: date, relativeTo: Date())
    }
}

import Foundation

// MARK: - Ollama API Models

enum OllamaError: LocalizedError {
    case unreachable(String)
    case noModelsInstalled
    case toolsNotSupported
    case apiError(String)

    var errorDescription: String? {
        switch self {
        case .unreachable(let url):
            return "Ollama isn't running at \(url). Launch Ollama or run `ollama serve`."
        case .noModelsInstalled:
            return "No Ollama models installed yet. Run `ollama pull qwen2.5:7b` in Terminal."
        case .toolsNotSupported:
            return "Selected Ollama model does not support native tool calling."
        case .apiError(let msg):
            return msg
        }
    }
}

struct OllamaTagsResponse: Decodable {
    struct ModelTag: Decodable {
        let name: String
    }
    let models: [ModelTag]
}

struct OllamaChatMessage: Codable {
    let role: String // "system", "user", "assistant", "tool"
    let content: String
    let toolCalls: [OllamaToolCall]?
    let toolName: String?
    let images: [String]?

    enum CodingKeys: String, CodingKey {
        case role
        case content
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
        case images
    }

    init(
        role: String,
        content: String,
        toolCalls: [OllamaToolCall]? = nil,
        toolName: String? = nil,
        images: [String]? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolName = toolName
        self.images = images
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.role = try container.decodeIfPresent(String.self, forKey: .role) ?? "assistant"
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.toolCalls = try container.decodeIfPresent([OllamaToolCall].self, forKey: .toolCalls)
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        self.images = try container.decodeIfPresent([String].self, forKey: .images)
    }
}

struct OllamaToolCall: Codable {
    struct FunctionCall: Codable {
        let name: String
        let arguments: [String: JSONValue]?
    }
    let function: FunctionCall
}

/// Flexible recursive JSON value decoder/encoder for tool arguments from local LLMs.
enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        case .array(let arr):
            return arr.compactMap(\.stringValue).joined(separator: ", ")
        case .object, .null:
            return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .number(let n): return Int(n.rounded())
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let obj) = self { return obj }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .array(let arr): try container.encode(arr)
        case .object(let obj): try container.encode(obj)
        case .null: try container.encodeNil()
        }
    }
}

struct OllamaChatResponse: Decodable {
    let message: OllamaChatMessage
    let done: Bool?
}

private struct OllamaStreamChunk: Decodable {
    struct PartialMessage: Decodable {
        let role: String?
        let content: String?
    }
    let message: PartialMessage?
    let done: Bool?
}

// MARK: - Ollama HTTP Client (Streaming + Keep-Alive Warmth)

final class OllamaClient {
    static let shared = OllamaClient()

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: config)
    }

    func fetchInstalledModels(baseURL: String) async throws -> [String] {
        guard let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/tags") else {
            throw OllamaError.unreachable(baseURL)
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw OllamaError.unreachable(baseURL)
            }
            let decoded = try JSONDecoder().decode(OllamaTagsResponse.self, from: data)
            return decoded.models.map(\.name)
        } catch let err as OllamaError {
            throw err
        } catch {
            throw OllamaError.unreachable(baseURL)
        }
    }

    /// Loads the selected local model into Apple Silicon memory with a 15-minute keep_alive
    /// so the user's first AI question replies in milliseconds instead of waiting for a cold load.
    func warmUp(baseURL: String, model: String) async {
        guard !model.isEmpty,
              let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/generate") else {
            return
        }
        let payload: [String: Any] = [
            "model": model,
            "prompt": "",
            "keep_alive": "15m"
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 15
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await session.data(for: req)
    }

    static func pickBestModel(from installed: [String], preferred: String) -> String? {
        if !preferred.isEmpty, installed.contains(preferred) {
            return preferred
        }
        let priorityPrefixes = [
            "qwen3", "qwen2.5", "nemotron", "llama3.3", "llama3.2", "llama3.1",
            "mistral", "gemma3", "gemma2", "phi4", "deepseek"
        ]
        for prefix in priorityPrefixes {
            if let match = installed.first(where: { $0.lowercased().hasPrefix(prefix) }) {
                return match
            }
        }
        return installed.first
    }

    /// Returns the best installed local multimodal vision model, if one is available in Ollama.
    static func pickBestVisionModel(from installed: [String], preferred: String = "") -> String? {
        if !preferred.isEmpty, installed.contains(preferred) {
            return preferred
        }
        let visionSignals = [
            "qwen3-vl", "qwen2.5vl", "qwen2.5-vl", "llama3.2-vision",
            "gemma3", "minicpm-v", "llava", "moondream", "pixtral", "bakllava", "internvl"
        ]
        for sig in visionSignals {
            if let match = installed.first(where: { $0.lowercased().contains(sig) }) {
                // Skip tiny gemma3:1b which is text-only; gemma3:4b/12b/27b support vision
                if sig == "gemma3", match.lowercased().contains(":1b") { continue }
                return match
            }
        }
        return nil
    }

    func chat(
        baseURL: String,
        model: String,
        messages: [OllamaChatMessage],
        tools: [[String: Any]]?,
        temperature: Double = 0.25,
        numCtx: Int = 8192
    ) async throws -> OllamaChatMessage {
        guard let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/chat") else {
            throw OllamaError.unreachable(baseURL)
        }

        var payload: [String: Any] = [
            "model": model,
            "stream": false,
            "keep_alive": "15m",
            "options": [
                "temperature": temperature,
                "num_ctx": max(4096, numCtx)
            ]
        ]

        let msgData = try JSONEncoder().encode(messages)
        if let msgObj = try JSONSerialization.jsonObject(with: msgData) as? [[String: Any]] {
            payload["messages"] = msgObj
        }
        if let tools, !tools.isEmpty {
            payload["tools"] = tools
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw OllamaError.unreachable(baseURL)
        }

        guard let http = response as? HTTPURLResponse else {
            throw OllamaError.apiError("Invalid response from Ollama.")
        }

        if http.statusCode == 400 {
            let body = String(data: data, encoding: .utf8) ?? ""
            if body.localizedCaseInsensitiveContains("does not support tools") {
                throw OllamaError.toolsNotSupported
            }
            throw OllamaError.apiError(body.isEmpty ? "Ollama returned HTTP 400." : body)
        }

        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw OllamaError.apiError(body)
        }

        let decoded = try JSONDecoder().decode(OllamaChatResponse.self, from: data)
        return decoded.message
    }

    /// Streams tokens from Ollama in real time so HUD captions appear instantly and TTS can speak sentence-by-sentence!
    func chatStream(
        baseURL: String,
        model: String,
        messages: [OllamaChatMessage],
        temperature: Double = 0.25,
        numCtx: Int = 8192,
        onToken: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        guard let url = URL(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/chat") else {
            throw OllamaError.unreachable(baseURL)
        }

        var payload: [String: Any] = [
            "model": model,
            "stream": true,
            "keep_alive": "15m",
            "options": [
                "temperature": temperature,
                "num_ctx": max(4096, numCtx)
            ]
        ]

        let msgData = try JSONEncoder().encode(messages)
        if let msgObj = try JSONSerialization.jsonObject(with: msgData) as? [[String: Any]] {
            payload["messages"] = msgObj
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw OllamaError.unreachable(baseURL)
        }

        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw OllamaError.apiError("Ollama streaming returned an error.")
        }

        var fullRaw = ""
        var visibleEmittedLength = 0
        let decoder = JSONDecoder()

        for try await line in bytes.lines {
            guard !Task.isCancelled else { break }
            guard let data = line.data(using: .utf8),
                  let chunk = try? decoder.decode(OllamaStreamChunk.self, from: data) else {
                continue
            }
            if let token = chunk.message?.content, !token.isEmpty {
                fullRaw += token

                // Safely filter complete AND in-progress <think>...</think> blocks without leaking "<th"!
                let strippedComplete = fullRaw.replacingOccurrences(
                    of: #"<think>[\s\S]*?</think>"#,
                    with: "",
                    options: .regularExpression
                )
                // If an unclosed <think> block is currently streaming, hold back output until </think> arrives
                if strippedComplete.contains("<think>") {
                    continue
                }
                // Hold back trailing partial tag prefix like "<", "<t", "<th", "<thi", "<thin", "<think"
                let safeVisible = Self.trimTrailingThinkTagPrefix(strippedComplete)
                    .replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)

                if safeVisible.count > visibleEmittedLength {
                    let deltaStart = safeVisible.index(safeVisible.startIndex, offsetBy: visibleEmittedLength)
                    let delta = String(safeVisible[deltaStart...])
                    visibleEmittedLength = safeVisible.count
                    if !delta.isEmpty {
                        await onToken(delta)
                    }
                }
            }
            if chunk.done == true {
                break
            }
        }

        let finalClean = fullRaw
            .replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<think>[\s\S]*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return finalClean
    }

    private static func trimTrailingThinkTagPrefix(_ s: String) -> String {
        let prefixes = ["<think", "<thin", "<thi", "<th", "<t", "<"]
        for p in prefixes {
            if s.hasSuffix(p) {
                return String(s.dropLast(p.count))
            }
        }
        return s
    }
}

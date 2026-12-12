import Foundation
import OSLog

enum CloudTaskModelProvider: String, CaseIterable, Identifiable, Sendable {
    case deepSeek, bigModel

    var id: Self { self }

    var name: String {
        switch self {
        case .deepSeek: "DeepSeek"
        case .bigModel: "智谱 BigModel"
        }
    }

    var models: [CloudTaskModel] {
        switch self {
        case .deepSeek: [.deepSeekFlash, .deepSeekPro]
        case .bigModel: [.glmFlash, .glmFlashX, .glm]
        }
    }

    var defaultModel: CloudTaskModel {
        switch self {
        case .deepSeek: .deepSeekFlash
        case .bigModel: .glmFlash
        }
    }

    var endpoint: URL {
        switch self {
        case .deepSeek: URL(string: "https://api.deepseek.com/chat/completions")!
        case .bigModel: URL(string: "https://open.bigmodel.cn/api/paas/v4/chat/completions")!
        }
    }
}

enum CloudTaskModel: String, Identifiable, Sendable {
    case deepSeekFlash = "deepseek-flash"
    case deepSeekPro = "deepseek-v4-pro"
    case glmFlash = "glm-5.3-flash"
    case glmFlashX = "glm-5.3-flashx"
    case glm = "glm-5.3"

    var id: Self { self }
}

enum CloudTaskModelError: Error {
    case invalidKey
    case keyMissing
    case keyStorage
    case rejectedKey
    case quota
    case requestFailed
    case invalidResponse
    case unclear
}

struct CloudTaskModelClient {
    private static let logger = Logger(subsystem: "life.yohar.app", category: "CloudTaskModel")

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
            let finish_reason: String
        }

        let choices: [Choice]
    }

    private final class DenyRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        session = URLSession(configuration: configuration, delegate: DenyRedirects(), delegateQueue: nil)
    }

    func request(
        provider: CloudTaskModelProvider, model: CloudTaskModel, key: String, instructions: String, message: String
    ) async throws -> Data {
        guard provider.models.contains(model) else { throw CloudTaskModelError.invalidResponse }
        // DeepSeek validates that a message mentions JSON whenever json_object is enabled.
        let systemMessage = provider == .deepSeek
            ? "Return a single json object in the format described below.\n\n" + instructions
            : instructions
        var body: [String: Any] = [
            "model": model.rawValue,
            "messages": [
                ["role": "system", "content": systemMessage],
                ["role": "user", "content": message],
            ],
            "stream": false,
        ]
        switch provider {
        case .deepSeek:
            body["thinking"] = ["type": "disabled"]
            body["response_format"] = ["type": "json_object"]
            body["max_tokens"] = 768
        case .bigModel:
            body["thinking"] = ["type": "enabled"]
            body["reasoning_effort"] = "low"
            body["max_tokens"] = 4096
        }

        var request = URLRequest(url: provider.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            Self.logger.error("Missing HTTP response from model \(model.rawValue, privacy: .public)")
            throw CloudTaskModelError.invalidResponse
        }
        if !(200...299).contains(status) {
            Self.logger.error("Model \(model.rawValue, privacy: .public) rejected request with HTTP \(status, privacy: .public)")
        }
        switch status {
        case 200...299: break
        case 401, 403: throw CloudTaskModelError.rejectedKey
        case 402, 429: throw CloudTaskModelError.quota
        default: throw CloudTaskModelError.requestFailed
        }

        guard let choice = try? JSONDecoder().decode(Completion.self, from: data).choices.first,
              choice.finish_reason == "stop", let content = choice.message.content
        else {
            Self.logger.error("Invalid completion envelope from model \(model.rawValue, privacy: .public)")
            throw CloudTaskModelError.invalidResponse
        }

        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(whereSeparator: \.isNewline)
        let hasJSONFence = lines.count >= 3 && (lines.first?.lowercased() == "```json" || lines.first == "```")
            && lines.last == "```"
        let json = hasJSONFence ? lines.dropFirst().dropLast().joined(separator: "\n") : text
        return Data(json.utf8)
    }
}

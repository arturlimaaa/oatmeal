// Copyright 2026 Artur Lima
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation

/// One request to a chat model: the prompt text plus the JSON Schema its reply must follow.
public struct LLMPrompt: Equatable, Sendable {
    public let system: String
    public let user: String
    /// JSON Schema text, sent as the provider's structured-output format.
    public let schema: String

    public init(system: String, user: String, schema: String) {
        self.system = system
        self.user = user
        self.schema = schema
    }
}

public struct Usage: Equatable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
}

public struct Completion: Equatable, Sendable {
    public let text: String
    /// Nil when the provider reported no token counts.
    public let usage: Usage?
}

public enum EnhancementError: Error, Equatable, Sendable {
    case missingKey
    case missingModel
    case auth
    case modelUnavailable(model: String, detail: String?)
    case rateLimited
    case badRequest(String)
    case server(status: Int)
    case timeout
    case offline
    case network(String)
    /// The provider's reply envelope was unreadable.
    case invalidResponse
    case refused
    case truncated
    /// The model's notes failed the strict parse.
    case invalidOutput(String)
}

extension EnhancementError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingKey: "Add an API key for this provider in Settings."
        case .missingModel: "Choose a model for this provider in Settings."
        case .auth: "The provider rejected the API key."
        case let .modelUnavailable(model, detail): "The model \(model) is not available to this key." + (detail.map { " \($0)" } ?? "")
        case .rateLimited: "The provider's rate limit was reached. Try again later."
        case let .badRequest(message): "The provider rejected the request: \(message)"
        case let .server(status): "The provider had an error (HTTP \(status))."
        case .timeout: "The provider did not answer in time."
        case .offline: "You're offline."
        case let .network(message): "Couldn't reach the provider: \(message)"
        case .invalidResponse: "The provider sent a reply Oatmeal couldn't read."
        case .refused: "The model declined to write these notes."
        case .truncated: "The model's reply was cut off."
        case let .invalidOutput(reason): "The model's notes were malformed (\(reason))."
        }
    }
}

/// A chat model behind one HTTP call: `ChatCompletionsClient` (OpenAI, Gemini,
/// Ollama) or `AnthropicClient`.
public protocol LLMClient: Sendable {
    var model: String { get }
    /// The exact request `complete` sends.
    func request(for prompt: LLMPrompt) throws -> URLRequest
    /// Reads the provider's reply envelope.
    func completion(from data: Data) throws -> Completion
}

extension LLMClient {
    /// Exactly one request. Never retried, not even on 429: a retry can be billed twice.
    public func complete(_ prompt: LLMPrompt) async throws -> Completion {
        try completion(from: await HTTPTransport.send(request(for: prompt), model: model))
    }

    /// The request as text, key redacted, for "Show request". The body is the exact bytes `complete` sends.
    public func preview(for prompt: LLMPrompt) throws -> String {
        let request = try request(for: prompt)
        let headers = (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { name, value in
            ["authorization", "x-api-key"].contains(name.lowercased()) ? "\(name): <redacted>" : "\(name): \(value)"
        }
        let head = ["\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "")"] + headers
        return head.joined(separator: "\n") + "\n\n" + String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    }
}

/// Shared by both clients so the status-to-error mapping cannot fork.
enum HTTPTransport {
    static func send(_ request: URLRequest, model: String) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        // timeoutInterval alone is an idle timer; the resource timeout makes the deadline wall-clock.
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = request.timeoutInterval
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw EnhancementError.timeout
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: throw EnhancementError.offline
            default: throw EnhancementError.network(error.localizedDescription)
            }
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw EnhancementError.invalidResponse }
        switch status {
        case 200: return data
        case 401: throw EnhancementError.auth
        // The key works but cannot use this model: name the model, not the key.
        case 403, 404: throw EnhancementError.modelUnavailable(model: model, detail: errorMessage(data))
        case 429: throw EnhancementError.rateLimited
        case 500...599: throw EnhancementError.server(status: status)
        default: throw EnhancementError.badRequest(errorMessage(data) ?? "HTTP \(status)")
        }
    }

    /// `{"error":{"message"}}` from OpenAI, Anthropic and Ollama; Gemini sometimes wraps it in an array.
    static func errorMessage(_ data: Data) -> String? {
        let root = try? JSONSerialization.jsonObject(with: data)
        let error = ((root as? [String: Any]) ?? (root as? [[String: Any]])?.first)?["error"]
        return (error as? [String: Any])?["message"] as? String ?? error as? String
    }

    /// Sorted and pretty, so "Show request" is readable and stable.
    static func body(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static let snakeCase: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
}

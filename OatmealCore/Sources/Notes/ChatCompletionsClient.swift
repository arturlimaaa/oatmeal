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

/// OpenAI's chat-completions API, which Gemini's OpenAI route and Ollama also serve.
public struct ChatCompletionsClient: LLMClient {
    public let baseURL: URL
    let apiKey: String?
    public let model: String
    let deadline: TimeInterval
    /// Sent as `reasoning_effort` when set. Only Ollama sets it ("none"); OpenAI and Gemini keep their model defaults.
    let reasoningEffort: String?

    public init(baseURL: URL, apiKey: String?, model: String, deadline: TimeInterval, reasoningEffort: String? = nil) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.deadline = deadline
        self.reasoningEffort = reasoningEffort
    }

    public func request(for prompt: LLMPrompt) throws -> URLRequest {
        let schema = try JSONSerialization.jsonObject(with: Data(prompt.schema.utf8))
        // No temperature or max_tokens: OpenAI's reasoning models reject both.
        var body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": prompt.user],
            ],
            "response_format": [
                "type": "json_schema",
                "json_schema": ["name": "reply", "strict": true, "schema": schema],
            ],
        ]
        body["reasoning_effort"] = reasoningEffort
        var request = Self.request(baseURL.appendingPathComponent("chat/completions"), apiKey: apiKey, deadline: deadline)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try HTTPTransport.body(body)
        return request
    }

    public func completion(from data: Data) throws -> Completion {
        guard let reply = try? HTTPTransport.snakeCase.decode(Reply.self, from: data),
              let choice = reply.choices.first else { throw EnhancementError.invalidResponse }
        switch choice.finishReason {
        case "length": throw EnhancementError.truncated
        case "content_filter": throw EnhancementError.refused
        default: break
        }
        guard choice.message.refusal == nil else { throw EnhancementError.refused }
        guard let text = choice.message.content, !text.isEmpty else { throw EnhancementError.invalidResponse }
        return Completion(text: text, usage: reply.usage.map { Usage(inputTokens: $0.promptTokens, outputTokens: $0.completionTokens) })
    }

    /// Model ids the server offers. Settings lists Ollama's installed models with it.
    public static func models(baseURL: URL, apiKey: String?) async throws -> [String] {
        let data = try await HTTPTransport.send(request(baseURL.appendingPathComponent("models"), apiKey: apiKey, deadline: 10), model: "")
        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else { throw EnhancementError.invalidResponse }
        return list.data.map(\.id)
    }

    private static func request(_ url: URL, apiKey: String?, deadline: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: deadline)
        // A header, never a query string: query strings leak into logs and proxies.
        if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private struct Reply: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
                let refusal: String?
            }
            let message: Message
            let finishReason: String?
        }
        struct Counts: Decodable {
            let promptTokens: Int
            let completionTokens: Int
        }
        let choices: [Choice]
        let usage: Counts?
    }

    private struct ModelList: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }
}

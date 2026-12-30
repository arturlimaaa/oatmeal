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

/// Anthropic's Messages API.
public struct AnthropicClient: LLMClient {
    public let baseURL: URL
    let apiKey: String
    public let model: String
    let deadline: TimeInterval

    public init(baseURL: URL, apiKey: String, model: String, deadline: TimeInterval) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.deadline = deadline
    }

    public func request(for prompt: LLMPrompt) throws -> URLRequest {
        let schema = try JSONSerialization.jsonObject(with: Data(prompt.schema.utf8))
        // No thinking or effort fields: the model is a user setting and those fields differ by
        // model generation, so each model runs its own default.
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16_000,
            "system": prompt.system,
            "messages": [["role": "user", "content": prompt.user]],
            "output_config": ["format": ["type": "json_schema", "schema": schema]],
        ]
        var request = URLRequest(url: baseURL.appendingPathComponent("messages"), timeoutInterval: deadline)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try HTTPTransport.body(body)
        return request
    }

    public func completion(from data: Data) throws -> Completion {
        guard let reply = try? HTTPTransport.snakeCase.decode(Reply.self, from: data) else {
            throw EnhancementError.invalidResponse
        }
        switch reply.stopReason {
        case "refusal": throw EnhancementError.refused
        case "max_tokens": throw EnhancementError.truncated
        default: break
        }
        // Current models put thinking blocks before the answer; only text blocks are the reply.
        let text = reply.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        guard !text.isEmpty else { throw EnhancementError.invalidResponse }
        return Completion(text: text, usage: reply.usage.map { Usage(inputTokens: $0.inputTokens, outputTokens: $0.outputTokens) })
    }

    private struct Reply: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct Counts: Decodable {
            let inputTokens: Int
            let outputTokens: Int
        }
        let content: [Block]
        let stopReason: String?
        let usage: Counts?
    }
}

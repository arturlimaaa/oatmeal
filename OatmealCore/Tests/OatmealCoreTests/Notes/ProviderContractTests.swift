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

import XCTest
@testable import OatmealCore

/// Both clients against a loopback server: path, headers, body, parsing, error
/// mapping and request count, per provider (PRD 03 R7, R10, R13, R14, R16).
final class ProviderContractTests: XCTestCase {
    private let prompt = LLMPrompt(system: "Write notes.", user: "[00:01] Me: hello", schema: #"{"type":"object"}"#)
    private let note = #"{"title":"t","summary":["s"],"decisions":[],"actionItems":[],"openQuestions":[]}"#

    override func tearDown() {
        for provider in Provider.allCases {
            UserDefaults.standard.removeObject(forKey: "enhancementModel.\(provider.rawValue)")
        }
    }

    // MARK: - Recorded envelopes

    /// Nothing listens here, so a test that sends by mistake fails locally.
    static let closedPort = URL(string: "http://127.0.0.1:9")!

    static func chatEnvelope(_ text: String, finishReason: String = "stop") -> String {
        json([
            "id": "chatcmpl-1", "object": "chat.completion", "created": 1_761_100_000, "model": "m",
            "choices": [["index": 0, "message": ["role": "assistant", "content": text, "refusal": NSNull()],
                         "finish_reason": finishReason]],
            "usage": ["prompt_tokens": 812, "completion_tokens": 164, "total_tokens": 976],
        ])
    }

    static func anthropicEnvelope(_ text: String, stopReason: String = "end_turn") -> String {
        json([
            "id": "msg_01", "type": "message", "role": "assistant", "model": "m",
            "content": [["type": "thinking", "thinking": "", "signature": "sig"], ["type": "text", "text": text]],
            "stop_reason": stopReason, "stop_sequence": NSNull(),
            "usage": ["input_tokens": 905, "output_tokens": 171],
        ])
    }

    private static func json(_ object: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func envelope(for provider: Provider) -> String {
        provider == .anthropic ? Self.anthropicEnvelope(note) : Self.chatEnvelope(note)
    }

    /// Runs one call against a server with `reply` and returns what it saw.
    private func exchange(
        _ reply: FakeHTTPServer.Reply,
        client makeClient: (URL) throws -> any LLMClient
    ) async throws -> (result: Result<Completion, Error>, requests: [FakeHTTPServer.Request]) {
        let server = try FakeHTTPServer(reply: reply)
        defer { server.stop() }
        let client = try makeClient(server.url)
        do {
            return (.success(try await client.complete(prompt)), server.requests)
        } catch {
            return (.failure(error), server.requests)
        }
    }

    private func body(_ request: FakeHTTPServer.Request?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request?.body)) as? [String: Any])
    }

    // MARK: - Request shape

    private struct Sent: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    func testEachProviderSendsItsPathAndAuth() async throws {
        var sent: [Provider: Sent] = [:]
        for provider in Provider.allCases {
            let (_, requests) = try await exchange(.respond(status: 200, body: envelope(for: provider))) {
                try provider.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: $0)
            }
            let request = try XCTUnwrap(requests.first)
            let auth = request.headers.filter { ["authorization", "x-api-key", "anthropic-version", "content-type"].contains($0.key) }
            sent[provider] = Sent(method: request.method, path: request.path, headers: auth)
        }

        let bearer = Sent(method: "POST", path: "/chat/completions",
                          headers: ["authorization": "Bearer test-key", "content-type": "application/json"])
        XCTAssertEqual(sent, [
            .openAI: bearer,
            .gemini: bearer,
            .ollama: Sent(method: "POST", path: "/chat/completions", headers: ["content-type": "application/json"]),
            .anthropic: Sent(method: "POST", path: "/messages", headers: [
                "x-api-key": "test-key", "anthropic-version": "2023-06-01", "content-type": "application/json",
            ]),
        ])
    }

    func testRequestBodyTopLevelKeys() async throws {
        var keys: [Provider: [String]] = [:]
        for provider in [Provider.openAI, .anthropic] {
            let (_, requests) = try await exchange(.respond(status: 200, body: envelope(for: provider))) {
                try provider.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: $0)
            }
            keys[provider] = try body(requests.first).keys.sorted()
        }

        XCTAssertEqual(keys, [
            .openAI: ["messages", "model", "response_format"],
            .anthropic: ["max_tokens", "messages", "model", "output_config", "system"],
        ])
    }

    /// Ollama models think by default, and thinking fills Ollama's default 4096-token window before the reply.
    func testOnlyOllamaTurnsThinkingOff() async throws {
        var effort: [Provider: String] = [:]
        for provider in [Provider.openAI, .gemini, .ollama] {
            let (_, requests) = try await exchange(.respond(status: 200, body: Self.chatEnvelope(note))) {
                try provider.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: $0)
            }
            effort[provider] = try body(requests.first)["reasoning_effort"] as? String ?? "absent"
        }

        XCTAssertEqual(effort, [.openAI: "absent", .gemini: "absent", .ollama: "none"])
    }

    func testModelSettingReachesRequestBody() async throws {
        let settings = SettingsStore()
        var models: [String?] = []
        for override in ["custom-model", nil] {
            settings.setEnhancementModelOverride(override, for: .openAI)
            let (_, requests) = try await exchange(.respond(status: 200, body: Self.chatEnvelope(note))) {
                try Provider.openAI.makeClient(apiKey: "test-key",
                                               modelOverride: settings.enhancementModelOverride(for: .openAI),
                                               baseURL: $0)
            }
            models.append(try body(requests.first)["model"] as? String)
        }

        XCTAssertEqual(models, ["custom-model", Provider.openAI.defaultModel])
    }

    func testShownRequestEqualsSentBody() async throws {
        var shownMatchesSent: [Provider: Bool] = [:]
        for provider in [Provider.openAI, .anthropic] {
            let server = try FakeHTTPServer(reply: .respond(status: 200, body: envelope(for: provider)))
            defer { server.stop() }
            let client = try provider.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: server.url)
            let shown = try client.preview(for: prompt)
            _ = try await client.complete(prompt)
            let sent = String(decoding: try XCTUnwrap(server.requests.first).body, as: UTF8.self)
            shownMatchesSent[provider] = shown.hasSuffix("\n\n" + sent)
        }

        XCTAssertEqual(shownMatchesSent, [.openAI: true, .anthropic: true])
    }

    func testShownRequestRedactsTheKey() throws {
        let shown = try [Provider.openAI, .anthropic].map {
            try $0.makeClient(apiKey: "sk-secret-123", modelOverride: "m", baseURL: Self.closedPort).preview(for: prompt)
        }

        XCTAssertEqual(shown.map { $0.contains("sk-secret-123") }, [false, false])
    }

    // MARK: - Responses

    func testUsageParsedPerClient() async throws {
        var usage: [Provider: Usage?] = [:]
        for provider in [Provider.openAI, .anthropic] {
            let (result, _) = try await exchange(.respond(status: 200, body: envelope(for: provider))) {
                try provider.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: $0)
            }
            usage[provider] = try result.get().usage
        }

        XCTAssertEqual(usage, [
            .openAI: Usage(inputTokens: 812, outputTokens: 164),
            .anthropic: Usage(inputTokens: 905, outputTokens: 171),
        ])
    }

    func testReplyTextSkipsAnthropicThinkingBlocks() async throws {
        let (result, _) = try await exchange(.respond(status: 200, body: Self.anthropicEnvelope(note))) {
            try Provider.anthropic.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: $0)
        }

        XCTAssertEqual(try result.get().text, note)
    }

    private struct Outcome: Equatable {
        let error: EnhancementError?
        let requests: Int
    }

    /// One request per call and no automatic retry, including on 429, because a
    /// retried request can be billed twice (R13).
    func testErrorsMapToTypedErrorsWithOneRequestEach() async throws {
        let cases: [(FakeHTTPServer.Reply, EnhancementError)] = [
            (.respond(status: 401, body: #"{"error":{"message":"Incorrect API key provided"}}"#), .auth),
            (.respond(status: 404, body: #"{"error":{"message":"The model m does not exist"}}"#),
             .modelUnavailable(model: "m", detail: "The model m does not exist")),
            (.respond(status: 403, body: #"[{"error":{"code":403,"message":"Permission denied"}}]"#),
             .modelUnavailable(model: "m", detail: "Permission denied")),
            (.respond(status: 429, body: #"{"error":{"message":"Rate limit reached"}}"#), .rateLimited),
            (.respond(status: 400, body: #"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: too large"}}"#),
             .badRequest("max_tokens: too large")),
            (.respond(status: 500, body: "{}"), .server(status: 500)),
            (.respond(status: 529, body: #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#),
             .server(status: 529)),
            (.respond(status: 200, body: "<html>captive portal</html>"), .invalidResponse),
            (.respond(status: 200, body: #"{"choices":[],"content":[]}"#), .invalidResponse),
            (.stall, .timeout),
        ]
        let clients: [(URL) -> any LLMClient] = [
            { ChatCompletionsClient(baseURL: $0, apiKey: "test-key", model: "m", deadline: 1) },
            { AnthropicClient(baseURL: $0, apiKey: "test-key", model: "m", deadline: 1) },
        ]
        var outcomes: [Outcome] = []
        var expected: [Outcome] = []
        for makeClient in clients {
            for (reply, error) in cases {
                let (result, requests) = try await exchange(reply, client: makeClient)
                outcomes.append(Outcome(error: result.failure as? EnhancementError, requests: requests.count))
                expected.append(Outcome(error: error, requests: 1))
            }
        }

        XCTAssertEqual(outcomes, expected)
    }

    /// URLRequest.timeoutInterval is an idle timer. A server that keeps
    /// trickling bytes must still hit the deadline.
    func testDeadlineIsWallClockNotIdle() async throws {
        let start = Date()
        let (result, _) = try await exchange(.trickle) {
            ChatCompletionsClient(baseURL: $0, apiKey: nil, model: "m", deadline: 1)
        }

        XCTAssertEqual(result.failure as? EnhancementError, .timeout)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testRefusalAndTruncationAreTypedErrors() async throws {
        let replies: [(Provider, String)] = [
            (.openAI, Self.chatEnvelope("{\"title\":", finishReason: "length")),
            (.openAI, Self.chatEnvelope("", finishReason: "content_filter")),
            (.anthropic, Self.anthropicEnvelope("{\"title\":", stopReason: "max_tokens")),
            (.anthropic, Self.anthropicEnvelope("", stopReason: "refusal")),
        ]
        var errors: [EnhancementError?] = []
        for (provider, reply) in replies {
            let (result, _) = try await exchange(.respond(status: 200, body: reply)) {
                try provider.makeClient(apiKey: "test-key", modelOverride: "m", baseURL: $0)
            }
            errors.append(result.failure as? EnhancementError)
        }

        XCTAssertEqual(errors, [.truncated, .refused, .truncated, .refused])
    }

    // MARK: - Setup

    func testCloudProviderWithoutKeyOrModelBuildsNoClient() {
        let errors = [Provider.openAI, .gemini, .anthropic, .ollama].map { provider in
            Result { try provider.makeClient(apiKey: nil, modelOverride: nil, baseURL: Self.closedPort) }.failure as? EnhancementError
        }

        XCTAssertEqual(errors, [.missingKey, .missingKey, .missingKey, .missingModel])
    }

    func testListsOllamaModels() async throws {
        let server = try FakeHTTPServer(reply: .respond(status: 200, body: #"""
        {"object":"list","data":[{"id":"llama3.2:latest","object":"model","created":1,"owned_by":"library"},
        {"id":"qwen3:8b","object":"model","created":2,"owned_by":"library"}]}
        """#))
        defer { server.stop() }

        let models = try await ChatCompletionsClient.models(baseURL: server.url, apiKey: nil)

        XCTAssertEqual([models, server.requests.map { "\($0.method) \($0.path)" }],
                       [["llama3.2:latest", "qwen3:8b"], ["GET /models"]])
    }
}

private extension Result {
    var failure: Failure? {
        if case let .failure(error) = self { return error }
        return nil
    }
}

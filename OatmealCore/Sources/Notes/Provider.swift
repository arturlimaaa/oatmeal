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

/// The four note providers, served by two clients.
public enum Provider: String, CaseIterable, Sendable {
    case openAI, gemini, ollama, anthropic

    public var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .gemini: "Google Gemini"
        case .ollama: "Ollama (on this Mac)"
        case .anthropic: "Anthropic"
        }
    }

    public var baseURL: URL {
        switch self {
        case .openAI: URL(string: "https://api.openai.com/v1")!
        case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        case .ollama: URL(string: "http://localhost:11434/v1")!
        case .anthropic: URL(string: "https://api.anthropic.com/v1")!
        }
    }

    /// Nil for Ollama, which needs no key. Gemini shares the dictation engine's key.
    public var keychainAccount: KeychainStore.Account? {
        switch self {
        case .openAI: .openAI
        case .gemini: .gemini
        case .anthropic: .anthropic
        case .ollama: nil
        }
    }

    /// Used when the model setting is empty. Ollama has none: the user picks an installed model.
    public var defaultModel: String? {
        switch self {
        case .openAI: "gpt-6.1-sol"
        case .gemini: "gemini-3.8-flash"
        case .anthropic: "claude-sonnet-5-5"
        case .ollama: nil
        }
    }

    /// Only Ollama keeps meeting text on this Mac.
    public var isLocal: Bool { self == .ollama }

    var deadline: TimeInterval { isLocal ? 600 : 120 }

    /// Input budget in estimated tokens, at four characters per token.
    // ponytail: single call truncates long meetings; upgrade to time-window chunks enhanced separately and merged by one more call
    // ponytail: Ollama's 1,200 leaves ~1,000 reply tokens in its default 4096-token window for small chat templates; gemma4:e4b adds ~3,200 prompt tokens and needs OLLAMA_CONTEXT_LENGTH.
    // Upgrade: follow the served context_length from /api/ps, or move to native /api/chat with num_ctx.
    public var tokenBudget: Int { isLocal ? 1_200 : 100_000 }

    /// Throws instead of building a client that would send meeting text without its key or model.
    /// `baseURL` has no default, so every caller names the host its request goes to.
    public func makeClient(apiKey: String?, modelOverride: String?, baseURL: URL) throws -> any LLMClient {
        let override = modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let model = override.isEmpty ? defaultModel : override else { throw EnhancementError.missingModel }
        switch self {
        case .openAI, .gemini:
            return ChatCompletionsClient(baseURL: baseURL, apiKey: try Self.require(apiKey), model: model, deadline: deadline)
        case .ollama:
            // Ollama models think by default, and thinking fills the default 4096-token window before the reply.
            return ChatCompletionsClient(baseURL: baseURL, apiKey: nil, model: model, deadline: deadline, reasoningEffort: "none")
        case .anthropic:
            return AnthropicClient(baseURL: baseURL, apiKey: try Self.require(apiKey), model: model, deadline: deadline)
        }
    }

    private static func require(_ apiKey: String?) throws -> String {
        guard let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw EnhancementError.missingKey
        }
        return key
    }
}

extension SettingsStore {
    /// None by default and for unreadable values: no meeting text leaves the Mac until the user picks a provider.
    public var enhancementProvider: Provider? {
        Self.defaults.string(forKey: "enhancementProvider").flatMap(Provider.init(rawValue:))
    }

    public func setEnhancementProvider(_ provider: Provider?) {
        Self.set(provider?.rawValue, forKey: "enhancementProvider")
    }

    /// Nil or empty means the provider's default model.
    public func enhancementModelOverride(for provider: Provider) -> String? {
        Self.defaults.string(forKey: "enhancementModel.\(provider.rawValue)")
    }

    public func setEnhancementModelOverride(_ model: String?, for provider: Provider) {
        Self.set(model, forKey: "enhancementModel.\(provider.rawValue)")
    }
}

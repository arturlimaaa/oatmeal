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

/// The languages dictation runs in on device (PRD 01 section 2).
public enum DictationLanguage: String, CaseIterable, Sendable {
    case englishUS = "en-US"
    case portugueseBR = "pt-BR"

    public var locale: Locale { Locale(identifier: rawValue) }

    /// What the second dictation key dictates in.
    public var other: DictationLanguage { self == .englishUS ? .portugueseBR : .englishUS }

    public var displayName: String {
        switch self {
        case .englishUS: return "English (US)"
        case .portugueseBR: return "Português (Brasil)"
        }
    }

    /// The first system preferred language Oatmeal dictates in, else English
    /// (PRD README owner decision 7).
    public static func firstLaunch(preferredLanguages: [String]) -> DictationLanguage {
        preferredLanguages.lazy.compactMap(DictationLanguage.init(rawValue:)).first ?? .englishUS
    }
}

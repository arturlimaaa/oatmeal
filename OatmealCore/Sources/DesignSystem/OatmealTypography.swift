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

import SwiftUI

/// Three families: serif (Instrument Serif) for titles and display, sans (Inter Tight)
/// for UI and body, mono (JetBrains Mono) for timestamps, metadata and kbd pills.
public enum OatmealTypography {

    // MARK: Raw families

    public static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        let name = italic ? "InstrumentSerif-Italic" : "InstrumentSerif-Regular"
        return .custom(name, size: size, relativeTo: .largeTitle)
    }

    /// `weight` is the OpenType `wght` value, 100 to 900.
    public static func sans(_ size: CGFloat, weight: CGFloat = 400) -> Font {
        Font(FontLoader.variable("InterTight-Regular", size: size, wght: weight))
    }

    /// `weight` is the OpenType `wght` value, 100 to 800.
    public static func mono(_ size: CGFloat, weight: CGFloat = 400) -> Font {
        Font(FontLoader.variable("JetBrainsMono-Regular", size: size, wght: weight))
    }

    // MARK: Role-based styles

    /// Hero display — used for the biggest editorial moments (brand, onboarding).
    public static let display = serif(56)

    /// Page title — used on top of library, workspace, summary.
    public static let title = serif(42)

    /// Section title — used for H2 inside notes.
    public static let sectionTitle = serif(22)

    /// Row title — used on meeting rows, action rows.
    public static let rowTitle = serif(20)

    /// Pull-quote / TLDR — italic serif on summary.
    public static let pullQuote = serif(22, italic: true)

    /// Body UI text.
    public static let body = sans(13)

    /// Body paragraph text (slightly larger, reading-grade).
    public static let bodyParagraph = sans(15)

    /// Button and inline control text.
    public static let button = sans(12, weight: 500)

    /// Small metadata (descriptions, helper copy).
    public static let caption = sans(12)

    /// Eyebrow labels — small mono, uppercase, wide tracking.
    public static let eyebrow = mono(10)

    /// Metadata, timestamps, durations.
    public static let meta = mono(11)

    /// Keystroke pills.
    public static let kbd = mono(10)
}

public extension Font {
    /// Short-hand namespace: `Font.om.title`, `Font.om.body`, etc.
    static let om = OatmealFontTokens()
}

public struct OatmealFontTokens: Sendable {
    public let display      = OatmealTypography.display
    public let title        = OatmealTypography.title
    public let sectionTitle = OatmealTypography.sectionTitle
    public let rowTitle     = OatmealTypography.rowTitle
    public let pullQuote    = OatmealTypography.pullQuote
    public let body         = OatmealTypography.body
    public let bodyParagraph = OatmealTypography.bodyParagraph
    public let button       = OatmealTypography.button
    public let caption      = OatmealTypography.caption
    public let eyebrow      = OatmealTypography.eyebrow
    public let meta         = OatmealTypography.meta
    public let kbd          = OatmealTypography.kbd

    /// SF Symbols draw with the system font, so icon sizes go through this token, not `Font.system` at call sites.
    public func symbol(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

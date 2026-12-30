// Copyright 2026 Google LLC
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
// Modified by Artur Lima for Oatmeal, 2026.

import AppKit
import CoreText
import OatmealCore

public enum FontLoader {
    private static let families = ["InstrumentSerif", "InterTight", "JetBrainsMono"]
    private static let postScriptNames = ["InstrumentSerif-Regular", "InstrumentSerif-Italic", "InterTight-Regular", "JetBrainsMono-Regular"]

    /// Registers the bundled fonts for this process. Call before any UI reads `Font.om`,
    /// because the sans and mono roles resolve their font once, on first read.
    public static func registerBundledFonts() {
        for family in families {
            for url in Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts/\(family)") ?? [] {
                // The name check below is the verdict; a font registered twice fails here harmlessly.
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        for name in postScriptNames where NSFont(name: name, size: 12) == nil {
            Log.ui.error("FontLoader: \(name, privacy: .public) did not load")
        }
    }

    /// Sets weight on the OpenType `wght` axis. `.weight()` on a custom variable font may not pick that instance.
    static func variable(_ postScriptName: String, size: CGFloat, wght: CGFloat) -> CTFont {
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: postScriptName,
            kCTFontVariationAttribute: [NSNumber(value: 0x7767_6874): NSNumber(value: Double(wght))],
        ]
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
    }
}

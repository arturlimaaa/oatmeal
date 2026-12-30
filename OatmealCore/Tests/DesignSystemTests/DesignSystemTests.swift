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

import AppKit
import CoreText
import XCTest
@testable import DesignSystem

final class DesignSystemTests: XCTestCase {
    func testBundledFontsRegister() throws {
        let resources = try XCTUnwrap(Bundle.module.resourceURL).resolvingSymlinksInPath().path + "/"

        FontLoader.registerBundledFonts()

        let sources = ["InstrumentSerif-Regular", "InstrumentSerif-Italic", "InterTight-Regular", "JetBrainsMono-Regular"]
            .map { name -> String? in
                guard let font = NSFont(name: name, size: 12),
                      let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL else { return nil }
                return url.resolvingSymlinksInPath().path.replacingOccurrences(of: resources, with: "")
            }
        XCTAssertEqual(sources, [
            "Fonts/InstrumentSerif/InstrumentSerif-Regular.ttf",
            "Fonts/InstrumentSerif/InstrumentSerif-Italic.ttf",
            "Fonts/InterTight/InterTight[wght].ttf",
            "Fonts/JetBrainsMono/JetBrainsMono[wght].ttf",
        ])
    }

    func testVariableFontTakesWeightFromTheWghtAxis() {
        FontLoader.registerBundledFonts()

        let font = FontLoader.variable("InterTight-Regular", size: 12, wght: 500)

        let wght = (CTFontCopyVariation(font) as? [NSNumber: NSNumber])?[NSNumber(value: 0x7767_6874)]
        XCTAssertEqual([CTFontCopyFamilyName(font) as String, wght?.stringValue], ["Inter Tight", "500"])
    }
}

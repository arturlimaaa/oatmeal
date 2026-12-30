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

/// The Oatmeal bowl brand mark. Raster, rendered from the asset catalog.
///
/// Used for hero moments (onboarding welcome, brand surfaces). For functional
/// UI chrome, use `OatLeafMark` instead — it tints cleanly with the design
/// system palette.
public struct OatmealBowlMark: View {
    public var size: CGFloat

    public init(size: CGFloat = 200) {
        self.size = size
    }

    public var body: some View {
        // The main bundle's asset catalog, because `swift test` cannot compile a SwiftPM one.
        Image("OatmealBowl")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel("Oatmeal bowl")
    }
}

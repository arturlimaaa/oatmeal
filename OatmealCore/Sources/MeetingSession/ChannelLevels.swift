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

import Combine
import Foundation

/// The latest level of each channel, from the buffers that reached its CAF.
/// The session controller's Me and Them rows draw it (PRD 05).
@MainActor
public final class ChannelLevels: ObservableObject {
    struct Reading: Equatable {
        let level: Float
        let at: Date
    }

    /// A channel that delivers nothing for this long reads as silent. The tap runs no IO while nothing plays
    /// (PRD 02 R7), so its last level would otherwise stay on screen.
    public static let staleAfter: TimeInterval = 0.5

    @Published private var readings: [Channel: Reading] = [:]

    public init() {}

    public func level(_ channel: Channel, at now: Date) -> Float {
        guard let reading = readings[channel], now.timeIntervalSince(reading.at) < Self.staleAfter else { return 0 }
        return reading.level
    }

    func record(_ channel: Channel, level: Float, at time: Date) {
        readings[channel] = Reading(level: level, at: time)
    }
}

/// Bar heights for a level row, each from 0 to 1. They follow the level alone, so silence is a flat line.
public enum LevelMeter {
    private static let weights = [0.6, 0.88, 1, 0.8, 0.55]

    public static func bars(_ level: Float) -> [Double] {
        weights.map { Double(min(max(level, 0), 1)) * $0 }
    }
}

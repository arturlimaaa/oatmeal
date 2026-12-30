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

/// Why the Them channel cannot be trusted. Drives the "Oatmeal can't hear the other side" banner (PRD 02 R7).
public enum SystemAudioFault: Equatable, Sendable {
    /// No IO callback for two seconds while another process plays audio.
    case notRunning
    /// Thirty seconds of exact zeros while another process plays audio: almost always a denied permission.
    case silentWhileOthersPlay
    /// The permission probe's own tone came back as exact zeros, so a meeting holds Them back (architecture 5.7).
    case probeHeardNothing
    /// The tap had not started after `ProcessTap.buildTimeout`, so macOS is likely still waiting on its permission prompt.
    case promptUnanswered
}

/// The PRD 02 R7 decision, ticked about once a second with what the tap delivered since the last tick.
struct SystemAudioWatchdog {
    static let noCallbackLimit: TimeInterval = 2
    static let silenceLimit: TimeInterval = 30

    private var lastTickAt: TimeInterval
    private var lastCallbackAt: TimeInterval
    private var silentWhileOthersPlaySince: TimeInterval?
    private var silenceRaised = false

    init(startedAt: TimeInterval) {
        lastTickAt = startedAt
        lastCallbackAt = startedAt
    }

    /// `peak` is the largest absolute sample since the last tick, nil when no callback arrived.
    /// `othersPlaying` walks the HAL process list, so it is asked only about silent ticks.
    /// A raised silence fault holds until a non-zero sample arrives, so the banner does not flap.
    mutating func tick(at now: TimeInterval, peak: Float?, othersPlaying: () -> Bool) -> SystemAudioFault? {
        defer { lastTickAt = now }
        if let peak {
            lastCallbackAt = now
            if peak > 0 {
                silentWhileOthersPlaySince = nil
                silenceRaised = false
            } else if !silenceRaised {
                silentWhileOthersPlaySince = othersPlaying() ? (silentWhileOthersPlaySince ?? lastTickAt) : nil
            }
        } else if !othersPlaying() {
            // Tap auto-start holds IO until a tapped process plays, so no callbacks in silence is not a stall.
            lastCallbackAt = now
        }
        if now - lastCallbackAt >= Self.noCallbackLimit { return .notRunning }
        if let since = silentWhileOthersPlaySince, now - since >= Self.silenceLimit { silenceRaised = true }
        return silenceRaised ? .silentWhileOthersPlay : nil
    }
}

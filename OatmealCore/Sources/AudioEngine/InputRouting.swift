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

import CoreAudio
import Foundation

/// The microphone the user picked in Settings or the menu bar.
public enum InputChoice: Codable, Equatable, Sendable {
    /// Follow whatever macOS uses.
    case systemDefault
    /// The name is kept for the note shown while the device is away.
    case device(uid: String, name: String)
}

/// What to do so dictation and meetings record from the chosen mic. Both record
/// from the system default, because pinning a device on the engine silences
/// the tap on macOS 26, so a chosen mic is honoured by moving the default.
public enum InputRouting: Equatable, Sendable {
    case keep
    case select(AudioDeviceID)
    /// The chosen mic is away; recording continues on the system default.
    case missing(note: String)

    public static func route(_ choice: InputChoice, devices: [AudioInputDevices.Device], defaultID: AudioDeviceID?) -> InputRouting {
        guard case .device(let uid, let name) = choice else { return .keep }
        if let chosen = devices.first(where: { $0.uid == uid }) {
            return chosen.id == defaultID ? .keep : .select(chosen.id)
        }
        guard let fallback = devices.first(where: { $0.id == defaultID }) else {
            return .missing(note: "\(name) isn't connected, and no other microphone is available.")
        }
        return .missing(note: "\(name) isn't connected, so Oatmeal is using \(fallback.name).")
    }
}

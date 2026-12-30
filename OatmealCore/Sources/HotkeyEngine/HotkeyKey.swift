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

import CoreGraphics
import Foundation

/// A dictation key the CGEventTap engine can own. The bare modifiers are exactly
/// the keys RegisterEventHotKey and Electron's globalShortcut cannot capture; F5
/// is here because it is the mic key on Apple keyboards.
public enum HotkeyKey: String, CaseIterable, Codable, Sendable {
    case f5
    case fn
    case rightCommand
    case rightOption
    case rightControl

    /// Modifiers report press and release through flagsChanged and a flag bit.
    /// Regular keys report through keyDown and keyUp, which the tap must both
    /// consume or the key still reaches the focused app.
    public var isModifier: Bool {
        switch self {
        case .f5: return false
        case .fn, .rightCommand, .rightOption, .rightControl: return true
        }
    }

    /// Virtual keycode carried in the flagsChanged event.
    public var keyCode: Int64 {
        switch self {
        case .f5: return 96 // kVK_F5
        case .fn: return 63
        case .rightCommand: return 54
        case .rightOption: return 61
        case .rightControl: return 62
        }
    }

    /// Whether this key is DOWN per the event's flags. Sided keys use the raw
    /// device-specific bits (NX_DEVICERCMDKEYMASK etc.) — the generic masks stay
    /// set while the opposite-side twin is held, which made us miss releases
    /// (audit L4). Regular keys get their press state from keyDown/keyUp, so the
    /// engine never asks this of one.
    public func isDown(in flags: CGEventFlags) -> Bool {
        switch self {
        case .f5:
            return false
        case .fn:
            return flags.contains(.maskSecondaryFn)
        case .rightCommand:
            return flags.rawValue & 0x10 != 0 // NX_DEVICERCMDKEYMASK
        case .rightOption:
            return flags.rawValue & 0x40 != 0 // NX_DEVICERALTKEYMASK
        case .rightControl:
            return flags.rawValue & 0x2000 != 0 // NX_DEVICERCTLKEYMASK
        }
    }

    public var displayName: String {
        switch self {
        case .f5: return "F5 🎤"
        case .fn: return "fn 🌐"
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        case .rightControl: return "Right ⌃"
        }
    }
}

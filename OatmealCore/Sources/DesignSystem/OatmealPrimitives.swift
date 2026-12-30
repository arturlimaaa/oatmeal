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

// MARK: - OMEyebrow

/// Small mono uppercase label. Used above titles, as section markers, and as
/// quiet metadata captions. Pass `ink2` on `paper2`, where `ink3` fails WCAG AA.
public struct OMEyebrow: View {
    public var text: String
    public var color: Color

    public init(_ text: String, color: Color = Color.om.ink3) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        Text(text.uppercased())
            .font(.om.eyebrow)
            .tracking(1.8)
            .foregroundStyle(color)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - OMKbd

/// Keystroke pill (`⌘K`, `⌘⇧9`). Mono, soft card background, tiny shadow line
/// at the bottom so it reads as a key rather than as text.
public struct OMKbd: View {
    public var text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text)
            .font(.om.kbd)
            .foregroundStyle(Color.om.ink3)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.om.card)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.om.line2, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - OMHairline

/// A single-pixel divider in the hairline color. Use for section separators,
/// sidebar edges, and sub-toolbar borders.
public struct OMHairline: View {
    public enum Axis { case horizontal, vertical }
    public var axis: Axis

    public init(_ axis: Axis = .horizontal) { self.axis = axis }

    public var body: some View {
        switch axis {
        case .horizontal:
            Color.om.line.frame(height: 1)
        case .vertical:
            Color.om.line.frame(width: 1)
        }
    }
}

// MARK: - OMCard

/// A soft card container: card-colored background, hairline border, medium radius.
public struct OMCard<Content: View>: View {
    public var padding: CGFloat
    public var content: Content

    public init(padding: CGFloat = OMSpacing.s4, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .background(Color.om.card)
            .overlay(
                RoundedRectangle(cornerRadius: OMRadius.md)
                    .strokeBorder(Color.om.line, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: OMRadius.md))
    }
}

// MARK: - OMButton

/// Variant for `OMButton`. Primary is ink-on-paper (dark inverted button),
/// secondary is card-on-paper with a hairline border.
public enum OMButtonVariant {
    case primary
    case secondary
    case destructive
}

/// Oatmeal button. Wraps a native `Button` with a `ButtonStyle` so keyboard
/// focus and accessibility still work.
public struct OMButton<Label: View>: View {
    public var variant: OMButtonVariant
    public var action: () -> Void
    public var label: () -> Label

    public init(
        variant: OMButtonVariant = .secondary,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.variant = variant
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: action, label: label)
            .buttonStyle(OMButtonStyle(variant: variant))
    }
}

public extension OMButton where Label == Text {
    init(_ title: String, variant: OMButtonVariant = .secondary, action: @escaping () -> Void) {
        self.variant = variant
        self.action = action
        self.label = { Text(title) }
    }
}

private struct OMButtonStyle: ButtonStyle {
    var variant: OMButtonVariant
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let palette = isEnabled ? stylePalette(for: variant, pressed: configuration.isPressed) : Self.disabled
        return configuration.label
            .font(.om.button)
            .foregroundStyle(palette.fg)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.bg)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private struct StylePalette { let fg: Color; let bg: Color; let border: Color }

    /// v2 never styled a disabled button. Every variant goes inert: `ink3` on `card` (4.89:1) with a `line` border.
    private static let disabled = StylePalette(fg: Color.om.ink3, bg: Color.om.card, border: Color.om.line)

    private func stylePalette(for variant: OMButtonVariant, pressed: Bool) -> StylePalette {
        switch variant {
        case .primary:
            return StylePalette(
                fg: Color.om.paper,
                bg: pressed ? Color.om.ink2 : Color.om.ink,
                border: Color.om.ink
            )
        case .secondary:
            return StylePalette(
                fg: Color.om.ink,
                bg: pressed ? Color.om.paper2 : Color.om.card,
                border: Color.om.line2
            )
        case .destructive:
            return StylePalette(
                fg: Color.om.ember,
                bg: pressed
                    ? Color.om.ember.opacity(0.16)
                    : Color.om.ember.opacity(0.08),
                border: Color.om.ember.opacity(0.3)
            )
        }
    }
}

// MARK: - OMRecDot

/// The recording indicator — a red dot with an expanding pulse ring.
/// Respects `Reduce Motion` by disabling the pulse animation when the user
/// has that accessibility setting enabled.
public struct OMRecDot: View {
    public var size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    public init(size: CGFloat = 8) { self.size = size }

    public var body: some View {
        Circle()
            .fill(Color.om.recDot)
            .frame(width: size, height: size)
            .overlay(
                Circle()
                    .stroke(Color.om.recDot.opacity(0.55), lineWidth: 2)
                    .scaleEffect(pulse ? 2.4 : 1.0)
                    .opacity(pulse ? 0 : 1)
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeOut(duration: 1.6).repeatForever(autoreverses: false),
                        value: pulse
                    )
            )
            .onAppear { if !reduceMotion { pulse = true } }
            .accessibilityLabel("Recording")
    }
}

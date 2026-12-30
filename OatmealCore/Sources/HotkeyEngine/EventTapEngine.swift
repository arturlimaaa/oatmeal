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
import CoreGraphics
import Foundation

/// Owns the system-wide CGEventTap that powers the dictation key.
///
/// Design (docs/design/oatmeal-architecture.md — HotkeyEngine):
///  - Dedicated thread with its own CFRunLoop; the callback only classifies events,
///    runs the pure `HotkeyProcessor` under a lock (microseconds), and forwards
///    intents to the owner via a closure.
///  - Consumes the configured key's events (that's what makes the key *ours*):
///    flagsChanged for a modifier, keyDown/keyUp plus autorepeats for a regular
///    key. Esc key-downs are consumed too, but ONLY while a session is active.
///    Everything else passes.
///  - Self-healing: re-enables on kCGEventTapDisabledBy* and polls tapIsEnabled
///    every 5s — a non-nil tap is not a healthy tap.
public final class EventTapEngine {
    public enum State: Equatable {
        case stopped
        /// Tap creation failed — Accessibility permission is missing.
        case permissionDenied
        case running
    }

    public private(set) var state: State = .stopped

    /// Called with each intent, on an arbitrary internal thread — the owner hops
    /// to the main actor.
    public var onIntent: ((HotkeyIntent) -> Void)?
    /// Called when the tap had to be revived (telemetry for the #1 field failure).
    public var onTapRevived: (() -> Void)?

    /// The primary key, then the optional second key (architecture decision 17).
    private var keys: [(key: HotkeyKey, role: HotkeyRole)]
    private let lock = NSLock()
    private var processor = HotkeyProcessor()
    private var keysDown: Set<HotkeyKey> = []
    /// Set by the app while a session is in flight beyond the grammar's view
    /// (transcribing/inserting, or UI-started hands-free) so Esc still cancels
    /// (audit L8/L13 — the machine supported cancel, the tap never delivered it).
    private var externalSessionActive = false

    private var tapThread: Thread?
    private var tapPort: CFMachPort?
    private var runLoop: CFRunLoop?
    private let timerQueue = DispatchQueue(label: "com.arturlimaaa.oatmeal.hotkey.timer")
    private var doubleTapTimer: DispatchSourceTimer?
    private var healthTimer: DispatchSourceTimer?

    public init(key: HotkeyKey, secondKey: HotkeyKey? = nil) {
        keys = Self.watchList(key, secondKey)
    }

    deinit {
        stop()
    }

    public func setKeys(primary: HotkeyKey, secondary: HotkeyKey?) {
        lock.lock()
        keys = Self.watchList(primary, secondary)
        // A key still watched keeps its down state: resetting the edge detector
        // while the user is physically holding the key would swallow the coming
        // key-up and strand the session (reachable via any settings write
        // re-applying hotkey config mid-hold).
        keysDown.formIntersection(keys.map(\.key))
        lock.unlock()
    }

    private static func watchList(_ primary: HotkeyKey, _ secondary: HotkeyKey?) -> [(key: HotkeyKey, role: HotkeyRole)] {
        guard let secondary, secondary != primary else { return [(primary, .primary)] }
        return [(primary, .primary), (secondary, .secondary)]
    }

    /// Caller holds the lock.
    private func watched(_ keyCode: Int64, modifier: Bool) -> (key: HotkeyKey, role: HotkeyRole)? {
        keys.first { $0.key.keyCode == keyCode && $0.key.isModifier == modifier }
    }

    /// Feeds one press or release of a watched key to the grammar. Caller holds
    /// the lock; this releases it. Returns false when the event was not an edge.
    private func handleEdge(_ key: HotkeyKey, role: HotkeyRole, isDown: Bool, at now: TimeInterval) -> Bool {
        guard isDown != keysDown.contains(key) else {
            lock.unlock()
            return false
        }
        if isDown { keysDown.insert(key) } else { keysDown.remove(key) }
        let fx = processor.handle(isDown ? .hotkeyDown(role) : .hotkeyUp(role), at: now)
        lock.unlock()
        apply(fx)
        return true
    }

    public func setDoubleTapLockEnabled(_ enabled: Bool) {
        lock.lock()
        processor.doubleTapLockEnabled = enabled
        lock.unlock()
    }

    /// The coordinator refused our .begin — the grammar's session is phantom.
    public func resetGrammar() {
        lock.lock()
        processor.reset()
        lock.unlock()
    }

    public func setExternalSessionActive(_ active: Bool) {
        lock.lock()
        externalSessionActive = active
        lock.unlock()
    }

    /// Starts the tap. Returns false (state == .permissionDenied) without Accessibility trust.
    /// Safe to call again after the user grants Accessibility (onboarding flow).
    @discardableResult
    public func start() -> Bool {
        if state == .permissionDenied {
            tapThread = nil
            state = .stopped
        }
        guard tapThread == nil else { return state == .running }

        let thread = Thread { [weak self] in
            self?.threadMain()
        }
        thread.name = "com.arturlimaaa.oatmeal.eventtap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()

        // Wait briefly for the thread to report tap creation success/failure.
        let deadline = Date().addingTimeInterval(2)
        while state == .stopped && Date() < deadline {
            usleep(10_000)
        }
        if state == .running {
            startHealthTimer()
        }
        return state == .running
    }

    public func stop() {
        doubleTapTimer?.cancel(); doubleTapTimer = nil
        healthTimer?.cancel(); healthTimer = nil
        if let runLoop { CFRunLoopStop(runLoop) }
        if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: false) }
        tapPort = nil
        runLoop = nil
        tapThread = nil
        state = .stopped
    }

    // MARK: - Tap thread

    private func threadMain() {
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let engine = Unmanaged<EventTapEngine>.fromOpaque(userInfo).takeUnretainedValue()
                return engine.handle(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            Log.hotkey.error("EventTapEngine: tap creation failed — Accessibility not granted")
            state = .permissionDenied
            return
        }

        tapPort = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        state = .running
        Log.hotkey.info("EventTapEngine: tap running (keys=\(self.keys.map(\.key.rawValue), privacy: .public))")
        CFRunLoopRun()
        Log.hotkey.info("EventTapEngine: run loop exited")
    }

    // MARK: - Event classification (tap thread)

    /// Internal so tests can feed synthetic events without creating a tap.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Tap health: the OS silently disables taps that are slow or during login events.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tapPort {
                CGEvent.tapEnable(tap: tapPort, enable: true)
                Log.hotkey.warning("EventTapEngine: tap disabled by \(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public) — re-enabled")
                onTapRevived?()
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let now = ProcessInfo.processInfo.systemUptime

        switch type {
        case .flagsChanged:
            lock.lock()
            guard let (key, role) = watched(keyCode, modifier: true) else {
                lock.unlock()
                return Unmanaged.passUnretained(event)
            }
            guard handleEdge(key, role: role, isDown: key.isDown(in: event.flags), at: now) else {
                return Unmanaged.passUnretained(event)
            }
            return nil // consume: this key is ours

        case .keyDown, .keyUp:
            // Our own synthetic events (the InsertionEngine's ⌘V) are tagged with a
            // magic userData value and must never feed the grammar.
            guard event.getIntegerValueField(.eventSourceUserData) != SyntheticEventTag.magic else {
                return Unmanaged.passUnretained(event)
            }
            // A regular dictation key (F5) arrives here rather than as flagsChanged.
            // Both edges AND the autorepeats between them are consumed, or holding
            // the key types into whatever is focused.
            lock.lock()
            if let (key, role) = watched(keyCode, modifier: false) {
                // A non-edge here is an autorepeat while held: ours, consumed all the same.
                _ = handleEdge(key, role: role, isDown: type == .keyDown, at: now)
                return nil
            }
            lock.unlock()

            // Everything below is key-DOWN grammar; releases of other keys pass.
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            // Autorepeats are echoes, not intent: a key held down before the
            // session started must not abort it, and repeated Space/Esc must not
            // re-fire gestures.
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else {
                return Unmanaged.passUnretained(event)
            }
            lock.lock()
            // Space while the dictation key is physically held = hands-free lock.
            // Timing-free by construction — both keys are simply down together.
            if keyCode == 49, processor.isKeyHeld {
                let fx = processor.handle(.spaceLock, at: now)
                lock.unlock()
                apply(fx)
                return nil // the Space is a gesture, not typing
            }
            // Esc cancels grammar sessions AND externally-tracked ones
            // (in-flight transcription, UI-started hands-free).
            if keyCode == 53, externalSessionActive, !processor.isSessionActive {
                lock.unlock()
                onIntent?(.cancel)
                return nil
            }
            guard processor.isSessionActive else {
                lock.unlock()
                return Unmanaged.passUnretained(event)
            }
            if keyCode == 53 { // Esc
                let fx = processor.handle(.escDown, at: now)
                lock.unlock()
                apply(fx)
                return nil // consume Esc only while dictating
            }
            let fx = processor.handle(.otherKeyDown, at: now)
            lock.unlock()
            apply(fx)
            return Unmanaged.passUnretained(event) // typing passes through

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func apply(_ fx: HotkeyProcessor.Effects) {
        // Timer lifecycle is confined to timerQueue — apply() runs on the tap
        // thread AND the timer queue, and unsynchronized DispatchSourceTimer
        // mutation is a crash (audit L17).
        if fx.disarmTimer || fx.armTimer != nil {
            let delay = fx.armTimer
            timerQueue.async { [weak self] in
                guard let self else { return }
                self.doubleTapTimer?.cancel()
                self.doubleTapTimer = nil
                guard let delay else { return }
                let timer = DispatchSource.makeTimerSource(queue: self.timerQueue)
                timer.schedule(deadline: .now() + delay)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let fx = self.processor.handle(.doubleTapTimeout, at: ProcessInfo.processInfo.systemUptime)
                    self.lock.unlock()
                    self.apply(fx)
                }
                timer.resume()
                self.doubleTapTimer = timer
            }
        }
        for intent in fx.intents {
            onIntent?(intent)
        }
    }

    // MARK: - Health polling

    private func startHealthTimer() {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self, let tapPort = self.tapPort else { return }
            if !CGEvent.tapIsEnabled(tap: tapPort) {
                CGEvent.tapEnable(tap: tapPort, enable: true)
                Log.hotkey.warning("EventTapEngine: health poll found tap disabled — re-enabled")
                self.onTapRevived?()
            }
        }
        timer.resume()
        healthTimer = timer
    }
}

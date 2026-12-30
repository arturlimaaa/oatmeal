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
import CoreAudio
import EventKit

/// Keeps `DetectionSignals` current from Core Audio property listeners, NSWorkspace notifications and
/// EventKit changes. Nothing polls the HAL (PRD 04 R11).
@MainActor
public final class SignalMonitor {
    public private(set) var signals = DetectionSignals() {
        didSet { if signals != oldValue { onChange?() } }
    }

    private let calendar: CalendarService?
    private var onChange: (() -> Void)?
    private var watchedProcesses: Set<AudioObjectID> = []
    private var watchedDevice: AudioObjectID?
    private var observers: [Any] = []

    /// Pass nil to leave `events` empty, for example without a Calendar grant.
    public init(calendar: CalendarService?) {
        self.calendar = calendar
    }

    /// Installs the listeners, reads every signal, calls `onChange` once, then again whenever a signal changes.
    // ponytail: no stop(); listeners live as long as the process. Add one when Settings can turn detection off at runtime.
    public func start(onChange: @escaping () -> Void) {
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshApps() }
            })
        }
        if let calendar {
            observers.append(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: calendar.store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshEvents() }
            })
            // The window below moves with the clock, so a store that never changes still needs a re-query.
            observers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshEvents() }
            })
        }
        refreshAudio()
        refreshApps()
        refreshEvents()
        self.onChange = onChange
        onChange()
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = Self.address(selector)
        AudioObjectAddPropertyListenerBlock(object, &address, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshAudio() }
        }
    }

    private func refreshAudio() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let processes = Self.objects(system, kAudioHardwarePropertyProcessObjectList)
        for process in Set(processes).subtracting(watchedProcesses) {
            listen(process, kAudioProcessPropertyIsRunningInput)
        }
        watchedProcesses = Set(processes)
        let device = Self.value(system, kAudioHardwarePropertyDefaultInputDevice, AudioObjectID(kAudioObjectUnknown))
            .flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
        if let device, device != watchedDevice {
            listen(device, kAudioDevicePropertyDeviceIsRunningSomewhere)
            watchedDevice = device
        }

        var next = signals
        next.micHolders = processes
            .filter { Self.value($0, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1 }
            .map { process in
                let pid = Self.value(process, kAudioProcessPropertyPID, pid_t(-1)) ?? -1
                // Helper processes can lack a Core Audio bundle id; the running-app table may still name them.
                let bundleID = Self.string(process, kAudioProcessPropertyBundleID)
                    ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                return MicHolder(pid: pid, bundleID: bundleID)
            }
            .sorted { $0.pid < $1.pid }
        next.inputRunningSomewhere = device.flatMap { Self.value($0, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) } == 1
        next.inputTransport = device.flatMap { Self.value($0, kAudioDevicePropertyTransportType, UInt32(0)) }.map(Self.transportName)
        signals = next
    }

    private func refreshApps() {
        let workspace = NSWorkspace.shared
        var next = signals
        next.running = Set(workspace.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)).sorted()
        next.frontmost = workspace.frontmostApplication?.bundleIdentifier
        signals = next
    }

    private func refreshEvents() {
        guard let calendar else { return }
        let now = Date()
        // Covers every event rules 5 and 8 can match before the next refresh: starts up to 15 min back, lead time up to 5 min ahead.
        signals.events = calendar.events(startingFrom: now - 20 * 60, to: now + 10 * 60)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let text = value?.takeRetainedValue() as String?, !text.isEmpty else { return nil }
        return text
    }

    private static func transportName(_ type: UInt32) -> String {
        switch type {
        case kAudioDeviceTransportTypeBuiltIn: "built-in"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        default: String(decoding: withUnsafeBytes(of: type.bigEndian) { Array($0) }, as: UTF8.self)
        }
    }
}

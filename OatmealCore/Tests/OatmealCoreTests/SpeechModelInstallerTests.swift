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
import AVFoundation
import XCTest
@testable import OatmealCore

/// PRD 01 R13: language models install in the background, once each, with progress.
@MainActor
final class SpeechModelInstallerTests: XCTestCase {
    /// `prepare` reports half done, then waits for `release()`.
    actor GatedEngine: TranscriptionEngine {
        nonisolated let id = EngineID.appleSpeech
        private let status: AssetStatus
        private let failure: Error?
        private(set) var prepared: [String] = []
        private var gate: CheckedContinuation<Void, Never>?

        init(status: AssetStatus = .needsDownload, failure: Error? = nil) {
            self.status = status
            self.failure = failure
        }

        var waiting: Bool { gate != nil }

        func assetStatus(for locale: Locale) async -> AssetStatus { status }

        func prepare(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
            prepared.append(locale.identifier)
            progress(0.5)
            await withCheckedContinuation { gate = $0 }
            if let failure { throw failure }
            progress(1)
        }

        func release() {
            gate?.resume()
            gate = nil
        }

        func start(locale: Locale, partials: Bool) async throws -> any TranscriptionStream {
            throw TranscriptionError.speechModelNotInstalled
        }
    }

    private let portuguese = Locale(identifier: "pt-BR")

    private func until(_ condition: () async -> Bool) async {
        var tries = 0
        while !(await condition()), tries < 500 {
            tries += 1
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func testInstallsEachLanguageOnceAtATime() async {
        let engine = GatedEngine()
        let installer = SpeechModelInstaller(engine: engine)
        var installed: [String] = []
        installer.onInstalled = { installed.append($0.identifier) }

        installer.install(portuguese)
        installer.install(portuguese)
        await until { await engine.waiting }
        await engine.release()
        await until { !installed.isEmpty }

        let prepared = await engine.prepared
        XCTAssertEqual([prepared, installed], [["pt-BR"], ["pt-BR"]])
    }

    /// A meeting waits on the install dictation started, so a language never downloads twice (owner decision 44).
    func testASecondCallerWaitsForTheRunningInstall() async {
        let engine = GatedEngine()
        let installer = SpeechModelInstaller(engine: engine)

        let first = installer.install(portuguese)
        let second = installer.install(portuguese)
        await until { await engine.waiting }
        await engine.release()
        let installed = [await first.value, await second.value]

        let prepared = await engine.prepared
        XCTAssertEqual(Joined(sameInstall: first == second, installed: installed, prepared: prepared),
                       Joined(sameInstall: true, installed: [true, true], prepared: ["pt-BR"]))
    }

    private struct Joined: Equatable {
        var sameInstall: Bool
        var installed: [Bool]
        var prepared: [String]
    }

    func testPublishesProgressWhileInstalling() async {
        let engine = GatedEngine()
        let installer = SpeechModelInstaller(engine: engine)

        installer.install(portuguese)
        await until { installer.states["pt-BR"] == .installing(0.5) }
        let during = installer.states
        await engine.release()
        await until { installer.states.isEmpty }

        XCTAssertEqual([during, installer.states], [["pt-BR": .installing(0.5)], [:]])
    }

    func testInstalledLanguageDownloadsNothing() async {
        let engine = GatedEngine(status: .ready)
        let installer = SpeechModelInstaller(engine: engine)
        var installed: [String] = []
        installer.onInstalled = { installed.append($0.identifier) }

        installer.install(portuguese)
        await until { !installer.isInstalling(portuguese) }

        let prepared = await engine.prepared
        XCTAssertEqual([prepared, installed], [[], []])
    }

    func testFailedInstallIsReported() async {
        let engine = GatedEngine(failure: CocoaError(.featureUnsupported))
        let installer = SpeechModelInstaller(engine: engine)

        installer.install(portuguese)
        await until { await engine.waiting }
        await engine.release()
        await until { installer.states["pt-BR"] == .failed }

        XCTAssertEqual(installer.states, ["pt-BR": .failed])
    }
}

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
import Network

/// A loopback HTTP/1.1 server for provider contract tests. It records every
/// request and answers each with one canned reply, so tests need no network.
final class FakeHTTPServer: @unchecked Sendable {
    struct Request: Equatable {
        let method: String
        let path: String
        /// Header names lowercased.
        let headers: [String: String]
        let body: Data
    }

    enum Reply {
        case respond(status: Int, body: String)
        /// Reads the request and never answers.
        case stall
        /// Sends headers, then one body byte every 200 ms for 8 s, so only a wall-clock deadline ends it early.
        case trickle
        /// Reads the request and answers it only when `release()` is called.
        case hold(status: Int, body: String)
    }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    private let listener: NWListener
    private let reply: Reply
    private let queue = DispatchQueue(label: "FakeHTTPServer")
    private var received: [Request] = []
    private var connections: [NWConnection] = []
    private var held: [NWConnection] = []

    init(reply: Reply) throws {
        self.reply = reply
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connections.append(connection)
            connection.start(queue: queue)
            read(connection, buffer: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, listener.port != nil else {
            throw URLError(.cannotConnectToHost)
        }
    }

    var requests: [Request] { queue.sync { received } }

    func stop() {
        queue.sync {
            connections.forEach { $0.cancel() }
            listener.cancel()
        }
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            let buffer = buffer + (chunk ?? Data())
            if let request = Self.parse(buffer) {
                received.append(request)
                answer(connection)
            } else if !isComplete, error == nil {
                read(connection, buffer: buffer)
            }
        }
    }

    private func answer(_ connection: NWConnection) {
        switch reply {
        case .stall:
            return
        case let .respond(status, body):
            send(status, body, on: connection)
        case .hold:
            held.append(connection)
        case .trickle:
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 40\r\n\r\n"
            connection.send(content: Data(head.utf8), completion: .idempotent)
            drip(connection)
        }
    }

    /// Answers every request a `.hold` reply kept waiting.
    func release() {
        guard case let .hold(status, body) = reply else { return }
        queue.async { [self] in
            held.forEach { send(status, body, on: $0) }
            held.removeAll()
        }
    }

    private func send(_ status: Int, _ body: String, on connection: NWConnection) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status) Fake\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func drip(_ connection: NWConnection) {
        queue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard connection.state == .ready else { return }
            connection.send(content: Data(" ".utf8), completion: .idempotent)
            self?.drip(connection)
        }
    }

    /// A complete request: head, then exactly Content-Length body bytes.
    private static func parse(_ data: Data) -> Request? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data[split.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        return Request(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body))
    }
}

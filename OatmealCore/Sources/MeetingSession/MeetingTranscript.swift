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

/// What the live window shows: both channels' finals merged by time, and each
/// channel's volatile text, which is replaced in place and never stored.
public struct MeetingTranscript: Equatable, Sendable {
    public private(set) var finals: [MeetingSegment] = []
    public private(set) var volatile: [Channel: MeetingSegment] = [:]

    public init(finals: [MeetingSegment] = []) {
        self.finals = finals.sorted(by: MeetingSegment.precedes)
    }

    /// Finals in order, then the volatile text still in progress.
    public var rows: [(segment: MeetingSegment, isFinal: Bool)] {
        finals.map { ($0, true) }
            + volatile.values.sorted(by: MeetingSegment.precedes).map { ($0, false) }
    }

    /// A final replaces this channel's volatile text up to its end.
    mutating func addFinal(_ segment: MeetingSegment) {
        let index = finals.lastIndex { !MeetingSegment.precedes(segment, $0) }.map { $0 + 1 } ?? 0
        finals.insert(segment, at: index)
        if let pending = volatile[segment.channel], pending.end <= segment.end {
            volatile[segment.channel] = nil
        }
    }

    mutating func setVolatile(_ segment: MeetingSegment) {
        volatile[segment.channel] = segment
    }

    mutating func clearVolatile() {
        volatile = [:]
    }

    /// A channel's lines, final and volatile, when its transcript starts over.
    mutating func remove(_ channel: Channel) {
        finals.removeAll { $0.channel == channel }
        volatile[channel] = nil
    }
}

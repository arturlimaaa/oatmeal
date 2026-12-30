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

/// Maps a channel's stream time, which engines count in frames, to meeting time,
/// which comes from host-time anchors (PRD 02 R9). A device rebuild drops audio, so
/// frame counts alone would shift Me against Them; re-anchoring on every
/// discontinuity keeps both channels on one timeline.
struct ChannelClock: Equatable {
    /// Smaller jumps are converter latency and buffer jitter, not lost audio.
    static let discontinuity = 0.5

    private(set) var anchors: [ClockAnchor]
    /// Seconds of audio fed so far, which is also the CAF offset.
    private(set) var streamSeconds = 0.0

    init(anchors: [ClockAnchor] = []) {
        self.anchors = anchors
    }

    /// Records a buffer whose first frame was captured at `meetingSeconds`.
    /// Returns true when it started a new anchor.
    mutating func advance(frames: Int, sampleRate: Double, capturedAt meetingSeconds: Double) -> Bool {
        defer { streamSeconds += Double(frames) / sampleRate }
        if !anchors.isEmpty, abs(meetingTime(streamSeconds) - meetingSeconds) < Self.discontinuity {
            return false
        }
        anchors.append(ClockAnchor(stream: streamSeconds, meeting: meetingSeconds))
        return true
    }

    func meetingTime(_ stream: Double) -> Double {
        guard let anchor = anchors.last(where: { $0.stream <= stream }) ?? anchors.first else { return stream }
        return anchor.meeting + (stream - anchor.stream)
    }

    /// The inverse, for finding where in the CAF a meeting time falls.
    func streamTime(_ meeting: Double) -> Double {
        guard let anchor = anchors.last(where: { $0.meeting <= meeting }) ?? anchors.first else { return meeting }
        return max(0, anchor.stream + (meeting - anchor.meeting))
    }
}

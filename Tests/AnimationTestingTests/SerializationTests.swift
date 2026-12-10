import AnimationTesting
import Foundation
import Serialization
import SerializationJSON
import Testing

@Suite struct SerializationTests {
  @Test func traceRoundTripsThroughJSON() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1, input: ["row": "0"], id: 1)
    builder.addFrames(count: 3) { time in
      [observed("title", x: time), ElementObservation(id: "gone", status: .detached)]
    }
    builder.gaps = [ObservationGap(start: 0.01, end: 0.2, reason: "display-link callback gap")]
    let trace = builder.build()
    let decoded = try AnimationTrace.decode(trace.encoded())
    #expect(decoded == trace)
  }

  @Test func rejectsOtherFormatVersions() throws {
    var trace = TraceBuilder().build()
    trace.formatVersion = 99
    #expect(throws: TraceError.unsupportedFormatVersion(99)) {
      try AnimationTrace.decode(trace.encoded())
    }
  }

  @Test func suiteRoundTripsThroughJSON() throws {
    let suite = CheckSuite(
      id: "open",
      checks: [
        Check(
          "title",
          .relativePosition(
            RelativePosition(
              subject: "title",
              .minX,
              reference: "divider",
              .maxX,
              expected: .value(20),
              tolerance: 2,
              window: TimeWindow(
                from: .event("transition.open", .begin),
                to: .event("transition.open", .end, offset: 0.05)
              )
            )
          )
        ),
        Check(
          "sizing",
          required: false,
          requirements: Requirements(device: .physical, slowAnimations: .disabled),
          .eventBudget(
            EventBudget(
              name: "message.size",
              window: .wholeTrace,
              identityKeys: ["id"],
              maximumDuplicates: 0
            )
          )
        ),
      ]
    )
    let data = try JSONSerializer().serialize(suite)
    #expect(try JSONDeserializer().deserialize(CheckSuite.self, from: data) == suite)
  }

  @Test func evaluationIsReproducibleFromASavedTrace() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1)
    builder.event("transition.open", .end, at: 0.4)
    builder.addFrames(count: 30) { time in
      [
        observed("title", x: paneX(time) + 20 + (time > 0.2 ? 5 : 0)),
        observed("divider", x: paneX(time)),
      ]
    }
    let suite = CheckSuite(
      id: "s",
      checks: [
        Check(
          "title",
          .relativePosition(
            RelativePosition(
              subject: "title",
              .minX,
              reference: "divider",
              .minX,
              expected: .value(20),
              tolerance: 1,
              window: TimeWindow(
                from: .event("transition.open", .begin),
                to: .event("transition.open", .end)
              )
            )
          )
        )
      ]
    )
    let trace = builder.build()
    let first = Evaluator.evaluate(suite, on: trace)
    let second = Evaluator.evaluate(suite, on: try AnimationTrace.decode(trace.encoded()))
    #expect(first == second)
    #expect(try first.encoded() == second.encoded())
  }
}

@Suite struct VideoSyncTests {
  private let markers = [
    SyncMarker(
      name: "start",
      shownTime: 0.0,
      hiddenTime: 0.15,
      frame: Rect(x: 0, y: 629, width: 40, height: 40),
      color: "FF00FF"
    ),
    SyncMarker(
      name: "end",
      shownTime: 2.6,
      hiddenTime: 2.75,
      frame: Rect(x: 0, y: 629, width: 40, height: 40),
      color: "FF00FF"
    ),
  ]

  @Test func estimatesOffsetAndErrorFromMarkerTransitions() throws {
    // Video started 5.3 s before the probe and shows changes 20–30 ms late.
    let presence = (0..<600).map { frame -> (videoTime: Double, visible: Bool) in
      let videoTime = Double(frame) / 60
      let trace = videoTime - 5.3
      let visible = (trace >= 0.025 && trace < 0.175) || (trace >= 2.62 && trace < 2.775)
      return (videoTime, visible)
    }
    let edges = VideoSyncEstimator.edges(presence: presence)
    #expect(edges.count == 4)
    let sync = try VideoSyncEstimator.estimate(
      markers: markers,
      edges: edges,
      videoPath: "v.mp4",
      frameCount: 600,
      medianFrameInterval: 1.0 / 60
    )
    #expect(abs(sync.offset - -5.33) < 0.02)
    #expect(sync.errorBound < 0.04)
    #expect(sync.errorBound >= 1.0 / 60)
  }

  @Test func boundsErrorAroundTheMedianForSkewedOffsets() throws {
    // Offsets 0, 0, 0 and 0.1 s: the median is 0, and one transition is 100 ms away from it.
    let edges = [
      VideoMarkerEdge(kind: .appeared, videoTime: 0.0, frameIndex: 0),
      VideoMarkerEdge(kind: .disappeared, videoTime: 0.15, frameIndex: 9),
      VideoMarkerEdge(kind: .appeared, videoTime: 2.6, frameIndex: 156),
      VideoMarkerEdge(kind: .disappeared, videoTime: 2.65, frameIndex: 159),
    ]
    let sync = try VideoSyncEstimator.estimate(
      markers: markers,
      edges: edges,
      videoPath: "v",
      frameCount: 200,
      medianFrameInterval: 1.0 / 60
    )
    #expect(sync.offset == 0)
    #expect(abs(sync.errorBound - (0.1 + 1.0 / 60)) < 1e-9)
  }

  @Test func boundsErrorByTheLongestIntervalBeforeAnEdge() throws {
    // 60 fps with the frame before the second edge dropped: that edge waited 50 ms.
    var presence: [(videoTime: Double, visible: Bool)] = []
    for frame in 0..<200 where frame != 9 && frame != 10 {
      let time = Double(frame) / 60
      presence.append((time, (time >= 0.0 && time < 0.15) || (time >= 2.6 && time < 2.75)))
    }
    let edges = VideoSyncEstimator.edges(presence: presence)
    let sync = try VideoSyncEstimator.estimate(
      markers: markers,
      edges: edges,
      videoPath: "v",
      frameCount: presence.count,
      medianFrameInterval: 1.0 / 60
    )
    #expect(sync.errorBound >= 3.0 / 60 - 1e-9)
  }

  @Test func refusesMismatchedTransitions() {
    let edges = [VideoMarkerEdge(kind: .appeared, videoTime: 1, frameIndex: 60)]
    #expect(throws: VideoSyncError.edgeCountMismatch(markers: 4, edges: 1)) {
      try VideoSyncEstimator.estimate(
        markers: markers,
        edges: edges,
        videoPath: "v",
        frameCount: 1,
        medianFrameInterval: 1.0 / 60
      )
    }
  }
}

@Suite struct XCTraceTests {
  @Test func parsesSignpostsAndPairsIntervals() throws {
    let url = try #require(
      Bundle.module.url(forResource: "os-signpost", withExtension: "xml", subdirectory: "Fixtures")
    )
    let rows = try XCTraceSignposts.parse(Data(contentsOf: url))
    #expect(rows.count == 3)
    #expect(rows[0].process == "Example (42)")
    #expect(rows[1].subsystem == "com.other")
    #expect(rows[2].name == "transition.open")
    let intervals = XCTraceSignposts.intervals(rows)
    #expect(
      intervals == [
        XCTraceInterval(
          name: "transition.open",
          message: "isAnimation=YES",
          start: 1_000_000_000,
          duration: 360_000_000
        )
      ]
    )
  }
}

@Suite struct VideoSyncCandidateTests {
  private let markers = [
    SyncMarker(
      name: "start",
      shownTime: 0.0,
      hiddenTime: 0.15,
      frame: Rect(x: 0, y: 629, width: 40, height: 40),
      color: "FF00FF"
    ),
    SyncMarker(
      name: "end",
      shownTime: 2.6,
      hiddenTime: 2.75,
      frame: Rect(x: 0, y: 629, width: 40, height: 40),
      color: "FF00FF"
    ),
  ]

  private func presence(
    _ visible: (Double) -> Bool
  ) -> [(videoTime: Double, visible: Bool)] {
    (0..<600).map { frame in
      let videoTime = Double(frame) / 60
      return (videoTime, visible(videoTime))
    }
  }

  @Test func picksTheCandidateWhoseTransitionsMatchTheTrace() throws {
    // Magenta UI covers another possible marker location for most of the recording,
    // with four transitions spaced unlike the markers.
    let decoy = presence { ($0 >= 1 && $0 < 4) || ($0 >= 4.5 && $0 < 9) }
    let real = presence { time in
      let trace = time - 5.3
      return (trace >= 0.025 && trace < 0.175) || (trace >= 2.62 && trace < 2.775)
    }
    #expect(decoy.count { $0.visible } > real.count { $0.visible })
    let sync = try VideoSyncEstimator.estimate(
      markers: markers,
      candidates: [decoy, real],
      videoPath: "v.mp4",
      medianFrameInterval: 1.0 / 60
    )
    #expect(abs(sync.offset - -5.33) < 0.02)
    #expect(sync.errorBound < 0.04)
  }

  @Test func reportsWhyNoCandidateAligns() {
    let none = presence { _ in false }
    #expect(throws: VideoSyncError.self) {
      try VideoSyncEstimator.estimate(
        markers: markers,
        candidates: [none, none],
        videoPath: "v.mp4",
        medianFrameInterval: 1.0 / 60
      )
    }
  }
}

@Suite struct DecodingDefaultsTests {
  private let window = #"""
    {"start": {"reference": "traceStart"}, "end": {"reference": "traceEnd"}}
    """#

  private func decode<T: JSONDeserializable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDeserializer().deserialize(type, from: Data(json.utf8))
  }

  @Test func appliesInitializerDefaultsToOmittedKeys() throws {
    let scrub = try decode(
      ScrubProgress.self,
      #"{"animator": "open", "element": "pane", "edge": "minX", "tolerance": 2}"#
    )
    #expect(scrub == ScrubProgress(animator: "open", element: "pane", edge: .minX, tolerance: 2))
    let visibility = try decode(Visibility.self, #"{"elements": "title", "window": \#(window)}"#)
    #expect(visibility.minimumOpacity == 0.99)
    #expect(visibility.tolerance == 0.5)
    #expect(visibility.maximumNotFoundFraction == 0.1)
    #expect(visibility.minimumFrames == 3)
    let quiet = try decode(Quiescence.self, #"{"window": \#(window)}"#)
    #expect(quiet.events.isEmpty)
    #expect(quiet.tolerance == 0.5)
    let final = try decode(FinalState.self, #"{"at": {"reference": "traceEnd"}}"#)
    #expect(final == FinalState(at: .traceEnd))
    let gaps = try decode(CallbackGaps.self, #"{"window": \#(window), "maximumInterval": 0.05}"#)
    #expect(gaps.minimumFrames == 3)
    let interval = try decode(IntervalDuration.self, #"{"name": "transition.open"}"#)
    #expect(interval.occurrence == 0)
  }

  @Test func stillRequiresKeysWithoutDefaults() {
    #expect(throws: DeserializationError.self) {
      try decode(ScrubProgress.self, #"{"animator": "open", "element": "pane", "edge": "minX"}"#)
    }
  }
}

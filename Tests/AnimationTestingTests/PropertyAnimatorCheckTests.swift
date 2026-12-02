import AnimationTesting
import Testing

private func scrubTrace(linear: Bool, observedCurve: (Double) -> Double) -> TraceBuilder {
  var builder = TraceBuilder()
  builder.addFrames(count: 5) { _ in [observed("divider", x: 860)] }
  for (step, fraction) in [0.0, 0.25, 0.5, 0.75, 1.0].enumerated() {
    let index = builder.frames.count
    let x = 860 - 460 * observedCurve(fraction)
    builder.frames.append(
      FrameRecord(
        index: index,
        time: 0.1 + Double(step) * 0.25,
        targetTime: 0,
        observations: [observed("divider", x: x)],
        label: "scrub"
      )
    )
    builder.event(
      "animator.scrub",
      .instant,
      at: 0.1 + Double(step) * 0.25,
      input: [
        "animator": "open", "fraction": "\(fraction)", "scrubsLinearly": "\(linear)",
        "frameImmediate": "\(index)", "frameAfterFlush": "\(index)", "frameNextCommit": "\(index)",
      ]
    )
  }
  return builder
}

private func easeInOut(_ x: Double) -> Double {
  // Reference values for cubic-bezier(0.42, 0, 0.58, 1).
  [0.0: 0.0, 0.25: 0.129, 0.5: 0.5, 0.75: 0.871, 1.0: 1.0][x] ?? x
}

@Suite struct PropertyAnimatorCheckTests {
  private let linearCheck = Check(
    "scrub",
    .scrubProgress(ScrubProgress(animator: "open", element: "divider", edge: .minX, tolerance: 2))
  )

  @Test func linearScrubbingMatchesFraction() {
    #expect(
      Evaluator.evaluate(linearCheck, on: scrubTrace(linear: true, observedCurve: { $0 }).build())
        .status == .pass
    )
  }

  @Test func curvedScrubbingMatchesTheTimingCurve() {
    #expect(
      Evaluator.evaluate(
        linearCheck,
        on: scrubTrace(linear: false, observedCurve: easeInOut).build()
      ).status
        == .pass
    )
  }

  @Test func detectsDisplayThatIgnoresScrubsLinearly() {
    let result = Evaluator.evaluate(
      linearCheck,
      on: scrubTrace(linear: true, observedCurve: easeInOut).build()
    )
    #expect(result.status == .fail)
    #expect(result.findings.count == 2)
  }

  @Test func detectsStaleDisplayAfterSettingProgress() {
    // The sample still shows the previous step's position.
    let stale = scrubTrace(linear: true) { fraction in max(0, fraction - 0.25) }
    #expect(Evaluator.evaluate(linearCheck, on: stale.build()).status == .fail)
  }

  @Test func labeledSamplesDoNotCountAsCadenceFrames() {
    var builder = scrubTrace(linear: true, observedCurve: { $0 })
    builder.addFrames(from: 1.5, count: 5) { _ in [observed("divider", x: 400)] }
    var spec = Continuity(
      elements: "divider",
      edge: .minX,
      maximumSpeed: 10,
      allowance: 1,
      window: .wholeTrace,
      minimumCoverage: 0
    )
    spec.maximumSamplingGap = 2
    // Labeled scrub samples are skipped, so only the cadence step from 860 to 400 pt is judged.
    let result = Evaluator.evaluate(Check("steady", .continuity(spec)), on: builder.build())
    #expect(result.findings.count == 1)
  }

  @Test func checksStateTransitionsAndCompletionPosition() {
    var builder = TraceBuilder()
    builder.event(
      "animator.state",
      .instant,
      at: 0.1,
      input: ["animator": "open", "state": "active", "running": "false"]
    )
    builder.event(
      "animator.state",
      .instant,
      at: 0.2,
      input: ["animator": "open", "state": "stopped", "running": "false"]
    )
    builder.event(
      "animator.completion",
      .instant,
      at: 0.21,
      input: ["animator": "open", "position": "end"]
    )
    builder.event(
      "animator.state",
      .instant,
      at: 0.22,
      input: ["animator": "open", "state": "inactive", "running": "false"]
    )
    let expected = EventSequence([
      .init("animator.state", ["state": "active", "running": "false"]),
      .init("animator.state", ["state": "stopped"]),
      .init("animator.completion", ["position": "end"]),
      .init("animator.state", ["state": "inactive"]),
    ])
    #expect(
      Evaluator.evaluate(Check("sequence", .eventSequence(expected)), on: builder.build()).status
        == .pass
    )
    var reversed = expected
    reversed.expected[2] = .init("animator.completion", ["position": "start"])
    let result = Evaluator.evaluate(
      Check("sequence", .eventSequence(reversed)),
      on: builder.build()
    )
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual.contains("position=end") == true)
  }
}

@Suite struct EmptySequenceTests {
  @Test func passesAnEmptyExpectedSequence() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { _ in [] }
    let check = Check("none", .eventSequence(EventSequence([])))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .pass)
    let guarded = Check(
      "guarded",
      requirements: Requirements(precondition: EventSequence([])),
      .intervalDuration(IntervalDuration(name: "missing"))
    )
    // An empty precondition does not make the check inconclusive on its own.
    #expect(Evaluator.evaluate(guarded, on: builder.build()).summary.contains("did not begin"))
  }
}

import AnimationTesting
import Foundation
import Serialization
import SerializationJSON
import Testing

private let openWindow = TimeWindow(
  from: .event("transition.open", .begin),
  to: .event("transition.open", .end)
)

private func openTrace(
  titleLag: Double = 0,
  jumpAt: Double? = nil,
  titleFound: (Double) -> Bool = { _ in true }
) -> TraceBuilder {
  var builder = TraceBuilder()
  builder.event("transition.open", .begin, at: 0.1, id: 1)
  builder.event("transition.open", .end, at: 0.4, id: 1)
  builder.addFrames(count: 40) { time in
    let pane = paneX(time)
    let titleX = paneX(time - titleLag) + 20
    var observations = [observed("divider", x: pane, width: 1, height: 669)]
    if titleFound(time) {
      observations.append(observed("title", x: titleX, y: 38, width: 90, height: 21))
    } else {
      observations.append(ElementObservation(id: "title", status: .notFound))
    }
    for index in 0..<3 {
      var y = 500 - Double(index) * 60
      if let jumpAt, time >= jumpAt, time < jumpAt + 2 * TraceBuilder.interval { y += 24 }
      observations.append(observed("message.\(index)", x: pane + 20, y: y, width: 200, height: 44))
    }
    return observations
  }
  return builder
}

@Suite struct RelativePositionTests {
  let check = Check(
    "title-follows-pane",
    .relativePosition(
      RelativePosition(
        subject: "title",
        .minX,
        reference: "divider",
        .minX,
        expected: .value(20),
        tolerance: 2,
        window: openWindow
      )
    )
  )

  @Test func passesWhenTheTitleMovesWithThePane() {
    let report = Evaluator.evaluate(CheckSuite(id: "s", checks: [check]), on: openTrace().build())
    #expect(report.status == .pass)
  }

  @Test func failsWhenTheTitleLagsByAFrame() throws {
    let report = Evaluator.evaluate(
      CheckSuite(id: "s", checks: [check]),
      on: openTrace(titleLag: 1.0 / 60).build()
    )
    let result = try #require(report.results.first)
    #expect(result.status == .fail)
    let finding = try #require(result.findings.first)
    #expect(finding.elementID == "title")
    #expect(finding.frameIndex != nil)
    #expect(report.exitCode == 1)
  }

  @Test func isInconclusiveWhenTrackingFails() {
    let trace = openTrace(titleFound: { $0 < 0.2 }).build()
    #expect(Evaluator.evaluate(check, on: trace).status == .inconclusive)
  }

  @Test func isInconclusiveWhenSamplesAroundAGapPass() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1)
    builder.event("transition.open", .end, at: 0.4)
    let title = { (time: Double) in
      [
        observed("title", x: paneX(time) + 20, y: 38),
        observed("divider", x: paneX(time), width: 1),
      ]
    }
    builder.addFrames(count: 12, title)
    // 150 ms without samples in the middle of the open.
    builder.addFrames(from: 0.35, count: 10, title)
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func judgesTheDelayBeforeTheFirstSampleSeparately() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1)
    builder.event("transition.open", .end, at: 0.4)
    let title = { (time: Double) in
      [
        observed("title", x: paneX(time) + 20, y: 38),
        observed("divider", x: paneX(time), width: 1),
      ]
    }
    builder.addFrames(count: 5, title)
    // The first sample in the open arrives 70 ms after it begins.
    builder.addFrames(from: 0.17, count: 20, title)
    guard case .relativePosition(let spec) = check.kind else { return }
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
    let tolerant = Check("title", .relativePosition(spec.sampling(leadingGap: 0.1)))
    #expect(Evaluator.evaluate(tolerant, on: builder.build()).status == .pass)
  }

  @Test func isInconclusiveWhenTheWindowAnchorIsMissing() {
    var builder = openTrace()
    builder.events.removeAll { $0.name == "transition.open" }
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("not found"))
  }
}

@Suite struct ContinuityTests {
  let check = Check(
    "messages-steady",
    .continuity(
      Continuity(
        elements: "message.*",
        edge: .minY,
        maximumSpeed: 120,
        allowance: 1,
        window: openWindow
      )
    )
  )

  @Test func passesWhenMessagesOnlyMoveHorizontally() {
    #expect(Evaluator.evaluate(check, on: openTrace().build()).status == .pass)
  }

  @Test func failsOnAVerticalJump() throws {
    let result = Evaluator.evaluate(check, on: openTrace(jumpAt: 0.25).build())
    #expect(result.status == .fail)
    let finding = try #require(result.findings.first)
    #expect(finding.elementID?.hasPrefix("message.") == true)
    #expect(abs(finding.time - 0.25) < 0.02)
  }

  @Test func allowsASpringOvershootWithinTheSpeedLimit() {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { time in
      // Damped spring settling at y = 300 with 6 pt overshoot.
      let y = 300 + 6 * exp(-6 * time) * cos(18 * time)
      return [observed("bubble", x: 10, y: y)]
    }
    let check = Check(
      "spring",
      .continuity(
        Continuity(
          elements: "bubble",
          edge: .minY,
          maximumSpeed: 150,
          allowance: 0.5,
          window: .wholeTrace
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .pass)
  }

  @Test func scalesTheAllowanceWithElapsedTime() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { time in [observed("bubble", x: 0, y: time * 100)] }
    // A 250 ms stall during steady 100 pt/s motion is not a jump.
    builder.addFrames(from: 0.32, count: 5) { time in [observed("bubble", x: 0, y: time * 100)] }
    var continuity = Continuity(
      elements: "bubble",
      edge: .minY,
      maximumSpeed: 120,
      allowance: 0.5,
      window: .wholeTrace,
      minimumCoverage: 0
    )
    continuity.maximumSamplingGap = 0.3
    #expect(
      Evaluator.evaluate(Check("stall", .continuity(continuity)), on: builder.build()).status
        == .pass
    )
  }

  @Test func treatsAnUnsampledIntervalAsMissingEvidence() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { time in [observed("bubble", x: 0, y: time * 100)] }
    builder.addFrames(from: 0.32, count: 5) { time in [observed("bubble", x: 0, y: time * 100)] }
    let check = Check(
      "stall",
      .continuity(
        Continuity(
          elements: "bubble",
          edge: .minY,
          maximumSpeed: 120,
          allowance: 0.5,
          window: .wholeTrace,
          minimumCoverage: 0
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("not observed"))
  }
}

@Suite struct VisibilityAndOverlapTests {
  @Test func failsWhenAnElementFades() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      [observed("title", x: 10, opacity: time > 0.15 ? 0.2 : 1)]
    }
    let check = Check("visible", .visibility(Visibility(elements: "title", window: .wholeTrace)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func failsWhenAnElementLeavesItsContainer() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      [
        observed("pane", x: 400, width: 551, height: 669),
        observed("bubble", x: time > 0.2 ? 380 : 420, y: 100),
      ]
    }
    let check = Check(
      "clipped",
      .visibility(Visibility(elements: "bubble", window: .wholeTrace, container: "pane"))
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.message.contains("clipped") == true)
  }

  @Test func treatsUnresolvedElementsAsInconclusive() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      [time > 0.1 ? ElementObservation(id: "title", status: .notFound) : observed("title", x: 10)]
    }
    let check = Check("visible", .visibility(Visibility(elements: "title", window: .wholeTrace)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func detectsOverlappingBubbles() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { time in
      [
        observed("message.0", x: 20, y: 500, height: 44),
        observed("message.1", x: 20, y: time > 0.1 ? 480 : 440, height: 44),
      ]
    }
    let check = Check("overlap", .noOverlap(NoOverlap(elements: "message.*", window: .wholeTrace)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }
}

@Suite struct StateAndWorkTests {
  @Test func catchesALateCompletionThatReselects() throws {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    builder.event("state", .state, at: 0.1, input: ["selected": "Alex"])
    builder.event("state", .state, at: 0.3, input: ["selected": "none"])
    builder.event("state", .state, at: 0.7, input: ["selected": "Alex"])
    let check = Check(
      "final",
      .finalState(FinalState(at: .traceEnd, state: ["selected": "none"], stableFor: 0.5))
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.contains { $0.actual.contains("none → Alex") })
  }

  @Test func isInconclusiveWithoutAStateSnapshot() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    let check = Check("final", .finalState(FinalState(at: .traceEnd, state: ["selected": "none"])))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func flagsRepeatedSizingWithIdenticalInputs() throws {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    for pass in 0..<2 {
      for item in 0..<5 {
        builder.event(
          "message.size",
          .measure,
          at: 0.1 + Double(pass) * 0.2 + Double(item) * 0.001,
          input: ["id": "\(item)", "width": "431"],
          duration: 0.0001
        )
      }
    }
    let budget = EventBudget(
      name: "message.size",
      window: .wholeTrace,
      identityKeys: ["id", "width"],
      maximumDuplicates: 0,
      minimumCount: 1
    )
    let result = Evaluator.evaluate(Check("sizing", .eventBudget(budget)), on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.count == 5)
  }

  @Test func allowsRecomputationWhenTheInputChanges() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    for (pass, width) in ["431", "551"].enumerated() {
      builder.event(
        "message.size",
        .measure,
        at: 0.1 + Double(pass) * 0.2,
        input: ["id": "0", "width": width],
        duration: 0.0001
      )
    }
    let budget = EventBudget(
      name: "message.size",
      window: .wholeTrace,
      identityKeys: ["id", "width"],
      maximumDuplicates: 0,
      minimumCount: 1
    )
    #expect(
      Evaluator.evaluate(Check("sizing", .eventBudget(budget)), on: builder.build()).status == .pass
    )
  }

  @Test func treatsMissingInstrumentationAsInconclusive() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    let budget = EventBudget(
      name: "message.size",
      window: .wholeTrace,
      maximumDuplicates: 0,
      minimumCount: 1
    )
    #expect(
      Evaluator.evaluate(Check("sizing", .eventBudget(budget)), on: builder.build()).status
        == .inconclusive
    )
  }

  @Test func flagsWorkAndMotionAfterSettling() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.2)
    builder.event("message.size", .measure, at: 0.5, input: ["id": "0"], duration: 0.001)
    builder.addFrames(count: 60) { time in [observed("title", x: time > 0.6 ? 412 : 400)] }
    let window = TimeWindow(from: .event("transition.open", .end, offset: 0.1), to: .traceEnd)
    let work = Check("work", .quiescence(Quiescence(events: ["message.*"], window: window)))
    let motion = Check("motion", .quiescence(Quiescence(stillElements: "title", window: window)))
    let report = Evaluator.evaluate(
      CheckSuite(id: "s", checks: [work, motion]),
      on: builder.build()
    )
    #expect(report.status(of: "work") == .fail)
    #expect(report.status(of: "motion") == .fail)
  }

  @Test func reportsMainThreadStalls() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0)
    builder.event("transition.open", .end, at: 0.5)
    builder.addFrames(count: 10) { _ in [] }
    // Frames continue past the window end, so only the 150 ms stall is out of bounds.
    builder.addFrames(from: 0.3, count: 15) { _ in [] }
    let check = Check(
      "stall",
      .callbackGaps(CallbackGaps(window: openWindow, maximumInterval: 0.05))
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual.hasPrefix("15") == true)
  }

  @Test func measuresIntervalDuration() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1, id: 7)
    builder.event("transition.open", .end, at: 0.5, id: 7)
    let fast = Check(
      "fast",
      .intervalDuration(IntervalDuration(name: "transition.open", maximum: 0.35))
    )
    #expect(Evaluator.evaluate(fast, on: builder.build()).status == .fail)
  }
}

@Suite struct RequirementTests {
  @Test func physicalDeviceChecksAreUnsupportedOnTheSimulator() {
    let check = Check(
      "hitches",
      requirements: Requirements(device: .physical),
      .callbackGaps(CallbackGaps(window: .wholeTrace, maximumInterval: 0.05))
    )
    let report = Evaluator.evaluate(CheckSuite(id: "s", checks: [check]), on: openTrace().build())
    #expect(report.status == .unsupported)
    #expect(report.exitCode == 2)
  }

  @Test func unknownSlowAnimationsStateIsInconclusive() {
    var builder = openTrace()
    builder.slowAnimations = SlowAnimationsRecord(
      state: .unknown,
      measuredSpeed: nil,
      method: "test"
    )
    let check = Check(
      "speed",
      requirements: Requirements(slowAnimations: .disabled),
      .intervalDuration(IntervalDuration(name: "transition.open", maximum: 1))
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func unfinishedScenariosAreInconclusive() {
    var builder = openTrace()
    builder.completion = Completion(status: .timedOut)
    let check = Check("d", .intervalDuration(IntervalDuration(name: "transition.open", maximum: 1)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func optionalChecksDoNotDecideTheSuite() {
    let failing = Check(
      "fast",
      required: false,
      .intervalDuration(IntervalDuration(name: "transition.open", maximum: 0.01))
    )
    let passing = Check(
      "slow",
      .intervalDuration(IntervalDuration(name: "transition.open", maximum: 1))
    )
    let report = Evaluator.evaluate(
      CheckSuite(id: "s", checks: [failing, passing]),
      on: openTrace().build()
    )
    #expect(report.status == .pass)
    #expect(report.renderText().contains("FAIL fast"))
  }

  @Test func requiresVideoAlignmentWhenAsked() {
    let check = Check(
      "video",
      requirements: Requirements(maximumVideoSyncError: 0.02),
      .intervalDuration(IntervalDuration(name: "transition.open", maximum: 1))
    )
    #expect(Evaluator.evaluate(check, on: openTrace().build()).status == .inconclusive)
  }
}

@Suite struct PreconditionTests {
  @Test func unmetPreconditionIsInconclusiveNotFail() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1)
    builder.event("transition.open", .end, at: 0.4)
    builder.event("state", .state, at: 0.9, input: ["orientation": "portrait"])
    let precondition = EventSequence([
      .init("transition.open"), .init("state", ["orientation": "portrait"]),
      .init("transition.open"),
    ])
    let check = Check(
      "kept",
      requirements: Requirements(precondition: precondition),
      .finalState(FinalState(at: .traceEnd, state: ["orientation": "landscape"]))
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("precondition"))
  }
}

@Suite struct ThirdReviewTests {
  @Test func treatsAnUnsampledTailAsMissingEvidence() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.4)
    builder.addFrames(count: 13) { _ in
      [observed("title", x: 20), observed("divider", x: 0, width: 1)]
    }
    let check = Check(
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
    // Samples stop at 0.2 s in a window that ends at 0.4 s.
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("last"))
  }

  @Test func rejectsStaleGeometryForAFinalState() {
    var builder = TraceBuilder()
    builder.addFrames(count: 6) { _ in [observed("title", x: 400)] }
    builder.event("state", .state, at: 1.0, input: ["selected": "Alex"])
    let check = Check(
      "final",
      .finalState(
        FinalState(at: .traceEnd, elements: [ElementExpectation(id: "title", visible: true)])
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func catchesAnIntervalThatRunsIntoTheSettledWindow() {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    builder.event("transition.open", .end, at: 0.2, id: 1)
    builder.event("relayout", .begin, at: 0.15, id: 2)
    builder.event("relayout", .end, at: 0.4, id: 2)
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["relayout"],
          window: TimeWindow(from: .event("transition.open", .end, offset: 0.05), to: .traceEnd)
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual.contains("ended at 0.4") == true)
  }
}

@Suite struct FourthReviewTests {
  @Test func countsIntervalTimeAgainstADurationBudget() {
    var builder = TraceBuilder()
    builder.addFrames(count: 70) { _ in [] }
    builder.event("relayout", .begin, at: 0.1, id: 4)
    builder.event("relayout", .end, at: 1.1, id: 4)
    let budget = EventBudget(name: "relayout", window: .wholeTrace, maximumTotalDuration: 0.1)
    let result = Evaluator.evaluate(Check("budget", .eventBudget(budget)), on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual.hasPrefix("1000") == true)
  }

  @Test func isInconclusiveForAnIntervalThatNeverEnds() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    builder.event("relayout", .begin, at: 0.05, id: 4)
    let budget = EventBudget(name: "relayout", window: .wholeTrace, maximumTotalDuration: 0.1)
    #expect(
      Evaluator.evaluate(Check("budget", .eventBudget(budget)), on: builder.build()).status
        == .inconclusive
    )
  }

  @Test func isInconclusiveWhenTrackingIsLostAfterSettling() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.0)
    builder.addFrames(count: 30) { time in
      [time < 0.1 ? observed("title", x: 400) : ElementObservation(id: "title", status: .notFound)]
    }
    let check = Check(
      "still",
      .quiescence(
        Quiescence(
          stillElements: "title",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func failsWhenAnElementLeavesTheWindowAfterSettling() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.0)
    builder.addFrames(count: 30) { time in
      [time < 0.1 ? observed("title", x: 400) : ElementObservation(id: "title", status: .detached)]
    }
    let check = Check(
      "still",
      .quiescence(
        Quiescence(
          stillElements: "title",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func rejectsAnUnknownCheckType() {
    let json = Data(#"{"id": "s", "checks": [{"id": "x", "type": "teleport"}]}"#.utf8)
    #expect(throws: DeserializationError.self) {
      try JSONDeserializer().deserialize(CheckSuite.self, from: json)
    }
  }
}

@Suite struct FifthReviewTests {
  @Test func doesNotTakeAnUnresolvedElementAsAbsent() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { _ in [ElementObservation(id: "title", status: .notFound)] }
    let check = Check(
      "gone",
      .finalState(
        FinalState(at: .traceEnd, elements: [ElementExpectation(id: "title", visible: false)])
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func acceptsADetachedElementAsAbsent() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { _ in [ElementObservation(id: "title", status: .detached)] }
    let check = Check(
      "gone",
      .finalState(
        FinalState(at: .traceEnd, elements: [ElementExpectation(id: "title", visible: false)])
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .pass)
  }

  @Test func requiresStateEvidenceFromTheStartOfTheStablePeriod() {
    var builder = TraceBuilder()
    builder.addFrames(count: 61) { _ in [] }
    builder.event("state", .state, at: 0.9, input: ["selected": "none"])
    let check = Check(
      "stable",
      .finalState(FinalState(at: .traceEnd, state: ["selected": "none"], stableFor: 0.5))
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }
}

@Suite struct SixthReviewTests {
  private let open = TimeWindow(
    from: .event("transition.open", .begin),
    to: .event("transition.open", .end)
  )

  @Test func failsWhenCallbacksStopBeforeTheWindowEnds() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.5)
    builder.addFrames(count: 4) { _ in [] }
    builder.addFrames(from: 0.7, count: 4) { _ in [] }
    let check = Check("gaps", .callbackGaps(CallbackGaps(window: open, maximumInterval: 0.05)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func isInconclusiveWhenTheTraceEndsWithoutCallbacks() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.5)
    builder.addFrames(count: 4) { _ in [] }
    let check = Check("gaps", .callbackGaps(CallbackGaps(window: open, maximumInterval: 0.05)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func keepsQuiescenceFailuresWhenGeometryIsMissing() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.0)
    builder.event("message.size", .measure, at: 0.1, input: ["id": "0"], duration: 0.001)
    builder.addFrames(count: 1) { _ in [observed("title", x: 400)] }
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["message.*"],
          stillElements: "title",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func keepsStateMismatchesWhenGeometryIsUnavailable() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { _ in [ElementObservation(id: "title", status: .notFound)] }
    builder.event("state", .state, at: 0.0, input: ["selected": "Alex"])
    let check = Check(
      "final",
      .finalState(
        FinalState(
          at: .traceEnd,
          state: ["selected": "none"],
          elements: [ElementExpectation(id: "title", visible: false)]
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.elementID == "selected")
  }
}

@Suite struct SignpostPairingTests {
  @Test func pairsIntervalsWithinEachProcess() {
    func signpost(_ time: UInt64, _ type: String, _ process: String) -> XCTraceSignpost {
      XCTraceSignpost(
        time: time,
        eventType: type,
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: "c",
        message: "",
        process: process
      )
    }
    let rows = [
      signpost(0, "Begin", "App (1)"),
      signpost(10, "Begin", "Extension (2)"),
      signpost(20, "End", "App (1)"),
      signpost(50, "End", "Extension (2)"),
    ]
    let durations = XCTraceSignposts.intervals(rows).map(\.duration).sorted()
    #expect(durations == [20, 40])
  }
}

@Suite struct SeventhReviewTests {
  @Test func keepsQuiescenceFailuresWhenNoElementResolves() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.0)
    builder.event("message.size", .measure, at: 0.1, input: ["id": "0"], duration: 0.001)
    builder.addFrames(count: 30) { _ in [ElementObservation(id: "title", status: .notFound)] }
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["message.*"],
          stillElements: "title",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func keepsStateMismatchesWithoutStabilityEvidence() {
    var builder = TraceBuilder()
    builder.addFrames(count: 61) { _ in [] }
    builder.event("state", .state, at: 0.9, input: ["selected": "Alex"])
    let check = Check(
      "final",
      .finalState(FinalState(at: .traceEnd, state: ["selected": "none"], stableFor: 0.5))
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func keepsAConfirmedStallWhenTheTailIsUnknown() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.6)
    builder.addFrames(count: 3) { _ in [] }
    builder.addFrames(from: 0.25, count: 3) { _ in [] }
    let window = TimeWindow(
      from: .event("transition.open", .begin),
      to: .event("transition.open", .end)
    )
    let check = Check("gaps", .callbackGaps(CallbackGaps(window: window, maximumInterval: 0.05)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }
}

@Suite struct EighthReviewTests {
  @Test func isInconclusiveWhenOverlapTrackingIsLost() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      time < 0.05
        ? [
          observed("message.0", x: 20, y: 500, height: 44),
          observed("message.1", x: 20, y: 440, height: 44),
        ]
        : [
          ElementObservation(id: "message.0", status: .notFound),
          ElementObservation(id: "message.1", status: .notFound),
        ]
    }
    let check = Check("overlap", .noOverlap(NoOverlap(elements: "message.*", window: .wholeTrace)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }
}

@Suite struct SignpostCategoryTests {
  @Test func pairsIntervalsWithinEachCategory() {
    func signpost(_ time: UInt64, _ type: String, _ category: String) -> XCTraceSignpost {
      XCTraceSignpost(
        time: time,
        eventType: type,
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: category,
        message: "",
        process: "App (1)"
      )
    }
    let rows = [
      signpost(0, "Begin", "A"),
      signpost(10, "Begin", "B"),
      signpost(20, "End", "A"),
      signpost(50, "End", "B"),
    ]
    #expect(XCTraceSignposts.intervals(rows).map(\.duration).sorted() == [20, 40])
  }
}

@Suite struct NinthReviewTests {
  @Test func keepsGeometryFailuresAcrossASamplingGap() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.4)
    let drifted = { (time: Double) in
      [observed("title", x: 60), observed("divider", x: 0, width: 1)]
    }
    builder.addFrames(count: 4, drifted)
    // 100 ms without samples, then sampling resumes past the window end.
    builder.addFrames(from: 0.15, count: 20, drifted)
    let check = Check(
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
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.summary.contains("could not be judged"))
  }

  @Test func keepsCountFailuresWhenAnIntervalHasNoEnd() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    builder.event("relayout", .begin, at: 0.1, id: 1)
    builder.event("relayout", .end, at: 0.12, id: 1)
    builder.event("relayout", .begin, at: 0.2, id: 2)
    builder.event("relayout", .end, at: 0.22, id: 2)
    builder.event("relayout", .begin, at: 0.3, id: 3)
    let budget = EventBudget(
      name: "relayout",
      window: .wholeTrace,
      maximumCount: 1,
      maximumTotalDuration: 1
    )
    let result = Evaluator.evaluate(Check("budget", .eventBudget(budget)), on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual == "3 events")
  }
}

@Suite struct TenthReviewTests {
  @Test func requiresStateSamplingThroughTheFinalTime() {
    var builder = TraceBuilder()
    // Sampling stops at 0.2 s; a later event moves the trace end to 1.0 s.
    builder.addFrames(count: 12) { _ in [] }
    builder.event("state", .state, at: 0.0, input: ["selected": "none"])
    builder.event("late", .instant, at: 1.0)
    let check = Check("final", .finalState(FinalState(at: .traceEnd, state: ["selected": "none"])))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func evaluatesGeometryWhenStateIsMissing() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [ElementObservation(id: "title", status: .detached)] }
    let check = Check(
      "final",
      .finalState(
        FinalState(
          at: .traceEnd,
          state: ["selected": "Alex"],
          elements: [ElementExpectation(id: "title", visible: true)]
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.elementID == "title")
  }
}

@Suite struct EleventhReviewTests {
  @Test func keepsDriftFoundWithLowCoverage() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.15)
    builder.addFrames(count: 12) { time in
      time < 0.03
        ? [observed("title", x: 20), observed("divider", x: 0, width: 1)]
        : [ElementObservation(id: "title", status: .notFound), observed("divider", x: 0, width: 1)]
    }
    let check = Check(
      "title",
      .relativePosition(
        RelativePosition(
          subject: "title",
          .minX,
          reference: "divider",
          .minX,
          expected: .value(0),
          tolerance: 1,
          window: TimeWindow(
            from: .event("transition.open", .begin),
            to: .event("transition.open", .end)
          )
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.summary.contains("could not be judged"))
  }

  @Test func needsASampleForAFinalState() {
    var builder = TraceBuilder()
    builder.event("state", .state, at: 0.0, input: ["selected": "none"])
    let check = Check("final", .finalState(FinalState(at: .traceEnd, state: ["selected": "none"])))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }
}

@Suite struct TwelfthReviewTests {
  @Test func catchesMeasuredWorkThatRunsIntoTheSettledWindow() {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    builder.event("transition.open", .end, at: 0.2)
    builder.event("message.size", .measure, at: 0.2, input: ["id": "0"], duration: 0.2)
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["message.*"],
          window: TimeWindow(from: .event("transition.open", .end, offset: 0.05), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func keepsBudgetViolationsBelowTheMinimumCount() {
    var builder = TraceBuilder()
    builder.addFrames(count: 70) { _ in [] }
    builder.event("relayout", .measure, at: 0.1, duration: 1.0)
    let budget = EventBudget(
      name: "relayout",
      window: .wholeTrace,
      maximumTotalDuration: 0.1,
      minimumCount: 2
    )
    let result = Evaluator.evaluate(Check("budget", .eventBudget(budget)), on: builder.build())
    #expect(result.status == .fail)
    #expect(result.summary.contains("could not be judged"))
  }

  @Test func judgesAStallBetweenTwoCallbacks() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.0)
    builder.event("transition.open", .end, at: 0.3)
    builder.addFrames(count: 1) { _ in [] }
    builder.addFrames(from: 0.25, count: 1) { _ in [] }
    builder.addFrames(from: 0.31, count: 1) { _ in [] }
    let window = TimeWindow(
      from: .event("transition.open", .begin),
      to: .event("transition.open", .end)
    )
    let check = Check("gaps", .callbackGaps(CallbackGaps(window: window, maximumInterval: 0.05)))
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }
}

@Suite struct ThirteenthReviewTests {
  private let twoFrames = TimeWindow(from: .traceStart, to: .traceStart.offset(by: 1.0 / 60))

  @Test func judgesAnExplicitOffsetBeforeTheFrameMinimum() {
    var builder = TraceBuilder()
    builder.addFrames(count: 2) { _ in
      [observed("title", x: 40), observed("divider", x: 0, width: 1)]
    }
    builder.addFrames(from: 0.05, count: 10) { _ in [] }
    let check = Check(
      "title",
      .relativePosition(
        RelativePosition(
          subject: "title",
          .minX,
          reference: "divider",
          .minX,
          expected: .value(20),
          tolerance: 1,
          window: twoFrames
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func judgesOtherGeometryBeforeTheFrameMinimum() {
    var builder = TraceBuilder()
    builder.addFrames(count: 2) { time in
      [
        observed("message.0", x: 20, y: time > 0 ? 524 : 500, height: 44),
        observed("message.1", x: 20, y: 480, height: 44, opacity: time > 0 ? 0.2 : 1),
      ]
    }
    builder.addFrames(from: 0.05, count: 10) { _ in [] }
    let jump = Check(
      "jump",
      .continuity(
        Continuity(
          elements: "message.0",
          edge: .minY,
          maximumSpeed: 60,
          allowance: 1,
          window: twoFrames
        )
      )
    )
    let visible = Check(
      "visible",
      .visibility(Visibility(elements: "message.1", window: twoFrames))
    )
    let overlap = Check("overlap", .noOverlap(NoOverlap(elements: "message.*", window: twoFrames)))
    let report = Evaluator.evaluate(
      CheckSuite(id: "s", checks: [jump, visible, overlap]),
      on: builder.build()
    )
    #expect(report.status(of: "jump") == .fail)
    #expect(report.status(of: "visible") == .fail)
    #expect(report.status(of: "overlap") == .fail)
  }

  @Test func treatsAMeasurementWithoutDurationAsUnknown() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    builder.event("instruments.hitches", .measure, at: 0.05)
    let budget = EventBudget(
      name: "instruments.hitches",
      window: .wholeTrace,
      maximumTotalDuration: 0.01
    )
    #expect(
      Evaluator.evaluate(Check("budget", .eventBudget(budget)), on: builder.build()).status
        == .inconclusive
    )
  }

  @Test func doesNotCountThePrecedingCallbackAsEvidence() {
    var builder = TraceBuilder()
    // Callbacks at 0.067 s and 0.083 s are in the window; the one at 0.05 s precedes it.
    builder.event("transition.open", .begin, at: 0.06)
    builder.event("transition.open", .end, at: 0.09)
    builder.addFrames(count: 7) { _ in [] }
    let window = TimeWindow(
      from: .event("transition.open", .begin),
      to: .event("transition.open", .end)
    )
    let check = Check(
      "gaps",
      .callbackGaps(
        CallbackGaps(window: window, maximumInterval: 0.05, includesPrecedingInterval: true)
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.framesInWindow == 2)
  }
}

@Suite struct FourteenthReviewTests {
  @Test func treatsADurationlessMeasureBeforeTheWindowAsUnknown() {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    builder.event("transition.open", .end, at: 0.2)
    builder.event("instruments.hitches", .measure, at: 0.2)
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["instruments.*"],
          window: TimeWindow(from: .event("transition.open", .end, offset: 0.05), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }
}

@Suite struct FifteenthReviewTests {
  @Test func countsAnUnresolvedTailAgainstContinuityCoverage() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      time < 0.05
        ? [observed("bubble", x: 0, y: 300)] : [ElementObservation(id: "bubble", status: .notFound)]
    }
    let check = Check(
      "steady",
      .continuity(
        Continuity(
          elements: "bubble",
          edge: .minY,
          maximumSpeed: 60,
          allowance: 1,
          window: .wholeTrace
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }

  @Test func passesASuiteWithOnlyOptionalChecks() {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.1)
    builder.event("transition.open", .end, at: 0.4)
    let check = Check(
      "slow",
      required: false,
      .intervalDuration(IntervalDuration(name: "transition.open", maximum: 0.01))
    )
    let report = Evaluator.evaluate(CheckSuite(id: "s", checks: [check]), on: builder.build())
    #expect(report.status == .pass)
    #expect(report.exitCode == 0)
  }
}

@Suite struct EighteenthReviewTests {
  private let open = TimeWindow(
    from: .event("transition.open", .begin),
    to: .event("transition.open", .end)
  )

  @Test func countsWorkThatStartedBeforeABudgetWindow() {
    var builder = TraceBuilder()
    builder.addFrames(count: 40) { _ in [] }
    builder.event("transition.open", .begin, at: 0.2)
    builder.event("transition.open", .end, at: 0.5)
    // A 100 ms hitch that starts 1 ms before the open.
    builder.event("instruments.hitches", .measure, at: 0.199, duration: 0.1)
    let budget = EventBudget(name: "instruments.hitches", window: open, maximumTotalDuration: 0.05)
    let result = Evaluator.evaluate(Check("hitches", .eventBudget(budget)), on: builder.build())
    #expect(result.status == .fail)
  }

  @Test func treatsUnresolvedElementsBeforeTheyAreSeenAsLostTracking() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      time < 0.1
        ? [
          ElementObservation(id: "message.0", status: .notFound),
          ElementObservation(id: "message.1", status: .notFound),
        ]
        : [
          observed("message.0", x: 20, y: 500, height: 44),
          observed("message.1", x: 20, y: 440, height: 44),
        ]
    }
    let overlap = Check(
      "overlap",
      .noOverlap(NoOverlap(elements: "message.*", window: .wholeTrace))
    )
    let jump = Check(
      "jump",
      .continuity(
        Continuity(
          elements: "message.*",
          edge: .minY,
          maximumSpeed: 60,
          allowance: 1,
          window: .wholeTrace
        )
      )
    )
    let report = Evaluator.evaluate(
      CheckSuite(id: "s", checks: [overlap, jump]),
      on: builder.build()
    )
    #expect(report.status(of: "overlap") == .inconclusive)
    #expect(report.status(of: "jump") == .inconclusive)
  }
}

@Suite struct NineteenthReviewTests {
  private func traceWithUnmatchedEnd() -> AnimationTrace {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    // The interval began before recording started; only its end was captured.
    builder.event("work", .end, at: 0.3)
    return builder.build()
  }

  @Test func countsAnUnmatchedEndAsWorkRunningSinceTheTraceStart() {
    let check = Check(
      "budget",
      .eventBudget(
        EventBudget(
          name: "work",
          window: TimeWindow(from: TimeAnchor(reference: .traceStart, offset: 0.1), to: .traceEnd),
          maximumTotalDuration: 0.1
        )
      )
    )
    let result = Evaluator.evaluate(check, on: traceWithUnmatchedEnd())
    #expect(result.status == .fail)
    #expect(result.summary.contains("200.0 ms"))
  }

  @Test func reportsAnUnmatchedEndInsideAQuietWindow() {
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["work"],
          window: TimeWindow(from: TimeAnchor(reference: .traceStart, offset: 0.2), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: traceWithUnmatchedEnd()).status == .fail)
  }

  @Test func ignoresAnUnmatchedEndBeforeTheWindow() {
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["work"],
          window: TimeWindow(from: TimeAnchor(reference: .traceStart, offset: 0.4), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: traceWithUnmatchedEnd()).status == .pass)
  }

  @Test func keepsDistinctInputsWithSeparatorsApart() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    builder.event("measure", .instant, at: 0.1, input: ["a": "1|b=2"])
    builder.event("measure", .instant, at: 0.2, input: ["a": "1", "b": "2"])
    let check = Check(
      "duplicates",
      .eventBudget(EventBudget(name: "measure", window: .wholeTrace, maximumDuplicates: 0))
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .pass)
  }
}

@Suite struct TwentiethReviewTests {
  @Test func judgesUnresolvedVisibilityPerElement() {
    var builder = TraceBuilder()
    builder.addFrames(count: 20) { time in
      (0..<10).map { index in
        index == 0 && time > 0
          ? ElementObservation(id: "bubble.0", status: .notFound)
          : observed("bubble.\(index)", x: 10, y: Double(index) * 40)
      }
    }
    let check = Check(
      "visible",
      .visibility(Visibility(elements: "bubble.*", window: .wholeTrace))
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("bubble.0"))
  }

  @Test func rejectsANegativeMaximumCountWhenDecoding() {
    let json = #"""
      {"name": "work", "window": {"start": {"reference": "traceStart", "offset": 0, "occurrence": 0},
       "end": {"reference": "traceEnd", "offset": 0, "occurrence": 0}},
       "maximumCount": -1, "minimumCount": 0}
      """#
    #expect(throws: DeserializationError.self) {
      try JSONDeserializer().deserialize(EventBudget.self, from: Data(json.utf8))
    }
  }

  @Test func reportsANegativeLimitBuiltInCodeWithoutTrapping() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    builder.event("work", .instant, at: 0.05)
    let check = Check(
      "budget",
      .eventBudget(EventBudget(name: "work", window: .wholeTrace, maximumCount: -1))
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }
}

@Suite struct TwentyFirstReviewTests {
  @Test func failsQuiescenceWhenAnElementAttachesAfterSettling() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.0)
    builder.addFrames(count: 30) { time in
      [time < 0.1 ? ElementObservation(id: "title", status: .detached) : observed("title", x: 400)]
    }
    let check = Check(
      "still",
      .quiescence(
        Quiescence(
          stillElements: "title",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual == "detached, then attached")
  }
}

@Suite struct VideoMarkerRegionTests {
  private let marker = Rect(x: 0, y: 629, width: 40, height: 669 - 629)
  private let window = Size(width: 951, height: 669)

  @Test func ignoresMagentaOutsideTheMarker() throws {
    let region = try #require(
      VideoMarkerRegion(marker: marker, window: window, videoWidth: 2853, videoHeight: 2007)
    )
    let magenta: (red: UInt8, green: UInt8, blue: UInt8) = (255, 0, 255)
    let white: (red: UInt8, green: UInt8, blue: UInt8) = (255, 255, 255)
    // Magenta UI everywhere except the marker's rectangle.
    let elsewhere = region.showsMarker { x, y in
      x >= region.x && x < region.x + region.width && y >= region.y
        && y < region.y + region.height ? white : magenta
    }
    #expect(!elsewhere)
    let shown = region.showsMarker { x, y in
      x >= region.x && x < region.x + region.width && y >= region.y
        && y < region.y + region.height ? magenta : white
    }
    #expect(shown)
  }

  @Test func locatesTheMarkerInARotatedRecording() {
    // A landscape window recorded on a portrait display: its bottom-left corner appears at
    // the video's bottom-right.
    let candidates = VideoMarkerRegion.candidates(
      marker: marker,
      window: window,
      videoWidth: 2008,
      videoHeight: 2854
    )
    #expect(candidates.map(\.rotation) == [.clockwise, .counterclockwise])
    let counterclockwise = candidates.first { $0.rotation == .counterclockwise }
    #expect((counterclockwise?.x ?? 0) > 1800)
    #expect((counterclockwise?.y ?? 0) > 2700)
  }
}

@Suite struct TwentySecondReviewTests {
  @Test func endsTheTraceAfterItsLastMeasurement() {
    var builder = TraceBuilder()
    builder.event("work", .measure, at: 0.1, duration: 0.1)
    let check = Check(
      "budget",
      .eventBudget(EventBudget(name: "work", window: .wholeTrace, maximumTotalDuration: 0))
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.windowEnd == 0.2)
  }
}

@Suite struct TwentyThirdReviewTests {
  @Test func flagsALongIntervalThatStartsBeforeTheWindowEnd() {
    var builder = TraceBuilder()
    builder.addFrames(count: 50, interval: 0.02) { _ in [] }
    // The last callback in the window is at 0.98 s; the next comes at 1.2 s.
    builder.addFrames(from: 1.2, count: 5, interval: 0.02) { _ in [] }
    let check = Check(
      "gaps",
      .callbackGaps(
        CallbackGaps(
          window: TimeWindow(
            from: .traceStart,
            to: TimeAnchor(reference: .traceStart, offset: 1.0)
          ),
          maximumInterval: 0.05
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }
}

@Suite struct TwentyFourthReviewTests {
  @Test func countsAnOpenIntervalThatBeganBeforeTheWindow() {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    builder.event("work", .begin, at: 0.1)
    let check = Check(
      "count",
      .eventBudget(
        EventBudget(
          name: "work",
          window: TimeWindow(from: TimeAnchor(reference: .traceStart, offset: 0.3), to: .traceEnd),
          maximumCount: 0
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }
}

@Suite struct TwentyFifthReviewTests {
  @Test func rejectsAWindowThatEndsAfterTheTrace() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    builder.event("transition.open", .end, at: 0.3)
    let check = Check(
      "quiet",
      .quiescence(
        Quiescence(
          events: ["work"],
          window: TimeWindow(
            from: .event("transition.open", .end),
            to: .event("transition.open", .end, offset: 0.5)
          )
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("outside the recorded trace"))
  }
}

@Suite struct TwentySeventhReviewTests {
  @Test func defaultsAnOmittedMinimumCountToZero() throws {
    let json = #"""
      {"name": "work", "window": {"start": {"reference": "traceStart", "offset": 0, "occurrence": 0},
       "end": {"reference": "traceEnd", "offset": 0, "occurrence": 0}}, "maximumCount": 2}
      """#
    let budget = try JSONDeserializer().deserialize(EventBudget.self, from: Data(json.utf8))
    #expect(budget.minimumCount == 0)
    #expect(budget.maximumCount == 2)
  }
}

@Suite struct TwentyEighthReviewTests {
  @Test func catchesAStallRecordedOnlyAsAGap() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    var trace = builder.build()
    // The last callback recorded a 200 ms gap, but the run ended before its sample was stored.
    let last = trace.frames.last?.time ?? 0
    trace.gaps.append(
      ObservationGap(start: last, end: last + 0.2, reason: "display-link callback gap of 200 ms")
    )
    let check = Check(
      "gaps",
      .callbackGaps(CallbackGaps(window: .wholeTrace, maximumInterval: 0.05))
    )
    #expect(Evaluator.evaluate(check, on: trace).status == .fail)
  }

  @Test func judgesAnElementVisibleJustBeforeTheWindow() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.1)
    builder.addFrames(count: 30) { time in
      [
        observed("title.a", x: 10),
        time < 0.1
          ? observed("title.b", x: 100) : ElementObservation(id: "title.b", status: .detached),
      ]
    }
    let check = Check(
      "visible",
      .visibility(
        Visibility(
          elements: "title.*",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.contains { $0.elementID == "title.b" })
  }
}

@Suite struct TwentyNinthReviewTests {
  @Test func failsOnAGapCrossingTheWindowStartWithNoLaterFrame() {
    var builder = TraceBuilder()
    builder.addFrames(count: 30) { _ in [] }
    var trace = builder.build()
    let last = trace.frames.last?.time ?? 0
    trace.gaps.append(ObservationGap(start: last, end: last + 0.3, reason: "gap"))
    let check = Check(
      "gaps",
      .callbackGaps(
        CallbackGaps(
          window: TimeWindow(
            from: TimeAnchor(reference: .traceStart, offset: last + 0.1),
            to: .traceEnd
          ),
          maximumInterval: 0.05,
          includesPrecedingInterval: true
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: trace).status == .fail)
  }

  @Test func decodesAnEventSequenceWithoutAWindow() throws {
    let sequence = try JSONDeserializer().deserialize(
      EventSequence.self,
      from: Data(#"{"expected": [{"name": "import.instruments"}]}"#.utf8)
    )
    #expect(sequence == EventSequence([.init("import.instruments")]))
  }
}

@Suite struct ThirtiethReviewTests {
  @Test func catchesARecordedGapWhoseFirstCallbackWasNotStored() {
    var builder = TraceBuilder()
    builder.addFrames(count: 6, interval: 0.02) { _ in [] }
    builder.addFrames(from: 0.30, count: 20, interval: 0.02) { _ in [] }
    var trace = builder.build()
    // The callback at 0.11 s was not stored; the gap from it to 0.30 s was recorded.
    trace.gaps.append(ObservationGap(start: 0.11, end: 0.30, reason: "gap"))
    let check = Check(
      "gaps",
      .callbackGaps(
        CallbackGaps(
          window: TimeWindow(from: TimeAnchor(reference: .traceStart, offset: 0.10), to: .traceEnd),
          maximumInterval: 0.05
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: trace).status == .fail)
  }

  @Test func leavesQuiescenceUnknownWhenATargetIsGoneAtTheWindowStart() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.1)
    builder.addFrames(count: 30) { time in
      [
        observed("title.a", x: 10),
        time < 0.1
          ? observed("title.b", x: 100) : ElementObservation(id: "title.b", status: .detached),
      ]
    }
    let check = Check(
      "still",
      .quiescence(
        Quiescence(
          stillElements: "title.*",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .inconclusive)
    #expect(result.summary.contains("title.b"))
  }
}

@Suite struct ThirtyFirstReviewTests {
  @Test func judgesAJumpFromTheSampleBeforeTheWindow() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.1)
    builder.addFrames(count: 30) { time in
      [observed("bubble", x: 0, y: time < 0.1 ? 300 : 340)]
    }
    let check = Check(
      "steady",
      .continuity(
        Continuity(
          elements: "bubble",
          edge: .minY,
          maximumSpeed: 60,
          allowance: 1,
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }

  @Test func endsTheTraceAtTheLatestFrameEvenWhenStoredOutOfOrder() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    var trace = builder.build()
    // An on-demand sample at 0.5 s stored before a cadence sample from 0.2 s.
    let late = FrameRecord(index: 10, time: 0.5, targetTime: 0.5, observations: [], label: "next")
    let early = FrameRecord(index: 11, time: 0.2, targetTime: 0.2, observations: [])
    trace.frames.append(contentsOf: [late, early])
    let check = Check(
      "gaps",
      .callbackGaps(CallbackGaps(window: .wholeTrace, maximumInterval: 0.05))
    )
    #expect(Evaluator.evaluate(check, on: trace).windowEnd == 0.5)
  }
}

@Suite struct ThirtySecondReviewTests {
  @Test func failsQuiescenceWhenAGroupMemberAppearsAfterSettling() {
    var builder = TraceBuilder()
    builder.event("transition.open", .end, at: 0.0)
    builder.addFrames(count: 30) { time in
      [observed("message.0", x: 10)] + (time < 0.2 ? [] : [observed("message.1", x: 10, y: 60)])
    }
    let check = Check(
      "still",
      .quiescence(
        Quiescence(
          stillElements: "message.*",
          window: TimeWindow(from: .event("transition.open", .end), to: .traceEnd)
        )
      )
    )
    let result = Evaluator.evaluate(check, on: builder.build())
    #expect(result.status == .fail)
    #expect(result.findings.first?.actual == "absent, then observed")
  }
}

@Suite struct ThirtyThirdReviewTests {
  @Test func endsTheTraceAtTheLastSyncMarkerChange() {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    var trace = builder.build()
    trace.syncMarkers = [
      SyncMarker(
        name: "end",
        shownTime: 0.4,
        hiddenTime: 0.55,
        frame: Rect(x: 0, y: 0, width: 40, height: 40),
        color: "FF00FF"
      )
    ]
    let check = Check(
      "gaps",
      .callbackGaps(CallbackGaps(window: .wholeTrace, maximumInterval: 0.05))
    )
    let result = Evaluator.evaluate(check, on: trace)
    #expect(result.windowEnd == 0.55)
    // The last callback is at 0.15 s, so the rest of the recording is an unknown tail.
    #expect(result.status == .inconclusive)
  }

  @Test func returnsATrackInTimeOrder() {
    var builder = TraceBuilder()
    builder.addFrames(count: 3) { _ in [observed("title", x: 0)] }
    var trace = builder.build()
    trace.frames.insert(
      FrameRecord(
        index: 3,
        time: 0.5,
        targetTime: 0.5,
        observations: [observed("title", x: 1)],
        label: "next"
      ),
      at: 1
    )
    let times = trace.track("title").map(\.frame.time)
    #expect(times == times.sorted())
  }
}

@Suite struct ThirtyFourthReviewTests {
  @Test func endsTheTraceAtTheFinishTime() throws {
    var builder = TraceBuilder()
    builder.addFrames(count: 10) { _ in [] }
    var trace = builder.build()
    trace.finishTime = 0.6
    let check = Check(
      "gaps",
      .callbackGaps(CallbackGaps(window: .wholeTrace, maximumInterval: 0.05))
    )
    let result = Evaluator.evaluate(check, on: trace)
    #expect(result.windowEnd == 0.6)
    #expect(result.status == .inconclusive)
    // The finish time survives encoding, and older traces without it still decode.
    let decoded = try AnimationTrace.decode(trace.encoded())
    #expect(decoded.finishTime == 0.6)
    trace.finishTime = nil
    #expect(try AnimationTrace.decode(trace.encoded()).finishTime == nil)
  }
}

import AnimationTesting
import Testing

@Suite struct InstrumentsDiagnosticsTests {
  private func trace(offsets: [String] = ["-0.5"], source: String = "run.trace") -> AnimationTrace {
    var builder = TraceBuilder()
    for offset in offsets {
      builder.event(
        InstrumentsImport.marker,
        .instant,
        at: 0.5,
        input: ["source": source, "offset": offset]
      )
    }
    return builder.build()
  }

  private func result(
    _ id: String = "gap",
    status: CheckStatus = .fail,
    start: Double? = 0.5,
    end: Double? = 0.8,
    required: Bool = true
  ) -> CheckResult {
    CheckResult(
      id: id,
      type: "relativePosition",
      required: required,
      status: status,
      summary: "A diagnostic window",
      windowStart: start,
      windowEnd: end
    )
  }

  private func report(_ results: [CheckResult], trace: AnimationTrace) -> Report {
    Report(suiteID: "suite", trace: trace, results: results, evidence: [])
  }

  @Test func translatesFailureToRecordingClockAndPreservesVerdict() throws {
    let trace = trace()
    let report = report([result()], trace: trace)
    let plan = try InstrumentsDiagnostics.plan(report: report, trace: trace, source: "run.trace")
    let window = try #require(plan.windows.first)
    #expect(abs(window.start - 0.9) < 1e-9)
    #expect(abs(window.end - 1.4) < 1e-9)
    #expect(report.status == .fail)
  }

  @Test func keepsInconclusiveWindowsButSkipsPassingAndOptionalChecks() throws {
    let trace = trace()
    let report = report(
      [
        result("pass", status: .pass), result("optional", required: false),
        result("missing-samples", status: .inconclusive),
      ],
      trace: trace
    )
    let plan = try InstrumentsDiagnostics.plan(report: report, trace: trace, source: "run.trace")
    #expect(plan.windows.map(\.checkID) == ["missing-samples"])
  }

  @Test func reportsMissingWindowsWithoutInventingATimeRange() throws {
    let trace = trace()
    let report = report([result(start: nil, end: nil)], trace: trace)
    let plan = try InstrumentsDiagnostics.plan(report: report, trace: trace, source: "run.trace")
    #expect(plan.windows.isEmpty)
    #expect(plan.unresolvedChecks == ["gap"])
  }

  @Test func refusesAnAlignmentFromAnotherRecording() {
    let trace = trace()
    #expect(throws: InstrumentsDiagnostics.PlanningError.missingAlignment("other.trace")) {
      try InstrumentsDiagnostics.plan(
        report: report([result()], trace: trace),
        trace: trace,
        source: "other.trace"
      )
    }
  }

  @Test func refusesConflictingAndNonfiniteOffsets() {
    let conflicting = trace(offsets: ["-0.5", "-0.6"])
    #expect(throws: InstrumentsDiagnostics.PlanningError.ambiguousAlignment("run.trace")) {
      try InstrumentsDiagnostics.plan(
        report: report([result()], trace: conflicting),
        trace: conflicting,
        source: "run.trace"
      )
    }
    let invalid = trace(offsets: ["nan"])
    #expect(throws: InstrumentsDiagnostics.PlanningError.missingAlignment("run.trace")) {
      try InstrumentsDiagnostics.plan(
        report: report([result()], trace: invalid),
        trace: invalid,
        source: "run.trace"
      )
    }
  }

  @Test func clampsRecordingStartAndPadsInstantaneousChecks() throws {
    let trace = trace(offsets: ["0.5"])
    let plan = try InstrumentsDiagnostics.plan(
      report: report([result(start: 0.5, end: 0.5)], trace: trace),
      trace: trace,
      source: "run.trace"
    )
    #expect(plan.windows == [.init(checkID: "gap", start: 0, end: 0.1)])
  }

  @Test func refusesReversedWindowsAndNonpositivePadding() {
    let trace = trace()
    #expect(throws: InstrumentsDiagnostics.PlanningError.invalidWindow("gap")) {
      try InstrumentsDiagnostics.plan(
        report: report([result(start: 1, end: 0)], trace: trace),
        trace: trace,
        source: "run.trace"
      )
    }
    #expect(throws: InstrumentsDiagnostics.PlanningError.invalidPadding) {
      try InstrumentsDiagnostics.plan(
        report: report([result()], trace: trace),
        trace: trace,
        source: "run.trace",
        padding: 0
      )
    }
  }

  @Test func refusesAReportFromAnotherScenario() {
    let trace = trace()
    var report = report([result()], trace: trace)
    report.scenarioID = "another-scenario"
    #expect(throws: InstrumentsDiagnostics.PlanningError.mismatchedScenario) {
      try InstrumentsDiagnostics.plan(report: report, trace: trace, source: "run.trace")
    }
  }

  @Test func doesNotAttributeAWindowBeforeTheRecordingStarted() throws {
    let trace = trace(offsets: ["2"])
    let plan = try InstrumentsDiagnostics.plan(
      report: report([result()], trace: trace),
      trace: trace,
      source: "run.trace"
    )
    #expect(plan.windows.isEmpty)
    #expect(plan.unresolvedChecks == ["gap"])
  }
}

import AnimationTesting
import Foundation
import Testing

@Suite struct InstrumentsImportTests {
  private func table() throws -> XCTraceTable {
    let url = try #require(
      Bundle.module.url(forResource: "hitches", withExtension: "xml", subdirectory: "Fixtures")
    )
    return try XCTraceTable.parse(Data(contentsOf: url))
  }

  @Test func parsesColumnsAndResolvesReferences() throws {
    let table = try table()
    #expect(table.schema == "hitches")
    #expect(table.columns.first == "start")
    #expect(table.rows.count == 2)
    #expect(table.rows[1]["display"]?.display == "Display 2")
    #expect(XCTraceTable.seconds(table.rows[0]["duration"]) == 0.008333333)
  }

  @Test func alignsRowsOnASharedSignpostAndKeepsTheAppProcess() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.event("transition.open", .end, at: 0.85)
    let signposts = [
      XCTraceSignpost(
        time: 1_000_000_000,
        eventType: "Begin",
        identifier: "2",
        name: "transition.open",
        subsystem: "com.example.app",
        category: "AnimationTesting",
        message: "",
        process: "Example (42)"
      )
    ]
    let merged = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: signposts,
      tables: [table()],
      anchor: "transition.open",
      process: "Example",
      source: "run.trace"
    )
    let hitches = merged.events.filter { $0.name == "instruments.hitches" }
    #expect(hitches.count == 1)
    // 1.2 s in Instruments is 0.2 s after the anchor, so 0.7 s in the trace.
    #expect(abs((hitches.first?.time ?? 0) - 0.7) < 1e-9)
    let budget = Check(
      "hitches",
      .eventBudget(
        EventBudget(
          name: "instruments.hitches",
          window: TimeWindow(
            from: .event("transition.open", .begin),
            to: .event("transition.open", .end)
          ),
          maximumTotalDuration: 0
        )
      )
    )
    #expect(Evaluator.evaluate(budget, on: merged).status != .pass)
  }

  @Test func dropsRowsWithoutAProcessWhenFilteringByProcess() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    var table = try table()
    table.rows = table.rows.map { row in row.filter { $0.key != "process" } }
    let signposts = [
      XCTraceSignpost(
        time: 1_000_000_000,
        eventType: "Begin",
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: "c",
        message: "",
        process: "Example (42)"
      )
    ]
    let merged = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: signposts,
      tables: [table],
      anchor: "transition.open",
      process: "Example",
      source: "x"
    )
    #expect(merged.events.filter { $0.name == "instruments.hitches" }.isEmpty)
  }

  @Test func refusesToGuessWithoutAnAnchor() throws {
    #expect(throws: InstrumentsImportError.self) {
      try InstrumentsImport.merge(
        into: TraceBuilder().build(),
        signposts: [],
        tables: [],
        anchor: "transition.open",
        source: "x"
      )
    }
  }
}

@Suite struct InstrumentsBoundsTests {
  @Test func dropsRowsOutsideTheScenarioAndKeepsTheTraceEnd() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    let trace = builder.build()
    let url = try #require(
      Bundle.module.url(forResource: "hitches", withExtension: "xml", subdirectory: "Fixtures")
    )
    let table = try XCTraceTable.parse(Data(contentsOf: url))
    // The anchor is at 1.0 s in Instruments: the hitch at 1.2 s maps inside the trace,
    // the one at 3.0 s maps to 2.5 s, after the trace ends at about 1 s.
    let signposts = [
      XCTraceSignpost(
        time: 1_000_000_000,
        eventType: "Begin",
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: "c",
        message: "",
        process: "Example (42)"
      )
    ]
    let merged = try InstrumentsImport.merge(
      into: trace,
      signposts: signposts,
      tables: [table],
      anchor: "transition.open",
      source: "x"
    )
    #expect(merged.events.filter { $0.name == "instruments.hitches" }.count == 1)
    #expect(
      merged.events.first { $0.name == InstrumentsImport.marker }?.input["rowsOutsideTrace"] == "1"
    )
    #expect((merged.events.map(\.time).max() ?? 0) <= (trace.frames.last?.time ?? 0) + 1e-9)
  }
}

@Suite struct FinalFrameTests {
  @Test func failsWhenAnExpectedFrameIsNotOnScreen() {
    var builder = TraceBuilder()
    builder.addFrames(count: 5) { _ in [ElementObservation(id: "title", status: .detached)] }
    let check = Check(
      "frame",
      .finalState(
        FinalState(
          at: .traceEnd,
          elements: [
            ElementExpectation(id: "title", frame: Rect(x: 400, y: 38, width: 90, height: 21))
          ]
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .fail)
  }
}

@Suite struct InstrumentsAnchorTests {
  @Test func alignsOnTheAnchorFromTheRequestedProcess() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    let url = try #require(
      Bundle.module.url(forResource: "hitches", withExtension: "xml", subdirectory: "Fixtures")
    )
    let table = try XCTraceTable.parse(Data(contentsOf: url))
    func begin(_ time: UInt64, _ process: String) -> XCTraceSignpost {
      XCTraceSignpost(
        time: time,
        eventType: "Begin",
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: "c",
        message: "",
        process: process
      )
    }
    // Another process emits the same anchor earlier; only Example's anchor at 1.0 s counts.
    let merged = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: [begin(200_000_000, "Extension (7)"), begin(1_000_000_000, "Example (42)")],
      tables: [table],
      anchor: "transition.open",
      process: "Example",
      source: "x"
    )
    let hitch = merged.events.first { $0.name == "instruments.hitches" }
    #expect(abs((hitch?.time ?? 0) - 0.7) < 1e-9)
  }
}

@Suite struct InstrumentsReimportTests {
  @Test func replacesAnEarlierImportOfTheSameRecording() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    let url = try #require(
      Bundle.module.url(forResource: "hitches", withExtension: "xml", subdirectory: "Fixtures")
    )
    let table = try XCTraceTable.parse(Data(contentsOf: url))
    let signposts = [
      XCTraceSignpost(
        time: 1_000_000_000,
        eventType: "Begin",
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: "c",
        message: "",
        process: "Example (42)"
      )
    ]
    let once = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: signposts,
      tables: [table],
      anchor: "transition.open",
      source: "run.trace"
    )
    let twice = try InstrumentsImport.merge(
      into: once,
      signposts: signposts,
      tables: [table],
      anchor: "transition.open",
      source: "run.trace"
    )
    #expect(twice.events.filter { $0.name == "instruments.hitches" }.count == 1)
    #expect(twice.events.filter { $0.name == InstrumentsImport.marker }.count == 1)
    #expect(twice.artifacts.filter { $0.kind == "instruments" }.count == 1)
  }
}

@Suite struct InstrumentsLegacyImportTests {
  @Test func refusesToGuessWhichSourcelessRowsBelongToARecording() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    // Two imports that predate the source field, with rows that carry no source.
    builder.event("instruments.imported", .instant, at: 0.5, input: ["source": "a.trace"])
    builder.event("instruments.imported", .instant, at: 0.5, input: ["source": "b.trace"])
    builder.event(
      "instruments.hitches",
      .measure,
      at: 0.6,
      input: ["schema": "hitches"],
      duration: 0.01
    )
    let signposts = [
      XCTraceSignpost(
        time: 1_000_000_000,
        eventType: "Begin",
        identifier: "1",
        name: "transition.open",
        subsystem: "s",
        category: "c",
        message: "",
        process: "Example (42)"
      )
    ]
    #expect(
      throws: InstrumentsImportError.ambiguousEarlierImports(sources: ["a.trace", "b.trace"])
    ) {
      try InstrumentsImport.merge(
        into: builder.build(),
        signposts: signposts,
        tables: [],
        anchor: "transition.open",
        source: "a.trace"
      )
    }
  }
}

@Suite struct InstrumentsImportMarkerTests {
  private let signposts = [
    XCTraceSignpost(
      time: 1_000_000_000,
      eventType: "Begin",
      identifier: "1",
      name: "transition.open",
      subsystem: "s",
      category: "c",
      message: "",
      process: "Example (42)"
    )
  ]

  private func trace() -> TraceBuilder {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    return builder
  }

  @Test func keepsTheMarkerOutOfInstrumentsWildcards() throws {
    let empty = try XCTraceTable.parse(
      Data(
        #"<trace-query-result><node><schema name="hitches"><col><mnemonic>start</mnemonic></col></schema></node></trace-query-result>"#
          .utf8
      )
    )
    let merged = try InstrumentsImport.merge(
      into: trace().build(),
      signposts: signposts,
      tables: [empty],
      anchor: "transition.open",
      source: "run.trace"
    )
    #expect(merged.events.contains { $0.name == InstrumentsImport.marker })
    #expect(!merged.events.contains { $0.name.hasPrefix("instruments.") })
    let budget = Check(
      "imported-rows",
      .eventBudget(
        EventBudget(name: "instruments.*", window: .wholeTrace, minimumCount: 1)
      )
    )
    #expect(Evaluator.evaluate(budget, on: merged).status != .pass)
  }

  @Test func replacesALegacyMarkerFromTheSameRecording() throws {
    var builder = trace()
    builder.event("instruments.imported", .instant, at: 0.5, input: ["source": "run.trace"])
    let empty = try XCTraceTable.parse(
      Data(
        #"<trace-query-result><node><schema name="hitches"><col><mnemonic>start</mnemonic></col></schema></node></trace-query-result>"#
          .utf8
      )
    )
    let merged = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: signposts,
      tables: [empty],
      anchor: "transition.open",
      source: "run.trace"
    )
    #expect(!merged.events.contains { $0.name == "instruments.imported" })
    #expect(merged.events.filter { $0.name == InstrumentsImport.marker }.count == 1)
  }
}

@Suite struct InstrumentsClippingTests {
  @Test func clipsImportedWorkAtTheScenarioEnd() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    let trace = builder.build()
    let end = try #require(trace.frames.last?.time)
    // A one-second hang that starts 1 ms before the trace ends (anchor at 1.0 s maps to 0.5 s).
    let start = UInt64(((end - 0.001) + 0.5) * 1_000_000_000)
    let xml = """
      <trace-query-result><node><schema name="potential-hangs"><col><mnemonic>start</mnemonic></col>\
      <col><mnemonic>duration</mnemonic></col></schema>\
      <row><start-time fmt="s">\(start)</start-time><duration fmt="1 s">1000000000</duration></row>\
      </node></trace-query-result>
      """
    let table = try XCTraceTable.parse(Data(xml.utf8))
    let merged = try InstrumentsImport.merge(
      into: trace,
      signposts: [
        XCTraceSignpost(
          time: 1_000_000_000,
          eventType: "Begin",
          identifier: "1",
          name: "transition.open",
          subsystem: "s",
          category: "c",
          message: "",
          process: "Example (42)"
        )
      ],
      tables: [table],
      anchor: "transition.open",
      source: "x"
    )
    let hang = try #require(merged.events.first { $0.name == "instruments.potential-hangs" })
    #expect(abs((hang.duration ?? 0) - 0.001) < 1e-6)
    #expect(hang.input["recordedDuration"] == "1.0")
    let budget = Check(
      "hangs",
      .eventBudget(
        EventBudget(
          name: "instruments.potential-hangs",
          window: .wholeTrace,
          maximumTotalDuration: 0.01
        )
      )
    )
    #expect(Evaluator.evaluate(budget, on: merged).status == .pass)
  }
}

@Suite struct InstrumentsBoundaryReviewTests {
  private let signposts = [
    XCTraceSignpost(
      time: 1_000_000_000,
      eventType: "Begin",
      identifier: "1",
      name: "transition.open",
      subsystem: "s",
      category: "c",
      message: "",
      process: "Example (42)"
    )
  ]

  private func table(startingAt start: Double) throws -> XCTraceTable {
    let nanoseconds = UInt64(start * 1_000_000_000)
    let xml = """
      <trace-query-result><node><schema name="hitches"><col><mnemonic>start</mnemonic></col>\
      <col><mnemonic>duration</mnemonic></col></schema>\
      <row><start-time fmt="s">\(nanoseconds)</start-time><duration fmt="1 ms">1000000</duration></row>\
      </node></trace-query-result>
      """
    return try XCTraceTable.parse(Data(xml.utf8))
  }

  @Test func refusesCleanupWhenALegacyMarkerHasNoSource() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    builder.event("instruments.imported", .instant, at: 0.5, input: ["source": "a.trace"])
    builder.event("instruments.imported", .instant, at: 0.5)
    builder.event("instruments.hitches", .measure, at: 0.6, input: [:], duration: 0.01)
    #expect(throws: InstrumentsImportError.self) {
      try InstrumentsImport.merge(
        into: builder.build(),
        signposts: signposts,
        tables: [],
        anchor: "transition.open",
        source: "a.trace"
      )
    }
  }

  @Test func keepsRowsInsideATrailingMeasurement() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    let last = try #require(builder.build().frames.last?.time)
    // A measurement that runs 0.5 s past the last frame keeps the recording going.
    builder.event("work", .measure, at: last, duration: 0.5)
    // The row maps to 0.2 s after the last frame (anchor at 1.0 s maps to 0.5 s).
    let merged = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: signposts,
      tables: [try table(startingAt: last + 0.2 + 0.5)],
      anchor: "transition.open",
      source: "x"
    )
    #expect(merged.events.contains { $0.name == "instruments.hitches" })
  }
}

@Suite struct TwentySixthReviewTests {
  @Test func leavesACountUnknownWhenEarlierWorkHasNoDuration() {
    var builder = TraceBuilder()
    builder.addFrames(count: 60) { _ in [] }
    builder.event("instruments.hitches", .measure, at: 0.1)
    let check = Check(
      "count",
      .eventBudget(
        EventBudget(
          name: "instruments.hitches",
          window: TimeWindow(from: TimeAnchor(reference: .traceStart, offset: 0.3), to: .traceEnd),
          maximumCount: 0
        )
      )
    )
    #expect(Evaluator.evaluate(check, on: builder.build()).status == .inconclusive)
  }
}

@Suite struct InstrumentsLegacyScopeTests {
  @Test func importsANewRecordingBesideALegacyImport() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    builder.event("instruments.imported", .instant, at: 0.5)
    builder.event("instruments.hitches", .measure, at: 0.6, input: [:], duration: 0.01)
    let merged = try InstrumentsImport.merge(
      into: builder.build(),
      signposts: [
        XCTraceSignpost(
          time: 1_000_000_000,
          eventType: "Begin",
          identifier: "1",
          name: "transition.open",
          subsystem: "s",
          category: "c",
          message: "",
          process: "Example (42)"
        )
      ],
      tables: [],
      anchor: "transition.open",
      source: "new.trace"
    )
    // The legacy marker and its row stay; the new import adds its own marker.
    #expect(merged.events.contains { $0.name == "instruments.imported" })
    #expect(merged.events.contains { $0.name == "instruments.hitches" })
    #expect(merged.events.contains { $0.name == InstrumentsImport.marker })
  }
}

@Suite struct InstrumentsStartClippingTests {
  private let signposts = [
    XCTraceSignpost(
      time: 1_000_000_000,
      eventType: "Begin",
      identifier: "1",
      name: "transition.open",
      subsystem: "s",
      category: "c",
      message: "",
      process: "Example (42)"
    )
  ]

  /// The anchor at 1.0 s in Instruments maps to 0.5 s, so trace time 0 is 0.5 s there.
  private func merge(start: Double, duration: Double?) throws -> AnimationTrace {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    let durationColumn = duration.map {
      "<duration fmt=\"d\">\(UInt64($0 * 1_000_000_000))</duration>"
    }
    let xml = """
      <trace-query-result><node><schema name="potential-hangs"><col><mnemonic>start</mnemonic></col>\
      <col><mnemonic>duration</mnemonic></col></schema>\
      <row><start-time fmt="s">\(UInt64((start + 0.5) * 1_000_000_000))</start-time>\
      \(durationColumn ?? "<sentinel/>")</row></node></trace-query-result>
      """
    return try InstrumentsImport.merge(
      into: builder.build(),
      signposts: signposts,
      tables: [try XCTraceTable.parse(Data(xml.utf8))],
      anchor: "transition.open",
      source: "x"
    )
  }

  @Test func clipsWorkThatOverlapsTheTraceStart() throws {
    let merged = try merge(start: -0.1, duration: 0.2)
    let hang = try #require(merged.events.first { $0.name == "instruments.potential-hangs" })
    #expect(hang.time == 0)
    #expect(abs((hang.duration ?? 0) - 0.1) < 1e-6)
    #expect(hang.input["recordedStart"] != nil)
  }

  @Test func dropsWorkThatEndsBeforeTheTrace() throws {
    let merged = try merge(start: -0.3, duration: 0.2)
    #expect(!merged.events.contains { $0.name == "instruments.potential-hangs" })
  }

  @Test func leavesEarlierWorkWithoutADurationUnjudged() throws {
    let merged = try merge(start: -0.1, duration: nil)
    let check = Check(
      "hangs",
      .eventBudget(
        EventBudget(name: "instruments.potential-hangs", window: .wholeTrace, maximumCount: 0)
      )
    )
    #expect(Evaluator.evaluate(check, on: merged).status == .inconclusive)
  }
}

@Suite struct InstrumentsGapBoundaryTests {
  @Test func keepsRowsInsideARecordedGapTail() throws {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    var trace = builder.build()
    let last = try #require(trace.frames.last?.time)
    trace.gaps.append(ObservationGap(start: last, end: last + 0.5, reason: "gap"))
    let start = UInt64((last + 0.2 + 0.5) * 1_000_000_000)
    let xml = """
      <trace-query-result><node><schema name="hitches"><col><mnemonic>start</mnemonic></col>\
      <col><mnemonic>duration</mnemonic></col></schema>\
      <row><start-time fmt="s">\(start)</start-time><duration fmt="d">1000000</duration></row>\
      </node></trace-query-result>
      """
    let merged = try InstrumentsImport.merge(
      into: trace,
      signposts: [
        XCTraceSignpost(
          time: 1_000_000_000,
          eventType: "Begin",
          identifier: "1",
          name: "transition.open",
          subsystem: "s",
          category: "c",
          message: "",
          process: "Example (42)"
        )
      ],
      tables: [try XCTraceTable.parse(Data(xml.utf8))],
      anchor: "transition.open",
      source: "x"
    )
    #expect(merged.events.contains { $0.name == "instruments.hitches" })
  }
}

@Suite struct InstrumentsAnchorCountTests {
  private func signpost(at seconds: Double) -> XCTraceSignpost {
    XCTraceSignpost(
      time: UInt64(seconds * 1_000_000_000),
      eventType: "Begin",
      identifier: "1",
      name: "transition.open",
      subsystem: "s",
      category: "c",
      message: "",
      process: "Example (42)"
    )
  }

  private func trace() -> AnimationTrace {
    var builder = TraceBuilder()
    builder.event("transition.open", .begin, at: 0.5)
    builder.addFrames(count: 60) { _ in [] }
    return builder.build()
  }

  @Test func refusesToPairAnchorsWhenTheCountsDiffer() {
    // Instruments also saw an open before the probe attached.
    #expect(
      throws: InstrumentsImportError.ambiguousAnchor(
        anchor: "transition.open",
        trace: 1,
        recording: 2
      )
    ) {
      try InstrumentsImport.merge(
        into: trace(),
        signposts: [signpost(at: 0.2), signpost(at: 1.0)],
        tables: [],
        anchor: "transition.open",
        source: "x"
      )
    }
  }

  @Test func alignsOnAnExplicitRecordingOccurrence() throws {
    let merged = try InstrumentsImport.merge(
      into: trace(),
      signposts: [signpost(at: 0.2), signpost(at: 1.0)],
      tables: [],
      anchor: "transition.open",
      recordingOccurrence: 1,
      source: "x"
    )
    let marker = try #require(merged.events.first { $0.name == InstrumentsImport.marker })
    #expect(marker.input["offset"] == "\(0.5 - 1.0)")
  }
}

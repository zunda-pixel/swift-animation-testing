import AnimationTesting
import Foundation
import Testing

@Suite struct InstrumentsImportTests {
    private func table() throws -> XCTraceTable {
        let url = try #require(Bundle.module.url(forResource: "hitches", withExtension: "xml", subdirectory: "Fixtures"))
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
        let signposts = [XCTraceSignpost(
            time: 1_000_000_000, eventType: "Begin", identifier: "2", name: "transition.open",
            subsystem: "com.example.app", category: "AnimationTesting", message: "", process: "Example (42)"
        )]
        let merged = try InstrumentsImport.merge(
            into: builder.build(), signposts: signposts, tables: [table()], anchor: "transition.open", process: "Example", source: "run.trace"
        )
        let hitches = merged.events.filter { $0.name == "instruments.hitches" }
        #expect(hitches.count == 1)
        // 1.2 s in Instruments is 0.2 s after the anchor, so 0.7 s in the trace.
        #expect(abs((hitches.first?.time ?? 0) - 0.7) < 1e-9)
        let budget = Check("hitches", .eventBudget(EventBudget(
            name: "instruments.hitches",
            window: TimeWindow(from: .event("transition.open", .begin), to: .event("transition.open", .end)),
            maximumTotalDuration: 0
        )))
        #expect(Evaluator.evaluate(budget, on: merged).status == .fail)
    }

    @Test func refusesToGuessWithoutAnAnchor() throws {
        #expect(throws: InstrumentsImportError.self) {
            try InstrumentsImport.merge(into: TraceBuilder().build(), signposts: [], tables: [], anchor: "transition.open", source: "x")
        }
    }
}

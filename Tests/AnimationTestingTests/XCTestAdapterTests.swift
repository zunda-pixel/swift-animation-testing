import AnimationTesting
import AnimationTestingXCTest
import XCTest

final class XCTestAdapterTests: XCTestCase {
    private func report(maximum: Double) -> Report {
        var builder = TraceBuilder()
        builder.event("transition.open", .begin, at: 0.1)
        builder.event("transition.open", .end, at: 0.4)
        let check = Check("duration", .intervalDuration(IntervalDuration(name: "transition.open", maximum: maximum)))
        return Evaluator.evaluate(CheckSuite(id: "s", checks: [check]), on: builder.build())
    }

    @MainActor func testPassingReportRecordsNoFailure() {
        AnimationXCTest.assertPasses(report(maximum: 1))
    }

    @MainActor func testFailingReportFailsTheTest() {
        XCTExpectFailure("The duration check fails") {
            AnimationXCTest.assertPasses(report(maximum: 0.1))
        }
    }

    @MainActor func testInconclusiveReportFailsTheTest() {
        var builder = TraceBuilder()
        builder.completion = Completion(status: .timedOut)
        let check = Check("duration", .intervalDuration(IntervalDuration(name: "transition.open", maximum: 1)))
        let report = Evaluator.evaluate(CheckSuite(id: "s", checks: [check]), on: builder.build())
        XCTAssertEqual(report.status, .inconclusive)
        XCTExpectFailure("An inconclusive required check must not pass") {
            AnimationXCTest.assertPasses(report)
        }
    }

    @MainActor func testSignpostMetricUsesInstrumentationNames() {
        let metric = AnimationXCTest.signpostMetric(
            (subsystem: "com.example", category: "AnimationTesting"),
            interval: "transition.open"
        )
        XCTAssertNotNil(metric)
    }
}

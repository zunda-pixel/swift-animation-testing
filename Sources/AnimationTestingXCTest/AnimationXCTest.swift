public import AnimationTesting
public import XCTest

/// Connects Animation Testing reports and instrumentation to XCTest.
@MainActor
public enum AnimationXCTest {
    /// Fails the current test for every required check that did not pass.
    /// Inconclusive and unsupported required checks fail too, so CI never treats
    /// missing evidence as success.
    public static func assertPasses(
        _ report: Report,
        attachTo activityName: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        attach(report, name: activityName ?? "Animation Testing: \(report.suiteID)")
        for result in report.results where result.required && result.status != .pass {
            let first =
                result.findings.first.map { finding in
                    " First at t=\(finding.time) s\(finding.elementID.map { " on \($0)" } ?? ""): expected \(finding.expected), actual \(finding.actual)."
                } ?? ""
            XCTFail("\(result.id) \(result.status.rawValue): \(result.summary)\(first)", file: file, line: line)
        }
    }

    /// Evaluates a saved trace with a suite and asserts the result.
    public static func assertTrace(
        at url: URL,
        satisfies suite: CheckSuite,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let trace = try AnimationTrace.read(from: url)
        let report = Evaluator.evaluate(suite, on: trace, evidence: [Artifact(kind: "trace", path: url.path)])
        assertPasses(report, file: file, line: line)
    }

    public static func attach(_ report: Report, name: String) {
        XCTContext.runActivity(named: name) { activity in
            let text = XCTAttachment(string: report.renderText())
            text.name = "report.txt"
            text.lifetime = report.status == .pass ? .deleteOnSuccess : .keepAlways
            activity.add(text)
            if let data = try? report.encoded() {
                let json = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                json.name = "report.json"
                json.lifetime = text.lifetime
                activity.add(json)
            }
        }
    }

    /// Duration metric for an instrumentation interval. Animation intervals,
    /// begun with `animation: true`, also report hitch counts and hitch time on
    /// physical devices.
    public static func signpostMetric(
        _ instrumentation: (subsystem: String, category: String),
        interval name: String
    ) -> XCTOSSignpostMetric {
        XCTOSSignpostMetric(subsystem: instrumentation.subsystem, category: instrumentation.category, name: name)
    }
}

#if os(iOS)
    extension AnimationXCTest {
        /// Metrics for a UI-test performance run of one animation interval:
        /// interval duration and hitches from the signpost, plus whole-app hitches.
        /// Hitch metrics need a physical device; Instruments rejects them on the Simulator.
        public static func performanceMetrics(
            for application: XCUIApplication,
            subsystem: String,
            category: String,
            interval name: String
        ) -> [any XCTMetric] {
            [
                XCTOSSignpostMetric(subsystem: subsystem, category: category, name: name),
                XCTHitchMetric(application: application),
                XCTClockMetric(),
            ]
        }
    }
#endif

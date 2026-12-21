public import AnimationTesting
public import Foundation
public import Testing

/// Swift Testing issues and attachments for Animation Testing reports.
public enum AnimationSwiftTesting {
  /// Records an error for each required check that did not pass, including missing evidence.
  public static func expectPasses(
    _ report: Report,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    attach(report, sourceLocation: sourceLocation)
    for result in report.results where result.required && result.status != .pass {
      let first =
        result.findings.first.map {
          " First at t=\($0.time) s: expected \($0.expected), actual \($0.actual)."
        } ?? ""
      Issue.record(
        "\(result.id) \(result.status.rawValue): \(result.summary)\(first)",
        severity: .error,
        sourceLocation: sourceLocation
      )
    }
  }

  public static func expectTrace(
    at url: URL,
    satisfies suite: CheckSuite,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    let trace = try AnimationTrace.read(from: url)
    let report = Evaluator.evaluate(
      suite,
      on: trace,
      evidence: [Artifact(kind: "trace", path: url.path)]
    )
    expectPasses(report, sourceLocation: sourceLocation)
  }

  /// Attaches both human-readable and machine-readable reports to the current test.
  public static func attach(_ report: Report, sourceLocation: SourceLocation = #_sourceLocation) {
    Attachment.record(report.renderText(), named: "report.txt", sourceLocation: sourceLocation)
    do {
      Attachment.record(try report.encoded(), named: "report.json", sourceLocation: sourceLocation)
    } catch {
      Issue.record(
        error,
        "Could not encode the Animation Testing report",
        sourceLocation: sourceLocation
      )
    }
  }
}

import AnimationTesting
import AnimationTestingSwiftTesting
import AnimationTestingUIAutomation
import Foundation
import Serialization
import SerializationJSON
import Testing

@Suite struct SwiftTestingAdapterTests {
  private func report(_ results: [CheckResult]) -> Report {
    Report(suiteID: "adapter", trace: TraceBuilder().build(), results: results, evidence: [])
  }

  @Test func passingAndOptionalChecksRecordNoIssue() {
    AnimationSwiftTesting.expectPasses(
      report([
        CheckResult(
          id: "pass",
          type: "finalState",
          required: true,
          status: .pass,
          summary: "Ready"
        ),
        CheckResult(
          id: "optional",
          type: "visibility",
          required: false,
          status: .fail,
          summary: "Optional"
        ),
      ])
    )
  }

  @Test(arguments: [CheckStatus.fail, .inconclusive, .unsupported])
  func requiredNonpassingCheckRecordsAnIssue(_ status: CheckStatus) {
    let location = SourceLocation(
      fileID: "Example/Scenario.swift",
      filePath: "/Example/Scenario.swift",
      line: 42,
      column: 3
    )
    withKnownIssue {
      AnimationSwiftTesting.expectPasses(
        report([
          CheckResult(
            id: "gap",
            type: "visibility",
            required: true,
            status: status,
            summary: "Expected evidence"
          )
        ]),
        sourceLocation: location
      )
    } matching: { issue in
      issue.sourceLocation == location && issue.description.contains("gap")
        && issue.description.contains(status.rawValue)
    }
  }

  @Test func recordsEveryRequiredFailure() async {
    await confirmation(expectedCount: 2) { recorded in
      withKnownIssue {
        AnimationSwiftTesting.expectPasses(
          report([
            CheckResult(
              id: "first",
              type: "visibility",
              required: true,
              status: .fail,
              summary: "First"
            ),
            CheckResult(
              id: "second",
              type: "visibility",
              required: true,
              status: .inconclusive,
              summary: "Second"
            ),
          ])
        )
      } matching: { issue in
        guard issue.description.contains("first") || issue.description.contains("second") else {
          return false
        }
        recorded()
        return true
      }
    }
  }

  @Test func encodingFailureIsAnIssue() {
    var bad = report([])
    bad.results = [
      CheckResult(
        id: "bad-time",
        type: "visibility",
        required: false,
        status: .pass,
        summary: "Invalid input",
        windowStart: .nan
      )
    ]
    withKnownIssue {
      AnimationSwiftTesting.attach(bad)
    } matching: {
      $0.error is SerializationError
    }
  }

  @Test func readsAndEvaluatesASavedTrace() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("trace.json")
    var builder = TraceBuilder()
    builder.event("open", .begin, at: 0)
    builder.event("open", .end, at: 0.3)
    try builder.build().write(to: path)
    try AnimationSwiftTesting.expectTrace(
      at: path,
      satisfies: CheckSuite(
        id: "saved",
        checks: [
          Check("duration", .intervalDuration(IntervalDuration(name: "open", maximum: 1)))
        ]
      )
    )
  }

  @Test(arguments: [CGFloat.nan, .infinity, -.infinity, -0.1, .pi + 0.1])
  func rejectsInvalidHingeAngles(_ radians: CGFloat) {
    #expect(throws: HingeError.invalidAngle) { try HingeAngle(radians: radians) }
  }

  @Test func hingeAnglesUseRadians() throws {
    #expect(try HingeAngle(radians: 0) == .closed)
    #expect(try HingeAngle(radians: .pi / 2) == .halfOpen)
    #expect(try HingeAngle(radians: .pi) == .open)
  }
}

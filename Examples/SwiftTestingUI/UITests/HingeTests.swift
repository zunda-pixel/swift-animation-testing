import AnimationTesting
import AnimationTestingSwiftTesting
import AnimationTestingUIAutomation
import Foundation
import Testing
import XCUIAutomation

@Suite(.serialized) @MainActor
struct HingeTests {
  @Test(arguments: [HingeAngle.closed, .halfOpen, .open])
  func capturesAProbeTraceAtEachAngle(_ angle: HingeAngle) async throws {
    let hinge = try #require(XCUIDevice.shared.hinge)
    let original = hinge.angle
    let app = XCUIApplication()
    app.launch()
    defer { app.terminate() }
    try await AnimationHinge.withAngle(angle) {
      #expect(abs(hinge.angle - angle.radians) < 0.001)
      let panel = app.otherElements["panel"]
      try #require(panel.waitForExistence(timeout: 5))
      try #require(panel.isHittable)
      app.buttons["Start capture"].tap()
      try await Task.sleep(for: .milliseconds(300))
      app.buttons["Finish capture"].tap()
      let output = app.staticTexts["trace-output"]
      try #require(output.wait(for: \.label, toEqual: "Trace ready", timeout: 5))
      let encoded = try #require(output.value as? String)
      let data = try #require(Data(base64Encoded: encoded))
      let trace = try AnimationTrace.decode(data)
      #expect(trace.frames.count >= 2)
      let suite = CheckSuite(
        id: "hinge",
        checks: [
          Check(
            "panel-visible",
            .finalState(
              FinalState(
                at: .traceEnd,
                elements: [ElementExpectation(id: "panel", visible: true)],
                stableFor: 0.1
              )
            )
          )
        ]
      )
      AnimationSwiftTesting.expectPasses(Evaluator.evaluate(suite, on: trace))
      Attachment.record(app.screenshot().pngRepresentation, named: "hinge.png")
      Attachment.record(data, named: "trace.json")
    }
    #expect(abs(hinge.angle - original) < 0.001)
  }

  @Test func restoresAngleWhenTheBodyThrows() async throws {
    enum Expected: Error { case failure }
    let hinge = try #require(XCUIDevice.shared.hinge)
    let original = hinge.angle
    let angle: HingeAngle = abs(original - HingeAngle.halfOpen.radians) < 0.001 ? .open : .halfOpen
    do {
      try await AnimationHinge.withAngle(angle) {
        #expect(abs(hinge.angle - original) > 0.1)
        throw Expected.failure
      }
      Issue.record("The body should throw", severity: .error)
    } catch Expected.failure {}
    #expect(abs(hinge.angle - original) < 0.001)
  }

  @Test func restoresAngleAfterCancellation() async throws {
    let hinge = try #require(XCUIDevice.shared.hinge)
    let original = hinge.angle
    let angle: HingeAngle = abs(original - HingeAngle.halfOpen.radians) < 0.001 ? .open : .halfOpen
    var entered = false
    let task = Task { @MainActor in
      try await AnimationHinge.withAngle(angle) {
        #expect(abs(hinge.angle - original) > 0.1)
        entered = true
        try await Task.sleep(for: .seconds(10))
      }
    }
    defer { task.cancel() }
    let clock = ContinuousClock()
    let start = clock.now
    while !entered, start.duration(to: clock.now) < .seconds(6) {
      try await Task.sleep(for: .milliseconds(20))
    }
    task.cancel()
    do {
      try await task.value
      Issue.record("The body should be cancelled", severity: .error)
    } catch is CancellationError {}
    #expect(entered)
    #expect(abs(hinge.angle - original) < 0.001)
  }

}

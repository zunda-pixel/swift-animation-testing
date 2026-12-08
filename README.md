# Animation Testing

Animation Testing checks iOS animations for display correctness, unnecessary work and
performance regressions. A probe in the app records element geometry and app-owned work
into a serializable trace. Checks run against saved traces, so the same trace always gives
the same result without running the app again.

- Module: `AnimationTesting` (iOS probe, instrumentation and checks; checks also build on macOS)
- `AnimationTestingXCTest`: XCTest assertions, attachments and performance metrics
- `AnimationTestingSwiftTesting`: Swift Testing issues and report attachments
- `AnimationTestingUIAutomation`: scoped Duo hinge scenarios for UI test runners
- `animation-testing`: macOS command for evaluating traces, aligning recordings and reading Instruments exports

## Requirements

| | Minimum |
| --- | --- |
| iOS | 27.3 |
| macOS (host tool, tests) | 27.3 |
| Xcode | 27.3 (Swift 6.4, `swift-tools-version: 6.4`) |

SwiftPM cannot enforce an Xcode version. Run `scripts/check-toolchain.sh` in CI to fail on an
older macOS or Xcode. The host tool reads recordings with the AVFoundation reader API introduced
in macOS 26 and uses `xcrun xctrace` from the selected Xcode.

The library depends on [swift-algorithms](https://github.com/apple/swift-algorithms),
[swift-async-algorithms](https://github.com/apple/swift-async-algorithms) and
[swift-collections](https://github.com/apple/swift-collections). The host tool also uses
[swift-argument-parser](https://github.com/apple/swift-argument-parser),
[swift-subprocess](https://github.com/swiftlang/swift-subprocess),
[swift-retry](https://github.com/fumoboy007/swift-retry) to retry `xctrace export`, and
[swift-async-operations](https://github.com/mtj0928/swift-async-operations) to export Instruments
tables in parallel.

## Structure

| Responsibility | Types |
| --- | --- |
| Scenario: operations, initial state, end condition | `ScenarioRunner`, `ScenarioRecord` |
| Probe: element geometry and work events | `AnimationProbe`, `AnimationInstrumentation`, `PropertyAnimatorHub`, `PropertyAnimatorDriver` |
| Trace: versioned, serializable time series | `AnimationTrace` (JSON, `formatVersion` 1) |
| Assertions | `CheckSuite`, `Check`, `Evaluator` |
| Report | `Report` (JSON and text, CI exit codes) |
| Adapters | `AnimationXCTest`, `XCTraceSignposts`, `animation-testing sync` (AVFoundation) |

## Usage

### Instrument app-owned work

```swift
import AnimationTesting

enum AppInstrumentation {
    @MainActor static let shared = AnimationInstrumentation(subsystem: "com.example.app")
    @MainActor static let animators = PropertyAnimatorHub(instrumentation: shared)
}

// An animation interval; XCTOSSignpostMetric reports its hitches on device.
let interval = AppInstrumentation.shared.begin("transition.open", animation: true)
// … end it in the completion handler:
AppInstrumentation.shared.end(interval)

// Work whose inputs identify repeats.
let size = AppInstrumentation.shared.measure("message.size", input: ["message": id, "width": "\(width)"]) {
    cell.systemLayoutSizeFitting(target)
}
```

Signposts are always emitted. Inputs are built only while a probe records.

### Verify the production property animator

Start the production animator through the hub instead of calling `startAnimation()`:

```swift
let animator = UIViewPropertyAnimator(duration: 0.3, curve: .easeInOut) { /* production changes */ }
animator.addCompletion { _ in /* production completion */ }
AppInstrumentation.animators.start(animator, name: "transition.open")
```

If production code starts the animator itself, for example with
`UIViewPropertyAnimator.runningPropertyAnimator(withDuration:delay:options:animations:completion:)`,
register it with `adopt(_:name:)` right after creating it. A claiming driver takes it over in the
same run-loop turn, before the first frame renders.

```swift
let animator = UIViewPropertyAnimator.runningPropertyAnimator(
    withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]
) { /* production changes */ }
AppInstrumentation.animators.adopt(animator, name: "transition.open")
```

Switching an existing `UIView.animate` call to an animator can change layout behavior. In
SidebarChatApp, `UIViewPropertyAnimator(duration:curve:animations:)` plus `startAnimation()`
caused an extra layout pass at an intermediate width: 140 message measurements, 84 of them
repeats, against 28 with `UIView.animate`. `runningPropertyAnimator` with the same options
matched the original. Compare traces before and after such a change.

With no driver attached the hub starts or leaves the animator unchanged. A scenario claims it to
choose a verification method:

```swift
let driver = PropertyAnimatorDriver(
    name: "transition.open",
    mode: .scrub(fractions: [0, 0.25, 0.5, 0.75, 1], hold: 0.3, scrubsLinearly: true),
    // or .play, or .reverse(after: 0.12, resumeAfter: 0.08)
    instrumentation: AppInstrumentation.shared, probe: probe
)
AppInstrumentation.animators.claim("transition.open", by: driver)
```

The driver records `animator.state` transitions (state, running, reversed), `animator.completion`
with its position, and for each scrub step three samples: immediately after setting
`fractionComplete`, after `CATransaction.flush()`, and after the next commit. `scrubProgress`
compares the samples with linear progress when `scrubsLinearly` is true and with the timing curve
otherwise. `eventSequence` checks the state transitions and completion position.

Verified on the iOS 27.3 simulator: the after-flush and next-commit samples match the expected
progress exactly for both `scrubsLinearly` values; the immediate sample still shows the previous
step. While completion handlers run, `state` reports raw value 5, outside the public cases, with
`isRunning` true; the driver records it as `unknown(5)`.

### Run a scenario and evaluate

```swift
let probe = AnimationProbe(
    scenario: ScenarioRecord(id: "open-conversation", driver: "in-process"),
    configuration: .init(samplesGeometry: true, buildConfiguration: "Debug")
)
probe.track("divider") { split.dividerView }
probe.trackGroup("message.") { messages.visibleBubbles() }
probe.trackState { ["selected": selectedTitle ?? "none"] }

let runner = ScenarioRunner(
    probe: probe, instrumentation: AppInstrumentation.shared,
    steps: [.init("select", at: 0) { list.select(row: 0) }],
    end: .quietAfter(event: "transition.open", kind: .end, quiet: 1, timeout: 5),
    output: FileManager.default.temporaryDirectory.appending(path: "AnimationTesting/open.json")
)
runner.run(in: window) { _ in }
```

```swift
let suite = CheckSuite(id: "open", checks: [
    Check("messages-no-vertical-jump", .continuity(Continuity(
        elements: "message.*", edge: .minY, maximumSpeed: 60, allowance: 1,
        window: TimeWindow(from: .event("transition.open", .begin), to: .event("transition.open", .end))
    ))),
    Check("sizing-no-repeats", .eventBudget(EventBudget(
        name: "message.size", window: .wholeTrace, maximumDuplicates: 0, minimumCount: 1
    ))),
])
```

On the host:

```sh
swift build
.build/debug/animation-testing sync --trace trace.json --video recording.mp4
.build/debug/animation-testing evaluate --trace trace.json --suite suite.json --report-dir report
.build/debug/animation-testing signposts --xctrace run.trace --subsystem com.example.app
.build/debug/animation-testing import-instruments --trace trace.json --xctrace run.trace \
    --anchor transition.open --subsystem com.example.app --process MyApp
```

`import-instruments` exports the `hitches` and `potential-hangs` tables (or any `--schema`) from
an Animation Hitches recording and adds each row as an `instruments.<schema>` event, aligned on a
signpost interval that both the app trace and the recording contain. Checks then judge them like
app events, for example an `eventBudget` on `instruments.potential-hangs` inside the transition.

Exit codes: 0 pass, 1 fail, 2 inconclusive or unsupported, 64 usage error, 65 data error.

In XCTest, `AnimationXCTest.assertPasses(report)` fails for every required check that is not
`pass`, including inconclusive and unsupported ones, and attaches the report.

### Use Swift Testing

Add the `AnimationTestingSwiftTesting` product to a Swift Testing test target:

```swift
import AnimationTesting
import AnimationTestingSwiftTesting
import Testing

@Test func openingStaysAligned() throws {
    let trace = try AnimationTrace.read(from: traceURL)
    let report = Evaluator.evaluate(suite, on: trace)
    AnimationSwiftTesting.expectPasses(report)
    // Or: try AnimationSwiftTesting.expectTrace(at: traceURL, satisfies: suite)
}
```

`expectPasses` records an error at the caller's source location for each required
check that does not pass. Inconclusive and unsupported required checks fail too.
Optional checks keep their existing semantics. Both text and JSON reports are attached;
a JSON encoding failure is also recorded as an error. With `swift test`, create an
attachment directory first and pass `--attachments-path <directory>` to keep the files.
Xcode saves attachments in the test result bundle.

### Run parameterized hinge scenarios

Add `AnimationTestingUIAutomation` to a UI test target. Use it with Swift Testing or
XCTest; the core probe does not link UI automation frameworks.

```swift
import AnimationTestingUIAutomation
import Testing
import XCUIAutomation

@Suite(.serialized) @MainActor
struct FoldTests {
    @Test(arguments: [HingeAngle.halfOpen, .open])
    func conversationKeepsItsSelection(_ angle: HingeAngle) async throws {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        try await AnimationHinge.withAngle(angle) {
            #expect(app.staticTexts["Selected conversation"].waitForExistence(timeout: 5))
        }
    }
}
```

`HingeAngle` accepts finite radians between 0 and π. `withAngle` waits for native
angle readback before running the body and before returning. It restores the original
angle after success, a thrown error, or cancellation. `timeout` defaults to five
seconds for each angle change. A restoration failure preserves both errors in
`HingeRestorationError`. A device without a hinge throws `HingeError.unavailable`.
Closing or reopening a closed physical Duo is rejected because the original angle
cannot be restored programmatically. Closed scenarios are supported on the simulator.

Angle readback does not verify the app's layout. Wait for the expected app UI and
then evaluate the app's probe trace. Serialize tests that share a device. See the
[runnable Swift Testing UI example](Examples/SwiftTestingUI/README.md) for a complete
probe app, parameterized closed/half-open/open cases, report attachments, and error
and cancellation restoration checks. Keep XCTest performance metrics in XCTest tests;
the Swift Testing adapter handles report assertions and attachments.

### Collect diagnostics for an unsuccessful check

Use `xctrace triage` and `xctrace show` to collect hang reports and structured call trees.
Record with Hangs, Time Profiler, and os_signpost instruments. Import that recording
before evaluating the trace. Use the same source path for import and diagnosis:

```sh
.build/debug/animation-testing import-instruments --trace trace.json --xctrace run.trace \
    --anchor transition.open --subsystem com.example.app --process MyApp
.build/debug/animation-testing evaluate --trace trace.json --suite suite.json --report-dir report
xcrun xctrace toc run.trace
.build/debug/animation-testing diagnose --trace trace.json --report report/report.json \
    --xctrace run.trace --process MyApp --output-dir diagnostics
```

`diagnose` writes a Markdown hang report, a JSON call tree for each required unsuccessful
check with a resolved window, and `manifest.json`. The manifest records check IDs, recording
times, commands, output paths, and collection failures. The input trace and report stay unchanged.
The command uses the matching import's clock offset, adds 100 ms of context at each edge,
and clamps the start to zero. Set `--padding` to change the context.

The default call tree is `Profile` on the `Time Profiler` track. Use `--track` and `--calltree`
with names from `xctrace toc` for other layouts. `--process` filters hang triage only.
For a recording of multiple processes, choose a process-specific call-tree track.
The import and diagnostics use recording run 1.

Exit 0 means the requested diagnostics were collected. It does **not** mean the checks passed.
Exit 2 means a tool failed or a check had no attributable time window. Read the manifest and
stderr files. Missing Hangs or Time Profiler instruments remain collection failures.
Missing or conflicting alignment is a data error (exit 65). Use a new output directory for each run.

## Checks

| Check | Judges |
| --- | --- |
| `relativePosition` | The distance between two edges stays at a value, for example a title that follows its pane |
| `continuity` | Position changes faster than an allowed speed plus a per-step allowance; spring motion within the speed passes, and long frame gaps scale the allowance |
| `visibility` | Elements present at the window start stay visible, opaque and optionally inside a container on chosen axes |
| `noOverlap` | Matching elements do not intersect |
| `finalState` | App state snapshots and element geometry at a time, and no state change in a stable period before it |
| `eventBudget` | Count, total time and repeated identical inputs of app-owned work |
| `quiescence` | No named work and no motion after settling |
| `callbackGaps` | Main-thread display-link callback intervals |
| `intervalDuration` | Signpost interval duration |
| `scrubProgress` | Display after setting a paused animator's progress |
| `eventSequence` | Ordered events, such as animator state transitions |

Geometry checks (`relativePosition`, `continuity`, `visibility`, `noOverlap` and `quiescence`
with still elements) are `inconclusive` when part of their window was not sampled: an interval
between display-link samples longer than `maximumSamplingGap`, or a delay from the window start
to the first sample longer than `maximumLeadingGap` (both 50 ms by default). Passing samples on
either side of an unsampled interval are not evidence about it. Set the limits with
`.sampling(leadingGap:interiorGap:)` from measured normal runs; work that blocks the main thread
as a transition starts usually delays only the first sample.

The video alignment error bound is the largest distance of any marker transition's offset from
the chosen median offset, plus one video frame.

Each result is `pass`, `fail`, `inconclusive` or `unsupported`. A check can name a
`precondition` event sequence, for example an interruption that must land inside a transition;
when the run did not produce it the result is `inconclusive`. Missing anchors, low tracking
coverage, absent instrumentation, unknown Slow Animations state when a check needs it, an
unfinished scenario and insufficient video alignment are `inconclusive`. A check that needs a
physical device is `unsupported` on a simulator trace. None of these count as a pass. Required
checks decide the report; optional checks are reported without affecting the exit code, so a
suite with only optional checks passes.

## What is observed, and what is not

- Geometry is `CALayer.presentation()` converted to the window's presentation layer, sampled
  after Core Animation's commit in each run-loop iteration that serviced the display link.
  Presentation is the render tree's model, not proof of display. Where it matters, align a
  recording with `sync` and review the frames at the reported video times.
- Frame records are display-link callbacks on the main thread. They are not displayed frames or
  GPU passes. Long callback intervals show that the main thread did not run.
- View updates, layout and content drawing are not counted by UIKit for an app. Record app-owned
  work with `measure`; read layout, commit and render-server work from Instruments. GPU
  composition and hitches come from `XCTHitchMetric`, `XCTOSSignpostMetric` animation intervals or
  the Animation Hitches template, on a physical device.
- Instruments panes are not all exportable. `xctrace export` provides tables such as
  `os-signpost`, `hitches`, `hitches-renders`, `hitches-updates`, `potential-hangs` and
  `displayed-surfaces-per-second` on a device; the Simulator recording has no hitch tables.
  `xctrace show` also exports supported call trees, summaries, lists, and object
  graphs. `diagnose` collects call trees and hang triage as supporting evidence. These outputs
  do not replace geometry, hitch, or callback-gap checks.
- On an iPhone Duo in Release, an injected 120 ms main-thread block during a Core Animation
  transition appeared as a 121 ms hang but produced no hitch inside the transition in 5 of 5
  runs. Judge main-thread stalls with hang tables or callback intervals, not with hitches alone.
- Slow Animations has no public query API. The probe measures a 1-second `UIView.animate` after
  250 ms and records the measured speed. Detection of the enabled state has not been verified.

See `Experiments/OpenConversationPoC/NOTES.md` for the proof of concept these choices rest on.

## Performance runs

Keep geometry sampling out of performance runs (`samplesGeometry: false`). Those runs record
events and display-link callback times only, with no geometry, state snapshots or after-commit work. Run them on a fixed
physical device in Release, with the same warm-up, initial state and iteration count, and keep
the device, OS, thermal state and power state from the trace with each result. Do not compare
simulator runs with device baselines, or Slow Animations runs with normal-speed runs. Derive
thresholds from the spread of normal runs and from injected defects, not from fixed guesses.

## Development

Code is formatted with the toolchain's swift-format and `.swift-format` (default line length and
indentation, one argument per line when a call or declaration wraps):

```sh
swift format --in-place --recursive Package.swift Sources Tests Experiments
```

CI runs `swift format lint -r -p -s .` on every pull request (`.github/workflows/ci.yml`). Tests are not
run in CI yet: GitHub's `xcode-27` runner image has macOS 27.0.1 and Xcode up to 27.2, below the 27.3
minimum. Run `scripts/check-toolchain.sh` and `swift test` locally.

```sh
scripts/check-toolchain.sh
swift test
xcodebuild -scheme swift-animation-testing-Package -destination 'generic/platform=iOS Simulator' build
```

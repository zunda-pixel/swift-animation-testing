# Open-conversation proof of concept

Date: 2026-12-01. Xcode 27.3 (27C5035i), Swift 6.4.4, macOS 27.2.1 host, iPhone Duo simulator on iOS 27.3,
inner display in landscape (951 × 669 pt at 3×, 60 Hz). SidebarChatApp Debug build at `ea48a31`.

The experiment was a separate copy of the app with `PoC.swift` and the hooks in `app-hooks.diff`. It opens
the first conversation from the Chat list 3 s after launch, samples for about 3 s and writes JSON to the
app's temporary directory. None of this code ships in the library or the app.

| Question | Result | Method kept |
| --- | --- | --- |
| Presentation coordinates of target elements | Yes. Title label, list pane, message cells and divider read through `CALayer.presentation()` converted to the window's presentation layer, every frame. | `AnimationProbe` |
| Operation interval and sizing events | Yes. `OSSignposter` animation interval around the open animation and one event per `sizeForItemAt`, with inputs, recorded in-process. | `AnimationInstrumentation` |
| Recording synchronized with the timeline | Yes. A 40 pt magenta marker shown at start and end; 4 transitions found in a 60 fps `sim-use record-video --fps 60` recording with AVFoundation. Offsets agreed within 12.5 ms. Outgoing-bubble right edge measured in video matched presentation at rest within 0.7 pt and within one frame during motion. | `animation-testing sync` |
| xctrace on this Xcode | Yes on the simulator for Time Profiler plus `os_signpost`: `xctrace export` gives the `os-signpost` table with the app's interval (359.4 ms) and events. The Hitches instrument is refused: “not supported on iOS Simulator”. | `animation-testing signposts` |
| Export metrics and events | Signpost rows and intervals: yes, through `--xpath` XML. Potential hangs table: present, empty for this run. Hitch tables: device only. | XML parser in `XCTraceSignposts` |
| Observer effect | Sampling cost median 0.34 ms per frame (about 2% of a 16.7 ms frame). Open interval median 370.2 ms without sampling and 371.3 ms with sampling (8 runs each, ranges 356–378 and 362–385 ms). Callback intervals over 20 ms appeared in 4 of 8 runs either way. | Geometry sampling stays out of performance runs |

## Findings that shaped the design

- `sim-use record-video` defaults to 30 fps. At 60 fps it still duplicates some frames, so a recording is
  not a reliable displayed-frame count. Sync error is reported per run and checks can require a bound.
- The detail navigation controller's view spans the whole width under the list in tiled split view, so its
  frame is not the visible pane edge. The divider (list trailing edge) is the pane reference.
- The probe samples after Core Animation's commit observer (run loop before-waiting, order 2 000 001), so
  per-frame corrections the app makes in its own display-link callbacks are included. Sampling directly in a
  display-link callback gave values one frame earlier for the same elements.
- During the open, the title's presentation position differs from the divider + 20 pt by −6 to +36 pt. The
  video during fast motion could not isolate the title text from neighbouring text, so presentation and
  display could not be compared for the title while moving. After the animation ends, both presentation
  and video show the title moving about 13 pt (from ~407 to ~420.7 pt) over about 300 ms.
- A 230 ms display-link gap occurred right after the selection call in Debug on the simulator. This is main
  thread time, not a measured display hitch.
- Instruments panes are not all exportable. The run's table of contents lists signposts, time profile,
  thermal state, potential hangs and run loop tables; hitch and render-server data require a device run and
  were not available here.

## Not verified

- Slow Animations detection: the calibration in `SlowAnimationsCalibration` reads about 1.0 at normal speed.
  Its reading with Slow Animations enabled was not checked in this experiment.
- Physical device behavior, Release builds and hitch metrics. No physical iPhone was connected.

## Property animator follow-up (same day)

Run through the adapter in SidebarChatApp, with the open animation's production animator:

- `fractionComplete` read-back: samples taken immediately after setting it still showed the
  previous step (errors up to 143 pt). Samples after `CATransaction.flush()` and after the next
  commit matched the expected progress with 0.0 pt error, for `scrubsLinearly` true (linear) and
  false (ease-in-out curve). The adapter records all three; checks use the next-commit sample.
- State transitions recorded with the reverse-and-resume mode: inactive → active running →
  active paused → reversed running → forward running → completion at `.end` → inactive. Inside
  the completion handler `state` returned raw value 5, outside the public enum, with
  `isRunning` true.
- The driver must outlive the hub's claim. A weakly held driver was deallocated after handing
  over, so its completion record was lost; it is now retained by the animator's completion handler.
- Replacing `UIView.animate` with `UIViewPropertyAnimator(duration:curve:)` and
  `startAnimation()` changed layout: an extra layout pass at an intermediate width produced 140
  message measurements (84 repeats) and a 424 ms median open, against 28 measurements and 378 ms.
  `runningPropertyAnimator` with the original options matched the original in 3 runs (28
  measurements, 371–379 ms), so the app uses it and registers it with `adopt`.
- During a paused or reversed animator, the navigation title does not follow the panes: UIKit
  animates the title on its own clock. During the reversal, presentation and video also disagreed
  for the title, and pane positions could not be located in the video, so geometry inside a
  reversal is treated as presentation-only.

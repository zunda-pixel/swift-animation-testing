#if canImport(UIKit)
  public import UIKit

  /// The single place production code starts a `UIViewPropertyAnimator` that tests may control.
  ///
  /// Production code builds its animator as usual and calls ``start(_:name:)`` instead of
  /// `startAnimation()`. With no driver attached, the hub starts the animator immediately
  /// and does nothing else. A scenario can claim the next animator with a given name, so
  /// tests drive the production animator rather than a reimplementation.
  @MainActor
  public final class PropertyAnimatorHub {
    private let instrumentation: AnimationInstrumentation
    private var claims: [String: PropertyAnimatorDriver] = [:]

    public init(instrumentation: AnimationInstrumentation) {
      self.instrumentation = instrumentation
    }

    public func start(_ animator: UIViewPropertyAnimator, name: String) {
      record(animator, name: name, kind: "start")
      if let driver = currentClaim(name) {
        driver.take(animator)
      } else {
        animator.startAnimation()
      }
    }

    /// Removes and returns the claim on `name` if it belongs to the probe's current run.
    /// A claim from a run that ended without starting the animator is dropped, so it cannot
    /// drive an animator in a later run.
    private func currentClaim(_ name: String) -> PropertyAnimatorDriver? {
      guard let driver = claims.removeValue(forKey: name) else { return nil }
      return driver.claimIsCurrent ? driver : nil
    }

    /// Registers an animator that production code already started, such as one from
    /// `UIViewPropertyAnimator.runningPropertyAnimator(withDuration:delay:options:animations:completion:)`.
    /// A claiming driver takes it over in the same run-loop turn, before the first frame renders.
    public func adopt(_ animator: UIViewPropertyAnimator, name: String) {
      record(animator, name: name, kind: "adopt")
      currentClaim(name)?.take(animator)
    }

    private func record(_ animator: UIViewPropertyAnimator, name: String, kind: String) {
      instrumentation.event(
        "animator.start",
        input: [
          "animator": name,
          "registration": kind,
          "duration": "\(animator.duration)",
          "scrubsLinearly": "\(animator.scrubsLinearly)",
          "driven": "\(claims[name]?.claimIsCurrent == true)",
        ]
      )
    }

    /// Hands the next animator started with `name` to `driver`.
    /// The claim lasts for the probe's current run, or for its next run when made between runs.
    public func claim(_ name: String, by driver: PropertyAnimatorDriver) {
      claims[name] = driver
      // Release a claim that its run never used, so the hub does not keep the driver and
      // its finished probe alive.
      driver.markClaimed { [weak self, weak driver] in
        guard let self, let driver, claims[name] === driver else { return }
        claims[name] = nil
      }
    }
  }

  /// Drives a production `UIViewPropertyAnimator` in one verification mode and records
  /// its state transitions, completion position and the display after progress changes.
  @MainActor
  public final class PropertyAnimatorDriver {
    public enum Finish: Sendable {
      /// `continueAnimation` from the last fraction with the remaining duration.
      case continueAnimation
      /// `stopAnimation(false)` followed by `finishAnimation(at:)`.
      case finish(at: UIViewAnimatingPosition)
    }

    public enum Mode: Sendable {
      /// Starts the animator normally.
      case play
      /// Pauses, then holds each fraction for `hold` seconds before finishing.
      case scrub(
        fractions: [CGFloat],
        hold: TimeInterval,
        scrubsLinearly: Bool? = nil,
        finish: Finish = .finish(at: .end)
      )
      /// Starts, pauses after `after` seconds and reverses. With `resumeAfter`, pauses
      /// again after that long and continues forward to the end.
      case reverse(after: TimeInterval, resumeAfter: TimeInterval? = nil)

      /// Whether the mode pauses or reverses the animator, which needs an interruptible one.
      var interruptsAnimator: Bool {
        switch self {
        case .play: false
        case .scrub, .reverse: true
        }
      }
    }

    public let name: String
    public let mode: Mode
    private let instrumentation: AnimationInstrumentation
    private let probe: AnimationProbe
    private var animator: UIViewPropertyAnimator?
    private var link: CADisplayLink?
    private var lastState: [String: String]?
    /// One takeover of one animator in one probe run. Callbacks capture it, and work that
    /// comes due after its run ended, or after the driver took another animator, does nothing.
    private struct Token: Equatable {
      var id: Int
      var run: Int
    }

    private var takeover: Token?
    private var takeovers = 0
    private var scrubbing = false

    private func isLive(_ token: Token) -> Bool {
      takeover == token && probe.currentRun == token.run
    }

    private var inRun: Bool { takeover.map(isLive) ?? false }
    private var claimedRun: Int?

    var claimIsCurrent: Bool { claimedRun != nil && probe.currentRun == claimedRun }

    /// Ties the claim to the probe's current or next run; `expired` runs when that run ends.
    func markClaimed(expired: @escaping @MainActor () -> Void) {
      let run = probe.runForNewWork
      claimedRun = run
      probe.onEnd(ofRun: run, expired)
    }

    public init(
      name: String,
      mode: Mode,
      instrumentation: AnimationInstrumentation,
      probe: AnimationProbe
    ) {
      self.name = name
      self.mode = mode
      self.instrumentation = instrumentation
      self.probe = probe
    }

    func take(_ animator: UIViewPropertyAnimator) {
      // Anything left from an earlier takeover stops here.
      stopPolling()
      scrubbing = false
      lastState = nil
      self.animator = animator
      // Without a running probe nothing is recorded or sampled, so the animation just plays.
      guard let run = probe.currentRun else {
        takeover = nil
        if animator.state == .inactive { animator.startAnimation() }
        return
      }
      takeovers += 1
      let token = Token(id: takeovers, run: run)
      takeover = token
      probe.onRunEnd { [self] in runEnded(token) }
      // The animator keeps its completion handlers until it finishes, so this
      // capture keeps the driver alive exactly as long as the animation.
      animator.addCompletion { [self] position in
        guard isLive(token) else { return }
        instrumentation.event(
          "animator.completion",
          input: ["animator": name, "position": Self.describe(position)]
        )
        recordState("completion")
        DispatchQueue.main.async { [self] in
          guard isLive(token) else { return }
          recordState("after completion")
          stopPolling()
        }
      }
      let link = CADisplayLink(
        target: PollTarget(driver: self),
        selector: #selector(PollTarget.tick)
      )
      link.add(to: .main, forMode: .common)
      self.link = link
      recordState("taken")
      // Pausing, scrubbing or reversing a noninterruptible animator is a programmer error in
      // UIKit, so those modes record why they did not run and let the animation play.
      if !animator.isInterruptible, mode.interruptsAnimator {
        instrumentation.event(
          "animator.unsupported",
          input: ["animator": name, "reason": "the animator is not interruptible"]
        )
        if animator.state == .inactive {
          animator.startAnimation()
          recordState("startAnimation")
        }
        return
      }
      // Scrubbing advances after each commit sample, which an event-only probe never takes.
      if case .scrub = mode, !probe.configuration.samplesGeometry {
        instrumentation.event(
          "animator.unsupported",
          input: [
            "animator": name,
            "reason":
              "scrubbing needs after-commit samples, which an event-only probe does not take",
          ]
        )
        if animator.state == .inactive {
          animator.startAnimation()
          recordState("startAnimation")
        }
        return
      }
      switch mode {
      case .play:
        if animator.state == .inactive {
          animator.startAnimation()
          recordState("startAnimation")
        }
      case .scrub(let fractions, let hold, let scrubsLinearly, let finish):
        if let scrubsLinearly { animator.scrubsLinearly = scrubsLinearly }
        animator.pauseAnimation()
        recordState("pauseAnimation")
        scrubbing = true
        scrub(animator, fractions: fractions[...], hold: hold, finish: finish, token: token)
      case .reverse(let after, let resumeAfter):
        if animator.state == .inactive {
          animator.startAnimation()
          recordState("startAnimation")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [self] in
          // The animation may already have finished; continuing an inactive animator is an error.
          guard isLive(token), animator.state == .active, animator.isInterruptible else {
            return
          }
          animator.pauseAnimation()
          recordState("pauseAnimation")
          animator.isReversed = true
          instrumentation.event(
            "animator.reverse",
            input: [
              "animator": name, "fraction": "\(animator.fractionComplete)", "reversed": "true",
            ]
          )
          animator.continueAnimation(withTimingParameters: nil, durationFactor: 1)
          recordState("continueAnimation reversed")
          guard let resumeAfter else { return }
          DispatchQueue.main.asyncAfter(deadline: .now() + resumeAfter) { [self] in
            guard isLive(token), animator.state == .active, animator.isInterruptible else {
              return
            }
            animator.pauseAnimation()
            animator.isReversed = false
            instrumentation.event(
              "animator.reverse",
              input: [
                "animator": name, "fraction": "\(animator.fractionComplete)", "reversed": "false",
              ]
            )
            animator.continueAnimation(withTimingParameters: nil, durationFactor: 1)
            recordState("continueAnimation forward")
          }
        }
      }
    }

    private func scrub(
      _ animator: UIViewPropertyAnimator,
      fractions: ArraySlice<CGFloat>,
      hold: TimeInterval,
      finish: Finish,
      token: Token
    ) {
      // A scrub whose run ended was already settled by `runEnded`.
      guard scrubbing, isLive(token) else { return }
      guard let fraction = fractions.first else {
        settle(animator, finish)
        return
      }
      animator.fractionComplete = fraction
      let started = CACurrentMediaTime()
      // Three read-back points, to establish when presentation reflects the new progress.
      let immediate = probe.sampleNow(label: "scrub \(fraction) immediate")
      CATransaction.flush()
      let flushed = probe.sampleNow(label: "scrub \(fraction) after flush")
      recordState("fractionComplete \(fraction)")
      probe.sampleAfterNextCommit(label: "scrub \(fraction) next commit") { [self] nextCommit in
        guard isLive(token) else { return }
        instrumentation.event(
          "animator.scrub",
          input: [
            "animator": name,
            "fraction": "\(fraction)",
            "fractionReadBack": "\(animator.fractionComplete)",
            "scrubsLinearly": "\(animator.scrubsLinearly)",
            "frameImmediate": "\(immediate)",
            "frameAfterFlush": "\(flushed)",
            "frameNextCommit": nextCommit.map(String.init) ?? "none",
          ]
        )
        // Move to the next fraction only after this one's commit sample, then for the rest
        // of the hold, so a short hold cannot sample a later fraction.
        let remaining = max(0, hold - (CACurrentMediaTime() - started))
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [self] in
          scrub(
            animator,
            fractions: fractions.dropFirst(),
            hold: hold,
            finish: finish,
            token: token
          )
        }
      }
    }

    /// Ends a scrub as its mode asks.
    private func settle(_ animator: UIViewPropertyAnimator, _ finish: Finish) {
      scrubbing = false
      switch finish {
      case .continueAnimation:
        animator.continueAnimation(
          withTimingParameters: nil,
          durationFactor: max(0, 1 - animator.fractionComplete)
        )
        recordState("continueAnimation")
      case .finish(let position):
        animator.stopAnimation(false)
        recordState("stopAnimation")
        animator.finishAnimation(at: position)
        recordState("finishAnimation")
      }
    }

    /// When the run ends mid-scrub, the pending steps will not run; settle the animator so the
    /// app is not left paused, without sampling or recording anything.
    private func runEnded(_ token: Token) {
      // A later takeover owns the driver now; its own run end handles it.
      guard takeover == token else { return }
      stopPolling()
      guard scrubbing, let animator, case .scrub(_, _, _, let finish) = mode else { return }
      guard animator.state == .active else {
        scrubbing = false
        return
      }
      settle(animator, finish)
    }

    fileprivate func poll() {
      recordState("frame")
    }

    private func recordState(_ reason: String) {
      guard inRun, let animator else { return }
      let state = [
        "animator": name,
        "state": Self.describe(animator.state),
        "running": "\(animator.isRunning)",
        "reversed": "\(animator.isReversed)",
      ]
      guard state != lastState else { return }
      lastState = state
      instrumentation.event(
        "animator.state",
        input: state.merging(["reason": reason]) { current, _ in current }
      )
    }

    private func stopPolling() {
      link?.invalidate()
      link = nil
    }

    static func describe(_ state: UIViewAnimatingState) -> String {
      switch state {
      case .inactive: "inactive"
      case .active: "active"
      case .stopped: "stopped"
      // UIKit reports a value outside the public cases while completion handlers run.
      @unknown default: "unknown(\(state.rawValue))"
      }
    }

    static func describe(_ position: UIViewAnimatingPosition) -> String {
      switch position {
      case .start: "start"
      case .end: "end"
      case .current: "current"
      @unknown default: "unknown"
      }
    }
  }

  private final class PollTarget: NSObject {
    weak var driver: PropertyAnimatorDriver?

    init(driver: PropertyAnimatorDriver) {
      self.driver = driver
    }

    @MainActor @objc func tick() {
      driver?.poll()
    }
  }
#endif

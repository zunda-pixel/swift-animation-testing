#if canImport(UIKit)
  internal import DequeModule
  public import UIKit
  internal import QuartzCore

  /// Records element geometry from presentation layers once per display-link frame,
  /// plus instrumentation events, into an ``AnimationTrace``.
  ///
  /// Samples are read after Core Animation commits the frame's changes, so per-frame
  /// corrections that the app makes in its own display-link callbacks are included.
  /// A display-link callback is not a displayed frame: a frame record means the main
  /// thread ran, not that the render server presented a new image.
  @MainActor
  public final class AnimationProbe: InstrumentationSink {
    public struct Configuration: Sendable {
      /// `false` records events and display-link callback times only, for performance runs:
      /// no geometry, no state snapshots and no after-commit work on the main thread.
      public var samplesGeometry: Bool
      public var buildConfiguration: String
      public var markerSize: CGFloat
      /// Callback intervals longer than this multiple of the frame interval are recorded as gaps.
      public var gapThreshold: Double

      public init(
        samplesGeometry: Bool = true,
        buildConfiguration: String,
        markerSize: CGFloat = 40,
        gapThreshold: Double = 1.5
      ) {
        self.samplesGeometry = samplesGeometry
        self.buildConfiguration = buildConfiguration
        self.markerSize = markerSize
        self.gapThreshold = gapThreshold
      }
    }

    public static let markerColor = "FF00FF"

    public let configuration: Configuration
    public private(set) var clockOrigin: Double = 0
    private var scenario: ScenarioRecord
    private weak var window: UIWindow?
    private var single: [(id: String, resolve: @MainActor () -> UIView?)] = []
    private var groups: [(prefix: String, resolve: @MainActor () -> [(id: String, view: UIView)])] =
      []
    private var stateProvider: (@MainActor () -> [String: String])?
    private var lastState: [String: String]?
    private var frames: [FrameRecord] = []
    private var events: [EventRecord] = []
    private var gaps: [ObservationGap] = []
    private var markers: [SyncMarker] = []
    private var costs: [Double] = []
    private var link: CADisplayLink?
    private var observer: CFRunLoopObserver?
    private var pending: (time: Double, target: Double)?
    private var lastLinkTime: Double?
    private var slowAnimations = SlowAnimationsRecord(
      state: .unknown,
      measuredSpeed: nil,
      method: "not measured"
    )
    private var isRunning = false
    /// Samples requested for after the next commit, served in request order.
    private var nextCommitRequests: Deque<(label: String, completion: @MainActor (Int?) -> Void)> =
      []
    /// Increments on each start, so callbacks scheduled by an earlier run can be ignored.
    private var runNumber = 0
    private var endHandlers: [@MainActor () -> Void] = []

    /// The current run's number, or `nil` between runs.
    var currentRun: Int? { isRunning ? runNumber : nil }

    /// The run that work set up now belongs to: the current run, or the next one between runs.
    var runForNewWork: Int { isRunning ? runNumber : runNumber + 1 }

    private var laterRunEndHandlers: [(run: Int, handler: @MainActor () -> Void)] = []

    /// Runs `handler` once run number `run` has finished, immediately if it already has.
    /// Unlike ``onRunEnd(_:)``, it can wait for a run that has not started yet.
    func onEnd(ofRun run: Int, _ handler: @escaping @MainActor () -> Void) {
      guard run >= runForNewWork else { return handler() }
      laterRunEndHandlers.append((run, handler))
    }

    /// Runs `handler` once when the current run finishes, so pending work can stop.
    func onRunEnd(_ handler: @escaping @MainActor () -> Void) {
      guard isRunning else { return handler() }
      endHandlers.append(handler)
    }
    /// Markers on screen, removed when a new run starts so the recording shows its first edge.
    private var markerViews: [UIView] = []

    public init(scenario: ScenarioRecord, configuration: Configuration) {
      self.scenario = scenario
      self.configuration = configuration
    }

    /// Tracks one element. The resolver runs every frame, so reused views are handled.
    public func track(_ id: String, _ resolve: @escaping @MainActor () -> UIView?) {
      single.append((id, resolve))
    }

    /// Tracks a changing set of elements, such as visible cells, by stable IDs.
    public func trackGroup(
      _ prefix: String,
      _ resolve: @escaping @MainActor () -> [(id: String, view: UIView)]
    ) {
      groups.append((prefix, resolve))
    }

    /// Samples app state every frame and records a state event when it changes.
    public func trackState(_ provider: @escaping @MainActor () -> [String: String]) {
      stateProvider = provider
    }

    public func setSlowAnimations(_ record: SlowAnimationsRecord) {
      slowAnimations = record
    }

    public func noteStep(_ step: StepRecord) {
      scenario.steps.append(step)
    }

    public var now: Double { CACurrentMediaTime() - clockOrigin }

    var recordedEvents: [EventRecord] { events }

    public func start(in window: UIWindow) {
      guard !isRunning else { return }
      // Each run starts a new timeline; nothing from an earlier run may carry over.
      runNumber += 1
      for view in markerViews { view.removeFromSuperview() }
      markerViews = []
      frames = []
      events = []
      gaps = []
      markers = []
      costs = []
      lastState = nil
      pending = nil
      lastLinkTime = nil
      nextCommitRequests = []
      endHandlers = []
      scenario.steps = []
      isRunning = true
      self.window = window
      clockOrigin = CACurrentMediaTime()
      let link = CADisplayLink(
        target: LinkTarget(probe: self),
        selector: #selector(LinkTarget.tick(_:))
      )
      link.add(to: .main, forMode: .common)
      self.link = link
      // Event-only runs keep the display link for callback times alone; they install no
      // after-commit observer, read no geometry and query no state.
      guard configuration.samplesGeometry else { return }
      // Core Animation commits in a before-waiting observer at order 2,000,000.
      let observer = CFRunLoopObserverCreateWithHandler(
        nil,
        CFRunLoopActivity.beforeWaiting.rawValue,
        true,
        2_000_001
      ) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.afterCommit() }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      self.observer = observer
    }

    public func record(_ event: EventRecord) {
      guard isRunning else { return }
      events.append(event)
    }

    /// Shows a solid marker so a screen recording can be aligned with the trace.
    public func showSyncMarker(_ name: String, duration: TimeInterval = 0.15) {
      guard let window else { return }
      let size = configuration.markerSize
      let frame = CGRect(x: 0, y: window.bounds.height - size, width: size, height: size)
      let marker = UIView(frame: frame)
      markerViews.append(marker)
      marker.backgroundColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
      marker.isUserInteractionEnabled = false
      marker.accessibilityElementsHidden = true
      window.addSubview(marker)
      let index = markers.count
      let run = runNumber
      markers.append(
        SyncMarker(
          name: name,
          shownTime: now,
          hiddenTime: nil,
          frame: Rect(frame),
          color: Self.markerColor
        )
      )
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(duration))
        marker.removeFromSuperview()
        self?.markerViews.removeAll { $0 === marker }
        // A marker from an earlier run must not touch the current run's records.
        guard let self, runNumber == run, markers.indices.contains(index) else { return }
        markers[index].hiddenTime = now
      }
    }

    public func finish(completion: Completion) -> AnimationTrace {
      let finishTime = now
      link?.invalidate()
      link = nil
      if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      observer = nil
      isRunning = false
      // Requests and handlers belong to this run; none may reach the next one. Requests
      // still waiting for a commit learn that no sample will come.
      let unanswered = nextCommitRequests
      nextCommitRequests = []
      for request in unanswered { request.completion(nil) }
      let handlers = endHandlers
      endHandlers = []
      for handler in handlers { handler() }
      let due = laterRunEndHandlers.filter { $0.run <= runNumber }
      laterRunEndHandlers.removeAll { $0.run <= runNumber }
      for entry in due { entry.handler() }
      let sorted = costs.sorted()
      let ids = single.map(\.id) + groups.map { $0.prefix + "*" }
      return AnimationTrace(
        scenario: scenario,
        environment: EnvironmentCapture.capture(
          window: window,
          buildConfiguration: configuration.buildConfiguration,
          slowAnimations: slowAnimations
        ),
        origin: clockOrigin,
        runKind: configuration.samplesGeometry ? .functional : .performance,
        sampling: SamplingRecord(
          phase: configuration.samplesGeometry
            ? "after-commit (run loop before-waiting, order 2000001)"
            : "display-link callback times only (event-only run)",
          frameSource: "CADisplayLink callback on the main run loop; not a displayed-frame count",
          geometrySource: configuration.samplesGeometry
            ? "CALayer.presentation() converted to the window's presentation layer" : "none",
          coordinateSpace: "window points, origin top-left",
          trackedElements: ids,
          costPerFrameMedian: sorted.isEmpty ? nil : sorted[sorted.count / 2],
          costPerFrameMax: sorted.last
        ),
        frames: frames,
        events: events.sorted { $0.time < $1.time },
        gaps: gaps,
        syncMarkers: markers,
        completion: completion,
        finishTime: finishTime
      )
    }

    fileprivate func tick(_ link: CADisplayLink) {
      let time = link.timestamp - clockOrigin
      let interval = link.targetTimestamp - link.timestamp
      if let last = lastLinkTime, interval > 0, time - last > interval * configuration.gapThreshold
      {
        gaps.append(
          ObservationGap(
            start: last,
            end: time,
            reason: "display-link callback gap of \(Int(((time - last) * 1000).rounded())) ms"
          )
        )
      }
      lastLinkTime = time
      guard configuration.samplesGeometry else {
        // Only the callback time, so main-thread stalls stay measurable in performance runs.
        frames.append(
          FrameRecord(
            index: frames.count,
            time: time,
            targetTime: link.targetTimestamp - clockOrigin,
            observations: []
          )
        )
        return
      }
      pending = (time, link.targetTimestamp - clockOrigin)
    }

    /// Samples tracked elements now, outside the display-link cadence. Returns the frame index.
    @discardableResult
    public func sampleNow(label: String) -> Int {
      let time = now
      return capture(time: time, target: time, label: label)
    }

    /// Samples tracked elements after the next Core Animation commit and passes the frame
    /// index to `completion`. The completion always runs: with `nil`, on the next run-loop
    /// turn, when the probe is not running or does not sample geometry, and with `nil` when
    /// the run finishes before the next commit.
    public func sampleAfterNextCommit(
      label: String,
      completion: @escaping @MainActor (Int?) -> Void
    ) {
      guard isRunning, configuration.samplesGeometry else {
        Task { @MainActor in completion(nil) }
        return
      }
      nextCommitRequests.append((label, completion))
    }

    /// Samples tracked elements after the next Core Animation commit and returns the frame
    /// index, or `nil` when no sample can be taken (see the completion-based variant).
    public func sampleAfterNextCommit(label: String) async -> Int? {
      await withCheckedContinuation { continuation in
        sampleAfterNextCommit(label: label) { continuation.resume(returning: $0) }
      }
    }

    private func afterCommit() {
      let requests = nextCommitRequests
      nextCommitRequests = []
      for (label, completion) in requests {
        let time = now
        completion(capture(time: time, target: time, label: label))
      }
      guard let pending else { return }
      self.pending = nil
      let start = CACurrentMediaTime()
      capture(time: pending.time, target: pending.target, label: nil)
      costs.append(CACurrentMediaTime() - start)
    }

    @discardableResult
    private func capture(time: Double, target: Double, label: String?) -> Int {
      if let stateProvider {
        let state = stateProvider()
        if state != lastState {
          lastState = state
          events.append(EventRecord(time: time, name: "state", kind: .state, input: state))
        }
      }
      var observations: [ElementObservation] = []
      if configuration.samplesGeometry, let window, let windowLayer = window.layer.presentation() {
        for (id, resolve) in single {
          observations.append(observe(id, resolve(), windowLayer: windowLayer))
        }
        for (_, resolve) in groups {
          for (id, view) in resolve() {
            observations.append(observe(id, view, windowLayer: windowLayer))
          }
        }
      }
      let index = frames.count
      frames.append(
        FrameRecord(
          index: index,
          time: time,
          targetTime: target,
          observations: observations,
          label: label
        )
      )
      return index
    }

    private func observe(_ id: String, _ view: UIView?, windowLayer: CALayer) -> ElementObservation
    {
      guard let view else { return ElementObservation(id: id, status: .notFound) }
      guard view.window != nil else { return ElementObservation(id: id, status: .detached) }
      let presentation = view.layer.presentation()
      let layer = presentation ?? view.layer
      let rect = layer.convert(layer.bounds, to: windowLayer)
      var opacity = 1.0
      var hidden = false
      var current: UIView? = view
      while let ancestor = current {
        opacity *= Double(ancestor.layer.presentation()?.opacity ?? ancestor.layer.opacity)
        hidden = hidden || ancestor.isHidden
        current = ancestor.superview
      }
      return ElementObservation(
        id: id,
        status: .observed,
        frame: Rect(rect),
        opacity: opacity,
        isHidden: hidden,
        fromPresentation: presentation != nil
      )
    }
  }

  /// Breaks the retain cycle between the display link and the probe.
  private final class LinkTarget: NSObject {
    weak var probe: AnimationProbe?

    init(probe: AnimationProbe) {
      self.probe = probe
    }

    @MainActor @objc func tick(_ link: CADisplayLink) {
      probe?.tick(link)
    }
  }

  extension Rect {
    init(_ rect: CGRect) {
      self.init(
        x: Double(rect.minX),
        y: Double(rect.minY),
        width: Double(rect.width),
        height: Double(rect.height)
      )
    }
  }
#endif

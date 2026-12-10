internal import OrderedCollections
public import Serialization
public import SerializationJSON

/// A serializable record of one scenario run.
///
/// Times are seconds on the probe clock (`CACurrentMediaTime`, monotonic) relative
/// to ``origin``. Geometry is in points in the key window's coordinate space,
/// read from `CALayer.presentation()` unless an observation says otherwise.
/// Presentation values are the render tree's model of the animation. They are not
/// proof of what reached the display; use ``VideoSync`` evidence for that.
@JSONSerializable
@JSONDeserializable
public struct AnimationTrace: Sendable, Equatable {
  public static let currentFormatVersion = 1

  public var formatVersion: Int
  public var scenario: ScenarioRecord
  public var environment: EnvironmentRecord
  /// Host-clock value of time zero, for correlating with other recordings.
  public var origin: Double
  public var runKind: RunKind
  public var sampling: SamplingRecord
  public var frames: [FrameRecord]
  public var events: [EventRecord]
  public var gaps: [ObservationGap]
  public var syncMarkers: [SyncMarker]
  public var videoSync: VideoSyncRecord?
  public var completion: Completion
  public var artifacts: [Artifact]
  /// Probe time when the run finished. The recording reached at least this far even when the
  /// last callbacks before it were not stored. `nil` in traces written before it was recorded.
  public var finishTime: Double?

  public init(
    formatVersion: Int = AnimationTrace.currentFormatVersion,
    scenario: ScenarioRecord,
    environment: EnvironmentRecord,
    origin: Double,
    runKind: RunKind,
    sampling: SamplingRecord,
    frames: [FrameRecord] = [],
    events: [EventRecord] = [],
    gaps: [ObservationGap] = [],
    syncMarkers: [SyncMarker] = [],
    videoSync: VideoSyncRecord? = nil,
    completion: Completion,
    artifacts: [Artifact] = [],
    finishTime: Double? = nil
  ) {
    self.formatVersion = formatVersion
    self.scenario = scenario
    self.environment = environment
    self.origin = origin
    self.runKind = runKind
    self.sampling = sampling
    self.frames = frames
    self.events = events
    self.gaps = gaps
    self.syncMarkers = syncMarkers
    self.videoSync = videoSync
    self.completion = completion
    self.artifacts = artifacts
    self.finishTime = finishTime
  }
}

public enum RunKind: String, JSONSerializable, JSONDeserializable, Sendable {
  /// Geometry sampling and events. Not suitable for performance judgments.
  case functional
  /// Events and signposts only, without geometry sampling.
  case performance
}

@JSONSerializable

@JSONDeserializable

public struct ScenarioRecord: Sendable, Equatable {
  public var id: String
  /// How the operations were driven, for example `in-process` or `sim-use`.
  public var driver: String
  public var parameters: [String: String]
  public var steps: [StepRecord]

  public init(
    id: String,
    driver: String,
    parameters: [String: String] = [:],
    steps: [StepRecord] = []
  ) {
    self.id = id
    self.driver = driver
    self.parameters = parameters
    self.steps = steps
  }
}

@JSONSerializable

@JSONDeserializable

public struct StepRecord: Sendable, Equatable {
  public var action: String
  public var scheduledTime: Double
  public var executedTime: Double?

  public init(action: String, scheduledTime: Double, executedTime: Double? = nil) {
    self.action = action
    self.scheduledTime = scheduledTime
    self.executedTime = executedTime
  }
}

/// A value whose availability is explicit, so missing data never reads as a default.
@JSONSerializable
@JSONDeserializable
public enum Observed<Value: JSONSerializable & JSONDeserializable & Sendable & Equatable>: Sendable,
  Equatable
{
  case value(Value)
  case unknown(reason: String)

  public var value: Value? {
    if case .value(let value) = self { return value }
    return nil
  }
}

@JSONSerializable

@JSONDeserializable

public struct EnvironmentRecord: Sendable, Equatable {
  public var appBundleID: String
  public var appVersion: String
  public var appBuild: String
  public var buildConfiguration: String
  public var osName: String
  public var osVersion: String
  public var deviceModel: String
  public var isSimulator: Bool
  public var screenSize: Size
  public var windowSize: Size
  public var displayScale: Double
  public var maximumFramesPerSecond: Int
  public var appearance: String
  public var contentSizeCategory: String
  public var slowAnimations: SlowAnimationsRecord
  public var thermalState: String
  public var lowPowerMode: Bool
  public var batteryState: String
  public var notes: [String: String]

  public init(
    appBundleID: String,
    appVersion: String,
    appBuild: String,
    buildConfiguration: String,
    osName: String,
    osVersion: String,
    deviceModel: String,
    isSimulator: Bool,
    screenSize: Size,
    windowSize: Size,
    displayScale: Double,
    maximumFramesPerSecond: Int,
    appearance: String,
    contentSizeCategory: String,
    slowAnimations: SlowAnimationsRecord,
    thermalState: String,
    lowPowerMode: Bool,
    batteryState: String,
    notes: [String: String] = [:]
  ) {
    self.appBundleID = appBundleID
    self.appVersion = appVersion
    self.appBuild = appBuild
    self.buildConfiguration = buildConfiguration
    self.osName = osName
    self.osVersion = osVersion
    self.deviceModel = deviceModel
    self.isSimulator = isSimulator
    self.screenSize = screenSize
    self.windowSize = windowSize
    self.displayScale = displayScale
    self.maximumFramesPerSecond = maximumFramesPerSecond
    self.appearance = appearance
    self.contentSizeCategory = contentSizeCategory
    self.slowAnimations = slowAnimations
    self.thermalState = thermalState
    self.lowPowerMode = lowPowerMode
    self.batteryState = batteryState
    self.notes = notes
  }
}

/// Slow Animations has no public query API. The probe measures how fast a
/// calibration animation advances on the render clock.
@JSONSerializable
@JSONDeserializable
public struct SlowAnimationsRecord: Sendable, Equatable {
  public enum State: String, JSONSerializable, JSONDeserializable, Sendable {
    case enabled, disabled, unknown
  }

  public var state: State
  /// Animation time advanced per second of host time; about 1 at normal speed.
  public var measuredSpeed: Double?
  public var method: String

  public init(state: State, measuredSpeed: Double?, method: String) {
    self.state = state
    self.measuredSpeed = measuredSpeed
    self.method = method
  }
}

@JSONSerializable

@JSONDeserializable

public struct SamplingRecord: Sendable, Equatable {
  /// Where in the frame samples are read, for example `display-link` or `after-commit`.
  public var phase: String
  /// What a frame record represents. Display-link callbacks are not displayed frames.
  public var frameSource: String
  public var geometrySource: String
  public var coordinateSpace: String
  public var trackedElements: [String]
  /// Main-thread cost of sampling, for judging observer effect.
  public var costPerFrameMedian: Double?
  public var costPerFrameMax: Double?

  public init(
    phase: String,
    frameSource: String,
    geometrySource: String,
    coordinateSpace: String,
    trackedElements: [String],
    costPerFrameMedian: Double? = nil,
    costPerFrameMax: Double? = nil
  ) {
    self.phase = phase
    self.frameSource = frameSource
    self.geometrySource = geometrySource
    self.coordinateSpace = coordinateSpace
    self.trackedElements = trackedElements
    self.costPerFrameMedian = costPerFrameMedian
    self.costPerFrameMax = costPerFrameMax
  }
}

@JSONSerializable

@JSONDeserializable

public struct Size: Sendable, Equatable, Hashable {
  public var width: Double
  public var height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }
}

@JSONSerializable

@JSONDeserializable

public struct Rect: Sendable, Equatable, Hashable {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public var minX: Double { x }
  public var maxX: Double { x + width }
  public var midX: Double { x + width / 2 }
  public var minY: Double { y }
  public var maxY: Double { y + height }
  public var midY: Double { y + height / 2 }

  public func intersection(_ other: Rect) -> Rect? {
    let x0 = max(minX, other.minX)
    let x1 = min(maxX, other.maxX)
    let y0 = max(minY, other.minY)
    let y1 = min(maxY, other.maxY)
    guard x1 > x0, y1 > y0 else { return nil }
    return Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}

/// One sampling callback. `time` is the display link's `timestamp`, and
/// `targetTime` is the time the next frame is expected to be displayed.
@JSONSerializable
@JSONDeserializable
public struct FrameRecord: Sendable, Equatable {
  public var index: Int
  public var time: Double
  public var targetTime: Double
  public var observations: [ElementObservation]
  /// Set for on-demand samples, such as after changing an animator's progress.
  /// Labeled samples are not display-link frames.
  public var label: String?

  public init(
    index: Int,
    time: Double,
    targetTime: Double,
    observations: [ElementObservation],
    label: String? = nil
  ) {
    self.index = index
    self.time = time
    self.targetTime = targetTime
    self.observations = observations
    self.label = label
  }

  public func observation(_ id: String) -> ElementObservation? {
    observations.first { $0.id == id }
  }
}

@JSONSerializable

@JSONDeserializable

public struct ElementObservation: Sendable, Equatable {
  public enum Status: String, JSONSerializable, JSONDeserializable, Sendable {
    /// Geometry was read.
    case observed
    /// The resolver returned no element. Could be a tracking failure.
    case notFound
    /// The element exists but is not in a window.
    case detached
  }

  public var id: String
  public var status: Status
  public var frame: Rect?
  /// Product of presentation opacities up to the window.
  public var opacity: Double?
  public var isHidden: Bool?
  /// `false` when the view had no presentation layer and the model layer was used.
  public var fromPresentation: Bool?

  public init(
    id: String,
    status: Status,
    frame: Rect? = nil,
    opacity: Double? = nil,
    isHidden: Bool? = nil,
    fromPresentation: Bool? = nil
  ) {
    self.id = id
    self.status = status
    self.frame = frame
    self.opacity = opacity
    self.isHidden = isHidden
    self.fromPresentation = fromPresentation
  }

  public var isVisible: Bool {
    status == .observed && isHidden != true && (opacity ?? 0) > 0.01
  }
}

@JSONSerializable

@JSONDeserializable

public struct EventRecord: Sendable, Equatable {
  public enum Kind: String, JSONSerializable, JSONDeserializable, Sendable {
    case instant
    case begin
    case end
    /// A measured operation; ``duration`` holds its time.
    case measure
    /// A snapshot of app state in ``input``.
    case state
  }

  public var time: Double
  public var name: String
  public var kind: Kind
  public var intervalID: UInt64?
  /// Inputs that define the work, used for duplicate detection.
  public var input: [String: String]
  public var duration: Double?

  public init(
    time: Double,
    name: String,
    kind: Kind,
    intervalID: UInt64? = nil,
    input: [String: String] = [:],
    duration: Double? = nil
  ) {
    self.time = time
    self.name = name
    self.kind = kind
    self.intervalID = intervalID
    self.input = input
    self.duration = duration
  }
}

@JSONSerializable

@JSONDeserializable

public struct ObservationGap: Sendable, Equatable {
  public var start: Double
  public var end: Double
  public var elementID: String?
  public var reason: String

  public init(start: Double, end: Double, elementID: String? = nil, reason: String) {
    self.start = start
    self.end = end
    self.elementID = elementID
    self.reason = reason
  }
}

/// A visual marker shown so a recording can be aligned with the trace.
@JSONSerializable
@JSONDeserializable
public struct SyncMarker: Sendable, Equatable {
  public var name: String
  /// Probe time when the marker became visible in the model tree.
  public var shownTime: Double
  /// Probe time when the marker was removed.
  public var hiddenTime: Double?
  /// Marker rectangle in window points.
  public var frame: Rect
  /// Color as hex RGB.
  public var color: String

  public init(name: String, shownTime: Double, hiddenTime: Double?, frame: Rect, color: String) {
    self.name = name
    self.shownTime = shownTime
    self.hiddenTime = hiddenTime
    self.frame = frame
    self.color = color
  }
}

@JSONSerializable

@JSONDeserializable

public struct VideoSyncRecord: Sendable, Equatable {
  public var videoPath: String
  /// Add to a video presentation time to get trace time.
  public var offset: Double
  /// Bound on alignment error, including frame quantization.
  public var errorBound: Double
  public var matchedEdges: Int
  public var videoFrameCount: Int
  public var videoMedianFrameInterval: Double

  public init(
    videoPath: String,
    offset: Double,
    errorBound: Double,
    matchedEdges: Int,
    videoFrameCount: Int,
    videoMedianFrameInterval: Double
  ) {
    self.videoPath = videoPath
    self.offset = offset
    self.errorBound = errorBound
    self.matchedEdges = matchedEdges
    self.videoFrameCount = videoFrameCount
    self.videoMedianFrameInterval = videoMedianFrameInterval
  }

  public func videoTime(forTraceTime time: Double) -> Double { time - offset }
}

@JSONSerializable

@JSONDeserializable

public struct Completion: Sendable, Equatable {
  public enum Status: String, JSONSerializable, JSONDeserializable, Sendable {
    case finished, timedOut, cancelled
  }

  public var status: Status
  public var detail: String?

  public init(status: Status, detail: String? = nil) {
    self.status = status
    self.detail = detail
  }
}

@JSONSerializable

@JSONDeserializable

public struct Artifact: Sendable, Equatable {
  public var kind: String
  public var path: String

  public init(kind: String, path: String) {
    self.kind = kind
    self.path = path
  }
}

extension AnimationTrace {
  /// Observations of one element across frames, in time order. Frames are not always stored
  /// in time order: an on-demand sample can precede an earlier cadence sample.
  public func track(_ id: String) -> [(frame: FrameRecord, observation: ElementObservation)] {
    frames.compactMap { frame in frame.observation(id).map { (frame, $0) } }
      .sorted { $0.frame.time < $1.frame.time }
  }

  /// The last moment the recording is known to have reached: the latest frame, event, end of
  /// a measurement, end of a display-link gap, sync-marker change or the finish time. Frames and events are
  /// not guaranteed to be stored in time order. Without `includingImported`, rows and
  /// markers from Instruments imports are left out.
  func recordingEnd(includingImported: Bool) -> Double {
    let events = boundaryEvents(includingImported: includingImported)
    let measured = events.compactMap { event in
      event.kind == .measure ? event.duration.map { event.time + $0 } : nil
    }
    let gapEnds = gaps.filter { $0.elementID == nil }.map(\.end)
    let markerTimes = syncMarkers.flatMap { [$0.shownTime] + ($0.hiddenTime.map { [$0] } ?? []) }
    return max(
      frames.map(\.time).max() ?? 0,
      events.map(\.time).max() ?? 0,
      measured.max() ?? 0,
      gapEnds.max() ?? 0,
      markerTimes.max() ?? 0,
      finishTime ?? 0
    )
  }

  private func boundaryEvents(includingImported: Bool) -> [EventRecord] {
    includingImported
      ? events
      : events.filter { !$0.name.hasPrefix("instruments.") && !InstrumentsImport.isMarker($0) }
  }

  /// Element IDs that appear in any frame, in order of first appearance.
  public var elementIDs: [String] {
    Array(OrderedSet(frames.flatMap { $0.observations.map(\.id) }))
  }
}

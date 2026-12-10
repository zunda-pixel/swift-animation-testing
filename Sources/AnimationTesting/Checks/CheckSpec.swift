public import Serialization
public import SerializationJSON

/// A serializable set of checks to evaluate against a trace.
@JSONSerializable
@JSONDeserializable
public struct CheckSuite: Sendable, Equatable {
  public var id: String
  public var checks: [Check]

  public init(id: String, checks: [Check]) {
    self.id = id
    self.checks = checks
  }
}

public struct Check: Sendable, Equatable {
  public var id: String
  /// A required check that is not `pass` makes the suite unsuccessful.
  public var required: Bool
  public var requirements: Requirements
  public var kind: CheckKind

  public init(
    _ id: String,
    required: Bool = true,
    requirements: Requirements = .init(),
    _ kind: CheckKind
  ) {
    self.id = id
    self.required = required
    self.requirements = requirements
    self.kind = kind
  }

}

/// Conditions under which a check can produce a meaningful result.
@JSONSerializable
@JSONDeserializable
public struct Requirements: Sendable, Equatable {
  public enum Device: String, JSONSerializable, JSONDeserializable, Sendable {
    case any, physical, simulator
  }
  public enum SlowAnimations: String, JSONSerializable, JSONDeserializable, Sendable {
    case any, disabled, enabled
  }

  @DeserializationDefault(Requirements.Device.any) public var device: Device
  @DeserializationDefault(Requirements.SlowAnimations.any) public var slowAnimations: SlowAnimations
  public var runKind: RunKind?
  /// Requires a video alignment with at most this error, in seconds.
  public var maximumVideoSyncError: Double?
  /// Events the scenario must have produced, such as an interruption landing inside a
  /// transition. When they are missing the run did not test what it meant to, so the
  /// check is inconclusive rather than failed.
  public var precondition: EventSequence?

  public init(
    device: Device = .any,
    slowAnimations: SlowAnimations = .any,
    runKind: RunKind? = nil,
    maximumVideoSyncError: Double? = nil,
    precondition: EventSequence? = nil
  ) {
    self.device = device
    self.slowAnimations = slowAnimations
    self.runKind = runKind
    self.maximumVideoSyncError = maximumVideoSyncError
    self.precondition = precondition
  }

}

/// The `type` value that identifies a check in suite JSON. An unknown value fails decoding.
public enum CheckType: String, JSONSerializable, JSONDeserializable, Sendable, CaseIterable {
  case relativePosition
  case continuity
  case visibility
  case noOverlap
  case finalState
  case eventBudget
  case quiescence
  case callbackGaps
  case intervalDuration
  case scrubProgress
  case eventSequence
}

public enum CheckKind: Sendable, Equatable {
  case relativePosition(RelativePosition)
  case continuity(Continuity)
  case visibility(Visibility)
  case noOverlap(NoOverlap)
  case finalState(FinalState)
  case eventBudget(EventBudget)
  case quiescence(Quiescence)
  case callbackGaps(CallbackGaps)
  case intervalDuration(IntervalDuration)
  case scrubProgress(ScrubProgress)
  case eventSequence(EventSequence)

  public var type: CheckType {
    switch self {
    case .relativePosition: .relativePosition
    case .continuity: .continuity
    case .visibility: .visibility
    case .noOverlap: .noOverlap
    case .finalState: .finalState
    case .eventBudget: .eventBudget
    case .quiescence: .quiescence
    case .callbackGaps: .callbackGaps
    case .intervalDuration: .intervalDuration
    case .scrubProgress: .scrubProgress
    case .eventSequence: .eventSequence
    }
  }

}

// MARK: - Time windows

/// A point in a trace, relative to the trace bounds or to an event.
@JSONSerializable
@JSONDeserializable
public struct TimeAnchor: Sendable, Equatable {
  public enum Reference: String, JSONSerializable, JSONDeserializable, Sendable {
    case traceStart, traceEnd, event
  }

  public var reference: Reference
  public var event: String?
  public var kind: EventRecord.Kind?
  /// Zero-based occurrence. Negative values count from the last occurrence.
  @DeserializationDefault(0) public var occurrence: Int
  @DeserializationDefault(0.0) public var offset: Double

  public init(
    reference: Reference,
    event: String? = nil,
    kind: EventRecord.Kind? = nil,
    occurrence: Int = 0,
    offset: Double = 0
  ) {
    self.reference = reference
    self.event = event
    self.kind = kind
    self.occurrence = occurrence
    self.offset = offset
  }

  public static let traceStart = TimeAnchor(reference: .traceStart)
  public static let traceEnd = TimeAnchor(reference: .traceEnd)

  public static func event(
    _ name: String,
    _ kind: EventRecord.Kind? = nil,
    occurrence: Int = 0,
    offset: Double = 0
  ) -> TimeAnchor {
    TimeAnchor(reference: .event, event: name, kind: kind, occurrence: occurrence, offset: offset)
  }

  public func offset(by seconds: Double) -> TimeAnchor {
    var anchor = self
    anchor.offset += seconds
    return anchor
  }

}

@JSONSerializable

@JSONDeserializable
public struct TimeWindow: Sendable, Equatable {
  public var start: TimeAnchor
  public var end: TimeAnchor
}

extension TimeWindow {
  public init(from start: TimeAnchor, to end: TimeAnchor) {
    self.start = start
    self.end = end
  }

  public static let wholeTrace = TimeWindow(from: .traceStart, to: .traceEnd)
}

/// An element ID, or a prefix ending in `*`.
public struct ElementSelector: Sendable, Equatable, ExpressibleByStringLiteral {
  public var pattern: String

  public init(_ pattern: String) { self.pattern = pattern }
  public init(stringLiteral value: String) { pattern = value }

  public func matches(_ id: String) -> Bool {
    if pattern.hasSuffix("*") { return id.hasPrefix(pattern.dropLast()) }
    return id == pattern
  }
}

/// Default for `maximumSamplingGap`: longer intervals without a display-link
/// sample leave the animation unobserved, so geometry checks become inconclusive.
public let defaultMaximumSamplingGap = 0.05

/// Geometry checks that need the window to be sampled.
public protocol SampledGeometryCheck {
  var maximumSamplingGap: Double? { get set }
  var maximumLeadingGap: Double? { get set }
}

extension SampledGeometryCheck {
  /// Returns a copy with the given sampling limits, in seconds.
  public func sampling(leadingGap: Double? = nil, interiorGap: Double? = nil) -> Self {
    var copy = self
    if let leadingGap { copy.maximumLeadingGap = leadingGap }
    if let interiorGap { copy.maximumSamplingGap = interiorGap }
    return copy
  }
}

extension RelativePosition: SampledGeometryCheck {}
extension Continuity: SampledGeometryCheck {}
extension Visibility: SampledGeometryCheck {}
extension NoOverlap: SampledGeometryCheck {}
extension Quiescence: SampledGeometryCheck {}

public enum Edge: String, JSONSerializable, JSONDeserializable, Sendable {
  case minX, maxX, midX, minY, maxY, midY, width, height

  public func value(of rect: Rect) -> Double {
    switch self {
    case .minX: rect.minX
    case .maxX: rect.maxX
    case .midX: rect.midX
    case .minY: rect.minY
    case .maxY: rect.maxY
    case .midY: rect.midY
    case .width: rect.width
    case .height: rect.height
    }
  }
}

// MARK: - Check payloads

@JSONSerializable

@JSONDeserializable
public enum RelativePositionExpected: Sendable, Equatable {
  /// The distance at the last frame in the window where both are observed.
  case final
  /// The distance at the first such frame.
  case initial
  case value(Double)
}

/// Keeps the distance between two edges constant, for example a title that follows its pane.
@JSONSerializable
@JSONDeserializable
public struct RelativePosition: Sendable, Equatable {
  public typealias Expected = RelativePositionExpected

  public var subject: String
  public var subjectEdge: Edge
  public var reference: String
  public var referenceEdge: Edge
  @DeserializationDefault(RelativePosition.Expected.final) public var expected: Expected
  public var tolerance: Double
  public var window: TimeWindow
  /// Fraction of frames in the window that must observe both elements.
  @DeserializationDefault(0.9) public var minimumCoverage: Double
  @DeserializationDefault(3) public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?
}

extension RelativePosition {
  public init(
    subject: String,
    _ subjectEdge: Edge,
    reference: String,
    _ referenceEdge: Edge,
    expected: Expected = .final,
    tolerance: Double,
    window: TimeWindow,
    minimumCoverage: Double = 0.9,
    minimumFrames: Int = 3
  ) {
    self.subject = subject
    self.subjectEdge = subjectEdge
    self.reference = reference
    self.referenceEdge = referenceEdge
    self.expected = expected
    self.tolerance = tolerance
    self.window = window
    self.minimumCoverage = minimumCoverage
    self.minimumFrames = minimumFrames
  }
}

/// Flags position changes faster than the allowed speed. A spring overshoot that
/// moves within the allowed speed passes.
@JSONSerializable
@JSONDeserializable
public struct Continuity: Sendable, Equatable {
  public var elements: ElementSelector
  public var edge: Edge
  /// Allowed continuous speed in points per second.
  public var maximumSpeed: Double
  /// Allowed change per step regardless of elapsed time, in points.
  public var allowance: Double
  public var window: TimeWindow
  @DeserializationDefault(0.9) public var minimumCoverage: Double
  @DeserializationDefault(3) public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?
}

extension Continuity {
  public init(
    elements: ElementSelector,
    edge: Edge,
    maximumSpeed: Double,
    allowance: Double,
    window: TimeWindow,
    minimumCoverage: Double = 0.9,
    minimumFrames: Int = 3
  ) {
    self.elements = elements
    self.edge = edge
    self.maximumSpeed = maximumSpeed
    self.allowance = allowance
    self.window = window
    self.minimumCoverage = minimumCoverage
    self.minimumFrames = minimumFrames
  }
}

/// Elements present at the start of the window stay visible and unclipped through it.
@JSONSerializable
@JSONDeserializable
public struct Visibility: Sendable, Equatable {
  public enum Axes: String, JSONSerializable, JSONDeserializable, Sendable {
    case both, horizontal, vertical
  }

  public var elements: ElementSelector
  public var window: TimeWindow
  @DeserializationDefault(0.99) public var minimumOpacity: Double
  /// Element that must contain the subject, or `window` for the window bounds.
  public var container: String?
  /// Axes along which containment is required; `nil` means both. Scrolling content may extend vertically.
  public var containerAxes: Axes?
  @DeserializationDefault(0.5) public var tolerance: Double
  /// Fraction of `notFound` observations treated as tracking failure rather than disappearance.
  @DeserializationDefault(0.1) public var maximumNotFoundFraction: Double
  @DeserializationDefault(3) public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?
}

extension Visibility {
  public init(
    elements: ElementSelector,
    window: TimeWindow,
    minimumOpacity: Double = 0.99,
    container: String? = nil,
    containerAxes: Axes = .both,
    tolerance: Double = 0.5,
    maximumNotFoundFraction: Double = 0.1,
    minimumFrames: Int = 3
  ) {
    self.elements = elements
    self.window = window
    self.minimumOpacity = minimumOpacity
    self.container = container
    self.containerAxes = containerAxes
    self.tolerance = tolerance
    self.maximumNotFoundFraction = maximumNotFoundFraction
    self.minimumFrames = minimumFrames
  }
}

@JSONSerializable

@JSONDeserializable
public struct NoOverlap: Sendable, Equatable {
  public var elements: ElementSelector
  public var window: TimeWindow
  /// Overlap along both axes below this many points is ignored.
  @DeserializationDefault(0.5) public var tolerance: Double
  @DeserializationDefault(3) public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?
}

extension NoOverlap {
  public init(
    elements: ElementSelector,
    window: TimeWindow,
    tolerance: Double = 0.5,
    minimumFrames: Int = 3
  ) {
    self.elements = elements
    self.window = window
    self.tolerance = tolerance
    self.minimumFrames = minimumFrames
  }
}

@JSONSerializable

@JSONDeserializable
public struct ElementExpectation: Sendable, Equatable {
  public var id: String
  public var visible: Bool?
  public var frame: Rect?
  @DeserializationDefault(1.0) public var tolerance: Double

  public init(id: String, visible: Bool? = nil, frame: Rect? = nil, tolerance: Double = 1) {
    self.id = id
    self.visible = visible
    self.frame = frame
    self.tolerance = tolerance
  }
}

/// App state and element geometry at a point in time, typically after an interruption settles.
@JSONSerializable
@JSONDeserializable
public struct FinalState: Sendable, Equatable {
  public var at: TimeAnchor
  /// Name of the state events to read.
  @DeserializationDefault("state") public var stateEvent: String
  @DeserializationDefault([String: String]()) public var state: [String: String]
  @DeserializationDefault([ElementExpectation]()) public var elements: [ElementExpectation]
  /// The state must be unchanged for this long before `at`, so a late completion is caught.
  @DeserializationDefault(0.0) public var stableFor: Double
  /// Oldest sample that can stand for the geometry at `at`; `nil` uses
  /// ``defaultMaximumSamplingGap``.
  public var maximumSampleAge: Double?
}

extension FinalState {
  public init(
    at: TimeAnchor,
    stateEvent: String = "state",
    state: [String: String] = [:],
    elements: [ElementExpectation] = [],
    stableFor: Double = 0
  ) {
    self.at = at
    self.stateEvent = stateEvent
    self.state = state
    self.elements = elements
    self.stableFor = stableFor
  }
}

/// Limits how often and how long named work runs, and flags repeated work with identical inputs.
@JSONSerializable
public struct EventBudget: Sendable, Equatable {
  public var name: ElementSelector
  public var window: TimeWindow
  public var maximumCount: Int?
  public var maximumTotalDuration: Double?
  /// Input keys that identify the work. `nil` uses all keys.
  public var identityKeys: [String]?
  /// Allowed repeats of an identical input.
  public var maximumDuplicates: Int?
  /// Fewer events than this means the instrumentation did not run: inconclusive.
  public var minimumCount: Int

  public init(
    name: ElementSelector,
    window: TimeWindow,
    maximumCount: Int? = nil,
    maximumTotalDuration: Double? = nil,
    identityKeys: [String]? = nil,
    maximumDuplicates: Int? = nil,
    minimumCount: Int = 0
  ) {
    self.name = name
    self.window = window
    self.maximumCount = maximumCount
    self.maximumTotalDuration = maximumTotalDuration
    self.identityKeys = identityKeys
    self.maximumDuplicates = maximumDuplicates
    self.minimumCount = minimumCount
  }

  /// The first limit that is negative, which no amount of work can satisfy.
  var invalidLimit: String? {
    if let maximumCount, maximumCount < 0 { return "maximumCount" }
    if let maximumTotalDuration, maximumTotalDuration < 0 { return "maximumTotalDuration" }
    if let maximumDuplicates, maximumDuplicates < 0 { return "maximumDuplicates" }
    if minimumCount < 0 { return "minimumCount" }
    return nil
  }
}

/// Nothing named runs, and nothing tracked moves, inside the window.
@JSONSerializable
@JSONDeserializable
public struct Quiescence: Sendable, Equatable {
  @DeserializationDefault([ElementSelector]()) public var events: [ElementSelector]
  public var stillElements: ElementSelector?
  @DeserializationDefault(0.5) public var tolerance: Double
  public var window: TimeWindow
  @DeserializationDefault(3) public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?
}

extension Quiescence {
  public init(
    events: [ElementSelector] = [],
    stillElements: ElementSelector? = nil,
    tolerance: Double = 0.5,
    window: TimeWindow,
    minimumFrames: Int = 3
  ) {
    self.events = events
    self.stillElements = stillElements
    self.tolerance = tolerance
    self.window = window
    self.minimumFrames = minimumFrames
  }
}

/// Main-thread display-link callback intervals. A long interval shows the main
/// thread did not run; it is not a measurement of displayed-frame hitches.
@JSONSerializable
@JSONDeserializable
public struct CallbackGaps: Sendable, Equatable {
  public var window: TimeWindow
  public var maximumInterval: Double
  /// Also judges the interval that ends at the first frame in the window, which
  /// starts before the window and may belong to earlier work.
  public var includesPrecedingInterval: Bool?
  @DeserializationDefault(3) public var minimumFrames: Int
}

extension CallbackGaps {
  public init(
    window: TimeWindow,
    maximumInterval: Double,
    includesPrecedingInterval: Bool = false,
    minimumFrames: Int = 3
  ) {
    self.window = window
    self.maximumInterval = maximumInterval
    self.includesPrecedingInterval = includesPrecedingInterval
    self.minimumFrames = minimumFrames
  }
}

/// Element positions sampled after setting a paused animator's `fractionComplete`
/// follow the animator's progress mapping: linear when `scrubsLinearly` is true,
/// otherwise the timing curve.
@JSONSerializable
@JSONDeserializable
public struct ScrubProgress: Sendable, Equatable {
  public enum SamplePoint: String, JSONSerializable, JSONDeserializable, Sendable {
    case immediate = "frameImmediate"
    case afterFlush = "frameAfterFlush"
    case nextCommit = "frameNextCommit"
  }

  public var animator: String
  public var element: String
  public var edge: Edge
  @DeserializationDefault(ScrubProgress.SamplePoint.nextCommit) public var samplePoint: SamplePoint
  /// Cubic Bézier control points x1, y1, x2, y2 of the animator's curve.
  @DeserializationDefault(ScrubProgress.easeInOut) public var curve: [Double]
  public var tolerance: Double

  public init(
    animator: String,
    element: String,
    edge: Edge,
    samplePoint: SamplePoint = .nextCommit,
    curve: [Double] = ScrubProgress.easeInOut,
    tolerance: Double
  ) {
    self.animator = animator
    self.element = element
    self.edge = edge
    self.samplePoint = samplePoint
    self.curve = curve
    self.tolerance = tolerance
  }

  public static let easeInOut = [0.42, 0, 0.58, 1]
  public static let linear = [0, 0, 1, 1]
}

@JSONSerializable

@JSONDeserializable
public struct EventSequenceMatcher: Sendable, Equatable {
  public var name: String
  @DeserializationDefault([String: String]()) public var input: [String: String]
}

/// Events appear in this order. Other events may come between them.
@JSONSerializable
@JSONDeserializable
public struct EventSequence: Sendable, Equatable {
  public typealias Matcher = EventSequenceMatcher

  public var expected: [Matcher]
  @DeserializationDefault(TimeWindow.wholeTrace) public var window: TimeWindow
}

extension EventSequence.Matcher {
  public init(_ name: String, _ input: [String: String] = [:]) {
    self.name = name
    self.input = input
  }
}

extension EventSequence {
  public init(_ expected: [Matcher], window: TimeWindow = .wholeTrace) {
    self.expected = expected
    self.window = window
  }
}

@JSONSerializable

@JSONDeserializable
public struct IntervalDuration: Sendable, Equatable {
  public var name: String
  @DeserializationDefault(0) public var occurrence: Int
  public var maximum: Double?
  public var minimum: Double?

  public init(name: String, occurrence: Int = 0, maximum: Double? = nil, minimum: Double? = nil) {
    self.name = name
    self.occurrence = occurrence
    self.maximum = maximum
    self.minimum = minimum
  }
}

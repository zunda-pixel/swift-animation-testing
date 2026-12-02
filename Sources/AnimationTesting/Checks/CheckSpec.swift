/// A serializable set of checks to evaluate against a trace.
public struct CheckSuite: Codable, Sendable, Equatable {
  public var id: String
  public var checks: [Check]

  public init(id: String, checks: [Check]) {
    self.id = id
    self.checks = checks
  }
}

public struct Check: Codable, Sendable, Equatable {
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

  private enum CodingKeys: String, CodingKey { case id, required, requirements, type }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? true
    requirements =
      try container.decodeIfPresent(Requirements.self, forKey: .requirements) ?? .init()
    let type = try container.decode(CheckType.self, forKey: .type)
    kind = try CheckKind(type: type, decoder: decoder)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(required, forKey: .required)
    try container.encode(requirements, forKey: .requirements)
    try container.encode(kind.type, forKey: .type)
    try kind.encodePayload(to: encoder)
  }
}

/// Conditions under which a check can produce a meaningful result.
public struct Requirements: Codable, Sendable, Equatable {
  public enum Device: String, Codable, Sendable { case any, physical, simulator }
  public enum SlowAnimations: String, Codable, Sendable { case any, disabled, enabled }

  public var device: Device
  public var slowAnimations: SlowAnimations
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

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    device = try container.decodeIfPresent(Device.self, forKey: .device) ?? .any
    slowAnimations =
      try container.decodeIfPresent(SlowAnimations.self, forKey: .slowAnimations) ?? .any
    runKind = try container.decodeIfPresent(RunKind.self, forKey: .runKind)
    maximumVideoSyncError = try container.decodeIfPresent(
      Double.self,
      forKey: .maximumVideoSyncError
    )
    precondition = try container.decodeIfPresent(EventSequence.self, forKey: .precondition)
  }
}

/// The `type` value that identifies a check in suite JSON. An unknown value fails decoding.
public enum CheckType: String, Codable, Sendable, CaseIterable {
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

  init(type: CheckType, decoder: any Decoder) throws {
    switch type {
    case .relativePosition: self = try .relativePosition(.init(from: decoder))
    case .continuity: self = try .continuity(.init(from: decoder))
    case .visibility: self = try .visibility(.init(from: decoder))
    case .noOverlap: self = try .noOverlap(.init(from: decoder))
    case .finalState: self = try .finalState(.init(from: decoder))
    case .eventBudget: self = try .eventBudget(.init(from: decoder))
    case .quiescence: self = try .quiescence(.init(from: decoder))
    case .callbackGaps: self = try .callbackGaps(.init(from: decoder))
    case .intervalDuration: self = try .intervalDuration(.init(from: decoder))
    case .scrubProgress: self = try .scrubProgress(.init(from: decoder))
    case .eventSequence: self = try .eventSequence(.init(from: decoder))
    }
  }

  func encodePayload(to encoder: any Encoder) throws {
    switch self {
    case .relativePosition(let value): try value.encode(to: encoder)
    case .continuity(let value): try value.encode(to: encoder)
    case .visibility(let value): try value.encode(to: encoder)
    case .noOverlap(let value): try value.encode(to: encoder)
    case .finalState(let value): try value.encode(to: encoder)
    case .eventBudget(let value): try value.encode(to: encoder)
    case .quiescence(let value): try value.encode(to: encoder)
    case .callbackGaps(let value): try value.encode(to: encoder)
    case .intervalDuration(let value): try value.encode(to: encoder)
    case .scrubProgress(let value): try value.encode(to: encoder)
    case .eventSequence(let value): try value.encode(to: encoder)
    }
  }
}

// MARK: - Time windows

/// A point in a trace, relative to the trace bounds or to an event.
public struct TimeAnchor: Codable, Sendable, Equatable {
  public enum Reference: String, Codable, Sendable { case traceStart, traceEnd, event }

  public var reference: Reference
  public var event: String?
  public var kind: EventRecord.Kind?
  /// Zero-based occurrence. Negative values count from the last occurrence.
  public var occurrence: Int
  public var offset: Double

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

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    reference = try container.decode(Reference.self, forKey: .reference)
    event = try container.decodeIfPresent(String.self, forKey: .event)
    kind = try container.decodeIfPresent(EventRecord.Kind.self, forKey: .kind)
    occurrence = try container.decodeIfPresent(Int.self, forKey: .occurrence) ?? 0
    offset = try container.decodeIfPresent(Double.self, forKey: .offset) ?? 0
  }
}

public struct TimeWindow: Codable, Sendable, Equatable {
  public var start: TimeAnchor
  public var end: TimeAnchor

  public init(from start: TimeAnchor, to end: TimeAnchor) {
    self.start = start
    self.end = end
  }

  public static let wholeTrace = TimeWindow(from: .traceStart, to: .traceEnd)
}

/// An element ID, or a prefix ending in `*`.
public struct ElementSelector: Codable, Sendable, Equatable, ExpressibleByStringLiteral {
  public var pattern: String

  public init(_ pattern: String) { self.pattern = pattern }
  public init(stringLiteral value: String) { pattern = value }

  public init(from decoder: any Decoder) throws {
    pattern = try decoder.singleValueContainer().decode(String.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(pattern)
  }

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

public enum Edge: String, Codable, Sendable {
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

/// Keeps the distance between two edges constant, for example a title that follows its pane.
public struct RelativePosition: Codable, Sendable, Equatable {
  public enum Expected: Codable, Sendable, Equatable {
    /// The distance at the last frame in the window where both are observed.
    case final
    /// The distance at the first such frame.
    case initial
    case value(Double)
  }

  public var subject: String
  public var subjectEdge: Edge
  public var reference: String
  public var referenceEdge: Edge
  public var expected: Expected
  public var tolerance: Double
  public var window: TimeWindow
  /// Fraction of frames in the window that must observe both elements.
  public var minimumCoverage: Double
  public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?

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
public struct Continuity: Codable, Sendable, Equatable {
  public var elements: ElementSelector
  public var edge: Edge
  /// Allowed continuous speed in points per second.
  public var maximumSpeed: Double
  /// Allowed change per step regardless of elapsed time, in points.
  public var allowance: Double
  public var window: TimeWindow
  public var minimumCoverage: Double
  public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?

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
public struct Visibility: Codable, Sendable, Equatable {
  public enum Axes: String, Codable, Sendable { case both, horizontal, vertical }

  public var elements: ElementSelector
  public var window: TimeWindow
  public var minimumOpacity: Double
  /// Element that must contain the subject, or `window` for the window bounds.
  public var container: String?
  /// Axes along which containment is required; `nil` means both. Scrolling content may extend vertically.
  public var containerAxes: Axes?
  public var tolerance: Double
  /// Fraction of `notFound` observations treated as tracking failure rather than disappearance.
  public var maximumNotFoundFraction: Double
  public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?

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

public struct NoOverlap: Codable, Sendable, Equatable {
  public var elements: ElementSelector
  public var window: TimeWindow
  /// Overlap along both axes below this many points is ignored.
  public var tolerance: Double
  public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?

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

public struct ElementExpectation: Codable, Sendable, Equatable {
  public var id: String
  public var visible: Bool?
  public var frame: Rect?
  public var tolerance: Double

  public init(id: String, visible: Bool? = nil, frame: Rect? = nil, tolerance: Double = 1) {
    self.id = id
    self.visible = visible
    self.frame = frame
    self.tolerance = tolerance
  }
}

/// App state and element geometry at a point in time, typically after an interruption settles.
public struct FinalState: Codable, Sendable, Equatable {
  public var at: TimeAnchor
  /// Name of the state events to read.
  public var stateEvent: String
  public var state: [String: String]
  public var elements: [ElementExpectation]
  /// The state must be unchanged for this long before `at`, so a late completion is caught.
  public var stableFor: Double
  /// Oldest sample that can stand for the geometry at `at`; `nil` uses
  /// ``defaultMaximumSamplingGap``.
  public var maximumSampleAge: Double?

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
public struct EventBudget: Codable, Sendable, Equatable {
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

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      name: try container.decode(ElementSelector.self, forKey: .name),
      window: try container.decode(TimeWindow.self, forKey: .window),
      maximumCount: try container.decodeIfPresent(Int.self, forKey: .maximumCount),
      maximumTotalDuration: try container.decodeIfPresent(
        Double.self,
        forKey: .maximumTotalDuration
      ),
      identityKeys: try container.decodeIfPresent([String].self, forKey: .identityKeys),
      maximumDuplicates: try container.decodeIfPresent(Int.self, forKey: .maximumDuplicates),
      minimumCount: try container.decodeIfPresent(Int.self, forKey: .minimumCount) ?? 0
    )
    if let problem = invalidLimit {
      throw DecodingError.dataCorruptedError(
        forKey: problem,
        in: container,
        debugDescription: "\(problem.stringValue) must not be negative."
      )
    }
  }

  enum CodingKeys: String, CodingKey {
    case name, window, maximumCount, maximumTotalDuration, identityKeys, maximumDuplicates
    case minimumCount
  }

  /// The first limit that is negative, which no amount of work can satisfy.
  var invalidLimit: CodingKeys? {
    if let maximumCount, maximumCount < 0 { return .maximumCount }
    if let maximumTotalDuration, maximumTotalDuration < 0 { return .maximumTotalDuration }
    if let maximumDuplicates, maximumDuplicates < 0 { return .maximumDuplicates }
    if minimumCount < 0 { return .minimumCount }
    return nil
  }
}

/// Nothing named runs, and nothing tracked moves, inside the window.
public struct Quiescence: Codable, Sendable, Equatable {
  public var events: [ElementSelector]
  public var stillElements: ElementSelector?
  public var tolerance: Double
  public var window: TimeWindow
  public var minimumFrames: Int

  /// Longest interval without a sample inside the window that still counts as observed;
  /// `nil` uses ``defaultMaximumSamplingGap``.
  public var maximumSamplingGap: Double?
  /// Longest time from the window start to its first sample; `nil` uses
  /// ``defaultMaximumSamplingGap``. Work that blocks the main thread as a transition
  /// starts delays the first sample, so it is judged separately from interior gaps.
  public var maximumLeadingGap: Double?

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
public struct CallbackGaps: Codable, Sendable, Equatable {
  public var window: TimeWindow
  public var maximumInterval: Double
  /// Also judges the interval that ends at the first frame in the window, which
  /// starts before the window and may belong to earlier work.
  public var includesPrecedingInterval: Bool?
  public var minimumFrames: Int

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
public struct ScrubProgress: Codable, Sendable, Equatable {
  public enum SamplePoint: String, Codable, Sendable {
    case immediate = "frameImmediate"
    case afterFlush = "frameAfterFlush"
    case nextCommit = "frameNextCommit"
  }

  public var animator: String
  public var element: String
  public var edge: Edge
  public var samplePoint: SamplePoint
  /// Cubic Bézier control points x1, y1, x2, y2 of the animator's curve.
  public var curve: [Double]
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

/// Events appear in this order. Other events may come between them.
public struct EventSequence: Codable, Sendable, Equatable {
  public struct Matcher: Codable, Sendable, Equatable {
    public var name: String
    public var input: [String: String]

    public init(_ name: String, _ input: [String: String] = [:]) {
      self.name = name
      self.input = input
    }
  }

  public var expected: [Matcher]
  public var window: TimeWindow

  public init(_ expected: [Matcher], window: TimeWindow = .wholeTrace) {
    self.expected = expected
    self.window = window
  }
}

public struct IntervalDuration: Codable, Sendable, Equatable {
  public var name: String
  public var occurrence: Int
  public var maximum: Double?
  public var minimum: Double?

  public init(name: String, occurrence: Int = 0, maximum: Double? = nil, minimum: Double? = nil) {
    self.name = name
    self.occurrence = occurrence
    self.maximum = maximum
    self.minimum = minimum
  }
}

// MARK: Decoding with the initializers' defaults

extension KeyedDecodingContainer {
  /// The value for `key`, or `value` when the key is absent.
  fileprivate func decode<T: Decodable>(_ key: Key, default value: @autoclosure () -> T) throws -> T
  {
    try decodeIfPresent(T.self, forKey: key) ?? value()
  }
}

extension RelativePosition {
  enum CodingKeys: String, CodingKey {
    case subject, subjectEdge, reference, referenceEdge, expected, tolerance, window,
      minimumCoverage, minimumFrames, maximumSamplingGap, maximumLeadingGap
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    subject = try values.decode(String.self, forKey: .subject)
    subjectEdge = try values.decode(Edge.self, forKey: .subjectEdge)
    reference = try values.decode(String.self, forKey: .reference)
    referenceEdge = try values.decode(Edge.self, forKey: .referenceEdge)
    expected = try values.decode(.expected, default: .final)
    tolerance = try values.decode(Double.self, forKey: .tolerance)
    window = try values.decode(TimeWindow.self, forKey: .window)
    minimumCoverage = try values.decode(.minimumCoverage, default: 0.9)
    minimumFrames = try values.decode(.minimumFrames, default: 3)
    maximumSamplingGap = try values.decodeIfPresent(Double.self, forKey: .maximumSamplingGap)
    maximumLeadingGap = try values.decodeIfPresent(Double.self, forKey: .maximumLeadingGap)
  }
}

extension Continuity {
  enum CodingKeys: String, CodingKey {
    case elements, edge, maximumSpeed, allowance, window, minimumCoverage, minimumFrames,
      maximumSamplingGap, maximumLeadingGap
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    elements = try values.decode(ElementSelector.self, forKey: .elements)
    edge = try values.decode(Edge.self, forKey: .edge)
    maximumSpeed = try values.decode(Double.self, forKey: .maximumSpeed)
    allowance = try values.decode(Double.self, forKey: .allowance)
    window = try values.decode(TimeWindow.self, forKey: .window)
    minimumCoverage = try values.decode(.minimumCoverage, default: 0.9)
    minimumFrames = try values.decode(.minimumFrames, default: 3)
    maximumSamplingGap = try values.decodeIfPresent(Double.self, forKey: .maximumSamplingGap)
    maximumLeadingGap = try values.decodeIfPresent(Double.self, forKey: .maximumLeadingGap)
  }
}

extension Visibility {
  enum CodingKeys: String, CodingKey {
    case elements, window, minimumOpacity, container, containerAxes, tolerance,
      maximumNotFoundFraction, minimumFrames, maximumSamplingGap, maximumLeadingGap
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    elements = try values.decode(ElementSelector.self, forKey: .elements)
    window = try values.decode(TimeWindow.self, forKey: .window)
    minimumOpacity = try values.decode(.minimumOpacity, default: 0.99)
    self.container = try values.decodeIfPresent(String.self, forKey: .container)
    containerAxes = try values.decodeIfPresent(Axes.self, forKey: .containerAxes)
    tolerance = try values.decode(.tolerance, default: 0.5)
    maximumNotFoundFraction = try values.decode(.maximumNotFoundFraction, default: 0.1)
    minimumFrames = try values.decode(.minimumFrames, default: 3)
    maximumSamplingGap = try values.decodeIfPresent(Double.self, forKey: .maximumSamplingGap)
    maximumLeadingGap = try values.decodeIfPresent(Double.self, forKey: .maximumLeadingGap)
  }
}

extension NoOverlap {
  enum CodingKeys: String, CodingKey {
    case elements, window, tolerance, minimumFrames, maximumSamplingGap, maximumLeadingGap
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    elements = try values.decode(ElementSelector.self, forKey: .elements)
    window = try values.decode(TimeWindow.self, forKey: .window)
    tolerance = try values.decode(.tolerance, default: 0.5)
    minimumFrames = try values.decode(.minimumFrames, default: 3)
    maximumSamplingGap = try values.decodeIfPresent(Double.self, forKey: .maximumSamplingGap)
    maximumLeadingGap = try values.decodeIfPresent(Double.self, forKey: .maximumLeadingGap)
  }
}

extension ElementExpectation {
  enum CodingKeys: String, CodingKey {
    case id, visible, frame, tolerance
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    visible = try values.decodeIfPresent(Bool.self, forKey: .visible)
    frame = try values.decodeIfPresent(Rect.self, forKey: .frame)
    tolerance = try values.decode(.tolerance, default: 1)
  }
}

extension FinalState {
  enum CodingKeys: String, CodingKey {
    case at, stateEvent, state, elements, stableFor, maximumSampleAge
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    at = try values.decode(TimeAnchor.self, forKey: .at)
    stateEvent = try values.decode(.stateEvent, default: "state")
    state = try values.decode(.state, default: [:])
    elements = try values.decode(.elements, default: [])
    stableFor = try values.decode(.stableFor, default: 0)
    maximumSampleAge = try values.decodeIfPresent(Double.self, forKey: .maximumSampleAge)
  }
}

extension Quiescence {
  enum CodingKeys: String, CodingKey {
    case events, stillElements, tolerance, window, minimumFrames, maximumSamplingGap,
      maximumLeadingGap
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    events = try values.decode(.events, default: [])
    stillElements = try values.decodeIfPresent(ElementSelector.self, forKey: .stillElements)
    tolerance = try values.decode(.tolerance, default: 0.5)
    window = try values.decode(TimeWindow.self, forKey: .window)
    minimumFrames = try values.decode(.minimumFrames, default: 3)
    maximumSamplingGap = try values.decodeIfPresent(Double.self, forKey: .maximumSamplingGap)
    maximumLeadingGap = try values.decodeIfPresent(Double.self, forKey: .maximumLeadingGap)
  }
}

extension CallbackGaps {
  enum CodingKeys: String, CodingKey {
    case window, maximumInterval, includesPrecedingInterval, minimumFrames
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    window = try values.decode(TimeWindow.self, forKey: .window)
    maximumInterval = try values.decode(Double.self, forKey: .maximumInterval)
    includesPrecedingInterval = try values.decodeIfPresent(
      Bool.self,
      forKey: .includesPrecedingInterval
    )
    minimumFrames = try values.decode(.minimumFrames, default: 3)
  }
}

extension ScrubProgress {
  enum CodingKeys: String, CodingKey {
    case animator, element, edge, samplePoint, curve, tolerance
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    animator = try values.decode(String.self, forKey: .animator)
    element = try values.decode(String.self, forKey: .element)
    edge = try values.decode(Edge.self, forKey: .edge)
    samplePoint = try values.decode(.samplePoint, default: .nextCommit)
    curve = try values.decode(.curve, default: ScrubProgress.easeInOut)
    tolerance = try values.decode(Double.self, forKey: .tolerance)
  }
}

extension IntervalDuration {
  enum CodingKeys: String, CodingKey {
    case name, occurrence, maximum, minimum
  }

  /// Omitted keys take the same defaults as the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    name = try values.decode(String.self, forKey: .name)
    occurrence = try values.decode(.occurrence, default: 0)
    maximum = try values.decodeIfPresent(Double.self, forKey: .maximum)
    minimum = try values.decodeIfPresent(Double.self, forKey: .minimum)
  }
}

extension EventSequence.Matcher {
  enum CodingKeys: String, CodingKey {
    case name, input
  }

  /// An omitted `input` matches any input, as with the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    name = try values.decode(String.self, forKey: .name)
    input = try values.decode(.input, default: [:])
  }
}

extension EventSequence {
  enum CodingKeys: String, CodingKey {
    case expected, window
  }

  /// An omitted `window` covers the whole trace, as with the initializer.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    expected = try values.decode([Matcher].self, forKey: .expected)
    window = try values.decode(.window, default: .wholeTrace)
  }
}

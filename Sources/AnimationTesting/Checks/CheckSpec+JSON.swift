public import NewCodable

// MARK: - Check

/// The fields a check stores beside its payload. Omitted fields take the initializer's defaults.
@JSONCodable
struct CheckHeader {
  var id: String
  @CodableDefault(true) var required: Bool
  @CodableDefault(Requirements()) var requirements: Requirements
  var type: CheckType
}

/// A check is one JSON object: its header fields and its payload's fields side by side,
/// identified by `type`.
extension Check: JSONEncodable {
  public func encode(to encoder: inout JSONDirectEncoder) throws(CodingError.Encoding) {
    let header = CheckHeader(
      id: id,
      required: required,
      requirements: requirements,
      type: kind.type
    )
    let fields = try JSONFields.of(header) + kind.payloadFields()
    try encoder.encode(JSONPrimitive.dictionary(fields))
  }
}

extension Check: JSONDecodable {
  public static func decode(
    from decoder: inout some JSONDecoderProtocol & ~Escapable
  ) throws(CodingError.Decoding) -> Check {
    let object = try decoder.decode(JSONPrimitive.self)
    let header = try JSONFields.decode(CheckHeader.self, from: object)
    let kind = try CheckKind(type: header.type, object: object)
    return Check(header.id, required: header.required, requirements: header.requirements, kind)
  }
}

extension CheckKind {
  init(type: CheckType, object: JSONPrimitive) throws(CodingError.Decoding) {
    self =
      switch type {
      case .relativePosition: .relativePosition(try JSONFields.decode(from: object))
      case .continuity: .continuity(try JSONFields.decode(from: object))
      case .visibility: .visibility(try JSONFields.decode(from: object))
      case .noOverlap: .noOverlap(try JSONFields.decode(from: object))
      case .finalState: .finalState(try JSONFields.decode(from: object))
      case .eventBudget: .eventBudget(try JSONFields.decode(from: object))
      case .quiescence: .quiescence(try JSONFields.decode(from: object))
      case .callbackGaps: .callbackGaps(try JSONFields.decode(from: object))
      case .intervalDuration: .intervalDuration(try JSONFields.decode(from: object))
      case .scrubProgress: .scrubProgress(try JSONFields.decode(from: object))
      case .eventSequence: .eventSequence(try JSONFields.decode(from: object))
      }
  }

  func payloadFields() throws(CodingError.Encoding) -> [(key: String, value: JSONPrimitive)] {
    switch self {
    case .relativePosition(let value): try JSONFields.of(value)
    case .continuity(let value): try JSONFields.of(value)
    case .visibility(let value): try JSONFields.of(value)
    case .noOverlap(let value): try JSONFields.of(value)
    case .finalState(let value): try JSONFields.of(value)
    case .eventBudget(let value): try JSONFields.of(value)
    case .quiescence(let value): try JSONFields.of(value)
    case .callbackGaps(let value): try JSONFields.of(value)
    case .intervalDuration(let value): try JSONFields.of(value)
    case .scrubProgress(let value): try JSONFields.of(value)
    case .eventSequence(let value): try JSONFields.of(value)
    }
  }
}

/// Moves values between their encoded form and an in-memory JSON object, so fields from
/// several values can share one object.
enum JSONFields {
  static func of(
    _ value: some JSONEncodable
  ) throws(CodingError.Encoding) -> [(key: String, value: JSONPrimitive)] {
    let primitive = try NewJSONEncoder().encode(value) { bytes throws(CodingError.Encoding) in
      do {
        return try NewJSONDecoder().decode(JSONPrimitive.self, from: bytes)
      } catch {
        throw CodingError.invalidEncodedValue(valueDescription: String(describing: error))
      }
    }
    guard case .dictionary(let fields) = primitive else {
      throw CodingError.invalidEncodedValue(valueDescription: "\(type(of: value)) is not an object")
    }
    return fields
  }

  static func decode<T: JSONDecodable>(
    _ type: T.Type = T.self,
    from object: JSONPrimitive
  ) throws(CodingError.Decoding) -> T {
    var decoder = JSONPrimitiveDecoder(value: object)
    return try T.decode(from: &decoder)
  }
}

// MARK: - Element selector

/// A selector is stored as its pattern string.
extension ElementSelector: JSONEncodable {
  public func encode(to encoder: inout JSONDirectEncoder) throws(CodingError.Encoding) {
    try encoder.encode(pattern)
  }
}

extension ElementSelector: JSONDecodable {
  public static func decode(
    from decoder: inout some JSONDecoderProtocol & ~Escapable
  ) throws(CodingError.Decoding) -> ElementSelector {
    ElementSelector(try decoder.decode(String.self))
  }
}

// MARK: - Event budget

/// The stored fields of an event budget, read before its limits are validated.
@JSONDecodable
struct EventBudgetFields {
  var name: ElementSelector
  var window: TimeWindow
  var maximumCount: Int?
  var maximumTotalDuration: Double?
  var identityKeys: [String]?
  var maximumDuplicates: Int?
  @CodableDefault(0) var minimumCount: Int
}

/// Decoding rejects a negative limit, which no amount of work can satisfy.
extension EventBudget: JSONDecodable {
  public static func decode(
    from decoder: inout some JSONDecoderProtocol & ~Escapable
  ) throws(CodingError.Decoding) -> EventBudget {
    let fields = try decoder.decode(EventBudgetFields.self)
    let budget = EventBudget(
      name: fields.name,
      window: fields.window,
      maximumCount: fields.maximumCount,
      maximumTotalDuration: fields.maximumTotalDuration,
      identityKeys: fields.identityKeys,
      maximumDuplicates: fields.maximumDuplicates,
      minimumCount: fields.minimumCount
    )
    if let problem = budget.invalidLimit {
      throw CodingError.dataCorrupted(debugDescription: "\(problem) must not be negative.")
    }
    return budget
  }
}

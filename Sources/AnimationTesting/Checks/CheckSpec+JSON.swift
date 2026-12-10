public import Serialization
public import SerializationJSON

// MARK: - Check

/// The fields a check stores beside its payload. Omitted fields take the initializer's defaults.
@JSONSerializable
@JSONDeserializable
struct CheckHeader {
  var id: String
  @DeserializationDefault(true) var required: Bool
  @DeserializationDefault(Requirements()) var requirements: Requirements
  var type: CheckType
}

/// A check is one JSON object: its header fields and its payload's fields side by side,
/// identified by `type`.
extension Check: JSONSerializable {
  public func serialize<S: JSONSerializerProtocol & ~Copyable & ~Escapable>(
    to serializer: consuming S
  ) throws(SerializationError) {
    let header = CheckHeader(
      id: id,
      required: required,
      requirements: requirements,
      type: kind.type
    )
    let fields = try JSONFields.of(header) + kind.payloadFields()
    try serializer.serialize(JSONPrimitive.dictionary(fields))
  }
}

extension Check: JSONDeserializable {
  public static func deserialize<D: JSONDeserializerProtocol & ~Copyable & ~Escapable>(
    from deserializer: consuming D
  ) throws(DeserializationError) -> Check {
    let object = try deserializer.deserialize(JSONPrimitive.self)
    let header = try JSONFields.decode(CheckHeader.self, from: object)
    let kind = try CheckKind(type: header.type, object: object)
    return Check(header.id, required: header.required, requirements: header.requirements, kind)
  }
}

extension CheckKind {
  init(type: CheckType, object: JSONPrimitive) throws(DeserializationError) {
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

  func payloadFields() throws(SerializationError) -> [(key: String, value: JSONPrimitive)] {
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
    _ value: some JSONSerializable
  ) throws(SerializationError) -> [(key: String, value: JSONPrimitive)] {
    let primitive = try JSONSerializer().serialize(value) { bytes throws(SerializationError) in
      do {
        return try JSONDeserializer().deserialize(JSONPrimitive.self, from: bytes)
      } catch {
        throw SerializationError.invalidSerializedValue(valueDescription: String(describing: error))
      }
    }
    guard case .dictionary(let fields) = primitive else {
      throw SerializationError.invalidSerializedValue(
        valueDescription: "\(type(of: value)) is not an object"
      )
    }
    return fields
  }

  static func decode<T: JSONDeserializable>(
    _ type: T.Type = T.self,
    from object: JSONPrimitive
  ) throws(DeserializationError) -> T {
    try T.deserialize(from: JSONPrimitiveDeserializer(value: object))
  }
}

// MARK: - Element selector

/// A selector is stored as its pattern string.
extension ElementSelector: JSONSerializable {
  public func serialize<S: JSONSerializerProtocol & ~Copyable & ~Escapable>(
    to serializer: consuming S
  ) throws(SerializationError) {
    try serializer.serialize(pattern)
  }
}

extension ElementSelector: JSONDeserializable {
  public static func deserialize<D: JSONDeserializerProtocol & ~Copyable & ~Escapable>(
    from deserializer: consuming D
  ) throws(DeserializationError) -> ElementSelector {
    ElementSelector(try deserializer.deserialize(String.self))
  }
}

// MARK: - Event budget

/// The stored fields of an event budget, read before its limits are validated.
@JSONDeserializable
struct EventBudgetFields {
  var name: ElementSelector
  var window: TimeWindow
  var maximumCount: Int?
  var maximumTotalDuration: Double?
  var identityKeys: [String]?
  var maximumDuplicates: Int?
  @DeserializationDefault(0) var minimumCount: Int
}

/// Decoding rejects a negative limit, which no amount of work can satisfy.
extension EventBudget: JSONDeserializable {
  public static func deserialize<D: JSONDeserializerProtocol & ~Copyable & ~Escapable>(
    from deserializer: consuming D
  ) throws(DeserializationError) -> EventBudget {
    let fields = try deserializer.deserialize(EventBudgetFields.self)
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
      throw DeserializationError.dataCorrupted(debugDescription: "\(problem) must not be negative.")
    }
    return budget
  }
}

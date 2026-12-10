public import Foundation
public import Serialization
public import SerializationJSON

extension JSONSerializer {
  /// Serializes `value` as JSON data.
  ///
  /// Traces, suites and reports are written with the default, compact options:
  /// swift-serialization stops the process when it pretty-prints an empty array or object.
  public func serialize(_ value: some JSONSerializable) throws(SerializationError) -> Data {
    try serialize(value) { bytes in
      bytes.withUnsafeBytes { unsafe Data($0) }
    }
  }
}

extension JSONDeserializer {
  /// Deserializes a value of `type` from JSON data.
  public func deserialize<T: JSONDeserializable>(
    _ type: T.Type,
    from data: Data
  ) throws(DeserializationError) -> T {
    try deserialize(type, from: data.bytes)
  }
}

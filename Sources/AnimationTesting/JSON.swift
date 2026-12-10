public import Foundation
public import SerializationJSON

/// Reads and writes the JSON files that traces, suites and reports are stored in.
public enum JSON {
  /// Encodes `value` as compact JSON. swift-serialization stops the process when it indents
  /// an empty array or object, and traces contain both.
  public static func encode(_ value: some JSONSerializable) throws -> Data {
    try JSONSerializer().serialize(value) { bytes in
      bytes.withUnsafeBytes { unsafe Data($0) }
    }
  }

  public static func decode<T: JSONDeserializable>(_ type: T.Type, from data: Data) throws -> T {
    try JSONDeserializer().deserialize(type, from: data.bytes)
  }
}

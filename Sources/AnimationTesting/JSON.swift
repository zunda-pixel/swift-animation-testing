public import Foundation
public import NewCodable

/// Reads and writes the JSON files that traces, suites and reports are stored in.
public enum JSON {
  /// Encodes `value` as compact JSON. swift-serialization 0.0.1 stops the process when it
  /// indents an empty array or object, and traces contain both.
  public static func encode(_ value: some JSONEncodable) throws -> Data {
    try NewJSONEncoder().encode(value) { bytes in
      bytes.withUnsafeBytes { unsafe Data($0) }
    }
  }

  public static func decode<T: JSONDecodable>(_ type: T.Type, from data: Data) throws -> T {
    try NewJSONDecoder().decode(type, from: data.bytes)
  }
}

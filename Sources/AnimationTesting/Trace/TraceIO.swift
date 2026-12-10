public import Foundation
internal import Serialization
public import SerializationJSON

public enum TraceError: Error, Equatable, CustomStringConvertible {
  case unsupportedFormatVersion(Int)
  case malformed(String)

  public var description: String {
    switch self {
    case .unsupportedFormatVersion(let version):
      "Trace format version \(version) is not supported. This build reads version \(AnimationTrace.currentFormatVersion)."
    case .malformed(let detail):
      "The trace is malformed: \(detail)"
    }
  }
}

extension AnimationTrace {
  @JSONDeserializable
  struct VersionProbe { var formatVersion: Int }

  public func encoded() throws -> Data {
    try JSONSerializer().serialize(self)
  }

  public static func decode(_ data: Data) throws -> AnimationTrace {
    let version: Int
    do {
      version = try JSONDeserializer().deserialize(VersionProbe.self, from: data).formatVersion
    } catch {
      throw TraceError.malformed("missing formatVersion")
    }
    guard version == currentFormatVersion else {
      throw TraceError.unsupportedFormatVersion(version)
    }
    do {
      return try JSONDeserializer().deserialize(AnimationTrace.self, from: data)
    } catch {
      throw TraceError.malformed(String(describing: error))
    }
  }

  public func write(to url: URL) throws {
    try encoded().write(to: url, options: .atomic)
  }

  public static func read(from url: URL) throws -> AnimationTrace {
    try decode(Data(contentsOf: url))
  }
}

public import Foundation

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
    private struct VersionProbe: Decodable { var formatVersion: Int }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> AnimationTrace {
        let decoder = JSONDecoder()
        let version: Int
        do {
            version = try decoder.decode(VersionProbe.self, from: data).formatVersion
        } catch {
            throw TraceError.malformed("missing formatVersion")
        }
        guard version == currentFormatVersion else { throw TraceError.unsupportedFormatVersion(version) }
        do {
            return try decoder.decode(AnimationTrace.self, from: data)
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

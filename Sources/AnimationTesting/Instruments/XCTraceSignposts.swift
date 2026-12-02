internal import Algorithms
public import Foundation

/// A signpost row read from `xctrace export` of the `os-signpost` table.
public struct XCTraceSignpost: Codable, Sendable, Equatable {
    /// Nanoseconds since the start of the Instruments run.
    public var time: UInt64
    /// `Event`, `Begin` or `End`.
    public var eventType: String
    public var identifier: String
    public var name: String
    public var subsystem: String
    public var category: String
    public var message: String
    public var process: String

    public init(
        time: UInt64,
        eventType: String,
        identifier: String,
        name: String,
        subsystem: String,
        category: String,
        message: String,
        process: String
    ) {
        self.time = time
        self.eventType = eventType
        self.identifier = identifier
        self.name = name
        self.subsystem = subsystem
        self.category = category
        self.message = message
        self.process = process
    }
}

public struct XCTraceInterval: Codable, Sendable, Equatable {
    public var name: String
    public var message: String
    public var start: UInt64
    public var duration: UInt64

    public init(name: String, message: String, start: UInt64, duration: UInt64) {
        self.name = name
        self.message = message
        self.start = start
        self.duration = duration
    }
}

/// Reads signposts from the XML that `xcrun xctrace export --xpath` produces for
/// the `os-signpost` schema. Instruments deduplicates repeated values with
/// `id` and `ref` attributes, which this parser resolves.
public enum XCTraceSignposts {
    public static let xpath = #"/trace-toc/run[@number="1"]/data/table[@schema="os-signpost"]"#

    public static func parse(_ data: Data) throws -> [XCTraceSignpost] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        // XMLParser holds its delegate unowned; `delegate` outlives parsing.
        unsafe parser.delegate = delegate
        guard parser.parse() else {
            throw TraceError.malformed(
                "xctrace export XML: \(parser.parserError.map(String.init(describing:)) ?? "unknown error")"
            )
        }
        return delegate.rows
    }

    /// Pairs `Begin` and `End` rows by name and identifier.
    public static func intervals(_ signposts: [XCTraceSignpost]) -> [XCTraceInterval] {
        var open: [String: XCTraceSignpost] = [:]
        var intervals: [XCTraceInterval] = []
        for signpost in signposts.sorted(by: { $0.time < $1.time }) {
            // Signpost identifiers are unique only within a process.
            let key = "\(signpost.process)|\(signpost.subsystem)|\(signpost.name)|\(signpost.identifier)"
            if signpost.eventType == "Begin" {
                open[key] = signpost
            } else if signpost.eventType == "End", let begin = open.removeValue(forKey: key) {
                intervals.append(
                    XCTraceInterval(
                        name: begin.name,
                        message: begin.message,
                        start: begin.time,
                        duration: signpost.time - begin.time
                    )
                )
            }
        }
        return intervals
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        private static let columns = [
            "time", "thread", "process", "event-type", "scope", "identifier", "name", "format-string", "backtrace",
            "subsystem", "category", "message",
        ]

        var rows: [XCTraceSignpost] = []
        private var values: [String: (text: String, fmt: String)] = [:]
        private var depth = 0
        private var rowDepth: Int?
        private var columnIndex = 0
        private var current: [String: (text: String, fmt: String)] = [:]
        private var stack: [(id: String?, fmt: String, text: String, column: String?)] = []

        func parser(
            _ parser: XMLParser,
            didStartElement name: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            depth += 1
            if name == "row" {
                rowDepth = depth
                columnIndex = 0
                current = [:]
                return
            }
            guard let rowDepth else { return }
            var column: String?
            if depth == rowDepth + 1 {
                column = columnIndex < Self.columns.count ? Self.columns[columnIndex] : nil
                columnIndex += 1
            }
            if let ref = attributes["ref"] {
                if let column, let value = values[ref] { current[column] = value }
                stack.append((nil, "", "", nil))
                return
            }
            stack.append((attributes["id"], attributes["fmt"] ?? "", "", column))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard !stack.isEmpty else { return }
            stack[stack.count - 1].text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { depth -= 1 }
            if name == "row" {
                rowDepth = nil
                let value = { (column: String) in self.current[column]?.text ?? "" }
                let fmt = { (column: String) in self.current[column]?.fmt ?? "" }
                rows.append(
                    XCTraceSignpost(
                        time: UInt64(value("time")) ?? 0,
                        eventType: value("event-type"),
                        identifier: value("identifier"),
                        name: value("name"),
                        subsystem: value("subsystem"),
                        category: value("category"),
                        message: fmt("message"),
                        process: fmt("process")
                    )
                )
                return
            }
            guard rowDepth != nil, let element = stack.popLast() else { return }
            let entry = (text: String(element.text.trimming(while: \.isWhitespace)), fmt: element.fmt)
            if let id = element.id { values[id] = entry }
            if let column = element.column { current[column] = entry }
        }
    }
}

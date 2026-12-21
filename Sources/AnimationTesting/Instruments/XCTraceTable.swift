internal import Algorithms
public import Foundation

/// A table exported with `xcrun xctrace export --xpath`, with Instruments' `id` and
/// `ref` deduplication resolved. Each cell holds the display value (`fmt`) and the raw text.
public struct XCTraceTable: Sendable, Equatable {
  public struct Cell: Sendable, Equatable {
    public var display: String
    public var raw: String
  }

  public var schema: String
  public var columns: [String]
  public var rows: [[String: Cell]]

  public static func xpath(schema: String, run: Int = 1) -> String {
    #"/trace-toc/run[@number="\#(run)"]/data/table[@schema="\#(schema)"]"#
  }

  public static func parse(_ data: Data) throws -> XCTraceTable {
    let delegate = Delegate()
    let parser = XMLParser(data: data)
    // XMLParser holds its delegate unowned; `delegate` outlives parsing.
    unsafe parser.delegate = delegate
    guard parser.parse() else {
      throw TraceError.malformed(
        "xctrace export XML: \(parser.parserError.map(String.init(describing:)) ?? "unknown error")"
      )
    }
    return XCTraceTable(schema: delegate.schema, columns: delegate.columns, rows: delegate.rows)
  }

  /// A time cell's raw value in seconds since the start of the recording.
  public static func seconds(_ cell: Cell?) -> Double? {
    cell.flatMap { UInt64($0.raw) }.map { Double($0) / 1_000_000_000 }
  }

  private final class Delegate: NSObject, XMLParserDelegate {
    var schema = ""
    var columns: [String] = []
    var rows: [[String: Cell]] = []
    private var values: [String: Cell] = [:]
    private var inMnemonic = false
    private var mnemonic = ""
    private var depth = 0
    private var rowDepth: Int?
    private var columnIndex = 0
    private var current: [String: Cell] = [:]
    private var stack: [(id: String?, fmt: String, text: String, column: String?)] = []

    func parser(
      _ parser: XMLParser,
      didStartElement name: String,
      namespaceURI: String?,
      qualifiedName: String?,
      attributes: [String: String] = [:]
    ) {
      depth += 1
      if name == "schema" { schema = attributes["name"] ?? "" }
      if name == "mnemonic" {
        inMnemonic = true
        mnemonic = ""
        return
      }
      if name == "row" {
        rowDepth = depth
        columnIndex = 0
        current = [:]
        return
      }
      guard let rowDepth else { return }
      var column: String?
      if depth == rowDepth + 1 {
        column = columnIndex < columns.count ? columns[columnIndex] : nil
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
      if inMnemonic {
        mnemonic += string
      } else if !stack.isEmpty {
        stack[stack.count - 1].text += string
      }
    }

    func parser(
      _ parser: XMLParser,
      didEndElement name: String,
      namespaceURI: String?,
      qualifiedName: String?
    ) {
      defer { depth -= 1 }
      if name == "mnemonic" {
        inMnemonic = false
        columns.append(mnemonic)
        return
      }
      if name == "row" {
        rowDepth = nil
        rows.append(current)
        return
      }
      guard rowDepth != nil, let element = stack.popLast() else { return }
      let cell = Cell(
        display: element.fmt,
        raw: String(element.text.trimming(while: \.isWhitespace))
      )
      if let id = element.id { values[id] = cell }
      if let column = element.column { current[column] = cell }
    }
  }
}

public enum InstrumentsImportError: Error, Equatable, CustomStringConvertible {
  case anchorMissing(String)
  case ambiguousEarlierImports(sources: [String])
  case ambiguousAnchor(anchor: String, trace: Int, recording: Int)

  public var description: String {
    switch self {
    case .anchorMissing(let detail):
      "Cannot align the Instruments recording with the trace: \(detail)"
    case .ambiguousEarlierImports(let sources):
      "The trace has rows from earlier imports without a source (\(sources.joined(separator: ", "))), so the rows of this recording cannot be told apart. Import into a trace without those imports."
    case .ambiguousAnchor(let anchor, let trace, let recording):
      "The trace has \(trace) \(anchor) begins but the Instruments recording has \(recording), so the same occurrence cannot be paired by position. Choose the recording's occurrence explicitly."
    }
  }
}

/// Merges Instruments findings into a trace as events, aligned on a signpost interval
/// that both recordings contain.
///
/// The probe records an interval's begin right after emitting its signpost, so the two
/// clocks are aligned to within the time between those calls.
public enum InstrumentsImport {
  /// The name of the event that records an import. It sits outside the `instruments.`
  /// namespace so that checks selecting `instruments.*` see only the imported rows.
  public static let marker = "import.instruments"
  /// The marker's name in traces written before it left the `instruments.` namespace.
  static let legacyMarker = "instruments.imported"

  static func isMarker(_ event: EventRecord) -> Bool {
    event.name == marker || event.name == legacyMarker
  }

  public static func merge(
    into trace: AnimationTrace,
    signposts: [XCTraceSignpost],
    tables: [XCTraceTable],
    anchor: String,
    occurrence: Int = 0,
    recordingOccurrence: Int? = nil,
    process: String? = nil,
    source: String
  ) throws -> AnimationTrace {
    let traceBegins = trace.events.filter { $0.name == anchor && $0.kind == .begin }
    // With a process filter, the anchor must come from that process too.
    let recordedBegins = signposts.filter {
      $0.name == anchor && $0.eventType == "Begin" && (process.map($0.process.hasPrefix) ?? true)
    }
    .sorted { $0.time < $1.time }
    guard traceBegins.indices.contains(occurrence) else {
      throw InstrumentsImportError.anchorMissing("the trace has no \(anchor) begin #\(occurrence)")
    }
    // Instruments can record anchors the probe did not, such as ones before it attached, so
    // positions pair the same interval only when both recordings hold the same number.
    if recordingOccurrence == nil, recordedBegins.count != traceBegins.count {
      throw InstrumentsImportError.ambiguousAnchor(
        anchor: anchor,
        trace: traceBegins.count,
        recording: recordedBegins.count
      )
    }
    let recorded = recordingOccurrence ?? occurrence
    guard recordedBegins.indices.contains(recorded) else {
      throw InstrumentsImportError.anchorMissing(
        "the Instruments recording has no \(anchor) begin signpost #\(recorded)"
      )
    }
    let offset =
      traceBegins[occurrence].time - Double(recordedBegins[recorded].time) / 1_000_000_000
    var merged = trace
    // Importing the same recording again replaces its earlier rows instead of adding them twice.
    let importedBefore = trace.events.contains {
      isMarker($0) && $0.input["source"] == source
    }
    // Rows from imports that predate the source field can be removed only when they all
    // came from this recording.
    let earlierSources = Array(
      Set(
        trace.events.filter(isMarker).compactMap { $0.input["source"] }
      )
    ).sorted()
    let hasSourcelessRows = trace.events.contains {
      $0.name.hasPrefix("instruments.") && !isMarker($0) && $0.input["source"] == nil
    }
    // A marker without a source came from an import that predates the field, so its rows
    // cannot be told apart from this recording's either.
    let hasSourcelessMarker = trace.events.contains { isMarker($0) && $0.input["source"] == nil }
    if importedBefore, hasSourcelessRows, earlierSources.count > 1 || hasSourcelessMarker {
      throw InstrumentsImportError.ambiguousEarlierImports(
        sources: earlierSources + (hasSourcelessMarker ? ["an import without a source"] : [])
      )
    }
    merged.events.removeAll { event in
      (event.name.hasPrefix("instruments.") || isMarker(event))
        && (event.input["source"] == source || (importedBefore && event.input["source"] == nil))
    }
    merged.artifacts.removeAll { $0.kind == "instruments" && $0.path == source }
    var imported: [EventRecord] = []
    // Rows outside the scenario would move the trace end and belong to other work.
    // The recording's own end; rows from earlier imports do not move it.
    let traceEnd = trace.recordingEnd(includingImported: false)
    var outside = 0
    for table in tables {
      for row in table.rows {
        guard let start = XCTraceTable.seconds(row["start"]) else { continue }
        // Keep the app's rows when the table covers several processes.
        // A row without a process cell cannot be attributed to the app.
        if let process, row["process"]?.display.hasPrefix(process) != true { continue }
        let recordedDuration = XCTraceTable.seconds(row["duration"])
        var time = start + offset
        var duration = recordedDuration
        // Rows that start after the scenario, or end before it, belong to other work.
        // A row that starts earlier without a known duration stays at its own time, so
        // checks see that it may have reached into the scenario.
        let endsBeforeTrace = recordedDuration.map { time + $0 <= 0 } ?? false
        guard time <= traceEnd, time >= 0 || !endsBeforeTrace else {
          outside += 1
          continue
        }
        var input = ["schema": table.schema, "source": source]
        for (key, cell) in row where key != "start" && key != "duration" {
          input[key] = cell.display
        }
        // Work that overlaps the scenario's start or end counts only inside it.
        if time < 0, let full = recordedDuration {
          duration = full + time
          input["recordedStart"] = "\(time)"
          time = 0
        }
        if let current = duration, time + current > traceEnd {
          duration = traceEnd - time
          input["recordedDuration"] = "\(recordedDuration ?? current)"
        }
        imported.append(
          EventRecord(
            time: time,
            name: "instruments.\(table.schema)",
            kind: .measure,
            input: input,
            duration: duration
          )
        )
      }
    }
    imported.append(
      EventRecord(
        time: traceBegins[occurrence].time,
        name: marker,
        kind: .instant,
        input: [
          "source": source, "anchor": anchor, "offset": "\(offset)",
          "tables": tables.map { "\($0.schema)=\($0.rows.count)" }.joined(separator: ","),
          "rowsOutsideTrace": "\(outside)",
        ]
      )
    )
    merged.events = (merged.events + imported).sorted { $0.time < $1.time }
    merged.artifacts.append(Artifact(kind: "instruments", path: source))
    return merged
  }
}

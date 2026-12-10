public import Serialization
public import SerializationJSON

@JSONSerializable

@JSONDeserializable
public struct InstrumentsDiagnosticsWindow: Sendable, Equatable {
  public var checkID: String
  public var start: Double
  public var end: Double

  public init(checkID: String, start: Double, end: Double) {
    self.checkID = checkID
    self.start = start
    self.end = end
  }
}

@JSONSerializable

@JSONDeserializable
public struct InstrumentsDiagnosticsPlan: Sendable, Equatable {
  public var source: String
  public var windows: [InstrumentsDiagnosticsWindow]
  /// Checks without a resolved time window cannot be attributed to a recording interval.
  public var unresolvedChecks: [String]
}

/// Maps unsuccessful checks back to the Instruments recording's clock.
/// Diagnostic output supplements a report; it never changes a check's status.
public enum InstrumentsDiagnostics {
  public typealias Window = InstrumentsDiagnosticsWindow
  public typealias Plan = InstrumentsDiagnosticsPlan

  public enum PlanningError: Error, Equatable, CustomStringConvertible {
    case mismatchedScenario
    case invalidPadding
    case missingAlignment(String)
    case ambiguousAlignment(String)
    case invalidWindow(String)

    public var description: String {
      switch self {
      case .mismatchedScenario: "The report and probe trace describe different scenarios."
      case .invalidPadding: "Diagnostic padding must be finite and greater than zero."
      case .missingAlignment(let source):
        "No Instruments import alignment for \(source). Import this recording first."
      case .ambiguousAlignment(let source):
        "Conflicting Instruments import alignments for \(source)."
      case .invalidWindow(let id): "The check \(id) has an invalid diagnostic time window."
      }
    }
  }

  /// `import-instruments` records `probe time = recording time + offset`.
  /// Require an alignment for this exact source rather than treating probe times as recording times.
  public static func plan(
    report: Report,
    trace: AnimationTrace,
    source: String,
    padding: Double = 0.1
  ) throws -> Plan {
    guard report.scenarioID == trace.scenario.id else { throw PlanningError.mismatchedScenario }
    guard padding.isFinite, padding > 0 else { throw PlanningError.invalidPadding }
    let markers = trace.events.filter {
      $0.name == InstrumentsImport.marker && $0.input["source"] == source
    }
    guard !markers.isEmpty else { throw PlanningError.missingAlignment(source) }
    let offsets = markers.compactMap { $0.input["offset"].flatMap(Double.init) }
    guard offsets.count == markers.count, offsets.allSatisfy(\.isFinite) else {
      throw PlanningError.missingAlignment(source)
    }
    guard let offset = offsets.first, offsets.allSatisfy({ $0 == offset }) else {
      throw PlanningError.ambiguousAlignment(source)
    }
    var windows: [Window] = []
    var unresolved: [String] = []
    for result in report.results where result.required && result.status != .pass {
      guard let start = result.windowStart, let end = result.windowEnd else {
        unresolved.append(result.id)
        continue
      }
      guard start.isFinite, end.isFinite, end >= start,
        (start - offset - padding).isFinite, (end - offset + padding).isFinite
      else { throw PlanningError.invalidWindow(result.id) }
      let recordingEnd = end - offset + padding
      guard recordingEnd > 0 else {
        unresolved.append(result.id)
        continue
      }
      windows.append(
        Window(
          checkID: result.id,
          start: max(0, start - offset - padding),
          end: recordingEnd
        )
      )
    }
    return Plan(source: source, windows: windows, unresolvedChecks: unresolved)
  }
}

#if os(macOS)
  import AnimationTesting
  import ArgumentParser
  import Foundation
  import Serialization
  import SerializationJSON
  import Subprocess

  /// One `xctrace` run made for a check window.
  @JSONSerializable
  @JSONDeserializable
  struct DiagnoseDiagnostic {
    var checkID: String?
    var arguments: [String]
    var output: String
    var errorOutput: String
    var succeeded: Bool
    var termination: String
  }

  /// The diagnostics written beside a report.
  @JSONSerializable
  @JSONDeserializable
  struct DiagnoseManifest {
    var trace: String
    var report: String
    var originalVerdict: CheckStatus
    var plan: InstrumentsDiagnostics.Plan
    var diagnostics: [DiagnoseDiagnostic]
  }

  struct Diagnose: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Collect hang triage and call trees for unsuccessful check windows.",
      discussion:
        "Import the same Instruments recording first. Diagnostics never alter the report's verdict. Exit 2 means at least one diagnostic was unavailable."
    )

    @Option(help: "Probe trace with the matching import-instruments alignment.") var trace: String
    @Option(help: "Report JSON evaluated from this probe trace.") var report: String
    @Option(help: "The same Instruments source path used with import-instruments.") var xctrace:
      String
    @Option(help: "New directory for diagnostic output and manifest.json.") var outputDir: String
    @Option(help: "Displayed track path; use xctrace toc to find it.") var track: String =
      "Time Profiler"
    @Option(help: "Call tree detail name on the track.") var calltree: String = "Profile"
    @Option(
      help: "Process name or PID for hang triage. Use a process-specific track for call trees."
    ) var process: String?
    @Option(help: "Seconds of recording context on each side of a check window.") var padding:
      Double = 0.1

    func validate() throws {
      guard padding.isFinite, padding > 0 else {
        throw ValidationError("Padding must be finite and greater than zero.")
      }
    }

    func run() async throws {
      try await reportingDataErrors {
        let input = try AnimationTrace.read(from: URL(fileURLWithPath: trace))
        let evaluated = try JSONDeserializer().deserialize(
          Report.self,
          from: Data(contentsOf: URL(fileURLWithPath: report))
        )
        let plan = try InstrumentsDiagnostics.plan(
          report: evaluated,
          trace: input,
          source: xctrace,
          padding: padding
        )
        let folder = URL(fileURLWithPath: outputDir, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: folder.path) else {
          throw CLIError.data(
            "Diagnostic directory already exists: \(folder.path). Choose a new directory."
          )
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var diagnostics: [DiagnoseDiagnostic] = []
        var triage = [
          "xctrace", "triage", "--input", xctrace, "--run", "1", "--style", "hangs", "--format",
          "markdown",
        ]
        if let process { triage += ["--process", process] }
        var requests: [(String?, String, [String])] = [(nil, "hangs", triage)]
        for (index, window) in plan.windows.enumerated() {
          requests.append(
            (
              window.checkID, "check-\(index + 1)",
              [
                "xctrace", "show", "--input", xctrace, "--run", "1", "--track", track,
                "--calltree", calltree, "--time-start", "\(window.start)s", "--time-end",
                "\(window.end)s",
                "--format", "json",
              ]
            )
          )
        }
        for (checkID, name, arguments) in requests {
          let outputName = name + (checkID == nil ? ".md" : ".json")
          let errorName = name + ".stderr.txt"
          do {
            let result = try await Subprocess.run(
              .name("xcrun"),
              arguments: Arguments(arguments),
              output: .data(limit: 1 << 26),
              error: .data(limit: 1 << 20)
            )
            try result.standardOutput.write(to: folder.appendingPathComponent(outputName))
            try result.standardError.write(to: folder.appendingPathComponent(errorName))
            guard result.standardOutput.count < 1 << 26 else {
              throw CLIError.data(
                "Diagnostic output reached the 64 MiB collection limit; output may be incomplete."
              )
            }
            if result.terminationStatus.isSuccess, checkID != nil {
              _ = try JSONSerialization.jsonObject(with: result.standardOutput)
            }
            diagnostics.append(
              DiagnoseDiagnostic(
                checkID: checkID,
                arguments: arguments,
                output: outputName,
                errorOutput: errorName,
                succeeded: result.terminationStatus.isSuccess,
                termination: String(describing: result.terminationStatus)
              )
            )
          } catch {
            try Data(String(describing: error).utf8).write(
              to: folder.appendingPathComponent(errorName)
            )
            diagnostics.append(
              DiagnoseDiagnostic(
                checkID: checkID,
                arguments: arguments,
                output: outputName,
                errorOutput: errorName,
                succeeded: false,
                termination: "launch or collection error"
              )
            )
          }
        }
        try JSONSerializer().serialize(
          DiagnoseManifest(
            trace: trace,
            report: report,
            originalVerdict: evaluated.status,
            plan: plan,
            diagnostics: diagnostics
          )
        ).write(
          to: folder.appendingPathComponent("manifest.json")
        )
        let unavailable = diagnostics.filter { !$0.succeeded }.count
        print(
          "Collected \(diagnostics.count - unavailable)/\(diagnostics.count) diagnostics in \(folder.path); \(plan.unresolvedChecks.count) checks have no attributable time window. Original verdict: \(evaluated.status.rawValue)."
        )
        return unavailable == 0 && plan.unresolvedChecks.isEmpty ? 0 : 2
      }
    }
  }
#endif

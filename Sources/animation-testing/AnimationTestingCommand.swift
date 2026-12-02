#if os(macOS)
    import AnimationTesting
    import ArgumentParser
    import Foundation
    import Subprocess

    enum CLIError: Error, CustomStringConvertible {
        case data(String)

        var description: String {
            switch self {
            case .data(let message): message
            }
        }
    }

    /// Exit codes: 0 pass, 1 fail, 2 inconclusive or unsupported, 64 usage error, 65 data error.
    @main
    struct AnimationTestingCommand: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "animation-testing",
            abstract: "Evaluate animation traces, align screen recordings and read Instruments signposts.",
            discussion: "Exit codes: 0 pass, 1 fail, 2 inconclusive or unsupported, 64 usage error, 65 data error.",
            subcommands: [Evaluate.self, Sync.self, Signposts.self, ImportInstruments.self, Summarize.self]
        )
    }

    /// Runs a command body and maps data errors to exit code 65.
    func reportingDataErrors(_ body: () async throws -> Int32) async throws {
        let status: Int32
        do {
            status = try await body()
        } catch let error as ExitCode {
            throw error
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            throw ExitCode(65)
        }
        if status != 0 { throw ExitCode(status) }
    }

    struct Evaluate: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Evaluate a saved trace with a check suite.")

        @Option(help: "Trace JSON written by the probe.") var trace: String
        @Option(help: "Check suite JSON.") var suite: String
        @Option(help: "Directory for report.json and report.txt.") var reportDir: String?
        @Option(help: "Extra evidence as <kind>=<path>; repeatable.") var evidence: [String] = []

        func validate() throws {
            for item in evidence where !item.contains("=") {
                throw ValidationError("Evidence must be <kind>=<path>: \(item)")
            }
        }

        func run() async throws {
            try await reportingDataErrors {
                let trace = try AnimationTrace.read(from: URL(fileURLWithPath: self.trace))
                let suite = try JSONDecoder().decode(
                    CheckSuite.self,
                    from: Data(contentsOf: URL(fileURLWithPath: self.suite))
                )
                let extra = evidence.map { item in
                    let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
                    return Artifact(kind: parts[0], path: parts[1])
                }
                let report = Evaluator.evaluate(
                    suite,
                    on: trace,
                    evidence: [Artifact(kind: "trace", path: self.trace)] + extra
                )
                let text = report.renderText()
                print(text, terminator: "")
                if let reportDir {
                    let folder = URL(fileURLWithPath: reportDir)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try report.encoded().write(to: folder.appendingPathComponent("report.json"))
                    try Data(text.utf8).write(to: folder.appendingPathComponent("report.txt"))
                }
                return report.exitCode
            }
        }
    }

    struct Sync: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Align a screen recording with a trace using its sync markers."
        )

        @Option(help: "Trace JSON with sync markers.") var trace: String
        @Option(help: "Recording of the same run, ideally at 60 fps.") var video: String
        @Option(help: "Output trace; defaults to updating the input.") var output: String?

        func run() async throws {
            try await reportingDataErrors {
                var trace = try AnimationTrace.read(from: URL(fileURLWithPath: self.trace))
                let recording = try await VideoMarkerReader.read(URL(fileURLWithPath: video))
                let record = try VideoSyncEstimator.estimate(
                    markers: trace.syncMarkers,
                    edges: VideoSyncEstimator.edges(presence: recording.presence),
                    videoPath: video,
                    frameCount: recording.presence.count,
                    medianFrameInterval: recording.medianFrameInterval
                )
                trace.videoSync = record
                trace.artifacts.removeAll { $0.kind == "video" }
                trace.artifacts.append(Artifact(kind: "video", path: video))
                try trace.write(to: URL(fileURLWithPath: output ?? self.trace))
                print(
                    "Aligned \(record.matchedEdges) marker transitions: video time + \(record.offset) s = trace time, error ≤ \(Int((record.errorBound * 1000).rounded())) ms, \(record.videoFrameCount) frames at a median \(Int((record.videoMedianFrameInterval * 1000).rounded())) ms."
                )
                return 0
            }
        }
    }

    struct Signposts: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read os_signpost rows and intervals from an Instruments trace."
        )

        @Option(help: "Instruments .trace recorded with the os_signpost instrument.") var xctrace: String
        @Option(help: "Keep only this subsystem.") var subsystem: String?
        @Option(help: "Write signposts and intervals as JSON.") var output: String?

        func run() async throws {
            try await reportingDataErrors {
                let result = try await Subprocess.run(
                    .name("xcrun"),
                    arguments: ["xctrace", "export", "--input", xctrace, "--xpath", XCTraceSignposts.xpath],
                    output: .data(limit: 1 << 30),
                    error: .string(limit: 1 << 16)
                )
                guard result.terminationStatus.isSuccess else {
                    throw CLIError.data("xctrace export failed (\(result.terminationStatus)): \(result.standardError)")
                }
                var rows = try XCTraceSignposts.parse(result.standardOutput)
                if let subsystem { rows.removeAll { $0.subsystem != subsystem } }
                let intervals = XCTraceSignposts.intervals(rows)
                for interval in intervals {
                    print(
                        "\(interval.name) \(interval.message): \(Double(interval.duration) / 1_000_000) ms at \(Double(interval.start) / 1_000_000_000) s"
                    )
                }
                print("\(rows.count) signposts, \(intervals.count) intervals")
                if let output {
                    struct Export: Encodable {
                        var signposts: [XCTraceSignpost]
                        var intervals: [XCTraceInterval]
                    }
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(Export(signposts: rows, intervals: intervals)).write(
                        to: URL(fileURLWithPath: output)
                    )
                }
                return 0
            }
        }
    }

    /// Runs `xctrace export` for one table and returns its XML.
    func exportXCTrace(_ path: String, xpath: String) async throws -> Data {
        let result = try await Subprocess.run(
            .name("xcrun"),
            arguments: ["xctrace", "export", "--input", path, "--xpath", xpath],
            output: .data(limit: 1 << 30),
            error: .string(limit: 1 << 16)
        )
        guard result.terminationStatus.isSuccess else {
            throw CLIError.data("xctrace export failed (\(result.terminationStatus)): \(result.standardError)")
        }
        return result.standardOutput
    }

    struct ImportInstruments: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "import-instruments",
            abstract: "Add Instruments tables, such as hitches and potential hangs, to a trace as events.",
            discussion:
                "The recordings are aligned on a signpost interval present in both. Imported rows become events named instruments.<schema>."
        )

        @Option(help: "Trace JSON written by the probe.") var trace: String
        @Option(help: "Instruments .trace with the os_signpost instrument.") var xctrace: String
        @Option(help: "Signpost interval present in both recordings.") var anchor: String
        @Option(help: "Subsystem of the anchor signpost.") var subsystem: String
        @Option(help: "Keep table rows whose process starts with this name.") var process: String?
        @Option(help: "Table schemas to import; repeatable.") var schema: [String] = ["hitches", "potential-hangs"]
        @Option(help: "Output trace; defaults to updating the input.") var output: String?

        func run() async throws {
            try await reportingDataErrors {
                let input = try AnimationTrace.read(from: URL(fileURLWithPath: trace))
                let signposts = try XCTraceSignposts.parse(
                    try await exportXCTrace(xctrace, xpath: XCTraceSignposts.xpath)
                )
                .filter { $0.subsystem == subsystem }
                var tables: [XCTraceTable] = []
                for name in schema {
                    tables.append(
                        try XCTraceTable.parse(
                            try await exportXCTrace(xctrace, xpath: XCTraceTable.xpath(schema: name))
                        )
                    )
                }
                let merged = try InstrumentsImport.merge(
                    into: input,
                    signposts: signposts,
                    tables: tables,
                    anchor: anchor,
                    process: process,
                    source: xctrace
                )
                try merged.write(to: URL(fileURLWithPath: output ?? trace))
                let counts = tables.map { "\($0.schema): \($0.rows.count) rows" }.joined(separator: ", ")
                print("Imported \(counts) aligned on \(anchor).")
                return 0
            }
        }
    }

    struct Summarize: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print what a trace contains.")

        @Option(help: "Trace JSON.") var trace: String

        func run() async throws {
            try await reportingDataErrors {
                let trace = try AnimationTrace.read(from: URL(fileURLWithPath: self.trace))
                let names = Dictionary(grouping: trace.events, by: { "\($0.name).\($0.kind.rawValue)" }).mapValues(
                    \.count
                )
                let slow = trace.environment.slowAnimations
                print("Scenario \(trace.scenario.id) (\(trace.runKind.rawValue)), \(trace.completion.status.rawValue)")
                print(
                    "\(trace.environment.deviceModel) \(trace.environment.osName) \(trace.environment.osVersion), Slow Animations \(slow.state.rawValue) (speed \(slow.measuredSpeed.map { String($0) } ?? "n/a"))"
                )
                print(
                    "\(trace.frames.count) frames, \(trace.gaps.count) gaps, \(trace.syncMarkers.count) markers, elements: \(trace.elementIDs.joined(separator: ", "))"
                )
                for (name, count) in names.sorted(by: { $0.key < $1.key }) { print("  \(name): \(count)") }
                return 0
            }
        }
    }
#endif

#if os(macOS)
import AnimationTesting
import Foundation

enum CLIError: Error, CustomStringConvertible {
    case usage(String)
    case data(String)

    var description: String {
        switch self {
        case let .usage(message), let .data(message): message
        }
    }
}

let usage = """
Usage:
  animation-testing evaluate --trace <trace.json> --suite <suite.json> [--report-dir <dir>] [--evidence <kind>=<path>]...
  animation-testing sync --trace <trace.json> --video <video.mp4> [--output <trace.json>]
  animation-testing signposts --xctrace <run.trace> [--subsystem <name>] [--output <signposts.json>]
  animation-testing summarize --trace <trace.json>

Exit codes: 0 pass, 1 fail, 2 inconclusive or unsupported, 64 usage error, 65 data error.
"""

struct Arguments {
    var command: String
    var options: [String: [String]] = [:]

    init(_ arguments: [String]) throws {
        guard let command = arguments.first else { throw CLIError.usage(usage) }
        self.command = command
        var index = 1
        while index < arguments.count {
            let key = arguments[index]
            guard key.hasPrefix("--"), index + 1 < arguments.count else { throw CLIError.usage("Unexpected argument \(key)\n\n\(usage)") }
            options[String(key.dropFirst(2)), default: []].append(arguments[index + 1])
            index += 2
        }
    }

    func value(_ key: String) -> String? { options[key]?.last }

    func required(_ key: String) throws -> String {
        guard let value = value(key) else { throw CLIError.usage("Missing --\(key)\n\n\(usage)") }
        return value
    }
}

func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

func evaluate(_ arguments: Arguments) throws -> Int32 {
    let tracePath = try arguments.required("trace")
    let trace = try AnimationTrace.read(from: url(tracePath))
    let suite = try JSONDecoder().decode(CheckSuite.self, from: Data(contentsOf: url(try arguments.required("suite"))))
    var evidence = [Artifact(kind: "trace", path: tracePath)]
    for item in arguments.options["evidence"] ?? [] {
        let parts = item.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw CLIError.usage("Evidence must be <kind>=<path>: \(item)") }
        evidence.append(Artifact(kind: parts[0], path: parts[1]))
    }
    let report = Evaluator.evaluate(suite, on: trace, evidence: evidence)
    let text = report.renderText()
    print(text, terminator: "")
    if let directory = arguments.value("report-dir") {
        let folder = url(directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try report.encoded().write(to: folder.appendingPathComponent("report.json"))
        try Data(text.utf8).write(to: folder.appendingPathComponent("report.txt"))
    }
    return report.exitCode
}

func sync(_ arguments: Arguments) async throws -> Int32 {
    let tracePath = try arguments.required("trace")
    let videoPath = try arguments.required("video")
    var trace = try AnimationTrace.read(from: url(tracePath))
    guard #available(macOS 26.0, *) else {
        throw CLIError.data("Reading recordings requires macOS 26 or later.")
    }
    let video = try await VideoMarkerReader.read(url(videoPath))
    let edges = VideoSyncEstimator.edges(presence: video.presence)
    let record = try VideoSyncEstimator.estimate(
        markers: trace.syncMarkers, edges: edges, videoPath: videoPath,
        frameCount: video.presence.count, medianFrameInterval: video.medianFrameInterval
    )
    trace.videoSync = record
    trace.artifacts.removeAll { $0.kind == "video" }
    trace.artifacts.append(Artifact(kind: "video", path: videoPath))
    let output = arguments.value("output") ?? tracePath
    try trace.write(to: url(output))
    print("Aligned \(record.matchedEdges) marker transitions: video time + \(record.offset) s = trace time, error ≤ \(Int((record.errorBound * 1000).rounded())) ms, \(record.videoFrameCount) frames at a median \(Int((record.videoMedianFrameInterval * 1000).rounded())) ms.")
    return 0
}

func signposts(_ arguments: Arguments) throws -> Int32 {
    let tracePath = try arguments.required("xctrace")
    let process = Process()
    process.executableURL = url("/usr/bin/xcrun")
    process.arguments = ["xctrace", "export", "--input", tracePath, "--xpath", XCTraceSignposts.xpath]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CLIError.data("xctrace export failed with status \(process.terminationStatus)") }
    var rows = try XCTraceSignposts.parse(data)
    if let subsystem = arguments.value("subsystem") { rows.removeAll { $0.subsystem != subsystem } }
    let intervals = XCTraceSignposts.intervals(rows)
    for interval in intervals {
        print("\(interval.name) \(interval.message): \(Double(interval.duration) / 1_000_000) ms at \(Double(interval.start) / 1_000_000_000) s")
    }
    print("\(rows.count) signposts, \(intervals.count) intervals")
    if let output = arguments.value("output") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Export: Encodable { var signposts: [XCTraceSignpost]; var intervals: [XCTraceInterval] }
        try encoder.encode(Export(signposts: rows, intervals: intervals)).write(to: url(output))
    }
    return 0
}

func summarize(_ arguments: Arguments) throws -> Int32 {
    let trace = try AnimationTrace.read(from: url(try arguments.required("trace")))
    let names = Dictionary(grouping: trace.events, by: { "\($0.name).\($0.kind.rawValue)" }).mapValues(\.count)
    let slow = trace.environment.slowAnimations
    print("Scenario \(trace.scenario.id) (\(trace.runKind.rawValue)), \(trace.completion.status.rawValue)")
    print("\(trace.environment.deviceModel) \(trace.environment.osName) \(trace.environment.osVersion), Slow Animations \(slow.state.rawValue) (speed \(slow.measuredSpeed.map { String($0) } ?? "n/a"))")
    print("\(trace.frames.count) frames, \(trace.gaps.count) gaps, \(trace.syncMarkers.count) markers, elements: \(trace.elementIDs.joined(separator: ", "))")
    for (name, count) in names.sorted(by: { $0.key < $1.key }) { print("  \(name): \(count)") }
    return 0
}

let arguments: Arguments
do {
    arguments = try Arguments(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(64)
}

do {
    let status: Int32
    switch arguments.command {
    case "evaluate": status = try evaluate(arguments)
    case "sync": status = try await sync(arguments)
    case "signposts": status = try signposts(arguments)
    case "summarize": status = try summarize(arguments)
    default: throw CLIError.usage(usage)
    }
    exit(status)
} catch let error as CLIError {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    if case .usage = error { exit(64) }
    exit(65)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(65)
}
#else
print("animation-testing runs on the macOS host.")
#endif

public import Foundation

/// The result of evaluating a suite against one trace.
public struct Report: Codable, Sendable, Equatable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int
    public var suiteID: String
    public var scenarioID: String
    public var environment: String
    public var runKind: RunKind
    public var videoSync: VideoSyncRecord?
    public var results: [CheckResult]
    public var evidence: [Artifact]

    public init(suiteID: String, trace: AnimationTrace, results: [CheckResult], evidence: [Artifact]) {
        formatVersion = Self.currentFormatVersion
        self.suiteID = suiteID
        scenarioID = trace.scenario.id
        let environment = trace.environment
        self.environment = [
            "\(environment.deviceModel)\(environment.isSimulator ? " (Simulator)" : "")",
            "\(environment.osName) \(environment.osVersion)",
            "\(environment.appBuild) \(environment.buildConfiguration)",
            "\(Int(environment.windowSize.width))×\(Int(environment.windowSize.height)) pt @\(format(environment.displayScale, digits: 1))x",
            environment.appearance,
            environment.contentSizeCategory,
            "Slow Animations \(environment.slowAnimations.state.rawValue)",
            "thermal \(environment.thermalState)",
        ].joined(separator: ", ")
        runKind = trace.runKind
        videoSync = trace.videoSync
        self.results = results
        self.evidence = evidence
    }

    /// The worst status among required checks; optional checks never fail the suite.
    public var status: CheckStatus {
        results.filter(\.required).map(\.status).max() ?? .inconclusive
    }

    /// Process exit code for CI: 0 pass, 1 fail, 2 inconclusive or unsupported.
    public var exitCode: Int32 {
        switch status {
        case .pass: 0
        case .fail: 1
        case .inconclusive, .unsupported: 2
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// A plain-text summary listing each failure's time, element, expected and actual values.
    public func renderText() -> String {
        var lines = [
            "Animation Testing report: \(suiteID) on \(scenarioID) — \(status.rawValue.uppercased())",
            "Environment: \(environment)",
            "Run: \(runKind.rawValue)",
        ]
        if let videoSync {
            lines.append(
                "Video: \(videoSync.videoPath), offset \(format(videoSync.offset)) s, error ≤ \(format(videoSync.errorBound * 1000, digits: 1)) ms"
            )
        }
        lines.append("")
        for result in results {
            let window =
                result.windowStart.map { start in
                    " [\(format(start)) s…\(format(result.windowEnd ?? start)) s\(result.framesInWindow.map { ", \($0) frames" } ?? "")]"
                } ?? ""
            lines.append(
                "\(symbol(result.status)) \(result.id) (\(result.type)\(result.required ? "" : ", optional"))\(window)"
            )
            lines.append("    \(result.summary)")
            for finding in result.findings.prefix(5) {
                var location = "t=\(format(finding.time)) s"
                if let frame = finding.frameIndex { location += " frame \(frame)" }
                if let video = finding.videoTime { location += " video \(format(video)) s" }
                if let element = finding.elementID { location += " \(element)" }
                lines.append(
                    "    - \(location): expected \(finding.expected), actual \(finding.actual). \(finding.message)"
                )
            }
            if result.findings.count > 5 {
                lines.append("    - … \(result.findings.count - 5) more findings in the JSON report")
            }
        }
        if !evidence.isEmpty {
            lines.append("")
            lines.append("Evidence:")
            for artifact in evidence {
                lines.append("  \(artifact.kind): \(artifact.path)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func symbol(_ status: CheckStatus) -> String {
        switch status {
        case .pass: "PASS"
        case .fail: "FAIL"
        case .inconclusive: "INCONCLUSIVE"
        case .unsupported: "UNSUPPORTED"
        }
    }
}

public enum CheckStatus: String, Codable, Sendable, Comparable {
    case pass, fail, inconclusive, unsupported

    private var rank: Int {
        switch self {
        case .pass: 0
        case .unsupported: 1
        case .inconclusive: 2
        case .fail: 3
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

public struct Finding: Codable, Sendable, Equatable {
    public var time: Double
    public var frameIndex: Int?
    public var elementID: String?
    public var expected: String
    public var actual: String
    public var message: String
    public var videoTime: Double?

    public init(
        time: Double,
        frameIndex: Int? = nil,
        elementID: String? = nil,
        expected: String,
        actual: String,
        message: String,
        videoTime: Double? = nil
    ) {
        self.time = time
        self.frameIndex = frameIndex
        self.elementID = elementID
        self.expected = expected
        self.actual = actual
        self.message = message
        self.videoTime = videoTime
    }
}

public struct CheckResult: Codable, Sendable, Equatable {
    public var id: String
    public var type: String
    public var required: Bool
    public var status: CheckStatus
    public var summary: String
    /// Resolved window in trace seconds.
    public var windowStart: Double?
    public var windowEnd: Double?
    public var framesInWindow: Int?
    public var findings: [Finding]

    public init(
        id: String,
        type: String,
        required: Bool,
        status: CheckStatus,
        summary: String,
        windowStart: Double? = nil,
        windowEnd: Double? = nil,
        framesInWindow: Int? = nil,
        findings: [Finding] = []
    ) {
        self.id = id
        self.type = type
        self.required = required
        self.status = status
        self.summary = summary
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.framesInWindow = framesInWindow
        self.findings = findings
    }
}

/// Evaluates checks against a saved trace. Evaluation is a pure function of
/// the trace and the suite, so the same inputs always give the same report.
public enum Evaluator {
    /// Findings kept per check; the count is reported in the summary.
    public static let findingLimit = 20

    public static func evaluate(_ suite: CheckSuite, on trace: AnimationTrace, evidence: [Artifact] = []) -> Report {
        let results = suite.checks.map { evaluate($0, on: trace) }
        return Report(suiteID: suite.id, trace: trace, results: results, evidence: trace.artifacts + evidence)
    }

    public static func evaluate(_ check: Check, on trace: AnimationTrace) -> CheckResult {
        var result = CheckResult(
            id: check.id,
            type: check.kind.type.rawValue,
            required: check.required,
            status: .pass,
            summary: ""
        )
        if let reason = unsupportedReason(check.requirements, trace) {
            result.status = reason.status
            result.summary = reason.message
            return result
        }
        let context = Context(trace: trace)
        let outcome: Outcome
        switch check.kind {
        case .relativePosition(let spec): outcome = context.relativePosition(spec)
        case .continuity(let spec): outcome = context.continuity(spec)
        case .visibility(let spec): outcome = context.visibility(spec)
        case .noOverlap(let spec): outcome = context.noOverlap(spec)
        case .finalState(let spec): outcome = context.finalState(spec)
        case .eventBudget(let spec): outcome = context.eventBudget(spec)
        case .quiescence(let spec): outcome = context.quiescence(spec)
        case .callbackGaps(let spec): outcome = context.callbackGaps(spec)
        case .intervalDuration(let spec): outcome = context.intervalDuration(spec)
        case .scrubProgress(let spec): outcome = context.scrubProgress(spec)
        case .eventSequence(let spec): outcome = context.eventSequence(spec)
        }
        result.status = outcome.status
        result.summary = outcome.summary
        result.windowStart = outcome.window?.start
        result.windowEnd = outcome.window?.end
        result.framesInWindow = outcome.frames
        result.findings = Array(outcome.findings.prefix(findingLimit)).map { finding in
            var finding = finding
            finding.videoTime = trace.videoSync?.videoTime(forTraceTime: finding.time)
            return finding
        }
        if outcome.findings.count > findingLimit {
            result.summary += " (\(outcome.findings.count) findings, first \(findingLimit) shown)"
        }
        return result
    }

    private static func unsupportedReason(
        _ requirements: Requirements,
        _ trace: AnimationTrace
    ) -> (status: CheckStatus, message: String)? {
        let environment = trace.environment
        switch requirements.device {
        case .physical where environment.isSimulator:
            return (.unsupported, "Requires a physical device; the trace was recorded on a simulator.")
        case .simulator where !environment.isSimulator:
            return (.unsupported, "Requires a simulator; the trace was recorded on a physical device.")
        default: break
        }
        if let runKind = requirements.runKind, runKind != trace.runKind {
            return (.unsupported, "Requires a \(runKind.rawValue) run; the trace is a \(trace.runKind.rawValue) run.")
        }
        switch (requirements.slowAnimations, environment.slowAnimations.state) {
        case (.any, _): break
        case (_, .unknown):
            return (.inconclusive, "Slow Animations state is unknown (\(environment.slowAnimations.method)).")
        case (.disabled, .enabled), (.enabled, .disabled):
            return (
                .unsupported,
                "Requires Slow Animations \(requirements.slowAnimations.rawValue); it was \(environment.slowAnimations.state.rawValue)."
            )
        default: break
        }
        if let maximum = requirements.maximumVideoSyncError {
            guard let sync = trace.videoSync else {
                return (.inconclusive, "Requires a video alignment, but the trace has none.")
            }
            if sync.errorBound > maximum {
                return (
                    .inconclusive, "Video alignment error \(format(sync.errorBound)) s exceeds \(format(maximum)) s."
                )
            }
        }
        if trace.completion.status != .finished {
            return (
                .inconclusive,
                "The scenario did not finish: \(trace.completion.status.rawValue) \(trace.completion.detail ?? "")."
            )
        }
        if let precondition = requirements.precondition {
            let outcome = Context(trace: trace).eventSequence(precondition)
            if outcome.status != .pass {
                let detail = outcome.findings.first.map { " Expected \($0.expected); \($0.actual)." } ?? ""
                return (.inconclusive, "Scenario precondition not met: \(outcome.summary)\(detail)")
            }
        }
        return nil
    }
}

struct Outcome: Error {
    var status: CheckStatus
    var summary: String
    var window: (start: Double, end: Double)?
    var frames: Int?
    var findings: [Finding] = []

    static func inconclusive(_ summary: String, window: (Double, Double)? = nil, frames: Int? = nil) -> Outcome {
        Outcome(
            status: .inconclusive,
            summary: summary,
            window: window.map { (start: $0.0, end: $0.1) },
            frames: frames
        )
    }
}

func format(_ value: Double, digits: Int = 3) -> String {
    let scale = pow10(digits)
    let rounded = (value * scale).rounded() / scale
    return "\(rounded)"
}

private func pow10(_ digits: Int) -> Double {
    var value = 1.0
    for _ in 0..<max(0, digits) { value *= 10 }
    return value
}

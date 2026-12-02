import AnimationTesting

/// Builds synthetic traces at 60 Hz for check tests.
struct TraceBuilder {
    var frames: [FrameRecord] = []
    var events: [EventRecord] = []
    var gaps: [ObservationGap] = []
    var isSimulator = true
    var slowAnimations = SlowAnimationsRecord(state: .disabled, measuredSpeed: 1, method: "test")
    var completion = Completion(status: .finished)

    static let interval = 1.0 / 60

    /// Adds frames from `start` for `count` frames; `elements` maps time to observations.
    mutating func addFrames(
        from start: Double = 0,
        count: Int,
        interval: Double = TraceBuilder.interval,
        _ elements: (Double) -> [ElementObservation]
    ) {
        for step in 0..<count {
            let time = start + Double(step) * interval
            frames.append(
                FrameRecord(index: frames.count, time: time, targetTime: time + interval, observations: elements(time))
            )
        }
    }

    mutating func event(
        _ name: String,
        _ kind: EventRecord.Kind,
        at time: Double,
        input: [String: String] = [:],
        duration: Double? = nil,
        id: UInt64? = nil
    ) {
        events.append(EventRecord(time: time, name: name, kind: kind, intervalID: id, input: input, duration: duration))
    }

    func build() -> AnimationTrace {
        AnimationTrace(
            scenario: ScenarioRecord(id: "synthetic", driver: "test"),
            environment: EnvironmentRecord(
                appBundleID: "com.example",
                appVersion: "1",
                appBuild: "1",
                buildConfiguration: "Debug",
                osName: "iOS",
                osVersion: "27.3",
                deviceModel: "iPhone19,4",
                isSimulator: isSimulator,
                screenSize: Size(width: 951, height: 669),
                windowSize: Size(width: 951, height: 669),
                displayScale: 3,
                maximumFramesPerSecond: 60,
                appearance: "light",
                contentSizeCategory: "UICTContentSizeCategoryL",
                slowAnimations: slowAnimations,
                thermalState: "nominal",
                lowPowerMode: false,
                batteryState: "unknown"
            ),
            origin: 1000,
            runKind: .functional,
            sampling: SamplingRecord(
                phase: "test",
                frameSource: "test",
                geometrySource: "test",
                coordinateSpace: "window points",
                trackedElements: []
            ),
            frames: frames,
            events: events.sorted { $0.time < $1.time },
            gaps: gaps,
            completion: completion
        )
    }
}

func observed(
    _ id: String,
    x: Double,
    y: Double = 0,
    width: Double = 100,
    height: Double = 40,
    opacity: Double = 1
) -> ElementObservation {
    ElementObservation(
        id: id,
        status: .observed,
        frame: Rect(x: x, y: y, width: width, height: height),
        opacity: opacity,
        isHidden: false,
        fromPresentation: true
    )
}

/// Ease-in-out position from 860 to 400 over 0.3 s starting at 0.1 s.
func paneX(_ time: Double) -> Double {
    let progress = min(1, max(0, (time - 0.1) / 0.3))
    let eased = progress < 0.5 ? 2 * progress * progress : 1 - pow(-2 * progress + 2, 2) / 2
    return 860 - 460 * eased
}

func pow(_ base: Double, _ exponent: Int) -> Double {
    (0..<exponent).reduce(1) { value, _ in value * base }
}

extension Report {
    func status(of id: String) -> CheckStatus? { results.first { $0.id == id }?.status }
}

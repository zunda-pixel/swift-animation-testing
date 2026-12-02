internal import QuartzCore
public import os

/// Receives instrumentation events while a probe records.
@MainActor
public protocol InstrumentationSink: AnyObject {
    func record(_ event: EventRecord)
    var clockOrigin: Double { get }
}

/// App-owned instrumentation. Always emits `os_signpost` intervals and events, so
/// Instruments and `XCTOSSignpostMetric` can measure them in any build. Event
/// inputs and durations are also recorded into a trace while a probe is attached.
///
/// Inputs are built lazily and only while recording, so release builds pay for
/// the signpost alone.
@MainActor
public final class AnimationInstrumentation {
    public nonisolated let subsystem: String
    public nonisolated let category: String
    public let signposter: OSSignposter
    public weak var sink: (any InstrumentationSink)?
    private var nextIntervalID: UInt64 = 1

    public init(subsystem: String, category: String = "AnimationTesting") {
        self.subsystem = subsystem
        self.category = category
        signposter = OSSignposter(subsystem: subsystem, category: category)
    }

    public var isRecording: Bool { sink != nil }

    public struct Interval {
        let name: StaticString
        let state: OSSignpostIntervalState
        let id: UInt64
        let input: [String: String]
    }

    /// Begins an interval. With `animation: true` the signpost is an animation
    /// interval, which `XCTOSSignpostMetric` reports with hitch measurements on device.
    public func begin(
        _ name: StaticString,
        animation: Bool = false,
        input: @autoclosure () -> [String: String] = [:]
    ) -> Interval {
        let id = nextIntervalID
        nextIntervalID += 1
        let signpostID = signposter.makeSignpostID()
        let state =
            animation
            ? signposter.beginAnimationInterval(name, id: signpostID)
            : signposter.beginInterval(name, id: signpostID)
        let input = isRecording ? input() : [:]
        record(EventRecord(time: now, name: String(describing: name), kind: .begin, intervalID: id, input: input))
        return Interval(name: name, state: state, id: id, input: input)
    }

    public func end(_ interval: Interval) {
        signposter.endInterval(interval.name, interval.state)
        record(
            EventRecord(
                time: now,
                name: String(describing: interval.name),
                kind: .end,
                intervalID: interval.id,
                input: interval.input
            )
        )
    }

    /// Measures app-owned work and records its inputs for duplicate detection.
    public func measure<Result>(
        _ name: StaticString,
        input: @autoclosure () -> [String: String] = [:],
        _ body: () throws -> Result
    ) rethrows -> Result {
        // Capture the inputs that start the work, before the body can change them.
        let inputs = isRecording ? input() : nil
        let state = signposter.beginInterval(name)
        let start = CACurrentMediaTime()
        defer {
            let duration = CACurrentMediaTime() - start
            signposter.endInterval(name, state)
            if let inputs {
                record(
                    EventRecord(
                        time: start - (sink?.clockOrigin ?? 0),
                        name: String(describing: name),
                        kind: .measure,
                        input: inputs,
                        duration: duration
                    )
                )
            }
        }
        return try body()
    }

    public func event(_ name: StaticString, input: @autoclosure () -> [String: String] = [:]) {
        signposter.emitEvent(name)
        guard isRecording else { return }
        record(EventRecord(time: now, name: String(describing: name), kind: .instant, input: input()))
    }

    /// Records a state snapshot. Not emitted as a signpost.
    public func state(_ name: String = "state", _ values: [String: String]) {
        record(EventRecord(time: now, name: name, kind: .state, input: values))
    }

    private var now: Double { CACurrentMediaTime() - (sink?.clockOrigin ?? 0) }

    private func record(_ event: EventRecord) {
        sink?.record(event)
    }
}

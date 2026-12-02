#if canImport(UIKit)
    public import UIKit

    /// Runs an in-process scenario: initial state, timed operations and an end
    /// condition. It records a trace and writes it to disk.
    @MainActor
    public final class ScenarioRunner {
        public struct Step {
            public var action: String
            /// Seconds after the operations start.
            public var at: TimeInterval
            public var perform: @MainActor () -> Void

            public init(_ action: String, at: TimeInterval, perform: @escaping @MainActor () -> Void) {
                self.action = action
                self.at = at
                self.perform = perform
            }
        }

        public enum EndCondition {
            /// A fixed time after the operations start.
            case after(TimeInterval)
            /// A quiet period after the last occurrence of an event, with a timeout.
            case quietAfter(event: String, kind: EventRecord.Kind, quiet: TimeInterval, timeout: TimeInterval)
        }

        public let probe: AnimationProbe
        private let instrumentation: AnimationInstrumentation
        private let prepare: @MainActor () -> Void
        private let steps: [Step]
        private let end: EndCondition
        private let output: URL
        /// Time between the start marker and the first operation, so video capture can settle.
        public var leadIn: TimeInterval = 0.4
        private var executedSteps = 0
        private var lastStepTime: Double?

        private var allStepsExecuted: Bool { executedSteps == steps.count }

        public init(
            probe: AnimationProbe,
            instrumentation: AnimationInstrumentation,
            prepare: @escaping @MainActor () -> Void = {},
            steps: [Step],
            end: EndCondition,
            output: URL
        ) {
            self.probe = probe
            self.instrumentation = instrumentation
            self.prepare = prepare
            self.steps = steps
            self.end = end
            self.output = output
        }

        /// Runs the scenario and calls `completion` with the written trace.
        public func run(in window: UIWindow, completion: @escaping @MainActor (Result<URL, any Error>) -> Void) {
            prepare()
            SlowAnimationsCalibration.measure(in: window) { [self] record in
                probe.setSlowAnimations(record)
                instrumentation.sink = probe
                probe.start(in: window)
                probe.showSyncMarker("start")
                let base = probe.now + leadIn
                executedSteps = 0
                lastStepTime = nil
                for step in steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + leadIn + step.at) { [self] in
                        let executed = probe.now
                        executedSteps += 1
                        lastStepTime = executed
                        probe.noteStep(
                            StepRecord(action: step.action, scheduledTime: base + step.at, executedTime: executed)
                        )
                        instrumentation.event("scenario.step", input: ["action": step.action])
                        step.perform()
                    }
                }
                waitForEnd(start: base) { [self] status in
                    probe.showSyncMarker("end")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                        instrumentation.sink = nil
                        let trace = probe.finish(completion: status)
                        do {
                            try FileManager.default.createDirectory(
                                at: output.deletingLastPathComponent(),
                                withIntermediateDirectories: true
                            )
                            try trace.write(to: output)
                            completion(.success(output))
                        } catch {
                            completion(.failure(error))
                        }
                    }
                }
            }
        }

        private func waitForEnd(start: Double, _ done: @escaping @MainActor (Completion) -> Void) {
            switch end {
            case .after(let duration):
                func finish() {
                    // Never finish while a scheduled operation has not run.
                    if allStepsExecuted {
                        done(Completion(status: .finished))
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { finish() }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + leadIn + duration) { finish() }
            case .quietAfter(let event, let kind, let quiet, let timeout):
                let deadline = start + timeout
                func poll() {
                    let now = probe.now
                    // Only events from the operation period count, and every step must have run
                    // and been followed by the quiet period.
                    let last = probe.lastEventTime(named: event, kind: kind).flatMap { $0 >= start ? $0 : nil }
                    if allStepsExecuted, let last, now - max(last, lastStepTime ?? last) >= quiet {
                        done(
                            Completion(status: .finished, detail: "\(quiet) s after the last \(event).\(kind.rawValue)")
                        )
                    } else if now >= deadline {
                        done(
                            Completion(
                                status: .timedOut,
                                detail: "no quiet period after \(event).\(kind.rawValue) within \(timeout) s"
                            )
                        )
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { poll() }
                    }
                }
                poll()
            }
        }
    }

    extension AnimationProbe {
        func lastEventTime(named name: String, kind: EventRecord.Kind) -> Double? {
            recordedEvents.last { $0.name == name && $0.kind == kind }?.time
        }
    }
#endif

struct Context {
    let trace: AnimationTrace

    var traceEnd: Double {
        max(trace.frames.last?.time ?? 0, trace.events.last?.time ?? 0)
    }

    func resolve(_ anchor: TimeAnchor) -> Double? {
        switch anchor.reference {
        case .traceStart: return anchor.offset
        case .traceEnd: return traceEnd + anchor.offset
        case .event:
            let matches = trace.events.filter { event in
                event.name == anchor.event && (anchor.kind == nil || event.kind == anchor.kind)
            }
            let index = anchor.occurrence >= 0 ? anchor.occurrence : matches.count + anchor.occurrence
            guard matches.indices.contains(index) else { return nil }
            return matches[index].time + anchor.offset
        }
    }

    func describe(_ anchor: TimeAnchor) -> String {
        switch anchor.reference {
        case .traceStart, .traceEnd: return anchor.reference.rawValue
        case .event:
            return "\(anchor.event ?? "?")\(anchor.kind.map { ".\($0.rawValue)" } ?? "")[\(anchor.occurrence)]"
        }
    }

    /// Resolves a window, or explains why it cannot be resolved.
    func resolve(_ window: TimeWindow) -> Result<(start: Double, end: Double), Outcome> {
        guard let start = resolve(window.start) else {
            return .failure(.inconclusive("Window start \(describe(window.start)) was not found in the trace."))
        }
        guard let end = resolve(window.end) else {
            return .failure(.inconclusive("Window end \(describe(window.end)) was not found in the trace."))
        }
        guard end >= start else {
            return .failure(.inconclusive("Window end \(format(end)) precedes its start \(format(start))."))
        }
        return .success((start, end))
    }

    /// Display-link frames only. Labeled on-demand samples are read by index where a check asks for them.
    var cadenceFrames: [FrameRecord] { trace.frames.filter { $0.label == nil } }

    func frames(in window: (start: Double, end: Double)) -> [FrameRecord] {
        cadenceFrames.filter { $0.time >= window.start && $0.time <= window.end }
    }

    /// An inconclusive outcome when part of the window was not sampled: more than `leading`
    /// from the window start to its first sample, or an interval between samples inside the
    /// window longer than `maximum`. Passing samples around such an interval are not evidence.
    func unobserved(
        _ window: (start: Double, end: Double),
        maximum: Double?,
        leading: Double?,
        frames count: Int
    ) -> Outcome? {
        let interiorLimit = maximum ?? defaultMaximumSamplingGap
        let leadingLimit = leading ?? defaultMaximumSamplingGap
        let frames = cadenceFrames
        if let first = frames.first(where: { $0.time >= window.start }), first.time <= window.end {
            let lead = first.time - window.start
            if lead > leadingLimit {
                return .inconclusive(
                    "No samples for the first \(format(lead * 1000, digits: 1)) ms of the window; the start was not observed (limit \(format(leadingLimit * 1000, digits: 1)) ms).",
                    window: window,
                    frames: count
                )
            }
        }
        var longest: (start: Double, end: Double)?
        for (previous, current) in zip(frames, frames.dropFirst())
        where previous.time >= window.start && current.time <= window.end {
            let length = current.time - previous.time
            if length > interiorLimit, length > (longest.map { $0.end - $0.start } ?? 0) {
                longest = (previous.time, current.time)
            }
        }
        if let longest {
            return .inconclusive(
                "No samples for \(format((longest.end - longest.start) * 1000, digits: 1)) ms from \(format(longest.start)) s; the animation was not observed there (limit \(format(interiorLimit * 1000, digits: 1)) ms).",
                window: window,
                frames: count
            )
        }
        // The tail after the last sample in the window is unobserved too.
        if let last = frames.last(where: { $0.time <= window.end }), last.time >= window.start {
            let tail = window.end - last.time
            if tail > interiorLimit {
                return .inconclusive(
                    "No samples for the last \(format(tail * 1000, digits: 1)) ms of the window; the end was not observed (limit \(format(interiorLimit * 1000, digits: 1)) ms).",
                    window: window,
                    frames: count
                )
            }
        }
        return nil
    }

    // MARK: Relative position

    func relativePosition(_ spec: RelativePosition) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        let frames = frames(in: window)
        guard frames.count >= spec.minimumFrames else {
            return .inconclusive(
                "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
                window: window,
                frames: frames.count
            )
        }
        if let outcome = unobserved(
            window,
            maximum: spec.maximumSamplingGap,
            leading: spec.maximumLeadingGap,
            frames: frames.count
        ) {
            return outcome
        }
        let pairs: [(FrameRecord, Double)] = frames.compactMap { frame in
            guard let subject = frame.observation(spec.subject), subject.status == .observed, let a = subject.frame,
                let reference = frame.observation(spec.reference), reference.status == .observed,
                let b = reference.frame
            else { return nil }
            return (frame, spec.subjectEdge.value(of: a) - spec.referenceEdge.value(of: b))
        }
        let coverage = Double(pairs.count) / Double(frames.count)
        guard coverage >= spec.minimumCoverage, let first = pairs.first, let last = pairs.last else {
            return .inconclusive(
                "Both elements were observed in \(pairs.count) of \(frames.count) frames (\(format(coverage * 100, digits: 1))%); \(format(spec.minimumCoverage * 100, digits: 1))% needed.",
                window: window,
                frames: frames.count
            )
        }
        let expected: Double
        switch spec.expected {
        case .final: expected = last.1
        case .initial: expected = first.1
        case .value(let value): expected = value
        }
        let label = "\(spec.subject).\(spec.subjectEdge.rawValue) − \(spec.reference).\(spec.referenceEdge.rawValue)"
        var findings: [Finding] = []
        var worst = 0.0
        for (frame, distance) in pairs {
            let error = distance - expected
            worst = max(worst, abs(error))
            if abs(error) > spec.tolerance {
                findings.append(
                    Finding(
                        time: frame.time,
                        frameIndex: frame.index,
                        elementID: spec.subject,
                        expected: "\(label) = \(format(expected, digits: 2)) ± \(format(spec.tolerance, digits: 2)) pt",
                        actual: "\(format(distance, digits: 2)) pt",
                        message: "\(spec.subject) drifted \(format(error, digits: 2)) pt from \(spec.reference)."
                    )
                )
            }
        }
        let summary =
            findings.isEmpty
            ? "\(label) stayed within \(format(spec.tolerance, digits: 2)) pt of \(format(expected, digits: 2)) pt (worst \(format(worst, digits: 2)) pt over \(pairs.count) frames)."
            : "\(label) deviated by up to \(format(worst, digits: 2)) pt in \(findings.count) of \(pairs.count) frames."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: frames.count,
            findings: findings
        )
    }

    // MARK: Continuity

    func continuity(_ spec: Continuity) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        let frames = frames(in: window)
        guard frames.count >= spec.minimumFrames else {
            return .inconclusive(
                "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
                window: window,
                frames: frames.count
            )
        }
        if let outcome = unobserved(
            window,
            maximum: spec.maximumSamplingGap,
            leading: spec.maximumLeadingGap,
            frames: frames.count
        ) {
            return outcome
        }
        let ids = Array(Set(frames.flatMap { $0.observations.map(\.id) }.filter(spec.elements.matches))).sorted()
        guard !ids.isEmpty else {
            return .inconclusive(
                "No element matching \(spec.elements.pattern) was observed.",
                window: window,
                frames: frames.count
            )
        }
        var findings: [Finding] = []
        var steps = 0
        var worstRatio = 0.0
        var lowCoverage: [String] = []
        for id in ids {
            let samples = frames.compactMap { frame -> (FrameRecord, Double)? in
                guard let observation = frame.observation(id), observation.status == .observed,
                    let rect = observation.frame
                else { return nil }
                return (frame, spec.edge.value(of: rect))
            }
            // Coverage is judged from the element's first to last observation in the window.
            if let first = samples.first, let last = samples.last {
                let span = frames.filter { $0.time >= first.0.time && $0.time <= last.0.time }.count
                if Double(samples.count) / Double(max(span, 1)) < spec.minimumCoverage { lowCoverage.append(id) }
            }
            for (previous, current) in zip(samples, samples.dropFirst()) {
                steps += 1
                let elapsed = current.0.time - previous.0.time
                let allowed = spec.allowance + spec.maximumSpeed * elapsed
                let change = current.1 - previous.1
                worstRatio = max(worstRatio, abs(change) / allowed)
                if abs(change) > allowed {
                    findings.append(
                        Finding(
                            time: current.0.time,
                            frameIndex: current.0.index,
                            elementID: id,
                            expected:
                                "|Δ\(spec.edge.rawValue)| ≤ \(format(allowed, digits: 2)) pt in \(format(elapsed * 1000, digits: 1)) ms",
                            actual: "Δ\(spec.edge.rawValue) = \(format(change, digits: 2)) pt",
                            message: "\(id) jumped \(format(change, digits: 2)) pt along \(spec.edge.rawValue)."
                        )
                    )
                }
            }
        }
        if findings.isEmpty, !lowCoverage.isEmpty {
            return .inconclusive(
                "Tracking coverage is below \(format(spec.minimumCoverage * 100, digits: 1))% for \(lowCoverage.joined(separator: ", ")).",
                window: window,
                frames: frames.count
            )
        }
        if findings.isEmpty, steps == 0 {
            return .inconclusive("No consecutive observations to compare.", window: window, frames: frames.count)
        }
        let summary =
            findings.isEmpty
            ? "\(ids.count) elements moved within the allowed speed over \(steps) steps (worst \(format(worstRatio * 100, digits: 1))% of the limit)."
            : "\(findings.count) jumps across \(Set(findings.compactMap(\.elementID)).count) elements."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: frames.count,
            findings: findings
        )
    }

    // MARK: Visibility

    func visibility(_ spec: Visibility) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        let frames = frames(in: window)
        guard frames.count >= spec.minimumFrames, let first = frames.first else {
            return .inconclusive(
                "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
                window: window,
                frames: frames.count
            )
        }
        if let outcome = unobserved(
            window,
            maximum: spec.maximumSamplingGap,
            leading: spec.maximumLeadingGap,
            frames: frames.count
        ) {
            return outcome
        }
        let ids = first.observations.filter { spec.elements.matches($0.id) && $0.isVisible }.map(\.id).sorted()
        guard !ids.isEmpty else {
            return .inconclusive(
                "No element matching \(spec.elements.pattern) was visible at the window start.",
                window: window,
                frames: frames.count
            )
        }
        let bounds = Rect(
            x: 0,
            y: 0,
            width: trace.environment.windowSize.width,
            height: trace.environment.windowSize.height
        )
        var findings: [Finding] = []
        var notFound = 0
        var total = 0
        for frame in frames {
            for id in ids {
                total += 1
                guard let observation = frame.observation(id), observation.status != .notFound else {
                    notFound += 1
                    continue
                }
                func fail(_ actual: String, _ message: String, expected: String = "visible") {
                    findings.append(
                        Finding(
                            time: frame.time,
                            frameIndex: frame.index,
                            elementID: id,
                            expected: expected,
                            actual: actual,
                            message: message
                        )
                    )
                }
                if observation.status == .detached {
                    fail("detached", "\(id) left the window.")
                    continue
                }
                if observation.isHidden == true {
                    fail("hidden", "\(id) was hidden.")
                    continue
                }
                let opacity = observation.opacity ?? 0
                if opacity < spec.minimumOpacity {
                    fail(
                        "opacity \(format(opacity, digits: 2))",
                        "\(id) faded to \(format(opacity, digits: 2)).",
                        expected: "opacity ≥ \(format(spec.minimumOpacity, digits: 2))"
                    )
                    continue
                }
                guard let container = spec.container, let rect = observation.frame else { continue }
                let containerRect = container == "window" ? bounds : frame.observation(container)?.frame
                guard let containerRect else {
                    notFound += 1
                    continue
                }
                let t = spec.tolerance
                let outsideX = rect.minX < containerRect.minX - t || rect.maxX > containerRect.maxX + t
                let outsideY = rect.minY < containerRect.minY - t || rect.maxY > containerRect.maxY + t
                if (spec.containerAxes != .vertical && outsideX) || (spec.containerAxes != .horizontal && outsideY) {
                    fail(
                        "x \(format(rect.minX, digits: 1))…\(format(rect.maxX, digits: 1)), y \(format(rect.minY, digits: 1))…\(format(rect.maxY, digits: 1))",
                        "\(id) extended outside \(container) and may be clipped.",
                        expected:
                            "inside \(container) x \(format(containerRect.minX, digits: 1))…\(format(containerRect.maxX, digits: 1)), y \(format(containerRect.minY, digits: 1))…\(format(containerRect.maxY, digits: 1))"
                    )
                }
            }
        }
        let notFoundFraction = Double(notFound) / Double(max(total, 1))
        if findings.isEmpty, notFoundFraction > spec.maximumNotFoundFraction {
            return .inconclusive(
                "\(notFound) of \(total) observations could not resolve the element.",
                window: window,
                frames: frames.count
            )
        }
        let summary =
            findings.isEmpty
            ? "\(ids.count) elements stayed visible\(spec.container.map { " inside \($0)" } ?? "") for \(frames.count) frames."
            : "\(findings.count) observations of \(Set(findings.compactMap(\.elementID)).count) elements were not visible\(spec.container.map { " inside \($0)" } ?? "")."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: frames.count,
            findings: findings
        )
    }

    // MARK: Overlap

    func noOverlap(_ spec: NoOverlap) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        let frames = frames(in: window)
        guard frames.count >= spec.minimumFrames else {
            return .inconclusive(
                "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
                window: window,
                frames: frames.count
            )
        }
        if let outcome = unobserved(
            window,
            maximum: spec.maximumSamplingGap,
            leading: spec.maximumLeadingGap,
            frames: frames.count
        ) {
            return outcome
        }
        var findings: [Finding] = []
        var compared = 0
        for frame in frames {
            let rects = frame.observations
                .filter { spec.elements.matches($0.id) && $0.isVisible }
                .compactMap { observation in observation.frame.map { (observation.id, $0) } }
                .sorted { $0.0 < $1.0 }
            for i in rects.indices {
                for j in rects.indices where j > i {
                    compared += 1
                    guard let overlap = rects[i].1.intersection(rects[j].1),
                        overlap.width > spec.tolerance, overlap.height > spec.tolerance
                    else { continue }
                    findings.append(
                        Finding(
                            time: frame.time,
                            frameIndex: frame.index,
                            elementID: "\(rects[i].0) & \(rects[j].0)",
                            expected: "no overlap beyond \(format(spec.tolerance, digits: 2)) pt",
                            actual: "\(format(overlap.width, digits: 1)) × \(format(overlap.height, digits: 1)) pt",
                            message: "\(rects[i].0) overlapped \(rects[j].0)."
                        )
                    )
                }
            }
        }
        if compared == 0 {
            return .inconclusive(
                "Fewer than two matching elements were visible together.",
                window: window,
                frames: frames.count
            )
        }
        let summary =
            findings.isEmpty
            ? "No overlap in \(compared) pairwise comparisons."
            : "\(findings.count) overlapping pairs."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: frames.count,
            findings: findings
        )
    }

    // MARK: Final state

    func finalState(_ spec: FinalState) -> Outcome {
        guard let time = resolve(spec.at) else {
            return .inconclusive("Anchor \(describe(spec.at)) was not found in the trace.")
        }
        guard time <= traceEnd else {
            return .inconclusive(
                "The trace ends at \(format(traceEnd)) s, before the final-state time \(format(time)) s."
            )
        }
        var findings: [Finding] = []
        let states = trace.events.filter { $0.name == spec.stateEvent && $0.kind == .state && $0.time <= time }
        if !spec.state.isEmpty {
            guard let latest = states.last else {
                return .inconclusive("No \(spec.stateEvent) snapshot before \(format(time)) s.", window: (time, time))
            }
            for key in spec.state.keys.sorted() {
                let expected = spec.state[key]
                let actual = latest.input[key]
                if actual != expected {
                    findings.append(
                        Finding(
                            time: latest.time,
                            elementID: key,
                            expected: "\(key) = \(expected ?? "nil")",
                            actual: "\(key) = \(actual ?? "nil")",
                            message: "State \(key) did not settle to the expected value."
                        )
                    )
                }
            }
            // A completion that changes state late, after an earlier settled snapshot, is reported with its time.
            if spec.stableFor > 0 {
                // The state at the start of the stable period must have been recorded.
                guard let earliest = states.first, earliest.time <= time - spec.stableFor else {
                    return .inconclusive(
                        "No \(spec.stateEvent) snapshot at or before \(format(time - spec.stableFor)) s, the start of the \(format(spec.stableFor)) s stable period.",
                        window: (time, time)
                    )
                }
                let changes = zip(states, states.dropFirst()).filter {
                    $0.0.input != $0.1.input && $0.1.time > time - spec.stableFor
                }
                for (before, after) in changes {
                    let changed = Set(before.input.keys).union(after.input.keys).filter {
                        before.input[$0] != after.input[$0]
                    }.sorted()
                    findings.append(
                        Finding(
                            time: after.time,
                            elementID: changed.joined(separator: ","),
                            expected: "no state change in the last \(format(spec.stableFor)) s",
                            actual: changed.map { "\($0): \(before.input[$0] ?? "nil") → \(after.input[$0] ?? "nil")" }
                                .joined(separator: "; "),
                            message: "State changed after the interaction should have settled."
                        )
                    )
                }
            }
        }
        if !spec.elements.isEmpty {
            guard let frame = cadenceFrames.last(where: { $0.time <= time }) else {
                return preservingFailures(
                    findings,
                    .inconclusive("No frame at or before \(format(time)) s.", window: (time, time))
                )
            }
            let maximumAge = spec.maximumSampleAge ?? defaultMaximumSamplingGap
            guard time - frame.time <= maximumAge else {
                return preservingFailures(
                    findings,
                    .inconclusive(
                        "The latest sample is \(format((time - frame.time) * 1000, digits: 1)) ms before \(format(time)) s; geometry at that time was not observed (limit \(format(maximumAge * 1000, digits: 1)) ms).",
                        window: (time, time),
                        frames: 1
                    )
                )
            }
            for expectation in spec.elements {
                let observation = frame.observation(expectation.id)
                // An unresolved element is not evidence of absence: it may be a tracking failure.
                if observation?.status == .notFound || observation == nil {
                    return preservingFailures(
                        findings,
                        .inconclusive(
                            "\(expectation.id) could not be resolved at \(format(frame.time)) s.",
                            window: (time, time),
                            frames: 1
                        )
                    )
                }
                let visible = observation?.isVisible ?? false
                if let expectedVisible = expectation.visible, expectedVisible != visible {
                    findings.append(
                        Finding(
                            time: frame.time,
                            frameIndex: frame.index,
                            elementID: expectation.id,
                            expected: expectedVisible ? "visible" : "not visible",
                            actual: visible ? "visible" : "not visible",
                            message: "\(expectation.id) visibility did not settle as expected."
                        )
                    )
                }
                if expectation.frame != nil, observation?.frame == nil {
                    // An expected frame needs observed geometry; a detached element has none.
                    guard observation?.status == .detached else {
                        return preservingFailures(
                            findings,
                            .inconclusive(
                                "\(expectation.id) had no geometry at \(format(frame.time)) s.",
                                window: (time, time),
                                frames: 1
                            )
                        )
                    }
                    findings.append(
                        Finding(
                            time: frame.time,
                            frameIndex: frame.index,
                            elementID: expectation.id,
                            expected: describe(expectation.frame ?? Rect(x: 0, y: 0, width: 0, height: 0)),
                            actual: "not in a window",
                            message: "\(expectation.id) was not on screen to settle at the expected frame."
                        )
                    )
                }
                if let rect = expectation.frame, let actual = observation?.frame {
                    let t = expectation.tolerance
                    if abs(rect.x - actual.x) > t || abs(rect.y - actual.y) > t
                        || abs(rect.width - actual.width) > t || abs(rect.height - actual.height) > t
                    {
                        findings.append(
                            Finding(
                                time: frame.time,
                                frameIndex: frame.index,
                                elementID: expectation.id,
                                expected: describe(rect) + " ± \(format(t, digits: 2))",
                                actual: describe(actual),
                                message: "\(expectation.id) did not settle at the expected frame."
                            )
                        )
                    }
                }
            }
        }
        let summary =
            findings.isEmpty
            ? "State and geometry matched at \(format(time)) s."
            : "\(findings.count) final-state mismatches at \(format(time)) s."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: (time, time),
            frames: nil,
            findings: findings
        )
    }

    /// Keeps a confirmed failure when another part of the same check could not be judged.
    func preservingFailures(_ findings: [Finding], _ unknown: Outcome) -> Outcome {
        guard !findings.isEmpty else { return unknown }
        var outcome = unknown
        outcome.status = .fail
        outcome.summary = "\(findings.count) confirmed mismatches; the rest could not be judged: \(unknown.summary)"
        outcome.findings = findings
        return outcome
    }

    private func describe(_ rect: Rect) -> String {
        "(\(format(rect.x, digits: 1)), \(format(rect.y, digits: 1)), \(format(rect.width, digits: 1)) × \(format(rect.height, digits: 1)))"
    }

    // MARK: Event budget

    func eventBudget(_ spec: EventBudget) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        let events = trace.events.filter {
            spec.name.matches($0.name) && ($0.kind == .measure || $0.kind == .instant || $0.kind == .begin)
                && $0.time >= window.start && $0.time <= window.end
        }
        guard events.count >= spec.minimumCount else {
            return .inconclusive(
                "Only \(events.count) \(spec.name.pattern) events; at least \(spec.minimumCount) expected, so the instrumentation may not have run.",
                window: window
            )
        }
        var findings: [Finding] = []
        // Measured work carries its duration; an interval's duration is the time to its end.
        var total = 0.0
        for event in events {
            if let duration = event.duration {
                total += duration
            } else if event.kind == .begin {
                let end = trace.events.first {
                    $0.kind == .end && $0.name == event.name && $0.time >= event.time
                        && (event.intervalID == nil || $0.intervalID == event.intervalID)
                }
                guard let end else {
                    if spec.maximumTotalDuration != nil {
                        return .inconclusive(
                            "\(event.name) began at \(format(event.time)) s and never ended, so its duration is unknown.",
                            window: window
                        )
                    }
                    continue
                }
                total += end.time - event.time
            }
        }
        if let maximum = spec.maximumCount, events.count > maximum {
            findings.append(
                Finding(
                    time: events[maximum].time,
                    expected: "≤ \(maximum) \(spec.name.pattern) events",
                    actual: "\(events.count) events",
                    message: "Work ran more often than budgeted."
                )
            )
        }
        if let maximum = spec.maximumTotalDuration, total > maximum {
            findings.append(
                Finding(
                    time: events.last?.time ?? window.start,
                    expected: "≤ \(format(maximum * 1000, digits: 2)) ms total",
                    actual: "\(format(total * 1000, digits: 2)) ms",
                    message: "Work took longer than budgeted."
                )
            )
        }
        var duplicates = 0
        if let allowed = spec.maximumDuplicates {
            var seen: [String: (count: Int, first: Double)] = [:]
            for event in events {
                let keys = (spec.identityKeys ?? Array(event.input.keys)).sorted()
                let identity =
                    event.name + "|" + keys.map { "\($0)=\(event.input[$0] ?? "nil")" }.joined(separator: "|")
                let entry = seen[identity, default: (0, event.time)]
                seen[identity] = (entry.count + 1, entry.first)
                if entry.count > allowed {
                    duplicates += 1
                    findings.append(
                        Finding(
                            time: event.time,
                            elementID: keys.map { "\($0)=\(event.input[$0] ?? "nil")" }.joined(separator: ", "),
                            expected: "≤ \(allowed) repeats of identical input",
                            actual: "repeat \(entry.count) (first at \(format(entry.first)) s)",
                            message: "\(event.name) repeated identical work."
                        )
                    )
                }
            }
        }
        let summary =
            findings.isEmpty
            ? "\(events.count) \(spec.name.pattern) events, \(format(total * 1000, digits: 2)) ms total, no budget exceeded."
            : "\(events.count) events, \(format(total * 1000, digits: 2)) ms total, \(duplicates) repeated inputs."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: nil,
            findings: findings
        )
    }

    // MARK: Quiescence

    func quiescence(_ spec: Quiescence) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        var findings: [Finding] = []
        // Intervals that began before the window and were still running in it.
        for begin in trace.events where begin.kind == .begin && begin.time < window.start {
            guard spec.events.contains(where: { $0.matches(begin.name) }) else { continue }
            let end = trace.events.first {
                $0.kind == .end && $0.name == begin.name && $0.time >= begin.time
                    && (begin.intervalID == nil || $0.intervalID == begin.intervalID)
            }
            guard (end?.time ?? .infinity) > window.start else { continue }
            findings.append(
                Finding(
                    time: window.start,
                    elementID: begin.name,
                    expected: "no \(begin.name) running after settling",
                    actual: end.map { "began at \(format(begin.time)) s, ended at \(format($0.time)) s" }
                        ?? "began at \(format(begin.time)) s and never ended",
                    message: "\(begin.name) was still running when the window started."
                )
            )
        }
        for event in trace.events
        where event.time >= window.start && event.time <= window.end && event.kind != .state && event.kind != .end {
            guard spec.events.contains(where: { $0.matches(event.name) }) else { continue }
            findings.append(
                Finding(
                    time: event.time,
                    elementID: event.name,
                    expected: "no \(event.name) after settling",
                    actual: event.kind.rawValue
                        + (event.input.isEmpty
                            ? ""
                            : " "
                                + event.input.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(
                                    separator: ", "
                                )),
                    message: "\(event.name) ran after the transition settled."
                )
            )
        }
        var frameCount: Int?
        if let selector = spec.stillElements {
            let frames = frames(in: window)
            frameCount = frames.count
            guard frames.count >= spec.minimumFrames else {
                return preservingFailures(
                    findings,
                    .inconclusive(
                        "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
                        window: window,
                        frames: frames.count
                    )
                )
            }
            if let outcome = unobserved(
                window,
                maximum: spec.maximumSamplingGap,
                leading: spec.maximumLeadingGap,
                frames: frames.count
            ) {
                return preservingFailures(findings, outcome)
            }
            var reference: [String: Rect] = [:]
            var reported = Set<String>()
            var lostTracking: (id: String, time: Double)?
            for frame in frames {
                // Elements seen earlier must stay observable; otherwise their motion is unknown.
                for id in reference.keys.sorted() where !reported.contains(id) {
                    switch frame.observation(id)?.status {
                    case .observed?:
                        break
                    case .detached?:
                        reported.insert(id)
                        findings.append(
                            Finding(
                                time: frame.time,
                                frameIndex: frame.index,
                                elementID: id,
                                expected: "still in the window",
                                actual: "detached",
                                message: "\(id) left the window after the transition settled."
                            )
                        )
                    case .notFound?, nil:
                        if lostTracking == nil { lostTracking = (id, frame.time) }
                    }
                }
                for observation in frame.observations
                where selector.matches(observation.id) && observation.status == .observed {
                    guard let rect = observation.frame else { continue }
                    guard let base = reference[observation.id] else {
                        reference[observation.id] = rect
                        continue
                    }
                    let moved = max(
                        abs(rect.x - base.x),
                        abs(rect.y - base.y),
                        abs(rect.width - base.width),
                        abs(rect.height - base.height)
                    )
                    if moved > spec.tolerance, !reported.contains(observation.id) {
                        reported.insert(observation.id)
                        findings.append(
                            Finding(
                                time: frame.time,
                                frameIndex: frame.index,
                                elementID: observation.id,
                                expected: "unchanged within \(format(spec.tolerance, digits: 2)) pt",
                                actual: "moved \(format(moved, digits: 2)) pt",
                                message: "\(observation.id) kept moving after the transition settled."
                            )
                        )
                    }
                }
            }
            if reference.isEmpty {
                return .inconclusive(
                    "No element matching \(selector.pattern) was observed in the window.",
                    window: window,
                    frames: frames.count
                )
            }
            if findings.isEmpty, let lostTracking {
                return .inconclusive(
                    "\(lostTracking.id) could not be resolved from \(format(lostTracking.time)) s, so its motion after that was not observed.",
                    window: window,
                    frames: frames.count
                )
            }
        }
        let summary =
            findings.isEmpty
            ? "Nothing ran or moved after \(format(window.start)) s."
            : "\(findings.count) updates after \(format(window.start)) s."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: frameCount,
            findings: findings
        )
    }

    // MARK: Callback gaps

    func callbackGaps(_ spec: CallbackGaps) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        // Include the frame before the window so a stall that starts at the window start is measured.
        let all = cadenceFrames
        guard let firstIndex = all.firstIndex(where: { $0.time >= window.start }) else {
            return .inconclusive("No frames in the window.", window: window, frames: 0)
        }
        let slice = all[(spec.includesPrecedingInterval == true ? max(0, firstIndex - 1) : firstIndex)...].prefix {
            $0.time <= window.end
        }
        let frames = Array(slice)
        guard frames.count >= spec.minimumFrames else {
            return .inconclusive(
                "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
                window: window,
                frames: frames.count
            )
        }
        var findings: [Finding] = []
        var longest = 0.0
        // The interval that crosses the window end counts too; without a later frame it is unknown.
        var intervals = Array(zip(frames, frames.dropFirst()))
        if let last = frames.last, window.end - last.time > spec.maximumInterval {
            guard let next = all.first(where: { $0.time > window.end }) else {
                return .inconclusive(
                    "No display-link callback for the last \(format((window.end - last.time) * 1000, digits: 1)) ms of the window, and the trace ends before the next one.",
                    window: window,
                    frames: frames.count
                )
            }
            intervals.append((last, next))
        }
        for (previous, current) in intervals {
            let interval = current.time - previous.time
            longest = max(longest, interval)
            if interval > spec.maximumInterval {
                findings.append(
                    Finding(
                        time: previous.time,
                        frameIndex: current.index,
                        expected: "callback interval ≤ \(format(spec.maximumInterval * 1000, digits: 1)) ms",
                        actual: "\(format(interval * 1000, digits: 1)) ms",
                        message:
                            "The main thread did not service the display link for \(format(interval * 1000, digits: 1)) ms."
                    )
                )
            }
        }
        let summary =
            findings.isEmpty
            ? "Longest display-link callback interval \(format(longest * 1000, digits: 1)) ms."
            : "\(findings.count) callback intervals over \(format(spec.maximumInterval * 1000, digits: 1)) ms (longest \(format(longest * 1000, digits: 1)) ms)."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: window,
            frames: frames.count,
            findings: findings
        )
    }

    // MARK: Interval duration

    func intervalDuration(_ spec: IntervalDuration) -> Outcome {
        let begins = trace.events.filter { $0.name == spec.name && $0.kind == .begin }
        guard begins.indices.contains(spec.occurrence) else {
            return .inconclusive("Interval \(spec.name)[\(spec.occurrence)] did not begin.")
        }
        let begin = begins[spec.occurrence]
        guard
            let end = trace.events.first(where: {
                $0.name == spec.name && $0.kind == .end && $0.time >= begin.time
                    && (begin.intervalID == nil || $0.intervalID == begin.intervalID)
            })
        else {
            return .inconclusive(
                "Interval \(spec.name)[\(spec.occurrence)] did not end.",
                window: (begin.time, traceEnd)
            )
        }
        let duration = end.time - begin.time
        var findings: [Finding] = []
        if let maximum = spec.maximum, duration > maximum {
            findings.append(
                Finding(
                    time: end.time,
                    expected: "≤ \(format(maximum * 1000, digits: 1)) ms",
                    actual: "\(format(duration * 1000, digits: 1)) ms",
                    message: "\(spec.name) took too long."
                )
            )
        }
        if let minimum = spec.minimum, duration < minimum {
            findings.append(
                Finding(
                    time: end.time,
                    expected: "≥ \(format(minimum * 1000, digits: 1)) ms",
                    actual: "\(format(duration * 1000, digits: 1)) ms",
                    message: "\(spec.name) ended too soon."
                )
            )
        }
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: "\(spec.name) took \(format(duration * 1000, digits: 1)) ms.",
            window: (begin.time, end.time),
            frames: nil,
            findings: findings
        )
    }
}

// MARK: - Property animator checks

extension Context {
    func scrubProgress(_ spec: ScrubProgress) -> Outcome {
        let scrubs = trace.events.filter { $0.name == "animator.scrub" && $0.input["animator"] == spec.animator }
        guard spec.curve.count == 4 else { return .inconclusive("The curve needs four control-point values.") }
        let samples: [(fraction: Double, linear: Bool, frame: FrameRecord, value: Double)] = scrubs.compactMap {
            event in
            guard let fraction = event.input["fraction"].flatMap(Double.init),
                let index = event.input[spec.samplePoint.rawValue].flatMap(Int.init),
                trace.frames.indices.contains(index),
                let rect = trace.frames[index].observation(spec.element)?.frame
            else { return nil }
            return (fraction, event.input["scrubsLinearly"] == "true", trace.frames[index], spec.edge.value(of: rect))
        }
        guard samples.count == scrubs.count, scrubs.count >= 3 else {
            return .inconclusive(
                "\(samples.count) of \(scrubs.count) scrub steps have \(spec.element) at \(spec.samplePoint.rawValue); at least 3 complete steps are needed."
            )
        }
        guard let start = samples.first(where: { $0.fraction == 0 }),
            let end = samples.first(where: { $0.fraction == 1 })
        else {
            return .inconclusive("Scrub steps must include fractions 0 and 1 to establish the range.")
        }
        guard abs(end.value - start.value) > spec.tolerance * 2 else {
            return .inconclusive(
                "\(spec.element).\(spec.edge.rawValue) moves only \(format(end.value - start.value, digits: 2)) pt between fractions 0 and 1."
            )
        }
        var findings: [Finding] = []
        var worst = 0.0
        for sample in samples {
            let progress = sample.linear ? sample.fraction : bezierProgress(sample.fraction, spec.curve)
            let expected = start.value + (end.value - start.value) * progress
            let error = sample.value - expected
            worst = max(worst, abs(error))
            if abs(error) > spec.tolerance {
                findings.append(
                    Finding(
                        time: sample.frame.time,
                        frameIndex: sample.frame.index,
                        elementID: spec.element,
                        expected:
                            "\(format(expected, digits: 2)) pt at fraction \(format(sample.fraction, digits: 3)) (\(sample.linear ? "linear" : "curve") progress \(format(progress, digits: 3)))",
                        actual: "\(format(sample.value, digits: 2)) pt",
                        message: "The display after setting fractionComplete does not match the animator's progress."
                    )
                )
            }
        }
        let summary =
            findings.isEmpty
            ? "\(samples.count) scrub steps matched within \(format(spec.tolerance, digits: 2)) pt (worst \(format(worst, digits: 2)) pt) at \(spec.samplePoint.rawValue)."
            : "\(findings.count) of \(samples.count) scrub steps deviated by up to \(format(worst, digits: 2)) pt at \(spec.samplePoint.rawValue)."
        return Outcome(
            status: findings.isEmpty ? .pass : .fail,
            summary: summary,
            window: nil,
            frames: samples.count,
            findings: findings
        )
    }

    func eventSequence(_ spec: EventSequence) -> Outcome {
        let window: (start: Double, end: Double)
        switch resolve(spec.window) {
        case .failure(let outcome): return outcome
        case .success(let value): window = value
        }
        let names = Set(spec.expected.map(\.name))
        let events = trace.events.filter { names.contains($0.name) && $0.time >= window.start && $0.time <= window.end }
        guard !events.isEmpty else {
            return .inconclusive(
                "None of \(names.sorted().joined(separator: ", ")) was recorded; the instrumentation may not have run.",
                window: window
            )
        }
        var cursor = events.startIndex
        for (position, matcher) in spec.expected.enumerated() {
            guard
                let found = events[cursor...].firstIndex(where: { event in
                    event.name == matcher.name && matcher.input.allSatisfy { event.input[$0.key] == $0.value }
                })
            else {
                let after = cursor > events.startIndex ? events[cursor - 1] : nil
                let next = events[cursor...].first { $0.name == matcher.name }
                return Outcome(
                    status: .fail,
                    summary: "Matched \(position) of \(spec.expected.count) expected events.",
                    window: window,
                    frames: nil,
                    findings: [
                        Finding(
                            time: next?.time ?? after?.time ?? window.end,
                            elementID: matcher.name,
                            expected:
                                "\(matcher.name) \(describe(matcher.input)) after \(after.map { "\($0.name) \(describe($0.input))" } ?? "the window start")",
                            actual: next.map { "next \(matcher.name) was \(describe($0.input))" }
                                ?? "no later \(matcher.name)",
                            message: "The expected event sequence was not observed."
                        )
                    ]
                )
            }
            cursor = found + 1
        }
        return Outcome(
            status: .pass,
            summary: "All \(spec.expected.count) expected events appeared in order.",
            window: window,
            frames: nil
        )
    }

    private func describe(_ input: [String: String]) -> String {
        input.isEmpty
            ? "" : "{" + input.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") + "}"
    }
}

/// Progress of a cubic Bézier timing curve at time fraction `x`.
func bezierProgress(_ x: Double, _ points: [Double]) -> Double {
    let (x1, y1, x2, y2) = (points[0], points[1], points[2], points[3])
    func coordinate(_ t: Double, _ a: Double, _ b: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
    }
    var low = 0.0
    var high = 1.0
    for _ in 0..<60 {
        let middle = (low + high) / 2
        if coordinate(middle, x1, x2) < x { low = middle } else { high = middle }
    }
    return coordinate((low + high) / 2, y1, y2)
}

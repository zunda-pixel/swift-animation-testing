internal import Algorithms
internal import OrderedCollections

struct Context {
  let trace: AnimationTrace

  /// The last recorded moment: the last frame or event, or the end of a measurement that
  /// was still running after them.
  var traceEnd: Double {
    let measured = trace.events.lazy.compactMap { event in
      event.kind == .measure ? event.duration.map { event.time + $0 } : nil
    }
    // A recorded callback gap proves the recording continued to its end, even when the
    // run finished before that callback's sample was stored.
    let gapEnds = trace.gaps.lazy.filter { $0.elementID == nil }.map(\.end)
    // Frames and events are not guaranteed to be stored in time order.
    return max(
      trace.frames.map(\.time).max() ?? 0,
      trace.events.map(\.time).max() ?? 0,
      measured.max() ?? 0,
      gapEnds.max() ?? 0
    )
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
      return
        "\(anchor.event ?? "?")\(anchor.kind.map { ".\($0.rawValue)" } ?? "")[\(anchor.occurrence)]"
    }
  }

  /// Resolves a window, or explains why it cannot be resolved.
  func resolve(_ window: TimeWindow) -> Result<(start: Double, end: Double), Outcome> {
    guard let start = resolve(window.start) else {
      return .failure(
        .inconclusive("Window start \(describe(window.start)) was not found in the trace.")
      )
    }
    guard let end = resolve(window.end) else {
      return .failure(
        .inconclusive("Window end \(describe(window.end)) was not found in the trace.")
      )
    }
    guard end >= start else {
      return .failure(
        .inconclusive("Window end \(format(end)) precedes its start \(format(start)).")
      )
    }
    // Nothing was recorded outside the trace, so a window reaching past it cannot be judged.
    let tolerance = 1e-9
    guard start >= -tolerance, end <= traceEnd + tolerance else {
      return .failure(
        .inconclusive(
          "Window \(format(start))–\(format(end)) s reaches outside the recorded trace (0–\(format(traceEnd)) s).",
          window: (start, end)
        )
      )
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
    for (previous, current) in frames.adjacentPairs()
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
    // Too few frames is reported only when the frames that exist show no violation.
    let tooFew: Outcome? =
      frames.count < spec.minimumFrames
      ? .inconclusive(
        "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
        window: window,
        frames: frames.count
      ) : nil
    // An unsampled interval is reported after the samples are judged, so confirmed
    // violations in the sampled frames still fail.
    let gap = unobserved(
      window,
      maximum: spec.maximumSamplingGap,
      leading: spec.maximumLeadingGap,
      frames: frames.count
    )
    let pairs: [(FrameRecord, Double)] = frames.compactMap { frame in
      guard let subject = frame.observation(spec.subject), subject.status == .observed,
        let a = subject.frame,
        let reference = frame.observation(spec.reference), reference.status == .observed,
        let b = reference.frame
      else { return nil }
      return (frame, spec.subjectEdge.value(of: a) - spec.referenceEdge.value(of: b))
    }
    let coverage = Double(pairs.count) / Double(frames.count)
    let lowCoverage: Outcome? =
      coverage < spec.minimumCoverage
      ? .inconclusive(
        "Both elements were observed in \(pairs.count) of \(frames.count) frames (\(format(coverage * 100, digits: 1))%); \(format(spec.minimumCoverage * 100, digits: 1))% needed.",
        window: window,
        frames: frames.count
      ) : nil
    // The pairs that were observed are judged even when coverage is low; low coverage is
    // reported afterwards, so a confirmed drift still fails.
    guard let first = pairs.first, let last = pairs.last else {
      return lowCoverage
        ?? .inconclusive("Neither element pair was observed.", window: window, frames: frames.count)
    }
    let expected: Double
    switch spec.expected {
    case .final: expected = last.1
    case .initial: expected = first.1
    case .value(let value): expected = value
    }
    let label =
      "\(spec.subject).\(spec.subjectEdge.rawValue) − \(spec.reference).\(spec.referenceEdge.rawValue)"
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
            expected:
              "\(label) = \(format(expected, digits: 2)) ± \(format(spec.tolerance, digits: 2)) pt",
            actual: "\(format(distance, digits: 2)) pt",
            message:
              "\(spec.subject) drifted \(format(error, digits: 2)) pt from \(spec.reference)."
          )
        )
      }
    }
    let summary =
      findings.isEmpty
      ? "\(label) stayed within \(format(spec.tolerance, digits: 2)) pt of \(format(expected, digits: 2)) pt (worst \(format(worst, digits: 2)) pt over \(pairs.count) frames)."
      : "\(label) deviated by up to \(format(worst, digits: 2)) pt in \(findings.count) of \(pairs.count) frames."
    if let gap { return preservingFailures(findings, gap) }
    if let tooFew { return preservingFailures(findings, tooFew) }
    if let lowCoverage { return preservingFailures(findings, lowCoverage) }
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
    // Too few frames is reported only when the frames that exist show no violation.
    let tooFew: Outcome? =
      frames.count < spec.minimumFrames
      ? .inconclusive(
        "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
        window: window,
        frames: frames.count
      ) : nil
    // An unsampled interval is reported after the samples are judged, so confirmed
    // violations in the sampled frames still fail.
    let gap = unobserved(
      window,
      maximum: spec.maximumSamplingGap,
      leading: spec.maximumLeadingGap,
      frames: frames.count
    )
    // Matching elements in the order they first appear, which keeps findings deterministic.
    let ids = OrderedSet(frames.flatMap { $0.observations.map(\.id) }.filter(spec.elements.matches))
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
    // The sample just before the window, when recent enough to stand for its start, so a
    // jump between it and the first window sample is judged too.
    let leadingLimit = spec.maximumLeadingGap ?? defaultMaximumSamplingGap
    let preceding = cadenceFrames.last { $0.time < window.start }
      .flatMap { window.start - $0.time <= leadingLimit ? $0 : nil }
    func sample(_ frame: FrameRecord, _ id: String) -> (FrameRecord, Double)? {
      guard let observation = frame.observation(id), observation.status == .observed,
        let rect = observation.frame
      else { return nil }
      return (frame, spec.edge.value(of: rect))
    }
    for id in ids {
      let samples = frames.compactMap { sample($0, id) }
      // Coverage runs from the element's first appearance, observed or unresolved, to the end
      // of the window, so unresolved frames before or after its samples count as lost tracking.
      if let first = frames.first(where: { frame in
        frame.observation(id).map { $0.status == .observed || $0.status == .notFound } ?? false
      }) {
        let span = frames.filter { $0.time >= first.time }.count
        if Double(samples.count) / Double(max(span, 1)) < spec.minimumCoverage {
          lowCoverage.append(id)
        }
      }
      let compared = (preceding.flatMap { sample($0, id) }.map { [$0] } ?? []) + samples
      for (previous, current) in compared.adjacentPairs() {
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
      return .inconclusive(
        "No consecutive observations to compare.",
        window: window,
        frames: frames.count
      )
    }
    let summary =
      findings.isEmpty
      ? "\(ids.count) elements moved within the allowed speed over \(steps) steps (worst \(format(worstRatio * 100, digits: 1))% of the limit)."
      : "\(findings.count) jumps across \(Set(findings.compactMap(\.elementID)).count) elements."
    if let gap { return preservingFailures(findings, gap) }
    if let tooFew { return preservingFailures(findings, tooFew) }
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
    // Too few frames is reported only when the frames that exist show no violation.
    let tooFew: Outcome? =
      frames.count < spec.minimumFrames
      ? .inconclusive(
        "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
        window: window,
        frames: frames.count
      ) : nil
    guard let first = frames.first else {
      return tooFew ?? .inconclusive("No frames in the window.", window: window, frames: 0)
    }
    // An unsampled interval is reported after the samples are judged, so confirmed
    // violations in the sampled frames still fail.
    let gap = unobserved(
      window,
      maximum: spec.maximumSamplingGap,
      leading: spec.maximumLeadingGap,
      frames: frames.count
    )
    // Elements visible in the sample just before the window are targets too when that sample
    // is close enough to stand for the window start, so one that vanishes at the start counts.
    var targets = Set(
      first.observations.filter { spec.elements.matches($0.id) && $0.isVisible }.map(\.id)
    )
    let leadingLimit = spec.maximumLeadingGap ?? defaultMaximumSamplingGap
    if let preceding = cadenceFrames.last(where: { $0.time < window.start }),
      window.start - preceding.time <= leadingLimit
    {
      targets.formUnion(
        preceding.observations.filter { spec.elements.matches($0.id) && $0.isVisible }.map(\.id)
      )
    }
    let ids = targets.sorted()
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
    // Counted per element, so observations of other elements cannot hide one lost element.
    var notFound: [String: Int] = [:]
    for frame in frames {
      for id in ids {
        guard let observation = frame.observation(id), observation.status != .notFound else {
          notFound[id, default: 0] += 1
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
          notFound[id, default: 0] += 1
          continue
        }
        let t = spec.tolerance
        let outsideX = rect.minX < containerRect.minX - t || rect.maxX > containerRect.maxX + t
        let outsideY = rect.minY < containerRect.minY - t || rect.maxY > containerRect.maxY + t
        if (spec.containerAxes != .vertical && outsideX)
          || (spec.containerAxes != .horizontal && outsideY)
        {
          fail(
            "x \(format(rect.minX, digits: 1))…\(format(rect.maxX, digits: 1)), y \(format(rect.minY, digits: 1))…\(format(rect.maxY, digits: 1))",
            "\(id) extended outside \(container) and may be clipped.",
            expected:
              "inside \(container) x \(format(containerRect.minX, digits: 1))…\(format(containerRect.maxX, digits: 1)), y \(format(containerRect.minY, digits: 1))…\(format(containerRect.maxY, digits: 1))"
          )
        }
      }
    }
    let worst = notFound.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
    if findings.isEmpty, let worst,
      Double(worst.value) / Double(max(frames.count, 1)) > spec.maximumNotFoundFraction
    {
      return .inconclusive(
        "\(worst.key) could not be resolved in \(worst.value) of \(frames.count) frames.",
        window: window,
        frames: frames.count
      )
    }
    let summary =
      findings.isEmpty
      ? "\(ids.count) elements stayed visible\(spec.container.map { " inside \($0)" } ?? "") for \(frames.count) frames."
      : "\(findings.count) observations of \(Set(findings.compactMap(\.elementID)).count) elements were not visible\(spec.container.map { " inside \($0)" } ?? "")."
    if let gap { return preservingFailures(findings, gap) }
    if let tooFew { return preservingFailures(findings, tooFew) }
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
    // Too few frames is reported only when the frames that exist show no violation.
    let tooFew: Outcome? =
      frames.count < spec.minimumFrames
      ? .inconclusive(
        "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
        window: window,
        frames: frames.count
      ) : nil
    // An unsampled interval is reported after the samples are judged, so confirmed
    // violations in the sampled frames still fail.
    let gap = unobserved(
      window,
      maximum: spec.maximumSamplingGap,
      leading: spec.maximumLeadingGap,
      frames: frames.count
    )
    var findings: [Finding] = []
    var compared = 0
    var seen = Set<String>()
    var lostTracking: (id: String, time: Double)?
    for frame in frames {
      // Elements seen earlier must stay resolvable; otherwise later overlaps are unknown.
      for id in seen.sorted() where lostTracking == nil {
        let status = frame.observation(id)?.status
        if status == nil || status == .notFound { lostTracking = (id, frame.time) }
      }
      // A matching element that cannot be resolved, even before it was first seen, leaves
      // overlaps with it unobserved.
      if lostTracking == nil,
        let unresolved = frame.observations.first(where: {
          spec.elements.matches($0.id) && $0.status == .notFound
        })
      {
        lostTracking = (unresolved.id, frame.time)
      }
      seen.formUnion(
        frame.observations.filter { spec.elements.matches($0.id) && $0.status == .observed }.map(
          \.id
        )
      )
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
              actual:
                "\(format(overlap.width, digits: 1)) × \(format(overlap.height, digits: 1)) pt",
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
    if findings.isEmpty, let lostTracking {
      return .inconclusive(
        "\(lostTracking.id) could not be resolved from \(format(lostTracking.time)) s, so overlaps after that were not observed.",
        window: window,
        frames: frames.count
      )
    }
    let summary =
      findings.isEmpty
      ? "No overlap in \(compared) pairwise comparisons."
      : "\(findings.count) overlapping pairs."
    if let gap { return preservingFailures(findings, gap) }
    if let tooFew { return preservingFailures(findings, tooFew) }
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
    // Parts that cannot be judged are recorded, and every independent expectation is
    // still evaluated; confirmed failures win over unknown parts.
    var unknown: Outcome?
    func markUnknown(_ outcome: Outcome) {
      if unknown == nil { unknown = outcome }
    }
    let maximumAge = spec.maximumSampleAge ?? defaultMaximumSamplingGap
    let states = trace.events.filter {
      $0.name == spec.stateEvent && $0.kind == .state && $0.time <= time
    }
    if !spec.state.isEmpty {
      // State snapshots record changes only while the probe samples, so an old snapshot
      // stands for the current state only if sampling continued through the stable period
      // up to the final-state time.
      let covered = (time - spec.stableFor, time)
      if let gap = unobserved(covered, maximum: maximumAge, leading: maximumAge, frames: 0) {
        markUnknown(
          .inconclusive(
            "State was not sampled through \(format(time)) s: \(gap.summary)",
            window: (time, time)
          )
        )
      } else if let last = cadenceFrames.last(where: { $0.time <= time }) {
        if time - last.time > maximumAge {
          markUnknown(
            .inconclusive(
              "State was last sampled \(format((time - last.time) * 1000, digits: 1)) ms before \(format(time)) s.",
              window: (time, time)
            )
          )
        }
      } else {
        // Without any sample there is no evidence that state was observed up to this time.
        markUnknown(
          .inconclusive(
            "No sample at or before \(format(time)) s, so state was not observed.",
            window: (time, time)
          )
        )
      }
      if let latest = states.last {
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
      } else {
        markUnknown(
          .inconclusive(
            "No \(spec.stateEvent) snapshot before \(format(time)) s.",
            window: (time, time)
          )
        )
      }
      // A completion that changes state late, after an earlier settled snapshot, is reported with its time.
      if spec.stableFor > 0 {
        if let earliest = states.first, earliest.time <= time - spec.stableFor {
          let changes = states.adjacentPairs().filter {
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
                actual: changed.map {
                  "\($0): \(before.input[$0] ?? "nil") → \(after.input[$0] ?? "nil")"
                }
                .joined(separator: "; "),
                message: "State changed after the interaction should have settled."
              )
            )
          }
        } else {
          // The state at the start of the stable period must have been recorded.
          markUnknown(
            .inconclusive(
              "No \(spec.stateEvent) snapshot at or before \(format(time - spec.stableFor)) s, the start of the \(format(spec.stableFor)) s stable period.",
              window: (time, time)
            )
          )
        }
      }
    }
    if !spec.elements.isEmpty {
      if let frame = cadenceFrames.last(where: { $0.time <= time }), time - frame.time <= maximumAge
      {
        for expectation in spec.elements {
          let observation = frame.observation(expectation.id)
          // An unresolved element is not evidence of absence: it may be a tracking failure.
          if observation?.status == .notFound || observation == nil {
            markUnknown(
              .inconclusive(
                "\(expectation.id) could not be resolved at \(format(frame.time)) s.",
                window: (time, time),
                frames: 1
              )
            )
            continue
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
          if let rect = expectation.frame {
            if let actual = observation?.frame {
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
            } else if observation?.status == .detached {
              // An expected frame needs observed geometry; a detached element has none.
              findings.append(
                Finding(
                  time: frame.time,
                  frameIndex: frame.index,
                  elementID: expectation.id,
                  expected: describe(rect),
                  actual: "not in a window",
                  message: "\(expectation.id) was not on screen to settle at the expected frame."
                )
              )
            } else {
              markUnknown(
                .inconclusive(
                  "\(expectation.id) had no geometry at \(format(frame.time)) s.",
                  window: (time, time),
                  frames: 1
                )
              )
            }
          }
        }
      } else if let frame = cadenceFrames.last(where: { $0.time <= time }) {
        markUnknown(
          .inconclusive(
            "The latest sample is \(format((time - frame.time) * 1000, digits: 1)) ms before \(format(time)) s; geometry at that time was not observed (limit \(format(maximumAge * 1000, digits: 1)) ms).",
            window: (time, time),
            frames: 1
          )
        )
      } else {
        markUnknown(.inconclusive("No frame at or before \(format(time)) s.", window: (time, time)))
      }
    }
    if let unknown { return preservingFailures(findings, unknown) }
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
    outcome.summary =
      "\(findings.count) confirmed mismatches; the rest could not be judged: \(unknown.summary)"
    outcome.findings = findings
    return outcome
  }

  private func describe(_ rect: Rect) -> String {
    "(\(format(rect.x, digits: 1)), \(format(rect.y, digits: 1)), \(format(rect.width, digits: 1)) × \(format(rect.height, digits: 1)))"
  }

  /// What makes two events identical work for the duplicate limit.
  private struct Identity: Hashable {
    struct Value: Hashable {
      var key: String
      var value: String?
    }

    var name: String
    var values: [Value]
  }

  // MARK: Unmatched interval ends

  /// End events with no earlier begin in the trace: intervals that began before recording
  /// started and were running from the trace start until their end.
  func unmatchedEnds() -> [EventRecord] {
    var open: [String: [EventRecord]] = [:]
    var unmatched: [EventRecord] = []
    for event in trace.events.sorted(by: { $0.time < $1.time }) {
      switch event.kind {
      case .begin:
        open[event.name, default: []].append(event)
      case .end:
        let index = open[event.name]?.firstIndex {
          $0.intervalID == nil || event.intervalID == nil || $0.intervalID == event.intervalID
        }
        if let index {
          open[event.name]?.remove(at: index)
        } else {
          unmatched.append(event)
        }
      default:
        break
      }
    }
    return unmatched
  }

  // MARK: Event budget

  func eventBudget(_ spec: EventBudget) -> Outcome {
    let window: (start: Double, end: Double)
    switch resolve(spec.window) {
    case .failure(let outcome): return outcome
    case .success(let value): window = value
    }
    // A budget built in code bypasses decoding, which rejects negative limits.
    if let problem = spec.invalidLimit {
      return .inconclusive(
        "\(problem.stringValue) must not be negative, so the budget cannot be judged.",
        window: window
      )
    }
    // When matching work ends: a measure after its duration, an interval at its end event.
    // `nil` means the end is unknown.
    func end(of event: EventRecord) -> Double? {
      switch event.kind {
      case .measure: return event.duration.map { event.time + $0 }
      case .begin:
        return trace.events.first {
          $0.kind == .end && $0.name == event.name && $0.time >= event.time
            && (event.intervalID == nil || $0.intervalID == event.intervalID)
        }?.time
      default: return event.time
      }
    }
    let matching = trace.events.filter {
      spec.name.matches($0.name)
        && ($0.kind == .measure || $0.kind == .instant || $0.kind == .begin)
    }
    var findings: [Finding] = []
    // An unknown end leaves the total unknown; it is reported after the count and duplicate
    // limits, which do not depend on it.
    var unknownDuration: Outcome?
    func markUnknown(_ event: EventRecord) {
      guard spec.maximumTotalDuration != nil, unknownDuration == nil else { return }
      unknownDuration = .inconclusive(
        event.kind == .begin
          ? "\(event.name) began at \(format(event.time)) s and never ended, so its duration is unknown."
          : "\(event.name) at \(format(event.time)) s has no duration, so the total is unknown.",
        window: window
      )
    }
    // Earlier work whose reach into the window is unknown leaves the whole budget unknown.
    var unknownOverlap: Outcome?
    // Work in the window includes work that started earlier and was still running in it.
    var events: [EventRecord] = []
    var total = 0.0
    for event in matching where event.time <= window.end {
      let finish = end(of: event)
      if event.time < window.start {
        guard let finish else {
          // An interval that began earlier and never ended is running throughout the
          // window, so it counts; only its duration is unknown. A measurement without a
          // duration may or may not reach the window, so the count is unknown too.
          if event.kind == .begin {
            events.append(event)
            markUnknown(event)
          } else if unknownOverlap == nil {
            unknownOverlap = .inconclusive(
              "\(event.name) at \(format(event.time)) s has no duration, so it may have run into the window.",
              window: window
            )
          }
          continue
        }
        guard finish > window.start else { continue }
      }
      events.append(event)
      guard let finish else {
        markUnknown(event)
        continue
      }
      // Only the part of the work inside the window counts toward its total.
      total += max(0, min(finish, window.end) - max(event.time, window.start))
    }
    // An end without a begin is work that was already running when recording started.
    for end in unmatchedEnds()
    where spec.name.matches(end.name) && end.time > window.start && window.end >= 0 {
      events.insert(end, at: 0)
      total += max(0, min(end.time, window.end) - max(0, window.start))
    }
    // Too few events may mean the instrumentation did not run; that is reported after the
    // limits, which the recorded events can already break.
    let tooFew: Outcome? =
      events.count < spec.minimumCount
      ? .inconclusive(
        "Only \(events.count) \(spec.name.pattern) events; at least \(spec.minimumCount) expected, so the instrumentation may not have run.",
        window: window
      ) : nil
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
    // The known part of the total can already exceed the budget, since unknown time only adds to it.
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
      var seen: [Identity: (count: Int, first: Double)] = [:]
      for event in events {
        let keys = (spec.identityKeys ?? Array(event.input.keys)).sorted()
        // Structured, so values that contain separators cannot collide.
        let identity = Identity(
          name: event.name,
          values: keys.map { Identity.Value(key: $0, value: event.input[$0]) }
        )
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
    if let unknownOverlap { return preservingFailures(findings, unknownOverlap) }
    if let unknownDuration { return preservingFailures(findings, unknownDuration) }
    if let tooFew { return preservingFailures(findings, tooFew) }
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
    // Measured work that started before the window but was still running in it.
    var unknownOverlap: Outcome?
    for measure in trace.events where measure.kind == .measure && measure.time < window.start {
      guard spec.events.contains(where: { $0.matches(measure.name) }) else { continue }
      guard let duration = measure.duration else {
        // Without a duration it may have run into the window.
        if unknownOverlap == nil {
          unknownOverlap = .inconclusive(
            "\(measure.name) at \(format(measure.time)) s has no duration, so it may have run after settling.",
            window: window
          )
        }
        continue
      }
      guard measure.time + duration > window.start else { continue }
      findings.append(
        Finding(
          time: window.start,
          elementID: measure.name,
          expected: "no \(measure.name) running after settling",
          actual: "measured from \(format(measure.time)) s to \(format(measure.time + duration)) s",
          message: "\(measure.name) was still running when the window started."
        )
      )
    }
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
    // Intervals that began before recording started and ended inside or after the window.
    for end in unmatchedEnds() where end.time > window.start {
      guard spec.events.contains(where: { $0.matches(end.name) }) else { continue }
      findings.append(
        Finding(
          time: window.start,
          elementID: end.name,
          expected: "no \(end.name) running after settling",
          actual: "began before the trace started, ended at \(format(end.time)) s",
          message: "\(end.name) was still running when the window started."
        )
      )
    }
    for event in trace.events
    where event.time >= window.start && event.time <= window.end && event.kind != .state
      && event.kind != .end
    {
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
    var gap: Outcome?
    var tooFew: Outcome?
    if let selector = spec.stillElements {
      let frames = frames(in: window)
      frameCount = frames.count
      // Too few frames is reported only when nothing failed.
      if frames.count < spec.minimumFrames {
        tooFew = .inconclusive(
          "Only \(frames.count) frames in the window; \(spec.minimumFrames) needed.",
          window: window,
          frames: frames.count
        )
      }
      // Judge the samples first; an unsampled interval is reported afterwards.
      gap = unobserved(
        window,
        maximum: spec.maximumSamplingGap,
        leading: spec.maximumLeadingGap,
        frames: frames.count
      )
      var reference: [String: Rect] = [:]
      var reported = Set<String>()
      var lostTracking: (id: String, time: Double)?
      // Elements detached before they were first seen; attaching later is entering the window.
      var detachedBeforeSeen = Set<String>()
      // Elements observed in the sample just before the window. One that is gone in the first
      // window sample may have left after the window began, so its motion is unknown.
      let leadingLimit = spec.maximumLeadingGap ?? defaultMaximumSamplingGap
      var seenJustBefore = Set<String>()
      if let preceding = cadenceFrames.last(where: { $0.time < window.start }),
        window.start - preceding.time <= leadingLimit
      {
        seenJustBefore = Set(
          preceding.observations.filter { selector.matches($0.id) && $0.status == .observed }
            .map(\.id)
        )
      }
      // Group members are recorded only while present, so one missing from the first window
      // sample and observed later appeared during the window.
      let presentAtStart = Set(
        (frames.first?.observations ?? []).filter { selector.matches($0.id) }.map(\.id)
      )
      if let first = frames.first, lostTracking == nil,
        let gone = seenJustBefore.sorted().first(where: {
          first.observation($0)?.status != .observed
        })
      {
        lostTracking = (gone, first.time)
      }
      for frame in frames {
        for observation in frame.observations
        where selector.matches(observation.id) && observation.status == .detached
          && reference[observation.id] == nil
        {
          detachedBeforeSeen.insert(observation.id)
        }
        // A matching element that cannot be resolved before it is first seen is untracked too.
        if lostTracking == nil,
          let unresolved = frame.observations.first(where: {
            selector.matches($0.id) && $0.status == .notFound && reference[$0.id] == nil
          })
        {
          lostTracking = (unresolved.id, frame.time)
        }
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
            let appeared = !presentAtStart.contains(observation.id)
            if detachedBeforeSeen.contains(observation.id) || appeared,
              !reported.contains(observation.id)
            {
              reported.insert(observation.id)
              findings.append(
                Finding(
                  time: frame.time,
                  frameIndex: frame.index,
                  elementID: observation.id,
                  expected: "in the window throughout",
                  actual: detachedBeforeSeen.contains(observation.id)
                    ? "detached, then attached" : "absent, then observed",
                  message: "\(observation.id) entered the window after the transition settled."
                )
              )
            }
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
        return preservingFailures(
          findings,
          .inconclusive(
            "No element matching \(selector.pattern) was observed in the window.",
            window: window,
            frames: frames.count
          )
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
    if let gap { return preservingFailures(findings, gap) }
    if let unknownOverlap { return preservingFailures(findings, unknownOverlap) }
    if let tooFew { return preservingFailures(findings, tooFew) }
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
      // Without a stored callback in the window, a recorded gap can still prove a stall:
      // one that starts in the window, or crosses its start when the preceding interval counts.
      let stalls = trace.gaps.filter { gap in
        gap.elementID == nil && gap.end - gap.start > spec.maximumInterval
          && gap.start <= window.end
          && (gap.start >= window.start
            || (spec.includesPrecedingInterval == true && gap.end > window.start))
      }
      guard !stalls.isEmpty else {
        return .inconclusive("No frames in the window.", window: window, frames: 0)
      }
      return Outcome(
        status: .fail,
        summary:
          "\(stalls.count) recorded callback gaps over \(format(spec.maximumInterval * 1000, digits: 1)) ms; no callback in the window was stored.",
        window: window,
        frames: 0,
        findings: stalls.map { gap in
          Finding(
            time: gap.start,
            expected: "callback interval ≤ \(format(spec.maximumInterval * 1000, digits: 1)) ms",
            actual: "\(format((gap.end - gap.start) * 1000, digits: 1)) ms",
            message:
              "The main thread did not service the display link for \(format((gap.end - gap.start) * 1000, digits: 1)) ms."
          )
        }
      )
    }
    let slice = all[
      (spec.includesPrecedingInterval == true ? max(0, firstIndex - 1) : firstIndex)...
    ].prefix {
      $0.time <= window.end
    }
    let frames = Array(slice)
    // The preceding callback only bounds the first interval; evidence counts callbacks in the window.
    let inWindow = frames.filter { $0.time >= window.start }.count
    // A long interval between two callbacks already proves a stall; too few frames is
    // reported only when nothing failed.
    let tooFewFrames: Outcome? =
      inWindow < spec.minimumFrames
      ? .inconclusive(
        "Only \(inWindow) frames in the window; \(spec.minimumFrames) needed.",
        window: window,
        frames: inWindow
      ) : nil
    var findings: [Finding] = []
    var longest = 0.0
    // The interval that crosses the window end counts too; without a later frame it is unknown.
    var intervals = Array(frames.adjacentPairs())
    // An unknown tail is reported after the intervals that were observed, so a confirmed
    // stall still fails.
    var unknownTail: Outcome?
    if let last = frames.last {
      // The interval after the last callback in the window started inside it, so it counts
      // whenever it is too long, even if most of it falls after the window.
      if let next = all.first(where: { $0.time > window.end }) {
        if next.time - last.time > spec.maximumInterval { intervals.append((last, next)) }
      } else if window.end - last.time > spec.maximumInterval {
        unknownTail = .inconclusive(
          "No display-link callback for the last \(format((window.end - last.time) * 1000, digits: 1)) ms of the window, and the trace ends before the next one.",
          window: window,
          frames: inWindow
        )
      }
    }
    // Callback gaps the probe recorded but whose closing sample was never stored still
    // prove a stall when they start in the window.
    let sampled = intervals.map { ($0.0.time, $0.1.time) }
    for gap in trace.gaps
    where gap.elementID == nil && gap.start <= window.end
      && (gap.start >= window.start
        || (spec.includesPrecedingInterval == true && gap.end > window.start))
      && gap.end - gap.start > spec.maximumInterval
      && !sampled.contains(where: { abs($0.0 - gap.start) < 1e-6 && abs($0.1 - gap.end) < 1e-6 })
    {
      longest = max(longest, gap.end - gap.start)
      findings.append(
        Finding(
          time: gap.start,
          expected: "callback interval ≤ \(format(spec.maximumInterval * 1000, digits: 1)) ms",
          actual: "\(format((gap.end - gap.start) * 1000, digits: 1)) ms",
          message:
            "The main thread did not service the display link for \(format((gap.end - gap.start) * 1000, digits: 1)) ms."
        )
      )
      // The recorded gap answers what the missing tail left unknown.
      if unknownTail != nil, gap.end >= window.end { unknownTail = nil }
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
    if let unknownTail { return preservingFailures(findings, unknownTail) }
    if let tooFewFrames { return preservingFailures(findings, tooFewFrames) }
    let summary =
      findings.isEmpty
      ? "Longest display-link callback interval \(format(longest * 1000, digits: 1)) ms."
      : "\(findings.count) callback intervals over \(format(spec.maximumInterval * 1000, digits: 1)) ms (longest \(format(longest * 1000, digits: 1)) ms)."
    return Outcome(
      status: findings.isEmpty ? .pass : .fail,
      summary: summary,
      window: window,
      frames: inWindow,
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
    let scrubs = trace.events.filter {
      $0.name == "animator.scrub" && $0.input["animator"] == spec.animator
    }
    guard spec.curve.count == 4 else {
      return .inconclusive("The curve needs four control-point values.")
    }
    let samples: [(fraction: Double, linear: Bool, frame: FrameRecord, value: Double)] =
      scrubs.compactMap {
        event in
        guard let fraction = event.input["fraction"].flatMap(Double.init),
          let index = event.input[spec.samplePoint.rawValue].flatMap(Int.init),
          trace.frames.indices.contains(index),
          let rect = trace.frames[index].observation(spec.element)?.frame
        else { return nil }
        return (
          fraction, event.input["scrubsLinearly"] == "true", trace.frames[index],
          spec.edge.value(of: rect)
        )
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
            message:
              "The display after setting fractionComplete does not match the animator's progress."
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
    // An empty sequence has nothing to violate.
    guard !spec.expected.isEmpty else {
      return Outcome(
        status: .pass,
        summary: "No events were expected.",
        window: window,
        frames: nil
      )
    }
    let names = Set(spec.expected.map(\.name))
    let events = trace.events.filter {
      names.contains($0.name) && $0.time >= window.start && $0.time <= window.end
    }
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
      ? ""
      : "{"
        + input.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
        + "}"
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

/// A change in marker visibility found in a recording.
public struct VideoMarkerEdge: Codable, Sendable, Equatable {
  public enum Kind: String, Codable, Sendable { case appeared, disappeared }

  public var kind: Kind
  /// Presentation time of the first frame showing the new state.
  public var videoTime: Double
  public var frameIndex: Int
  /// Time since the previous frame. The change happened somewhere in this interval, so it
  /// bounds this edge's quantization error; `nil` for the first frame of a recording.
  public var precedingInterval: Double?

  public init(kind: Kind, videoTime: Double, frameIndex: Int, precedingInterval: Double? = nil) {
    self.kind = kind
    self.videoTime = videoTime
    self.frameIndex = frameIndex
    self.precedingInterval = precedingInterval
  }
}

public enum VideoSyncError: Error, Equatable, CustomStringConvertible {
  case edgeCountMismatch(markers: Int, edges: Int)
  case notEnoughEdges(Int)

  public var description: String {
    switch self {
    case .edgeCountMismatch(let markers, let edges):
      "The trace has \(markers) marker transitions but the video has \(edges). The recording may have started late or stopped early."
    case .notEnoughEdges(let count):
      "Only \(count) marker transitions were found; at least 2 are needed to estimate alignment error."
    }
  }
}

public enum VideoSyncEstimator {
  /// Aligns the trace clock with the video clock from marker transitions.
  ///
  /// Each transition gives one offset (trace time − video time). The offset is
  /// their median. The error bound is the largest distance of any transition's
  /// offset from that median, plus one video frame, because a transition can land
  /// anywhere within the frame that first shows it.
  public static func estimate(
    markers: [SyncMarker],
    edges: [VideoMarkerEdge],
    videoPath: String,
    frameCount: Int,
    medianFrameInterval: Double
  ) throws -> VideoSyncRecord {
    var traceEdges: [(VideoMarkerEdge.Kind, Double)] = []
    for marker in markers.sorted(by: { $0.shownTime < $1.shownTime }) {
      traceEdges.append((.appeared, marker.shownTime))
      if let hidden = marker.hiddenTime { traceEdges.append((.disappeared, hidden)) }
    }
    let videoEdges = edges.sorted { $0.videoTime < $1.videoTime }
    guard traceEdges.count == videoEdges.count,
      zip(traceEdges, videoEdges).allSatisfy({ $0.0 == $1.kind })
    else {
      throw VideoSyncError.edgeCountMismatch(markers: traceEdges.count, edges: videoEdges.count)
    }
    guard videoEdges.count >= 2 else { throw VideoSyncError.notEnoughEdges(videoEdges.count) }
    let offsets = zip(traceEdges, videoEdges).map { $0.1 - $1.videoTime }.sorted()
    let median =
      offsets.count.isMultiple(of: 2)
      ? (offsets[offsets.count / 2 - 1] + offsets[offsets.count / 2]) / 2
      : offsets[offsets.count / 2]
    let deviation = offsets.map { abs($0 - median) }.max() ?? 0
    return VideoSyncRecord(
      videoPath: videoPath,
      offset: median,
      // Each edge is quantized by the interval before it, which a dropped frame lengthens.
      errorBound: deviation
        + max(medianFrameInterval, videoEdges.compactMap(\.precedingInterval).max() ?? 0),
      matchedEdges: videoEdges.count,
      videoFrameCount: frameCount,
      videoMedianFrameInterval: medianFrameInterval
    )
  }

  /// Converts per-frame marker presence into transitions.
  public static func edges(presence: [(videoTime: Double, visible: Bool)]) -> [VideoMarkerEdge] {
    var edges: [VideoMarkerEdge] = []
    var previous = false
    for (index, frame) in presence.enumerated() where frame.visible != previous {
      edges.append(
        VideoMarkerEdge(
          kind: frame.visible ? .appeared : .disappeared,
          videoTime: frame.videoTime,
          frameIndex: index,
          precedingInterval: index > 0 ? frame.videoTime - presence[index - 1].videoTime : nil
        )
      )
      previous = frame.visible
    }
    return edges
  }
}

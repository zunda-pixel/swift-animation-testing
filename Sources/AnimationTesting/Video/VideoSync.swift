public import Serialization
public import SerializationJSON

/// A change in marker visibility found in a recording.
@JSONSerializable
@JSONDeserializable
public struct VideoMarkerEdge: Sendable, Equatable {
  public enum Kind: String, JSONSerializable, JSONDeserializable, Sendable {
    case appeared, disappeared
  }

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
  /// Aligns the trace with whichever candidate reading of the video matches its marker
  /// transitions best: the one that aligns with the smallest error bound. Each candidate is
  /// the per-frame marker presence read from one possible marker location. When none aligns,
  /// the first candidate's error is thrown.
  public static func estimate(
    markers: [SyncMarker],
    candidates: [[(videoTime: Double, visible: Bool)]],
    videoPath: String,
    medianFrameInterval: Double
  ) throws -> VideoSyncRecord {
    var best: VideoSyncRecord?
    var firstError: (any Error)?
    for presence in candidates {
      do {
        let record = try estimate(
          markers: markers,
          edges: edges(presence: presence),
          videoPath: videoPath,
          frameCount: presence.count,
          medianFrameInterval: medianFrameInterval
        )
        if best.map({ record.errorBound < $0.errorBound }) ?? true { best = record }
      } catch {
        if firstError == nil { firstError = error }
      }
    }
    if let best { return best }
    throw firstError ?? VideoSyncError.notEnoughEdges(0)
  }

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

/// Where the sync marker appears in a recording, and whether a frame shows it.
///
/// Only the marker's own rectangle is inspected, so magenta elsewhere in the app's UI
/// cannot be mistaken for the marker.
public struct VideoMarkerRegion: Sendable, Equatable {
  /// How the window appears in the video. Screen recordings keep the display's native
  /// orientation, so a landscape window can appear rotated.
  public enum Rotation: Sendable, CaseIterable {
    case none, clockwise, upsideDown, counterclockwise
  }

  public var x: Int
  public var y: Int
  public var width: Int
  public var height: Int
  public var rotation: Rotation

  /// The marker rectangle, given in window points, in a video frame of `videoWidth` ×
  /// `videoHeight` pixels that shows the whole window turned by `rotation`.
  public init?(
    marker: Rect,
    window: Size,
    videoWidth: Int,
    videoHeight: Int,
    rotation: Rotation = .none
  ) {
    guard window.width > 0, window.height > 0, videoWidth > 0, videoHeight > 0 else {
      return nil
    }
    // Normalized window coordinates, turned into normalized video coordinates.
    let u0 = marker.x / window.width
    let u1 = (marker.x + marker.width) / window.width
    let v0 = marker.y / window.height
    let v1 = (marker.y + marker.height) / window.height
    let (left, top, right, bottom): (Double, Double, Double, Double) =
      switch rotation {
      case .none: (u0, v0, u1, v1)
      case .clockwise: (1 - v1, u0, 1 - v0, u1)
      case .upsideDown: (1 - u1, 1 - v1, 1 - u0, 1 - v0)
      case .counterclockwise: (v0, 1 - u1, v1, 1 - u0)
      }
    let minX = max(0, Int((left * Double(videoWidth)).rounded(.up)))
    let minY = max(0, Int((top * Double(videoHeight)).rounded(.up)))
    let maxX = min(videoWidth, Int((right * Double(videoWidth)).rounded(.down)))
    let maxY = min(videoHeight, Int((bottom * Double(videoHeight)).rounded(.down)))
    guard maxX > minX, maxY > minY else { return nil }
    self.x = minX
    self.y = minY
    self.width = maxX - minX
    self.height = maxY - minY
    self.rotation = rotation
  }

  /// The regions for each rotation whose shape fits the video, within 5 %.
  public static func candidates(
    marker: Rect,
    window: Size,
    videoWidth: Int,
    videoHeight: Int
  ) -> [VideoMarkerRegion] {
    guard window.width > 0, window.height > 0, videoHeight > 0 else { return [] }
    let video = Double(videoWidth) / Double(videoHeight)
    let upright = window.width / window.height
    func fits(_ aspect: Double) -> Bool { abs(video / aspect - 1) < 0.05 }
    return Rotation.allCases.compactMap { rotation in
      let turned = rotation == .clockwise || rotation == .counterclockwise
      guard fits(turned ? 1 / upright : upright) else { return nil }
      return VideoMarkerRegion(
        marker: marker,
        window: window,
        videoWidth: videoWidth,
        videoHeight: videoHeight,
        rotation: rotation
      )
    }
  }

  /// Whether most sampled pixels in the middle of the region are saturated magenta.
  /// The edges are skipped, since scaling blends them with the surrounding UI.
  public func showsMarker(
    samplesPerSide: Int = 8,
    pixel: (_ x: Int, _ y: Int) -> (red: UInt8, green: UInt8, blue: UInt8)
  ) -> Bool {
    let inset = 0.2
    var matching = 0
    var total = 0
    for row in 0..<samplesPerSide {
      for column in 0..<samplesPerSide {
        let fx = inset + (1 - 2 * inset) * (Double(column) + 0.5) / Double(samplesPerSide)
        let fy = inset + (1 - 2 * inset) * (Double(row) + 0.5) / Double(samplesPerSide)
        let color = pixel(x + Int(fx * Double(width)), y + Int(fy * Double(height)))
        total += 1
        if color.red > 220, color.blue > 220, color.green < 40 { matching += 1 }
      }
    }
    return matching * 2 > total
  }
}

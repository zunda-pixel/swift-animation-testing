#if os(macOS)
  import AnimationTesting
  import AVFoundation
  import Foundation
  import CoreMedia
  import CoreVideo

  /// Reads a screen recording and reports, per frame, whether the sync marker is visible.
  enum VideoMarkerReader {
    struct Result {
      /// Per-frame marker presence for each marker location that fits the video.
      var candidates: [[(videoTime: Double, visible: Bool)]]
      var medianFrameInterval: Double
    }

    /// A frame shows the marker when most of the marker's own rectangle is saturated magenta.
    /// `marker` and `window` are in window points; the video must show the whole window,
    /// possibly rotated. Each rotation that fits the video is read; aligning with the trace
    /// picks the one whose transitions match.
    static func read(_ url: URL, marker: Rect, window: Size) async throws -> Result {
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw CLIError.data("No video track in \(url.path)")
      }
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
      )
      let provider = reader.outputProvider(for: output)
      try reader.start()
      var times: [Double] = []
      var visible: [[Bool]] = []
      var regions: [VideoMarkerRegion]?
      while let sample = try await provider.next() {
        let measurement = try sample.withUnsafeSampleBuffer { buffer -> (Double, [Bool])? in
          let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
          guard let image = CMSampleBufferGetImageBuffer(buffer) else { return nil }
          if regions == nil {
            regions = VideoMarkerRegion.candidates(
              marker: marker,
              window: window,
              videoWidth: CVPixelBufferGetWidth(image),
              videoHeight: CVPixelBufferGetHeight(image)
            )
          }
          guard let regions, !regions.isEmpty else {
            throw CLIError.data(
              "The video's shape does not match the window, so the sync marker cannot be located."
            )
          }
          return (time, regions.map { showsMarker(image, region: $0) })
        }
        if let (time, shown) = measurement {
          times.append(time)
          visible.append(shown)
        }
      }
      let candidates = (0..<(regions?.count ?? 0)).map { index in
        zip(times, visible).map { (videoTime: $0, visible: $1[index]) }
      }
      let intervals = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
      return Result(
        candidates: candidates,
        medianFrameInterval: intervals.isEmpty ? 0 : intervals[intervals.count / 2]
      )
    }

    private static func showsMarker(_ image: CVPixelBuffer, region: VideoMarkerRegion) -> Bool {
      CVPixelBufferLockBaseAddress(image, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
      guard let base = unsafe CVPixelBufferGetBaseAddress(image) else { return false }
      let rowBytes = CVPixelBufferGetBytesPerRow(image)
      let pixels = unsafe base.assumingMemoryBound(to: UInt8.self)
      return region.showsMarker { x, y in
        // BGRA.
        let offset = y * rowBytes + x * 4
        return unsafe (red: pixels[offset + 2], green: pixels[offset + 1], blue: pixels[offset])
      }
    }
  }
#else
#endif

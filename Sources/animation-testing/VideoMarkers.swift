#if os(macOS)
    import AnimationTesting
    import AVFoundation
    import Foundation
    import CoreMedia
    import CoreVideo

    /// Reads a screen recording and reports, per frame, whether the sync marker is visible.
    enum VideoMarkerReader {
        struct Result {
            var presence: [(videoTime: Double, visible: Bool)]
            var medianFrameInterval: Double
        }

        /// A frame shows the marker when enough sampled pixels are saturated magenta.
        static func read(_ url: URL, minimumPixels: Int = 40, stride step: Int = 6) async throws -> Result {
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
            var presence: [(Double, Bool)] = []
            while let sample = try await provider.next() {
                let measurement = sample.withUnsafeSampleBuffer { buffer -> (Double, Int)? in
                    let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                    guard let image = CMSampleBufferGetImageBuffer(buffer) else { return nil }
                    return (time, countMarkerPixels(image, step: step))
                }
                if let (time, count) = measurement {
                    presence.append((time, count >= minimumPixels))
                }
            }
            let intervals = zip(presence, presence.dropFirst()).map { $1.0 - $0.0 }.sorted()
            return Result(
                presence: presence.map { (videoTime: $0.0, visible: $0.1) },
                medianFrameInterval: intervals.isEmpty ? 0 : intervals[intervals.count / 2]
            )
        }

        private static func countMarkerPixels(_ image: CVPixelBuffer, step: Int) -> Int {
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            guard let base = unsafe CVPixelBufferGetBaseAddress(image) else { return 0 }
            let width = CVPixelBufferGetWidth(image)
            let height = CVPixelBufferGetHeight(image)
            let rowBytes = CVPixelBufferGetBytesPerRow(image)
            let pixels = unsafe base.assumingMemoryBound(to: UInt8.self)
            var count = 0
            for y in Swift.stride(from: 0, to: height, by: step) {
                for x in Swift.stride(from: 0, to: width, by: step) {
                    let offset = y * rowBytes + x * 4
                    // BGRA: magenta has high blue and red with low green.
                    let blue = unsafe pixels[offset]
                    let green = unsafe pixels[offset + 1]
                    let red = unsafe pixels[offset + 2]
                    if red > 220, blue > 220, green < 40 { count += 1 }
                }
            }
            return count
        }
    }
#else
#endif

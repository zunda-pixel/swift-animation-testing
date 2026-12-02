import AVFoundation
import CoreVideo

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let asset = AVURLAsset(url: url)
let track = try await asset.loadTracks(withMediaType: .video).first!
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(
    track: track,
    outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
)
reader.add(output)
reader.startReading()
var index = 0
while let sample = output.copyNextSampleBuffer() {
    let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
    guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    let w = CVPixelBufferGetWidth(buffer)
    let h = CVPixelBufferGetHeight(buffer)
    let row = CVPixelBufferGetBytesPerRow(buffer)
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    var counts = [0, 0, 0, 0]
    let size = 200
    for (c, (x0, y0)) in [(0, 0), (w - size, 0), (0, h - size), (w - size, h - size)].enumerated() {
        for y in stride(from: y0, to: y0 + size, by: 4) {
            for x in stride(from: x0, to: x0 + size, by: 4) {
                let p = base + y * row + x * 4
                if p[2] > 220 && p[1] < 40 && p[0] > 220 { counts[c] += 1 }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    print(index, String(format: "%.4f", pts), counts.map(String.init).joined(separator: ","))
    index += 1
}

import OSLog
import QuartzCore
import UIKit

// Proof-of-concept probe. Not part of the app.

/// The JSON written to `tmp/poc-trace.json`. Optional values that are `nil` are left out,
/// so the keys match what `compare.py` and the notes read.
private struct PoCTrace: Encodable {
  struct Frame: Encodable {
    var t: Double
    var target: Double
    var now: Double
  }

  struct Sample: Encodable {
    var id: String
    var t: Double
    var phase: String
    var missing: Bool?
    var now: Double?
    var x: Double?
    var y: Double?
    var w: Double?
    var h: Double?
    var alpha: Float?
    var fromPresentation: Bool?
  }

  struct Event: Encodable {
    var name: String
    var kind: String
    var t: Double
    var input: [String: String]?
    var duration: Double?
  }

  struct Marker: Encodable {
    var name: String
    var added: Double
    var nextFrameTarget: Double
  }

  struct SamplingCost: Encodable {
    var count: Int
    var total: Double
    var p50: Double
    var max: Double
  }

  struct Screen: Encodable {
    var w: Double
    var h: Double
    var scale: Double
  }

  var sampling: Bool
  var frames: [Frame]
  var samples: [Sample]
  var events: [Event]
  var markers: [Marker]
  var samplingCost: SamplingCost
  var screen: Screen
  var maximumFPS: Int
}

@MainActor
final class PoC: NSObject {
  static let shared = PoC()
  private let signposter = OSSignposter(
    subsystem: "com.example.SidebarChatApp.poc",
    category: .pointsOfInterest
  )
  private var intervals: [String: OSSignpostIntervalState] = [:]
  private var link: CADisplayLink?
  private weak var window: UIWindow?
  private var frames: [PoCTrace.Frame] = []
  private var samples: [PoCTrace.Sample] = []
  private var events: [PoCTrace.Event] = []
  private var markers: [PoCTrace.Marker] = []
  private var samplingCost: [Double] = []
  private var sampling = true
  private var active = false
  private var markerView: UIView?

  func startIfRequested(window: UIWindow) {
    let env = ProcessInfo.processInfo.environment
    guard env["POC_MODE"] != nil else { return }
    sampling = env["POC_SAMPLING"] != "0"
    self.window = window
    Task {
      try? await Task.sleep(for: .seconds(1.0))
      selectChatTab()
      try? await Task.sleep(for: .seconds(2.0))
      await run()
    }
  }

  private var tabs: UITabBarController? { window?.rootViewController as? UITabBarController }
  private var chat: ChatSplitViewController? {
    (tabs?.selectedViewController as? ChatTabViewController)?.chat
  }

  private func selectChatTab() {
    guard let tabs, let tab = tabs.tabs.first(where: { $0.identifier == "chat" }) else { return }
    tabs.selectedTab = tab
  }

  /// Select at 0.5 s, show the end marker at 2.5 s and finish at 3.2 s after the start marker.
  private func run() async {
    active = true
    let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
    flashMarker("start")
    try? await Task.sleep(for: .seconds(0.5))
    event("action.select", ["row": "0"], duration: 0)
    chat?.list.toggleSelection(at: IndexPath(item: 0, section: 0))
    try? await Task.sleep(for: .seconds(2.0))
    flashMarker("end")
    try? await Task.sleep(for: .seconds(0.7))
    finish()
  }

  private func flashMarker(_ name: String) {
    guard let window else { return }
    let view = UIView(frame: CGRect(x: 0, y: window.bounds.height - 40, width: 40, height: 40))
    view.backgroundColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
    view.isUserInteractionEnabled = false
    window.addSubview(view)
    markerView = view
    markers.append(
      PoCTrace.Marker(
        name: name,
        added: CACurrentMediaTime(),
        nextFrameTarget: link?.targetTimestamp ?? 0
      )
    )
    Task {
      try? await Task.sleep(for: .seconds(0.1))
      view.removeFromSuperview()
      markers.append(
        PoCTrace.Marker(
          name: name + ".removed",
          added: CACurrentMediaTime(),
          nextFrameTarget: link?.targetTimestamp ?? 0
        )
      )
    }
  }

  private var pendingTimestamp: CFTimeInterval?
  private var observer: CFRunLoopObserver?

  @objc private func tick(_ link: CADisplayLink) {
    frames.append(
      PoCTrace.Frame(t: link.timestamp, target: link.targetTimestamp, now: CACurrentMediaTime())
    )
    sample(phase: "link", timestamp: link.timestamp)
    pendingTimestamp = link.timestamp
    if observer == nil {
      let observer = CFRunLoopObserverCreateWithHandler(
        nil,
        CFRunLoopActivity.beforeWaiting.rawValue,
        true,
        2_000_001
      ) { _, _ in
        MainActor.assumeIsolated {
          guard let t = PoC.shared.pendingTimestamp else { return }
          PoC.shared.pendingTimestamp = nil
          PoC.shared.sample(phase: "commit", timestamp: t)
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      self.observer = observer
    }
  }

  private func sample(phase: String, timestamp: CFTimeInterval) {
    let start = CACurrentMediaTime()
    guard sampling, let window, let chat, let windowLayer = window.layer.presentation() else {
      return
    }
    func record(_ id: String, _ view: UIView?) {
      guard let view, view.window != nil else {
        samples.append(PoCTrace.Sample(id: id, t: timestamp, phase: phase, missing: true))
        return
      }
      let layer = view.layer.presentation() ?? view.layer
      let rect = layer.convert(layer.bounds, to: windowLayer)
      var opacity = Float(1)
      var cursor: CALayer? = layer
      while let current = cursor {
        opacity *= current.opacity
        cursor = current.superlayer
      }
      samples.append(
        PoCTrace.Sample(
          id: id,
          t: timestamp,
          phase: phase,
          now: CACurrentMediaTime(),
          x: rect.minX,
          y: rect.minY,
          w: rect.width,
          h: rect.height,
          alpha: opacity,
          fromPresentation: view.layer.presentation() != nil
        )
      )
    }
    record("pane.list", chat.list.view)
    record("pane.detailRoot", chat.detailNavigation?.topViewController?.view)
    record("pane.detail", chat.detailNavigation?.view)
    let bar = chat.detailNavigation?.navigationBar
    record("title.detail", bar.flatMap { findLabel(in: $0) })
    for cell in chat.messages.collectionView.visibleCells {
      guard let path = chat.messages.collectionView.indexPath(for: cell) else { continue }
      record("message.\(path.item)", cell.contentView)
    }
    if phase == "commit" { samplingCost.append(CACurrentMediaTime() - start) }
  }

  private func findLabel(in view: UIView) -> UILabel? {
    if let label = view as? UILabel, label.text == "Alex Morgan" { return label }
    for subview in view.subviews { if let label = findLabel(in: subview) { return label } }
    return nil
  }

  func begin(_ name: String) {
    guard active else { return }
    intervals[name] = signposter.beginAnimationInterval(
      "transition",
      id: signposter.makeSignpostID(),
      "\(name, privacy: .public)"
    )
    events.append(PoCTrace.Event(name: name, kind: "begin", t: CACurrentMediaTime()))
  }

  func end(_ name: String) {
    guard active else { return }
    if let state = intervals.removeValue(forKey: name) {
      signposter.endInterval("transition", state)
    }
    events.append(PoCTrace.Event(name: name, kind: "end", t: CACurrentMediaTime()))
  }

  func event(_ name: String, _ input: [String: String], duration: Double) {
    guard active else { return }
    signposter.emitEvent(
      "measure",
      "\(name, privacy: .public) \(input["item"] ?? "", privacy: .public)"
    )
    events.append(
      PoCTrace.Event(
        name: name,
        kind: "instant",
        t: CACurrentMediaTime(),
        input: input,
        duration: duration
      )
    )
  }

  private func finish() {
    link?.invalidate()
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    active = false
    let costs = samplingCost.sorted()
    let output = PoCTrace(
      sampling: sampling,
      frames: frames,
      samples: samples,
      events: events,
      markers: markers,
      samplingCost: PoCTrace.SamplingCost(
        count: costs.count,
        total: costs.reduce(0, +),
        p50: costs.isEmpty ? 0 : costs[costs.count / 2],
        max: costs.last ?? 0
      ),
      screen: PoCTrace.Screen(
        w: Double(window?.bounds.width ?? 0),
        h: Double(window?.bounds.height ?? 0),
        scale: Double(window?.traitCollection.displayScale ?? 0)
      ),
      maximumFPS: window?.windowScene?.screen.maximumFramesPerSecond ?? 0
    )
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("poc-trace.json")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted]
    let data = try! encoder.encode(output)
    try! data.write(to: url)
    print("POC_TRACE \(url.path)")
  }
}

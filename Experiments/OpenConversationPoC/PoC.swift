import OSLog
import QuartzCore
import UIKit

// Proof-of-concept probe. Not part of the app.
@MainActor
final class PoC: NSObject {
    static let shared = PoC()
    private let signposter = OSSignposter(subsystem: "com.example.SidebarChatApp.poc", category: .pointsOfInterest)
    private var intervals: [String: OSSignpostIntervalState] = [:]
    private var link: CADisplayLink?
    private weak var window: UIWindow?
    private var frames: [[String: Any]] = []
    private var samples: [[String: Any]] = []
    private var events: [[String: Any]] = []
    private var markers: [[String: Any]] = []
    private var samplingCost: [Double] = []
    private var sampling = true
    private var active = false
    private var markerView: UIView?

    func startIfRequested(window: UIWindow) {
        let env = ProcessInfo.processInfo.environment
        guard env["POC_MODE"] != nil else { return }
        sampling = env["POC_SAMPLING"] != "0"
        self.window = window
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.selectChatTab() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { self.run() }
    }

    private var tabs: UITabBarController? { window?.rootViewController as? UITabBarController }
    private var chat: ChatSplitViewController? { (tabs?.selectedViewController as? ChatTabViewController)?.chat }

    private func selectChatTab() {
        guard let tabs, let tab = tabs.tabs.first(where: { $0.identifier == "chat" }) else { return }
        tabs.selectedTab = tab
    }

    private func run() {
        active = true
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        flashMarker("start")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.event("action.select", ["row": "0"], duration: 0)
            self.chat?.list.toggleSelection(at: IndexPath(item: 0, section: 0))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.flashMarker("end") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { self.finish() }
    }

    private func flashMarker(_ name: String) {
        guard let window else { return }
        let view = UIView(frame: CGRect(x: 0, y: window.bounds.height - 40, width: 40, height: 40))
        view.backgroundColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)
        view.isUserInteractionEnabled = false
        window.addSubview(view)
        markerView = view
        markers.append(["name": name, "added": CACurrentMediaTime(), "nextFrameTarget": link?.targetTimestamp ?? 0])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            view.removeFromSuperview()
            self.markers.append([
                "name": name + ".removed", "added": CACurrentMediaTime(),
                "nextFrameTarget": self.link?.targetTimestamp ?? 0,
            ])
        }
    }

    private var pendingTimestamp: CFTimeInterval?
    private var observer: CFRunLoopObserver?

    @objc private func tick(_ link: CADisplayLink) {
        frames.append(["t": link.timestamp, "target": link.targetTimestamp, "now": CACurrentMediaTime()])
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
        guard sampling, let window, let chat, let windowLayer = window.layer.presentation() else { return }
        func record(_ id: String, _ view: UIView?) {
            guard let view, view.window != nil else {
                samples.append(["id": id, "t": timestamp, "phase": phase, "missing": true])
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
            samples.append([
                "id": id,
                "t": timestamp,
                "phase": phase,
                "now": CACurrentMediaTime(),
                "x": rect.minX,
                "y": rect.minY,
                "w": rect.width,
                "h": rect.height,
                "alpha": opacity,
                "fromPresentation": view.layer.presentation() != nil,
            ])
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
        events.append(["name": name, "kind": "begin", "t": CACurrentMediaTime()])
    }

    func end(_ name: String) {
        guard active else { return }
        if let state = intervals.removeValue(forKey: name) { signposter.endInterval("transition", state) }
        events.append(["name": name, "kind": "end", "t": CACurrentMediaTime()])
    }

    func event(_ name: String, _ input: [String: String], duration: Double) {
        guard active else { return }
        signposter.emitEvent("measure", "\(name, privacy: .public) \(input["item"] ?? "", privacy: .public)")
        events.append([
            "name": name, "kind": "instant", "t": CACurrentMediaTime(), "input": input, "duration": duration,
        ])
    }

    private func finish() {
        link?.invalidate()
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        active = false
        let costs = samplingCost.sorted()
        let output: [String: Any] = [
            "sampling": sampling, "frames": frames, "samples": samples, "events": events, "markers": markers,
            "samplingCost": [
                "count": costs.count, "total": costs.reduce(0, +), "p50": costs.isEmpty ? 0 : costs[costs.count / 2],
                "max": costs.last ?? 0,
            ],
            "screen": [
                "w": window?.bounds.width ?? 0, "h": window?.bounds.height ?? 0,
                "scale": window?.traitCollection.displayScale ?? 0,
            ],
            "maximumFPS": window?.windowScene?.screen.maximumFramesPerSecond ?? 0,
        ]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("poc-trace.json")
        let data = try! JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted])
        try! data.write(to: url)
        print("POC_TRACE \(url.path)")
    }
}

#if canImport(UIKit)
    public import UIKit

    @MainActor
    public enum EnvironmentCapture {
        public static func capture(
            window: UIWindow?,
            buildConfiguration: String,
            slowAnimations: SlowAnimationsRecord
        ) -> EnvironmentRecord {
            let bundle = Bundle.main
            let process = ProcessInfo.processInfo
            let device = UIDevice.current
            let simulatorModel = process.environment["SIMULATOR_MODEL_IDENTIFIER"]
            let traits = window?.traitCollection ?? UITraitCollection.current
            let screen = window?.windowScene?.screen
            // Read the battery state without changing the app's own monitoring setting.
            let wasMonitoringBattery = device.isBatteryMonitoringEnabled
            device.isBatteryMonitoringEnabled = true
            defer { device.isBatteryMonitoringEnabled = wasMonitoringBattery }
            var notes: [String: String] = [:]
            if let name = process.environment["SIMULATOR_DEVICE_NAME"] { notes["simulatorDeviceName"] = name }
            if let orientation = window?.windowScene?.effectiveGeometry.interfaceOrientation {
                notes["interfaceOrientation"] = describe(orientation)
            }
            return EnvironmentRecord(
                appBundleID: bundle.bundleIdentifier ?? "unknown",
                appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                buildConfiguration: buildConfiguration,
                osName: device.systemName,
                osVersion: device.systemVersion,
                deviceModel: simulatorModel ?? machineIdentifier(),
                isSimulator: simulatorModel != nil,
                screenSize: Size(screen?.bounds.size ?? .zero),
                windowSize: Size(window?.bounds.size ?? .zero),
                displayScale: Double(traits.displayScale),
                maximumFramesPerSecond: screen?.maximumFramesPerSecond ?? 0,
                appearance: traits.userInterfaceStyle == .dark
                    ? "dark" : traits.userInterfaceStyle == .light ? "light" : "unspecified",
                contentSizeCategory: traits.preferredContentSizeCategory.rawValue,
                slowAnimations: slowAnimations,
                thermalState: describe(process.thermalState),
                lowPowerMode: process.isLowPowerModeEnabled,
                batteryState: describe(device.batteryState),
                notes: notes
            )
        }

        private static func machineIdentifier() -> String {
            var info = utsname()
            // utsname.machine is a fixed-size C character tuple.
            unsafe uname(&info)
            return withUnsafeBytes(of: info.machine) { buffer in
                unsafe String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
            }
        }

        private static func describe(_ state: ProcessInfo.ThermalState) -> String {
            switch state {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "unknown"
            }
        }

        private static func describe(_ state: UIDevice.BatteryState) -> String {
            switch state {
            case .unplugged: "unplugged"
            case .charging: "charging"
            case .full: "full"
            case .unknown: "unknown"
            @unknown default: "unknown"
            }
        }

        private static func describe(_ orientation: UIInterfaceOrientation) -> String {
            switch orientation {
            case .portrait: "portrait"
            case .portraitUpsideDown: "portraitUpsideDown"
            case .landscapeLeft: "landscapeLeft"
            case .landscapeRight: "landscapeRight"
            case .unknown: "unknown"
            @unknown default: "unknown"
            }
        }
    }

    /// Measures whether UIKit animations run slower than requested, as they do with
    /// the Simulator's Slow Animations setting, by animating a 1 pt view and reading
    /// its presentation opacity after a known host-time delay.
    @MainActor
    public enum SlowAnimationsCalibration {
        public static func measure(in window: UIWindow, completion: @escaping @MainActor (SlowAnimationsRecord) -> Void)
        {
            let view = UIView(frame: CGRect(x: -4, y: -4, width: 1, height: 1))
            view.isUserInteractionEnabled = false
            view.alpha = 0
            window.addSubview(view)
            let duration = 1.0
            let delay = 0.25
            var start = 0.0
            UIView.animate(withDuration: duration, delay: 0, options: [.curveLinear]) {
                view.alpha = 1
            }
            start = CACurrentMediaTime()
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let elapsed = CACurrentMediaTime() - start
                let progress = Double(view.layer.presentation()?.opacity ?? -1)
                view.layer.removeAllAnimations()
                view.removeFromSuperview()
                let method =
                    "UIView.animate(withDuration: 1, .curveLinear) alpha progress after \(Int((elapsed * 1000).rounded())) ms of host time"
                guard progress >= 0, elapsed > 0 else {
                    completion(
                        SlowAnimationsRecord(
                            state: .unknown,
                            measuredSpeed: nil,
                            method: method + "; no presentation layer"
                        )
                    )
                    return
                }
                let speed = progress * duration / elapsed
                let state: SlowAnimationsRecord.State =
                    speed < 0.5 ? .enabled : speed > 0.75 && speed < 1.3 ? .disabled : .unknown
                completion(SlowAnimationsRecord(state: state, measuredSpeed: speed, method: method))
            }
        }
    }

    extension Size {
        init(_ size: CGSize) {
            self.init(width: Double(size.width), height: Double(size.height))
        }
    }
#endif

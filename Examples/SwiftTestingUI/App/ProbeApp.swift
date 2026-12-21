import AnimationTesting
import UIKit

@main @MainActor
final class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: "Probe", sessionRole: session.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

@MainActor final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    window.rootViewController = ProbeController()
    window.makeKeyAndVisible()
    self.window = window
  }
}

@MainActor final class ProbeController: UIViewController {
  let panel = UIView()
  let output = UILabel()
  var probe: AnimationProbe?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    panel.backgroundColor = .systemTeal
    panel.accessibilityIdentifier = "panel"
    panel.isAccessibilityElement = true
    panel.accessibilityLabel = "Probe panel"
    panel.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(panel)
    let start = UIButton(type: .system)
    start.setTitle("Start capture", for: .normal)
    start.addAction(UIAction { [weak self] _ in self?.start() }, for: .touchUpInside)
    let finish = UIButton(type: .system)
    finish.setTitle("Finish capture", for: .normal)
    finish.addAction(UIAction { [weak self] _ in self?.finish() }, for: .touchUpInside)
    output.text = "Ready"
    output.accessibilityIdentifier = "trace-output"
    let controls = UIStackView(arrangedSubviews: [start, finish, output])
    controls.axis = .vertical
    controls.spacing = 12
    controls.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(controls)
    NSLayoutConstraint.activate([
      controls.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      controls.bottomAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.bottomAnchor,
        constant: -20
      ),
      panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
      panel.trailingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.trailingAnchor,
        constant: -24
      ),
      panel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
      panel.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -20),
    ])
  }

  func start() {
    guard let window = view.window else { return }
    let probe = AnimationProbe(
      scenario: ScenarioRecord(id: "hinge", driver: "XCUIAutomation"),
      configuration: .init(buildConfiguration: "Debug")
    )
    probe.track("panel") { [weak self] in self?.panel }
    probe.start(in: window)
    self.probe = probe
    output.text = "Capturing"
    output.accessibilityValue = nil
  }

  func finish() {
    guard let probe else { return }
    do {
      let trace = probe.finish(completion: Completion(status: .finished))
      output.accessibilityValue = try trace.encoded().base64EncodedString()
      output.text = "Trace ready"
    } catch { output.text = String(describing: error) }
    self.probe = nil
  }
}

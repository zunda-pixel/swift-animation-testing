public import CoreGraphics
public import XCUIAutomation

/// A hinge angle in radians, from closed (0) to fully open (π).
public struct HingeAngle: Sendable, Equatable {
  public let radians: CGFloat

  public init(radians: CGFloat) throws {
    guard radians.isFinite, (0...CGFloat.pi).contains(radians) else {
      throw HingeError.invalidAngle
    }
    self.radians = radians
  }

  private init(validated radians: CGFloat) { self.radians = radians }
  public static let closed = Self(validated: 0)
  public static let halfOpen = Self(validated: .pi / 2)
  public static let open = Self(validated: .pi)
}

public enum HingeError: Error, Equatable, CustomStringConvertible {
  case invalidAngle
  case invalidTimeout
  case timedOut
  case unavailable
  case physicalClosureCannotBeRestored

  public var description: String {
    switch self {
    case .invalidAngle: "The hinge angle must be finite and between 0 and π radians."
    case .invalidTimeout: "The hinge timeout must be greater than zero."
    case .timedOut: "The device did not report the requested hinge angle before the timeout."
    case .unavailable: "The UI test device has no hinge."
    case .physicalClosureCannotBeRestored:
      "A closed physical device cannot be reopened programmatically. Use open angles for scoped hinge tests."
    }
  }
}

/// Device operations for UI test runners. Use a serialized suite when sharing one device.
@MainActor
public enum AnimationHinge {
  /// Sets an angle for the body and restores the previous angle even if the body throws.
  /// Angle readback is not a layout assertion: wait for the app's expected UI in the body.
  public static func withAngle<Value>(
    _ angle: HingeAngle,
    on device: XCUIDevice = .shared,
    timeout: Duration = .seconds(5),
    performing body: @MainActor () async throws -> Value
  ) async throws -> Value {
    guard timeout > .zero else { throw HingeError.invalidTimeout }
    guard let hinge = device.hinge else { throw HingeError.unavailable }
    let original = hinge.angle
    #if !targetEnvironment(simulator)
      // Closing a physical device would make the deferred restoration unsupported.
      guard original > 0, angle.radians > 0 else {
        throw HingeError.physicalClosureCannotBeRestored
      }
    #endif
    let outcome: Result<Value, any Error>
    do {
      try Task.checkCancellation()
      // Drain a native change before restoring it; a cancelled caller must not
      // mistake the still-visible original angle for a completed restoration.
      let setting = Task { @MainActor in
        try await setAngle(angle.radians, on: hinge, timeout: timeout)
      }
      try await setting.value
      try Task.checkCancellation()
      outcome = .success(try await body())
    } catch {
      outcome = .failure(error)
    }
    // Restoration must still wait for readback when the body was cancelled.
    let restoration = Task { @MainActor in
      try await setAngle(original, on: hinge, timeout: timeout)
    }
    do {
      try await restoration.value
    } catch {
      let bodyError: (any Error)?
      if case .failure(let failure) = outcome { bodyError = failure } else { bodyError = nil }
      throw HingeRestorationError(bodyError: bodyError, restorationError: error)
    }
    return try outcome.get()
  }

  private static func setAngle(
    _ angle: CGFloat,
    on hinge: XCUIHinge,
    timeout: Duration
  ) async throws {
    try Task.checkCancellation()
    hinge.angle = angle
    let clock = ContinuousClock()
    let start = clock.now
    while true {
      try Task.checkCancellation()
      let current = hinge.angle
      if current.isFinite, abs(current - angle) <= 0.001 { return }
      guard start.duration(to: clock.now) < timeout else { throw HingeError.timedOut }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}

/// Preserves both failures when a failed body also cannot restore the device.
public struct HingeRestorationError: Error, CustomStringConvertible {
  public let bodyError: (any Error)?
  public let restorationError: any Error
  public var description: String {
    "Could not restore the hinge: \(restorationError). Body error: \(bodyError.map(String.init(describing:)) ?? "none")."
  }
}

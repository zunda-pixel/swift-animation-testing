# Run Swift Testing UI scenarios on iPhone Duo

This example uses a Swift Testing UI test target, `XCUIAutomation`, and the two
Animation Testing adapters. The app records a real `AnimationProbe` trace. Each
parameterized case sets the hinge to closed, half-open, or open, verifies the app's
panel, evaluates the recorded geometry, and attaches the report, trace, and screenshot.
The other cases check restoration after a thrown error and task cancellation.

Use an iPhone Duo **simulator** for the complete suite. Closing and reopening a physical
Duo programmatically is not supported. The scoped helper rejects that operation before
calling the device API. Physical-device execution has not been verified.

1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen) if it is not available.
2. Generate the project from this directory:

   ```sh
   xcodegen generate
   ```

3. Run the UI tests on a dedicated Duo simulator:

   ```sh
   xcodebuild -project SwiftTestingUI.xcodeproj -scheme SwiftTestingUI \
     -destination 'id=<Duo simulator UUID>' \
     -derivedDataPath /tmp/animation-ui-build \
     -resultBundlePath /tmp/animation-ui.xcresult test
   ```

4. Inspect the result bundle. Every angle must have `report.txt`, `report.json`,
   `trace.json`, and `hinge.png` attachments. The required `panel-visible` check must pass.
   The device must return to its original angle after every case.

The generated project is ignored by Git and uses this checkout as a local package.
The suite is serialized because all cases control the same device. Do not run another
suite that changes that device's hinge at the same time. The helper waits for angle
readback within 0.001 radians. An angle alone does not establish the app's layout:
assert the expected UI after changing it.

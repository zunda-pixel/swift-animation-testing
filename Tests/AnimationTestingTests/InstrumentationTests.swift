import AnimationTesting
import Testing

@MainActor
private final class RecordingSink: InstrumentationSink {
    var events: [EventRecord] = []
    let clockOrigin: Double = 0
    func record(_ event: EventRecord) { events.append(event) }
}

@Suite struct InstrumentationTests {
    @MainActor @Test func measureRecordsTheInputsFromBeforeTheWork() {
        let instrumentation = AnimationInstrumentation(subsystem: "com.example.tests")
        let sink = RecordingSink()
        instrumentation.sink = sink
        var width = 320
        instrumentation.measure("layout", input: ["width": "\(width)"]) { width = 640 }
        #expect(sink.events.first?.input["width"] == "320")
        #expect(sink.events.first?.kind == .measure)
    }
}

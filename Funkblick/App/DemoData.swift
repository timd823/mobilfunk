import FunkCore
import Foundation

/// Made-up drives for the simulator, where nothing real can be recorded.
enum DemoData {
    static func seed() async {
        #if targetEnvironment(simulator)
        guard await SampleStore.shared.isEmpty else { return }
        let samples = await Task.detached { Demo.history(end: Date()) }.value
        try? await SampleStore.shared.append(samples)
        #endif
    }
}

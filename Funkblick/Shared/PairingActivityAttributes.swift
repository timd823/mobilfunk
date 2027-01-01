import ActivityKit
import Foundation

/// Live Activity shown while pairing by code. Compiled into the app and the widget extension.
struct PairingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: String, Codable { case waiting, connecting, code, done, failed }
        var step: Step
        /// Already grouped for display ("123 456"); only set for `.code`.
        var code: String?
        var text: String
    }
}

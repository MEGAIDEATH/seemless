import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Live Activity for "Receive from Computer": how far songs from the computer are, on the lock screen and in the
/// Dynamic Island. Updated by the app itself while it receives.
@available(iOS 16.1, *)
struct ReceivingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Step: String, Codable { case waiting, arriving, adding, done, problem }
        var step: Step
        /// The file or song it is about.
        var name: String
        var detail: String
        /// 0…1; nil while nothing can be measured.
        var fraction: Double?
    }
    var startedAt: Date
}
#endif

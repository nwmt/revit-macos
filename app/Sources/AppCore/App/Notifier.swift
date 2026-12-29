// The notification at the end of a run (the app posts it with UserNotifications; the tests record it).
import Foundation

@MainActor public protocol Notifier {
    /// run: the folder of the run it is about, so that a click shows that one.
    func post(title: String, body: String, url: URL?, run: URL?)
}

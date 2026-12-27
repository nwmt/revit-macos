// The exit status of a Process without waitUntilExit: that runs the calling thread's run loop, and on a GCD worker
// thread it sometimes never returns although the child is gone.
import Foundation

public extension Process {
    /// Starts the process; the closure it returns waits for the end and gives the exit status. Call it once.
    func runForStatus() throws -> @Sendable () -> Int32 {
        let ended = DispatchSemaphore(value: 0)
        terminationHandler = { _ in ended.signal() }
        try run()
        return { ended.wait(); return self.terminationStatus }
    }
}

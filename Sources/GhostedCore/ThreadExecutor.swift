// Runs blocking work on one dedicated thread.
//
// Why this exists: the idevice C API blocks the calling thread (every call goes through its
// `run_sync`), and its handles are documented as not thread safe — `adapter_connect` says any
// stream "must be used in the same thread as the adapter". A Swift `actor` cannot promise that:
// it hops between cooperative-pool threads and a blocking call would starve the pool. So native
// calls are queued onto a single thread that owns every handle, and callers just `await` it.
//
// Portable and Foundation-only so the ordering and shutdown rules are unit-tested on any host.

import Foundation

public final class ThreadExecutor: @unchecked Sendable {
    /// The queue and its lock live in their own object, and only the worker thread holds it.
    /// If the thread's loop held the executor itself, a running loop would keep the executor
    /// alive forever and `deinit` (which ends the thread) could never run.
    private final class Core: @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [@Sendable () -> Void] = []
        private var stopped = false

        func enqueue(_ job: @escaping @Sendable () -> Void) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            guard !stopped else { return false }
            jobs.append(job)
            condition.signal()
            return true
        }

        func stop() {
            condition.lock()
            stopped = true
            condition.broadcast()
            condition.unlock()
        }

        func loop() {
            while true {
                condition.lock()
                while jobs.isEmpty && !stopped { condition.wait() }
                if jobs.isEmpty {            // stopped and drained
                    condition.unlock()
                    return
                }
                let job = jobs.removeFirst()
                condition.unlock()
                job()
            }
        }
    }

    private let core = Core()

    public init(name: String, stackSize: Int = 4 << 20) {
        let core = self.core
        let thread = Thread { core.loop() }
        thread.name = name
        thread.stackSize = stackSize
        thread.start()
    }

    deinit { core.stop() }

    /// Runs `body` on the executor's thread and returns its result. Jobs run strictly in the
    /// order they were submitted, one at a time.
    public func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let accepted = core.enqueue { continuation.resume(with: Result { try body() }) }
            if !accepted { continuation.resume(throwing: ThreadExecutorError.shutDown) }
        }
    }

    /// Lets queued jobs finish, then ends the thread. Jobs submitted afterwards are rejected.
    public func shutdown() { core.stop() }
}

public enum ThreadExecutorError: Error, Equatable, Sendable, CustomStringConvertible {
    case shutDown
    public var description: String { "The native worker has shut down." }
}

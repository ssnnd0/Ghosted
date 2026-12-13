import Testing
import Foundation
@testable import GhostedCore

@Suite("NativeFailure")
struct NativeFailureTests {
    @Test("Known idevice codes map to the decision the manager needs")
    func classification() {
        #expect(NativeFailure.classify(code: 18) == .pairingRejected)
        #expect(NativeFailure.classify(code: 31) == .pairingRejected)
        #expect(NativeFailure.classify(code: 24) == .developerModeOff)
        #expect(NativeFailure.classify(code: 23) == .deviceLocked)
        for transport: Int32 in [1, 19, 101, 109] {
            #expect(NativeFailure.classify(code: transport) == .unreachable)
        }
    }

    @Test("Unknown codes are never treated as retryable transport errors")
    func unknown() {
        #expect(NativeFailure.classify(code: 0) == .other)
        #expect(NativeFailure.classify(code: -1) == .other)
        #expect(NativeFailure.classify(code: 9999) == .other)
    }
}

@Suite("ThreadExecutor")
struct ThreadExecutorTests {
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Int] = []
        private var threads: Set<ObjectIdentifier> = []
        func record(_ v: Int) {
            lock.lock(); defer { lock.unlock() }
            values.append(v)
            threads.insert(ObjectIdentifier(Thread.current))
        }
        var snapshot: (values: [Int], threadCount: Int) {
            lock.lock(); defer { lock.unlock() }
            return (values, threads.count)
        }
    }

    struct Boom: Error, Equatable {}

    @Test("Jobs run in submission order, all on one thread")
    func orderAndThread() async throws {
        let exec = ThreadExecutor(name: "test.order")
        let rec = Recorder()
        for i in 0..<50 {
            try await exec.run { rec.record(i) }
        }
        let snap = rec.snapshot
        #expect(snap.values == Array(0..<50))
        #expect(snap.threadCount == 1)
        exec.shutdown()
    }

    @Test("Return values and thrown errors cross back to the caller")
    func resultsAndErrors() async throws {
        let exec = ThreadExecutor(name: "test.results")
        #expect(try await exec.run { 21 * 2 } == 42)
        await #expect(throws: Boom()) {
            try await exec.run { () throws -> Int in throw Boom() }
        }
        exec.shutdown()
    }

    @Test("A job queued after shutdown is rejected, not lost")
    func afterShutdown() async {
        let exec = ThreadExecutor(name: "test.shutdown")
        exec.shutdown()
        await #expect(throws: ThreadExecutorError.shutDown) {
            try await exec.run { 1 }
        }
    }
}

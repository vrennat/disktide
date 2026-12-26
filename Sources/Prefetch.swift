import Foundation
import os
import Dispatch
import Darwin

// A small number of independent lanes overlap APFS reads. Workers never
// touch the walk or wait on other workers. The traversal consumes in order.
final class PrefetchPool: Sendable {
    private let queues: [DispatchQueue]
    private let slots: DispatchSemaphore
    private let state = OSAllocatedUnfairLock(initialState: (next: 0, stopped: false))

    init(width: Int) {
        let lanes = min(8, max(1, width))
        queues = (0..<lanes).map {
            DispatchQueue(label: "DiskTide.read.\($0)", qos: .userInitiated, autoreleaseFrequency: .workItem)
        }
        slots = DispatchSemaphore(value: 144)
    }

    func stop() { state.withLock { $0.stopped = true } }

    func submit(_ work: @escaping @Sendable () throws -> LocalDirectory) -> DirectoryTicket? {
        guard slots.wait(timeout: .now()) == .success else { return nil }
        let lane = state.withLock { value -> Int in
            if value.stopped { return -1 }
            value.next = (value.next + 1) % queues.count
            return value.next
        }
        guard lane >= 0 else { slots.signal(); return nil }
        let ticket = DirectoryTicket(slots: slots)
        queues[lane].async { [state] in
            ticket.prepare {
                guard !state.withLock({ $0.stopped }) else { throw CancellationError() }
                return try work()
            }
        }
        return ticket
    }
}

// The result crosses threads exactly once. The worker owns the cursor until
// publication via the group, then only the serial scanner can consume it.
final class DirectoryTicket: @unchecked Sendable {
    private let ready = DispatchGroup()
    private let slots: DispatchSemaphore
    private var result: Result<LocalDirectory, Error>?
    init(slots: DispatchSemaphore) {
        self.slots = slots
        ready.enter()
    }
    private var consumed = false
    deinit { if !consumed { slots.signal() } }
    func prepare(_ work: () throws -> LocalDirectory) {
        result = Result(catching: work)
        ready.leave()
    }
    func take(cancelled: () -> Bool = { Task.isCancelled }) throws -> LocalDirectory {
        while ready.wait(timeout: .now() + .milliseconds(25)) == .timedOut {
            if cancelled() { throw CancellationError() }
        }
        precondition(!consumed)
        consumed = true
        slots.signal()
        defer { result = nil }
        return try result!.get()
    }
}

// Immutable descriptor shared only for openat calls. A queued open must keep
// its parent alive even when the user cancels and the traversal stack unwinds.
final class DirectoryHandle: Sendable {
    let fd: Int32
    init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }
}

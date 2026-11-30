import Darwin
import Foundation

/// Runs one build's independent tool invocations on more than one thread.
///
/// A build used to run a single compiler at a time whatever the device had,
/// which left every core but one idle (owner, 2026-12-01). The pipeline hands
/// each batch of independent compiles here: at most `limit` run at once, the
/// values come back in the order they were given — a link must see its objects
/// in the same order every build — and the first failure stops the batch, with
/// the tools still running killed through the build's own cancellation.
enum ParallelTools {
    /// What the environment may say instead: `LUROS_BUILD_JOBS=1` is the
    /// serial build this used to be, for a device that gets slower with more
    /// compilers, or for a test that wants the order fixed.
    static var override: Int? {
        guard let text = ProcessInfo.processInfo.environment["LUROS_BUILD_JOBS"],
              let value = Int(text), value > 0
        else {
            return nil
        }
        return value
    }

    /// How many C-family compiles one build runs at once: one per core, and
    /// no more than eight — no phone has more, and a hundred files gain
    /// nothing from queueing more compilers than cores.
    static var clangJobs: Int {
        if let override { return override }
        return min(8, cores)
    }

    /// Swift frontends hold several hundred megabytes each, so fewer run at
    /// once, and a device already short of memory runs one.
    static var swiftJobs: Int {
        if let override { return override }
        let available = availableMemory
        guard available <= 0 || available >= (1 << 30) else { return 1 }
        return max(1, min(4, cores))
    }

    /// What this process may still take. On a phone that is the kernel's own
    /// answer; the Mac runs the tests, and has room for the full batch.
    private static var availableMemory: Int64 {
        #if os(iOS)
        Int64(os_proc_available_memory())
        #else
        Int64(ProcessInfo.processInfo.physicalMemory)
        #endif
    }

    /// Two architectures beside each other, when a project builds both.
    static var archJobs: Int {
        if let override { return min(2, override) }
        return min(2, cores)
    }

    private static var cores: Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Runs `bodies` with at most `limit` in flight and answers their values in
    /// the order they were given. A body that throws ends the batch: no later
    /// body starts, `cancel` (the build's cancellation, normally) stops the
    /// ones still running, and the error is rethrown.
    static func run<T>(
        _ bodies: [() throws -> T],
        limit: Int,
        isCancelled: @escaping () -> Bool = { false },
        cancel: (() -> Void)? = nil,
    ) throws -> [T] {
        guard !bodies.isEmpty else { return [] }
        if isCancelled() { throw BuildCancelled() }
        let workers = max(1, min(limit, bodies.count))
        guard workers > 1 else {
            var values: [T] = []
            for body in bodies {
                if isCancelled() { throw BuildCancelled() }
                values.append(try body())
            }
            return values
        }
        let batch = Batch<T>(count: bodies.count)
        let group = DispatchGroup()
        for _ in 0 ..< workers {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                while true {
                    if batch.stopped || isCancelled() { return }
                    guard let index = batch.take() else { return }
                    do {
                        let value = try bodies[index]()
                        batch.succeed(index, value)
                    } catch {
                        batch.fail(error)
                        return
                    }
                }
            }
        }
        group.wait()
        if let failure = batch.failure {
            cancel?()
            throw failure
        }
        if isCancelled() { throw BuildCancelled() }
        return try batch.values()
    }

    /// One batch's slots, taken by the workers one at a time.
    private final class Batch<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var next = 0
        private var slots: [T?]
        private var firstFailure: Error?

        init(count: Int) {
            slots = Array(repeating: nil, count: count)
        }

        var stopped: Bool {
            lock.lock()
            defer { lock.unlock() }
            return firstFailure != nil
        }

        func take() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard firstFailure == nil, next < slots.count else { return nil }
            let index = next
            next += 1
            return index
        }

        func succeed(_ index: Int, _ value: T) {
            lock.lock()
            slots[index] = value
            lock.unlock()
        }

        func fail(_ error: Error) {
            lock.lock()
            if firstFailure == nil { firstFailure = error }
            lock.unlock()
        }

        var failure: Error? {
            lock.lock()
            defer { lock.unlock() }
            return firstFailure
        }

        func values() throws -> [T] {
            lock.lock()
            defer { lock.unlock() }
            var values: [T] = []
            values.reserveCapacity(slots.count)
            for slot in slots {
                guard let value = slot else { throw BuildCancelled() }
                values.append(value)
            }
            return values
        }
    }
}
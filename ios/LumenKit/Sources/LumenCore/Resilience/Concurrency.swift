import Foundation

// Fail-safe concurrency primitives. Everything here is deterministic and Linux-testable.

/// Thrown when an operation does not finish within its deadline.
public struct TimeoutError: Error, Sendable, Equatable, CustomStringConvertible {
    public let seconds: Double
    public init(seconds: Double) { self.seconds = seconds }
    public var description: String { "timed out after \(seconds)s" }
}

/// Runs `operation` but returns (throws `TimeoutError`) as soon as `seconds` pass, even if the
/// operation ignores cancellation. A task group can't do this: it waits for every child before
/// returning, so a model call that doesn't check for cancellation would still hang the caller.
/// The losing task is cancelled; its eventual result is discarded.
public func withTimeout<T: Sendable>(seconds: Double,
                                     _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let race = ResumeOnce<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            race.install(continuation)
            race.add(Task {
                do { race.finish(.success(try await operation())) } catch { race.finish(.failure(error)) }
            })
            race.add(Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                race.finish(.failure(TimeoutError(seconds: seconds)))
            })
        }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// Resumes a continuation exactly once, whichever racer finishes first, and cancels the rest.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var early: Result<T, any Error>?
    private var finished = false
    private var tasks: [Task<Void, Never>] = []

    func install(_ c: CheckedContinuation<T, any Error>) {
        lock.lock()
        if let result = early {
            early = nil
            lock.unlock()
            c.resume(with: result)
            return
        }
        continuation = c
        lock.unlock()
    }

    func add(_ task: Task<Void, Never>) {
        lock.lock()
        let done = finished
        if !done { tasks.append(task) }
        lock.unlock()
        if done { task.cancel() }
    }

    func finish(_ result: Result<T, any Error>) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let c = continuation
        continuation = nil
        if c == nil { early = result }
        let toCancel = tasks
        tasks = []
        lock.unlock()
        for t in toCancel { t.cancel() }
        c?.resume(with: result)
    }
}

/// Bounds how many expensive operations run at once (e.g. one on-device model session at a time;
/// the framework rejects concurrent requests on a session and several sessions thrash memory).
public actor AsyncLimiter {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int) { self.limit = max(1, limit) }

    public var inFlight: Int { running }

    public func acquire() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in waiters.append(c) }
    }

    public func release() {
        if waiters.isEmpty { running = max(0, running - 1) } else { waiters.removeFirst().resume() }
    }

    public func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }
}

/// Classic circuit breaker. After `failureThreshold` consecutive failures the circuit opens and
/// callers skip the operation for `cooldown`; then one trial call is allowed (half-open). A
/// success closes it, a failure re-opens it. Codable so it survives relaunches.
public struct CircuitBreaker: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case closed, open, halfOpen }

    public var failureThreshold: Int
    public var cooldown: TimeInterval
    public private(set) var consecutiveFailures = 0
    public private(set) var openedAt: Date?
    public private(set) var trips = 0

    public init(failureThreshold: Int = 3, cooldown: TimeInterval = 600) {
        self.failureThreshold = max(1, failureThreshold)
        self.cooldown = cooldown
    }

    public func state(now: Date = Date()) -> State {
        guard let openedAt else { return .closed }
        return now.timeIntervalSince(openedAt) >= cooldown ? .halfOpen : .open
    }

    public func allows(now: Date = Date()) -> Bool { state(now: now) != .open }

    public mutating func recordSuccess() {
        consecutiveFailures = 0
        openedAt = nil
    }

    public mutating func recordFailure(now: Date = Date()) {
        let wasHalfOpen = state(now: now) == .halfOpen
        consecutiveFailures += 1
        if wasHalfOpen || (openedAt == nil && consecutiveFailures >= failureThreshold) {
            trips += 1
            openedAt = now
        }
    }
}

/// Exponential backoff with jitter. `jitter` is injected (0...1) so tests are deterministic.
public enum Backoff {
    /// base * 2^(attempt-1), capped, then scaled into [50%, 100%] by jitter ("equal jitter").
    /// Jitter stops thousands of phones that went offline together from retrying in lock-step.
    public static func delay(attempt: Int, base: TimeInterval, cap: TimeInterval, jitter: Double) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        let exp = min(cap, base * pow(2, Double(min(attempt - 1, 30))))
        let j = min(1, max(0, jitter))
        return exp * (0.5 + 0.5 * j)
    }
}

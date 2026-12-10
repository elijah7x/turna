import Foundation

public actor SingleFlightCoordinator<Key: Hashable & Sendable, Value: Sendable> {
    private struct ActiveRun {
        let id: UInt64
        let task: Task<Value, Error>
    }

    private struct PendingTrailing {
        let operation: @Sendable () async throws -> Value
        var waiterIDs: [UUID]
        var keepWithoutWaiters: Bool
    }

    private var nextRunID: UInt64 = 0
    private var inFlight: [Key: ActiveRun] = [:]
    private var pendingTrailing: [Key: PendingTrailing] = [:]
    private var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    private var activeWaiterIDs: [UInt64: [UUID]] = [:]

    public init() {}

    /// Executes `operation` for `key`, coalescing concurrent callers for the same `key`
    /// onto a single in-flight `Task`.
    public func run(
        for key: Key,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let active: ActiveRun
        if let existing = inFlight[key] {
            active = existing
        } else {
            active = startActiveRun(for: key, operation: operation)
        }
        return try await active.task.value
    }

    /// Runs `operation` immediately if `key` is idle. If `key` is already in-flight,
    /// schedules at most one trailing run after the active run completes and returns
    /// that trailing run's result. Releases the caller's waiting continuation promptly
    /// if the calling `Task` is cancelled.
    public func runWithTrailingCoalesce(
        for key: Key,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let waiterID = UUID()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters[waiterID] = continuation
                if inFlight[key] == nil {
                    let active = startActiveRun(for: key, operation: operation)
                    activeWaiterIDs[active.id, default: []].append(waiterID)
                } else if var existing = pendingTrailing[key] {
                    existing.waiterIDs.append(waiterID)
                    pendingTrailing[key] = existing
                } else {
                    pendingTrailing[key] = PendingTrailing(
                        operation: operation,
                        waiterIDs: [waiterID],
                        keepWithoutWaiters: false
                    )
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID, for: key)
            }
        }
    }

    /// Non-blocking trigger: starts `operation` immediately if `key` is idle, or
    /// schedules at most one trailing run after the current in-flight run finishes.
    public func triggerTrailing(
        for key: Key,
        operation: @escaping @Sendable () async throws -> Value
    ) {
        if inFlight[key] == nil {
            _ = startActiveRun(for: key, operation: operation)
            return
        }

        if var existing = pendingTrailing[key] {
            existing.keepWithoutWaiters = true
            pendingTrailing[key] = existing
        } else {
            pendingTrailing[key] = PendingTrailing(
                operation: operation,
                waiterIDs: [],
                keepWithoutWaiters: true
            )
        }
    }

    public func isInFlight(for key: Key) -> Bool {
        inFlight[key] != nil
    }

    public func hasPendingTrailing(for key: Key) -> Bool {
        pendingTrailing[key] != nil
    }

    public func cancel(for key: Key) {
        if let pending = pendingTrailing.removeValue(forKey: key) {
            for waiterID in pending.waiterIDs {
                waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
            }
        }
        if let active = inFlight.removeValue(forKey: key) {
            if let ids = activeWaiterIDs.removeValue(forKey: active.id) {
                for waiterID in ids {
                    waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
                }
            }
            active.task.cancel()
        }
    }

    public func cancelAll() {
        let allPending = pendingTrailing
        pendingTrailing.removeAll()
        for pending in allPending.values {
            for waiterID in pending.waiterIDs {
                waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
            }
        }

        let allActive = inFlight
        inFlight.removeAll()
        let allActiveWaiters = activeWaiterIDs
        activeWaiterIDs.removeAll()
        for ids in allActiveWaiters.values {
            for waiterID in ids {
                waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
            }
        }
        for active in allActive.values {
            active.task.cancel()
        }
    }

    // MARK: - Internals

    private func cancelWaiter(id: UUID, for key: Key) {
        if let continuation = waiters.removeValue(forKey: id) {
            continuation.resume(throwing: CancellationError())
        }
        if var pending = pendingTrailing[key] {
            pending.waiterIDs.removeAll { $0 == id }
            if pending.waiterIDs.isEmpty && !pending.keepWithoutWaiters {
                pendingTrailing.removeValue(forKey: key)
            } else {
                pendingTrailing[key] = pending
            }
        }
        if let active = inFlight[key], var ids = activeWaiterIDs[active.id] {
            ids.removeAll { $0 == id }
            if ids.isEmpty {
                activeWaiterIDs.removeValue(forKey: active.id)
            } else {
                activeWaiterIDs[active.id] = ids
            }
        }
    }

    private func startActiveRun(
        for key: Key,
        operation: @escaping @Sendable () async throws -> Value
    ) -> ActiveRun {
        nextRunID &+= 1
        let runID = nextRunID

        let task: Task<Value, Error> = Task.detached {
            let result: Result<Value, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            await self.completeActiveRun(for: key, id: runID, result: result)
            return try result.get()
        }

        let active = ActiveRun(id: runID, task: task)
        inFlight[key] = active
        return active
    }

    private func completeActiveRun(for key: Key, id: UInt64, result: Result<Value, Error>) {
        if let ids = activeWaiterIDs.removeValue(forKey: id) {
            for waiterID in ids {
                if let continuation = waiters.removeValue(forKey: waiterID) {
                    continuation.resume(with: result)
                }
            }
        }

        guard inFlight[key]?.id == id else { return }

        if let pending = pendingTrailing.removeValue(forKey: key) {
            let liveWaiterIDs = pending.waiterIDs.filter { waiters[$0] != nil }
            if liveWaiterIDs.isEmpty && !pending.keepWithoutWaiters {
                inFlight.removeValue(forKey: key)
                return
            }
            let nextActive = startActiveRun(for: key, operation: pending.operation)
            if !liveWaiterIDs.isEmpty {
                activeWaiterIDs[nextActive.id] = liveWaiterIDs
            }
        } else {
            inFlight.removeValue(forKey: key)
        }
    }
}

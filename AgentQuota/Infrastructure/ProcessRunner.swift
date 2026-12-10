import Dispatch
import Foundation

nonisolated struct ProcessRequest: Sendable {
    var executableURL: URL
    var arguments: [String] = []
    /// `nil` inherits the app's environment.
    var environment: [String: String]?
    /// Limit for the whole run, including draining output after the process exits. A timed-out run
    /// returns after at most ``ProcessTermination/defaultGracePeriod`` more.
    var timeout: Duration
}

nonisolated struct ProcessOutput: Sendable {
    let terminationStatus: Int32
    let terminationReason: Process.TerminationReason
    let standardOutput: Data
    let standardError: Data

    var succeeded: Bool {
        terminationReason == .exit && terminationStatus == 0
    }
}

nonisolated enum ProcessRunnerError: Error, Equatable {
    case launchFailed(String)
    case timedOut
}

/// Runs a process to completion without blocking the caller's thread.
///
/// Output is drained while the process runs so a full pipe cannot stall it. On timeout or task
/// cancellation the process group is stopped before returning (see ``ProcessTermination``).
nonisolated struct ProcessRunner: Sendable {
    /// Called synchronously right before the process is launched, on the thread that launches it.
    var willLaunch: (@Sendable () -> Void)?

    init(willLaunch: (@Sendable () -> Void)? = nil) {
        self.willLaunch = willLaunch
    }

    /// - Throws: ``ProcessRunnerError`` or `CancellationError`.
    @concurrent
    func run(_ request: ProcessRequest) async throws -> ProcessOutput {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = request.executableURL
        process.arguments = request.arguments
        if let environment = request.environment {
            process.environment = environment
        }
        process.standardInput = FileHandle.nullDevice
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        let completion = ProcessCompletion()
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            let reason = finished.terminationReason
            Task { await completion.recordExit(status: status, reason: reason) }
        }

        willLaunch?()
        do {
            try process.run()
        } catch {
            throw ProcessRunnerError.launchFailed(error.localizedDescription)
        }
        let leader = process.processIdentifier
        drain(outputPipe.fileHandleForReading) { data in await completion.recordOutput(data) }
        drain(errorPipe.fileHandleForReading) { data in await completion.recordError(data) }

        let stopper = Stopper(leader: leader, completion: completion)
        let timeoutTask = Task {
            try await Task.sleep(for: request.timeout)
            await stopper.stop(because: .timedOut)
        }
        await withTaskCancellationHandler {
            await completion.waitUntilFinished()
        } onCancel: {
            Task { await stopper.stop(because: .cancelled) }
        }
        timeoutTask.cancel()
        // Output can be complete while a member that ignored SIGTERM is still alive, so wait for a stop
        // that has begun to finish.
        await stopper.waitUntilStopped()

        switch await stopper.reason {
        case .timedOut:
            throw ProcessRunnerError.timedOut
        case .cancelled:
            throw CancellationError()
        case nil:
            return await completion.output()
        }
    }

    /// Reads to end of file on a dispatch thread, keeping blocking reads off the Swift concurrency pool.
    private func drain(_ handle: FileHandle, then record: @escaping @Sendable (Data) async -> Void) {
        DispatchQueue.global(qos: .utility)
            .async {
                let data = (try? handle.readToEnd()) ?? Data()
                try? handle.close()
                Task { await record(data) }
            }
    }
}

nonisolated private enum StopReason: Sendable {
    case timedOut
    case cancelled
}

/// Ensures the process is stopped at most once and remembers why.
private actor Stopper {
    private let leader: pid_t
    private let completion: ProcessCompletion
    private(set) var reason: StopReason?
    private var stopping: Task<Void, Never>?

    init(leader: pid_t, completion: ProcessCompletion) {
        self.leader = leader
        self.completion = completion
    }

    func stop(because reason: StopReason) async {
        guard self.reason == nil, await !completion.isFinished else { return }
        // Another stop may have begun while this one was suspended.
        guard self.reason == nil else { return }
        self.reason = reason
        let leader = leader
        let completion = completion
        // A task of its own, so cancelling the caller (the timeout task is cancelled once output is
        // complete) does not cut the grace period short.
        let task = Task {
            await ProcessTermination.terminate(processGroup: leader)
            // A process outside the group, such as a daemon started with `setsid`, can keep the pipes
            // open indefinitely, so the run ends here instead of waiting for end of file.
            await completion.abandon()
        }
        stopping = task
        await task.value
    }

    func waitUntilStopped() async {
        await stopping?.value
    }
}

/// Collects the exit status and both output streams, and wakes waiters once all three have arrived
/// or the run is abandoned.
private actor ProcessCompletion {
    private var exit: (status: Int32, reason: Process.TerminationReason)?
    private var standardOutput: Data?
    private var standardError: Data?
    private var isAbandoned = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isFinished: Bool {
        exit != nil && standardOutput != nil && standardError != nil
    }

    func recordExit(status: Int32, reason: Process.TerminationReason) {
        exit = (status, reason)
        resumeWaitersIfFinished()
    }

    func recordOutput(_ data: Data) {
        standardOutput = data
        resumeWaitersIfFinished()
    }

    func recordError(_ data: Data) {
        standardError = data
        resumeWaitersIfFinished()
    }

    /// Returns once the run is finished or abandoned.
    func waitUntilFinished() async {
        guard !isFinished, !isAbandoned else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Wakes waiters without the output, which may never be complete.
    func abandon() {
        isAbandoned = true
        resumeWaiters()
    }

    /// - Precondition: ``isFinished``.
    func output() -> ProcessOutput {
        guard let exit, let standardOutput, let standardError else {
            preconditionFailure("Output requested before the process finished")
        }
        return ProcessOutput(
            terminationStatus: exit.status,
            terminationReason: exit.reason,
            standardOutput: standardOutput,
            standardError: standardError,
        )
    }

    private func resumeWaitersIfFinished() {
        if isFinished {
            resumeWaiters()
        }
    }

    private func resumeWaiters() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

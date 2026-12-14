import Darwin
import Dispatch
import Foundation
import Synchronization

nonisolated enum CodexAppServerClientError: Error, Equatable {
    case launchFailed(String)
    case timedOut
    case unexpectedEOF
    case invalidResponse
    case communicationFailed(String)
    case rpcError(code: Int, message: String)
}

/// Runs a single `account/rateLimits/read` exchange against `<codex> app-server --stdio`.
///
/// Each call launches a fresh process, drains stderr concurrently, skips asynchronous notifications
/// without an `id`, and closes stdin plus terminates the process group before returning.
nonisolated struct CodexAppServerClient: Sendable {
    static let defaultMaxLineBytes = 4 * 1024 * 1024

    var maxLineBytes = Self.defaultMaxLineBytes
    /// Called synchronously right before the process is launched, on the thread that launches it.
    var willLaunch: (@Sendable () -> Void)?
    /// Called immediately after the process starts with its process ID.
    var didLaunch: (@Sendable (pid_t) -> Void)?

    /// - Throws: ``CodexAppServerClientError`` or `CancellationError`.
    @concurrent
    func fetchRateLimits(
        executableURL: URL,
        environment: [String: String]? = nil,
        timeout: Duration = .seconds(15),
    ) async throws -> Data {
        try Task.checkCancellation()

        let session = try launchProcess(executableURL: executableURL, environment: environment)
        let stopper = SessionStopper(session: session)
        let timeoutTask = Task {
            try await Task.sleep(for: timeout)
            await stopper.stop(because: .timedOut)
        }

        let exchangeResult = await withTaskCancellationHandler {
            await Self.performExchange(stdinWriter: session.stdinWriter, lineStream: session.lineStream)
        } onCancel: {
            Task { await stopper.stop(because: .cancelled) }
        }

        timeoutTask.cancel()
        await stopper.stop(because: .completed)
        await stopper.waitUntilStopped()

        return try Self.resolveOutcome(exchangeResult, stopReason: await stopper.reason)
    }

    private func launchProcess(executableURL: URL, environment: [String: String]?) throws -> LaunchedSession {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["app-server", "--stdio"]
        if let environment { process.environment = environment }
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        willLaunch?()
        do {
            try process.run()
        } catch {
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
            throw CodexAppServerClientError.launchFailed(error.localizedDescription)
        }

        let leader = process.processIdentifier
        didLaunch?(leader)

        Self.drainStderr(stderrPipe.fileHandleForReading)
        let stdinWriter = StdinWriter(handle: stdinPipe.fileHandleForWriting)
        let (lineStream, lineContinuation) = AsyncStream<LineEvent>.makeStream()
        Self.startReadingLines(
            from: stdoutPipe.fileHandleForReading,
            maxLineBytes: maxLineBytes,
            into: lineContinuation,
        )
        return LaunchedSession(
            leader: leader,
            stdinWriter: stdinWriter,
            lineStream: lineStream,
            lineContinuation: lineContinuation,
        )
    }

    static func resolveOutcome(
        _ exchangeResult: Result<Data, CodexAppServerClientError>,
        stopReason: SessionStopReason?,
    ) throws -> Data {
        if stopReason == .cancelled || Task.isCancelled { throw CancellationError() }
        switch exchangeResult {
        case .success(let responseLine):
            return responseLine
        case .failure(.unexpectedEOF) where stopReason == .timedOut,
            .failure(.communicationFailed) where stopReason == .timedOut:
            throw CodexAppServerClientError.timedOut
        case .failure(let error):
            throw error
        }
    }

    @concurrent
    private static func performExchange(
        stdinWriter: StdinWriter,
        lineStream: AsyncStream<LineEvent>,
    ) async -> Result<Data, CodexAppServerClientError> {
        do {
            try await stdinWriter.write(Self.initializeRequestLine)
        } catch {
            return .failure(.communicationFailed(error.localizedDescription))
        }

        let decoder = JSONDecoder()
        var expectedID: Int64 = 1
        for await event in lineStream {
            switch classifyLine(event, expectedID: expectedID, decoder: decoder) {
            case .ignore:
                continue
            case .matched(let responseLine):
                guard expectedID == 1 else { return .success(responseLine) }
                do {
                    try await stdinWriter.write(Self.initializedNotificationLine)
                    try await stdinWriter.write(Self.rateLimitsReadRequestLine)
                } catch {
                    return .failure(.communicationFailed(error.localizedDescription))
                }
                expectedID = 2
            case .failure(let error):
                return .failure(error)
            }
        }
        return .failure(.unexpectedEOF)
    }

    private static func classifyLine(
        _ event: LineEvent,
        expectedID: Int64,
        decoder: JSONDecoder,
    ) -> LineClassification {
        guard case .line(let line) = event else { return .failure(.invalidResponse) }
        guard !line.allSatisfy(isASCIIWhitespace) else { return .ignore }

        let envelope: JSONRPCEnvelope
        do {
            envelope = try decoder.decode(JSONRPCEnvelope.self, from: line)
        } catch {
            return .failure(.invalidResponse)
        }
        return classifyEnvelope(envelope, rawLine: line, expectedID: expectedID)
    }

    private static func classifyEnvelope(
        _ envelope: JSONRPCEnvelope,
        rawLine: Data,
        expectedID: Int64,
    ) -> LineClassification {
        if let method = envelope.method, !method.isEmpty { return .ignore }
        if envelope.id == nil {
            if let rpcError = envelope.error {
                return .failure(.rpcError(code: rpcError.code, message: rpcError.message))
            }
            return .failure(.invalidResponse)
        }
        guard envelope.id == .int(expectedID) else { return .ignore }
        if let rpcError = envelope.error {
            return .failure(.rpcError(code: rpcError.code, message: rpcError.message))
        }
        guard envelope.hasResult else { return .failure(.invalidResponse) }
        return .matched(rawLine)
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
    }

    private static func drainStderr(_ handle: FileHandle) {
        handle.readabilityHandler = { fileHandle in
            if fileHandle.availableData.isEmpty {
                fileHandle.readabilityHandler = nil
                try? fileHandle.close()
            }
        }
    }

    private static func startReadingLines(
        from handle: FileHandle,
        maxLineBytes: Int,
        into continuation: AsyncStream<LineEvent>.Continuation,
    ) {
        let splitter = Mutex(LineSplitter(maxLineBytes: maxLineBytes))
        handle.readabilityHandler = { fileHandle in
            let chunk = fileHandle.availableData
            if chunk.isEmpty {
                fileHandle.readabilityHandler = nil
                if let trailing = splitter.withLock({ $0.finish() }) {
                    continuation.yield(trailing)
                }
                continuation.finish()
                try? fileHandle.close()
                return
            }
            let (events, exceeded) = splitter.withLock { current -> ([LineEvent], Bool) in
                (current.append(chunk), current.exceededLimit)
            }
            for event in events { continuation.yield(event) }
            if exceeded {
                fileHandle.readabilityHandler = nil
                continuation.finish()
                try? fileHandle.close()
            }
        }
    }

    private static let initializeRequestLine = Data(
        (#"{"jsonrpc":"2.0","id":1,"method":"initialize","#
            + #""params":{"clientInfo":{"name":"AgentQuota","version":"1.0.0"}}}"# + "\n")
            .utf8
    )
    private static let initializedNotificationLine = Data("{\"jsonrpc\":\"2.0\",\"method\":\"initialized\"}\n".utf8)
    private static let rateLimitsReadRequestLine = Data(
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"account/rateLimits/read\"}\n".utf8
    )
}

nonisolated private struct LaunchedSession: Sendable {
    let leader: pid_t
    let stdinWriter: StdinWriter
    let lineStream: AsyncStream<LineEvent>
    let lineContinuation: AsyncStream<LineEvent>.Continuation
}

nonisolated private enum LineEvent: Sendable {
    case line(Data)
    case lineTooLong
}

nonisolated private enum LineClassification {
    case ignore
    case matched(Data)
    case failure(CodexAppServerClientError)
}

nonisolated private struct LineSplitter {
    let maxLineBytes: Int
    private var buffer = Data()
    private(set) var exceededLimit = false

    mutating func append(_ chunk: Data) -> [LineEvent] {
        guard !exceededLimit else { return [] }
        buffer.append(chunk)
        var events: [LineEvent] = []
        let newline = UInt8(ascii: "\n")
        var searchStart = buffer.startIndex
        while let newlineIndex = buffer[searchStart...].firstIndex(of: newline) {
            if buffer.distance(from: searchStart, to: newlineIndex) > maxLineBytes {
                return failLimit(&events)
            }
            events.append(.line(Data(buffer[searchStart..<newlineIndex])))
            searchStart = buffer.index(after: newlineIndex)
        }
        if searchStart > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<searchStart) }
        return buffer.count > maxLineBytes ? failLimit(&events) : events
    }

    mutating func finish() -> LineEvent? {
        guard !exceededLimit, !buffer.isEmpty else { return nil }
        let trailing = buffer
        buffer.removeAll()
        return .line(trailing)
    }

    private mutating func failLimit(_ events: inout [LineEvent]) -> [LineEvent] {
        exceededLimit = true
        buffer.removeAll()
        events.append(.lineTooLong)
        return events
    }
}

nonisolated private enum RequestID: Equatable, Decodable {
    case int(Int64)
    case string(String)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intValue = try? container.decode(Int64.self) {
            self = .int(intValue)
        } else {
            self = .string(try container.decode(String.self))
        }
    }
}

nonisolated private struct RPCErrorObject: Decodable {
    let code: Int
    let message: String
}

nonisolated private struct JSONRPCEnvelope: Decodable {
    let id: RequestID?
    let method: String?
    let error: RPCErrorObject?
    let hasResult: Bool

    private enum CodingKeys: String, CodingKey {
        case id = "id"
        case method = "method"
        case error = "error"
        case result = "result"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(RequestID.self, forKey: .id)
        method = try container.decodeIfPresent(String.self, forKey: .method)
        error = try container.decodeIfPresent(RPCErrorObject.self, forKey: .error)
        hasResult = try container.contains(.result) && !container.decodeNil(forKey: .result)
    }
}

/// Serializes writes and close on the child's stdin pipe so close never races write.
nonisolated private final class StdinWriter: Sendable {
    private let queue = DispatchQueue(label: "AgentQuota.CodexAppServerClient.stdin", qos: .utility)
    private let handle: Mutex<FileHandle?>

    init(handle: FileHandle) { self.handle = Mutex(handle) }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                let result: Result<Void, any Error> = handle.withLock { current in
                    guard let current else {
                        return .failure(CodexAppServerClientError.communicationFailed("stdin closed"))
                    }
                    return Result { try current.write(contentsOf: data) }
                }
                continuation.resume(with: result)
            }
        }
    }

    func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                handle.withLock { current in
                    try? current?.close()
                    current = nil
                }
                continuation.resume()
            }
        }
    }
}

nonisolated enum SessionStopReason: Sendable {
    case completed
    case timedOut
    case cancelled
}

private actor SessionStopper {
    private let session: LaunchedSession
    private(set) var reason: SessionStopReason?
    private var stopping: Task<Void, Never>?

    init(session: LaunchedSession) { self.session = session }

    func stop(because newReason: SessionStopReason) async {
        if reason == nil {
            reason = newReason
            let task = Task { [session] in
                if newReason != .completed { session.lineContinuation.finish() }
                await session.stdinWriter.close()
                await ProcessTermination.terminate(processGroup: session.leader)
                session.lineContinuation.finish()
            }
            stopping = task
            await task.value
            return
        }
        await stopping?.value
    }

    func waitUntilStopped() async { await stopping?.value }
}

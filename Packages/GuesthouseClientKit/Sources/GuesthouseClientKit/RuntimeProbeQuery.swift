import GuesthouseCore

/// A single explicit inspection with its own connection and one deadline. The shared
/// dashboard backend and ordinary version query cannot opt into provider commands.
public enum RuntimeProbeQuery {
    public enum Outcome: Equatable, Sendable {
        case report(RuntimeProbeReport), busy, unconfirmed
    }

    @concurrent public static func run() async -> Outcome {
        // Allow for four bounded children, strict rechecks and cleanup.
        await perform(connect: nil, deadline: { try await Task.sleep(for: .seconds(45)) })
    }

    static func perform(connect: XPCRuntimeTransport.Connect?,
                        deadline: @escaping RuntimeClient.Deadline) async -> Outcome {
        guard !Task.isCancelled else { return .unconfirmed }
        let client = RuntimeClient(connect: connect, permitsOperations: false, permitsProbe: true, deadline: deadline)
        var iterator = client.send(.probeRuntime).makeAsyncIterator()
        let event = try? await iterator.next()
        await client.close()
        guard !Task.isCancelled else { return .unconfirmed }
        switch event {
        case .runtimeProbe(let report) where report.isValid: return .report(report)
        case .failed(_, .invalidRequest(.tooManyInFlight)): return .busy
        default: return .unconfirmed // Includes lost replies. Never replay or cancel a diagnostic ID.
        }
    }
}

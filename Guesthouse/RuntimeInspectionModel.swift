#if DEBUG
import GuesthouseClientKit
import GuesthouseCore
import Observation

@MainActor @Observable final class RuntimeInspectionModel {
    private(set) var outcome: RuntimeProbeQuery.Outcome?
    private(set) var work: Task<Void, Never>?
    private let query: @Sendable () async -> RuntimeProbeQuery.Outcome

    init(query: @escaping @Sendable () async -> RuntimeProbeQuery.Outcome = { await RuntimeProbeQuery.run() }) {
        self.query = query
    }

    var canInspect: Bool {
        guard work == nil else { return false }
        switch outcome {
        case nil, .busy: return true
        case .unconfirmed: return false
        case .report(let report):
            return report.advertisements != nil || report.failure == .runtimeMissing || report.failure == .executionHeld
        }
    }

    func inspect() {
        guard canInspect else { return }
        outcome = nil
        work = Task { [weak self, query] in
            let result = await query()
            self?.outcome = Task.isCancelled ? .unconfirmed : result
            self?.work = nil
        }
    }

    func stopWaiting() {
        guard let work else { return }
        work.cancel()
        outcome = .unconfirmed
    }
}
#endif

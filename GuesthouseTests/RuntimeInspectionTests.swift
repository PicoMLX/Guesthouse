#if DEBUG
import GuesthouseClientKit
import GuesthouseCore
import Testing
@testable import Guesthouse

@MainActor struct RuntimeInspectionTests {
    @Test func cancellationBlocksReplayAndDiscardsLateEvidence() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let model = RuntimeInspectionModel {
            for await _ in gate { break }
            return .report(.init(failure: .executionHeld, diagnostics: []))
        }
        #expect(model.canInspect && model.outcome == nil)
        model.inspect()
        let work = try #require(model.work)
        model.inspect()
        #expect(model.work == work)
        model.stopWaiting()
        release.finish()
        await work.value
        model.inspect()
        #expect(model.work == nil && model.outcome == .unconfirmed && !model.canInspect)
    }

    @Test(arguments: [RuntimeProbeFailure.executionHeld, .runtimeMissing, .inspectionRequired, .outcomeUnknown])
    func inspectionDoesNotClearUnknownState(failure: RuntimeProbeFailure) async {
        let report = RuntimeProbeReport(failure: failure, diagnostics: [])
        let model = RuntimeInspectionModel { .report(report) }
        model.inspect()
        await model.work?.value
        #expect(model.outcome == .report(report))
        #expect(model.canInspect == (failure == .runtimeMissing || failure == .executionHeld))
    }
}
#endif

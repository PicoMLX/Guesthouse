import GuesthouseCore
import Testing
@testable import Guesthouse

@MainActor @Suite(.timeLimit(.minutes(1)))
struct EnvironmentMenuStateTests {
    let first = DevelopmentEnvironment(name: "Build\nMac")
    let second = DevelopmentEnvironment(name: "Test Mac")
    let backend = FakeRuntimeBackend()

    @Test func checkedRowsAndIconRetireTogether() async {
        let model = AppModel(backend: backend)
        func menu() -> EnvironmentMenuState { EnvironmentMenuState(model: model, quit: .idle) }
        #expect(menu().indicator == .unknown)
        await backend.setEnvironmentInventory(.available([first, second]))
        await backend.setStatus(.init(environmentID: first.id, vm: .running, readiness: .ready))
        await backend.setStatus(.init(environmentID: second.id, vm: .stopped, readiness: .checking))
        let check = model.checkEnvironments()
        #expect(menu().indicator == .checking)
        await check.value
        #expect(menu().rows.map(\.name) == ["Build Mac", "Test Mac"])
        #expect(menu().rows.map(\.status) == [.running, .stopped])
        #expect(menu().indicator == .running)
        #expect(menu().accessibilityLabel == "Guesthouse, Preview · 1 of 2 running")
        model.connectionInterrupted(.connectionLost)
        #expect(menu().rows.map(\.status) == [.unknown, .unknown])
        #expect(menu().indicator == .unknown)
        #expect(await backend.receivedRequests.count == 3)
    }

    @Test func missingCardCannotHideAnUnsettledOperation() async {
        let model = AppModel(backend: backend)
        await backend.setEnvironmentInventory(.available([first]))
        await backend.setStatus(.init(environmentID: first.id, vm: .stopped, readiness: .checking, inFlightOperation: OperationID()))
        await model.checkEnvironments().value
        #expect(EnvironmentMenuState(model: model, quit: .idle).rows.first?.status == .inspect)
        await backend.setEnvironmentInventory(.available([]))
        await model.checkEnvironments().value
        #expect(EnvironmentMenuState(model: model, quit: .idle).indicator == .inspect)
    }

    @Test func stopAndStartReplaceTheLastInspectedState() async throws {
        let model = AppModel(backend: backend)
        await backend.setEnvironmentInventory(.available([first]))
        await backend.setStatus(.init(environmentID: first.id, vm: .stopped, readiness: .checking))
        await model.checkEnvironments().value
        #expect(EnvironmentMenuState(model: model, quit: .idle).indicator == .stopped)
        await backend.script("startEnvironment", .succeed(status: .init(environmentID: first.id, vm: .running, readiness: .checking)))
        let task = try #require(model.startEnvironment(first.id))
        #expect(EnvironmentMenuState(model: model, quit: .idle).indicator == .starting)
        await task.value
        model.invalidateStatusForMutation()
        let menu = EnvironmentMenuState(model: model, quit: .stopping(first.id, nil, force: false))
        #expect(menu.indicator == .stopping && menu.rows.first?.status == .stopping)
    }
}

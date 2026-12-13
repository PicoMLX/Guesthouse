import Darwin
import Dispatch
import Foundation
import GuesthouseCore
import Synchronization
import Testing
import XPC
@testable import GuesthouseRuntimeKit

/// Actual anonymous delivery, with explicitly injected authentication for positive ingress
/// cases. This is not signed-GUI, production activation, streaming or host-mutation proof.
@Suite(.timeLimit(.minutes(1))) struct NativeRuntimeRequestHandlerTests {
    enum Shape: Sendable, CaseIterable {
        case current, exactBoundary, empty, oversized, ignoredJSON, unknownOuter, missingPayload, missingHeader
        case wrongPayload, wrongHeader, foreignHeader, contradictoryInner, malformedJSON
    }

    @Test(arguments: Shape.allCases)
    func validatesOriginalFrameBeforePayloadDecoder(shape: Shape) async throws {
        let fixture = try Fixture()
        defer { fixture.cancel() }
        let reply = try await next(fixture.request(try message(shape)))
        _ = try await next(fixture.processed)
        let trace = fixture.trace.steps.withLock { $0 }
        #expect(trace.first == .authenticated)
        switch shape {
        case .current, .exactBoundary:
            #expect(reply == .runtimeVersion(version))
            #expect(trace == [.authenticated, .decoded, .registered, .sendAttempt, .sent])
        case .malformedJSON, .contradictoryInner:
            #expect(failure(reply) == .invalidRequest(.malformed))
            #expect(trace.contains(.decoded) && !trace.contains(.registered))
        case .foreignHeader:
            #expect(failure(reply) == .protocolMismatch(client: 99, service: RuntimeProtocolVersion.current.rawValue))
            #expect(!trace.contains(.decoded) && trace.suffix(2) == [.sent, .canceled])
        default:
            let expected: GuesthouseError = [.oversized, .ignoredJSON].contains(shape)
                ? .invalidRequest(.oversized) : .invalidRequest(.malformed)
            #expect(failure(reply) == expected)
            #expect(!trace.contains(.decoded) && !trace.contains(.registered))
        }
        // Only Guesthouse-built closed records leave the boundary, never ignored raw fields.
        for diagnostic in fixture.trace.diagnostics.withLock({ $0 }) {
            #expect(diagnostic.operation == .runtimeRequest)
            #expect(!diagnostic.message.contains("private-fixture-marker"))
        }
    }

    @Test(arguments: [false, true])
    func unauthorizedTrafficRefusesBeforeDecodeAndHandsReplyBeforeCancel(oneWay: Bool) async throws {
        let fixture = try Fixture(authorized: false)
        defer { fixture.cancel() }
        if oneWay { try fixture.client.send(message: try message(.unknownOuter)) }
        else { #expect(failure(try await next(fixture.request(try message(.unknownOuter)))) == .unauthorizedCaller) }
        _ = try await next(fixture.processed)
        let trace = fixture.trace.steps.withLock { $0 }
        #expect(!trace.contains(.decoded) && !trace.contains(.registered))
        #expect(trace == (oneWay ? [.authenticated, .diagnostic, .canceled]
            : [.authenticated, .diagnostic, .sendAttempt, .sent, .canceled]))
    }

    @Test(arguments: RuntimeSavedStateStatus.allCases)
    func savedStateStatusCrossesTheAuthenticatedReplyPath(status: RuntimeSavedStateStatus) async throws {
        let fixture = try Fixture(savedState: status)
        defer { fixture.cancel() }
        let reply = try await next(fixture.request(try message(.current)))
        guard case .runtimeVersion(let info) = reply else { Issue.record("Missing version reply"); return }
        #expect(info.savedState == status)
        #expect(fixture.trace.diagnostics.withLock { $0.isEmpty })
    }

    @Test(arguments: [false, true], [false, true])
    func savedInventoryNeedsAuthenticationAndNeverTreatsFailedLoadAsEmpty(authorized: Bool, failedLoad: Bool) async throws {
        let loader = RuntimeStateLoader(open: { () async throws(StateStoreError) -> StateStore in throw .corruptSnapshot })
        if failedLoad { await loader.load() }
        let fixture = try Fixture(authorized: authorized, productionPlan: true, runtimeState: loader)
        defer { fixture.cancel() }
        let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: .listEnvironments))
        let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
        let event = try await next(fixture.request(frame))
        _ = try await next(fixture.processed)
        if authorized { #expect(event == .environments(.unavailable(failedLoad ? .repairRequired : .loading))) }
        else { #expect(failure(event) == .unauthorizedCaller) }
        #expect(fixture.executor.pending.withLock { $0.isEmpty })
    }

    @Test func publicInitializerUsesRealAuthentication() async throws {
        let fixture = try Fixture(usePublicPolicy: true)
        defer { fixture.cancel() }
        let event = try await next(fixture.request(try message(.current)))
        #expect(failure(event) == .unauthorizedCaller)
        // The standalone runner is not the GUI. A rejection is not positive signing proof.
    }

    @Test(arguments: [false, true])
    func productionHostCheckRequiresAuthenticationAndDefersItsReply(authorized: Bool) async throws {
        let fixture = try Fixture(authorized: authorized, productionPlan: true)
        defer { fixture.cancel() }
        let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: .hostPreflight))
        let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
        let response = fixture.request(frame)
        _ = try await next(fixture.processed)
        if !authorized {
            #expect(fixture.executor.pending.withLock { $0.isEmpty })
            #expect(failure(try await next(response)) == .unauthorizedCaller)
            return
        }
        #expect(fixture.executor.pending.withLock { $0.count } == 1)
        #expect(!fixture.trace.steps.withLock { $0.contains(.sent) })
        // A synchronous version reply is still available while the host probe is queued.
        #expect(try await next(fixture.request(try message(.current))) == .runtimeVersion(version))
        fixture.executor.drain()
        guard case .hostPreflight(let report) = try await next(response) else {
            Issue.record("Missing host report"); return
        }
        #expect(report.isComplete && !report.canProceed)
        #expect(report.result(.freeDisk) == .diskUnavailable(.storageRootUnknown))
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .sent }.count } == 2)
    }

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)], [false, true])
    func setupRequiresAuthenticationAndKeepsOneServiceWideClaim(session: (Bool, Bool), failSetup: Bool) async throws {
        let (authorized, disconnect) = session
        let base = FileManager.default.temporaryDirectory.appending(path: "guesthouse-native-setup-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "Guesthouse")
        // Filesystem preparation has its own integration suite. Prepare its successful
        // result before the native reply watchdog so that this test measures XPC admission,
        // disconnect and lifetime behavior rather than competing filesystem barriers.
        let prepared = authorized && !failSetup ? try await StateStore.createFresh(root: { root }) : nil
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); resume.finish() }
        let calls = Mutex(0)
        let transactions = Mutex<[Int]>([])
        let (ended, completion) = AsyncThrowingStream<Bool, any Error>.makeStream()
        defer { completion.finish() }
        let supervisor = OperationSupervisor(begin: { transactions.withLock { $0.append(1) } }, finish: {
            transactions.withLock { $0.append(-1) }
            completion.yield(true); completion.finish()
        })
        let loader = RuntimeStateLoader(open: { () async throws(StateStoreError) -> StateStore in
            throw .insecureDirectory(reason: .unreadable)
        }, create: { () async throws(StateStoreError) -> StateStore in
            calls.withLock { $0 += 1 }; signal.yield(())
            for await _ in release { break }
            guard let prepared else { throw .setupRequiresInspection }
            return prepared
        })
        await loader.load()
        let fixture = try Fixture(authorized: authorized, productionPlan: true, runtimeState: loader, supervisor: supervisor)
        defer { fixture.cancel() }
        let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: .prepareStorage))
        let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
        let response = fixture.request(frame)
        _ = try await next(fixture.processed)
        if !authorized {
            #expect(failure(try await next(response)) == .unauthorizedCaller)
            #expect(calls.withLock { $0 } == 0)
            #expect(transactions.withLock { $0.isEmpty })
            #expect(!FileManager.default.fileExists(atPath: root.path))
            return
        }
        for await _ in entered { break }
        let other = try Fixture(productionPlan: true, runtimeState: loader, supervisor: supervisor)
        defer { other.cancel() }
        let during = try await next(other.request(frame))
        guard case .runtimeVersion(let pending) = during else { Issue.record("Missing pending status"); resume.yield(()); return }
        #expect(pending.savedState == .loading)
        #expect(calls.withLock { $0 } == 1)
        if disconnect { fixture.cancel() }
        #expect(transactions.withLock { $0 } == [1], "Disconnect cannot release active work")
        resume.yield(())
        let finished: RuntimeVersionInfo
        if disconnect {
            // Admission survives the original session. Wait for observable completion, not a
            // scheduling delay, then inspect through a different authenticated session.
            let deadline = ContinuousClock.now + .seconds(5)
            while loader.status == .loading, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(loader.status == (failSetup ? .repairRequired : .loaded))
            let inspected = try await next(other.request(try message(.current)))
            guard case .runtimeVersion(let info) = inspected else { Issue.record("Missing inspection"); return }
            finished = info
        } else {
            let reply = try await next(response)
            guard case .runtimeVersion(let info) = reply else { Issue.record("Missing setup result"); return }
            finished = info
        }
        _ = try await next(ended)
        #expect(transactions.withLock { $0 } == [1, -1])
        #expect(finished.savedState == (failSetup ? .repairRequired : .loaded))
        #expect((loader.loadedState?.snapshot.storageSelection != nil) == !failSetup)
        #expect(try await next(other.request(frame)) == .runtimeVersion(finished))
        #expect(calls.withLock { $0 } == 1)
        #expect(transactions.withLock { $0 } == [1, -1], "A repeated setup creates no new activity")
        await loader.loadedState?.store.close()
    }

    @Test(arguments: [RuntimeRequest.probeRuntime, .startEnvironment(EnvironmentID(), StartOptions())])
    func productionPlanKeepsUnactivatedWorkUnsupported(request: RuntimeRequest) {
        guard case .immediate(let event) = NativeRuntimeRequestHandler.queryPlan(request, version: version, state: nil) else {
            Issue.record("Mutation was scheduled"); return
        }
        #expect(failure(event) == .invalidRequest(.unsupportedOperation))
    }

    @Test func immediateReplyHelperRejectsDeferredQueriesAndMutations() {
        let environment = EnvironmentID()
        let requests: [RuntimeRequest] = [
            .probeRuntime, .hostPreflight, .environmentStatus(environment), .startEnvironment(environment, StartOptions()),
            .stopEnvironment(environment, .force(expectedInstanceID: UUID())), .cancelOperation(OperationID()),
            .importXcode(environment, FileHandoff(kind: .fileDescriptor(token: UUID()), displayName: "Xcode.app")),
        ]
        for request in requests {
            #expect(failure(NativeRuntimeRequestHandler.queryReply(request, version: version)) == .invalidRequest(.unsupportedOperation))
        }
        #expect(NativeRuntimeRequestHandler.queryReply(.runtimeVersion, version: version) == .runtimeVersion(version))
    }

    @Test func oneWayDoesNotDecodeOrStealFollowingReply() async throws {
        let fixture = try Fixture()
        defer { fixture.cancel() }
        try fixture.client.send(message: try message(.ignoredJSON))
        _ = try await next(fixture.processed)
        #expect(fixture.trace.steps.withLock { $0 } == [.authenticated, .diagnostic])
        #expect(try await next(fixture.request(try message(.current))) == .runtimeVersion(version))
    }

    @Test func missingServiceOwnerRefusesProbeWithoutChangingVersionQuery() async throws {
        let fixture = try Fixture(productionPlan: true)
        defer { fixture.cancel() }
        let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: .probeRuntime))
        let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
        #expect(failure(try await next(fixture.request(frame))) == .invalidRequest(.unsupportedOperation))
        #expect(fixture.executor.pending.withLock { $0.isEmpty })
        #expect(!fixture.trace.steps.withLock { $0.contains(.probed) })
        #expect(try await next(fixture.request(try message(.current))) == .runtimeVersion(version))
    }

    @Test func inspectionPinAloneCannotAuthorizeExecution() throws {
        let tag = "lume-v0.11.0"
        let digest = "a2b258329be59b06f27483d0b6d46abae6c879cd110a22e29be488a672c400cb"
        let hash = "7663151d89be72c7758eeef25d1b9487f2c51427"
        #expect(LumeProbeExecutionPolicy.reviewed(tag: tag, executable: digest, codeDirectory: hash))
        #expect(!LumeProbeExecutionPolicy.reviewed(tag: "lume-v0.5.3", executable: digest, codeDirectory: hash))
        #expect(!LumeProbeExecutionPolicy.reviewed(tag: tag, executable: hash, codeDirectory: hash))
        #expect(!LumeProbeExecutionPolicy.reviewed(tag: tag, executable: digest, codeDirectory: digest))
        #if DEBUG
        if LumePin.releaseTag == tag {
            try LumeProbeExecutionPolicy.requireApproval()
            return
        }
        #endif
        #expect(throws: RuntimeProbeFailure.executionHeld) { try LumeProbeExecutionPolicy.requireApproval() }
        #expect(LumeProbeReporting.classify(RuntimeProbeFailure.executionHeld) == .executionHeld)
    }

    @Test(arguments: [false, true])
    func nativeProbeIsExclusiveAndRefusalCancelsQueuedPreparation(refuse: Bool) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "guesthouse-inspection-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appending(path: "Guesthouse")
        let store = try await StateStore.createFresh(root: { root })
        let loader = RuntimeStateLoader(open: { store })
        let activity = Mutex<[Int]>([])
        let (ended, signal) = AsyncThrowingStream<Bool, any Error>.makeStream()
        defer { signal.finish() }
        let supervisor = OperationSupervisor(begin: { activity.withLock { $0.append(1) } }, finish: {
            activity.withLock { $0.append(-1) }
            signal.yield(true)
        })
        let first = try Fixture(productionPlan: true, runtimeState: loader, supervisor: supervisor)
        let second = try Fixture(productionPlan: true, runtimeState: loader, supervisor: supervisor)
        let denied = try Fixture(authorized: false, productionPlan: true, runtimeState: loader, supervisor: supervisor)
        defer { first.cancel(); second.cancel(); denied.cancel() }
        let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: .probeRuntime))
        let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
        #expect(try await next(second.request(frame)) == .runtimeProbe(.init(failure: .storageUnavailable, diagnostics: [])))
        await loader.load()
        try #require(loader.status == .loaded)
        #expect(failure(try await next(denied.request(frame))) == .unauthorizedCaller)
        #expect(activity.withLock { $0.isEmpty })
        let storage = try RuntimeStorage(existingRoot: root)
        let response = try await LumeRuntimeCoordinator.shared.withExclusiveAccess(for: storage) {
            let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
            let response = first.request(frame)
            _ = try await next(first.processed)
            #expect(activity.withLock { $0 } == [1])
            #expect(loader.reserveSetup() == nil)
            #expect(failure(try await next(second.request(frame))) == .invalidRequest(.tooManyInFlight))
            if refuse {
                let expected = GuesthouseError.protocolMismatch(client: 99, service: RuntimeProtocolVersion.current.rawValue)
                #expect(failure(try await next(first.request(try message(.foreignHeader)))) == expected)
                // The canceled probe must settle even while the lease remains occupied.
                #expect(failure(try await next(response)) == expected)
            }
            return response
        }
        if !refuse {
            #expect(try await next(response) == .runtimeProbe(.init(failure: .runtimeMissing, diagnostics: [])))
        }
        _ = try await next(ended)
        #expect(activity.withLock { $0 } == [1, -1])
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "state/lume-xdg/lume").path) == !refuse)
        guard case .admitted(let claim) = loader.reserveProbe() else { Issue.record("Leaked probe slot"); return }
        claim.release()
        await store.close()
    }

    @Test func simultaneousNativeRepliesStayWithTheirRequests() async throws {
        let fixture = try Fixture()
        defer { fixture.cancel() }
        try await withThrowingTaskGroup(of: (Bool, RuntimeEvent).self) { group in
            for index in 0..<4 {
                group.addTask {
                    let query = index.isMultiple(of: 2)
                    let request: RuntimeRequest = query ? .runtimeVersion : .environmentStatus(EnvironmentID())
                    let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: request))
                    let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
                    return (query, try await next(fixture.request(frame)))
                }
            }
            for try await (query, event) in group {
                if query { #expect(event == .runtimeVersion(version)) }
                else { #expect(failure(event) == .invalidRequest(.unsupportedOperation)) }
            }
        }
    }

    @Test func capChecksNativeHeaderWithoutCopyingOrDecodingPayload() async throws {
        let gate = RuntimeSessionGate()
        for _ in 0..<RuntimeDispatcher.maximumInFlightRequestsPerSession { _ = try #require(gate.began()) }
        let fixture = try Fixture(gate: gate)
        defer { fixture.cancel() }
        #expect(failure(try await next(fixture.request(try message(.ignoredJSON)))) == .invalidRequest(.tooManyInFlight))
        _ = try await next(fixture.processed)
        #expect(!fixture.trace.steps.withLock { $0.contains(.decoded) || $0.contains(.registered) })
        // Release the synthetic already-counted callbacks; native tests above cover real replies.
        for _ in 0..<RuntimeDispatcher.maximumInFlightRequestsPerSession { #expect(!gate.finished()) }
    }

    @Test func refusalBetweenDecodeAndCommitPreventsRegistration() async throws {
        let fixture = try Fixture(refuseDuringDecode: true)
        defer { fixture.cancel() }
        #expect(failure(try await next(fixture.request(try message(.current)))) == .unauthorizedCaller)
        _ = try await next(fixture.processed)
        #expect(!fixture.trace.steps.withLock { $0.contains(.registered) })
        #expect(fixture.trace.steps.withLock { Array($0.suffix(2)) } == [.sent, .canceled])
    }

    @Test func replyEncodingFailureKeepsContextForTypedQueryFailure() async throws {
        let fixture = try Fixture(badVersion: true)
        defer { fixture.cancel() }
        let reply = try await next(fixture.request(try message(.current)))
        #expect(failure(reply) == .invalidRuntimeReply(.malformed))
        _ = try await next(fixture.processed)
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .sendAttempt }.count } == 1)
        #expect(fixture.trace.steps.withLock { Array($0.suffix(2)) } == [.sent, .canceled])
    }

    @Test func sendFailureRetiresWithoutRetryingOrReclaimingReply() async throws {
        let fixture = try Fixture(failSend: true)
        defer { fixture.cancel() }
        await #expect(throws: FixtureFailure.transport) { try await next(fixture.request(try message(.current))) }
        _ = try await next(fixture.processed)
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .sendAttempt }.count } == 1)
        #expect(fixture.trace.steps.withLock { $0.last } == .canceled)
        // Once refused, even a further direct callback cannot decode, register or cancel twice.
        let before = fixture.trace.steps.withLock { $0 }
        _ = fixture.state.handler.withLock { $0 }?.handleIncomingRequest(try message(.current))
        #expect(fixture.trace.steps.withLock { $0 } == before)
    }

    @Test func deferredReplyRetainsOriginalContextAfterNativeCallbackReturns() async throws {
        let fixture = try Fixture(deferredReplies: true)
        defer { fixture.cancel() }
        let response = fixture.request(try message(.current))
        _ = try await next(fixture.processed)
        #expect(fixture.trace.steps.withLock { $0 } == [.authenticated, .decoded, .registered])
        #expect(fixture.executor.pending.withLock { $0.count } == 1)
        #expect(fixture.gate.began() == 1, "the original callback still owes its reply")
        #expect(!fixture.gate.finished()) // Balance only this synthetic observation.
        fixture.executor.drain()
        #expect(try await next(response) == .runtimeVersion(version))
        #expect(fixture.trace.steps.withLock { Array($0.suffix(3)) } == [.probed, .sendAttempt, .sent])
        #expect(fixture.gate.began() == 0)
        #expect(!fixture.gate.finished())
    }

    @Test func deferredWorkerCapSpansNativeSessionsWithoutClosingEither() async throws {
        let first = try Fixture(deferredReplies: true)
        defer { first.cancel() }
        let second = try Fixture(deferredReplies: true, sharedWorker: first.worker)
        defer { second.cancel() }
        var responses: [NativeXPCFixtureStream<RuntimeEvent>] = []
        for fixture in [first, second, first, second] {
            responses.append(fixture.request(try message(.current)))
            _ = try await next(fixture.processed)
        }
        #expect(first.executor.pending.withLock { $0.count } == 4)
        #expect(failure(try await next(first.request(try message(.current)))) == .invalidRequest(.tooManyInFlight))
        _ = try await next(first.processed)
        #expect(first.gate.refusal == nil && second.gate.refusal == nil)
        #expect(first.executor.pending.withLock { $0.count } == 4)
        first.executor.drain()
        for response in responses { #expect(try await next(response) == .runtimeVersion(version)) }
        #expect(first.trace.steps.withLock { $0.filter { $0 == .probed }.count } == 2)
        #expect(second.trace.steps.withLock { $0.filter { $0 == .probed }.count } == 2)
    }

    @Test func terminalNativeRefusalAnswersQueuedReadsBeforeCancelWithoutProbing() async throws {
        let fixture = try Fixture(deferredReplies: true)
        defer { fixture.cancel() }
        var responses: [NativeXPCFixtureStream<RuntimeEvent>] = []
        for _ in 0..<2 {
            responses.append(fixture.request(try message(.current)))
            _ = try await next(fixture.processed)
        }
        responses.append(fixture.request(try message(.foreignHeader)))
        _ = try await next(fixture.processed)
        for response in responses {
            #expect(failure(try await next(response)) == .protocolMismatch(client: 99, service: RuntimeProtocolVersion.current.rawValue))
        }
        let before = fixture.trace.steps.withLock { $0 }
        #expect(before.filter { $0 == .sent }.count == 3)
        #expect(before.filter { $0 == .canceled }.count == 1 && before.last == .canceled)
        fixture.executor.drain() // Canceled queue entries still consume capacity until drained.
        #expect(fixture.trace.steps.withLock { $0 } == before)
        #expect(!before.contains(.probed))
        #expect(fixture.gate.began() == nil)
    }

    @Test(arguments: [false, true])
    func deferredEncodingOrSendFailureDrainsSiblingRepliesOnce(failSend: Bool) async throws {
        let fixture = try Fixture(badVersion: !failSend, failSend: failSend, deferredReplies: true)
        defer { fixture.cancel() }
        var responses: [NativeXPCFixtureStream<RuntimeEvent>] = []
        for _ in 0..<3 {
            responses.append(fixture.request(try message(.current)))
            _ = try await next(fixture.processed)
        }
        fixture.executor.drain()
        for response in responses {
            if failSend { await #expect(throws: FixtureFailure.transport) { try await next(response) } }
            else { #expect(failure(try await next(response)) == .invalidRuntimeReply(.malformed)) }
        }
        let trace = fixture.trace.steps.withLock { $0 }
        #expect(trace.filter { $0 == .probed }.count == 1, "the remaining queued reads were refused")
        #expect(trace.filter { $0 == .sendAttempt }.count == 3, "each original context is attempted only once")
        #expect(trace.filter { $0 == .canceled }.count == 1 && trace.last == .canceled)
        #expect(fixture.gate.began() == nil)
    }

    @Test func oneWayNeverPlansDeferredWorkOrConsumesTheFollowingReplyContext() async throws {
        let fixture = try Fixture(deferredReplies: true)
        defer { fixture.cancel() }
        try fixture.client.send(message: try message(.current))
        _ = try await next(fixture.processed)
        #expect(fixture.executor.pending.withLock { $0.isEmpty })
        #expect(fixture.trace.steps.withLock { $0 } == [.authenticated, .diagnostic])
        let response = fixture.request(try message(.current))
        _ = try await next(fixture.processed)
        fixture.executor.drain()
        #expect(try await next(response) == .runtimeVersion(version))
    }

    @Test func rejectedPlanReleasesCapturedOwnerAfterUnlockAndReplyHandoff() async throws {
        let fixture = try Fixture(deferredReplies: true, captureLifetime: true)
        defer { fixture.cancel() }
        var responses: [NativeXPCFixtureStream<RuntimeEvent>] = []
        for _ in 0..<4 {
            responses.append(fixture.request(try message(.current)))
            _ = try await next(fixture.processed)
        }
        #expect(!fixture.trace.steps.withLock { $0.contains(.released) })
        #expect(failure(try await next(fixture.request(try message(.current)))) == .invalidRequest(.tooManyInFlight))
        _ = try await next(fixture.processed)
        #expect(fixture.trace.steps.withLock { Array($0.suffix(2)) } == [.sent, .released])
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .released }.count } == 1)
        #expect(fixture.gate.refusal == nil)
        fixture.executor.drain()
        for response in responses { #expect(try await next(response) == .runtimeVersion(version)) }
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .released }.count } == 5)
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .probed }.count } == 4)
    }

    @Test(arguments: [false, true])
    func acceptedPlanRetainsItsOwnerUntilActualQueueDrain(refuse: Bool) async throws {
        let fixture = try Fixture(deferredReplies: true, captureLifetime: true)
        defer { fixture.cancel() }
        let response = fixture.request(try message(.current))
        _ = try await next(fixture.processed)
        if refuse {
            let expected = GuesthouseError.protocolMismatch(client: 99, service: RuntimeProtocolVersion.current.rawValue)
            #expect(failure(try await next(fixture.request(try message(.foreignHeader)))) == expected)
            _ = try await next(fixture.processed)
            #expect(failure(try await next(response)) == expected)
        }
        #expect(!fixture.trace.steps.withLock { $0.contains(.released) })
        fixture.executor.drain()
        if !refuse { #expect(try await next(response) == .runtimeVersion(version)) }
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .released }.count } == 1)
        #expect(fixture.trace.steps.withLock { $0.filter { $0 == .probed }.count } == (refuse ? 0 : 1))
    }

    @Test(arguments: [false, true])
    func selectedXcodeIsInspectedFromItsRetainedGrantAfterSenderClose(authorized: Bool) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "guesthouse-native-selection-\(UUID())")
        let selected = base.appending(path: "Xcode.app")
        try FileManager.default.createDirectory(at: selected.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let metadata = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": "com.apple.dt.Xcode",
            "CFBundleShortVersionString": "26.6", "DTXcodeBuild": "17F113", "CFBundleExecutable": "Xcode"]
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .binary, options: 0)
            .write(to: selected.appending(path: "Contents/Info.plist"))
        let program = selected.appending(path: "Contents/MacOS/Xcode")
        try Data("fixture, never executed".utf8).write(to: program)
        try #require(chmod(program.path, 0o700) == 0)
        let descriptor = open(selected.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(descriptor >= 0)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let fixture = try Fixture(authorized: authorized, productionPlan: true)
        defer { fixture.cancel() }
        let response = fixture.request(try selectionMessage(descriptor: descriptor))
        _ = try await next(fixture.processed)
        try handle.close()
        try FileManager.default.moveItem(at: selected, to: base.appending(path: "Moved.app"))
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        #expect(fixture.executor.pending.withLock { $0.count } == (authorized ? 1 : 0))
        fixture.executor.drain()
        let event = try await next(response)
        if authorized {
            guard case .xcodeSelection(.candidate(let candidate)) = event else { Issue.record("Missing candidate"); return }
            #expect(candidate.version == SemanticVersion("26.6") && candidate.build == "17F113")
            #expect(candidate.sizeEstimateBytes != nil)
            #expect(fixture.trace.diagnostics.withLock { $0.isEmpty })
        } else { #expect(failure(event) == .unauthorizedCaller) }
    }

    @Test(arguments: ["missing", "integer", "bookmark", "otherRequest", "foreign", "regular", "writable", "wrongExpected", "oneWay", "disconnect"])
    func selectionGrantRefusalNeverSchedulesAnUnauthorizedRead(kind: String) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "guesthouse-selection-refusal-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appending(path: "file")
        try Data("private-fixture-marker".utf8).write(to: file)
        let descriptor = open((["regular", "writable"].contains(kind) ? file : base).path, (kind == "writable" ? O_RDWR : O_RDONLY) | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        let fixture = try Fixture(productionPlan: true)
        defer { fixture.cancel() }
        var frame = try selectionMessage(descriptor: kind == "missing" || kind == "integer" ? nil : descriptor,
            bookmark: kind == "bookmark", otherRequest: kind == "otherRequest", wrongExpected: kind == "wrongExpected")
        if kind == "integer" { frame["selectedDirectory"] = Int64(descriptor) }
        if kind == "foreign" { frame["protocolVersion"] = Int64(14) }
        if kind == "oneWay" {
            try fixture.client.send(message: frame)
            _ = try await next(fixture.processed)
            #expect(fixture.executor.pending.withLock { $0.isEmpty })
            return
        }
        let response = fixture.request(frame)
        _ = try await next(fixture.processed)
        #expect(fixture.executor.pending.withLock { $0.count } == (["regular", "writable", "wrongExpected", "disconnect"].contains(kind) ? 1 : 0))
        if kind == "disconnect" {
            _ = try await next(fixture.request(try message(.foreignHeader)))
            _ = try await next(fixture.processed)
        }
        fixture.executor.drain()
        let event = try await next(response)
        switch kind {
        case "regular": #expect(event == .xcodeSelection(.rejected(.notAnApplication)))
        case "writable": #expect(event == .xcodeSelection(.rejected(.unavailable)))
        case "wrongExpected": #expect(event == .xcodeSelection(.rejected(.notXcode)))
        case "foreign": #expect(failure(event) == .protocolMismatch(client: 14, service: RuntimeProtocolVersion.current.rawValue))
        case "disconnect": #expect(failure(event) == .protocolMismatch(client: 99, service: RuntimeProtocolVersion.current.rawValue))
        default: #expect(failure(event) == .invalidRequest(.malformed))
        }
    }

    private func selectionMessage(descriptor: Int32?, bookmark: Bool = false, otherRequest: Bool = false, wrongExpected: Bool = false) throws -> XPCDictionary {
        let handoff = FileHandoff(kind: bookmark ? .securityScopedBookmark(Data([1])) : .fileDescriptor(token: UUID()), displayName: "Xcode.app", expectedBundleIdentifier: wrongExpected ? "example.other" : nil)
        let bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: otherRequest ? .runtimeVersion : .inspectXcode(handoff)))
        let frame = try RawRuntimeFrame.encode(bytes, protocolVersion: Int64(RuntimeProtocolVersion.current.rawValue))
        if let descriptor { frame.withUnsafeUnderlyingDictionary { xpc_dictionary_set_fd($0, "selectedDirectory", descriptor) } }
        return frame
    }

    private func message(_ shape: Shape) throws -> XPCDictionary {
        var result = XPCDictionary()
        result["protocolVersion"] = Int64(RuntimeProtocolVersion.current.rawValue)
        var bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(request: .runtimeVersion))
        switch shape {
        case .exactBoundary: bytes.append(Data(repeating: 32, count: 65_536 - bytes.count))
        case .empty: bytes = Data()
        case .oversized: bytes = Data(repeating: 32, count: 65_537)
        case .ignoredJSON:
            var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            object["ignored"] = String(repeating: "x", count: 65_537)
            bytes = try JSONSerialization.data(withJSONObject: object)
        case .contradictoryInner: bytes = try JSONEncoder().encode(RuntimeRequestEnvelope(protocolVersion: .init(99), request: .runtimeVersion))
        case .malformedJSON: bytes = Data("{".utf8)
        default: break
        }
        if shape != .missingPayload { result["payload"] = bytes.withUnsafeBytes { xpc_data_create($0.baseAddress, $0.count) } }
        if shape == .unknownOuter { result["ignored"] = "private-fixture-marker" + String(repeating: "x", count: 65_537) }
        if shape == .wrongPayload { result["payload"] = "not bytes" }
        if shape == .wrongHeader { result["protocolVersion"] = "not an integer" }
        if shape == .missingHeader { result.withUnsafeUnderlyingDictionary { xpc_dictionary_set_value($0, "protocolVersion", nil) } }
        if shape == .foreignHeader { result["protocolVersion"] = Int64(99); result["payload"] = "unknown future format" }
        return result
    }

    private func failure(_ event: RuntimeEvent) -> GuesthouseError? {
        if case .failed(_, let error) = event { error } else { nil }
    }
}

private let version = RuntimeVersionInfo(serviceVersion: "1", serviceBuild: "1")
private enum Step { case authenticated, decoded, registered, probed, released, diagnostic, sendAttempt, sent, canceled }
private final class Trace: Sendable {
    let steps = Mutex<[Step]>([])
    let diagnostics = Mutex<[DiagnosticEvent]>([])
    func record(_ step: Step) { steps.withLock { $0.append(step) } }
}

private final class Fixture: Sendable {
    let trace = Trace()
    let state = SessionState()
    let gate: RuntimeSessionGate
    let executor = DeferredExecutor()
    let worker: RuntimeReadOnlyWorker
    let listener: XPCListener
    let client: XPCSession
    let processed: NativeXPCFixtureStream<Bool>
    let progress = NativeXPCFixtureProgress()

    init(authorized: Bool = true, usePublicPolicy: Bool = false, gate: RuntimeSessionGate = RuntimeSessionGate(),
         refuseDuringDecode: Bool = false, badVersion: Bool = false, failSend: Bool = false,
         deferredReplies: Bool = false, sharedWorker: RuntimeReadOnlyWorker? = nil,
         captureLifetime: Bool = false, productionPlan: Bool = false, runtimeState: RuntimeStateLoader? = nil, supervisor: OperationSupervisor = OperationSupervisor(), savedState: RuntimeSavedStateStatus? = nil) throws {
        let (stream, completion) = AsyncThrowingStream<Bool, any Error>.makeStream()
        processed = NativeXPCFixtureStream(stream: stream, progress: progress)
        self.gate = gate
        let executor = executor
        let worker = sharedWorker ?? RuntimeReadOnlyWorker(enqueue: { executor.enqueue($0) })
        self.worker = worker
        let trace = trace, state = state, progress = progress
        let listenerQueue = DispatchQueue(label: "runtime-ingress.listener.\(UUID())")
        let clientQueue = DispatchQueue(label: "runtime-ingress.client.\(UUID())")
        progress.observe(listenerQueue, bit: 1); progress.observe(clientQueue, bit: 2)
        let listener = XPCListener(targetQueue: listenerQueue) { request in
            progress.record(.accepting)
            let decision = acceptNativeRuntimeSession(request) { session in
                state.accepted.withLock { $0 = session }
                let log: @Sendable (DiagnosticEvent) -> Void = { event in
                    trace.record(.diagnostic); trace.diagnostics.withLock { $0.append(event) }
                }
                let native: NativeRuntimeRequestHandler
                if usePublicPolicy { native = NativeRuntimeRequestHandler(session: session, version: version, diagnostic: log) }
                else {
                    native = NativeRuntimeRequestHandler(gate: gate, worker: worker, supervisor: supervisor,
                        authenticate: { _ in trace.record(.authenticated); return authorized },
                        decode: { bytes, count in
                            trace.record(.decoded)
                            if refuseDuringDecode { gate.refuse(.failed(OperationID(), .unauthorizedCaller)) }
                            return RuntimeDispatcher.decide(bytes, inFlight: count)
                        },
                        plan: { request in
                            trace.record(.registered)
                            if productionPlan { return NativeRuntimeRequestHandler.queryPlan(request, version: version, state: runtimeState) }
                            let result = NativeRuntimeRequestHandler.queryReply(request, version: badVersion
                                ? RuntimeVersionInfo(serviceVersion: "1", serviceBuild: "1", protocolVersion: .init(99)) : version, savedState: savedState)
                            guard deferredReplies else { return .immediate(result) }
                            let owner = captureLifetime ? PlanOwner(gate: gate, trace: trace) : nil
                            return .readOnly {
                                withExtendedLifetime(owner) { trace.record(.probed); return result }
                            }
                        },
                        send: { reply in
                            trace.record(.sendAttempt)
                            if failSend { throw FixtureFailure.transport }
                            try session.send(message: reply); trace.record(.sent)
                        },
                        cancel: { trace.record(.canceled); session.cancel(reason: "test refusal") }, diagnostic: log)
                }
                state.handler.withLock { $0 = native }
                return ObservingHandler(native: native, completion: completion, progress: progress)
            }
            progress.record(.bound)
            return decision
        }
        do { client = try XPCSession(endpoint: listener.endpoint, targetQueue: clientQueue) }
        catch { listener.cancel(); throw error }
        self.listener = listener
    }

    func request(_ message: XPCDictionary) -> NativeXPCFixtureStream<RuntimeEvent> {
        let (stream, replies) = AsyncThrowingStream<RuntimeEvent, any Error>.makeStream()
        let progress = progress
        client.send(message: message) { response in
            progress.record(.reply)
            do {
                let native = try response.get()
                let bytes = try RawRuntimeFrame.payload(native, expectedVersion: Int64(RuntimeProtocolVersion.current.rawValue))
                replies.yield(try RuntimeEventEnvelope.decode(bytes).event); replies.finish()
            } catch { replies.finish(throwing: FixtureFailure.transport) }
        }
        return NativeXPCFixtureStream(stream: stream, progress: progress)
    }

    func cancel() {
        // Explicitly settle/drain queued fixtures even when an earlier assertion throws.
        // Synthetic read closures never touch the host or launch work during cleanup.
        worker.refuse(gate, with: .failed(OperationID(), .invalidRuntimeReply(.malformed)))
        executor.drain()
        client.cancel(reason: "test completed")
        state.accepted.withLock { $0 }?.cancel(reason: "test completed")
        listener.cancel()
    }
}

private final class DeferredExecutor: Sendable {
    let pending = Mutex<[@Sendable () -> Void]>([])
    func enqueue(_ work: @escaping @Sendable () -> Void) { pending.withLock { $0.append(work) } }
    func drain() {
        while let work = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { work() }
    }
}

private final class PlanOwner: Sendable {
    let gate: RuntimeSessionGate
    let trace: Trace
    init(gate: RuntimeSessionGate, trace: Trace) { self.gate = gate; self.trace = trace }
    deinit {
        // Observable reentry: destroying the last captured owner under the gate would fail.
        _ = gate.refusal
        trace.record(.released)
    }
}

private final class SessionState: Sendable {
    let handler = Mutex<NativeRuntimeRequestHandler?>(nil)
    let accepted = Mutex<XPCSession?>(nil)
}

private struct ObservingHandler: XPCPeerHandler {
    let native: NativeRuntimeRequestHandler
    let completion: AsyncThrowingStream<Bool, any Error>.Continuation
    let progress: NativeXPCFixtureProgress
    func handleIncomingRequest(_ message: XPCDictionary) -> XPCDictionary? {
        progress.record(.received)
        let result = native.handleIncomingRequest(message)
        #expect(result == nil)
        progress.record(.processed)
        completion.yield(true)
        return nil
    }
    func handleCancellation(error: XPCRichError) {
        progress.record(.canceled)
        native.handleCancellation(error: error)
    }
}
private enum FixtureFailure: Error { case transport, timeout }
private func next<T: Sendable>(_ stream: AsyncThrowingStream<T, any Error>) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            var iterator = stream.makeAsyncIterator()
            if let value = try await iterator.next() { return value }
            // A watchdog-canceled losing waiter is not a second failed assertion.
            try Task.checkCancellation()
            throw FixtureFailure.transport
        }
        group.addTask { try await Task.sleep(for: .seconds(5)); throw FixtureFailure.timeout }
        defer { group.cancelAll() }
        return try #require(await group.next())
    }
}

private func next<T: Sendable>(_ stream: NativeXPCFixtureStream<T>) async throws -> T {
    try await stream.next()
}

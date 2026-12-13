import Foundation

/// Observed help advertisements only (MVP §§3–4), never provider/readiness or cleanup proof.
/// The runtime must independently verify the executable and inspect every actual launch.
public struct RuntimeProbeAdvertisement: Codable, Hashable, Sendable {
    /// CLI declarations from run help only. These cannot establish that the options
    /// work together or that the viewer respects them on reattachment (MVP §8).
    public struct ConsoleOptions: Codable, Hashable, Sendable {
        public let nativeDisplay: Bool
        public let disableVNC: Bool
        public let disableClipboard: Bool
        public let disableAudio: Bool

        public init(nativeDisplay: Bool, disableVNC: Bool, disableClipboard: Bool, disableAudio: Bool) {
            self.nativeDisplay = nativeDisplay
            self.disableVNC = disableVNC
            self.disableClipboard = disableClipboard
            self.disableAudio = disableAudio
        }
    }

    public let version: SemanticVersion
    public let unattendedTahoeAdvertised: Bool
    public let createRunAttachStorageAdvertised: Bool
    public let detachedRunAdvertised: Bool
    public let nativeAttachAdvertised: Bool
    /// Older reports did not inspect console controls. Missing evidence stays unknown.
    public let runConsoleOptions: ConsoleOptions?

    public init(version: SemanticVersion, unattendedTahoeAdvertised: Bool,
                createRunAttachStorageAdvertised: Bool, detachedRunAdvertised: Bool,
                nativeAttachAdvertised: Bool, runConsoleOptions: ConsoleOptions? = nil) {
        self.version = version
        self.unattendedTahoeAdvertised = unattendedTahoeAdvertised
        self.createRunAttachStorageAdvertised = createRunAttachStorageAdvertised
        self.detachedRunAdvertised = detachedRunAdvertised
        self.nativeAttachAdvertised = nativeAttachAdvertised
        self.runConsoleOptions = runConsoleOptions
    }
}

/// Closed presentation; no output, paths, error descriptions or fabricated operation IDs.
public enum RuntimeProbeFailure: Codable, Hashable, Sendable, LocalizedError {
    /// The installed bundle passed static verification, but its code may not run yet.
    case executionHeld
    case runtimeMissing, verificationFailed, versionMismatch, storageUnavailable, unsafeStorage
    case inspectionRequired, invalidResponse, timedOut, processFailed(exitStatus: Int32), outcomeUnknown

    public var userMessage: String {
        switch self {
        case .executionHeld: "The installed runtime matches the pinned identity. Version and help commands are on hold pending a review of filesystem access."
        case .runtimeMissing: "The tested runtime is missing from Guesthouse's private runtime folder."
        case .verificationFailed: "The runtime does not match Guesthouse's tested identity. Preserve the installation and inspect it in Repair."
        case .versionMismatch: "The runtime inspection returned a different version. Preserve its storage and inspect the retained launch before continuing."
        case .storageUnavailable: "Guesthouse could not access its saved runtime state. Preserve the storage and inspect it before continuing."
        case .unsafeStorage: "Guesthouse could not verify its storage protection. Preserve the folders and any unpublished work before continuing."
        case .inspectionRequired, .outcomeUnknown: "The runtime inspection has an unknown outcome. Preserve its storage and inspect the actual owned processes before continuing."
        case .invalidResponse: "The runtime inspection did not return a complete supported response. Inspect its retained launch before continuing."
        case .timedOut: "The runtime inspection exceeded its time limit. Inspect its actual outcome before another launch."
        case .processFailed: "The runtime inspection returned a failure. Inspect its retained launch before continuing."
        }
    }
    public var errorDescription: String? { userMessage }
    public var recoveryActions: [RecoveryAction] {
        switch self {
        case .runtimeMissing, .verificationFailed: [.inspectState, .repair(.runtime), .cancel]
        default: [.inspectState, .cancel]
        }
    }
    // These failures arise from an admitted launch and must preserve its terminal identity.
    fileprivate var requiresTerminalFailureEvent: Bool {
        switch self {
        case .versionMismatch, .invalidResponse, .timedOut, .processFailed: true
        default: false
        }
    }
    // Artifact admission refuses before the next intent and diagnostic emitter exist.
    fileprivate var isPrelaunchFailure: Bool {
        switch self {
        case .runtimeMissing, .verificationFailed: true
        default: false
        }
    }
    public var diagnosticOutcome: DiagnosticEvent.Outcome {
        switch self {
        case .runtimeMissing: .failed(.executableUnavailable)
        case .verificationFailed, .versionMismatch: .failed(.verificationFailed)
        case .invalidResponse: .failed(.invalidResponse)
        case .timedOut: .failed(.timedOut)
        case .processFailed(let status): .failed(.processFailed, exitStatus: status)
        default: .failed(.outcomeUnknown)
        }
    }
}

/// Bounded private reply data. Only its typed diagnostics may enter DiagnosticLog (ADR 0003).
/// Precheck refusals carry no invented ID; an empty trace does NOT establish that nothing ran.
/// Decoding this report grants no verification, signal, settlement or replacement authority.
public struct RuntimeProbeReport: Codable, Hashable, Sendable {
    public static let maximumDiagnosticCount = 8
    public let advertisements: RuntimeProbeAdvertisement?
    public let failure: RuntimeProbeFailure?
    public let diagnostics: [DiagnosticEvent]

    public init(advertisements: RuntimeProbeAdvertisement? = nil,
                failure: RuntimeProbeFailure? = nil, diagnostics: [DiagnosticEvent]) {
        self.advertisements = advertisements
        self.failure = failure
        self.diagnostics = diagnostics
    }

    public var isValid: Bool {
        if failure == .executionHeld { return advertisements == nil && diagnostics.isEmpty }
        guard (advertisements == nil) != (failure == nil),
              diagnostics.count <= Self.maximumDiagnosticCount, diagnostics.count.isMultiple(of: 2),
              diagnostics.allSatisfy({ $0.isRuntimeEvent && $0.operation == .verifyRuntime && $0.environmentID == nil }) else { return false }
        if case .processFailed(let status) = failure, !(1...255).contains(status) { return false }
        if advertisements != nil, diagnostics.count != Self.maximumDiagnosticCount { return false }
        var seen: Set<UUID> = []
        for index in stride(from: 0, to: diagnostics.count, by: 2) {
            let start = diagnostics[index], end = diagnostics[index + 1]
            guard start.outcome == .started, start.operationID == end.operationID,
                  seen.insert(start.operationID).inserted else { return false }
            if end.outcome != .succeeded {
                return failure?.isPrelaunchFailure != true
                    && (failure != .versionMismatch || index == 0)
                    && index == diagnostics.count - 2 && end.outcome == failure?.diagnosticOutcome
            }
        }
        return failure?.requiresTerminalFailureEvent != true
            && (failure == nil || failure == .outcomeUnknown || diagnostics.count < Self.maximumDiagnosticCount)
    }

    private enum CodingKeys: String, CodingKey { case advertisements, failure, diagnostics }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(advertisements: try c.decodeIfPresent(RuntimeProbeAdvertisement.self, forKey: .advertisements),
                  failure: try c.decodeIfPresent(RuntimeProbeFailure.self, forKey: .failure),
                  diagnostics: try c.decode([DiagnosticEvent].self, forKey: .diagnostics))
        guard isValid else { throw GuesthouseError.invalidRuntimeReply(.malformed) }
    }
    public func encode(to encoder: any Encoder) throws {
        guard isValid else { throw GuesthouseError.invalidRuntimeReply(.malformed) }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(advertisements, forKey: .advertisements)
        try c.encodeIfPresent(failure, forKey: .failure)
        try c.encode(diagnostics, forKey: .diagnostics)
    }
}

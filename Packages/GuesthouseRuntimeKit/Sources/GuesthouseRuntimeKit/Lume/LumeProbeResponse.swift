import Foundation
import GuesthouseCore

/// Temporary response interpretation only. Help advertises options; it proves no VM,
/// VNC containment, Stop, GPU, provider selection or executable verification capability.
enum LumeProbeResponse: Equatable, Sendable {
    case version(SemanticVersion)
    case createHelp(unattendedTahoeAdvertised: Bool, storageAdvertised: Bool)
    case detachedRunHelp(detachAdvertised: Bool, storageAdvertised: Bool,
                         console: RuntimeProbeAdvertisement.ConsoleOptions)
    case attachHelp(nativeDisplayAdvertised: Bool, storageAdvertised: Bool)

    static func parse(_ bytes: Data, command: LumeLaunchIntent.Command) throws -> Self {
        guard bytes.count <= 1 << 20, !bytes.contains(0),
              let text = String(data: bytes, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LumeProbeResponseFailure.invalidResponse
        }
        if command == .version {
            guard bytes.count <= SemanticVersion.maximumInputLength,
                  let version = SemanticVersion(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw LumeProbeResponseFailure.invalidResponse
            }
            // Compatibility equality normalizes components; executable identity does not.
            guard text.trimmingCharacters(in: .whitespacesAndNewlines) == LumePin.versionString else {
                throw LumeProbeResponseFailure.versionMismatch
            }
            return .version(version)
        }
        let help = LumeHelp(text)
        let storage = help.declares("--storage")
        switch command {
        case .createHelp:
            return .createHelp(unattendedTahoeAdvertised: help.mentions("tahoe", for: "--unattended"),
                               storageAdvertised: storage)
        case .detachedRunHelp:
            return .detachedRunHelp(detachAdvertised: help.declares("--detach"), storageAdvertised: storage,
                console: .init(nativeDisplay: help.mentions("native", for: "--display"),
                               disableVNC: help.mentions("disabled", for: "--vnc"),
                               disableClipboard: help.declares("--no-clipboard-device"),
                               disableAudio: help.declares("--no-audio-device")))
        case .attachHelp:
            return .attachHelp(nativeDisplayAdvertised: help.mentions("native", for: "--display"),
                               storageAdvertised: storage)
        case .version: throw LumeProbeResponseFailure.invalidResponse
        }
    }

    static func checked(_ report: ProcessReport, output: OutputReaders.Response?,
                        command: LumeLaunchIntent.Command) throws -> Self {
        // Refused termination/unknown exit takes precedence over a generic timeout.
        guard !report.terminationRefused else { throw LumeProbeResponseFailure.interrupted }
        guard !report.canceled, !Task.isCancelled else { throw LumeProbeResponseFailure.interrupted }
        guard !report.timedOut else { throw LumeProbeResponseFailure.timedOut }
        guard let exit = report.childExit, case .success(let reason) = exit else {
            throw LumeProbeResponseFailure.interrupted
        }
        guard reason == .status(0) else {
            let status: Int32
            switch reason { case .status(let value): status = value; case .signal(let value): status = 128 + value }
            throw LumeProbeResponseFailure.processFailed(status: status)
        }
        guard report.inputClosed, report.outputComplete, let output, output.isComplete else {
            throw LumeProbeResponseFailure.invalidResponse
        }
        return try parse(output.stdout, command: command)
    }
}

/// Inspect only option declarations and their indented continuations. A flag named in
/// usage, in a conflicting option's description, or as a prefix is not a declaration.
private struct LumeHelp {
    private var options: [Substring: [Substring]] = [:]

    init(_ text: String) {
        let names: Set<Substring> = ["--display", "--vnc", "--no-clipboard-device",
                                     "--no-audio-device", "--detach", "--storage", "--unattended"]
        let lines = text.split(whereSeparator: \.isNewline)
        guard let header = lines.firstIndex(of: "OPTIONS:") else { return }
        var current: Substring?
        var column: Int?
        for line in lines.dropFirst(header + 1) {
            let body = line.drop(while: \.isWhitespace)
            if body.isEmpty { continue }
            let indent = line.utf8.count - body.utf8.count
            guard indent > 0 else { break }
            if column == nil, body.hasPrefix("-") { column = indent }
            guard let column, indent >= column else { break }
            if indent == column {
                let name = body.prefix { !$0.isWhitespace && $0 != "=" }
                current = names.contains(name) ? name : nil
            }
            if let current { options[current, default: []].append(body) }
        }
    }

    func declares(_ name: Substring) -> Bool { options[name] != nil }

    func mentions(_ value: String, for name: Substring) -> Bool {
        options[name]?.contains { line in
            line.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }
                .contains(Substring(value))
        } == true
    }
}

/// Closed errors never retain output, executable paths or arbitrary error descriptions.
enum LumeProbeResponseFailure: Error, Equatable, Sendable, LocalizedError {
    case interrupted, timedOut, processFailed(status: Int32), invalidResponse, versionMismatch
    var userMessage: String {
        switch self {
        case .interrupted: "The runtime inspection has an unknown outcome. Preserve its storage and inspect the owned processes before continuing."
        case .timedOut: "The runtime inspection exceeded its time limit. Inspect its actual outcome before another launch."
        case .processFailed: "The runtime inspection returned a failure. Inspect the retained launch before continuing."
        case .invalidResponse: "The runtime inspection did not return a complete supported response. Inspect the retained launch before continuing."
        case .versionMismatch: "The runtime inspection returned a version that does not exactly match Guesthouse's pin. Preserve the installation and inspect it in Repair."
        }
    }
    var recoveryActions: [RecoveryAction] { [.inspectState, .cancel] }
    var errorDescription: String? { userMessage }
    var diagnosticOutcome: DiagnosticEvent.Outcome {
        switch self {
        case .interrupted: .failed(.outcomeUnknown)
        case .timedOut: .failed(.timedOut)
        case .processFailed(let status): .failed(.processFailed, exitStatus: status)
        case .invalidResponse: .failed(.invalidResponse)
        case .versionMismatch: .failed(.verificationFailed)
        }
    }
}

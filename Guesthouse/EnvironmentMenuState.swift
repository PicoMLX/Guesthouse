import GuesthouseCore

/// Last inspection only (MVP-PLAN.md §2). A running VM says nothing about Codex readiness.
struct EnvironmentMenuState {
    enum Status: String {
        case empty = "No saved development Macs"
        case checking = "Checking environment…"
        case starting = "Starting…"
        case stopping = "Stopping…"
        case inspect = "Needs inspection"
        case unknown = "State unknown"
        case running = "Running"
        case stopped = "Stopped"

        var symbol: String {
            switch self {
            case .empty: "desktopcomputer"
            case .checking: "arrow.triangle.2.circlepath"
            case .starting, .stopping: "hourglass"
            case .inspect: "exclamationmark.triangle"
            case .unknown: "questionmark.circle"
            case .running: "play.circle.fill"
            case .stopped: "stop.circle"
            }
        }
    }

    struct Row: Identifiable {
        let id: EnvironmentID
        let name: String
        let status: Status
    }

    let rows: [Row]
    let indicator: Status
    let summary: String
    var accessibilityLabel: String { "Guesthouse, \(summary)" }

    init(model: AppModel, quit: QuitCoordinator.Flow) {
        let stopping: EnvironmentID? = if case .stopping(let id, _, _) = quit { id } else { nil }
        let checking = model.checkState == .checkingEnvironment && model.isChecking
        let needsInspection = model.startNeedsInspection && !model.isStarting
        func status(for id: EnvironmentID) -> Status {
            if model.recoveredOperations[id] != nil { return .inspect }
            if case .interrupted = model.checkState { return .unknown }
            if model.startingEnvironment == id {
                if model.isStarting { return .starting }
                if model.startNeedsInspection { return .inspect }
            }
            if stopping == id { return .stopping }
            if checking { return .checking }
            guard model.checkState == .checked, let status = model.statuses[id],
                  status.environmentID == id else { return .unknown }
            switch status.vm {
            case .uncertain, .notFound: return .inspect
            case .running: return .running
            case .stopped: return .stopped
            }
        }
        rows = model.environments.map { environment in
            let name = environment.name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let title = name.isEmpty ? "Development Mac" : String(name.prefix(32)) + (name.count > 32 ? "…" : "")
            return Row(id: environment.id, name: title, status: status(for: environment.id))
        }
        // An operation can still require inspection after its saved card disappears.
        if case .failed = quit {
            indicator = .inspect
        } else if !model.recoveredOperations.isEmpty || needsInspection || rows.contains(where: { $0.status == .inspect }) {
            indicator = .inspect
        } else if case .interrupted = model.checkState { indicator = .unknown }
        else if model.isStarting { indicator = .starting }
        else if stopping != nil { indicator = .stopping }
        else if checking { indicator = .checking }
        else if model.checkState != .checked || rows.contains(where: { $0.status == .unknown }) { indicator = .unknown }
        else if rows.isEmpty { indicator = .empty }
        else { indicator = rows.contains(where: { $0.status == .running }) ? .running : .stopped }

        let title: String = switch indicator {
        case .running, .stopped: "\(rows.filter { $0.status == .running }.count) of \(rows.count) running"
        case .inspect where quit != .idle: "Open Guesthouse to review Quit"
        case .inspect: "Check environment before continuing"
        case .unknown where model.checkState != .checkingEnvironment && model.checkState != .checked: model.environmentSummary
        default: indicator.rawValue
        }
        summary = model.backend is FakeRuntimeBackend ? "Preview · \(title)" : title
    }
}

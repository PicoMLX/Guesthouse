import Darwin
import Foundation
import GuesthouseCore

/// Service-only storage layout migrated from #70/#88 (MVP-PLAN.md §§3 and 9). No GUI-supplied
/// root or provider environment adapter. Preparation is explicit; reuse only checks and never
/// silently repairs. Paths remain point-in-time observations, not permanent filesystem leases.
/// Repair needs read or search access to open each directory. Refuse inaccessible existing
/// layouts before mutation; never use privileged policy changes or pathname chmod for access.
struct RuntimeStorage: Sendable {
    enum Area: String, CaseIterable, Sendable {
        case runtime, vms, state, staging, downloads, diagnostics
        case sshMaintenance = "ssh/maintenance"

        // A VM disk may be the only copy of unpublished work. Eligibility is NOT a verified backup.
        var excludedFromBackup: Bool { self == .staging || self == .downloads }
    }
    private let root: URL
    typealias BackupWriter = @Sendable (URL, Bool) throws -> Void

    init() throws { try self.init(root: Self.defaultRoot()) }
    init(root: URL) throws { try self.init(root: root, backup: Self.writeBackupExclusion) }

    /// Read-only startup for an already prepared layout. A prospective StateStore owner must
    /// not repair directories before acquiring ownership. Creation/repair belongs to explicit,
    /// separately serialized runtime setup, never ordinary store reopening or a losing opener.
    init(existingRoot: URL) throws {
        let root = URL(fileURLWithPath: try StorageProtection.path(existingRoot), isDirectory: false)
        try StorageProtection.existingAncestors(of: root)
        self.root = root
        for (url, excluded) in [(root, false)] + Self.components(root: root) {
            try Self.verify(url, excluded: excluded)
        }
    }

    /// Runtime-only injection for isolated fixtures; never exposed in an XPC request.
    init(root: URL, backup: BackupWriter) throws {
        // Use the same validated, trailing-separator-free spelling for inspection AND writes.
        let root = URL(fileURLWithPath: try StorageProtection.path(root), isDirectory: false)
        try StorageProtection.existingAncestors(of: root) // Validate the original decoded path first.
        self.root = root
        // Inspect the entire existing managed layout BEFORE changing any protection or creating
        // siblings. A link/file/unsafe ancestor anywhere causes a preservation-first refusal.
        let layout = [(root, false)] + Self.components(root: root)
        for (url, _) in layout { try Self.preflight(url) }
        let preparation = try Self.missingParents(of: root).map { ($0, false) } + layout
        for (url, excluded) in preparation { try Self.prepare(url, excluded: excluded, backup: backup) }
        for (url, excluded) in preparation { try Self.verify(url, excluded: excluded) }
    }

    /// Explicit first setup: mkdir claims a previously absent root. Existing or interrupted
    /// layouts are never repaired here. Lock state before the remaining layout becomes usable
    /// by ordinary openers; the body must retain a duplicate of this locked descriptor.
    static func withFreshLayout<T>(at requestedRoot: URL, backup: BackupWriter = writeBackupExclusion,
                                   body: (RuntimeStorage, Int32) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: try StorageProtection.path(requestedRoot), isDirectory: false)
        try StorageProtection.existingAncestors(of: root)
        var existing = stat()
        guard lstat(root.path, &existing) != 0, errno == ENOENT else {
            throw StateStoreError.setupRequiresInspection
        }
        for parent in try missingParents(of: root) { try prepare(parent, excluded: false, backup: backup) }
        // An atomic claim also excludes a second setup process. Never delete this marker on
        // failure: a later launch must inspect partial setup rather than blindly repeat it.
        guard mkdir(root.path, 0o700) == 0 else { throw StateStoreError.setupRequiresInspection }
        try prepare(root, excluded: false, backup: backup)
        let state = root.appending(path: Area.state.rawValue)
        try prepare(state, excluded: false, backup: backup)
        let descriptor = try openForPreparation(state)
        defer { close(descriptor) }
        guard StateFileIO.lock(descriptor, LOCK_EX | LOCK_NB) else {
            throw StateStoreError.fileUnwritable(name: .stateDirectory)
        }
        let storage = try RuntimeStorage(root: root, backup: backup)
        return try body(storage, descriptor)
    }

    /// Resolution only. No Application Support directory is created before ancestry checks.
    static func defaultRoot() throws -> URL {
        do {
            return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: false).appending(path: "Guesthouse")
        } catch { throw StorageFailure.inspectionFailed }
    }

    /// Each use rechecks the root, every managed intermediate, and the selected leaf, including
    /// backup-policy drift. Returning this URL does not authorize arbitrary child paths or writes.
    /// Reports the first observed leaf synchronously so an anchor can bind its later open.
    func location(for area: Area, didObserve: (StateFileIdentity) -> Void = { _ in }) throws -> URL {
        try Self.verify(root, excluded: false)
        var result = root
        let parts = area.rawValue.split(separator: "/")
        for (index, part) in parts.enumerated() {
            result.append(path: String(part))
            let observed = try StorageProtection.structure(result)
            if index == parts.count - 1 { didObserve(StateFileIdentity(observed)) }
            try Self.verify(result, excluded: index == parts.count - 1 && area.excludedFromBackup)
            try Self.verifyIdentity(result, expected: observed)
        }
        return result
    }

    /// Optional candidate setup, called only by the live StateStore owner under the shared
    /// Lume lease. Existing base layouts remain reopenable without a candidate configuration.
    /// Refuse unsafe writable parents before creating/repairing these fixed directories;
    /// preserve all files. This does not establish provider/process readiness (MVP §§3–4, 9).
    func prepareLumeProbeConfiguration() throws {
        _ = try location(for: .vms)
        let state = try location(for: .state)
        let staging = try location(for: .staging)
        let xdg = state.appending(path: "lume-xdg")
        // Lume SettingsManager uses XDG_CONFIG_HOME/lume, not the XDG root itself.
        let configuration = xdg.appending(path: "lume")
        let data = xdg.appending(path: "probe-data")
        let settings = try LumeProbeSettings(configuration: configuration, data: data, cache: staging)
        let directories = [xdg, configuration, data]
        for directory in directories { try Self.preflight(directory) }
        try settings.preflight()
        for directory in directories {
            try Self.prepare(directory, excluded: false, backup: Self.writeBackupExclusion)
        }
        try settings.prepare()
    }

    func environmentForLumeProbe() throws -> [String: String] {
        try lumeProbeContext().environment
    }

    /// Recheck at admission, immediately before spawn and before settlement under the lease.
    func lumeProbeContext() throws -> (environment: [String: String], settings: StateFileVersion) {
        _ = try location(for: .vms)
        let state = try location(for: .state)
        let staging = try location(for: .staging)
        let xdg = state.appending(path: "lume-xdg")
        let configuration = xdg.appending(path: "lume")
        try Self.verify(xdg, excluded: false)
        try Self.verify(configuration, excluded: false)
        let data = xdg.appending(path: "probe-data")
        try Self.verify(data, excluded: false)
        let version = try LumeProbeSettings(configuration: configuration, data: data, cache: staging).verify()
        return ([
            "LUME_TELEMETRY_ENABLED": "false", "LUME_UPDATE_CHECK": "false",
            "TMPDIR": staging.path, "XDG_CONFIG_HOME": xdg.path,
            // Recognized by LumeReleaseChannel, not a VM/cache/telemetry-home override.
            "LUME_HOME": configuration.path,
        ], version)
    }

    private static func components(root: URL) -> [(URL, Bool)] {
        var result: [(URL, Bool)] = []
        for area in Area.allCases {
            var url = root
            let parts = area.rawValue.split(separator: "/")
            for (index, part) in parts.enumerated() {
                url.append(path: String(part))
                result.append((url, index == parts.count - 1 && area.excludedFromBackup))
            }
        }
        return result
    }

    private static func preflight(_ url: URL) throws {
        try StorageProtection.existingAncestors(of: url)
        var info = stat()
        if lstat(url.path(percentEncoded: false), &info) == 0 {
            try StorageProtection.structure(url)
            // Check access across the whole layout before repairing earlier components.
            let fd = try openForPreparation(url)
            close(fd)
        } else if errno != ENOENT { throw StorageFailure.inspectionFailed }
    }

    private static func openForPreparation(_ url: URL) throws -> Int32 {
        // O_SEARCH includes O_DIRECTORY and permits descriptor-bound metadata repair without
        // list/read access. O_EVTONLY still needs read access without an Apple-only entitlement.
        // Retain O_RDONLY for readable leaves lacking search permission (for example, 0400).
        let path = url.path(percentEncoded: false)
        var fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == EACCES { fd = open(path, O_SEARCH | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { throw StorageFailure.inspectionFailed }
        return fd
    }

    private static func missingParents(of url: URL) throws -> [URL] {
        var missing: [URL] = [], candidate = url.deletingLastPathComponent()
        while true {
            var info = stat()
            if lstat(candidate.path(percentEncoded: false), &info) == 0 { return missing.reversed() }
            guard errno == ENOENT, candidate.path != "/" else { throw StorageFailure.inspectionFailed }
            missing.append(candidate)
            candidate.deleteLastPathComponent()
        }
    }

    private static func prepare(_ url: URL, excluded: Bool, backup: BackupWriter) throws {
        try preflight(url)
        let path = url.path(percentEncoded: false)
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw StorageFailure.inspectionFailed }
            // One component at a time, private from birth; never recursively traverse an
            // uninspected missing suffix. EEXIST still requires real-directory/owner checks.
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw StorageFailure.preparationFailed }
        }
        let expected = try StorageProtection.structure(url)
        let fd = try openForPreparation(url)
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, sameIdentity(opened, expected), opened.st_mode == expected.st_mode else {
            throw StorageFailure.unsafeStructure
        }
        guard let empty = acl_init(0) else { throw StorageFailure.preparationFailed }
        defer { acl_free(UnsafeMutableRawPointer(empty)) }
        // Mutate the inspected open directory, never chmod or set an ACL through a final link.
        guard fchmod(fd, 0o700) == 0, acl_set_fd(fd, empty) == 0 else { throw StorageFailure.preparationFailed }
        try verifyIdentity(url, expected: expected)
        try StorageProtection.verify(url)
        do { try backup(url, excluded) } catch { throw StorageFailure.preparationFailed }
        // Foundation's backup metadata API is path-based. Refuse a changed binding afterward;
        // this is not an atomic tree transaction or authority against hostile same-user races.
        try verifyIdentity(url, expected: expected)
        try verify(url, excluded: excluded)
    }

    private static func sameIdentity(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_uid == b.st_uid && a.st_mode & S_IFMT == S_IFDIR
    }
    private static func verifyIdentity(_ url: URL, expected: stat) throws {
        let current = try StorageProtection.structure(url)
        guard sameIdentity(current, expected) else { throw StorageFailure.unsafeStructure }
    }
    private static func verify(_ url: URL, excluded: Bool) throws {
        try StorageProtection.verify(url)
        // Explicitly discard Foundation resource values before observing current backup policy.
        var fresh = URL(fileURLWithPath: url.path(percentEncoded: false), isDirectory: true)
        fresh.removeAllCachedResourceValues()
        let actual: Bool?
        do { actual = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup }
        catch { throw StorageFailure.inspectionFailed }
        guard actual == excluded else { throw StorageFailure.protectionDrift }
    }
    static func writeBackupExclusion(_ url: URL, _ excluded: Bool) throws {
        var fresh = URL(fileURLWithPath: url.path(percentEncoded: false), isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try fresh.setResourceValues(values)
    }
}

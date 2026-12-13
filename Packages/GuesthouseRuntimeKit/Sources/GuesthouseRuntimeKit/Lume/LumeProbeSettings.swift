import Darwin
import Foundation
import GuesthouseCore

/// Lume 0.11.0 consults settings before evaluating the telemetry override (#82, MVP §3).
/// Supply only our own bytes. Never follow, parse, repair or replace an existing settings file.
struct LumeProbeSettings {
    private let path: String
    private let channel: String
    private let expected: Data

    init(configuration: URL, data: URL, cache: URL) throws {
        path = try StorageProtection.path(configuration.appending(path: "config.yaml"))
        channel = try StorageProtection.path(configuration.appending(path: "release-channel"))
        // The pinned reader splits lines, strips surrounding quotes without unescaping
        // and treats an embedded "- name:" as a new location. Refuse ambiguous roots.
        func quotedPath(_ url: URL) throws -> String {
            let value = try StorageProtection.path(url)
            guard value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
                  !value.contains("\""), !value.contains("\\"), !value.contains("- name:") else {
                throw StorageFailure.invalidLocation
            }
            return value
        }
        expected = Data("""
            defaultLocationName: "probe"
            cacheDirectory: "\(try quotedPath(cache))"
            cachingEnabled: false
            telemetryEnabled: false
            vmLocations:
              - name: "probe"
                path: "\(try quotedPath(data))"

            """.utf8)
    }

    private func exists(_ name: String) throws -> Bool {
        var entry = stat()
        if lstat(name, &entry) == 0 { return true }
        guard errno == ENOENT else { throw StorageFailure.inspectionFailed }
        return false
    }

    func preflight() throws {
        guard try !exists(channel) else { throw StorageFailure.unsafeStructure }
        if try exists(path) { _ = try verify() }
    }

    /// Only explicit preparation by the locked StateStore may create this file.
    /// A partial write remains for inspection and cannot be overwritten on retry.
    func prepare() throws {
        if try !exists(path) {
            let fd = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw StorageFailure.preparationFailed }
            defer { close(fd) }
            _ = try StateFileProtection.verify(fd, kind: .regularFile)
            try StateFileIO.writeAll(fd, expected, name: .stateDirectory)
        }
        _ = try verify()
    }

    func verify() throws -> StateFileVersion {
        var entry = stat()
        guard try !exists(channel), lstat(path, &entry) == 0 else { throw StorageFailure.unsafeStructure }
        try StateFileProtection.validateStructure(entry, kind: .regularFile)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw StorageFailure.inspectionFailed }
        defer { close(fd) }
        let before = try StateFileProtection.verify(fd, kind: .regularFile)
        let version = StateFileVersion(before)
        guard version == StateFileVersion(entry), before.st_size == expected.count else {
            throw StorageFailure.protectionDrift
        }
        var bytes = Data(count: expected.count)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard count == expected.count, bytes == expected,
              StateFileVersion(try StateFileProtection.verify(fd, kind: .regularFile)) == version,
              lstat(path, &entry) == 0, StateFileVersion(entry) == version else {
            throw StorageFailure.protectionDrift
        }
        return version
    }
}

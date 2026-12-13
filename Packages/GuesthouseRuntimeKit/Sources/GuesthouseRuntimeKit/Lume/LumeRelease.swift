import Foundation
import GuesthouseCore

/// Candidate identity for strict inspection only (#82, MVP §§3, 10). No provider selection
/// or VM operation. See docs/research/native-console.md before considering any viewer.
enum LumePin {
    // SemanticVersion normalizes trailing zeroes. Preserve the exact release spelling
    // for discovery, metadata and CLI identity checks.
    static let versionString = "0.11.0"
    static let version = SemanticVersion(versionString)!
    static let releaseTag = "lume-v\(versionString)"
    static let archiveName = "lume-\(versionString)-darwin-arm64.tar.gz"
    static let archiveSHA256 = "bfc97cf4a585b6926747fd4fd6e4fc7a78437855a6fd7180bf1051ec8da45d91"
    static let downloadURL = URL(string: "https://github.com/trycua/cua/releases/download/\(releaseTag)/\(archiveName)")!
    /// Canonical 20-byte CDHash derived from the official arm64 bundle's SHA-256 CodeDirectory.
    /// Unlike its unsealed Info.plist version, this binds discovery to the code we measured.
    static let codeDirectoryHash = "7663151d89be72c7758eeef25d1b9487f2c51427"
    static let executableSHA256 = "a2b258329be59b06f27483d0b6d46abae6c879cd110a22e29be488a672c400cb"
    static let bundleName = "lume.app"
    static let executableName = "lume"
    static let bundleIdentifier = "com.trycua.lume"
    static let teamIdentifier = "YCK386LBJ7"
    static let requiredEntitlements = ["com.apple.security.virtualization", "com.apple.vm.networking"]
    static let codeRequirement = #"identifier "com.trycua.lume" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "YCK386LBJ7""#
}

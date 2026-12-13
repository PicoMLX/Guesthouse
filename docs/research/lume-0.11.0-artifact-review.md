# Lume 0.11.0 inspection pin

On December 13, 2026 UTC, Codex verified the [official arm64 release](https://github.com/trycua/cua/releases/tag/lume-v0.11.0) in an isolated temporary directory on arm64 macOS 27.2.1 (26B131), using Xcode 27.2 (27B52). This is static evidence for [#82](https://github.com/PicoMLX/Guesthouse/issues/82) and [MVP §§3, 10](../../MVP-PLAN.md). No installer, provider, wrapper or VM ran. The [native console review](native-console.md) explains why attachment remains unavailable.

## Artifact identity

The [manifest](https://github.com/trycua/cua/releases/download/lume-v0.11.0/release-manifest.json) names revision [4c39ae23](https://github.com/trycua/cua/tree/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume). Both versioned archives matched the release API and manifest. The manifest matched the API.

| Measured item | Bytes | SHA-256 |
| --- | ---: | --- |
| [App archive](https://github.com/trycua/cua/releases/download/lume-v0.11.0/lume-0.11.0-darwin-arm64.tar.gz) | 6,291,538 | `bfc97cf4a585b6926747fd4fd6e4fc7a78437855a6fd7180bf1051ec8da45d91` |
| [Installer archive](https://github.com/trycua/cua/releases/download/lume-v0.11.0/lume-0.11.0-darwin-arm64.pkg.tar.gz) | 6,227,104 | `53706c3799ca5e42143c525d22d98b5102268ce92e96ac80f6f0e9b3cedf319c` |
| Manifest | 2,116 | `5dd39dfc4c145ac4057afa7a66b113c6e8e163932209f427545663b29e5643f4` |

The extractor rejected links, special files, duplicate names, absolute paths and traversal. Limits were 128 entries, 32 MiB per entry and 64 MiB expanded per archive. The app archive contained 16 entries totaling 22,246,184 bytes. The installer archive contained a single 6,306,619-byte package.

## Static checks

- The sandboxed `codesign` check reported unavailable authority and an invalid signature. Repeating strict, deep, all-architecture verification on the same files with access to macOS signing services passed. Gatekeeper accepted the app and installer as notarized Developer ID. The installer also passed `pkgutil --check-signature`.
- A temporary Swift test against the changed RuntimeKit sources checked the archive digest, copied only `lume.app` into a disposable private runtime layout and used `LumeBundle.locate`, `verify()` and `reverified(in:)`. The test passed with unchanged critical-file identity. This exercised the production strict Security.framework flags, nested-code validation, Developer ID requirement, team `YCK386LBJ7`, identifier `com.trycua.lume` and exact virtualization and VM networking entitlements.
- The hardened arm64 executable has SHA-256 `a2b258329be59b06f27483d0b6d46abae6c879cd110a22e29be488a672c400cb` and CDHash `7663151d89be72c7758eeef25d1b9487f2c51427`. The [inspection pin](../../Packages/GuesthouseRuntimeKit/Sources/GuesthouseRuntimeKit/Lume/LumeRelease.swift) retains the exact version spelling `0.11.0` even though compatibility comparisons normalize it to `0.11`. The rejected 0.5.3 artifact has no fallback path.

## Remaining work

Help declarations from fixtures only describe CLI options. A signed-app probe, whole-process ownership and recovery, guest credentials, console isolation and graceful shutdown still require review and verification. No human preflight, guest connectivity, MLX/GPU result or provider decision is implied. Keep [ADR 0002](../decisions/0002-prioritize-lume-and-shared-infrastructure.md) and the existing hardware gates in force.

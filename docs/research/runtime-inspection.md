# Inspecting the Lume candidate

This operator check for [#82](https://github.com/PicoMLX/Guesthouse/issues/82) under [MVP §§3–4, 8–10](../../MVP-PLAN.md) and [ADR 0002](../decisions/0002-prioritize-lume-and-shared-infrastructure.md) grants no VM, console or provider readiness.

1. In a Debug build, expand **Setup checks** and choose **Check runtime connection**. If setting up fresh storage, check the connection again after preparation.
2. Choose **Inspect Lume installation**. Guesthouse checks for unresolved launches, prepares protected settings directories and verifies the private bundle against the build’s pin. There is no download or automatic repair.
3. Only a Debug service with the reviewed 0.11.0 identity may run the four fixed diagnostics below. A different pin or a Release service stays on hold. Treat every advertised option as untested.
4. **Stop waiting** ends the client wait. Keep disks and metadata unchanged after interruption. Inspect actual ownership before continuing. Reconnecting cannot clear a retained intent.

## Which paths do these diagnostics use?

This review narrows the [earlier execution hold](lume-probe-path-controls.md) for the four commands below only.
It covers the [0.11.0 source](https://github.com/trycua/cua/tree/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume) and
the independent release tag, executable SHA-256 and CDHash in [the runtime policy](../../Packages/GuesthouseRuntimeKit/Sources/GuesthouseRuntimeKit/Lume/LumeProbeReporting.swift).
Strict signature, entitlement and file identity checks remain mandatory at each launch.

| Fixed arguments | Why the VM operation stays out of reach |
| --- | --- |
| `--version` | The [parser](https://github.com/apple/swift-argument-parser/blob/41982a3656a71c768319979febd796c6fd111d5c/Sources/ArgumentParser/Parsing/CommandParser.swift#L85-L112) recognizes the root version request. |
| `create --help` | The [help path](https://github.com/apple/swift-argument-parser/blob/41982a3656a71c768319979febd796c6fd111d5c/Sources/ArgumentParser/Parsing/CommandParser.swift#L145-L164) takes precedence over missing required arguments. No VM name is supplied. |
| `run --detach --help` | [Direct display startup](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Main.swift#L111-L131) skips detached invocations. Help selects the parser's help command before [detached launch](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Run.swift#L257-L266). |
| `attach --help` | Only [the attach command body](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Attach.swift#L47-L81) looks up the guest and requests a viewer. Help supplies no target. |

[Lume reads preferences before checking the environment](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Telemetry/TelemetryClient.swift#L461-L476).
Missing settings can trigger [a default configuration write](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/FileSystem/Settings.swift#L73-L99).
Guesthouse exclusively creates `state/lume-xdg/lume/config.yaml` with mode 0600, disabled telemetry and caching,
a private `probe-data` VM location and the staging directory for cache. No user configuration is imported.
The [pinned reader](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/FileSystem/Settings.swift#L375-L400)
interprets certain location text as structure, so ambiguous paths are refused before writing.

The runtime supplies only the two path overrides, staging as temporary storage, and explicit telemetry and update opt-outs.
The [installation recorder](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Telemetry/TelemetryClient.swift#L260-L271)
checks consent before opening lifecycle files. Stable Lume still resolves its normal home.
These controls cover the reviewed application paths and provide no OS-level filesystem or network sandbox.

The service refuses a release-channel override, linked or nonregular settings, unexpected permissions or ACLs,
and any byte mismatch. It checks the file identity and timestamps again before spawn and before recording success.
Interrupted writes and changed files require inspection. A human still needs to verify the signed app on an isolated account,
including untouched host settings and no unexpected writes, network activity or remaining children.
This review grants no installation, VM or viewer authority.

## What must the native console enforce?

Keep the viewer disabled. The following requirements come from source review of Lume 0.11.0
against [MVP §§3–5, 8–9](../../MVP-PLAN.md). They still require provider changes and human verification.

### Block file transfers for the whole run

An empty [startup share list](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Run.swift#L39-L43)
still leaves a [live sharing device](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Virtualization/VMVirtualizationService.swift#L630-L644).
The [display context](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L512-L539) supplies two independent callbacks.
An isolated run needs the VM owner to enforce both restrictions on first display and every attachment.

- **Folders.** Reject startup shares, omit the live device, withhold the
  [Share Folder callback](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VMDisplayPresenter.swift#L545-L566)
  and refuse [live updates](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L712-L753) at the owner.
- **File drops.** Withhold the [drop callback](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VMDisplayPresenter.swift#L362-L374)
  and refuse [SSH copies](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L756-L790) even when guest SSH works.

Verify both paths after closing and reopening the same VM. Check for host mounts and copied files
inside the guest. Check clipboard isolation, external disk and USB attachment, and VNC separately.

### Preserve saved work on Stop and Quit

- [Stop](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Stop.swift#L15-L24) can
  [escalate on timeout](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L1044-L1079).
  Even the [owner's signal handler](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L827-L837)
  can reach [a hard stop](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Virtualization/VMVirtualizationService.swift#L152-L168).
- [Shutdown](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/GuestPower.swift#L105-L138)
  takes an SSH and sudo password, [builds a remote command with it](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/GuestPower.swift#L22-L26)
  and [can retry or change SSH clients](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/GuestPower.swift#L56-L103).
  A successful request does not establish guest exit.

Prefer an owner operation that calls [requestStop()](https://developer.apple.com/documentation/virtualization/vzvirtualmachine/requeststop%28%29)
once. A Guesthouse-managed guest shutdown would instead require a named operation bound to the
current environment, boot and pinned SSH identity. In either case, confirm guest exit and owner
release independently. On refusal, timeout or disconnect, retain the disk and block duplicate
starts until inspection. Never automatically retry or force power off.

## Can a direct viewer replace native attachment?

Only for a **new boot under a different owner**. Apple's [view](https://developer.apple.com/documentation/virtualization/vzvirtualmachineview/virtualmachine) takes a live VM object. [Cove binds that object](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/NativeVMWindow.swift#L24-L38) in the process that started it.
[An external machine still goes through Lume](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/LumeService.swift#L9-L17). An environment UUID or a session file cannot supply the object to Guesthouse's GUI.

Keep provider-owned display first. If isolation or graceful shutdown remains blocked, reconsider
[MVP §1](../../MVP-PLAN.md) and the XPC boundary in a separate decision before implementing a backend.
The smallest useful experiment would require all three checks below.

- **One VM owner.** A signed, [virtualization-entitled](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.virtualization)
  process would own the machine and window together. Keep named requests and the single metadata
  writer in the runtime. Omit [Cove's optional sharing and macOS clipboard plumbing](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/NativeVZEngine.swift#L14-L48),
  file drop, VNC and host audio. Test close and reopen against the same live instance.
- **Exclusive disk access.** [Cove's lease](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/NativeVMStore.swift#L102-L124)
  and [Lume 0.11.0](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L248-L306)
  both guard resizing and lock the configuration. Lume also records a run owner. Prove contention,
  restart recovery and disk, hardware identifier and NVRAM pairing on disposable fixtures first.
  Refuse suspended, provisioning, resizing or uncertain bundles. Never take over a live disk.
- **Graceful stop.** [Request shutdown](https://developer.apple.com/documentation/virtualization/vzvirtualmachine/requeststop%28%29)
  and observe actual guest exit before releasing ownership. [Cove distinguishes graceful-only stop](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/NativeVZEngine.swift#L254-L292).
  A timeout must preserve the VM and require a separate force-stop decision under [ADR 0004](../decisions/0004-disposable-environments-persistent-work.md).

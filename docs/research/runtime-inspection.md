# Inspecting the Lume candidate

This is an operator check for [#82](https://github.com/PicoMLX/Guesthouse/issues/82)
under [MVP §§3–4, 8–10](../../MVP-PLAN.md) and [ADR 0002](../decisions/0002-prioritize-lume-and-shared-infrastructure.md).
It grants no VM, console or provider readiness.

1. In a Debug build, expand **Setup checks** and choose **Check runtime connection**.
   Prepare storage only for an intended setup. Check the connection again once metadata loads.
2. Choose **Inspect Lume installation**. Guesthouse prepares the protected settings directories,
   checks for unresolved launch evidence and verifies the private bundle against the build's pin.
   Missing or rejected bundles stop here. There is no download or automatic repair.
3. A matching bundle reaches an execution hold. The [path review](lume-probe-path-controls.md)
   must cover the exact executable before its digest can be approved for the four fixed probes.
   Updating a pin alone never grants that permission. Help declarations cannot establish isolation.
4. **Stop waiting** ends the client wait. Keep disks and metadata unchanged after an interrupted
   check. Inspect actual ownership before continuing. A new connection cannot clear a retained intent.

## Can a direct viewer replace native attachment?

Only for a **new boot under a different owner**. Apple's [view](https://developer.apple.com/documentation/virtualization/vzvirtualmachineview/virtualmachine)
takes a live virtual machine object. [Cove binds that object](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/NativeVMWindow.swift#L24-L38)
in the process that started it. [An external machine still goes through Lume](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/LumeService.swift#L9-L17).
An environment UUID or a session file cannot supply the object to Guesthouse's GUI.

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

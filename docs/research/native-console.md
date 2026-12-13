# A provider-owned native console

**Source review only, December 12, 2026.** Keep native attachment unavailable for
[Lume 0.11.0](https://github.com/trycua/cua/releases/tag/lume-v0.11.0).
The [separate static artifact checks](lume-0.11.0-artifact-review.md) executed no Lume code. Lume remains a candidate under
[ADR 0002](../decisions/0002-prioritize-lume-and-shared-infrastructure.md).

## Which process owns the VM?

[Cove boots stopped bundles directly](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/NativeVZEngine.swift#L14-L48)
and binds its viewer to that process's VM. For a VM already running under Lume,
[Cove asks Lume to show its own viewer](https://github.com/plotarmordev/cove/blob/28c55554ff3f650914fd4c74d613459d00bb4dc3/Sources/Cove/Virtualization/LumeService.swift#L9-L17).
Only the second design fits [MVP-PLAN.md](../../MVP-PLAN.md) §§1, 3–4.
Guesthouse's sandboxed UI would request a named operation by environment ID.
The XPC runtime would verify the provider, private store and live owner before
requesting a window. Lume would retain the VM and display.

## What the 0.11.0 source establishes

- [Explicit native attachment](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Attach.swift#L58-L80)
  avoids the default VNC fallback. [Success means a signal was sent](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/NativeDisplayAttachService.swift#L80-L109).
  Window visibility and responsiveness still need independent confirmation.
- [VNC defaults on](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Run.swift#L69-L74) independently of viewer choice.
  Require VNC disabled and [omit host audio and clipboard devices](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Commands/Run.swift#L109-L139).
  [Initial startup checks the clipboard policy](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L495-L505),
  but [macOS attachment starts the SSH clipboard watcher](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L600-L643)
  without checking it again. This can re-enable synchronization even after a restricted start.
- [File drop and folder sharing remain wired into the viewer](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L512-L539).
  Omitting startup shares still leaves a [live macOS sharing device](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Virtualization/VMVirtualizationService.swift#L630-L644).
  The viewer can request [writable shares and SSH file transfers](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L712-L797).
  I found no run option to disable both actions.
- [Close and Lume Dock Quit hide the viewer](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VMDisplayPresenter.swift#L810-L832).
  Guesthouse Quit requires graceful guest shutdown under [ADR 0004](../decisions/0004-disposable-environments-persistent-work.md).
  Lume's [shutdown signal handler](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/VM/VM.swift#L799-L837)
  reaches [a direct VM stop](https://github.com/trycua/cua/blob/4c39ae238c804ebc5bbca50c5c24c48ab2716226/libs/lume/src/Virtualization/VMVirtualizationService.swift#L152-L168),
  which [Apple describes as destructive](https://developer.apple.com/documentation/virtualization/vzvirtualmachine/stop%28completionhandler%3A%29).

## When to reconsider

Recheck a pinned revision once policy survives attachment, transfer controls
can be disabled, and normal shutdown can avoid forced power-off. Require strict
artifact verification and reviewed human preflight under [#82](https://github.com/PicoMLX/Guesthouse/issues/82).
Formal gates require a separate provider decision and updated procedures.

1. Check first boot, close, reopen and resize under build load. Verify the same
   running guest, no VNC listener, no clipboard sync or host file transfer, and
   refusal of stale targets. Check graceful Stop and Quit, preservation of saved
   work on the same disk after Start, and no duplicate start after interruption
   ([#35](https://github.com/PicoMLX/Guesthouse/issues/35), MVP §§4, 8–11).
2. Verify Codex SSH against the pinned guest identity separately from guest-only
   UI interaction and human takeover ([#188](https://github.com/PicoMLX/Guesthouse/issues/188), MVP §§5–6).
   Require an independent native guest MLX/GPU workload under MVP §8.

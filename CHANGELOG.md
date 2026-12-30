# Changelog

All notable changes to Fluere are documented here.

## 0.1.2 - 29 December 2026

- Renamed two private fields so that `Set` and `Update` no longer share a hash slot with a pair
  of fields. In native code `Set` is 1.43 times as fast on an unobserved source, 1.84 times when
  the value is unchanged, and `Update` 1.14 times. Interpreted: 1.04, 1.10 and 1.02 times
  (Apple M1, Lune 0.11.2, median of 3 processes).
- Looking up a cleanup's `Destroy` or `Disconnect` no longer creates a closure. Scopes full of
  connections are created and destroyed 1.2 times as fast in both modes.

- Fixed `onCleanup`, and effects, computeds and scopes created inside a cleanup, attaching to
  whichever effect or scope happened to trigger that cleanup.
- Fixed reads inside a source's `equals` function subscribing the effect or computed that writes to it.
- `Scope:Effect` names itself in its argument error instead of `Fluere.effect`.

## 0.1.1 - 29 December 2026

- Report public validation errors at the caller, including invalid equality
  functions passed to `signal` and invalid cleanup or effect arguments on scopes.
- Fixed an effect that could stop updating for good when checking one of its
  dependencies destroyed that dependency.
- Verify caller locations, NaN cutoff, and queue and graph-stack reference cleanup
  on source and minified builds in both interpreted and native Lune.
- Report a runaway effect loop at the caller of the function that started it: `Set`,
  `Update`, a `signal` setter, `batch`, `effect`, `Scope:Effect` or `flush`. One
  started by a computed read has no source location.
- Speed up the specs: the watchdog no longer holds each finished spec open for
  five seconds under Lune 0.10.4.
- Measured and rejected: caching `trackDep` upvalues in locals, splitting its
  miss path, localising the propagation stack, and not preallocating the module
  stacks and queues.

## 0.1.0 - 26 December 2026

Initial release of Fluere, part of [Struere](https://github.com/struere).

### Highlights
- **Reactive graph core (`src/init.luau`):** single-file, zero-dependency `--!native` + `--!optimize 2` Luau module with push-pull Clean / Check / Dirty state tracking and versioned dependency stamps.
- **Complete primitive set:** `Fluere.source`, `Fluere.signal`, `Fluere.computed`, `Fluere.effect`, `Fluere.onCleanup`, `Fluere.scope`, `Fluere.batch`, `Fluere.flush`, `Fluere.untrack`, and `Fluere.peek`.
- **Glitch-free & dynamic:** single-evaluation diamond propagation, lazy computeds with early cutoff (NaN-safe default `==` and custom `equals`), positional O(1) steady-state dependency tracking, and automatic unlinking on conditional branch switches.
- **Safety & lifecycle:** cached computed errors that readers may catch, scope and effect ownership of everything created inside them, cycle detection in computeds, bounded runaway effect loop guard (100 flush passes), error isolation with full tracebacks in effects and cleanups, exception-safe nested `batch` / `untrack` / `scope`, adaptive O(1) subscriber indexing for high fan-out teardown, and zero memory retention after `:Destroy()`.
- **Struere ecosystem compatibility:** every handle implements `:Destroy()` for seamless Purgare tracking; `Scope:Add` accepts functions, `:Destroy()` handles, `:Disconnect()` connections (Nuntiare / `RBXScriptConnection`), and `Instance`s.
- **Strict Luau types & release gate:** verified with `luau-lsp 1.70.1`, Darklua minification, Argon `.rbxm` models (`Fluere.rbxm` and `Fluere-source.rbxm`), and full source + minified spec suites.

# Changelog

All notable changes to Fluere are documented here.

## 0.1.0 - 26 December 2026

Initial release of Fluere, part of [Struere](https://github.com/struere).

### Highlights
- **Reactive graph core (`src/init.luau`):** single-file, zero-dependency `--!native` + `--!optimize 2` Luau module with push-pull Clean / Check / Dirty state tracking and versioned dependency stamps.
- **Complete primitive set:** `Fluere.source`, `Fluere.signal`, `Fluere.computed`, `Fluere.effect`, `Fluere.onCleanup`, `Fluere.scope`, `Fluere.batch`, `Fluere.flush`, `Fluere.untrack`, and `Fluere.peek`.
- **Glitch-free & dynamic:** single-evaluation diamond propagation, lazy computeds with early cutoff (NaN-safe default `==` and custom `equals`), positional O(1) steady-state dependency tracking, and automatic unlinking on conditional branch switches.
- **Safety & lifecycle:** cached computed errors that readers may catch, scope and effect ownership of everything created inside them, cycle detection in computeds, bounded runaway effect loop guard (100 flush passes), error isolation with full tracebacks in effects and cleanups, exception-safe nested `batch` / `untrack` / `scope`, adaptive O(1) subscriber indexing for high fan-out teardown, and zero memory retention after `:Destroy()`.
- **Struere ecosystem compatibility:** every handle implements `:Destroy()` for seamless Purgare tracking; `Scope:Add` accepts functions, `:Destroy()` handles, `:Disconnect()` connections (Nuntiare / `RBXScriptConnection`), and `Instance`s.
- **Strict Luau types & release gate:** verified with `luau-lsp 1.70.1`, Darklua minification, Argon `.rbxm` models (`Fluere.rbxm` and `Fluere-source.rbxm`), and full source + minified spec suites.

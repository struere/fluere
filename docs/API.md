# Fluere API

- [Module](#module)
- [Sources & signals](#sources--signals)
- [Computed values](#computed-values)
- [Effects & cleanups](#effects--cleanups)
- [Scopes](#scopes)
- [Batching, flushing & untracked reads](#batching-flushing--untracked-reads)
- [Exported types](#exported-types)

## Module

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Fluere = require(ReplicatedStorage.Fluere)
```

| Member | Meaning |
| --- | --- |
| `Fluere.VERSION` | Version string (e.g. `"0.1.0"`). |
| `Fluere.source(initial, equals?)` | Creates a reactive `Source<T>`. |
| `Fluere.signal(initial, equals?)` | Creates an ergonomic `(() -> T, (T) -> ())` getter/setter pair. |
| `Fluere.computed(fn, equals?)` | Creates a lazy, memoized `Computed<T>`. |
| `Fluere.effect(fn)` | Creates and runs a reactive `Effect`. |
| `Fluere.onCleanup(fn)` | Registers a cleanup callback on the active effect or scope. |
| `Fluere.scope(fn)` | Creates a `Scope`, runs `fn(scope)`, and returns `(scope, ...)`. |
| `Fluere.batch(fn)` | Defers effect flushes until the outermost batch exits. |
| `Fluere.flush()` | Flushes pending effects synchronously. |
| `Fluere.untrack(fn)` | Runs `fn` without subscribing to reactive reads. |
| `Fluere.peek(node)` | Reads a `Source<T>` or `Computed<T>` without subscribing. |

## Sources & signals

### `Fluere.source<T>(initial: T, equals?: (T, T) -> boolean): Source<T>`

Creates a writable reactive cell holding `initial`. Equality defaults to
NaN-safe `==` (`a == b or (a ~= a and b ~= b)`). If `equals` is provided,
writes where `equals(prev, next)` returns `true` are no-ops.

| Method | Meaning |
| --- | --- |
| `source:Get(): T` | Returns the current value and subscribes the active `Computed` or `Effect`, if any. |
| `source:Set(value: T)` | Updates the value if unequal, marks downstream nodes, and flushes pending effects unless inside a `batch` or active `flush`. |
| `source:Update(fn: (T) -> T): T` | Calls `fn(current)` untracked, writes the returned value via `:Set()`, and returns the resulting value. |
| `source:Peek(): T` | Returns the current value without subscribing. |
| `source:Destroy()` | Marks the source destroyed, unlinks all downstream subscribers, and turns subsequent `:Set()`/`:Update()` calls into no-ops. Idempotent. |

### `Fluere.signal<T>(initial: T, equals?: (T, T) -> boolean): (() -> T, (T) -> ())`

Ergonomic closure pair backed by a `Source<T>`. Calling `get()` tracks the read
in active computeds/effects; calling `set(value)` updates with equality check
and flushes downstream effects.

```lua
local count, setCount = Fluere.signal(0)
setCount(count() + 1)
```

## Computed values

### `Fluere.computed<T>(fn: () -> T, equals?: (T, T) -> boolean): Computed<T>`

Creates a lazy derived value that tracks every reactive read performed during
`fn()`.

- **Lazy:** `fn` is not invoked until `:Get()` or `:Peek()` is called (or an
  effect reads it).
- **Glitch-free:** Diamond graphs (`A -> B, C -> D`) evaluate `D` once per `A`
  update and never observe mismatched intermediate states.
- **Early cutoff:** If recomputation yields an equal value (by NaN-safe `==` or
  `equals`), downstream computeds and effects do not re-run.
- **Dynamic re-binding:** Dependencies not read in the latest evaluation are
  automatically unlinked.
- **Cycle detection:** Reading a computed while it is already evaluating raises
  `"Fluere: cyclic dependency detected in computed"` without corrupting the
  graph or tracking stack.
- **Error caching:** If `fn` or `equals` throws, the error is stored like a value
  and re-thrown to every reader without running `fn` again until a dependency
  changes. Readers may `pcall` the read and fall back, and they update when it
  recovers.
- **Pure:** `fn` must not yield, and should not write to sources it reads.
- **Nesting:** One read can evaluate at most 150 nested computeds that were never
  read before; beyond that it raises an error. Read long chains as you build
  them. Later updates have no depth limit.
- **Ownership:** A computed created inside a `Fluere.scope` callback or an effect
  is destroyed with it. Destroy any other computed that reads a longer-lived
  source, or the source keeps it alive.

| Method | Meaning |
| --- | --- |
| `computed:Get(): T` | Evaluates if dirty/check, subscribes the active reader, and returns the cached value. |
| `computed:Peek(): T` | Evaluates if dirty/check without subscribing, and returns the value. |
| `computed:Destroy()` | Keeps the last value, unlinks from all upstream dependencies and downstream subscribers and releases `fn` and `equals`. Idempotent. |

## Effects & cleanups

### `Fluere.effect(fn: EffectFn): Effect`

Runs `fn` immediately to record its initial dependencies and re-runs it whenever
any tracked dependency changes value.

- If `fn` returns a function, that cleanup runs before the next re-execution and
  when the effect is destroyed.
- `Fluere.onCleanup(cb)` called inside `fn` registers additional cleanups that
  run in strict LIFO order alongside any returned cleanup function (the returned
  cleanup runs first, followed by `onCleanup` callbacks in reverse registration
  order).
- Effects created inside an active `Fluere.scope(fn)` callback automatically
  attach to that scope. Effects, computeds and scopes created inside another
  `Fluere.effect` are destroyed before the parent effect re-runs or destroys.
- `fn` must not yield. Use `task.spawn` for work that waits.
- Reads made inside a cleanup are never tracked.
- Runtime errors in `fn` or its cleanups are caught with `xpcall` and reported
  via `warn` (or `print` fallback) with a full traceback, never blocking sibling
  effects or remaining cleanups.

| Method | Meaning |
| --- | --- |
| `effect:Destroy()` | Unlinks all upstream dependencies, detaches from any owning `Scope` in O(1), runs pending cleanups in LIFO order, and marks the effect destroyed. Compatible with Purgare `:Add()`. Idempotent. |
| `effect:IsDestroyed(): boolean` | Returns `true` after `:Destroy()`. |

### `Fluere.onCleanup(fn: () -> ())`

Registers `fn` to run when the current effect re-runs/destroys, or when the
current `Fluere.scope(fn)` destroys. Raises an error if called outside an effect
or scope.

## Scopes

### `Fluere.scope<R...>(fn: (Scope) -> R...): (Scope, R...)`

Creates a `Scope`, runs `fn(scope)` with that scope as the active owner (and
untracked, so reads inside `fn` do not leak into an outer computation), and
returns `(scope, ...)` with all return values from `fn`.

If `fn` throws, any effects or cleanups already registered on `scope` are
destroyed before the error is re-thrown. Computeds and nested scopes created inside
`fn` belong to the scope too, and are destroyed with it.

| Method | Meaning |
| --- | --- |
| `scope:Add(cleanup: Cleanup)` | Registers a function `() -> ()`, a `:Destroy()` object (including Purgare cleaners, Fluere handles, or Roblox `Instance`s), or a `:Disconnect()` object (including Nuntiare connections or `RBXScriptConnection`s). If `scope` is already destroyed, invokes `cleanup` immediately. |
| `scope:Effect(fn: EffectFn): Effect` | Creates an effect owned by `scope`. If `scope` is already destroyed, returns a destroyed `Effect` without invoking `fn`. |
| `scope:Destroy()` | Tears down all owned effects, child scopes, and cleanups in strict LIFO order with error isolation. Idempotent. |
| `scope:IsDestroyed(): boolean` | Returns `true` after `:Destroy()`. |

## Batching, flushing & untracked reads

### `Fluere.batch<R...>(fn: () -> R...): R...`

Defers effect flushes until the outermost `batch` exits, preserving all return
values of `fn`. Supports arbitrary nesting. If `fn` throws, batch depth is
restored safely, any pending effects dirtied before the throw are flushed on
outermost exit, and the error is re-thrown.

### `Fluere.flush()`

Synchronously flushes all currently pending effects (including inside a `batch`
if called explicitly). Safe to call re-entrantly from inside an effect. Trips a
runaway effect loop error if effects continuously re-schedule across more than
100 consecutive flush passes. Effects dropped this way run again on the next change
to one of their dependencies.

### `Fluere.untrack<R...>(fn: () -> R...): R...`

Runs `fn` with dependency tracking suspended and returns all values from `fn`.
Always restores the previous tracking context even if `fn` throws.

### `Fluere.peek<T>(node: Source<T> | Computed<T>): T`

Convenience shorthand for `node:Peek()`. Reads a `Source` or `Computed` without
subscribing; evaluates a dirty `Computed` lazily so the returned value is always
current.

## Exported types

```lua
export type EqualityFn<T> = (T, T) -> boolean

export type Cleanup =
	(() -> ())
	| { Destroy: (self: any) -> () }
	| { Disconnect: (self: any) -> () }
	| Instance
	| RBXScriptConnection

export type EffectFn = (() -> (() -> ())?) | (() -> ())

export type Source<T> = {
	Get: (self: Source<T>) -> T,
	Set: (self: Source<T>, value: T) -> (),
	Update: (self: Source<T>, fn: (T) -> T) -> T,
	Peek: (self: Source<T>) -> T,
	Destroy: (self: Source<T>) -> (),
}

export type Computed<T> = {
	Get: (self: Computed<T>) -> T,
	Peek: (self: Computed<T>) -> T,
	Destroy: (self: Computed<T>) -> (),
}

export type Readable<T> = {
	Get: (self: any) -> T,
	Peek: (self: any) -> T,
}

export type Effect = {
	Destroy: (self: Effect) -> (),
	IsDestroyed: (self: Effect) -> boolean,
}

export type Scope = {
	Add: (self: Scope, cleanup: Cleanup) -> (),
	Effect: (self: Scope, fn: EffectFn) -> Effect,
	Destroy: (self: Scope) -> (),
	IsDestroyed: (self: Scope) -> boolean,
}

export type Fluere = {
	VERSION: string,
	source: <T>(initial: T, equals: EqualityFn<T>?) -> Source<T>,
	signal: <T>(initial: T, equals: EqualityFn<T>?) -> (() -> T, (T) -> ()),
	computed: <T>(fn: () -> T, equals: EqualityFn<T>?) -> Computed<T>,
	effect: (fn: EffectFn) -> Effect,
	onCleanup: (fn: () -> ()) -> (),
	scope: <R...>(fn: (Scope) -> R...) -> (Scope, R...),
	batch: <R...>(fn: () -> R...) -> R...,
	flush: () -> (),
	untrack: <R...>(fn: () -> R...) -> R...,
	peek: <T>(node: Source<T> | Computed<T>) -> T,
}
```

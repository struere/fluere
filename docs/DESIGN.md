# Fluere Design & Architecture

Fluere is a single-file, zero-dependency reactive state graph (`src/init.luau`)
built for [Struere](https://github.com/struere) and designed to pair cleanly
with [Purgare](https://github.com/struere/purgare) and
[Nuntiare](https://github.com/struere/nuntiare).

## Core Algorithm: Push-Pull (Clean / Check / Dirty)

Fluere uses a version-stamped **push-pull** state machine:

1. **Push phase (`propagate`)** runs when a `Source` changes value:
   - Increments `source._version`.
   - Marks direct subscribers `FLAG_DIRTY` (a direct dependency definitely
     changed).
   - Walks transitive downstream subscribers iteratively using a reusable
     module-level stack (`propStack`), marking `FLAG_CLEAN` nodes as
     `FLAG_CHECK` and enqueueing `Effect` nodes onto `pendingQueue`.
   - Already-marked nodes stop traversal immediately, keeping propagation
     strictly **O(V + E)**.
2. **Pull phase (`refresh` & `runEffect`)** runs lazily on `:Get()` /
   `:Peek()` or during `flush()`:
   - A `FLAG_CLEAN` (`_flags == 0`) computed returns `self._value` after a
     single integer comparison.
   - A `FLAG_CHECK` node inspects its direct dependencies in order via
     `refresh`, lazily updating upstream computeds and comparing
     `dep._version` against the recorded `_depVers[i]`. The walk uses an explicit
     stack, so its depth is unlimited.
   - If every direct dependency kept the same version (early cutoff), the node
     clears `FLAG_CHECK` and skips recomputation completely.
   - If any dependency changed version, the node recomputes `fn()`, compares the
     new result with `isEqual`, and increments `_version` only if the value
     actually changed.

### Why Diamonds Are Always Glitch-Free

Consider `A -> B, C -> D -> E`:

1. `A:Set(2)` marks `B` and `C` `FLAG_DIRTY`, marks `D` `FLAG_CHECK`, and
   enqueues `E` as `FLAG_CHECK`.
2. `flush()` inspects `E`, which pulls `D`.
3. `D` (`FLAG_CHECK`) checks `B` (`FLAG_DIRTY`), recomputes `B`, observes
   `B._version` changed, and begins recomputing `D`.
4. `D` reads `B:Get()` (already clean, returns new `B`) and `C:Get()` (still
   `FLAG_DIRTY`, immediately updates `C` and returns new `C`).
5. `D` finishes with both fresh `B` and fresh `C`, increments `D._version`, and
   `E` runs once.

`D` never sees a new `B` paired with a stale `C`, and neither `D` nor `E` runs
more than once per update.

## Luau Performance Engineering

### 1. Positional O(1) Steady-State Dependency Tracking
Most reactive re-executions read the same dependencies in the same order.
`trackDep` keeps a cursor `activeTrackIndex` into `sub._deps`:

- **Fast path:** `deps[idx] == producer` updates `depVers[idx] = producer._version`
  and advances `activeTrackIndex` in O(1) with zero table allocations, zero
  searches, and zero subscriber-list churn.
- **Branch changes & reorders:** Reordered reads swap slots in place; new
  dependencies displace the previous entry to the tail; at `endTrack`, any
  trailing slots beyond `activeTrackIndex` are unlinked from their producers and
  cleared to `nil`.
- **Large fan-in:** Duplicate checks use a short linear scan for `<= 16` deps
  and lazily allocate a pass-local hash set only on cache misses beyond 16 deps.

### 2. Adaptive O(1) Subscriber Indexing
Producers (`Source` and `Computed`) store subscribers in a packed flat array
`_subs` with zero hash map allocation for typical small fan-out (`< 16` subs).
Once a producer reaches 16 subscribers, it lazily builds `_subIndex`
(`{ [sub]: slot }`) so swap-with-last removal in `removeSub` runs in **O(1)** —
preventing O(N^2) teardown on high fan-out hubs.

### 3. Double-Buffered Iterative `flush()`
`flush()` alternates between two pre-allocated module queues (`queueA` and
`queueB`). Each pass drains one queue in FIFO order while any newly scheduled
effects from that pass append to the alternate queue:

- Zero array shifting (`table.remove`) and zero steady-state allocations.
- `passes` accurately counts causal feedback passes rather than fan-out width,
  so 1,000 independent effects subscribed to one source complete in 1 pass while
  a self-triggering infinite loop trips `MAX_FLUSH_PASSES` (100) cleanly.

### 4. Zero-Closure Batch, Untrack, and Scope Wrapping
`Fluere.batch`, `Fluere.untrack`, and `Fluere.scope` use vararg helper tails
(`finishBatch`, `finishUntrack`, `finishScope`) around `pcall` so 0, 1, or N
return values flow through with zero `table.pack` allocation while guaranteeing
state restoration on errors.

### 5. O(1) Scope Unlinking with Amortized Compaction
Effects and nested scopes store their parent scope pointer and slot index
(`_parent`, `_parentSlot`). Destroying a child early clears its slot to `false`
in O(1) (preserving strict LIFO order and freeing it immediately for GC) and
compacts the scope array in place once `dead >= 16` and `dead * 2 >= len`.

### 6. Field Names Chosen by Hash Slot

`_subsCount` and `_isEqual` are named so that no method of a source [shares a hash slot](https://github.com/struere/discere/blob/main/docs/FINDINGS.md#keep-method-names-out-of-a-crowded-hash-slot)
with two fields. Ordering the constructors so that shared fields sit in matching slots across sources,
computeds and effects was tried too. It gained 5% native on `dynamic_branch_switch`, 2% on
`diamond_1x2x1` and nothing measurable elsewhere, so the readable order stayed.

### 7. Where Depth Is Limited
Marking and checking are iterative, so updating a settled chain works at any
depth. Evaluation is not: a computed's function calls the next one's `:Get()`.
Each level needs a `pcall`, and Luau allows about 200 of those nested. Fluere
stops at 150 with a clear error instead of a C stack overflow. This only affects
long chains where nothing has been read yet.

## Safety Invariants

- **Cycle detection:** `FLAG_EVALUATING` is set while a `Computed` checks deps
  or runs `fn()`. Re-entering `:Get()` or `:Peek()` on an evaluating computed
  immediately raises `"Fluere: cyclic dependency detected in computed"`. The read
  is tracked first, so the reader re-evaluates once the cycle is broken.
- **Computed errors are values:** A throwing computed stores the error and
  increments `_version`, then behaves like any clean node. Propagation needs no
  special case, readers that catch the error can fall back, and recovery always
  increments `_version`, so effects re-run even when the recovered value equals
  the one before the error.
- **Ownership:** The running effect or scope adopts each effect, computed and scope
  created inside it. Computeds must be owned because a source holds strong
  references to its subscribers.
- **Error isolation:** Effects and cleanups execute under `xpcall` with
  `debug.traceback`, warning via `warn` (or `print` fallback) without preventing
  sibling effects or remaining cleanups from running.
- **Zero retention on `:Destroy()`:** Every node unlinks its graph edges and
  clears closure/callback references on `:Destroy()`, verified by weak-table GC
  tests in `tests/Spec/lifecycle_and_gc.spec.luau`.
- **Checked against a naive model:** `tests/Spec/random_graphs.spec.luau` builds
  random graphs with branches, cutoffs and errors, and compares every result with
  a plain recompute. It also checks that no computed runs twice in one update.

## Native and lifecycle verification

Public argument checks raise from the API entry point so callers get the
same source location with `--!optimize 2` in both execution modes. A computed
that destroys itself while running still gives its reader that run's result or
error, and then keeps its last value.

A check of an effect's dependencies can destroy one of them. The effect's list
keeps a gap in its place until the effect next runs, because moving another
dependency into the gap would hide it from the check.

Weak-value tests leave the module alive while abandoning graphs after a
successful pull, a failed pull, a reentrant flush, and a runaway flush. This
covers the reusable stacks and both effect queues, including the queue that
the runaway guard discards. Destroyed sources and computeds intentionally
keep their last published value available through reads.

A runaway effect loop is reported at the caller of the write, `batch`, `effect` or
`flush` that started it. One that surfaces through a computed read has no location.

Paired Lune timings against the previous source (three pinned processes per mode)
were level for `Set` and interpreted code. Natively, a `Set` that runs an effect was
about 3% slower. Effect creation varies too much between processes to compare.

Tried and rejected, so they need not be tried again:

- Copying `activeTrackIndex` and `activeSeen` into locals in `trackDep`, moving
  its miss path into a second function, and localising the stack in
  `propagate`: ties in both modes.
- One shared write function for `Set`, `Update` and the `signal` setter: `Set` became
  22% slower interpreted and 15% slower native, so it has its own copy.
- Creating the module's stacks and queues empty instead of with
  `table.create`: a bare import is about a microsecond cheaper, but the saving
  disappears once a first graph is built.

## Benchmarks

Measured with [benchmarks/bench.luau](../benchmarks/bench.luau) under Lune
`0.10.4` (interpreted, pinned to performance cores, median of 11 rounds). A row is one
write with every update it causes, except the last, which creates and destroys one
effect:

| Benchmark | Median | Per second |
| --- | ---: | ---: |
| `source_set_unobserved` | 152 ns | 6,579,727 |
| `source_to_effect` | 1,180 ns | 847,522 |
| `diamond_1x2x1` | 5,678 ns | 176,118 |
| `diamond_fanout_16` | 23,726 ns | 42,148 |
| `deep_chain_64` | 88,609 ns | 11,286 |
| `dynamic_branch_switch` | 2,980 ns | 335,599 |
| `batch_16_sources` | 9,535 ns | 104,876 |
| `effect_create_teardown_1000` | 2,220 ns | 450,369 |

# Fluere

*Fluere*, Latin "to flow". Fast, strictly typed, fine-grained reactive state
graph for Roblox and Luau.

Part of [Struere](https://github.com/struere), built to pair cleanly with
[Purgare](https://github.com/struere/purgare) and
[Nuntiare](https://github.com/struere/nuntiare).

Release: [v0.1.0](https://github.com/struere/fluere/releases/tag/v0.1.0) · [Documentation & live demo](https://struere.github.io/fluere/)

## Quick start

### Sources, computeds, and effects

```lua
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Fluere = require(ReplicatedStorage.Fluere)

local health = Fluere.source(100)
local maxHealth = Fluere.source(100)

-- Lazy, glitch-free derived state: only recomputes when read and dirty.
local ratio = Fluere.computed(function(): number
	return math.clamp(health:Get() / maxHealth:Get(), 0, 1)
end)

local status = Fluere.computed(function(): string
	return if ratio:Get() <= 0.25 then "critical" else "healthy"
end)

-- Tracks reads automatically; runs returned cleanup before re-execution and on Destroy().
local eff = Fluere.effect(function()
	local current = status:Get()
	print("status:", current)
	return function()
		print("leaving status:", current)
	end
end)

-- Batch multiple writes so effects flush once with consistent derived state.
Fluere.batch(function()
	health:Set(20)
	maxHealth:Set(100)
end)

eff:Destroy()
```

### Scopes & Purgare / Nuntiare pairing

```lua
local Purgare = require(ReplicatedStorage.Purgare)
local Fluere = require(ReplicatedStorage.Fluere)

local cleaner = Purgare.new()

-- Every Fluere handle implements :Destroy(), so Purgare auto-detects it.
local scope, initialLabel = Fluere.scope(function(s)
	local coins, setCoins = Fluere.signal(0)
	local label = Fluere.computed(function(): string
		return `Coins: {coins()}`
	end)

	s:Effect(function()
		coinText.Text = label:Get()
	end)

	-- Scope:Add accepts functions, :Destroy() objects, :Disconnect() connections, and Instances.
	s:Add(coinAwardedSignal:Connect(function(amount: number)
		setCoins(coins() + amount)
	end))

	return label:Peek()
end)

cleaner:Add(scope)
print(initialLabel)
```

## Why Fluere

- **Glitch-free diamond propagation.** Push-pull Clean / Check / Dirty state
  tracking with per-dependency version stamps ensures diamonds (`A -> B, C -> D`)
  evaluate `D` once per `A` update and never observe stale `C` alongside new `B`.
- **Lazy computeds with early cutoff.** Computeds stay idle until read. When a
  recomputation produces an equal value (by NaN-safe `==` or a custom `equals`
  comparator), downstream computeds and effects skip execution completely.
- **Dynamic dependency re-binding.** Conditional branches
  (`if flag:Get() then a:Get() else b:Get()`) automatically unlink inactive
  dependencies so unused sources never trigger stale recomputations or retain
  abandoned nodes.
- **Safety without ceremony.**
  - Cycle detection in `computed` raises a clear error without corrupting the
    graph or active tracking stack.
  - Runaway effect loops trip a bounded flush-pass guard and reset cleanly.
  - Effect and cleanup errors are isolated with `xpcall` and warned with full
    tracebacks so sibling effects and remaining cleanups always run.
  - `Fluere.batch` always restores batch depth and flushes pending updates even
    if the callback throws.
- **Zero memory retention after `:Destroy()`.** Destroying a `Source`,
  `Computed`, `Effect`, or `Scope` unlinks all upstream and downstream edges and
  clears closure references so garbage collection reclaims everything cleanly.
- **Owned by scopes.** Effects, computeds and nested scopes created inside a
  `Fluere.scope` or effect are destroyed with it.
- **Zero dependencies, native Luau.** Single-file `--!native` + `--!optimize 2`
  module with positional O(1) steady-state dependency tracking, iterative
  propagation, adaptive O(1) subscriber indexing on high fan-out
  nodes, and strict generic Luau types verified by `luau-lsp`.

## Install

Download `Fluere.rbxm` from [the latest release](https://github.com/struere/fluere/releases/latest),
or build it yourself with the tools pinned in `rokit.toml`:

```sh
rokit install
lune run tools/verify.luau   # checks everything, then writes both models to build/
```

This produces:
- `build/Fluere.rbxm`: minified, with `--!native` and Luau types kept.
- `build/Fluere-source.rbxm`: readable source.

Place the model in `ReplicatedStorage` under the name `Fluere`.

## Documentation

- [docs/API.md](docs/API.md) — full API reference, semantics, and exported types.
- [docs/DESIGN.md](docs/DESIGN.md) — push-pull graph algorithm, data layout, safety invariants, and benchmarks.
- [CHANGELOG.md](CHANGELOG.md) — release history.

## Development

The toolchain is pinned in `rokit.toml` (`rokit install`). Run the same release
verification gate CI runs:

```sh
lune run tools/verify.luau
```

Run benchmarks:

```sh
lune run benchmarks/bench.luau
```

Or pinned to performance cores on Windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File benchmarks/pinned.ps1 lune run benchmarks/bench.luau --mode interpreted --rounds 11
```

### Documentation site

Built with Astro Starlight from the Markdown docs in this repository:

```sh
cd tools/site
npm ci
npm run dev      # live preview
npm run build    # sync docs, build, check links
```

## Licence

MIT. See [LICENSE](LICENSE).

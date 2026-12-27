--!strict
-- Glitch-free diamonds, deep chains, dynamic branching, batching, flush,
-- cycle detection, runaway effect guard, and computed error recovery.

local Loader = require("../Harness/Loader")
local Gate = require("../Harness/Gate")
local finished = Gate.watchdog()

local function load(warnings: { string }?): any
	return Loader.new({
		warn = function(...: any)
			if warnings == nil then
				return
			end
			local parts = {}
			for i = 1, select("#", ...) do
				parts[i] = tostring(select(i, ...))
			end
			table.insert(warnings, table.concat(parts, " "))
		end,
	}):require("src/init.luau")
end

-- 1. Classic diamond: A -> B, C -> D -> E (glitch-free, computes D once).
do
	local Fluere = load()
	local a = Fluere.source(1)
	local bRuns, cRuns, dRuns, eRuns = 0, 0, 0, 0
	local observed = {}

	local b = Fluere.computed(function()
		bRuns += 1
		return a:Get() * 2
	end)
	local c = Fluere.computed(function()
		cRuns += 1
		return a:Get() * 3
	end)
	local d = Fluere.computed(function()
		dRuns += 1
		local bv = b:Get()
		local cv = c:Get()
		-- Glitch invariant: bv/2 must always equal cv/3!
		assert(bv * 3 == cv * 2, `GLITCH detected: b={bv}, c={cv}`)
		return bv + cv
	end)
	local eff = Fluere.effect(function()
		eRuns += 1
		table.insert(observed, d:Get())
	end)

	assert(bRuns == 1 and cRuns == 1 and dRuns == 1 and eRuns == 1, "initial diamond evals")
	Gate.expectLog(observed, "5", "initial diamond value")

	a:Set(2)
	assert(bRuns == 2 and cRuns == 2 and dRuns == 2 and eRuns == 2, "diamond evaluates each node exactly once")
	Gate.expectLog(observed, "10", "updated diamond value")

	a:Set(10)
	assert(bRuns == 3 and cRuns == 3 and dRuns == 3 and eRuns == 3, "second update single eval")
	Gate.expectLog(observed, "50", "second diamond value")
	eff:Destroy()
end

-- 2. Triangle (A -> B -> C and A -> C) and multi-layer diamond.
do
	local Fluere = load()
	local a = Fluere.source(1)
	local cRuns = 0

	local b = Fluere.computed(function()
		return a:Get() + 10
	end)
	local c = Fluere.computed(function()
		cRuns += 1
		local av = a:Get()
		local bv = b:Get()
		assert(bv == av + 10, `triangle glitch: a={av}, b={bv}`)
		return av + bv
	end)

	local seen = {}
	local eff = Fluere.effect(function()
		table.insert(seen, c:Get())
	end)
	assert(cRuns == 1, "initial triangle")
	a:Set(5)
	assert(cRuns == 2, "triangle computed once")
	Gate.expectLog(seen, "12 20", "triangle values")
	eff:Destroy()

	-- Multi-layer stacked diamond (4 layers).
	local root = Fluere.source(1)
	local layer = root
	local leafRuns = 0
	for _ = 1, 4 do
		local prev = layer
		local left = Fluere.computed(function()
			return prev:Get() + 1
		end)
		local right = Fluere.computed(function()
			return prev:Get() + 1
		end)
		layer = Fluere.computed(function()
			local l = left:Get()
			local r = right:Get()
			assert(l == r, `stacked diamond glitch: {l} ~= {r}`)
			return l + r
		end)
	end
	local top = Fluere.computed(function()
		leafRuns += 1
		return layer:Get()
	end)
	assert(top:Get() == 46 and leafRuns == 1, "initial 4-layer diamond")
	root:Set(2)
	assert(top:Get() == 62 and leafRuns == 2, "4-layer diamond recomputed once")
end

-- 3. Deep chains: updates are iterative at any depth; first reads nest and are capped.
do
	local Fluere = load()
	local function chain(head: any, length: number, readEach: boolean): any
		local node = head
		for _ = 1, length do
			local prev = node
			node = Fluere.computed(function()
				return prev:Get() + 1
			end)
			if readEach then
				node:Get()
			end
		end
		return node
	end

	local head = Fluere.source(0)
	local tail = chain(head, 5000, true)
	local seen = 0
	local eff = Fluere.effect(function()
		seen = tail:Get()
	end)
	assert(seen == 5000, "5,000-deep chain initial value")
	head:Set(42)
	assert(seen == 5042, `5,000-deep chain updated value, got {seen}`)
	eff:Destroy()

	assert(chain(head, 140, false):Get() == 182, "140 unread computeds evaluate in one read")
	local ok, err = pcall(function()
		return chain(head, 1000, false):Get()
	end)
	assert(not ok and string.find(tostring(err), "nested in one read", 1, true), `clear nesting error, got {err}`)
	assert(tail:Get() == 5042, "graph still works after the nesting error")
end

-- 4. Dynamic dependency re-binding (conditional branching, reordering, duplicate reads).
do
	local Fluere = load()
	local flag = Fluere.source(true)
	local a = Fluere.source(1)
	local b = Fluere.source(100)
	local evals = 0

	local picked = Fluere.computed(function()
		evals += 1
		if flag:Get() then
			return a:Get()
		else
			return b:Get()
		end
	end)

	local effRuns = 0
	local effVal = 0
	local eff = Fluere.effect(function()
		effRuns += 1
		effVal = picked:Get()
	end)
	assert(evals == 1 and effRuns == 1 and effVal == 1, "initial branch A")

	-- b is inactive; changing b must NOT trigger recomputation.
	b:Set(200)
	assert(evals == 1 and effRuns == 1, "inactive branch B ignored")

	-- Switch branch to B.
	flag:Set(false)
	assert(evals == 2 and effRuns == 2 and effVal == 200, "switched to branch B")

	-- Now a is inactive; changing a must NOT trigger recomputation!
	a:Set(999)
	assert(evals == 2 and effRuns == 2, "unlinked branch A ignored")

	-- Changing b now triggers recomputation.
	b:Set(250)
	assert(evals == 3 and effRuns == 3 and effVal == 250, "active branch B triggers")
	eff:Destroy()

	-- Duplicate reads & order swapping.
	local swap = Fluere.source(false)
	local x = Fluere.source(2)
	local y = Fluere.source(3)
	local dupRuns = 0
	local dupEff = Fluere.effect(function()
		dupRuns += 1
		if swap:Get() then
			local _ = y:Get() + x:Get() + y:Get()
		else
			local _ = x:Get() + x:Get() + y:Get()
		end
	end)
	assert(dupRuns == 1, "initial dup run")
	x:Set(4)
	assert(dupRuns == 2, "x triggers once despite duplicate reads")
	swap:Set(true)
	assert(dupRuns == 3, "reordered reads work")
	x:Set(5)
	y:Set(6)
	assert(dupRuns == 5, "both x and y remain subscribed after reorder")
	dupEff:Destroy()
end

-- 5. Large fan-in (>20 deps) and large fan-out (>32 subscribers -> adaptive _subIndex).
do
	local Fluere = load()
	local sources = {}
	for i = 1, 40 do
		sources[i] = Fluere.source(i)
	end
	local sum = Fluere.computed(function()
		local total = 0
		for i = 1, 40 do
			total += sources[i]:Get()
		end
		-- Read a duplicate past index 16 to exercise activeSeen map.
		total += sources[1]:Get()
		return total
	end)
	assert(sum:Get() == 821, `40-source fan-in expected 821, got {sum:Get()}`)
	sources[25]:Set(125)
	assert(sum:Get() == 921, "fan-in updated cleanly")

	-- High fan-out (64 effects on one source) and partial/full teardown.
	local hub = Fluere.source(0)
	local hits = 0
	local effects = {}
	for i = 1, 64 do
		effects[i] = Fluere.effect(function()
			local _ = hub:Get()
			hits += 1
		end)
	end
	assert(hits == 64, "64 effects ran initially")
	hub:Set(1)
	assert(hits == 128, "all 64 effects ran on update")

	for i = 1, 32 do
		effects[i]:Destroy()
	end
	hub:Set(2)
	assert(hits == 160, "only surviving 32 effects ran")

	for i = 33, 64 do
		effects[i]:Destroy()
	end
	hub:Set(3)
	assert(hits == 160, "0 effects ran after full teardown")
end

-- 6. Batching: nested batches, return values, and flush on throw.
do
	local Fluere = load()
	local a = Fluere.source(1)
	local b = Fluere.source(2)
	local log = {}

	local eff = Fluere.effect(function()
		table.insert(log, `{a:Get()},{b:Get()}`)
	end)
	Gate.expectLog(log, "1,2", "initial before batch")

	local r1, r2 = Fluere.batch(function()
		a:Set(10)
		Fluere.batch(function()
			b:Set(20)
			assert(#log == 0, "no flush inside nested batch")
		end)
		assert(#log == 0, "still no flush until outermost batch exits")
		a:Set(11)
		return "ok", 42
	end)
	assert(r1 == "ok" and r2 == 42, "batch preserves multiple return values")
	Gate.expectLog(log, "11,20", "single flush after outermost batch")

	-- Batch flushes and restores batch depth even if fn throws!
	local ok, err = pcall(Fluere.batch, function()
		a:Set(100)
		b:Set(200)
		error("batch-boom")
	end)
	assert(not ok and string.find(tostring(err), "batch-boom", 1, true), "batch re-throws error")
	Gate.expectLog(log, "100,200", "batch flushed pending updates despite throw")

	-- Subsequent non-batched Set flushes immediately (batchDepth was restored to 0).
	a:Set(101)
	Gate.expectLog(log, "101,200", "batchDepth restored cleanly after throw")

	-- Explicit Fluere.flush() inside a batch flushes synchronously; re-entrant flush is safe.
	Fluere.batch(function()
		a:Set(200)
		assert(#log == 0, "queued inside batch")
		Fluere.flush()
		Gate.expectLog(log, "200,200", "explicit flush inside batch")
		b:Set(300)
	end)
	Gate.expectLog(log, "200,300", "remaining batch update flushed on exit")

	eff:Destroy()

	-- Re-entrant Fluere.flush() inside an effect does not recurse or drop updates.
	local s1 = Fluere.source(0)
	local s2 = Fluere.source(0)
	local order = {}
	local e1 = Fluere.effect(function()
		local v = s1:Get()
		table.insert(order, `e1:{v}`)
		if v > 0 then
			s2:Set(v * 10)
			Fluere.flush()
		end
	end)
	local e2 = Fluere.effect(function()
		table.insert(order, `e2:{s2:Get()}`)
	end)
	table.clear(order)
	s1:Set(1)
	Gate.expectLog(order, "e1:1 e2:10", "re-entrant flush drains iteratively")
	e1:Destroy()
	e2:Destroy()
end

-- 7. Cycle detection in computed (direct, mutual, Peek, and clean recovery).
do
	local Fluere = load()
	local direct: any
	direct = Fluere.computed(function()
		return direct:Get() + 1
	end)
	local ok1, err1 = pcall(function()
		return direct:Get()
	end)
	assert(not ok1 and string.find(tostring(err1), "cyclic", 1, true), `expected cycle error, got {err1}`)

	-- Peek also detects cycles.
	local ok1p, err1p = pcall(function()
		return direct:Peek()
	end)
	assert(not ok1p and string.find(tostring(err1p), "cyclic", 1, true), `expected Peek cycle error, got {err1p}`)

	-- Mutual cycle (x -> y -> x).
	local x: any, y: any
	x = Fluere.computed(function()
		return y:Get() + 1
	end)
	y = Fluere.computed(function()
		return x:Get() + 1
	end)
	local ok2, err2 = pcall(function()
		return x:Get()
	end)
	assert(not ok2 and string.find(tostring(err2), "cyclic", 1, true), `expected mutual cycle error, got {err2}`)

	-- Dynamic cycle that can be broken: graph is NOT corrupted after cycle error!
	local breakCycle = Fluere.source(false)
	local dynA: any, dynB: any
	dynA = Fluere.computed(function()
		if breakCycle:Get() then
			return 42
		end
		return dynB:Get() + 1
	end)
	dynB = Fluere.computed(function()
		return dynA:Get() + 1
	end)
	local ok3 = pcall(function()
		return dynA:Get()
	end)
	assert(not ok3, "dynamic cycle errors while active")
	breakCycle:Set(true)
	assert(dynA:Get() == 42 and dynB:Get() == 43, "graph recovers cleanly once cycle is broken")
end

-- 8. Runaway effect loop guard + legitimate converging loop + wide fan-out.
do
	local Fluere = load()

	-- Self-triggering infinite loop.
	local spin = Fluere.source(0)
	local spinEff: any
	local ok, err = pcall(function()
		spinEff = Fluere.effect(function()
			spin:Set(spin:Get() + 1)
		end)
	end)
	assert(not ok and string.find(tostring(err), "runaway", 1, true), `expected runaway error, got {err}`)
	-- Graph must still be healthy after runaway guard triggers.
	spin:Destroy()

	-- Effects dropped by the guard wake on the next change instead of dying.
	local limit = Fluere.source(true)
	local ticks = Fluere.source(0)
	local runs = 0
	local looper = Fluere.effect(function()
		runs += 1
		local n = ticks:Get()
		if limit:Get() then
			return
		end
		ticks:Set(n + 1)
	end)
	assert(not pcall(limit.Set, limit, false), "loop trips the guard")
	runs = 0
	limit:Set(true)
	assert(runs == 1, `dropped effect runs again, got {runs}`)
	ticks:Set(-1)
	assert(runs == 2, "and stays subscribed")
	looper:Destroy()
	if spinEff then
		spinEff:Destroy()
	end

	-- Legitimate converging multi-pass loop (5 passes) succeeds.
	local step = Fluere.source(0)
	local stepEff = Fluere.effect(function()
		local v = step:Get()
		if v < 5 then
			step:Set(v + 1)
		end
	end)
	assert(step:Get() == 5, `converging loop expected 5, got {step:Get()}`)
	stepEff:Destroy()

	-- Wide fan-out (200 independent effects in 1 pass) does NOT trip runaway guard.
	local wide = Fluere.source(0)
	local wideCount = 0
	local wideEffs = {}
	for i = 1, 200 do
		wideEffs[i] = Fluere.effect(function()
			local _ = wide:Get()
			wideCount += 1
		end)
	end
	wide:Set(1)
	assert(wideCount == 400, "200 independent effects all ran in single flush pass")
	for i = 1, 200 do
		wideEffs[i]:Destroy()
	end
end

-- 9. Computed error recovery (including recovery to same pre-error value).
do
	local warnings = {}
	local Fluere = load(warnings)
	local n = Fluere.source(5)
	local safeDouble = Fluere.computed(function()
		local v = n:Get()
		if v < 0 then
			error("negative input")
		end
		return v * 2
	end)
	local log = {}
	local eff = Fluere.effect(function()
		table.insert(log, safeDouble:Get())
	end)
	Gate.expectLog(log, "10", "initial valid value")

	n:Set(-1)
	assert(#warnings == 1 and string.find(warnings[1], "negative input", 1, true), "effect isolated computed error")
	-- Direct read also still throws while input is negative.
	assert(not pcall(function() return safeDouble:Get() end), "dirty error computed re-throws on Get")

	-- Recovering back to 5 (same pre-error value 10!) MUST re-run effect because effect saw an error last time!
	n:Set(5)
	Gate.expectLog(log, "10", "effect re-ran on recovery from error")
	eff:Destroy()

	-- An error is cached: readers see it again without re-running fn.
	local evals = 0
	local flaky = Fluere.computed(function()
		evals += 1
		if n:Get() < 0 then
			error({ code = 7 })
		end
		return "fine"
	end)
	-- A reader may catch an upstream error, both on first read and on update.
	local fallback = Fluere.computed(function()
		local ok, res = pcall(flaky.Get, flaky)
		return if ok then res else `code {res.code}`
	end)
	assert(fallback:Get() == "fine", "healthy upstream")
	n:Set(-1)
	assert(fallback:Get() == "code 7", "caught upstream error, table intact")
	local before = evals
	local ok = pcall(flaky.Get, flaky)
	assert(not ok and evals == before, "cached error does not re-run fn")
	n:Set(1)
	assert(fallback:Get() == "fine", "fallback recovers")

	-- A throwing equality function is an ordinary error, not a stuck cycle.
	local picky = Fluere.computed(function()
		return n:Get()
	end, function(_, new)
		if new == 13 then
			error("unlucky")
		end
		return false
	end)
	assert(picky:Get() == 1, "first value skips equals")
	n:Set(13)
	local eqOk, eqErr = pcall(picky.Get, picky)
	assert(not eqOk and string.find(tostring(eqErr), "unlucky", 1, true), "equals error reaches the reader")
	n:Set(14)
	assert(picky:Get() == 14, "recovers after equals threw")

	-- An equality function's own reads do not subscribe the reader.
	local tolerance = Fluere.source(0)
	local close = Fluere.computed(function()
		return n:Get()
	end, function(a, b)
		return math.abs(a - b) <= tolerance:Get()
	end)
	local closeRuns = 0
	local closeEff = Fluere.effect(function()
		closeRuns += 1
		close:Get()
	end)
	n:Set(15)
	tolerance:Set(5)
	assert(closeRuns == 2, `reads inside equals are untracked, got {closeRuns} runs`)
	closeEff:Destroy()
end

finished()
print("diamond and batch spec passed")

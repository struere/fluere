--!strict
-- Error isolation, scopes, Purgare/Nuntiare compatibility, lifecycle edge cases,
-- and weak-table GC verification after Destroy() and branch switches.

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

-- 1. Error isolation in effects and cleanups (sibling effects & cleanups still run).
do
	local warnings = {}
	local Fluere = load(warnings)
	local src = Fluere.source(0)
	local log = {}

	local e1 = Fluere.effect(function()
		local v = src:Get()
		table.insert(log, `e1:{v}`)
		if v == 1 then
			error("e1-boom")
		end
	end)
	local e2 = Fluere.effect(function()
		local v = src:Get()
		table.insert(log, `e2:{v}`)
	end)
	Gate.expectLog(log, "e1:0 e2:0", "initial siblings")

	src:Set(1)
	Gate.expectLog(log, "e1:1 e2:1", "sibling e2 ran despite e1 throwing")
	assert(#warnings == 1 and string.find(warnings[1], "e1-boom", 1, true), "warned with error message")

	-- e1 recovers on next update.
	src:Set(2)
	Gate.expectLog(log, "e1:2 e2:2", "e1 recovered cleanly")
	e1:Destroy()
	e2:Destroy()

	-- Throwing cleanup does not prevent remaining cleanups or re-execution.
	table.clear(warnings)
	local cSrc = Fluere.source(1)
	local cLog = {}
	local cEff = Fluere.effect(function()
		local v = cSrc:Get()
		table.insert(cLog, `run:{v}`)
		Fluere.onCleanup(function()
			table.insert(cLog, `clean1:{v}`)
		end)
		Fluere.onCleanup(function()
			table.insert(cLog, `clean2-throws:{v}`)
			error("cleanup-boom")
		end)
		return function()
			table.insert(cLog, `ret:{v}`)
		end
	end)
	table.clear(cLog)
	cSrc:Set(2)
	Gate.expectLog(cLog, "ret:1 clean2-throws:1 clean1:1 run:2", "remaining cleanups and effect body still ran")
	assert(#warnings == 1 and string.find(warnings[1], "cleanup-boom", 1, true), "cleanup error warned")
	cEff:Destroy()
end

-- 2. Effect self-destruction, sibling destruction during flush, and nested effects.
do
	local Fluere = load()
	local src = Fluere.source(0)
	local cleaned = 0
	local runs = 0

	local selfEff: any
	selfEff = Fluere.effect(function()
		runs += 1
		local v = src:Get()
		if v == 1 then
			selfEff:Destroy()
			return function()
				cleaned += 1
			end
		end
		return nil
	end)
	assert(runs == 1 and not selfEff:IsDestroyed(), "initial run")
	src:Set(1)
	assert(runs == 2 and selfEff:IsDestroyed(), "destroyed itself mid-run")
	assert(cleaned == 1, "returned cleanup ran immediately on self-destroy")
	src:Set(2)
	assert(runs == 2, "destroyed effect does not run again")

	-- Sibling destroys another queued sibling before it executes.
	local sig = Fluere.source(0)
	local s2Runs = 0
	local s2: any
	local s1 = Fluere.effect(function()
		if sig:Get() == 1 and s2 then
			s2:Destroy()
		end
	end)
	s2 = Fluere.effect(function()
		local _ = sig:Get()
		s2Runs += 1
	end)
	assert(s2Runs == 1, "s2 ran initially")
	sig:Set(1)
	assert(s2Runs == 1, "s2 skipped because s1 destroyed it earlier in same flush")
	s1:Destroy()

	-- Nested effect created inside an outer effect is auto-disposed on outer re-run & Destroy.
	local outer = Fluere.source(1)
	local inner = Fluere.source(10)
	local innerLog = {}
	local outerEff = Fluere.effect(function()
		local ov = outer:Get()
		Fluere.effect(function()
			table.insert(innerLog, `{ov}:{inner:Get()}`)
		end)
	end)
	Gate.expectLog(innerLog, "1:10", "initial nested effect")
	inner:Set(20)
	Gate.expectLog(innerLog, "1:20", "inner effect active")
	outer:Set(2)
	Gate.expectLog(innerLog, "2:20", "outer re-run replaced inner effect")
	inner:Set(30)
	Gate.expectLog(innerLog, "2:30", "only new inner effect ran (old one was disposed)")
	outerEff:Destroy()
	inner:Set(40)
	assert(#innerLog == 0, "destroying outer effect disposed inner effect")
end

-- 3. Scope: LIFO order, Add (fn/Destroy/Disconnect), Effect, nested scopes, throw cleanup, post-Destroy.
do
	local warnings = {}
	local Fluere = load(warnings)
	local src = Fluere.source(1)
	local log = {}

	local scope, val1, val2 = Fluere.scope(function(s)
		s:Add(function()
			table.insert(log, "fn1")
		end)
		s:Add({
			Destroy = function()
				table.insert(log, "destroyable")
			end,
		})
		s:Add({
			Disconnect = function()
				table.insert(log, "disconnectable")
			end,
		})
		Fluere.onCleanup(function()
			table.insert(log, "onCleanup")
		end)
		-- Auto-owned effect via Fluere.effect inside scope(fn).
		Fluere.effect(function()
			local v = src:Get()
			return function()
				table.insert(log, `autoEff:{v}`)
			end
		end)
		-- Explicit scope:Effect.
		s:Effect(function()
			local v = src:Get()
			return function()
				table.insert(log, `explicitEff:{v}`)
			end
		end)
		-- Nested child scope.
		local child = Fluere.scope(function(cs)
			cs:Add(function()
				table.insert(log, "child")
			end)
		end)
		assert(not child:IsDestroyed(), "child scope alive")
		return "hello", 99
	end)

	assert(val1 == "hello" and val2 == 99, "scope returns callback values")
	assert(not scope:IsDestroyed(), "scope starts alive")

	-- Effect added after Fluere.scope returned via scope:Effect().
	scope:Effect(function()
		local v = src:Get()
		return function()
			table.insert(log, `lateEff:{v}`)
		end
	end)

	src:Set(2)
	Gate.expectLog(log, "autoEff:1 explicitEff:1 lateEff:1", "effects ran inside scope")

	scope:Destroy()
	assert(scope:IsDestroyed(), "scope marked destroyed")
	Gate.expectLog(
		log,
		"lateEff:2 child explicitEff:2 autoEff:2 onCleanup disconnectable destroyable fn1",
		"strict LIFO scope teardown"
	)

	-- Engine objects throw on members they lack, as RBXScriptConnection does for Destroy.
	local disconnected = 0
	local connection = newproxy(true)
	getmetatable(connection :: any).__index = function(_, name)
		if name == "Disconnect" then
			return function(self)
				assert(self == connection, "called as a method")
				disconnected += 1
			end
		end
		error(`{name} is not a valid member of RBXScriptConnection`)
	end
	local warned = #warnings
	local engineScope = Fluere.scope(function(s)
		s:Add(connection)
	end)
	engineScope:Destroy()
	assert(disconnected == 1 and #warnings == warned, "engine connection disconnected without a warning")

	-- Idempotent Destroy.
	scope:Destroy()
	assert(#log == 0, "second Destroy is no-op")

	-- Leak-proof post-Destroy semantics: Add runs immediately, Effect returns destroyed handle without running fn.
	local postRan = false
	scope:Add(function()
		postRan = true
	end)
	assert(postRan, "Add on destroyed scope cleans up immediately")

	local effBodyRan = false
	local deadEff = scope:Effect(function()
		effBodyRan = true
	end)
	assert(not effBodyRan and deadEff:IsDestroyed(), "Effect on destroyed scope does not run")

	-- Invalid Add raises.
	local s2 = Fluere.scope(function() return nil end)
	assert(not pcall(s2.Add, s2, 123), "Scope:Add rejects number")
	assert(not pcall(s2.Add, s2, {}), "Scope:Add rejects non-cleanable table")
	s2:Destroy()

	-- Throwing inside Fluere.scope(fn) destroys partially created resources before re-throwing.
	local partialCleaned = false
	local ok, err = pcall(Fluere.scope, function(s)
		s:Add(function()
			partialCleaned = true
		end)
		Fluere.effect(function()
			local _ = src:Get()
		end)
		error("scope-init-boom")
	end)
	assert(not ok and string.find(tostring(err), "scope-init-boom", 1, true), "scope re-throws")
	assert(partialCleaned, "partial scope resources cleaned when init throws")
end

-- 4. Source:Destroy() and Computed:Destroy() post-destroy behavior.
do
	local Fluere = load()
	local s = Fluere.source(10)
	local c = Fluere.computed(function()
		return s:Get() * 2
	end)
	assert(c:Get() == 20, "computed alive")

	c:Destroy()
	c:Destroy() -- idempotent
	s:Set(50)
	assert(c:Get() == 20 and c:Peek() == 20, "destroyed computed returns last value without recomputing")

	s:Destroy()
	s:Destroy() -- idempotent
	s:Set(99)
	assert(s:Update(function(v) return v + 1 end) == 50, "destroyed source ignores Update")
	assert(s:Get() == 50 and s:Peek() == 50, "destroyed source returns last value")
end

-- Runs `fn` on its own thread: a finished call can leave stale references in the
-- caller's stack frame, which would keep an unreachable node alive.
local function isolated(fn: () -> ())
	coroutine.wrap(fn)()
end

-- 4b. Ownership: scopes and effects destroy the computeds and scopes made inside them.
do
	local Fluere = load()
	local shared = Fluere.source(1)
	local evals = 0
	local doubled: any
	local scope = Fluere.scope(function()
		doubled = Fluere.computed(function()
			evals += 1
			return shared:Get() * 2
		end)
	end)
	assert(doubled:Get() == 2 and evals == 1, "owned computed works")
	scope:Destroy()
	shared:Set(5)
	assert(doubled:Get() == 2 and evals == 1, "scope destroyed its computed, which keeps its last value")

	local cleaned = 0
	local eff = Fluere.effect(function()
		shared:Get()
		Fluere.scope(function(s)
			s:Add(function()
				cleaned += 1
			end)
		end)
	end)
	shared:Set(6)
	assert(cleaned == 1, "effect re-run destroyed its previous scope")
	eff:Destroy()
	assert(cleaned == 2, "effect Destroy destroyed its scope")

	-- Reads made by a cleanup do not subscribe the effect that triggered it.
	local other = Fluere.source(0)
	local trigger = Fluere.source(0)
	local runs = 0
	local victim = Fluere.effect(function()
		return function()
			other:Get()
		end
	end)
	local killer = Fluere.effect(function()
		runs += 1
		trigger:Get()
		victim:Destroy()
	end)
	other:Set(1)
	assert(runs == 1, "cleanup read was untracked")
	killer:Destroy()

	-- An effect may destroy itself from inside a computed it is reading.
	local doomed: any
	local bomb = Fluere.computed(function()
		if doomed then
			doomed:Destroy()
		end
		return shared:Get()
	end)
	doomed = Fluere.effect(function()
		bomb:Get()
	end)
	shared:Set(7)
	assert(doomed:IsDestroyed(), "destroyed while its dependency was evaluated")
end

-- 5. Weak-table GC verification after Destroy() and branch switches.
do
	local Fluere = load()
	local liveSource = Fluere.source(1)

	-- 5a. Destroyed Effect is GC'd while upstream Source stays alive.
	local weakEff = setmetatable({}, { __mode = "v" })
	isolated(function()
		local payload = { tag = "effect-payload" }
		local eff = Fluere.effect(function()
			local _ = liveSource:Get()
			local _p = payload
		end)
		weakEff[1] = eff
		weakEff[2] = payload
		eff:Destroy()
	end)
	assert(Gate.collected(weakEff), "destroyed effect and closure upvalues must be GC-collected")

	-- 5b. Destroyed Computed is GC'd while upstream Source stays alive.
	local weakComp = setmetatable({}, { __mode = "v" })
	isolated(function()
		local payload = { tag = "computed-payload" }
		local comp = Fluere.computed(function()
			local _p = payload
			return liveSource:Get() * 2
		end)
		assert(comp:Get() == 2, "evaluate before destroy")
		weakComp[1] = comp
		weakComp[2] = payload
		comp:Destroy()
	end)
	assert(Gate.collected(weakComp), "destroyed computed and closure upvalues must be GC-collected")

	-- 5c. Destroyed Scope releases effects & cleanups while upstream Source stays alive.
	local weakScope = setmetatable({}, { __mode = "v" })
	isolated(function()
		local payload = { tag = "scope-payload" }
		local sc = Fluere.scope(function(s)
			s:Effect(function()
				local _ = liveSource:Get()
				local _p = payload
			end)
			s:Add(function()
				local _p = payload
			end)
			return nil
		end)
		weakScope[1] = sc
		weakScope[2] = payload
		sc:Destroy()
	end)
	assert(Gate.collected(weakScope), "destroyed scope and owned effects must be GC-collected")

	-- 5d. Early-destroyed Effects in a long-lived Scope are GC'd (compaction & unlinking).
	local longScope = Fluere.scope(function() return nil end)
	local weakTemp = setmetatable({}, { __mode = "v" })
	isolated(function()
		for i = 1, 40 do
			local tempPayload = { id = i }
			local tempEff = longScope:Effect(function()
				local _ = liveSource:Get()
				local _p = tempPayload
			end)
			weakTemp[i] = tempEff
			weakTemp[i + 40] = tempPayload
			tempEff:Destroy()
		end
	end)
	assert(Gate.collected(weakTemp), "early-destroyed effects inside long-lived scope must be GC-collected")
	longScope:Destroy()

	-- 5e. Destroyed Source unlinks from live Computed so Source is GC'd (once user closure drops ref).
	local weakSrc = setmetatable({}, { __mode = "v" })
	local survivor: any
	isolated(function()
		local holder: any = Fluere.source(7)
		survivor = Fluere.computed(function()
			return if holder then holder:Get() + 1 else 0
		end)
		assert(survivor:Get() == 8, "initial survivor")
		weakSrc[1] = holder
		holder:Destroy()
		holder = nil
	end)
	assert(Gate.collected(weakSrc), "destroyed source must not be retained by downstream computed")
	survivor:Destroy()

	-- 5f. Dynamic branch switch unlinks abandoned Source without calling Destroy() on it.
	local branchFlag = Fluere.source(true)
	local weakBranch = setmetatable({}, { __mode = "v" })
	local branchEff: any
	isolated(function()
		local holder: any = Fluere.source(10)
		weakBranch[1] = holder
		branchEff = Fluere.effect(function()
			if branchFlag:Get() and holder then
				local _ = holder:Get()
			end
		end)
		-- Switch branch away from holder and drop local reference (no holder:Destroy() needed).
		holder = nil
		branchFlag:Set(false)
	end)
	assert(Gate.collected(weakBranch), "unlinked branch source must be GC-collected without Destroy()")
	branchEff:Destroy()
	liveSource:Destroy()
end

-- Rewire the same live graph repeatedly. Writes to retired branches must
-- neither recompute the selector nor schedule a second effect.
do
	local F = load()
	local index = F.source(1)
	local branches = {}
	for i = 1, 128 do branches[i] = F.source(i) end
	local reads, runs, cleanups, observed = 0, 0, 0, 0
	local selected = F.computed(function()
		reads += 1
		return branches[index:Get()]:Get()
	end)
	local effect = F.effect(function()
		observed = selected:Get()
		runs += 1
		return function() cleanups += 1 end
	end)
	for i = 1, 4096 do
		local old = index:Get()
		local nextIndex = old % #branches + 1
		index:Set(nextIndex)
		branches[old]:Set(-i)
		assert(observed == branches[nextIndex]:Get() and reads == i + 1 and runs == reads)
		assert(cleanups == i)
	end
	effect:Destroy()
	selected:Destroy()
	index:Set(2)
	for _, branch in branches do
		branch:Set(0)
		branch:Destroy()
	end
	assert(runs == 4097 and cleanups == runs and reads == runs)
	index:Destroy()
end

-- A cleanup runs outside the effect that triggered it: what it creates is not theirs.
do
	local warnings = {}
	local F = load(warnings)
	local source = F.source(0)
	local runs, inner = 0, nil :: any
	local other = F.scope(function(scope)
		scope:Add(function()
			inner = F.effect(function()
				source:Get()
				runs += 1
			end)
		end)
		scope:Add(function() F.onCleanup(function() end) end)
		return scope
	end)
	local outer = F.effect(function() other:Destroy() end)
	assert(#warnings == 1 and string.find(warnings[1], "must be called inside an effect or scope", 1, true))
	outer:Destroy()
	source:Set(1)
	assert(runs == 2, "the effect outlives the one that ran the cleanup")
	inner:Destroy()
end

-- An equality function that reads another source does not subscribe the writer.
do
	local F = load()
	local tolerance, target = F.source(0), nil :: any
	target = F.source(0, function(a, b) return math.abs(a - b) <= tolerance:Get() end)
	local _, setSignal = F.signal(0, function(a, b) return math.abs(a - b) <= tolerance:Get() end)
	local runs = 0
	local effect = F.effect(function()
		runs += 1
		target:Set(runs)
		target:Update(function(value) return value + 1 end)
		setSignal(runs)
	end)
	tolerance:Set(1)
	assert(runs == 1, "equality reads must not be tracked")
	effect:Destroy()

	-- Its errors reach the writer, and tracking resumes after them.
	local broken = F.source(0, function() error("no order", 0) end)
	local seen = 0
	local watcher = F.effect(function()
		local ok, err = pcall(broken.Set, broken, 1)
		assert(not ok and err == "no order")
		tolerance:Get()
		seen += 1
	end)
	tolerance:Set(2)
	assert(seen == 2, "reads after a failed write are tracked")
	watcher:Destroy()
end

finished()
print("lifecycle and gc spec passed")

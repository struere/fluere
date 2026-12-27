--!strict
-- Core primitives: Source, signal, Computed, Effect, onCleanup, untrack, peek.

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

-- 1. Module metadata and Source basics (including nil, false, 0, NaN).
do
	local Fluere = load()
	assert(type(Fluere.VERSION) == "string" and #Fluere.VERSION > 0, "VERSION is non-empty string")

	local count = Fluere.source(10)
	assert(count:Get() == 10, "initial Get")
	assert(count:Peek() == 10, "initial Peek")

	count:Set(25)
	assert(count:Get() == 25, "Set updates value")

	local nextVal = count:Update(function(prev: number)
		return prev + 5
	end)
	assert(nextVal == 30 and count:Get() == 30, "Update transforms and returns value")

	-- Nil and false values are first-class.
	local opt = Fluere.source(nil)
	assert(opt:Get() == nil, "nil initial value")
	opt:Set(false)
	assert(opt:Get() == false, "false value")
	opt:Set(nil)
	assert(opt:Get() == nil, "reset to nil")

	-- Default NaN equality prevents spurious re-triggers.
	local num = Fluere.source(0 / 0)
	local runs = 0
	local eff = Fluere.effect(function()
		local _ = num:Get()
		runs += 1
	end)
	assert(runs == 1, "initial effect run")
	num:Set(0 / 0)
	assert(runs == 1, "NaN == NaN suppresses redundant notification")
	num:Set(1)
	assert(runs == 2, "NaN -> 1 triggers notification")
	eff:Destroy()

	-- Custom equality function.
	local pos = Fluere.source({ x = 1, y = 2 }, function(a, b)
		return a.x == b.x and a.y == b.y
	end)
	local posRuns = 0
	local posEff = Fluere.effect(function()
		local _ = pos:Get()
		posRuns += 1
	end)
	assert(posRuns == 1, "initial pos run")
	pos:Set({ x = 1, y = 2 })
	assert(posRuns == 1, "custom equals suppresses equal table")
	pos:Set({ x = 2, y = 2 })
	assert(posRuns == 2, "custom equals fires on change")
	posEff:Destroy()

	-- Invalid arguments raise immediately.
	assert(not pcall(Fluere.source, 1, "not-a-fn"), "source rejects non-function equals")
	assert(not pcall(count.Update, count, "not-a-fn"), "Update rejects non-function")
end

-- 2. Signal read/write pair.
do
	local Fluere = load()
	local getCount, setCount = Fluere.signal(0)
	assert(getCount() == 0, "signal initial read")

	local observed = {}
	local eff = Fluere.effect(function()
		table.insert(observed, getCount())
	end)
	setCount(1)
	setCount(1) -- equal: no-op
	setCount(2)
	Gate.expectLog(observed, "0 1 2", "signal drives effect")
	eff:Destroy()

	-- Signal with custom equality.
	local getWord, setWord = Fluere.signal("Hello", function(a: string, b: string)
		return string.lower(a) == string.lower(b)
	end)
	local wordRuns = 0
	local wordEff = Fluere.effect(function()
		local _ = getWord()
		wordRuns += 1
	end)
	setWord("HELLO")
	assert(wordRuns == 1, "signal custom equality suppresses case-only change")
	setWord("World")
	assert(wordRuns == 2 and getWord() == "World", "signal updates when unequal")
	wordEff:Destroy()
end

-- 3. Computed: laziness, caching, chaining, early cutoff, and nil values.
do
	local Fluere = load()
	local a = Fluere.source(2)
	local b = Fluere.source(3)
	local evals = 0

	local sum = Fluere.computed(function()
		evals += 1
		return a:Get() + b:Get()
	end)
	assert(evals == 0, "computed is lazy before first read")

	assert(sum:Get() == 5 and evals == 1, "first Get evaluates once")
	assert(sum:Get() == 5 and evals == 1, "clean Get uses cache")
	assert(sum:Peek() == 5 and evals == 1, "clean Peek uses cache")

	a:Set(10)
	assert(evals == 1, "dirty computed stays lazy until read")
	a:Set(20)
	assert(evals == 1, "multiple writes without read still do zero work")
	assert(sum:Get() == 23 and evals == 2, "Get computes latest value once")

	-- Early cutoff: downstream computed and effect do not re-run when intermediate value is equal.
	local n = Fluere.source(2)
	local parityEvals = 0
	local labelEvals = 0
	local effectRuns = 0

	local isEven = Fluere.computed(function()
		parityEvals += 1
		return n:Get() % 2 == 0
	end)
	local label = Fluere.computed(function()
		labelEvals += 1
		return if isEven:Get() then "even" else "odd"
	end)
	local eff = Fluere.effect(function()
		effectRuns += 1
		local _ = label:Get()
	end)
	assert(parityEvals == 1 and labelEvals == 1 and effectRuns == 1, "initial chain")

	n:Set(4)
	assert(parityEvals == 2, "isEven recomputed")
	assert(labelEvals == 1, "label cut off early")
	assert(effectRuns == 1, "effect cut off early")

	n:Set(5)
	assert(parityEvals == 3 and labelEvals == 2 and effectRuns == 2, "parity flip propagates")
	assert(label:Get() == "odd", "label updated to odd")
	eff:Destroy()

	-- Computed returning nil.
	local flag = Fluere.source(true)
	local nilEvals = 0
	local maybe = Fluere.computed(function(): string?
		nilEvals += 1
		return if flag:Get() then nil else "present"
	end)
	assert(maybe:Get() == nil and nilEvals == 1, "nil computed caches on first read")
	assert(maybe:Get() == nil and nilEvals == 1, "nil computed stays cached")
	flag:Set(false)
	assert(maybe:Get() == "present" and nilEvals == 2, "nil -> value transition")
	flag:Set(true)
	assert(maybe:Get() == nil and nilEvals == 3, "value -> nil transition")

	-- Custom equality on computed.
	local raw = Fluere.source(1.1)
	local floored = Fluere.computed(function()
		return { v = math.floor(raw:Get()) }
	end, function(x, y)
		return x.v == y.v
	end)
	local downRuns = 0
	local downEff = Fluere.effect(function()
		local _ = floored:Get()
		downRuns += 1
	end)
	raw:Set(1.9)
	assert(downRuns == 1, "computed custom equality prevents downstream effect run")
	raw:Set(2.1)
	assert(downRuns == 2 and floored:Get().v == 2, "computed updates when unequal")
	downEff:Destroy()

	assert(not pcall(Fluere.computed, "bad"), "computed rejects non-function")
	assert(not pcall(Fluere.computed, function() return 1 end, 123), "computed rejects non-function equals")
end

-- 4. Effect cleanup: returned cleanup + Fluere.onCleanup in LIFO order.
do
	local Fluere = load()
	local src = Fluere.source(1)
	local log = {}

	local eff = Fluere.effect(function()
		local v = src:Get()
		table.insert(log, `run:{v}`)
		Fluere.onCleanup(function()
			table.insert(log, `on1:{v}`)
		end)
		Fluere.onCleanup(function()
			table.insert(log, `on2:{v}`)
		end)
		return function()
			table.insert(log, `ret:{v}`)
		end
	end)

	Gate.expectLog(log, "run:1", "initial effect run")

	src:Set(2)
	Gate.expectLog(log, "ret:1 on2:1 on1:1 run:2", "cleanup runs LIFO before re-execution")

	eff:Destroy()
	Gate.expectLog(log, "ret:2 on2:2 on1:2", "cleanup runs LIFO on Destroy")

	-- Calling onCleanup outside effect/scope raises.
	assert(not pcall(Fluere.onCleanup, function() end), "onCleanup outside owner errors")
	assert(not pcall(Fluere.onCleanup, 123), "onCleanup rejects non-function")
	assert(not pcall(Fluere.effect, 123), "effect rejects non-function")
end

-- 5. untrack and peek (including Update untracked behavior & error recovery).
do
	local Fluere = load()
	local a = Fluere.source(1)
	local b = Fluere.source(10)
	local c = Fluere.computed(function()
		return b:Get() * 2
	end)

	local runs = 0
	local last = 0
	local eff = Fluere.effect(function()
		runs += 1
		local va = a:Get()
		local vb = Fluere.untrack(function()
			return b:Get()
		end)
		local vc = Fluere.peek(c)
		last = va + vb + vc
	end)
	assert(runs == 1 and last == 31, `initial untrack/peek sum got {last}`)

	-- Mutating b does not re-run eff because b and c were read untracked/peeked.
	b:Set(20)
	assert(runs == 1, "untracked/peeked source does not subscribe")
	assert(Fluere.peek(c) == 40, "Fluere.peek evaluates dirty computed")
	assert(Fluere.peek(b) == 20, "Fluere.peek reads source")

	-- Mutating a re-runs eff and sees the fresh b and c values.
	a:Set(2)
	assert(runs == 2 and last == 62, `updated sum got {last}`)
	eff:Destroy()

	-- untrack restores tracking even if fn throws, and preserves multi-returns.
	local x, y = Fluere.untrack(function()
		return a:Get(), b:Get()
	end)
	assert(x == 2 and y == 20, "untrack returns multiple values")

	local afterThrowRuns = 0
	local recoverEff = Fluere.effect(function()
		afterThrowRuns += 1
		local ok = pcall(Fluere.untrack, function()
			local _ = b:Get()
			error("boom")
		end)
		assert(not ok, "untrack re-throws")
		-- Tracking MUST still be active after untrack threw!
		local _ = a:Get()
	end)
	b:Set(99)
	assert(afterThrowRuns == 1, "b inside throwing untrack was not tracked")
	a:Set(3)
	assert(afterThrowRuns == 2, "tracking restored after untrack threw")
	recoverEff:Destroy()

	-- Source:Update runs untracked (does not subscribe active effect to itself).
	local trigger = Fluere.source(0)
	local counter = Fluere.source(0)
	local updateEffRuns = 0
	local updateEff = Fluere.effect(function()
		updateEffRuns += 1
		local _ = trigger:Get()
		counter:Update(function(prev)
			return prev + 1
		end)
	end)
	assert(updateEffRuns == 1 and counter:Peek() == 1, "initial Update")
	counter:Set(10)
	assert(updateEffRuns == 1, "Update did not subscribe effect to counter")
	trigger:Set(1)
	assert(updateEffRuns == 2 and counter:Peek() == 11, "trigger re-runs Update")
	updateEff:Destroy()
end

finished()
print("core spec passed")

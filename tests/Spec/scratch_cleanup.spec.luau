--!strict
-- Keep the module alive while abandoned graph objects are collected.

local Loader = require("../Harness/Loader")
local Gate = require("../Harness/Gate")
local finished = Gate.watchdog()
local warnings = 0
local Fluere = Loader.new({
	warn = function()
		warnings += 1
	end,
}):require("src/init.luau")

local function exerciseStacks(weak: { any }, shouldThrow: boolean)
	local source = Fluere.source(0)
	local head = Fluere.computed(function()
		local value = source:Get()
		if shouldThrow and value > 0 then
			error("upstream failure", 0)
		end
		return value
	end)
	local tail = head
	weak[1] = head
	for i = 2, 90 do
		local upstream = tail
		tail = Fluere.computed(function() return upstream:Get() + 1 end)
		weak[i] = tail
		assert(tail:Get() == i - 1)
	end
	source:Set(1)
	local ok, value = pcall(tail.Peek, tail)
	assert(ok ~= shouldThrow and value == (if shouldThrow then "upstream failure" else 90), tostring(value))
end

for _, shouldThrow in { false, true } do
	local weak = setmetatable({}, { __mode = "v" })
	exerciseStacks(weak, shouldThrow)
	assert(Gate.collected(weak), "a propagation or check stack kept an abandoned graph")
end

local function exerciseQueues(weak: { any })
	local first = Fluere.source(0)
	local second = Fluere.source(0)
	local marker = {}
	local observed = 0
	local a = Fluere.effect(function()
		if first:Get() ~= 0 then
			second:Set(1)
			error("effect failure", 0)
		end
	end)
	local b = Fluere.effect(function()
		observed = second:Get()
		return function() return marker end
	end)
	weak[1], weak[2], weak[3] = a, b, marker

	local failure = {}
	local ok, value = pcall(Fluere.batch, function()
		first:Set(1)
		error(failure, 0)
	end)
	assert(not ok and value == failure, "batch must preserve the original error object")
	assert(warnings == 1 and observed == 1, "flush did not drain its second queue after an error")
end

do
	local weak = setmetatable({}, { __mode = "v" })
	exerciseQueues(weak)
	assert(Gate.collected(weak), "one of the flushed queues kept an effect or cleanup")
end

local function exerciseOverflow(weak: { any })
	local enabled = Fluere.source(false)
	local tick = Fluere.source(0)
	local loop = Fluere.effect(function()
		if enabled:Get() then
			tick:Set(tick:Get() + 1)
		end
	end)
	weak[1] = loop
	local ok, err = pcall(enabled.Set, enabled, true)
	assert(not ok and string.find(tostring(err), "exceeded 100 flush passes", 1, true), tostring(err))
	assert(tick:Get() == 100, "each flush pass must run the loop exactly once")
end

do
	local weak = setmetatable({}, { __mode = "v" })
	exerciseOverflow(weak)
	assert(Gate.collected(weak), "the dropped flush queue kept a runaway effect")
end

-- A computed that destroys itself while running still gives its reader that run's
-- result or error, then keeps its last value for good.
do
	local source = Fluere.source(0)
	local node: any
	node = Fluere.computed(function()
		local value = source:Get()
		node:Destroy()
		return value + 1
	end)
	assert(node:Get() == 1, "the first run's value was lost")
	source:Set(5)
	assert(node:Get() == 1 and node:Peek() == 1, "a destroyed computed must not run again")

	node = Fluere.computed(function()
		local value = source:Get()
		if value == 6 then
			node:Destroy()
			error("failed while destroyed", 0)
		end
		return value
	end)
	assert(node:Get() == 5)
	source:Set(6)
	local ok, err = pcall(node.Get, node)
	assert(not ok and err == "failed while destroyed", "the error was swallowed")
	assert(node:Get() == 5 and node:Peek() == 5, "a destroyed computed must keep its last value")
end

-- An effect must notice every dependency even when checking one of them destroys it.
for _, unchanged in { false, true } do
	local source = Fluere.source(1)
	local dying: any
	dying = Fluere.computed(function()
		local value = source:Get()
		if value == 2 then
			dying:Destroy()
		end
		return if unchanged then 0 else value
	end)
	local tenfold = Fluere.computed(function() return source:Get() * 10 end)
	local seen
	local effect = Fluere.effect(function()
		dying:Get()
		seen = tenfold:Get()
	end)
	for value = 2, 4 do
		source:Set(value)
		assert(seen == value * 10, `the effect saw {seen} after Set({value})`)
	end
	effect:Destroy()
end

-- A computed's unchanged NaN must cut off propagation through CHECK effects.
do
	local source = Fluere.source(0)
	local nan = 0 / 0
	local value = Fluere.computed(function()
		return if source:Get() < 35 then nan else 7
	end)
	local runs = 0
	local effect = Fluere.effect(function()
		value:Get()
		runs += 1
	end)
	for i = 1, 34 do
		source:Set(i)
	end
	assert(runs == 1, "unchanged computed NaN invalidated an effect")
	source:Set(35)
	assert(runs == 2 and value:Get() == 7, "leaving NaN must invalidate the effect")
	effect:Destroy()
end

finished()
print("Fluere scratch cleanup passed")

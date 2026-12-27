--!strict
-- Random graphs with dynamic branches, errors and early cutoff, checked against
-- a naive recompute after every batch of writes.

local Loader = require("../Harness/Loader")
local Gate = require("../Harness/Gate")
local finished = Gate.watchdog()

local GRAPHS = 60
local STEPS = 40

for seed = 1, GRAPHS do
	local Fluere = Loader.new({ warn = function() end }):require("src/init.luau")
	math.randomseed(seed)
	local sourceCount = math.random(2, 6)
	local computedCount = math.random(3, 25)
	local nodes: { any } = {}
	local values: { number } = {}
	for i = 1, sourceCount do
		values[i] = math.random(0, 9)
		nodes[i] = Fluere.source(values[i])
	end

	-- Each computed reads `a`, then one of `b` or `c`; some round their result (so
	-- cutoffs happen), some throw, and some catch what they read.
	local plans: { any } = {}
	for i = 1, computedCount do
		local reach = sourceCount + i - 1
		plans[i] = {
			a = math.random(1, reach),
			b = math.random(1, reach),
			c = math.random(1, reach),
			kind = math.random(1, 4),
		}
	end

	local function body(plan: any, read: (number) -> number): number
		local a
		if plan.kind == 4 then
			local ok, res = pcall(read, plan.a)
			a = if ok then res else -1
		else
			a = read(plan.a)
		end
		if plan.kind == 3 and a % 7 == 3 then
			error("bad", 0)
		end
		local other = if a % 2 == 0 then read(plan.b) else read(plan.c)
		return if plan.kind == 2 then (a + other) // 5 else (a + other) % 101
	end

	local evals = table.create(computedCount, 0)
	for i, plan in plans do
		nodes[sourceCount + i] = Fluere.computed(function()
			evals[i] += 1
			return body(plan, function(at)
				return nodes[at]:Get()
			end)
		end)
	end

	local function naive(at: number): number
		if at <= sourceCount then
			return values[at]
		end
		return body(plans[at - sourceCount], naive)
	end

	local function show(ok: boolean, value: any): string
		return `{ok}:{value}`
	end

	-- Effects watch a few nodes and must hold the settled value after each flush.
	local watched: { [number]: string } = {}
	local effects = {}
	for _ = 1, 4 do
		local at = math.random(sourceCount + 1, #nodes)
		table.insert(
			effects,
			Fluere.effect(function()
				watched[at] = show(pcall(nodes[at].Get, nodes[at]))
			end)
		)
	end

	for step = 1, STEPS do
		table.clear(evals)
		for i = 1, computedCount do
			evals[i] = 0
		end
		Fluere.batch(function()
			for _ = 1, math.random(1, 3) do
				local at = math.random(1, sourceCount)
				values[at] = math.random(0, 9)
				nodes[at]:Set(values[at])
			end
		end)
		for at, got in watched do
			local want = show(pcall(naive, at))
			assert(got == want, `seed {seed} step {step} effect on {at}: got {got}, want {want}`)
		end
		if math.random(1, 2) == 1 then
			local at = math.random(sourceCount + 1, #nodes)
			local got, want = show(pcall(nodes[at].Get, nodes[at])), show(pcall(naive, at))
			assert(got == want, `seed {seed} step {step} read of {at}: got {got}, want {want}`)
		end
		for i = 1, computedCount do
			assert(evals[i] <= 1, `seed {seed} step {step}: computed {i} ran {evals[i]} times for one update`)
		end
	end
	for _, eff in effects do
		eff:Destroy()
	end
end

finished()
print("random graphs spec passed")

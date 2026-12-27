--!strict
-- Fluere reactive graph microbenchmarks.
-- Usage:
--   lune run benchmarks/bench.luau
--   powershell -NoProfile -ExecutionPolicy Bypass -File benchmarks/pinned.ps1 lune run benchmarks/bench.luau --mode interpreted --rounds 7

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")

local mode = "interpreted"
local rounds = 7
local warmup = 2

do
	local args = process.args
	local i = 1
	while i <= #args do
		local a = args[i]
		if a == "--mode" then
			i += 1
			mode = args[i]
		elseif a == "--rounds" then
			i += 1
			rounds = assert(tonumber(args[i]), "bad --rounds")
		elseif a == "--warmup" then
			i += 1
			warmup = assert(tonumber(args[i]), "bad --warmup")
		else
			error(`unknown arg: {a}`)
		end
		i += 1
	end
end

local isNative = mode == "native"
assert(mode == "interpreted" or mode == "native", `--mode must be interpreted or native, got {mode}`)

local function loadFluere(native: boolean): any
	local source = fs.readFile("src/init.luau")
	local body = string.gsub(source, "^%s*(%-%-![^\n]*\n)+", "")
	local header = if native then "--!native\n--!optimize 2\n" else "--!optimize 2\n"
	local wrapped = `{header}return function(warn)\n{body}\nend`
	local chunk = luau.load(wrapped, { debugName = "Fluere", codegenEnabled = native })
	return ((chunk :: any)())(function() end)
end

local Fluere = loadFluere(isNative)

local function median(samples: { number }): number
	table.sort(samples)
	local n = #samples
	if n % 2 == 1 then
		return samples[(n + 1) // 2]
	end
	return (samples[n // 2] + samples[n // 2 + 1]) * 0.5
end

type Case = {
	name: string,
	ops: number,
	run: (ops: number) -> (),
}

local cases: { Case } = {
	{
		name = "source_set_unobserved",
		ops = 50000,
		run = function(ops: number)
			local s = Fluere.source(0)
			for i = 1, ops do
				s:Set(i)
			end
			s:Destroy()
		end,
	},
	{
		name = "source_to_effect",
		ops = 20000,
		run = function(ops: number)
			local s = Fluere.source(0)
			local acc = 0
			local eff = Fluere.effect(function()
				acc += s:Get()
			end)
			for i = 1, ops do
				s:Set(i)
			end
			assert(acc > 0)
			eff:Destroy()
			s:Destroy()
		end,
	},
	{
		name = "diamond_1x2x1",
		ops = 10000,
		run = function(ops: number)
			local a = Fluere.source(0)
			local b = Fluere.computed(function()
				return a:Get() * 2
			end)
			local c = Fluere.computed(function()
				return a:Get() * 3
			end)
			local d = Fluere.computed(function()
				return b:Get() + c:Get()
			end)
			local last = 0
			local eff = Fluere.effect(function()
				last = d:Get()
			end)
			for i = 1, ops do
				a:Set(i)
			end
			assert(last == ops * 5)
			eff:Destroy()
			d:Destroy()
			c:Destroy()
			b:Destroy()
			a:Destroy()
		end,
	},
	{
		name = "diamond_fanout_16",
		ops = 2000,
		run = function(ops: number)
			local root = Fluere.source(0)
			local branches = table.create(16)
			for j = 1, 16 do
				branches[j] = Fluere.computed(function()
					return root:Get() + j
				end)
			end
			local sink = Fluere.computed(function()
				local total = 0
				for j = 1, 16 do
					total += branches[j]:Get()
				end
				return total
			end)
			local last = 0
			local eff = Fluere.effect(function()
				last = sink:Get()
			end)
			for i = 1, ops do
				root:Set(i)
			end
			assert(last == ops * 16 + 136)
			eff:Destroy()
			sink:Destroy()
			for j = 1, 16 do
				branches[j]:Destroy()
			end
			root:Destroy()
		end,
	},
	{
		name = "deep_chain_64",
		ops = 1000,
		run = function(ops: number)
			local head = Fluere.source(0)
			local nodes = table.create(64)
			local prev: any = head
			for j = 1, 64 do
				local upstream = prev
				local c = Fluere.computed(function()
					return upstream:Get() + 1
				end)
				nodes[j] = c
				prev = c
			end
			local last = 0
			local eff = Fluere.effect(function()
				last = prev:Get()
			end)
			for i = 1, ops do
				head:Set(i)
			end
			assert(last == ops + 64)
			eff:Destroy()
			for j = 64, 1, -1 do
				nodes[j]:Destroy()
			end
			head:Destroy()
		end,
	},
	{
		name = "dynamic_branch_switch",
		ops = 10000,
		run = function(ops: number)
			local flag = Fluere.source(true)
			local a = Fluere.source(1)
			local b = Fluere.source(2)
			local picked = Fluere.computed(function()
				if flag:Get() then
					return a:Get()
				else
					return b:Get()
				end
			end)
			local acc = 0
			local eff = Fluere.effect(function()
				acc += picked:Get()
			end)
			for i = 1, ops do
				flag:Set(i % 2 == 0)
			end
			assert(acc > 0)
			eff:Destroy()
			picked:Destroy()
			b:Destroy()
			a:Destroy()
			flag:Destroy()
		end,
	},
	{
		name = "batch_16_sources",
		ops = 2000,
		run = function(ops: number)
			local sources = table.create(16)
			for j = 1, 16 do
				sources[j] = Fluere.source(0)
			end
			local sum = Fluere.computed(function()
				local total = 0
				for j = 1, 16 do
					total += sources[j]:Get()
				end
				return total
			end)
			local last = 0
			local eff = Fluere.effect(function()
				last = sum:Get()
			end)
			for i = 1, ops do
				Fluere.batch(function()
					for j = 1, 16 do
						sources[j]:Set(i)
					end
				end)
			end
			assert(last == ops * 16)
			eff:Destroy()
			sum:Destroy()
			for j = 1, 16 do
				sources[j]:Destroy()
			end
		end,
	},
	{
		name = "effect_create_teardown_1000",
		ops = 1000,
		run = function(ops: number)
			local hub = Fluere.source(0)
			local effs = table.create(ops)
			for i = 1, ops do
				effs[i] = Fluere.effect(function()
					local _ = hub:Get()
				end)
			end
			for i = 1, ops do
				effs[i]:Destroy()
			end
			hub:Destroy()
		end,
	},
}

print(string.format("Fluere %s benchmarks (mode=%s, rounds=%d, warmup=%d)", Fluere.VERSION, mode, rounds, warmup))
print(string.rep("-", 72))
print(string.format("%-30s %10s %14s %14s", "Benchmark", "Ops/round", "Median ns/op", "Throughput"))
print(string.rep("-", 72))

for _, c in cases do
	for _ = 1, warmup do
		c.run(c.ops)
	end
	local samples = table.create(rounds)
	for r = 1, rounds do
		local t0 = os.clock()
		c.run(c.ops)
		local dt = os.clock() - t0
		samples[r] = (dt * 1e9) / c.ops
	end
	local nsPerOp = median(samples)
	local opsPerSec = if nsPerOp > 0 then 1e9 / nsPerOp else 0
	print(string.format("%-30s %10d %12.1f ns %11.0f op/s", c.name, c.ops, nsPerOp, opsPerSec))
end
print(string.rep("-", 72))

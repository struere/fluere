--!strict
-- Every public validation error identifies the line that called the library.

local Loader = require("../Harness/Loader")
local Fluere = Loader.new():require("src/init.luau")
local source = Fluere.source(0)
local scope = Fluere.scope(function() end)

local expectedLine: number

local function expectError(message: string, invoke: () -> ())
	local ok, err = pcall(invoke)
	local line, actual = string.match(tostring(err), "error_locations%.spec:(%d+): (.*)$")
	assert(not ok and tonumber(line) == expectedLine and actual == message, tostring(err))
end


expectError("Fluere.source: equals must be a function or nil", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.source(0, false)
end)

expectError("Fluere.source: equals must be a function or nil", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.signal(0, false)
end)

expectError("Fluere.computed expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.computed(false)
end)

expectError("Fluere.computed: equals must be a function or nil", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.computed(function() end, false)
end)

expectError("Fluere.effect expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.effect(false)
end)

expectError("Fluere.onCleanup expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.onCleanup(false)
end)

expectError("Fluere.onCleanup must be called inside an effect or scope", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.onCleanup(function() end)
end)

expectError("Fluere.scope expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.scope(false)
end)

expectError("Fluere.batch expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.batch(false)
end)

expectError("Fluere.untrack expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	Fluere.untrack(false)
end)

expectError("Fluere: Source:Update expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	source:Update(false)
end)

expectError("Fluere: Scope:Add expects a function, Destroy-able, or Disconnect-able", function()
	expectedLine = debug.info(1, "l") + 1
	scope:Add({ Destroy = true })
end)

expectError("Fluere: Scope:Effect expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	scope:Effect(false)
end)

scope:Destroy()
expectError("Fluere: Scope:Effect expects a function", function()
	expectedLine = debug.info(1, "l") + 1
	scope:Effect(false)
end)
expectError("Fluere: Scope:Add expects a function, Destroy-able, or Disconnect-able", function()
	expectedLine = debug.info(1, "l") + 1
	scope:Add(false)
end)

local cyclic: any
cyclic = Fluere.computed(function()
	expectedLine = debug.info(1, "l") + 1
	return cyclic:Get()
end)
expectError("Fluere: cyclic dependency detected in computed", function()
	cyclic:Get()
end)

local cyclicPeek: any
cyclicPeek = Fluere.computed(function()
	expectedLine = debug.info(1, "l") + 1
	return cyclicPeek:Peek()
end)
expectError("Fluere: cyclic dependency detected in computed", function()
	cyclicPeek:Peek()
end)

local cyclicAlias: any
cyclicAlias = Fluere.computed(function()
	expectedLine = debug.info(1, "l") + 1
	return Fluere.peek(cyclicAlias)
end)
expectError("Fluere: cyclic dependency detected in computed", function()
	cyclicAlias:Peek()
end)

local enabled = Fluere.source(false)
local ticks = Fluere.source(0)
local effect = Fluere.effect(function()
	if enabled:Get() then
		ticks:Set(ticks:Get() + 1)
	end
end)
expectError("Fluere: runaway effect loop detected (exceeded 100 flush passes)", function()
	Fluere.batch(function()
		enabled:Set(true)
		expectedLine = debug.info(1, "l") + 1
		Fluere.flush()
	end)
end)
effect:Destroy()

enabled:Set(false)
local setLoop = Fluere.effect(function()
	if enabled:Get() then
		ticks:Set(ticks:Get() + 1)
	end
end)
expectError("Fluere: runaway effect loop detected (exceeded 100 flush passes)", function()
	expectedLine = debug.info(1, "l") + 1
	enabled:Set(true)
end)
setLoop:Destroy()

-- The other ways to start one.
do
	local message = "Fluere: runaway effect loop detected (exceeded 100 flush passes)"
	local read, setOn = Fluere.signal(false)
	local count = Fluere.source(0)
	local on = Fluere.source(false)
	local loop = Fluere.effect(function()
		if read() or on:Get() then
			count:Set(count:Get() + 1)
		end
	end)
	expectError(message, function()
		expectedLine = debug.info(1, "l") + 1
		setOn(true)
	end)
	setOn(false)
	expectError(message, function()
		expectedLine = debug.info(1, "l") + 1
		on:Update(function() return true end)
	end)
	on:Set(false)
	expectError(message, function()
		expectedLine = debug.info(1, "l") + 1
		Fluere.batch(function() on:Set(true) end)
	end)
	loop:Destroy()

	local function spin()
		count:Set(count:Get() + 1)
	end
	expectError(message, function()
		expectedLine = debug.info(1, "l") + 1
		Fluere.effect(spin)
	end)
	local owner = Fluere.scope(function() end)
	expectError(message, function()
		expectedLine = debug.info(1, "l") + 1
		owner:Effect(spin)
	end)
	owner:Destroy()
end

do
	local ok, err = pcall(Fluere.peek, Fluere.effect(function() end))
	assert(not ok and string.find(tostring(err), "missing method 'Peek'", 1, true), tostring(err))
end

print("Fluere caller locations passed")

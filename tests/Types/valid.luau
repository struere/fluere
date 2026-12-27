--!strict
-- Must type-check with no errors.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Fluere = require(ReplicatedStorage.Fluere)

local version: string = Fluere.VERSION
print(version)

-- Source<T>
local count: Fluere.Source<number> = Fluere.source(0)
local n: number = count:Get()
local peekedN: number = count:Peek()
count:Set(1)
local updatedN: number = count:Update(function(prev: number): number
	return prev + 1
end)
print(n, peekedN, updatedN)

-- Source with custom equality
type Vec = { x: number, y: number }
local pos: Fluere.Source<Vec> = Fluere.source({ x = 0, y = 0 }, function(a: Vec, b: Vec): boolean
	return a.x == b.x and a.y == b.y
end)
pos:Set({ x = 1, y = 2 })

-- Signal pair
local getName, setName = Fluere.signal("Ada")
local name: string = getName()
setName("Grace")
print(name)

local getTag, setTag = Fluere.signal("a", function(a: string, b: string): boolean
	return string.lower(a) == string.lower(b)
end)
local tag: string = getTag()
setTag("A")
print(tag)

-- Computed<T>
local doubled: Fluere.Computed<number> = Fluere.computed(function(): number
	return count:Get() * 2
end)
local d: number = doubled:Get()
local peekedD: number = doubled:Peek()
print(d, peekedD)

local label: Fluere.Computed<string> = Fluere.computed(function(): string
	return `{getName()}: {doubled:Get()}`
end, function(a: string, b: string): boolean
	return a == b
end)
local lbl: string = label:Get()
print(lbl)

-- Fluere.peek on Source and Computed
local p1: number = Fluere.peek(count)
local p2: number = Fluere.peek(doubled)
local p3: string = Fluere.peek(label)
print(p1, p2, p3)

-- Effect (void callback, cleanup-returning callback, optional cleanup, onCleanup)
local eff1: Fluere.Effect = Fluere.effect(function()
	print(count:Get())
end)
local eff2: Fluere.Effect = Fluere.effect(function()
	Fluere.onCleanup(function()
		print("onCleanup")
	end)
	local v = count:Get()
	return function()
		print("cleanup", v)
	end
end)
local eff3: Fluere.Effect = Fluere.effect(function(): (() -> ())?
	if count:Get() > 0 then
		return function()
			print("conditional cleanup")
		end
	end
	return nil
end)
local effDestroyed: boolean = eff1:IsDestroyed()
eff1:Destroy()
eff2:Destroy()
eff3:Destroy()
print(effDestroyed)

-- Scope (with return value, Add function/Effect/Destroyable/Disconnectable, Scope:Effect)
local scope, initialSum = Fluere.scope(function(s: Fluere.Scope): number
	s:Add(function()
		print("fn cleanup")
	end)
	local scopedEff: Fluere.Effect = s:Effect(function()
		print(doubled:Get())
	end)
	s:Add(scopedEff)
	local destroyable = {
		Destroy = function(_self: any) end,
	}
	local disconnectable = {
		Disconnect = function(_self: any) end,
	}
	s:Add(destroyable)
	s:Add(disconnectable)
	local part = Instance.new("Part")
	s:Add(part)
	Fluere.onCleanup(function()
		print("scope onCleanup")
	end)
	return count:Peek() + doubled:Peek()
end)
local sumNum: number = initialSum
local scopeDead: boolean = scope:IsDestroyed()
scope:Destroy()
print(sumNum, scopeDead)

-- Batch (void and value-returning)
Fluere.batch(function()
	count:Set(10)
	setName("Linus")
end)
local batchVal: string = Fluere.batch(function(): string
	count:Set(11)
	return "done"
end)
print(batchVal)

-- Untrack (void and value-returning)
Fluere.untrack(function()
	print(count:Get())
end)
local untrackedVal: number = Fluere.untrack(function(): number
	return count:Get() + doubled:Get()
end)
print(untrackedVal)

-- Flush and Destroy
Fluere.flush()
doubled:Destroy()
label:Destroy()
count:Destroy()

return Fluere

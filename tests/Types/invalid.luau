--!strict
-- Each marked line must be reported by the type checker.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Fluere = require(ReplicatedStorage.Fluere)

local count = Fluere.source(0)
local doubled = Fluere.computed(function(): number
	return count:Get() * 2
end)
local getName, setName = Fluere.signal("Ada")

local function wrong()
	local badGet: string = count:Get() -- error: Source<number>:Get returns number
	count:Set("not-a-number") -- error: Source<number>:Set expects number
	count:Update(function(prev: string): string return prev end) -- error: Update fn param must be number
	count:Update(function(_prev: number): string return "bad" end) -- error: Update fn must return number
	local badPeek: string = count:Peek() -- error: Peek returns number

	Fluere.source(1, function(_a: string, _b: string): boolean return true end) -- error: equals param mismatch
	Fluere.source(1, function(_a: number, _b: number): number return 1 end) -- error: equals must return boolean

	local badSigGet: number = getName() -- error: signal getter returns string
	setName(123) -- error: signal setter expects string

	local badComp: string = doubled:Get() -- error: Computed<number>:Get returns number
	local badCompPeek: string = doubled:Peek() -- error: Computed<number>:Peek returns number
	doubled:Set(10) -- error: Computed has no Set method
	Fluere.computed("not-a-function") -- error: computed expects function

	Fluere.effect("not-a-function") -- error: effect expects function
	Fluere.effect(function(_x: number) end) -- error: effect callback takes no required arguments
	local badEff: string = Fluere.effect(function() end) -- error: effect returns Effect, not string
	Fluere.onCleanup(123) -- error: onCleanup expects function

	local scope, val = Fluere.scope(function(s: Fluere.Scope): number
		s:Add(123) -- error: Scope:Add rejects number
		s:Effect("not-a-function") -- error: Scope:Effect expects function
		return 42
	end)
	local badScopeVal: string = val -- error: scope returns number
	local badDestroyed: number = scope:IsDestroyed() -- error: IsDestroyed returns boolean

	local badBatch: string = Fluere.batch(function(): number return 1 end) -- error: batch preserves return type
	local badUntrack: string = Fluere.untrack(function(): number return 1 end) -- error: untrack preserves return type
	local badPeekSrc: string = Fluere.peek(count) -- error: peek on Source<number> returns number
	local badPeekComp: string = Fluere.peek(doubled) -- error: peek on Computed<number> returns number
	Fluere.peek(123) -- error: peek requires Source or Computed

	print(badGet, badPeek, badSigGet, badComp, badCompPeek, badEff, badScopeVal, badDestroyed, badBatch, badUntrack, badPeekSrc, badPeekComp)
end

return wrong

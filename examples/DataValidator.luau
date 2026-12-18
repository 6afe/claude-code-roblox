--!strict
--[[
	DataValidator.luau — declarative schema validation for RemoteEvent
	arguments and DataStore load data.

	Exploiters fuzz remotes with garbage (nils, NaN, negative amounts,
	huge tables, wrong types). Declare the shape you accept once; reject
	everything else before it touches game state. The same schemas guard
	save data on load, where old/corrupted/tampered profiles must be
	clamped or rejected instead of crashing or enriching a player.

	Usage:
		local Validator = require(ReplicatedStorage.DataValidator)

		local buySchema = Validator.schema({
			itemId = Validator.string({ maxLength = 64 }),
			amount = Validator.integer({ min = 1, max = 100 }),
		})

		BuyItem.OnServerEvent:Connect(function(player, itemId, amount)
			local ok, data = Validator.validate(buySchema, {
				itemId = itemId,
				amount = amount,
			})
			if not ok then
				return -- data is an error message string here; log a strike
			end
			-- data.itemId / data.amount are now known-good
		end)

	validate() returns (true, sanitizedTable) or (false, "path: reason").
	Sanitized output contains only schema fields (unknown fields are
	dropped unless allowUnknown is set), so downstream code can trust it.
]]

export type ValidatorFn = (value: any, path: string) -> (boolean, any)
export type Schema = { [string]: ValidatorFn }

local Validator = {}

local function fail(path: string, reason: string): (boolean, string)
	return false, `{path}: {reason}`
end

-- string({ minLength?, maxLength?, pattern? })
function Validator.string(opts: { minLength: number?, maxLength: number?, pattern: string? }?): ValidatorFn
	local o = opts or {}
	return function(value, path)
		if typeof(value) ~= "string" then
			return fail(path, `expected string, got {typeof(value)}`)
		end
		if o.minLength and #value < o.minLength then
			return fail(path, `shorter than {o.minLength} characters`)
		end
		if o.maxLength and #value > o.maxLength then
			return fail(path, `longer than {o.maxLength} characters`)
		end
		if o.pattern and not string.match(value, o.pattern) then
			return fail(path, "does not match required pattern")
		end
		return true, value
	end
end

-- number({ min?, max? }) — always rejects NaN and infinities.
function Validator.number(opts: { min: number?, max: number? }?): ValidatorFn
	local o = opts or {}
	return function(value, path)
		if typeof(value) ~= "number" then
			return fail(path, `expected number, got {typeof(value)}`)
		end
		if value ~= value or value == math.huge or value == -math.huge then
			return fail(path, "number must be finite")
		end
		if o.min and value < o.min then
			return fail(path, `below minimum {o.min}`)
		end
		if o.max and value > o.max then
			return fail(path, `above maximum {o.max}`)
		end
		return true, value
	end
end

-- integer({ min?, max? }) — use for currency/item amounts (min = 1).
function Validator.integer(opts: { min: number?, max: number? }?): ValidatorFn
	local numberCheck = Validator.number(opts)
	return function(value, path)
		local ok, result = numberCheck(value, path)
		if not ok then
			return ok, result
		end
		if result ~= math.floor(result) then
			return fail(path, "expected integer")
		end
		return true, result
	end
end

function Validator.boolean(): ValidatorFn
	return function(value, path)
		if typeof(value) ~= "boolean" then
			return fail(path, `expected boolean, got {typeof(value)}`)
		end
		return true, value
	end
end

-- enum({ "sword", "shield", ... }) — whitelist of exact values.
function Validator.enum(values: { any }): ValidatorFn
	local allowed: { [any]: boolean } = {}
	for _, v in values do
		allowed[v] = true
	end
	return function(value, path)
		if not allowed[value] then
			return fail(path, "value is not in the allowed set")
		end
		return true, value
	end
end

-- optional(inner) — nil passes through as nil; anything else must match.
function Validator.optional(inner: ValidatorFn): ValidatorFn
	return function(value, path)
		if value == nil then
			return true, nil
		end
		return inner(value, path)
	end
end

-- arrayOf(inner, { maxItems? }) — sequential table, size-capped.
function Validator.arrayOf(inner: ValidatorFn, opts: { maxItems: number? }?): ValidatorFn
	local maxItems = (opts and opts.maxItems) or 100
	return function(value, path)
		if typeof(value) ~= "table" then
			return fail(path, `expected table, got {typeof(value)}`)
		end
		if #value > maxItems then
			return fail(path, `more than {maxItems} items`)
		end
		local out = {}
		for i, item in value do
			if typeof(i) ~= "number" then
				return fail(path, "expected array, found non-numeric key")
			end
			local ok, result = inner(item, `{path}[{i}]`)
			if not ok then
				return ok, result
			end
			out[i] = result
		end
		return true, out
	end
end

-- schema({ field = validator, ... }) — a table shape. Unknown fields in
-- the input are dropped from the sanitized output.
function Validator.schema(fields: Schema): ValidatorFn
	return function(value, path)
		if typeof(value) ~= "table" then
			return fail(path, `expected table, got {typeof(value)}`)
		end
		local out: { [string]: any } = {}
		for field, check in fields do
			local ok, result = check(value[field], `{path}.{field}`)
			if not ok then
				return ok, result
			end
			out[field] = result
		end
		return true, out
	end
end

--[[
	Validate `input` against a schema validator.
	Returns (true, sanitized) or (false, "path: reason").
]]
function Validator.validate(schema: ValidatorFn, input: any): (boolean, any)
	return schema(input, "input")
end

return Validator

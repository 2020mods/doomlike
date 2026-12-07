--!strict

--[=[
	THE SETTINGS MODEL -- what can be changed, and what the value means.

	NO ROBLOX IN HERE. This is the part that decides how a row is stepped, what
	a value is clamped to, and what label it wears; the screen that draws it and
	the storage that remembers it are separate modules. That split exists for one
	reason: the rules are what break, and rules that touch `Instance` cannot be
	tested without a place.

	WHY A LIST AND NOT A TABLE OF FIELDS.

	The order on screen IS the definition. A settings screen whose order is
	decided by whatever a `pairs` loop happens to return is a screen that
	rearranges itself between sessions and cannot be navigated from memory.
	Every row is declared once, in reading order, and everything else -- the
	panel, the arrows, the persistence -- walks that list.
]=]

export type Kind = "number" | "toggle" | "choice" | "action"

export type Row = {
	Id: string,
	Label: string,
	Kind: Kind,
	-- Inclusive bounds and step for `number`. Ignored by the other kinds.
	Min: number?,
	Max: number?,
	Step: number?,
	-- Suffix drawn after a number, e.g. "°".
	Unit: string?,
	-- The options for `choice`, in order.
	Options: { string }?,
	-- Human text for an `action` row's hint line.
	Help: string?,
}

export type Values = { [string]: any }

--[=[
	THE ROWS.

	Deliberately short. Every row here is wired to something that already exists
	and can be changed at runtime -- an FOV that the camera re-reads, a
	sensitivity the look code reads, a movement profile that can be swapped. A
	settings screen that lists options it cannot apply is worse than none: it
	makes the player hunt for the effect and conclude the game is broken.

	Health, aim assist, graphics quality and similar are absent because there is
	nothing behind them yet -- no health system, no aim assist, no renderer of
	our own. They go in the day the thing they configure exists.
]=]
local ROWS: { Row } = {
	{
		Id = "FieldOfView",
		Label = "УГОЛ ОБЗОРА",
		Kind = "number",
		Min = 60,
		Max = 110,
		Step = 5,
		Unit = "°",
	},
	{
		Id = "Sensitivity",
		Label = "ЧУВСТВИТЕЛЬНОСТЬ",
		Kind = "number",
		Min = 0.1,
		Max = 3.0,
		Step = 0.1,
		Unit = "x",
	},
	{
		Id = "MovementProfile",
		Label = "РЕЖИМ ДВИЖЕНИЯ",
		Kind = "choice",
		Options = { "CS_PARKOUR", "Q3", "DOOM" },
	},
	{
		Id = "InvertY",
		Label = "ИНВЕРТИРАТЬ Y",
		Kind = "toggle",
	},
	{
		Id = "ViewBob",
		Label = "ПОКАЧИВАНИЕ КАМЕРЫ",
		Kind = "toggle",
	},
	{
		Id = "LeaveToMenu",
		Label = "ВЫЙТИ В МЕНЮ",
		Kind = "action",
		Help = "ENTER -- вернуться к выбору карты",
	},
	{
		Id = "Close",
		Label = "ЗАКРЫТЬ",
		Kind = "action",
		Help = "ESC / RIGHT SHIFT",
	},
}

local SettingsCore = {}

SettingsCore.ROWS = ROWS

--- The default value of a row, for a fresh install or an unknown saved value.
---@param row Row
---@return any
function SettingsCore.defaultFor(row: Row): any
	if row.Kind == "number" then
		return row.Min or 0
	elseif row.Kind == "toggle" then
		return false
	elseif row.Kind == "choice" then
		return if row.Options and #row.Options > 0 then row.Options[1] else ""
	end
	return nil
end

--[=[
	THE DEFAULT VALUES, BY ROW ID.

	These are the ones the rest of the game currently hard-codes, repeated here
	rather than read from `CameraConfig`/`MovementConfig`: those modules are
	Shared and are loaded on BOTH sides, and the settings module must not turn
	"what the camera starts at" into a dependency the server has to resolve.
	`SettingsService` reconciles them at startup and the suite asserts the pair
	still agrees.
]=]
local DEFAULTS: Values = {
	FieldOfView = 73.73979187011719,
	Sensitivity = 1.0,
	MovementProfile = "CS_PARKOUR",
	InvertY = false,
	ViewBob = false,
}

--- Round to the step, then clamp. Floating point steps (0.1) otherwise drift
--- into 1.0000000000000002 and print as such.
---@param value number
---@param min number
---@param max number
---@param step number
---@return number
function SettingsCore.snap(value: number, min: number, max: number, step: number): number
	if step <= 0 then
		return math.clamp(value, min, max)
	end
	local snapped = math.floor(value / step + 0.5) * step
	--[=[
		SIGNED ROUNDING, NOT math.floor.

		The values here are positive, so floor(x + 0.5) looks like rounding and
		is -- until the error is NEGATIVE. Ten presses of 0.1 reach 0.9999999,
		whose quotient is 9.999999, and floor(10.499999) is 10 -- fine. The same
		ten presses from a value that arrived as 1.9999999 give 1.99, and the
		panel prints 1.9x after the tenth press. Rounding and flooring differ
		exactly at the values this function exists to clean up.
	]=]
	local clean = math.floor(snapped * 1e6 + 0.5) / 1e6
	return math.clamp(clean, min, max)
end

--[=[
	MOVE ONE STEP, COUNTING IN STEPS RATHER THAN ADDING THEM.

	Repeatedly adding 0.1 accumulates error, and ten presses that are supposed
	to land on 2.0 land on 1.9999999 -- which the panel then prints as 1.9x.

	So the step count is recovered from the current value -- how many whole
	steps it is from the minimum -- and the new value is built from THAT.
	Arithmetic on the index cannot drift, because the index is an integer.
]=]
---@param row Row
---@param current number
---@param direction number  +1 or -1
---@return number
function SettingsCore.step(row: Row, current: number, direction: number): number
	local step = row.Step or 1
	local min = row.Min or -math.huge
	local max = row.Max or math.huge
	if step <= 0 or min == -math.huge then
		local moved = current + step * (if direction < 0 then -1 else 1)
		return math.clamp(moved, min, max)
	end
	local index = math.floor((current - min) / step + 0.5)
	local nextIndex = index + (if direction < 0 then -1 else 1)
	return math.clamp(min + nextIndex * step, min, max)
end

--[=[
	APPLY ONE PRESS TO ONE ROW.

	Returns the new value AND whether it changed. The second half is not
	decoration: an action row has no value, a toggle at a boundary changes
	nothing, and the caller must not write settings or play a click for a press
	that did nothing.
]=]
---@param row Row
---@param current any
---@param direction number  +1 / -1 for left-right, ignored by toggles
---@return any, boolean
function SettingsCore.adjust(row: Row, current: any, direction: number): (any, boolean)
	if row.Kind == "number" then
		local from = if type(current) == "number" then current else (row.Min or 0)
		local changed = SettingsCore.step(row, from, direction)
		return changed, changed ~= from
	elseif row.Kind == "toggle" then
		return not (current == true), true
	elseif row.Kind == "choice" then
		local options = row.Options or {}
		if #options == 0 then
			return current, false
		end
		local index = table.find(options, current)
		if not index then
			-- An unknown saved value (a profile was renamed or removed) starts
			-- at the first option rather than at nil.
			return options[1], true
		end
		local nextIndex = index + (if direction < 0 then -1 else 1)
		-- Clamp rather than wrap: a list of three profiles that jumps from the
		-- last to the first reads as a mistake, not as a choice.
		nextIndex = math.clamp(nextIndex, 1, #options)
		return options[nextIndex], nextIndex ~= index
	end
	return current, false
end

--- The text drawn to the right of the label.
---@param row Row
---@param value any
---@return string
function SettingsCore.format(row: Row, value: any): string
	if row.Kind == "number" then
		local number_ = if type(value) == "number" then value else 0
		--[=[
			THE DECIMAL TAIL FOLLOWS THE STEP, NOT THE VALUE.

			A row with 0.1 steps printed "2x" at 2.0 and "2.1x" one press later,
			so the label changed width as the player stepped -- and 2.0 and 2
			are the same number but not the same claim about precision. A row
			whose step is a whole number prints a whole number.

			This also absorbs the floating-point residue of the arithmetic: 2.0
			can arrive as 2.0000000000000004, and "%.1f" is the formatter that
			says what the player meant.
		]=]
		local fine = (row.Step or 1) < 1
		local text = if fine
			then string.format("%.1f", number_)
			else string.format("%d", math.floor(number_ + 0.5))
		return text .. (row.Unit or "")
	elseif row.Kind == "toggle" then
		return if value == true then "ВКЛ" else "ВЫКЛ"
	elseif row.Kind == "choice" then
		return tostring(value or "")
	end
	return ""
end

--[=[
	READ A SAVED SETTINGS BLOB.

	Anything can be in a player's data: a value from an older version, a hand
	edit, a truncated write. Every field is validated against its row and falls
	back to the default rather than propagating a nil or a string into the
	camera. An unknown KEY is dropped -- it belongs to a version that no longer
	exists, and keeping it means the next release has to clean up after this one.
]=]
---@param saved any
---@return Values
function SettingsCore.fromSaved(saved: any): Values
	local values: Values = {}
	for _, row in ROWS do
		values[row.Id] = SettingsCore.defaultFor(row)
	end
	-- The declared defaults, where they exist, beat the first-option fallback.
	for id, default in DEFAULTS do
		if values[id] ~= nil then
			values[id] = default
		end
	end

	if type(saved) ~= "table" then
		return values
	end

	for _, row in ROWS do
		local given = saved[row.Id]
		if given == nil then
			continue
		end
		if row.Kind == "number" then
			if type(given) == "number" and given == given then
				values[row.Id] = SettingsCore.snap(given, row.Min or -math.huge, row.Max or math.huge, row.Step or 1)
			end
		elseif row.Kind == "toggle" then
			if type(given) == "boolean" then
				values[row.Id] = given
			end
		elseif row.Kind == "choice" then
			if row.Options and table.find(row.Options, given) then
				values[row.Id] = given
			end
		end
	end

SettingsCore.DEFAULTS = DEFAULTS

	return values
end

--- What to persist: only values, and only rows that have one.
---@param values Values
---@return Values
function SettingsCore.toSaved(values: Values): Values
	local saved: Values = {}
	for _, row in ROWS do
		if row.Kind ~= "action" then
			saved[row.Id] = values[row.Id]
		end
	end
	return saved
end

return SettingsCore

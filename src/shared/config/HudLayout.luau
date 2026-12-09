--!strict

--[=[
	WHERE EVERY HUD BOX IS, IN ONE TABLE.

	THE FAILURE THIS EXISTS TO PREVENT.

	The HUD is four widgets in four ScreenGuis, and each placed itself with
	its own numbers. The weapon list sat 14 px above the screen margin and
	the jump counter sat on the margin, so the counter was drawn over the
	list's last row. The third line of the right readout hung out of its
	own box. The debug panel was 330 px wide and the clock was in the
	middle, so on a 640 px window they shared pixels. None of that was
	visible to a widget, because no widget knew about another.

	WHAT IS HERE.

	`Blocks` -- one entry per box on the game screen: which corner it hangs
	from, how far from it, and how large it is. `Lines` -- the rows inside a
	box. A widget reads its entry and builds exactly that; a box that needs
	room asks for it here, where the others can be seen.

	THE UNITS ARE THE DESIGN SCREEN'S.

	640 x 480, as everywhere in `UiTheme`. `UiRegistry.canvas` turns them
	into the window's pixels. The canvas is never narrower than 640 or
	shorter than 480, so a layout that is clear at 640 x 480 is clear on
	every window: a larger one only adds room between the corners.

	THE WIDTH OF MONOSPACE TYPE IS A NUMBER, SO IT IS USED.

	The HUD face is `Code`, and a character of it is half its text size wide:
	"SPEED  0" at 24 measured 92 px in the place, a 41-character debug line
	at 14 measured 290. `CHAR_WIDTH` rounds that up, and every box that holds
	a line of known length is at least that wide. The tests hold each widget
	to it with the longest text it is given.
]=]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))
local WeaponSlots = require(Shared:WaitForChild("config"):WaitForChild("WeaponSlots"))

local HudLayout = {}

export type Block = {
	-- The corner of the canvas the box hangs from, and the same corner of
	-- the box: 0 is left or top, 1 is right or bottom, 0.5 the middle.
	AnchorX: number,
	AnchorY: number,
	-- From that corner to the box, in design pixels.
	X: number,
	Y: number,
	W: number,
	H: number,
}

export type Line = {
	-- From the top of the box.
	Y: number,
	H: number,
	-- The text size of the row.
	Size: number,
}

--- A character of the HUD face, as a fraction of its text size.
HudLayout.CHAR_WIDTH = 0.52

--- The width of `chars` characters of the HUD face at `size`.
---@param chars number
---@param size number
---@return number
function HudLayout.textWidth(chars: number, size: number): number
	return math.ceil(chars * size * HudLayout.CHAR_WIDTH)
end

--- Rows stacked from the top of a box, each two pixels taller than its type.
--- A number in the list is a gap; a pair is a row.
local function stack(rows: { any }): ({ [string]: Line }, number)
	local lines: { [string]: Line } = {}
	local y = 0
	for _, row in rows do
		if type(row) == "number" then
			y += row
		else
			local height = row[2] + 2
			lines[row[1]] = table.freeze({ Y = y, H = height, Size = row[2] })
			y += height
		end
	end
	return lines, y
end

local MARGIN = UiTheme.HudMargin
local BIG = UiTheme.HudBigValueSize
local VALUE = UiTheme.HudValueSize
local LABEL = UiTheme.HudLabelSize
local GAP = 8

--[=[
	BOTTOM LEFT: THE SPEED, AND WHAT THE RUN SAYS ABOUT ITSELF.

	    back to Zone01  (respawn 1 -- this run is unranked)     <- Note
	    SPEED  497
	    PEAK   512.3
	    RANKED

	The note is the widest line, 52 characters, and it sets the width.
]=]
local speedLines, speedHeight = stack({
	{ "Note", LABEL },
	6,
	{ "Speed", BIG },
	{ "Peak", VALUE },
	{ "Rank", LABEL },
})

--[=[
	BOTTOM RIGHT: THE JUMPS.

	    JUMPS   12
	     GAIN  +23
	    CHAIN   x4

	All three rows are inside the box. The third used to start 43 px down
	a 41 px box, so the box the layout knew about was not the space the
	readout took: it ended 3 px above the bottom of the window.
]=]
local jumpLines, jumpHeight = stack({
	{ "Jumps", BIG },
	{ "Gain", VALUE },
	{ "Chain", VALUE },
})

--[=[
	TOP CENTRE: THE CLOCK, ITS BAR, AND THE LAST FEW SPLITS.

	The splits are a fixed number of rows. A run that laps its zones adds a
	line each time, and a list that grows without limit grows into the
	crosshair; the newest rows are the ones the player is racing.
]=]
HudLayout.SPLIT_ROWS = 4
local SPLIT_SIZE = LABEL + 1
local clockLines: { [string]: Line } = {
	Total = table.freeze({ Y = 0, H = UiTheme.HudTimerSize + 4, Size = UiTheme.HudTimerSize }),
	Track = table.freeze({ Y = UiTheme.HudTimerSize + 5, H = 3, Size = 0 }),
	Splits = table.freeze({
		Y = UiTheme.HudTimerSize + 12,
		H = HudLayout.SPLIT_ROWS * SPLIT_SIZE + 2,
		Size = SPLIT_SIZE,
	}),
}
local CLOCK_WIDTH = 150
local clockHeight = clockLines.Splits.Y + clockLines.Splits.H

--[=[
	THE DEBUG PANEL: TWELVE LINES OF AT MOST FORTY-TWO CHARACTERS.

	It hangs from the top left of a GUI that starts below the Roblox top bar
	(its ScreenGui does not ignore the inset), so the offset here is from
	under the bar's buttons, not from the top of the window. Its width is
	what its longest line needs, and that has to end before the clock begins
	on a 640 px canvas -- which is why the text is one size smaller than the
	labels.
]=]
HudLayout.DEBUG_TEXT_SIZE = 10
HudLayout.DEBUG_COLUMNS = 42
HudLayout.DEBUG_ROWS = 12
HudLayout.DEBUG_PADDING = 6

--- The reach of the crosshair's arms from the centre at their widest.
HudLayout.CROSSHAIR_REACH = 16

--- The weapon list: a title bar and one row per slot.
local WEAPONS_WIDTH = 124
local weaponsHeight = UiTheme.BevelWidth * 2 + UiTheme.TitleBarHeight + 2 + #WeaponSlots.SLOTS * UiTheme.RowHeight + 6

local function block(anchorX: number, anchorY: number, x: number, y: number, w: number, h: number): Block
	return table.freeze({ AnchorX = anchorX, AnchorY = anchorY, X = x, Y = y, W = w, H = h })
end

HudLayout.Blocks = table.freeze({
	Speed = block(0, 1, MARGIN, -MARGIN, HudLayout.textWidth(52, LABEL), speedHeight),
	Jumps = block(1, 1, -MARGIN, -MARGIN, 150, jumpHeight),
	-- Above the jump readout, not beside it and not behind it.
	Weapons = block(1, 1, -MARGIN, -(MARGIN + jumpHeight + GAP), WEAPONS_WIDTH, weaponsHeight),
	Clock = block(0.5, 0, 0, MARGIN - 4, CLOCK_WIDTH, clockHeight),
	Debug = block(
		0,
		0,
		GAP,
		GAP,
		HudLayout.textWidth(HudLayout.DEBUG_COLUMNS, HudLayout.DEBUG_TEXT_SIZE) + HudLayout.DEBUG_PADDING * 2,
		HudLayout.DEBUG_ROWS * HudLayout.DEBUG_TEXT_SIZE + HudLayout.DEBUG_PADDING * 2
	),
	Crosshair = block(0.5, 0.5, 0, 0, HudLayout.CROSSHAIR_REACH * 2, HudLayout.CROSSHAIR_REACH * 2),
})

HudLayout.Lines = table.freeze({
	Speed = table.freeze(speedLines),
	Jumps = table.freeze(jumpLines),
	Clock = table.freeze(clockLines),
})

--[=[
	THE CAPTION COLUMN.

	A readout row is a small caption and a value: `SPEED` at the label size,
	the number at its own. The caption has a fixed width so the values line
	up under each other, and the right-hand readout keeps a fixed column for
	its values so that its captions do not move when a number gains a digit.
]=]
HudLayout.CAPTION_WIDTH = HudLayout.textWidth(5, LABEL) + 10
HudLayout.VALUE_WIDTH = HudLayout.textWidth(5, BIG) + 2

--- Hang `frame` where `box` says.
---@param frame Frame
---@param box Block
function HudLayout.place(frame: GuiObject, box: Block)
	frame.AnchorPoint = Vector2.new(box.AnchorX, box.AnchorY)
	frame.Position = UDim2.new(box.AnchorX, box.X, box.AnchorY, box.Y)
	frame.Size = UDim2.fromOffset(box.W, box.H)
end

--- Where `box` lands on a canvas of the given size, in design pixels.
---@param box Block
---@param canvasWidth number
---@param canvasHeight number
---@return Vgui.Rect
function HudLayout.rect(box: Block, canvasWidth: number, canvasHeight: number): Vgui.Rect
	return Vgui.anchored(box.AnchorX, box.AnchorY, box.X, box.Y, box.W, box.H, canvasWidth, canvasHeight)
end

return table.freeze(HudLayout)

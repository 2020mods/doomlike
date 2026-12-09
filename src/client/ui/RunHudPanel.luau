--!strict

--[=[

	THE RUN HUD, IN THE GOLDSRC GRAMMAR.

	    (note)
	    SPEED  497                       JUMPS   12
	    PEAK   512.3                      GAIN  +23
	    RANKED                           CHAIN   x4

	    [bottom-left, ochre numbers]     [bottom-right, ochre numbers]

	WHY IT WAS REWRITTEN A SECOND TIME.

	The first pass at this HUD wrapped every number in a filled box with a
	one-pixel edge, on the reasoning that "a box can be read against any
	background". The reference does not do that. Look at a CS 1.6 HUD: there
	is no box. The numbers are DRAWN ON THE WORLD, additively, in ochre, with
	nothing behind them -- the health and armour at the bottom left and the
	ammo at the bottom right, each number directly over the scene. The boxes
	that DO exist in the interface are windows (the scoreboard, the console),
	not the HUD.

	A box is a crutch for unreadable type. The reference can draw on the world
	because its numbers are 24 px of flat ochre with a hard 1 px dark shadow
	under them, which is enough edge against sky, sand and stone alike. So this
	widget now does exactly that: ochre type, dark shadow, no fill.

	WHY SPEED IS THE BIG NUMBER.

	In CS the big number is the one you spend ammunition on. In a bhop game it
	is the speed -- the thing being optimised and the thing the player watches
	instead of the map. Jumps, chain and gain are secondary and are therefore a
	caption line: `SPEED` in small letters, the number in big ones. That split
	is `label / value`, the same relationship the reference uses between its
	icons and its readouts.

	WHY IT DOES NOT MOVE.

	Every readout is anchored to a corner and placed from `HudLayout`, the
	one table that knows where the other HUD boxes are, on the canvas
	`UiRegistry.canvas` scales to the window. So a window resize moves and
	resizes it, not a frame. Nothing here reacts to the value
	it draws -- a readout that grows with its number moves the player's eye
	every frame, which in a bhop game is every frame.

]=]

local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))
local HudLayout = require(Shared:WaitForChild("config"):WaitForChild("HudLayout"))
local Speedometer = require(Shared:WaitForChild("maps"):WaitForChild("Speedometer"))

export type RunHudPanel = {
	-- Replace the reading the widget draws. The service calls this once per
	-- frame with what Speedometer says; the widget never measures anything.
	Set: (self: RunHudPanel, reading: Speedometer.Reading) -> (),
	-- A one-shot line above the left readout: "back to Checkpoint02 ...".
	Note: (self: RunHudPanel, text: string) -> (),
	-- The rank line, under the left readout: "RANKED" or "UNRANKED -- 2 FALLS".
	SetRanked: (self: RunHudPanel, ranked: boolean, respawns: number) -> (),
	SetVisible: (self: RunHudPanel, visible: boolean) -> (),
	IsVisible: (self: RunHudPanel) -> boolean,
	Destroy: (self: RunHudPanel) -> (),
}

type Internal = RunHudPanel & {
	_gui: ScreenGui,
	_speed: TextLabel,
	_peak: TextLabel,
	_jumps: TextLabel,
	_gain: TextLabel,
	_chain: TextLabel,
	_chainCaption: TextLabel,
	_note: TextLabel,
	_rank: TextLabel,
	_crossOrigin: Frame,
	_cross: { Frame },
	_lastSpread: number,
	_visible: boolean,
	_noteUntil: number,
	_connection: RBXScriptConnection?,
}

local RunHudPanel = {}
RunHudPanel.__index = RunHudPanel

--[=[
	THE READOUT IS TYPE, AND THE SHADOW IS WHAT MAKES IT READABLE.

	GoldSrc draws its HUD sprites additively, so a glyph's dark pixels are
	transparent and its bright pixels add to whatever is behind them. The net
	effect on screen is bright ochre over a darkened neighbourhood -- which is
	what a thin black shadow reproduces, and why the numbers in the reference
	have a crisp edge even over a white wall.

	`UIStroke` with `Contextual` is that shadow, drawn behind the glyphs. Its
	thickness follows the type: 1.5 px under a 24 px number, 1 px under an
	11 px caption. The same 1.5 px under both filled the counters of the
	small letters and turned `PEAK` and `RANKED` into blots.
]=]
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local WHITE = UiTheme.color(UiTheme.Palette.InkBright)
local ALERT = UiTheme.color(UiTheme.Palette.Alert)
local GAIN = UiTheme.color(UiTheme.Palette.Gain)
local SHADOW = Color3.fromRGB(0, 0, 0)

local MONO = UiTheme.font(UiTheme.HudFont)

--- A shadow for a HUD label. Every number on this screen has one.
---@param parent Instance
---@param size number the text size the shadow sits under
local function shadow(parent: Instance, size: number)
	local stroke = Instance.new("UIStroke")
	stroke.Name = "Shadow"
	stroke.Color = SHADOW
	stroke.Thickness = if size >= UiTheme.HudBigValueSize then 1.5 else 1
	stroke.Transparency = if size >= UiTheme.HudBigValueSize then 0.25 else 0.4
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	stroke.Parent = parent
end

--- One piece of HUD type: a transparent label at a fixed place in its box.
---@param parent Instance
---@param name string
---@param x number
---@param width number
---@param row HudLayout.Line
---@param size number
---@param colour Color3
---@param align Enum.TextXAlignment
---@return TextLabel
local function readout(
	parent: Instance,
	name: string,
	x: number,
	width: number,
	row: HudLayout.Line,
	size: number,
	colour: Color3,
	align: Enum.TextXAlignment
): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.Position = UDim2.fromOffset(x, row.Y)
	label.Size = UDim2.fromOffset(width, row.H)
	label.BackgroundTransparency = 1
	label.Font = MONO
	label.TextSize = size
	label.TextColor3 = colour
	label.TextXAlignment = align
	label.TextYAlignment = Enum.TextYAlignment.Bottom
	label.Text = ""
	label.ZIndex = 5
	shadow(label, size)
	label.Parent = parent
	return label
end

--[=[
	A CAPTION: THE SMALL WORD BESIDE A NUMBER.

	`SPEED` in the label size and dimmed, the number at its own size in
	ochre. The header of this file always said that was the relationship;
	the code drew the word and the number as one 24 px string, so the widest
	thing on the HUD was the word "SPEED".

	Both sit on the bottom of the same row. A big glyph's baseline is higher
	above the bottom of its line than a small one's, so the caption is
	lifted by the difference to share it.
]=]
---@param parent Instance
---@param name string
---@param x number
---@param width number
---@param row HudLayout.Line
---@param word string
---@param align Enum.TextXAlignment
---@return TextLabel
local function caption(
	parent: Instance,
	name: string,
	x: number,
	width: number,
	row: HudLayout.Line,
	word: string,
	align: Enum.TextXAlignment
): TextLabel
	local label = readout(parent, name, x, width, row, UiTheme.HudLabelSize, WHITE, align)
	-- As tall as its own type and resting on the row's bottom less the lift,
	-- so it stays inside the row whatever the row's height.
	local height = UiTheme.HudLabelSize + 2
	local lift = math.floor((row.Size - UiTheme.HudLabelSize) * 0.2 + 0.5)
	label.Size = UDim2.fromOffset(width, height)
	label.Position = UDim2.fromOffset(x, row.Y + row.H - height - lift)
	label.TextTransparency = 0.35
	label.Text = word
	return label
end

--- A transparent box at its place in `HudLayout`.
---@param parent Instance
---@param name string
---@param box HudLayout.Block
---@return Frame
local function boxAt(parent: Instance, name: string, box: HudLayout.Block): Frame
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.ZIndex = 4
	HudLayout.place(frame, box)
	frame.Parent = parent
	return frame
end

function RunHudPanel.new(): RunHudPanel
	local playerGui, gui = UiRegistry.claim("GodlikeRunHud")
	assert(playerGui and gui, "RunHudPanel.new needs a PlayerGui")

	gui.DisplayOrder = 49
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false

	local canvas = UiRegistry.canvas(gui)
	local blocks = HudLayout.Blocks
	local CAPTION = HudLayout.CAPTION_WIDTH
	local LEFT = Enum.TextXAlignment.Left
	local RIGHT = Enum.TextXAlignment.Right

	--[=[
		THE LEFT READOUT: SPEED, THEN THE RUN'S OWN NUMBERS.

		Captions in a column on the left, values in a column beside it, and
		the big number is the only thing in the group at `HudBigValueSize`.
		The note above and the rank below belong to the same box, so the box
		is what the layout reserves and nothing of it can leave the screen.
	]=]
	local left = boxAt(canvas, "Speed", blocks.Speed)
	local leftRows = HudLayout.Lines.Speed
	local leftValues = blocks.Speed.W - CAPTION

	caption(left, "SpeedCaption", 0, CAPTION, leftRows.Speed, "SPEED", LEFT)
	local speed = readout(left, "Speed", CAPTION, leftValues, leftRows.Speed, UiTheme.HudBigValueSize, ORANGE, LEFT)
	caption(left, "PeakCaption", 0, CAPTION, leftRows.Peak, "PEAK", LEFT)
	local peak = readout(left, "Peak", CAPTION, leftValues, leftRows.Peak, UiTheme.HudValueSize, WHITE, LEFT)
	peak.TextTransparency = 0.25

	--[=[
		THE RUN'S MESSAGE LINE, ABOVE THE SPEED.

		Respawns and stage clears say one thing and get out of the way. It
		lives on the left because the left is where the player already
		looks.
	]=]
	local note = readout(left, "Note", 0, blocks.Speed.W, leftRows.Note, UiTheme.HudLabelSize, WHITE, LEFT)
	note.TextTransparency = 0.15

	--- Whether the run still counts. Under the peak, where it is read once.
	local rank = readout(left, "Rank", 0, blocks.Speed.W, leftRows.Rank, UiTheme.HudLabelSize, WHITE, LEFT)
	rank.TextTransparency = 0.5

	--[=[
		THE RIGHT READOUT: JUMPS, GAIN, CHAIN.

		Right-aligned, because it is anchored to the right edge: the values
		end on the margin and their captions end where the value column
		begins, so neither moves when a number gains a digit. The chain only
		appears once there is one -- "x0" is a number that is wrong the
		moment it is drawn -- and its caption appears with it.
	]=]
	local right = boxAt(canvas, "Jumps", blocks.Jumps)
	local rightRows = HudLayout.Lines.Jumps
	local VALUES = HudLayout.VALUE_WIDTH
	local valueX = blocks.Jumps.W - VALUES
	local captionWidth = valueX - 6

	caption(right, "JumpsCaption", 0, captionWidth, rightRows.Jumps, "JUMPS", RIGHT)
	local jumps = readout(right, "Jumps", valueX, VALUES, rightRows.Jumps, UiTheme.HudBigValueSize, ORANGE, RIGHT)
	caption(right, "GainCaption", 0, captionWidth, rightRows.Gain, "GAIN", RIGHT)
	local gain = readout(right, "Gain", valueX, VALUES, rightRows.Gain, UiTheme.HudValueSize, WHITE, RIGHT)
	gain.TextTransparency = 0.25
	local chainCaption = caption(right, "ChainCaption", 0, captionWidth, rightRows.Chain, "", RIGHT)
	local chain = readout(right, "Chain", valueX, VALUES, rightRows.Chain, UiTheme.HudValueSize, ORANGE, RIGHT)

	--[=[
		THE CROSSHAIR, BECAUSE THE CURSOR IS HIDDEN AND THERE IS NO OTHER ONE.

		The camera locks the mouse and hides its icon, which is correct for a
		first-person game and leaves the player with nothing to aim with. The
		stock crosshair was never drawn -- GoldSrc draws its own -- so this is
		the piece of the reference that cannot be left out without removing
		the ability to play.

		Four frames, positioned from `Vgui.crosshair` around the centre of a
		box that covers their whole reach, and the gap grows with speed.
		GoldSrc's own crosshair is a thin green cross with a gap; this one is
		the HUD's white, because the interface has one palette.
	]=]
	local cross: { Frame } = {}
	local crossOrigin = boxAt(canvas, "Crosshair", blocks.Crosshair)
	crossOrigin.ZIndex = 6

	for index, arm in { "up", "down", "left", "right" } do
		local bar = Instance.new("Frame")
		bar.Name = "Cross_" .. arm
		bar.BackgroundColor3 = WHITE
		bar.BackgroundTransparency = 0.2
		bar.BorderSizePixel = 0
		bar.ZIndex = 6
		bar.Parent = crossOrigin
		cross[index] = bar
	end

	local self = (setmetatable({
		_gui = gui,
		_speed = speed,
		_peak = peak,
		_jumps = jumps,
		_gain = gain,
		_chain = chain,
		_chainCaption = chainCaption,
		_note = note,
		_rank = rank,
		_crossOrigin = crossOrigin,
		_cross = cross,
		_lastSpread = -1,
		_visible = false,
		_noteUntil = 0,
		_connection = nil,
	}, RunHudPanel) :: any) :: Internal

	self._connection = RunService.RenderStepped:Connect(function()
		if self._noteUntil <= 0 then
			return
		end
		if os.clock() >= self._noteUntil then
			self._noteUntil = 0
			self._note.Text = ""
		end
	end)

	gui.Parent = playerGui
	return self
end

function RunHudPanel.Set(self: Internal, reading: Speedometer.Reading)
	--[=[
		THE SPEED CHANGES COLOUR, AND ONLY THE SPEED.

		`band` already answers "is this a run or a bhop" for the speedometer's
		own use; here it decides whether the big number is at full ochre or at
		white. The jump count is never coloured: it is a count, not a
		measurement.
	]=]
	self._speed.Text = Speedometer.format(reading.Speed)
	self._speed.TextColor3 = if Speedometer.band(reading.Speed) == "fast" then WHITE else ORANGE

	self._peak.Text = Speedometer.formatPrecise(reading.Peak)
	self._jumps.Text = string.format("%d", reading.Jumps)
	self._gain.Text = Speedometer.formatGain(reading.LastJumpGain)
	self._gain.TextColor3 = if reading.LastJumpGain < 0 then ALERT elseif reading.LastJumpGain > 0 then GAIN else WHITE

	if reading.Chain >= 2 then
		self._chain.Text = string.format("x%d", reading.Chain)
		self._chainCaption.Text = "CHAIN"
	else
		self._chain.Text = ""
		self._chainCaption.Text = ""
	end

	self:_spread(reading.Speed)
end

-- An arm's length, and the widest gap that keeps the arm inside the box the
-- layout reserves for the crosshair.
local CROSS_LENGTH = 5
local CROSS_SPREAD = HudLayout.CROSSHAIR_REACH - CROSS_LENGTH - 1

--[=[
	THE CROSSHAIR OPENS WITH SPEED, AND ONLY WHEN THE NUMBER CHANGES.

	Recomputing four `UDim2`s every frame is four allocations the frame does not
	need: at 250 units the spread is the same pixel every time. So the value is
	compared against the last one that was drawn and the frames are left alone
	when the answer is the same.
]=]
---@param speed number engine units per second
function RunHudPanel._spread(self: Internal, speed: number)
	local spread = math.floor(math.clamp(speed / 90, 2, CROSS_SPREAD))
	if spread == self._lastSpread then
		return
	end
	self._lastSpread = spread

	-- The widest spread plus the arm's length is `HudLayout.CROSSHAIR_REACH`.
	local cross = Vgui.crosshair(spread, CROSS_LENGTH, 2)
	local arms = { cross.up, cross.down, cross.left, cross.right }
	for index, rect in arms do
		local bar = self._cross[index]
		if bar then
			bar.Position = UDim2.new(0.5, rect.X, 0.5, rect.Y)
			bar.Size = UDim2.fromOffset(math.max(1, rect.W), math.max(1, rect.H))
		end
	end
end

--[=[
	THE RANK LINE.

	Two states, and the second names the count: a player who has fallen twice
	should see two, because "I fell once" and "I fell ten times" is the
	difference between a near-miss and a map that is too hard.
]=]
function RunHudPanel.SetRanked(self: Internal, ranked: boolean, respawns: number)
	if ranked then
		self._rank.Text = "RANKED"
		self._rank.TextColor3 = WHITE
		self._rank.TextTransparency = 0.5
	else
		self._rank.Text = string.format("UNRANKED  %d FALLS", respawns)
		self._rank.TextColor3 = ALERT
		self._rank.TextTransparency = 0.05
	end
end

--- Show `text` for a moment, above the left readout. Used on a respawn and on
--- a finish -- the two moments the HUD changes what it is saying.
function RunHudPanel.Note(self: Internal, text: string)
	self._note.Text = text
	self._noteUntil = os.clock() + 2.5
end

function RunHudPanel.SetVisible(self: Internal, visible: boolean)
	self._visible = visible
	self._gui.Enabled = visible
end

function RunHudPanel.IsVisible(self: Internal): boolean
	return self._visible
end

function RunHudPanel.Destroy(self: Internal)
	if self._connection then
		self._connection:Disconnect()
		self._connection = nil
	end
	self._gui:Destroy()
end

return RunHudPanel

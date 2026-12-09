--!strict

--[=[

	THE RUN HUD, IN THE GOLDSRC GRAMMAR.

	    SPEED  497                       JUMPS   12
	    PEAK   512                       GAIN   +23
	                                     CHAIN   x4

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

	Every readout is anchored to a corner and positioned through `Vgui.corners`,
	so a window resize moves it, not a frame. Nothing here reacts to the value
	it draws -- a readout that grows with its number moves the player's eye
	every frame, which in a bhop game is every frame.

]=]

local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))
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
	what a one-pixel black shadow reproduces, and why the numbers in the
	reference have a crisp edge even over a white wall.

	`UIStroke` with `Contextual`/`Border` at 1.5 px is that shadow, drawn behind
	the glyphs rather than offset copies of them.
]=]
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local WHITE = UiTheme.color(UiTheme.Palette.InkBright)
local ALERT = UiTheme.color(UiTheme.Palette.Alert)
local GAIN = UiTheme.color(UiTheme.Palette.Gain)
local SHADOW = Color3.fromRGB(0, 0, 0)

local MONO = UiTheme.font(UiTheme.HudFont)

--- A shadow for a HUD label. Every number on this screen has one.
---@param parent Instance
local function shadow(parent: Instance)
	local stroke = Instance.new("UIStroke")
	stroke.Name = "Shadow"
	stroke.Color = SHADOW
	stroke.Thickness = 1.5
	stroke.Transparency = 0.25
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	stroke.Parent = parent
end

--[=[
	A HUD READOUT: A SMALL LABEL AND A BIG NUMBER, IN ONE ANCHORED COLUMN.

	The label is 11 px of `Ink`, the number 24 px of `HudOrange`. Both are laid
	out from `Vgui.corners`, so the readout is positioned from the screen edge
	and not from any other widget's height.
]=]
---@param parent Instance
---@param name string
---@param corner { Anchor: Vector2, Position: UDim2 }
---@param width number
---@param align Enum.TextXAlignment
---@return Frame
local function readout(parent: Instance, name: string, corner: { Anchor: Vector2, Position: UDim2 }, width: number, align: Enum.TextXAlignment): Frame
	local frame = Instance.new("Frame")
	frame.Name = name
	frame.AnchorPoint = corner.Anchor
	frame.Position = corner.Position
	frame.Size = UDim2.fromOffset(width, UiTheme.HudBigValueSize + UiTheme.HudLabelSize + 6)
	frame.BackgroundTransparency = 1
	frame.ZIndex = 4
	frame.Parent = parent

	-- The unit sits to the right of the number, on its baseline: appending it
	-- to the number would make the number's own width change as it grows.
	local unit = Instance.new("TextLabel")
	unit.Name = "Unit"
	unit.AnchorPoint = Vector2.new(0, 1)
	unit.Position = UDim2.new(0, 0, 1, -4)
	unit.Size = UDim2.fromOffset(width, UiTheme.HudLabelSize + 2)
	unit.BackgroundTransparency = 1
	unit.Font = MONO
	unit.TextSize = UiTheme.HudLabelSize
	unit.TextColor3 = WHITE
	unit.TextTransparency = 0.45
	unit.TextXAlignment = align
	unit.TextYAlignment = Enum.TextYAlignment.Bottom
	unit.Text = ""
	unit.ZIndex = 5
	unit.Parent = frame
	shadow(unit)

	return frame
end

--- A line of the readout: `LABEL    VALUE`, both monospace, the value in ochre.
---@param parent Instance
---@param name string
---@param y number
---@param width number
---@param size number
---@param colour Color3
---@param align Enum.TextXAlignment
---@return TextLabel
local function line(parent: Instance, name: string, y: number, width: number, size: number, colour: Color3, align: Enum.TextXAlignment): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.Position = UDim2.fromOffset(0, y)
	text.Size = UDim2.fromOffset(width, size + 4)
	text.BackgroundTransparency = 1
	text.Font = MONO
	text.TextSize = size
	text.TextColor3 = colour
	text.TextXAlignment = align
	text.TextYAlignment = Enum.TextYAlignment.Top
	text.Text = ""
	text.ZIndex = 5
	shadow(text)
	text.Parent = parent
	return text
end

function RunHudPanel.new(): RunHudPanel
	local playerGui, gui = UiRegistry.claim("GodlikeRunHud")
	assert(playerGui and gui, "RunHudPanel.new needs a PlayerGui")

	gui.DisplayOrder = 49
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false

	local place = Vgui.corners(UiTheme.HudMargin)

	--[=[
		THE LEFT READOUT: SPEED, THEN THE RUN'S OWN NUMBERS.

		Left-aligned against the screen edge, and the big number is the only
		thing in the group at `HudBigValueSize`.
	]=]
	local LEFT_WIDTH = 176
	local left = readout(gui, "Left", place.bottomLeft, LEFT_WIDTH, Enum.TextXAlignment.Left)

	local speed = line(left, "Speed", 0, LEFT_WIDTH, UiTheme.HudBigValueSize, ORANGE, Enum.TextXAlignment.Left)
	local peak = line(left, "Peak", UiTheme.HudBigValueSize + 3, LEFT_WIDTH, UiTheme.HudValueSize, WHITE, Enum.TextXAlignment.Left)
	peak.TextTransparency = 0.25

	--[=[
		THE RIGHT READOUT: JUMPS, GAIN, CHAIN.

		Right-aligned, because it is anchored to the right edge and a column of
		numbers that starts at a fixed offset from the edge would leave a gap
		that changes width with the digits. Three rows of the same height, and
		the chain only appears once there is one -- "x0" is a number that is
		wrong the moment it is drawn.
	]=]
	local RIGHT_WIDTH = 150
	local right = readout(gui, "Right", place.bottomRight, RIGHT_WIDTH, Enum.TextXAlignment.Right)

	local jumps = line(right, "Jumps", 0, RIGHT_WIDTH, UiTheme.HudBigValueSize, ORANGE, Enum.TextXAlignment.Right)
	local gain = line(right, "Gain", UiTheme.HudBigValueSize + 3, RIGHT_WIDTH, UiTheme.HudValueSize, WHITE, Enum.TextXAlignment.Right)
	gain.TextTransparency = 0.25
	local chain = line(right, "Chain", UiTheme.HudBigValueSize + 3 + UiTheme.HudValueSize + 3, RIGHT_WIDTH, UiTheme.HudValueSize, ORANGE, Enum.TextXAlignment.Right)

	-- The note sits above the left readout and fades on its own clock: the run
	-- can be finished, and a finished run has no clock to hang a message on.
	local note = Instance.new("TextLabel")
	note.Name = "Note"
	note.AnchorPoint = Vector2.new(0, 1)
	note.Position = UDim2.new(0, UiTheme.HudMargin, 1, -(UiTheme.HudMargin + UiTheme.HudBigValueSize + UiTheme.HudLabelSize + 18))
	note.Size = UDim2.fromOffset(LEFT_WIDTH + 120, UiTheme.HudLabelSize + 4)
	note.BackgroundTransparency = 1
	note.Font = MONO
	note.TextSize = UiTheme.HudLabelSize
	note.TextColor3 = WHITE
	note.TextTransparency = 0.15
	note.TextXAlignment = Enum.TextXAlignment.Left
	note.TextYAlignment = Enum.TextYAlignment.Bottom
	note.Text = ""
	note.ZIndex = 5
	shadow(note)
	note.Parent = gui

	-- The rank line sits under the speed number, outside the readout: it is a
	-- comment on the run, not a measurement of it.
	local rank = Instance.new("TextLabel")
	rank.Name = "Rank"
	rank.AnchorPoint = Vector2.new(0, 0)
	rank.Position = UDim2.new(0, UiTheme.HudMargin, 1, -UiTheme.HudMargin + 2)
	rank.Size = UDim2.fromOffset(LEFT_WIDTH + 80, UiTheme.HudLabelSize + 3)
	rank.BackgroundTransparency = 1
	rank.Font = MONO
	rank.TextSize = UiTheme.HudLabelSize
	rank.TextColor3 = WHITE
	rank.TextTransparency = 0.5
	rank.TextXAlignment = Enum.TextXAlignment.Left
	rank.ZIndex = 5
	shadow(rank)
	rank.Parent = gui

	--[=[
		THE CROSSHAIR, BECAUSE THE CURSOR IS HIDDEN AND THERE IS NO OTHER ONE.

		The camera locks the mouse and hides its icon, which is correct for a
		first-person game and leaves the player with nothing to aim with. The
		stock crosshair was never drawn -- GoldSrc draws its own -- so this is
		the piece of the reference that cannot be left out without removing
		the ability to play.

		Four frames, positioned from `Vgui.crosshair`, and the gap grows with
		speed. GoldSrc's own crosshair is a thin green cross with a gap; this
		one is the HUD's white, because the interface has one palette.
	]=]
	local cross: { Frame } = {}
	local crossOrigin = Instance.new("Frame")
	crossOrigin.Name = "Crosshair"
	crossOrigin.AnchorPoint = Vector2.new(0.5, 0.5)
	crossOrigin.Position = UDim2.fromScale(0.5, 0.5)
	crossOrigin.Size = UDim2.fromOffset(2, 2)
	crossOrigin.BackgroundTransparency = 1
	crossOrigin.ZIndex = 6
	crossOrigin.Parent = gui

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
	self._speed.Text = string.format("SPEED  %s", Speedometer.format(reading.Speed))
	self._speed.TextColor3 = if Speedometer.band(reading.Speed) == "fast" then WHITE else ORANGE
	self._speed.TextSize = UiTheme.HudBigValueSize

	self._peak.Text = string.format("PEAK   %s", Speedometer.formatPrecise(reading.Peak))
	self._jumps.Text = string.format("JUMPS  %d", reading.Jumps)
	self._gain.Text = string.format("GAIN   %s", Speedometer.formatGain(reading.LastJumpGain))
	self._gain.TextColor3 = if reading.LastJumpGain < 0 then ALERT elseif reading.LastJumpGain > 0 then GAIN else WHITE

	if reading.Chain >= 2 then
		self._chain.Text = string.format("CHAIN  x%d", reading.Chain)
	else
		self._chain.Text = ""
	end

	self:_spread(reading.Speed)
end

--[=[
	THE CROSSHAIR OPENS WITH SPEED, AND ONLY WHEN THE NUMBER CHANGES.

	Recomputing four `UDim2`s every frame is four allocations the frame does not
	need: at 250 units the spread is the same pixel every time. So the value is
	compared against the last one that was drawn and the frames are left alone
	when the answer is the same.
]=]
---@param speed number engine units per second
function RunHudPanel._spread(self: Internal, speed: number)
	local spread = math.floor(math.clamp(speed / 90, 2, 10))
	if spread == self._lastSpread then
		return
	end
	self._lastSpread = spread

	local cross = Vgui.crosshair(spread, 5, 2)
	local arms = { cross.up, cross.down, cross.left, cross.right }
	for index, rect in arms do
		local bar = self._cross[index]
		if bar then
			bar.Position = UDim2.fromOffset(rect.X, rect.Y)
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

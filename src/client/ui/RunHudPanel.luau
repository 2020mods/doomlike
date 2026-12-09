--!strict

--[=[
	THE RUN HUD, IN THE GOLDSRC GRAMMAR.

	Two boxes in the bottom corners and nothing else, because that is what
	Counter-Strike 1.6 puts on screen while a player is moving:

	    [ SPEED 497 ]                                    [ JUMPS 12 ]
	    [ PEAK  512 ]                                    [ GAIN +23 ]
	                                                     [ CHAIN  x4 ]

	WHY IT WAS REWRITTEN.

	The previous HUD put a 46 px number on bare background with a unit label
	beside it and a rank line underneath. On a grey map against a bright sky it
	was legible; on a screenshot of a real play-test it was not. A number drawn
	directly on the world has no edge, so its contrast is whatever the world
	happens to be behind it at that instant -- and the world moves.

	The GoldSrc answer is not a shadow, it is a BOX: a fill dark enough to read
	orange on, and a one-pixel light edge. That is why every CS 1.6 screenshot
	is readable at any resolution, and it is what this widget now does.

	WHY SPEED IS THE BIG NUMBER AND JUMPS IS NOT.

	In CS the big number is the one you spend ammunition on. In a bhop game the
	big number is the speed -- it is the thing being optimised and the thing the
	player is watching instead of the map. Jumps, chain and gain are secondary,
	so they are at label size in the same box, in the same grammar as health and
	armour in the reference.

	WHY IT DOES NOT MOVE.

	Every box is anchored to a corner and positioned through `Vgui.corners`, so
	a window resize moves it, not a frame. Nothing here reacts to the value it
	draws -- a box that grows with its number moves the player's eye every time
	the number changes, which in a bhop game is every frame.
]=]

local Players = game:GetService("Players")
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
	-- A one-shot line above the left box: "back to Checkpoint02 ...".
	Note: (self: RunHudPanel, text: string) -> (),
	-- The rank line, under the left box: "RANKED" or "UNRANKED -- 2 RESPAWNS".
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

local MARGIN = 22
local LEFT_WIDTH = 210
local RIGHT_WIDTH = 170
local BOX_LEFT_HEIGHT = 84
local BOX_RIGHT_HEIGHT = 84

-- The HUD is one colour plus white, drawn on the panel fill from UiTheme. The
-- only other colour is the warning red, used for exactly one thing: a negative
-- jump gain, which is the only number in this HUD that means "you lost".
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local WHITE = UiTheme.color(UiTheme.Palette.Ink)
local ALERT = UiTheme.color(UiTheme.Palette.Alert)
local PANEL = UiTheme.color(UiTheme.Palette.HudPanel)
local EDGE = UiTheme.color(UiTheme.Palette.Edge)

local MONO = UiTheme.font(UiTheme.HudFont)

--[=[
	A HUD BOX.

	The fill, its one-pixel edge, and a `UIListLayout`-free column of labels.
	Built by hand rather than with a layout object: the row offsets are fixed by
	the design, and a layout that recomputes them every frame is a layout that
	can disagree with the padding after a font change.

	Two frames, not five: the edge is one frame larger and sits behind the fill.
	That is the whole trick that makes a GoldSrc box readable on any background
	without a shadow or a gradient.
]=]
---@param parent Instance
---@param name string
---@param corner { Anchor: Vector2, Position: UDim2 }
---@param width number
---@param height number
---@return Frame, Frame
local function box(parent: Instance, name: string, corner: { Anchor: Vector2, Position: UDim2 }, width: number, height: number): (Frame, Frame)
	local edge = Instance.new("Frame")
	edge.Name = name .. "Edge"
	edge.AnchorPoint = corner.Anchor
	edge.Position = corner.Position
	edge.Size = UDim2.fromOffset(width, height)
	edge.BackgroundColor3 = EDGE
	edge.BackgroundTransparency = UiTheme.Palette.EdgeAlpha
	edge.BorderSizePixel = 0
	edge.ZIndex = 2
	edge.Parent = parent

	local fill = Instance.new("Frame")
	fill.Name = name
	fill.AnchorPoint = corner.Anchor
	fill.Position = corner.Position
	fill.Size = UDim2.fromOffset(width - 2, height - 2)
	fill.BackgroundColor3 = PANEL
	fill.BackgroundTransparency = UiTheme.Palette.HudPanelAlpha
	fill.BorderSizePixel = 0
	fill.ZIndex = 3
	fill.Parent = parent

	return edge, fill
end

--- A HUD label: no background, monospace, left aligned, clipped to its row.
---@param parent Instance
---@param name string
---@param position UDim2
---@param size UDim2
---@param textSize number
---@param color Color3
---@param zIndex number
---@return TextLabel
local function label(parent: Instance, name: string, position: UDim2, size: UDim2, textSize: number, color: Color3, zIndex: number): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.Position = position
	text.Size = size
	text.BackgroundTransparency = 1
	text.Font = MONO
	text.TextSize = textSize
	text.TextColor3 = color
	text.TextXAlignment = Enum.TextXAlignment.Left
	text.TextYAlignment = Enum.TextYAlignment.Top
	text.Text = ""
	text.ZIndex = zIndex
	text.Parent = parent
	return text
end

function RunHudPanel.new(): RunHudPanel
	local playerGui, gui = UiRegistry.claim("GodlikeRunHud")
	assert(playerGui and gui, "RunHudPanel.new needs a PlayerGui")

	gui.DisplayOrder = 49
	gui.ResetOnSpawn = false
	gui.Enabled = false

	local place = Vgui.corners(MARGIN)
	local pad = UiTheme.HudPadding

	--[=[
		THE LEFT BOX: SPEED, THEN PEAK, THEN THE RANK LINE.

		The speed is at `HudBigValueSize` and the unit is a second, smaller
		label to its right on the same baseline -- appending " U/S" to the
		number would make the number's own width change as it grows, which is
		the jitter the monospace decision exists to avoid.
	]=]
	local _, left = box(gui, "LeftBox", place.bottomLeft, LEFT_WIDTH, BOX_LEFT_HEIGHT)

	local speed = label(left, "Speed", UDim2.fromOffset(pad, pad - 4), UDim2.fromOffset(150, UiTheme.HudBigValueSize + 8), UiTheme.HudBigValueSize, ORANGE, 4)
	local speedUnit = label(left, "SpeedUnit", UDim2.fromOffset(pad + 104, pad + 8), UDim2.fromOffset(60, 14), UiTheme.HudLabelSize, WHITE, 4)
	speedUnit.Text = "U/S"
	speedUnit.TextTransparency = 0.35

	local peak = label(left, "Peak", UDim2.fromOffset(pad, pad + UiTheme.HudBigValueSize + 4), UDim2.fromOffset(LEFT_WIDTH - pad * 2, 16), UiTheme.HudValueSize, WHITE, 4)
	peak.TextTransparency = 0.15

	--[=[
		THE RIGHT BOX: JUMPS, GAIN, CHAIN.

		Three rows of the same height, and the chain only appears once there is
		one -- an "x0" is a number that is wrong the moment it is drawn.
	]=]
	local _, right = box(gui, "RightBox", place.bottomRight, RIGHT_WIDTH, BOX_RIGHT_HEIGHT)
	local jumps = label(right, "Jumps", UDim2.fromOffset(pad, pad - 2), UDim2.fromOffset(RIGHT_WIDTH - pad * 2, 18), UiTheme.HudValueSize, WHITE, 4)
	local gain = label(right, "Gain", UDim2.fromOffset(pad, pad + 20), UDim2.fromOffset(RIGHT_WIDTH - pad * 2, 18), UiTheme.HudValueSize, WHITE, 4)
	local chain = label(right, "Chain", UDim2.fromOffset(pad, pad + 42), UDim2.fromOffset(RIGHT_WIDTH - pad * 2, 18), UiTheme.HudValueSize, ORANGE, 4)

	-- The note sits above the left box, on the panel's own fill so a long line
	-- is still readable over a bright wall.
	local note = label(gui, "Note", UDim2.new(0, MARGIN, 1, -MARGIN - BOX_LEFT_HEIGHT - 22), UDim2.fromOffset(LEFT_WIDTH + 40, 16), UiTheme.HudLabelSize, WHITE, 4)
	note.TextTransparency = 0.2

	--[=[
		THE CROSSHAIR, BECAUSE THE CURSOR IS HIDDEN AND THERE IS NO OTHER ONE.

		The camera locks the mouse and hides its icon, which is correct for a
		first-person game and leaves the player with nothing to aim with. The
		stock crosshair was never drawn -- GoldSrc draws its own -- so this is
		the piece of the reference that cannot be left out without removing
		the ability to play.

		Four frames, positioned from `Vgui.crosshair`, and the gap grows with
		speed: a crosshair that opens when you move is the cheapest possible
		confirmation that the movement is doing something, and it is a
		GoldSrc behaviour (the dynamic crosshair) rather than an invention.

		It is parented to this ScreenGui rather than to a new one, because the
		HUD is already drawn at the front and the crosshair must go with it
		when the HUD is off in the menu.
	]=]
	local cross: { Frame } = {}
	local crossOrigin = Instance.new("Frame")
	crossOrigin.Name = "Crosshair"
	crossOrigin.AnchorPoint = Vector2.new(0.5, 0.5)
	crossOrigin.Position = UDim2.fromScale(0.5, 0.5)
	crossOrigin.Size = UDim2.fromOffset(0, 0)
	crossOrigin.BackgroundTransparency = 1
	crossOrigin.ZIndex = 6
	crossOrigin.Parent = gui

	for index, arm in { "up", "down", "left", "right" } do
		local bar = Instance.new("Frame")
		bar.Name = "Cross_" .. arm
		bar.BackgroundColor3 = WHITE
		bar.BackgroundTransparency = 0.25
		bar.BorderSizePixel = 0
		bar.ZIndex = 6
		bar.Parent = crossOrigin
		cross[index] = bar
	end
	-- The rank line sits under the left box, outside the fill: it is a comment
	-- on the run, not a measurement of it.
	local rank = label(gui, "Rank", UDim2.new(0, MARGIN, 1, -MARGIN + 4), UDim2.fromOffset(LEFT_WIDTH + 60, 14), UiTheme.HudLabelSize, WHITE, 4)
	rank.TextTransparency = 0.55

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

	--[=[
		A NOTE FADES ON ITS OWN CLOCK, NOT ON THE RUN'S.

		The run can be finished, and a finished run has no clock to hang a
		message on. The same reason TimerPanel flashes here rather than in
		RunCore.
	]=]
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
		own use; here it decides whether the big number is at full ochre or
		slightly hotter. The jump count is never coloured: it is a count, not a
		measurement.
	]=]
	self._speed.Text = Speedometer.format(reading.Speed)
	self._speed.TextColor3 = if Speedometer.band(reading.Speed) == "fast" then WHITE else ORANGE

	self._peak.Text = string.format("PEAK %s", Speedometer.formatPrecise(reading.Peak))
	self._jumps.Text = string.format("JUMPS %d", reading.Jumps)
	self._gain.Text = string.format("GAIN %s", Speedometer.formatGain(reading.LastJumpGain))
	self._gain.TextColor3 = if reading.LastJumpGain < 0 then ALERT else WHITE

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
	when the answer is the same -- which, in a bhop run, is most frames near the
	top of a chain and none of them at the start.
]=]
---@param speed number engine units per second
function RunHudPanel._spread(self: Internal, speed: number)
	local spread = math.floor(math.clamp(speed / 90, 2, 10))
	if spread == self._lastSpread then
		return
	end
	self._lastSpread = spread

	local cross = Vgui.crosshair(spread, 5, 2)
	local half = self._crossOrigin
	half.Size = UDim2.fromOffset(2, 2)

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
		self._rank.TextTransparency = 0.55
	else
		self._rank.Text = string.format("UNRANKED -- %d RESPAWNS", respawns)
		self._rank.TextColor3 = ALERT
		self._rank.TextTransparency = 0.15
	end
end

--- Show `text` for a moment, above the left box. Used on a respawn and on a
--- finish -- the two moments the HUD changes what it is saying.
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

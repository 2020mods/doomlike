--!strict

--[=[

	THE RUN HUD: SPEED, JUMPS, GAIN, CHAIN.

	Four numbers in the corner a KZ player already looks at, in the style of
	the rest of the place: white on nothing, no frames, no background, no
	icons. The number is the interface.

	WHY THE BOTTOM-LEFT CORNER.

	The timer is top centre, the leaderboard toggle is Tab, the settings panel
	is the centre of the screen when it is up. The bottom-left corner is
	empty in all three of those, and it is where a CS HUD puts the speed --
	somewhere you can read it without moving your eyes off the crosshair.

	WHY IT IS NOT PART OF TimerPanel.

	Two lifetimes, again. The timer exists while a run does and its job is one
	number that stops; the speedometer runs the whole time the player is in a
	map, including after a finish, because a player who just set a time wants
	to look at their peak. Merging them would mean the peak disappears with
	the clock.

	WHY THE FORMER IS DRAWN IN A MONOSPACE FONT.

	The rest of the UI is set in the theme's sans. A speed that changes every
	frame in a proportional font jitters sideways, because "111" and "888"
	have different widths -- and a number that moves while you are looking at
	it reads as a bug. The digits are monospace and the labels are not.

	WHY EVERY LABEL IS UPPERCASE AND SHORT.

	The reference interface has no lowercase captions anywhere, and a HUD is
	read at a glance: SPEED, JUMPS, PEAK. Three words.

]=]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Speedometer = require(Shared:WaitForChild("maps"):WaitForChild("Speedometer"))

export type RunHudPanel = {
	-- Replace the reading the widget draws. The service calls this once per
	-- frame with what Speedometer says; the widget never measures anything.
	Set: (self: RunHudPanel, reading: Speedometer.Reading) -> (),
	-- A one-shot line under the numbers: "back to Checkpoint02 ...".
	Note: (self: RunHudPanel, text: string) -> (),
	-- The rank line under the numbers: "RANKED" or "RESPAWNS 2 -- UNRANKED".
	SetRanked: (self: RunHudPanel, ranked: boolean, respawns: number) -> (),
	SetVisible: (self: RunHudPanel, visible: boolean) -> (),
	IsVisible: (self: RunHudPanel) -> boolean,
	Destroy: (self: RunHudPanel) -> (),
}

type Internal = RunHudPanel & {
	_gui: ScreenGui,
	_speed: TextLabel,
	_speedUnit: TextLabel,
	_peak: TextLabel,
	_jumps: TextLabel,
	_gain: TextLabel,
	_note: TextLabel,
	_rank: TextLabel,
	_visible: boolean,
	_noteUntil: number,
	_connection: RBXScriptConnection?,
}

local RunHudPanel = {}
RunHudPanel.__index = RunHudPanel

local WIDTH = 250
local HEIGHT = 104
local MARGIN = 20

-- The look comes from the theme, like every other screen. Two colours are
-- local because the theme has no name for them: the band tint is a property
-- of a speed, and the dim line is the note's own fade.
local COLORS = {
	text = UiTheme.color(UiTheme.Palette.Ink),
	dim = UiTheme.color(UiTheme.Palette.InkDim),
	faint = UiTheme.color(UiTheme.Palette.InkFaint),
	run = UiTheme.color(UiTheme.Palette.Ink),
	fast = UiTheme.color(UiTheme.Palette.Accent),
}

local SANS = Enum.Font[UiTheme.Font]
local MONO = Enum.Font.Code

--- A label in the HUD's grammar: no background, left aligned, given size.
---@param parent Instance
---@param name string
---@param position UDim2
---@param size UDim2
---@param textSize number
---@param color Color3
---@param font Enum.Font
---@return TextLabel
local function label(parent: Instance, name: string, position: UDim2, size: UDim2, textSize: number, color: Color3, font: Enum.Font): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.Position = position
	text.Size = size
	text.BackgroundTransparency = 1
	text.Font = font
	text.TextSize = textSize
	text.TextColor3 = color
	text.TextXAlignment = Enum.TextXAlignment.Left
	text.TextYAlignment = Enum.TextYAlignment.Top
	text.Text = ""
	text.Parent = parent
	return text
end

function RunHudPanel.new(): RunHudPanel
	local playerGui, gui = UiRegistry.claim("GodlikeRunHud")
	assert(playerGui and gui, "RunHudPanel.new needs a PlayerGui")

	gui.DisplayOrder = 49
	gui.ResetOnSpawn = false
	gui.Enabled = false

	local frame = Instance.new("Frame")
	frame.Name = "Hud"
	frame.AnchorPoint = Vector2.new(0, 1)
	frame.Position = UDim2.new(0, MARGIN, 1, -MARGIN)
	frame.Size = UDim2.fromOffset(WIDTH, HEIGHT)
	frame.BackgroundTransparency = 1
	frame.Parent = gui

	--[=[
		THE SPEED IS THE ONLY BIG NUMBER, AND IT SITS ON A BASELINE.
		Two labels: the number, and the unit beside it at label size. A single
		label with " u/s" appended would push the number left as it grows and
		shrink, which is the jitter the whole monospace decision exists to
		avoid.
	]=]
	local speed = label(frame, "Speed", UDim2.fromOffset(0, 0), UDim2.fromOffset(150, 52), 46, COLORS.text, MONO)
	local speedUnit = label(frame, "SpeedUnit", UDim2.fromOffset(152, 28), UDim2.fromOffset(90, 20), 15, COLORS.dim, SANS)
	speedUnit.Text = "U/S"

	local peak = label(frame, "Peak", UDim2.fromOffset(0, 52), UDim2.fromOffset(120, 18), 15, COLORS.dim, MONO)
	local jumps = label(frame, "Jumps", UDim2.fromOffset(0, 72), UDim2.fromOffset(120, 18), 15, COLORS.dim, MONO)
	local gain = label(frame, "Gain", UDim2.fromOffset(122, 72), UDim2.fromOffset(120, 18), 15, COLORS.dim, MONO)
	local note = label(frame, "Note", UDim2.fromOffset(0, 90), UDim2.fromOffset(WIDTH, 14), 13, COLORS.faint, SANS)
	--[=[
		THE RANK SITS UNDER THE NUMBERS AND IS THE ONLY WORD, NOT A BADGE.

		The reference interface has no badges. "UNRANKED" in the same faint
		type as the rest of the secondary lines is enough to tell a player
		their time will not count, and it is the same grammar as "PEAK".
	]=]
	local rank = label(frame, "Rank", UDim2.fromOffset(0, 56), UDim2.fromOffset(WIDTH, 14), 13, COLORS.faint, SANS)

	local self = (setmetatable({
		_gui = gui,
		_speed = speed,
		_speedUnit = speedUnit,
		_peak = peak,
		_jumps = jumps,
		_gain = gain,
		_note = note,
		_rank = rank,
		_visible = false,
		_noteUntil = 0,
		_connection = nil,
	}, RunHudPanel) :: any) :: Internal

	--[=[
		A NOTE FADES ON ITS OWN CLOCK, NOT ON THE RUN'S.
		The run can be finished, and a finished run has no clock of its own to
		hang a message on. This is the same reason TimerPanel flashes here
		rather than in RunCore.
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
	self._speed.Text = Speedometer.format(reading.Speed)

	local band = Speedometer.band(reading.Speed)
	self._speed.TextColor3 = if band == "fast" then COLORS.fast else COLORS.run

	self._peak.Text = string.format("PEAK %s", Speedometer.formatPrecise(reading.Peak))
	self._jumps.Text = string.format("JUMPS %d", reading.Jumps)
	self._gain.Text = string.format("GAIN %s", Speedometer.formatGain(reading.LastJumpGain))
	self._gain.TextColor3 = if reading.LastJumpGain < 0 then COLORS.faint else COLORS.dim
	if reading.Chain >= 2 then
		self._jumps.Text = string.format("JUMPS %d  x%d", reading.Jumps, reading.Chain)
	else
		self._jumps.Text = string.format("JUMPS %d", reading.Jumps)
	end
end

--[=[
	THE RANK LINE.

	Two states, and the second names the count: a player who has fallen twice
	should see two, because the difference between "I fell once" and "I fell
	ten times" is the difference between a near-miss and a bad map -- and the
	scoreboard only cares that it is not zero.
]=]

function RunHudPanel.SetRanked(self: Internal, ranked: boolean, respawns: number)
	if ranked then
		self._rank.Text = "RANKED"
		self._rank.TextColor3 = COLORS.dim
	else
		self._rank.Text = string.format("UNRANKED  --  %d RESPAWNS", respawns)
		self._rank.TextColor3 = COLORS.faint
	end
end

--- Show `text` for a moment, under the numbers. Used on a respawn and on a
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

--!strict

--[=[
	THE RUN TIMER, ON SCREEN.

	One number in the top centre -- the run's total -- and the splits under it
	once there are any. That is the whole widget: the run core does the
	arithmetic and this draws the result, so the two can never disagree about
	what a split is.

	WHY A SEPARATE WIDGET AND NOT PART OF THE HUD.

	The HUD is a debug instrument behind F3 that reads the movement stack. This
	is the instrument the PLAYER watches, it is on all the time while a map is
	running, and it has to survive the HUD being off. Two lifetimes, two
	widgets.

	WHY IT CLAIMS A GUI NAME.

	Every screen here claims a name first (UiRegistry), because the alternative
	is the bug that produced four copies of the main menu: each module decides
	on its own that it may create a screen, and a second bootstrap run adds a
	second one. The registry destroys the old one before returning.

	WHAT IT DELIBERATELY DOES NOT DO

	It does not read the clock on its own schedule to "keep fresh". The service
	that owns the run calls `SetText` once per frame while a run is live, and
	the widget only appears and disappears. A widget with its own timer is a
	second clock, and two clocks drift.
]=]

local RunService = game:GetService("RunService")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))

export type Timer = {
	SetVisible: (self: Timer, visible: boolean) -> (),
	IsVisible: (self: Timer) -> boolean,
	SetTotal: (self: Timer, text: string) -> (),
	SetSplits: (self: Timer, lines: { string }) -> (),
	Flash: (self: Timer) -> (),
	Destroy: (self: Timer) -> (),
}

type InternalTimer = Timer & {
	_gui: ScreenGui,
	_total: TextLabel,
	_splits: TextLabel,
	_visible: boolean,
	_destroyed: boolean,
	_flashUntil: number,
	_connections: { RBXScriptConnection },
}

local TimerPanel = {}
TimerPanel.__index = TimerPanel

--[=[
	THE COLOURS COME FROM THE THEME, NOT FROM HERE.

	The previous version had its own three colours -- a blue-white, a grey and
	an amber -- which were close to the theme's and not equal to it. On screen
	that reads as "the timer is a different kind of thing from the HUD", which
	is the opposite of what a HUD is for.

	Timing type is ochre; the splits are ochre at lower weight; a flash is the
	alert red, which is the only moment this widget raises its voice.
]=]
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local WHITE = UiTheme.color(UiTheme.Palette.Ink)
local ALERT = UiTheme.color(UiTheme.Palette.Alert)
local PANEL = UiTheme.color(UiTheme.Palette.HudPanel)
local EDGE = UiTheme.color(UiTheme.Palette.Edge)

local COLORS = {
	text = ORANGE,
	dim = WHITE,
	accent = ALERT,
}

function TimerPanel.new(): Timer
	local playerGui, gui = UiRegistry.claim("GodlikeRunTimer")
	assert(playerGui and gui, "TimerPanel.new needs a PlayerGui")

	gui.DisplayOrder = 50
	gui.ResetOnSpawn = false
	gui.Enabled = false

	--[=[
		THE PANEL IS A FILL WITH A ONE-PIXEL EDGE, AS EVERY HUD BOX IS.

		The previous version drew the timer on bare background at 28 px. At the
		top centre of a bright sky that is the least readable place on the
		screen, which is exactly where it has to go: the reference puts the
		round timer there and a parkour run clock is the same object.

		The box is 232 px wide because the longest line the widget can draw is
		`00:00.00 TOTAL` at `HudBigValueSize`, and the width is fixed rather
		than automatic so the box does not twitch as the seconds roll.
	]=]
	local edge = Instance.new("Frame")
	edge.Name = "PanelEdge"
	edge.AnchorPoint = Vector2.new(0.5, 0)
	edge.Position = UDim2.new(0.5, 0, 0, 16)
	edge.Size = UDim2.fromOffset(232, 62)
	edge.BackgroundColor3 = EDGE
	edge.BackgroundTransparency = UiTheme.Palette.EdgeAlpha
	edge.BorderSizePixel = 0
	edge.Parent = gui

	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.AnchorPoint = Vector2.new(0.5, 0)
	frame.Position = UDim2.new(0.5, 0, 0, 17)
	frame.Size = UDim2.fromOffset(230, 60)
	frame.BackgroundColor3 = PANEL
	frame.BackgroundTransparency = UiTheme.Palette.HudPanelAlpha
	frame.BorderSizePixel = 0
	frame.Parent = gui

	local total = Instance.new("TextLabel")
	total.Name = "Total"
	total.AnchorPoint = Vector2.new(0.5, 0)
	total.Position = UDim2.new(0.5, 0, 0, 0)
	total.Size = UDim2.new(1, 0, 0, 36)
	total.BackgroundTransparency = 1
	total.Font = UiTheme.font(UiTheme.HudFont)
	total.TextSize = 30
	total.TextColor3 = COLORS.text
	total.Text = "00:00.00"
	total.Parent = frame

	--[=[
		THE SPLITS ARE THE SECOND LINE AND THEY DO NOT MOVE THE FIRST.

		One label, newline-joined, top-aligned inside a fixed 22 px strip. The
		panel is tall enough for the total plus one line of splits and no more:
		a list that grows the panel would resize the timer box mid-run, which
		is the same reason the HUD boxes are fixed.
	]=]
	local splits = Instance.new("TextLabel")
	splits.Name = "Splits"
	splits.AnchorPoint = Vector2.new(0.5, 0)
	splits.Position = UDim2.new(0.5, 0, 0, 36)
	splits.Size = UDim2.new(1, -12, 0, 22)
	splits.BackgroundTransparency = 1
	splits.Font = UiTheme.font(UiTheme.HudFont)
	splits.TextSize = 14
	splits.TextColor3 = COLORS.dim
	splits.TextTransparency = 0.25
	splits.Text = ""
	splits.TextXAlignment = Enum.TextXAlignment.Center
	splits.TextYAlignment = Enum.TextYAlignment.Top
	splits.Parent = frame

	local self = (setmetatable({
		_gui = gui,
		_total = total,
		_splits = splits,
		_visible = false,
		_destroyed = false,
		_flashUntil = 0,
		_connections = {},
	}, TimerPanel) :: any) :: InternalTimer

	--[=[
		THE FLASH IS DRIVEN HERE AND NOT BY RUN CORE.

		Finishing a map is the one moment this widget should be noticed, and
		"noticed" is a colour over time -- a thing that needs a clock the run
		does not own, because the run is already over by then.
	]=]
	table.insert(
		self._connections,
		RunService.RenderStepped:Connect(function()
			if self._flashUntil <= 0 then
				return
			end
			local now = os.clock()
			if now >= self._flashUntil then
				self._flashUntil = 0
				self._total.TextColor3 = COLORS.text
			else
				-- Half-second pulse at 4 Hz, ending on the normal colour.
				local phase = math.floor(now * 8) % 2 == 0
				self._total.TextColor3 = if phase then COLORS.accent else COLORS.text
			end
		end)
	)

	gui.Parent = playerGui
	return self
end

function TimerPanel.SetVisible(self: InternalTimer, visible: boolean)
	self._visible = visible
	self._gui.Enabled = visible
end

function TimerPanel.IsVisible(self: InternalTimer): boolean
	return self._visible
end

function TimerPanel.SetTotal(self: InternalTimer, text: string)
	self._total.Text = text
end

function TimerPanel.SetSplits(self: InternalTimer, lines: { string })
	self._splits.Text = table.concat(lines, "\n")
end

--- Draw attention to the total for one second. Used on the finish.
function TimerPanel.Flash(self: InternalTimer)
	self._flashUntil = os.clock() + 1
end

function TimerPanel.Destroy(self: InternalTimer)
	if self._destroyed then
		return
	end
	self._destroyed = true
	for _, connection in self._connections do
		connection:Disconnect()
	end
	table.clear(self._connections)
	self._gui:Destroy()
end

return TimerPanel

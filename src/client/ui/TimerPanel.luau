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

	A BAR, BECAUSE CS 1.6 HAS ONE UNDER ITS ROUND TIMER.

	The reference puts the round clock at the top centre with a thin ochre
	progress bar beneath it. A run timer is the same object -- a countdown you
	glance at -- so it gets the same bar, filled by how much of the best run
	has elapsed. The bar is not a second number: it is the number, read without
	reading.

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
local HudLayout = require(Shared:WaitForChild("config"):WaitForChild("HudLayout"))

export type Timer = {
	SetVisible: (self: Timer, visible: boolean) -> (),
	IsVisible: (self: Timer) -> boolean,
	SetTotal: (self: Timer, text: string) -> (),
	SetSplits: (self: Timer, lines: { string }) -> (),
	-- How much of the reference run has elapsed, 0..1. Drives the bar.
	SetProgress: (self: Timer, fraction: number) -> (),
	Flash: (self: Timer) -> (),
	Destroy: (self: Timer) -> (),
}

type InternalTimer = Timer & {
	_gui: ScreenGui,
	_total: TextLabel,
	_splits: TextLabel,
	_progress: Frame,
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
		ONE BOX AT THE TOP CENTRE, FROM THE SHARED LAYOUT.

		The total, the bar and the splits are rows of a single box whose
		place and size are `HudLayout.Blocks.Clock`. The total used to be a
		label the full width of the screen and the splits one that was 40 px
		tall whatever it held, so what the clock covered was whatever its
		text happened to reach.
	]=]
	local canvas = UiRegistry.canvas(gui)
	local rows = HudLayout.Lines.Clock
	local clock = Instance.new("Frame")
	clock.Name = "Clock"
	clock.BackgroundTransparency = 1
	clock.BorderSizePixel = 0
	clock.ZIndex = 4
	HudLayout.place(clock, HudLayout.Blocks.Clock)
	clock.Parent = canvas

	--[=[
		THE CLOCK IS TYPE OVER THE WORLD, NOT A PANEL.

		The reference's round timer has no fill behind it: it is ochre digits at
		the top centre with a thin bar under them, drawn straight onto the
		scene. An earlier version of this widget wrapped the clock in a filled
		232 x 62 box, which read as a dialog that happened to contain a time.
	]=]
	local total = Instance.new("TextLabel")
	total.Name = "Total"
	total.Position = UDim2.fromOffset(0, rows.Total.Y)
	total.Size = UDim2.new(1, 0, 0, rows.Total.H)
	total.BackgroundTransparency = 1
	total.Font = UiTheme.font(UiTheme.HudFont)
	total.TextSize = rows.Total.Size
	total.TextColor3 = COLORS.text
	total.TextXAlignment = Enum.TextXAlignment.Center
	total.TextYAlignment = Enum.TextYAlignment.Top
	total.Text = "00:00.00"
	total.ZIndex = 5
	total.Parent = clock

	-- The same one-pixel shadow every HUD number has: the clock sits over the
	-- brightest part of most skies, which is where a shadow is load-bearing.
	local stroke = Instance.new("UIStroke")
	stroke.Name = "Shadow"
	stroke.Color = Color3.fromRGB(0, 0, 0)
	stroke.Thickness = 1.5
	stroke.Transparency = 0.25
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	stroke.Parent = total

	--[=[
		THE BAR IS A TRACK AND A FILL.

		The track is the edge colour at low weight; the fill is the HUD ochre
		and its width is the fraction `SetProgress` is given. Two frames, not a
		slider: a `Frame` whose `Size.X.Scale` is set is the cheapest thing that
		can show a ratio, and it cannot be interacted with by accident.
	]=]
	local track = Instance.new("Frame")
	track.Name = "Track"
	track.Position = UDim2.fromOffset(0, rows.Track.Y)
	track.Size = UDim2.new(1, 0, 0, rows.Track.H)
	track.BackgroundColor3 = EDGE
	track.BackgroundTransparency = 0.55
	track.BorderSizePixel = 0
	track.ZIndex = 4
	track.Parent = clock

	local fill = Instance.new("Frame")
	fill.Name = "Progress"
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = COLORS.text
	fill.BackgroundTransparency = 0.1
	fill.BorderSizePixel = 0
	fill.ZIndex = 5
	fill.Parent = track

	--[=[
		THE SPLITS ARE THE SECOND LINE AND THEY DO NOT MOVE THE FIRST.

		One label, newline-joined, top-aligned under the bar. A list that grew
		the layout would move the clock mid-run, which is the same reason the
		HUD readouts are fixed.
	]=]
	local splits = Instance.new("TextLabel")
	splits.Name = "Splits"
	splits.Position = UDim2.fromOffset(0, rows.Splits.Y)
	splits.Size = UDim2.new(1, 0, 0, rows.Splits.H)
	splits.BackgroundTransparency = 1
	splits.Font = UiTheme.font(UiTheme.HudFont)
	splits.TextSize = rows.Splits.Size
	splits.TextColor3 = COLORS.dim
	splits.TextTransparency = 0.35
	splits.Text = ""
	splits.TextXAlignment = Enum.TextXAlignment.Center
	splits.TextYAlignment = Enum.TextYAlignment.Top
	splits.ZIndex = 5
	splits.Parent = clock
	local splitStroke = Instance.new("UIStroke")
	splitStroke.Name = "Shadow"
	splitStroke.Color = Color3.fromRGB(0, 0, 0)
	-- One pixel under 12 px type: the 1.5 the total carries fills the
	-- counters of letters this small.
	splitStroke.Thickness = 1
	splitStroke.Transparency = 0.4
	splitStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	splitStroke.Parent = splits

	local self = (setmetatable({
		_gui = gui,
		_total = total,
		_splits = splits,
		_progress = fill,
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

--- Fill the bar under the clock. `fraction` is clamped: a run slower than its
--- best time fills the bar and stops, rather than overflowing it.
function TimerPanel.SetProgress(self: InternalTimer, fraction: number)
	self._progress.Size = UDim2.fromScale(math.clamp(fraction, 0, 1), 1)
end

--[=[
	THE NEWEST SPLITS, AND NO MORE THAN THE BOX HAS ROWS FOR.

	The run adds a line every time a zone is entered, and a player who laps
	two zones adds one every few seconds. All of them were drawn, one under
	another, down the middle of the screen. The rows that fit are the last
	`HudLayout.SPLIT_ROWS`; each keeps its own number, so the list reads
	"7. 8. 9. 10." and says by itself that there were six before.
]=]
function TimerPanel.SetSplits(self: InternalTimer, lines: { string })
	local first = math.max(1, #lines - HudLayout.SPLIT_ROWS + 1)
	self._splits.Text = table.concat(lines, "\n", first, #lines)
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

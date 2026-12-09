--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

export type TelemetryProvider = (
) -> {
	HorizontalSpeed: number,
	HorizontalSpeedQuakeUnits: number,
	ForwardInput: number,
	StrafeInput: number,
	IsGrounded: boolean,
	IsRunning: boolean,
	IsAirStrafing: boolean,
	AirAddSpeed: number,
	AirAccelSpeed: number,
	AirWishSpeedCapped: number,
	AirCurrentSpeed: number,
	AirBlocked: boolean,
	LastJumpSpeedGain: number,
	JumpsThisAirborne: number,
	SimulationHz: number,
	LastFrameSteps: number,
	WalkKeyHeld: boolean,
	YawDeg: number,
	WorldForward: string,
	WorldRight: string,
	CameraForward: string,
	PitchDeg: number,
	MouseLocked: boolean,
}

export type DebugHud = {
	--[=[
		IsVisible EXISTS SO THE SELF-CHECK CAN ASK.

		The panel had SetVisible and no getter, so Diagnostics -- which asks
		"is the HUD on screen?" -- called a method that was not there and
		raised "attempt to call missing method 'IsVisible' of table" inside the
		self-check. A settable-only object forces every reader to keep its own
		copy of the answer, and that copy is what drifts.
	]=]
	IsVisible: (self: DebugHud) -> boolean,
	SetVisible: (self: DebugHud, visible: boolean) -> (),
	Destroy: (self: DebugHud) -> (),
}

type InternalDebugHud = DebugHud & {
	_provider: TelemetryProvider,
	_gui: ScreenGui,
	_label: TextLabel,
	_visible: boolean,
	_smoothedFps: number,
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
}

--[=[
	THE HUD IS A GAME INSTRUMENT, NOT A MENU ONE.

	It reads the same mode everything else does: while the menu is up the HUD
	does not draw, F3 does not reach it, and the first thing the player sees is
	the front door rather than a speed readout.
]=]
local GameMode = require(
	game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("core"):WaitForChild("GameMode")
)

--[=[
	UiRegistry IS ADDRESSED BY PATH, NOT BY SIBLING LOOKUP.

	It was `require(script.Parent:WaitForChild("UiRegistry"))`, which is the
	pattern this whole reorganisation removes: the widget does not say "I need
	the UI registry", it says "the registry happens to be my sibling". Move the
	registry -- or hand this widget to a different folder -- and the require
	breaks in a way that looks like a missing file.

	Widgets are factories loaded by the initializer, not managed modules with
	Dependencies, so they cannot ask the manager. The absolute path is the next
	best thing: it is true from anywhere in the tree and it breaks loudly.
]=]
local UiRegistry = require(
	game:GetService("ReplicatedStorage")
		:WaitForChild("Shared")
		:WaitForChild("core")
		:WaitForChild("UiRegistry")
)

local HudLayout = require(
	game:GetService("ReplicatedStorage")
		:WaitForChild("Shared")
		:WaitForChild("config")
		:WaitForChild("HudLayout")
)

local DebugHudPanel = {}
DebugHudPanel.__index = DebugHudPanel

function DebugHudPanel.new(provider: TelemetryProvider): DebugHud
	local player = Players.LocalPlayer

	--[=[
		CLAIMED, LIKE EVERY OTHER SCREEN.

		The HUD is rebuilt by every bootstrap run, which used to mean a new
		ScreenGui on top of the previous one -- the dump showed three of them.
		The registry destroys the old one so there is exactly one.
	]=]
	local playerGui, gui = UiRegistry.claim("GodlikeMovementDebugHud")
	assert(playerGui and gui, "DebugHudPanel.new needs a PlayerGui")
	--[=[
		HIDDEN UNTIL THE GAME STARTS.

		The HUD is a debug instrument for the running game, and it used to be
		born visible -- which put speed, pitch and air-accel readouts on top of
		the main menu. The bootstrap raises it when a map is actually loaded,
		and the mode gate below stops F3 from bringing it back while the menu
		is up.
	]=]
	gui.DisplayOrder = 100
	gui.Enabled = false
	--[=[
		BELOW THE ROBLOX TOP BAR, BY THE ENGINE'S OWN MEASURE.

		The panel sits in the corner the Roblox buttons occupy. It used to
		step around them with a literal 66 px, which is the bar's height on
		one build and at one scale. This GUI alone does not ignore the inset,
		so its top edge is wherever the engine says the bar ends.
	]=]
	gui.IgnoreGuiInset = false
	gui.Parent = playerGui

	--[=[
		ON THE CANVAS, AT THE SIZE ITS TEXT NEEDS.

		It was 330 x 216 monitor pixels: a third of a small window and a
		postage stamp on a large one, and wide enough to reach the clock.
		`HudLayout.Blocks.Debug` is twelve lines of forty-two characters and
		ends before the clock starts.
	]=]
	local canvas = UiRegistry.canvas(gui)
	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	HudLayout.place(frame, HudLayout.Blocks.Debug)
	frame.BackgroundColor3 = Color3.fromRGB(16, 18, 22)
	frame.BackgroundTransparency = 0.25
	frame.BorderSizePixel = 0
	frame.Parent = canvas

	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, HudLayout.DEBUG_PADDING)
	padding.PaddingRight = UDim.new(0, HudLayout.DEBUG_PADDING)
	padding.PaddingTop = UDim.new(0, HudLayout.DEBUG_PADDING)
	padding.PaddingBottom = UDim.new(0, HudLayout.DEBUG_PADDING)
	padding.Parent = frame

	local label = Instance.new("TextLabel")
	label.Name = "Readout"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.Code
	label.TextSize = HudLayout.DEBUG_TEXT_SIZE
	label.TextColor3 = Color3.fromRGB(235, 240, 245)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.Text = ""
	label.Parent = frame

	local self = (
		setmetatable({
			_provider = provider,
			_gui = gui,
			_label = label,
			_visible = false,
			_smoothedFps = 60,
			_connections = {},
			_destroyed = false,
		}, DebugHudPanel) :: any
	) :: InternalDebugHud

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed then
				return
			end
			if input.KeyCode == Enum.KeyCode.F3 then
				--[=[
					NO HUD IN THE MENU.

					F3 is a game key. Firing it while the menu is up would put
					the speed readout back over the map list, which is the
					exact thing the player reported. The mode is the gate, not
					a special case for the menu.
				]=]
				if GameMode.isPlaying(Players.LocalPlayer) then
					self:SetVisible(not self._visible)
				end
			end
		end)
	)

	table.insert(
		self._connections,
		RunService.RenderStepped:Connect(function(dt: number)
			if not self._visible then
				return
			end
			local instantFps = if dt > 0 then 1 / dt else 0
			self._smoothedFps = self._smoothedFps * 0.9 + instantFps * 0.1

			local t = self._provider()
			self._label.Text = string.format(
				"PARKOUR TEST HUD [F3 hide]\n"
					.. "Speed : %6.2f studs/s  (%5.1f Quake u/s)\n"
					.. "State : %s | %s%s\n"
					.. "Input : Fwd %+d  Str %+d\n"
					.. "Sim   : %3.0f Hz  (%d steps/frame)\n"
					.. "Air   : add %5.2f  acc %5.2f  cur %6.2f\n"
					.. "        cap %5.2f  %s\n"
					.. "Jump  : #%d  gain %+6.2f studs/s\n"
					.. "Look  : Yaw %+6.1f  Pitch %+5.1f\n"
					.. "Dir   : %s\n"
					.. "Mouse : %s [Hold LAlt unlock]\n"
					.. "FPS   : %3.0f",
				t.HorizontalSpeed,
				t.HorizontalSpeedQuakeUnits,
				if t.IsGrounded then "GROUND" else "AIR   ",
				if t.IsRunning then "RUN " else "WALK",
				if t.IsAirStrafing then "  [AIR-STRAFE]" else "",
				t.ForwardInput,
				t.StrafeInput,
				t.SimulationHz,
				t.LastFrameSteps,
				t.AirAddSpeed,
				t.AirAccelSpeed,
				t.AirCurrentSpeed,
				t.AirWishSpeedCapped,
				if t.AirBlocked then "BLOCKED (above cap)" else "accelerating",
				t.JumpsThisAirborne,
				t.LastJumpSpeedGain,
				t.YawDeg,
				t.PitchDeg,
				--[=[
					The three axes in words, not numbers.

					The sign bug in the yaw conversion hid for three play-tests
					partly because the HUD printed `Yaw 0` whether forward was
					forward or backward: the yaw is legitimately 0 either way.
					Spelling out which world axis W, D and the camera point along
					makes a mirrored mapping visible in one glance, without
					reading any code.
				]=]
				string.format(
					"W->%s  D->%s  cam->%s",
					t.WorldForward,
					t.WorldRight,
					t.CameraForward
				),
				if t.MouseLocked then "LOCKED" else "FREE  ",
				self._smoothedFps
			)
		end)
	)

	return self
end

function DebugHudPanel.IsVisible(self: InternalDebugHud): boolean
	return self._visible
end

function DebugHudPanel.SetVisible(self: InternalDebugHud, visible: boolean)
	self._visible = visible
	self._gui.Enabled = visible
end

function DebugHudPanel.Destroy(self: InternalDebugHud)
	if self._destroyed then
		return
	end
	self._destroyed = true

	for _, conn in self._connections do
		conn:Disconnect()
	end
	table.clear(self._connections)

	self._gui:Destroy()
end

return DebugHudPanel

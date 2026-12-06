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

local MovementDebugHud = {}
MovementDebugHud.__index = MovementDebugHud

function MovementDebugHud.new(provider: TelemetryProvider): DebugHud
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	local gui = Instance.new("ScreenGui")
	gui.Name = "GodlikeMovementDebugHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 100
	gui.Parent = playerGui

	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.Position = UDim2.fromOffset(14, 66)
	frame.Size = UDim2.fromOffset(330, 216)
	frame.BackgroundColor3 = Color3.fromRGB(16, 18, 22)
	frame.BackgroundTransparency = 0.25
	frame.BorderSizePixel = 0
	frame.Parent = gui

	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.PaddingTop = UDim.new(0, 8)
	padding.PaddingBottom = UDim.new(0, 8)
	padding.Parent = frame

	local label = Instance.new("TextLabel")
	label.Name = "Readout"
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.Code
	label.TextSize = 14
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
			_visible = true,
			_smoothedFps = 60,
			_connections = {},
			_destroyed = false,
		}, MovementDebugHud) :: any
	) :: InternalDebugHud

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed then
				return
			end
			if input.KeyCode == Enum.KeyCode.F3 then
				self:SetVisible(not self._visible)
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

function MovementDebugHud.SetVisible(self: InternalDebugHud, visible: boolean)
	self._visible = visible
	self._gui.Enabled = visible
end

function MovementDebugHud.Destroy(self: InternalDebugHud)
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

return MovementDebugHud

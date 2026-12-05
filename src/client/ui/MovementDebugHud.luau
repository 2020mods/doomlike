--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

export type TelemetryProvider = (
) -> {
	HorizontalSpeed: number,
	ForwardInput: number,
	StrafeInput: number,
	IsGrounded: boolean,
	IsRunning: boolean,
	YawDeg: number,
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
	gui.Name = "DoomlikeMovementDebugHud"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 100
	gui.Parent = playerGui

	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.Position = UDim2.fromOffset(14, 14)
	frame.Size = UDim2.fromOffset(290, 142)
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
				"DOOMLIKE TEST HUD [F3 hide]\nSpeed : %5.2f studs/s\nState : %s | %s\nInput : Fwd %+d  Str %+d\nLook  : Yaw %+6.1f  Pitch %+5.1f\nMouse : %s [Hold LAlt unlock]\nFPS   : %3.0f",
				t.HorizontalSpeed,
				if t.IsGrounded then "GROUND" else "AIR   ",
				if t.IsRunning then "RUN " else "WALK",
				t.ForwardInput,
				t.StrafeInput,
				t.YawDeg,
				t.PitchDeg,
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

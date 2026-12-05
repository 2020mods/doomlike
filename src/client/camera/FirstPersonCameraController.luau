--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local sharedRoot = ReplicatedStorage:WaitForChild("DoomlikeShared")
local CameraConfig = require(sharedRoot:WaitForChild("config"):WaitForChild("CameraConfig"))
local DoomMovementMath =
	require(sharedRoot:WaitForChild("movement"):WaitForChild("DoomMovementMath"))

assert(
	type(DoomMovementMath) == "table"
		and type(DoomMovementMath.wrapAngleRadians) == "function"
		and type(DoomMovementMath.applyMouseLook) == "function",
	"DoomMovementMath module in ReplicatedStorage.DoomlikeShared.movement is missing required functions (check that it is not empty in Studio)."
)

local RENDER_STEP_NAME = "DoomlikeFirstPersonCamera"

export type CameraController = {
	AttachCharacter: (self: CameraController, character: Model) -> (),
	DetachCharacter: (self: CameraController) -> (),
	GetYaw: (self: CameraController) -> number,
	GetPitch: (self: CameraController) -> number,
	IsMouseLocked: (self: CameraController) -> boolean,
	SetMovementState: (self: CameraController, horizontalSpeed: number, isGrounded: boolean) -> (),
	Destroy: (self: CameraController) -> (),
}

type InternalCameraController = CameraController & {
	_player: Player,
	_character: Model?,
	_rootPart: BasePart?,
	_humanoid: Humanoid?,
	_yaw: number,
	_pitch: number,
	_windowFocused: boolean,
	_textBoxFocused: boolean,
	_uiUnlockHeld: boolean,
	_isAlive: boolean,
	_horizontalSpeed: number,
	_isGrounded: boolean,
	_bobPhase: number,
	_connections: { RBXScriptConnection },
	_characterConnections: { RBXScriptConnection },
	_destroyed: boolean,
	_updateMouseLock: (self: InternalCameraController) -> (),
	_applyCharacterTransparency: (
		self: InternalCameraController,
		character: Model,
		value: number
	) -> (),
	_onRenderStep: (self: InternalCameraController, dt: number) -> (),
}

local FirstPersonCameraController = {}
FirstPersonCameraController.__index = FirstPersonCameraController

function FirstPersonCameraController.new(): CameraController
	local self = (
		setmetatable({
			_player = Players.LocalPlayer,
			_character = nil,
			_rootPart = nil,
			_humanoid = nil,
			_yaw = 0,
			_pitch = 0,
			_windowFocused = true,
			_textBoxFocused = false,
			_uiUnlockHeld = false,
			_isAlive = false,
			_horizontalSpeed = 0,
			_isGrounded = true,
			_bobPhase = 0,
			_connections = {},
			_characterConnections = {},
			_destroyed = false,
		}, FirstPersonCameraController) :: any
	) :: InternalCameraController

	table.insert(
		self._connections,
		UserInputService.WindowFocusReleased:Connect(function()
			self._windowFocused = false
			self:_updateMouseLock()
		end)
	)

	table.insert(
		self._connections,
		UserInputService.WindowFocused:Connect(function()
			self._windowFocused = true
			self:_updateMouseLock()
		end)
	)

	table.insert(
		self._connections,
		UserInputService.TextBoxFocused:Connect(function()
			self._textBoxFocused = true
			self:_updateMouseLock()
		end)
	)

	table.insert(
		self._connections,
		UserInputService.TextBoxFocusReleased:Connect(function()
			self._textBoxFocused = false
			self:_updateMouseLock()
		end)
	)

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed then
				return
			end
			if input.KeyCode == Enum.KeyCode.LeftAlt then
				self._uiUnlockHeld = true
				self:_updateMouseLock()
			end
		end)
	)

	table.insert(
		self._connections,
		UserInputService.InputEnded:Connect(function(input: InputObject)
			if input.KeyCode == Enum.KeyCode.LeftAlt then
				self._uiUnlockHeld = false
				self:_updateMouseLock()
			end
		end)
	)

	RunService:BindToRenderStep(
		RENDER_STEP_NAME,
		Enum.RenderPriority.Camera.Value + 1,
		function(dt: number)
			self:_onRenderStep(dt)
		end
	)

	return self
end

function FirstPersonCameraController._updateMouseLock(self: InternalCameraController)
	local shouldLock = self._windowFocused
		and not self._textBoxFocused
		and not self._uiUnlockHeld
		and self._isAlive
		and not self._destroyed

	if shouldLock then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
	else
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	end
end

function FirstPersonCameraController._applyCharacterTransparency(
	_self: InternalCameraController,
	character: Model,
	value: number
)
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			descendant.LocalTransparencyModifier = value
		end
	end
end

function FirstPersonCameraController.AttachCharacter(
	self: InternalCameraController,
	character: Model
)
	self:DetachCharacter()

	local rootPart = character:WaitForChild("HumanoidRootPart", 10)
	local humanoid = character:WaitForChild("Humanoid", 10)
	if
		not rootPart
		or not rootPart:IsA("BasePart")
		or not humanoid
		or not humanoid:IsA("Humanoid")
	then
		return
	end

	self._character = character
	self._rootPart = rootPart
	self._humanoid = humanoid
	self._isAlive = humanoid.Health > 0
	self._bobPhase = 0

	-- Align initial yaw with the spawned character facing direction; reset pitch to level.
	local _, initialYaw, _ = rootPart.CFrame:ToOrientation()
	self._yaw = DoomMovementMath.wrapAngleRadians(initialYaw)
	self._pitch = 0

	self:_applyCharacterTransparency(character, 1)

	table.insert(
		self._characterConnections,
		character.DescendantAdded:Connect(function(descendant: Instance)
			if descendant:IsA("BasePart") then
				descendant.LocalTransparencyModifier = 1
			end
		end)
	)

	table.insert(
		self._characterConnections,
		humanoid.Died:Connect(function()
			self._isAlive = false
			self:_updateMouseLock()
		end)
	)

	local camera = workspace.CurrentCamera
	if camera then
		camera.CameraType = Enum.CameraType.Scriptable
		camera.FieldOfView = CameraConfig.FieldOfView
	end

	self:_updateMouseLock()
end

function FirstPersonCameraController.DetachCharacter(self: InternalCameraController)
	for _, conn in self._characterConnections do
		conn:Disconnect()
	end
	table.clear(self._characterConnections)

	if self._character then
		self:_applyCharacterTransparency(self._character, 0)
	end

	self._character = nil
	self._rootPart = nil
	self._humanoid = nil
	self._isAlive = false
	self:_updateMouseLock()
end

function FirstPersonCameraController.GetYaw(self: InternalCameraController): number
	return self._yaw
end

function FirstPersonCameraController.GetPitch(self: InternalCameraController): number
	return self._pitch
end

function FirstPersonCameraController.IsMouseLocked(self: InternalCameraController): boolean
	return UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter
end

function FirstPersonCameraController.SetMovementState(
	self: InternalCameraController,
	horizontalSpeed: number,
	isGrounded: boolean
)
	self._horizontalSpeed = horizontalSpeed
	self._isGrounded = isGrounded
end

function FirstPersonCameraController._onRenderStep(self: InternalCameraController, dt: number)
	local camera = workspace.CurrentCamera
	local rootPart = self._rootPart
	if not camera or not rootPart or not rootPart.Parent then
		return
	end

	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	if camera.FieldOfView ~= CameraConfig.FieldOfView then
		camera.FieldOfView = CameraConfig.FieldOfView
	end

	-- Re-enforce lock if Roblox UI or engine momentarily reset it while gameplay is active.
	local shouldLock = self._windowFocused
		and not self._textBoxFocused
		and not self._uiUnlockHeld
		and self._isAlive
	if shouldLock and UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
	end

	if shouldLock then
		local delta = UserInputService:GetMouseDelta()
		if delta.X ~= 0 or delta.Y ~= 0 then
			self._yaw, self._pitch = DoomMovementMath.applyMouseLook(
				self._yaw,
				self._pitch,
				delta.X,
				delta.Y,
				CameraConfig.SensitivityX,
				CameraConfig.SensitivityY,
				CameraConfig.InvertY,
				CameraConfig.MinPitchDeg,
				CameraConfig.MaxPitchDeg
			)
		end
	end

	local eyePosition = rootPart.Position + Vector3.new(0, CameraConfig.EyeHeightOffset, 0)

	-- Optional view bobbing (disabled by default so raw movement is unobscured).
	if CameraConfig.ViewBobEnabled and self._isGrounded and self._horizontalSpeed > 1 then
		self._bobPhase += dt * CameraConfig.ViewBobFrequency
		local bobY = math.sin(self._bobPhase * 2) * CameraConfig.ViewBobAmplitudeY
		local bobX = math.cos(self._bobPhase) * CameraConfig.ViewBobAmplitudeX
		local yawFrame = CFrame.Angles(0, self._yaw, 0)
		eyePosition += yawFrame:VectorToWorldSpace(Vector3.new(bobX, bobY, 0))
	end

	-- Pure yaw then pitch: strictly zero roll.
	camera.CFrame = CFrame.new(eyePosition)
		* CFrame.Angles(0, self._yaw, 0)
		* CFrame.Angles(self._pitch, 0, 0)
end

function FirstPersonCameraController.Destroy(self: InternalCameraController)
	if self._destroyed then
		return
	end
	self._destroyed = true

	RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
	self:DetachCharacter()

	for _, conn in self._connections do
		conn:Disconnect()
	end
	table.clear(self._connections)

	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
end

return FirstPersonCameraController

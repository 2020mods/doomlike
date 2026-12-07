--!strict

--[=[
	First-person free-look camera (spec 3.2).

	Responsibility split: this module never reads the mouse. The fixed-step
	movement loop owns mouse sampling and calls `StepLook` with an equal slice of
	the frame's delta per simulation step, so look and movement stay in lockstep
	(spec 3.4). The camera only stores yaw/pitch and draws them every render
	frame, which gives the responsive, zero-latency feel the specification asks
	for.

	Hard guarantees:
	  * `CameraType = Scriptable`, `MouseBehavior = LockCenter` while playing.
	  * Exactly yaw then pitch: zero roll, always.
	  * Pitch clamped to [-85, +85] degrees.
	  * Mouse lock is released on window blur, TextBox focus, Alt-hold, and death,
	    and restored automatically afterwards.
	  * View bobbing is optional and disabled by default.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
--[=[
	THE MODE IS NOT A UI DETAIL, IT IS THE MOUSE.

	This controller locks the mouse to the centre of the screen every frame while
	the player is alive -- correctly, because that is what first-person aiming
	is. When the menu shipped, that turned into a menu nobody could click: the
	mouse was captured by a game that had not started yet.

	The fix is not a flag passed in from the menu. It is reading the ONE piece
	of state that says whether the game is running, so the camera, the HUD and
	the movement all agree without knowing about each other.
]=]
local GameMode = require(
	game:GetService("ReplicatedStorage")
		:WaitForChild("Shared")
		:WaitForChild("core")
		:WaitForChild("GameMode")
)

local sharedRoot = ReplicatedStorage:WaitForChild("Shared")
local CameraConfig = require(sharedRoot:WaitForChild("config"):WaitForChild("CameraConfig"))
local MathUtil = require(sharedRoot:WaitForChild("util"):WaitForChild("MathUtil"))

assert(
	type(MathUtil) == "table"
		and type(MathUtil.wrapAngleRadians) == "function"
		and type(MathUtil.applyMouseLook) == "function",
	"MathUtil module in ReplicatedStorage.Shared.util is missing required functions (check that it is not empty in Studio)."
)

local RENDER_STEP_NAME = "GodlikeFirstPersonCamera"

export type CameraController = {
	AttachCharacter: (self: CameraController, character: Model) -> (),
	DetachCharacter: (self: CameraController) -> (),
	-- Called once per fixed simulation step with that step's slice of the mouse delta.
	StepLook: (self: CameraController, deltaX: number, deltaY: number) -> (),
	GetYaw: (self: CameraController) -> number,
	GetPitch: (self: CameraController) -> number,
	SetYaw: (self: CameraController, yaw: number) -> (),
	IsMouseLocked: (self: CameraController) -> boolean,
	IsLookActive: (self: CameraController) -> boolean,
	SetMovementState: (self: CameraController, horizontalSpeed: number, isGrounded: boolean) -> (),
	-- The settings screen drives these. They exist because the config module is
	-- frozen and shared: a setting is a per-player override of it, not an
	-- edit to it.
	SetFieldOfView: (self: CameraController, fieldOfView: number) -> (),
	SetSensitivity: (self: CameraController, sensitivity: number) -> (),
	SetInvertY: (self: CameraController, invertY: boolean) -> (),
	SetViewBob: (self: CameraController, enabled: boolean) -> (),
	Destroy: (self: CameraController) -> (),
}

type InternalCameraController = CameraController & {
	_character: Model?,
	-- Root -> eye distance. Recomputed from the body the movement controller
	-- built: the campaign body is 56 units tall and the parkour body 72, and the
	-- eye sits at a different fraction of each (DOOM viewheight 41, GoldSrc 64).
	_eyeOffset: number,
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
	_fieldOfView: number,
	_sensitivity: number,
	_invertY: boolean,
	_viewBob: boolean,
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

local CameraController = {}
CameraController.__index = CameraController

function CameraController.new(): CameraController
	local self = (
		setmetatable({
			_character = nil,
			_eyeOffset = CameraConfig.EyeHeightOffset,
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
			_fieldOfView = CameraConfig.FieldOfView,
			_sensitivity = CameraConfig.SensitivityX,
			_invertY = CameraConfig.InvertY,
			_viewBob = CameraConfig.ViewBobEnabled,
			_connections = {},
			_characterConnections = {},
			_destroyed = false,
		}, CameraController) :: any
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

function CameraController._updateMouseLock(self: InternalCameraController)
	--[=[
		THE MENU OWNS THE MOUSE.

		Locking while the menu is up does not merely look wrong -- it makes every
		button unclickable, because Roblox routes no pointer input to a ScreenGui
		while the mouse is centred. The player's first experience of the game was
		a menu that could not be used.

		`GameMode` is read on every update rather than cached, so a mode change
		takes effect on the next frame with no subscription to leak.
	]=]
	local shouldLock = self._windowFocused
		and not self._textBoxFocused
		and not self._uiUnlockHeld
		and self._isAlive
		and not self._destroyed
		and GameMode.isPlaying(GameMode.localPlayer())

	if shouldLock then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
	else
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = true
	end
end

function CameraController._applyCharacterTransparency(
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

function CameraController.AttachCharacter(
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

	-- Align the initial yaw with the spawn facing direction; reset pitch to level.
	local _, initialYaw, _ = rootPart.CFrame:ToOrientation()
	self._yaw = MathUtil.wrapAngleRadians(initialYaw)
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
		camera.FieldOfView = self._fieldOfView
	end

	self:_updateMouseLock()
end

function CameraController.DetachCharacter(self: InternalCameraController)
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

--[=[
	Consumes one fixed step's share of the frame's mouse delta. Called by the
	movement controller, never by the render loop, so the delta is read exactly
	once per frame and applied exactly once per step.
]=]
function CameraController.StepLook(
	self: InternalCameraController,
	deltaX: number,
	deltaY: number
)
	if not self:IsLookActive() then
		return
	end

	self._yaw, self._pitch = MathUtil.applyMouseLook(
		self._yaw,
		self._pitch,
		deltaX,
		deltaY,
		self._sensitivity,
		self._sensitivity,
		self._invertY,
		CameraConfig.MinPitchDeg,
		CameraConfig.MaxPitchDeg
	)
end

function CameraController.GetYaw(self: InternalCameraController): number
	return self._yaw
end

function CameraController.GetPitch(self: InternalCameraController): number
	return self._pitch
end

function CameraController.SetYaw(self: InternalCameraController, yaw: number)
	self._yaw = MathUtil.wrapAngleRadians(yaw)
end

--[=[
	True when the player is allowed to look around: locked cursor, focused
	window, no TextBox, and a live character. `getYaw` stays available otherwise so
	the character keeps its facing while a menu is open.
]=]
function CameraController.IsLookActive(self: InternalCameraController): boolean
	return self._windowFocused
		and not self._textBoxFocused
		and not self._uiUnlockHeld
		and self._isAlive
		and not self._destroyed
end

function CameraController.IsMouseLocked(self: InternalCameraController): boolean
	return UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter
end

function CameraController.SetMovementState(
	self: InternalCameraController,
	horizontalSpeed: number,
	isGrounded: boolean
)
	self._horizontalSpeed = horizontalSpeed
	self._isGrounded = isGrounded
end

function CameraController._onRenderStep(self: InternalCameraController, dt: number)
	local camera = workspace.CurrentCamera
	local character = self._character
	if not camera or not character then
		return
	end

	-- Follow whatever part is the root RIGHT NOW. The movement controller swaps
	-- the six-part rig for a one-part body after this module attached, so caching
	-- the root would leave the camera inside the old, now-invisible torso.
	local rootPart = character:FindFirstChild("HumanoidRootPart")
	if not rootPart or not rootPart:IsA("BasePart") then
		return
	end
	if rootPart ~= self._rootPart then
		self._rootPart = rootPart
	end

	if camera.CameraType ~= Enum.CameraType.Scriptable then
		camera.CameraType = Enum.CameraType.Scriptable
	end
	if camera.FieldOfView ~= self._fieldOfView then
		camera.FieldOfView = self._fieldOfView
	end

	--[=[
		Re-enforce the lock if the engine or Roblox UI momentarily reset it --
		but ONLY while the game is playing. This line was the one that survived
		the menu: even with the main update told not to lock, this forced the
		mouse back to the centre every frame and made the menu unusable again.
	]=]
	if
		self:IsLookActive()
		and GameMode.isPlaying(GameMode.localPlayer())
		and UserInputService.MouseBehavior ~= Enum.MouseBehavior.LockCenter
	then
		UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
		UserInputService.MouseIconEnabled = false
	end

	-- Eye offset is a fraction of the CURRENT body: 64/72 of its height for the
	-- GoldSrc hull, 41/56 for the DOOM marine. Reading the body instead of a
	-- constant keeps the camera inside the head when the profile swaps the body.
	-- The eye is view_ofs above the hull CENTRE and the movement controller owns
	-- it, because it is not a constant: 28 units standing, 12 crouched, and a
	-- spline between them during the 0.4 s duck. Reading one attribute keeps the
	-- camera in the head through all three states. The body-height ratio is the
	-- fallback for the frame before the first simulation step has run.
	local eyeOffset = rootPart:GetAttribute("GodlikeEyeOffsetStuds")
	local bodyHeight = rootPart.Size.Y
	local eyePosition
	if typeof(eyeOffset) == "number" then
		eyePosition = rootPart.Position + Vector3.new(0, eyeOffset, 0)
	else
		local eyeRatio = rootPart:GetAttribute("GodlikeEyeRatio")
		if typeof(eyeRatio) ~= "number" then
			eyeRatio = 64 / 72
		end
		eyePosition = rootPart.Position + Vector3.new(0, bodyHeight * (eyeRatio - 0.5), 0)
	end

	-- Optional view bobbing (disabled by default so raw movement stays readable).
	if self._viewBob and self._isGrounded and self._horizontalSpeed > 1 then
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

--[=[
	THE SETTING SETTERS.

	FOV is written to the camera immediately as well as stored, so a change is
	visible on the next frame rather than at the next character attach. The
	other three are read per step and need only be stored.
]=]
function CameraController.SetFieldOfView(self: InternalCameraController, fieldOfView: number)
	self._fieldOfView = math.clamp(fieldOfView, 1, 179)
	local camera = workspace.CurrentCamera
	if camera then
		camera.FieldOfView = self._fieldOfView
	end
end

function CameraController.SetSensitivity(self: InternalCameraController, sensitivity: number)
	self._sensitivity = math.max(0.0001, sensitivity)
end

function CameraController.SetInvertY(self: InternalCameraController, invertY: boolean)
	self._invertY = invertY
end

function CameraController.SetViewBob(self: InternalCameraController, enabled: boolean)
	self._viewBob = enabled
end

function CameraController.Destroy(self: InternalCameraController)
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

return CameraController

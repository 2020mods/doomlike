--!strict

--[=[
	Horizontal movement controller (spec section 3).

	Design notes
	------------
	* Fixed timestep with an accumulator (spec 3.4). Every frame accumulates real
	  time, then runs N whole steps of exactly 1/FixedStepHz seconds.
	* This module is the ONLY reader of `UserInputService:GetMouseDelta()`, so the
	  delta cannot be consumed twice. The same per-step delta slice drives both
	  look (through the camera's `StepLook`) and movement, which is what makes
	  strafe acceleration independent of frame rate.
	* The Humanoid stays alive (health, animations, state machine) but its
	  locomotion is disabled: WalkSpeed = 0, AutoRotate = false, JumpPower = 0.
	  Only horizontal velocity is written, so Roblox still owns gravity, slopes,
	  and vertical collision response.
	* Auto-bhop: while Space is held the jump buffer is refreshed every step, so
	  the character re-jumps the instant it touches the ground (spec 3.1 item 5).
	* Wall sliding and GZDoom-style step-up run after the pure math step.

	Network ownership: the client simulates its own character, which is Roblox's
	default for player characters. Server-side movement validation is a later step.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local sharedRoot = ReplicatedStorage:WaitForChild("DoomlikeShared")
local configRoot = sharedRoot:WaitForChild("config")
local MovementConfig = require(configRoot:WaitForChild("MovementConfig"))
local ScaleConfig = require(configRoot:WaitForChild("ScaleConfig"))
local DoomMovementMath =
	require(sharedRoot:WaitForChild("movement"):WaitForChild("DoomMovementMath"))
local MathUtil = require(sharedRoot:WaitForChild("util"):WaitForChild("MathUtil"))

--[=[
	The camera side of the look loop. The movement controller calls `StepLook`
	once per fixed step with an equal slice of the frame's mouse delta, then reads
	`GetYaw` back to build the wish direction for that same step.
]=]
export type LookSink = {
	StepLook: (self: any, deltaX: number, deltaY: number) -> (),
	GetYaw: (self: any) -> number,
	IsLookActive: (self: any) -> boolean,
}

export type MovementTelemetry = {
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
	SpeedAtJumpStart: number,
	SimulationHz: number,
	LastFrameSteps: number,
	WalkKeyHeld: boolean,
	JumpHeld: boolean,
	-- Yaw in radians, owned by the fixed-step loop (distributed from mouse input).
	Yaw: number,
}

export type MovementController = {
	AttachCharacter: (self: MovementController, character: Model) -> (),
	DetachCharacter: (self: MovementController) -> (),
	GetTelemetry: (self: MovementController) -> MovementTelemetry,
	SetLookSink: (self: MovementController, sink: LookSink) -> (),
	SetStateCallback: (
		self: MovementController,
		callback: ((horizontalSpeed: number, isGrounded: boolean) -> ())?
	) -> (),
	Destroy: (self: MovementController) -> (),
}

type InputSnapshot = {
	forward: number,
	strafe: number,
	walkKeyHeld: boolean,
	jumpHeld: boolean,
	textBoxFocused: boolean,
}

type InternalMovementController = MovementController & {
	_lookSink: LookSink?,
	_character: Model?,
	_rootPart: BasePart?,
	_humanoid: Humanoid?,
	_isAlive: boolean,
	_vx: number,
	_vz: number,
	_isGrounded: boolean,
	_forwardInput: number,
	_strafeInput: number,
	_coyoteTimer: number,
	_jumpBufferTimer: number,
	_airborne: boolean,
	_jumpsThisAirborne: number,
	_speedAtJumpStart: number,
	_lastJumpSpeedGain: number,
	_isAirStrafing: boolean,
	_airAddSpeed: number,
	_airAccelSpeed: number,
	_airWishSpeedCapped: number,
	_airCurrentSpeed: number,
	_airBlocked: boolean,
	_stepsLastFrame: number,
	_accumulator: number,
	_fixedStepOptions: {
		StepSeconds: number,
		MaxStepsPerFrame: number,
		MaxAccumulatedSeconds: number,
	},
	_pendingMouseX: number,
	_pendingMouseY: number,
	_walkHeld: boolean,
	_jumpHeld: boolean,
	_onStateUpdated: ((horizontalSpeed: number, isGrounded: boolean) -> ())?,
	_raycastParams: RaycastParams,
	_connections: { RBXScriptConnection },
	_characterConnections: { RBXScriptConnection },
	_destroyed: boolean,
	_readInputs: (self: InternalMovementController) -> InputSnapshot,
	_probeGrounded: (self: InternalMovementController, rootPart: BasePart) -> boolean,
	_tryStepUp: (
		self: InternalMovementController,
		rootPart: BasePart,
		vx: number,
		vz: number
	) -> number?,
	_resolveWallSlides: (
		self: InternalMovementController,
		rootPart: BasePart,
		vx: number,
		vz: number,
		dt: number
	) -> (number, number),
	_simulateStep: (
		self: InternalMovementController,
		rootPart: BasePart,
		dt: number,
		mouseDeltaX: number,
		mouseDeltaY: number
	) -> (),
	_onPreSimulation: (self: InternalMovementController, frameDt: number) -> (),
}

local DoomMovementController = {}
DoomMovementController.__index = DoomMovementController

local FIXED_STEP = 1 / MovementConfig.FixedStepHz

function DoomMovementController.new(): MovementController
	local raycastParams = RaycastParams.new()
	raycastParams.FilterType = Enum.RaycastFilterType.Exclude
	raycastParams.IgnoreWater = true

	local self = (
		setmetatable({
			_lookSink = nil,
			_character = nil,
			_rootPart = nil,
			_humanoid = nil,
			_isAlive = false,
			_vx = 0,
			_vz = 0,
			_isGrounded = true,
			_forwardInput = 0,
			_strafeInput = 0,
			_coyoteTimer = 0,
			_jumpBufferTimer = 0,
			_airborne = false,
			_jumpsThisAirborne = 0,
			_speedAtJumpStart = 0,
			_lastJumpSpeedGain = 0,
			_isAirStrafing = false,
			_airAddSpeed = 0,
			_airAccelSpeed = 0,
			_airWishSpeedCapped = 0,
			_airCurrentSpeed = 0,
			_airBlocked = false,
			_stepsLastFrame = 0,
			_accumulator = 0,
			_fixedStepOptions = MathUtil.createFixedStepOptions(
				FIXED_STEP,
				MovementConfig.MaxStepsPerFrame,
				MovementConfig.MaxAccumulatedSeconds
			),
			_pendingMouseX = 0,
			_pendingMouseY = 0,
			_walkHeld = false,
			_jumpHeld = false,
			_onStateUpdated = nil,
			_raycastParams = raycastParams,
			_connections = {},
			_characterConnections = {},
			_destroyed = false,
		}, DoomMovementController) :: any
	) :: InternalMovementController

	table.insert(
		self._connections,
		RunService.PreSimulation:Connect(function(frameDt: number)
			self:_onPreSimulation(frameDt)
		end)
	)

	return self
end

function DoomMovementController.SetLookSink(self: InternalMovementController, sink: LookSink)
	self._lookSink = sink
end

function DoomMovementController.SetStateCallback(
	self: InternalMovementController,
	callback: ((
		horizontalSpeed: number,
		isGrounded: boolean
	) -> ())?
)
	self._onStateUpdated = callback
end

function DoomMovementController.AttachCharacter(self: InternalMovementController, character: Model)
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
	self._vx = 0
	self._vz = 0
	self._isGrounded = true
	self._accumulator = 0
	self._pendingMouseX = 0
	self._pendingMouseY = 0
	self._jumpsThisAirborne = 0
	self._lastJumpSpeedGain = 0
	self._airborne = false
	self._raycastParams.FilterDescendantsInstances = { character }

	-- Disable default Humanoid locomotion so nothing competes with this module.
	humanoid.WalkSpeed = 0
	humanoid.AutoRotate = false
	humanoid.UseJumpPower = true
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0
	-- Climbing would fight the custom wall handling; nothing else is disabled so
	-- the rest of the Roblox state machine keeps working (spec 3.2).
	humanoid:SetStateEnabled(Enum.HumanoidStateType.Climbing, false)

	table.insert(
		self._characterConnections,
		humanoid.Died:Connect(function()
			self._isAlive = false
			self._vx = 0
			self._vz = 0
		end)
	)
end

function DoomMovementController.DetachCharacter(self: InternalMovementController)
	for _, conn in self._characterConnections do
		conn:Disconnect()
	end
	table.clear(self._characterConnections)

	local humanoid = self._humanoid
	if humanoid then
		pcall(function()
			humanoid:SetStateEnabled(Enum.HumanoidStateType.Climbing, true)
		end)
	end

	self._character = nil
	self._rootPart = nil
	self._humanoid = nil
	self._isAlive = false
	self._vx = 0
	self._vz = 0
	self._raycastParams.FilterDescendantsInstances = {}
end

--[=[
	Reads keyboard state once per frame. The mouse delta is read here and stored,
	then apportioned across the fixed steps that this frame runs.
]=]
function DoomMovementController._readInputs(self: InternalMovementController): InputSnapshot
	if UserInputService:GetFocusedTextBox() ~= nil then
		return {
			forward = 0,
			strafe = 0,
			walkKeyHeld = false,
			jumpHeld = false,
			textBoxFocused = true,
		}
	end

	local forward = 0
	if
		UserInputService:IsKeyDown(Enum.KeyCode.W) or UserInputService:IsKeyDown(Enum.KeyCode.Up)
	then
		forward += 1
	end
	if
		UserInputService:IsKeyDown(Enum.KeyCode.S)
		or UserInputService:IsKeyDown(Enum.KeyCode.Down)
	then
		forward -= 1
	end

	local strafe = 0
	if
		UserInputService:IsKeyDown(Enum.KeyCode.D)
		or UserInputService:IsKeyDown(Enum.KeyCode.Right)
	then
		strafe += 1
	end
	if
		UserInputService:IsKeyDown(Enum.KeyCode.A)
		or UserInputService:IsKeyDown(Enum.KeyCode.Left)
	then
		strafe -= 1
	end

	local shiftHeld = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift)
		or UserInputService:IsKeyDown(Enum.KeyCode.RightShift)

	local walkKeyHeld: boolean
	if MovementConfig.AlwaysRunDefault then
		walkKeyHeld = MovementConfig.WalkToggleEnabled and shiftHeld
	else
		walkKeyHeld = not shiftHeld
	end

	return {
		forward = forward,
		strafe = strafe,
		walkKeyHeld = walkKeyHeld,
		jumpHeld = UserInputService:IsKeyDown(Enum.KeyCode.Space),
		textBoxFocused = false,
	}
end

function DoomMovementController._probeGrounded(
	self: InternalMovementController,
	rootPart: BasePart
): boolean
	local result = workspace:Spherecast(
		rootPart.Position,
		MovementConfig.CollisionRadius * 0.65,
		Vector3.new(0, -MovementConfig.GroundProbeDistance, 0),
		self._raycastParams
	)
	if not result then
		return false
	end

	local maxSlopeCos = math.cos(math.rad(MovementConfig.MaxSlopeAngleDeg))
	return result.Normal.Y >= maxSlopeCos
end

--[=[
	GZDoom-style step-up: probe low for a near-vertical face, confirm headroom,
	then raycast down onto the top surface for the exact height.
]=]
function DoomMovementController._tryStepUp(
	self: InternalMovementController,
	rootPart: BasePart,
	vx: number,
	vz: number
): number?
	local speed = math.sqrt(vx * vx + vz * vz)
	if speed < 0.5 then
		return nil
	end

	local dirX = vx / speed
	local dirZ = vz / speed
	local dir = Vector3.new(dirX, 0, dirZ)

	-- R6 feet sit ~3.0 studs below HumanoidRootPart centre.
	local feetY = rootPart.Position.Y - 3.0
	local lowOrigin = Vector3.new(rootPart.Position.X, feetY + 0.6, rootPart.Position.Z)

	local lowHit =
		workspace:Raycast(lowOrigin, dir * MovementConfig.StepProbeDistance, self._raycastParams)
	if not lowHit then
		return nil
	end

	-- Ignore walkable ramps/slopes; only step up near-vertical ledges.
	local maxSlopeCos = math.cos(math.rad(MovementConfig.MaxSlopeAngleDeg))
	if lowHit.Normal.Y >= maxSlopeCos then
		return nil
	end

	-- Confirm the space one MaxStepHeight above the feet is clear.
	local highOrigin = Vector3.new(
		rootPart.Position.X,
		feetY + MovementConfig.MaxStepHeight + 0.5,
		rootPart.Position.Z
	)
	local highHit = workspace:Raycast(
		highOrigin,
		dir * (MovementConfig.StepProbeDistance + 0.4),
		self._raycastParams
	)
	if highHit then
		return nil
	end

	-- Raycast down onto the step's top surface to find the exact height.
	local downOrigin = highOrigin + dir * (lowHit.Distance + 0.35)
	local downHit = workspace:Raycast(
		downOrigin,
		Vector3.new(0, -(MovementConfig.MaxStepHeight + 0.6), 0),
		self._raycastParams
	)
	if not downHit or downHit.Normal.Y < maxSlopeCos then
		return nil
	end

	local stepHeight = downHit.Position.Y - feetY
	if stepHeight > 0.05 and stepHeight <= MovementConfig.MaxStepHeight then
		return stepHeight
	end

	return nil
end

function DoomMovementController._resolveWallSlides(
	self: InternalMovementController,
	rootPart: BasePart,
	vx: number,
	vz: number,
	dt: number
): (number, number)
	local currentVx = vx
	local currentVz = vz
	local maxSlopeCos = math.cos(math.rad(MovementConfig.MaxSlopeAngleDeg))

	for _ = 1, MovementConfig.MaxWallSlideIterations do
		local speed = math.sqrt(currentVx * currentVx + currentVz * currentVz)
		if speed < 0.05 then
			break
		end

		local dirX = currentVx / speed
		local dirZ = currentVz / speed
		local probeDistance = math.max(MovementConfig.WallProbeLookahead, speed * dt)

		local result = workspace:Spherecast(
			rootPart.Position,
			MovementConfig.CollisionRadius,
			Vector3.new(dirX * probeDistance, 0, dirZ * probeDistance),
			self._raycastParams
		)

		if not result then
			break
		end

		-- Only near-vertical surfaces are walls; ignore walkable floors.
		if result.Normal.Y >= maxSlopeCos then
			break
		end

		currentVx, currentVz = DoomMovementMath.clipVelocityAgainstWall(
			currentVx,
			currentVz,
			result.Normal.X,
			result.Normal.Z
		)
	end

	return currentVx, currentVz
end

--[=[
	One fixed simulation step. `mouseDeltaX/Y` is this step's equal slice of the
	frame's mouse movement, applied before the wish direction is built.
]=]
function DoomMovementController._simulateStep(
	self: InternalMovementController,
	rootPart: BasePart,
	dt: number,
	mouseDeltaX: number,
	mouseDeltaY: number
)
	local lookSink = self._lookSink
	if lookSink and (mouseDeltaX ~= 0 or mouseDeltaY ~= 0) then
		lookSink:StepLook(mouseDeltaX, mouseDeltaY)
	end
	local yaw = if lookSink then lookSink:GetYaw() else 0

	local isGrounded = self:_probeGrounded(rootPart)
	self._isGrounded = isGrounded

	if isGrounded then
		self._coyoteTimer = MovementConfig.CoyoteTime
		if self._airborne then
			self._airborne = false
			self._jumpsThisAirborne = 0
		end
	else
		self._coyoteTimer = math.max(0, self._coyoteTimer - dt)
	end

	-- Auto-bhop: while Space is held the buffer is refreshed every step, so the
	-- landing frame immediately re-jumps.
	if MovementConfig.AutoBhopEnabled and self._jumpHeld then
		self._jumpBufferTimer = MovementConfig.JumpBufferTime
	else
		self._jumpBufferTimer = math.max(0, self._jumpBufferTimer - dt)
	end

	local isRunning = not self._walkHeld

	local nextVx, nextVz = DoomMovementMath.stepHorizontalVelocity({
		vx = self._vx,
		vz = self._vz,
		forwardInput = self._forwardInput,
		strafeInput = self._strafeInput,
		yaw = yaw,
		isRunning = isRunning,
		isGrounded = isGrounded,
		dt = dt,
	}, MovementConfig)

	-- Air diagnostics for the HUD (cheap: same inputs, one extra pure call).
	if not isGrounded then
		local wishX, wishZ = DoomMovementMath.computeWishVelocity(
			self._forwardInput,
			self._strafeInput,
			yaw,
			isRunning,
			MovementConfig
		)
		local diag =
			DoomMovementMath.stepAirAccelerate(nextVx, nextVz, wishX, wishZ, MovementConfig, dt)
		self._airAddSpeed = diag.addSpeed
		self._airAccelSpeed = diag.accelSpeed
		self._airWishSpeedCapped = diag.wishSpeedCapped
		self._airCurrentSpeed = diag.currentSpeed
		self._airBlocked = diag.blocked
		-- "Air-strafing" = the Quake pattern: no forward input, a side input, and
		-- the accelerate step still added speed.
		self._isAirStrafing = diag.accelSpeed > 0
			and self._forwardInput == 0
			and self._strafeInput ~= 0
	else
		self._isAirStrafing = false
		self._airAddSpeed = 0
		self._airAccelSpeed = 0
		self._airBlocked = false
	end

	local targetPosition = rootPart.Position
	if isGrounded then
		local stepDelta = self:_tryStepUp(rootPart, nextVx, nextVz)
		if stepDelta then
			targetPosition += Vector3.new(0, stepDelta + 0.05, 0)
		else
			nextVx, nextVz = self:_resolveWallSlides(rootPart, nextVx, nextVz, dt)
		end
	else
		nextVx, nextVz = self:_resolveWallSlides(rootPart, nextVx, nextVz, dt)
	end

	self._vx = nextVx
	self._vz = nextVz

	local nextVy = rootPart.AssemblyLinearVelocity.Y
	local horizontalSpeed = math.sqrt(nextVx * nextVx + nextVz * nextVz)

	if MovementConfig.JumpEnabled and self._jumpBufferTimer > 0 and self._coyoteTimer > 0 then
		if not self._airborne then
			self._speedAtJumpStart = horizontalSpeed
			self._jumpsThisAirborne = 0
		end

		nextVy = MovementConfig.JumpVelocity
		self._jumpBufferTimer = 0
		self._coyoteTimer = 0
		self._isGrounded = false
		self._airborne = true
		self._jumpsThisAirborne += 1

		-- Track the speed difference between consecutive bhops, which is the
		-- number the acceptance criteria in spec 3.6 talk about.
		self._lastJumpSpeedGain = if self._jumpsThisAirborne > 1
			then horizontalSpeed - self._speedAtJumpStart
			else 0
	end

	rootPart.AssemblyLinearVelocity = Vector3.new(nextVx, nextVy, nextVz)

	-- Keep the character root upright and aligned with the look yaw.
	rootPart.CFrame = CFrame.new(targetPosition) * CFrame.Angles(0, yaw, 0)
	rootPart.AssemblyAngularVelocity = Vector3.zero
end

function DoomMovementController._onPreSimulation(self: InternalMovementController, frameDt: number)
	local rootPart = self._rootPart
	local humanoid = self._humanoid
	if not rootPart or not rootPart.Parent or not humanoid or not self._isAlive then
		return
	end

	if humanoid.WalkSpeed ~= 0 then
		humanoid.WalkSpeed = 0
	end

	local snapshot = self:_readInputs()
	self._forwardInput = snapshot.forward
	self._strafeInput = snapshot.strafe
	self._walkHeld = snapshot.walkKeyHeld
	self._jumpHeld = snapshot.jumpHeld

	if snapshot.jumpHeld then
		self._jumpBufferTimer = MovementConfig.JumpBufferTime
	end

	-- Accumulate the frame's mouse delta so nothing is lost on frames that run
	-- zero steps (for example when the renderer is faster than 120 Hz).
	if not snapshot.textBoxFocused then
		self._pendingMouseX += UserInputService:GetMouseDelta().X
		self._pendingMouseY += UserInputService:GetMouseDelta().Y
	end

	local ticks, remainder =
		MathUtil.advanceFixedStep(self._accumulator, frameDt, self._fixedStepOptions)
	self._accumulator = remainder
	self._stepsLastFrame = ticks

	if ticks <= 0 then
		return
	end

	local stepMouseX = self._pendingMouseX / ticks
	local stepMouseY = self._pendingMouseY / ticks
	self._pendingMouseX = 0
	self._pendingMouseY = 0

	for _ = 1, ticks do
		if not rootPart.Parent or not rootPart.Parent:IsA("Model") or not self._isAlive then
			break
		end
		self:_simulateStep(rootPart, FIXED_STEP, stepMouseX, stepMouseY)
	end

	if self._onStateUpdated then
		local speed = math.sqrt(self._vx * self._vx + self._vz * self._vz)
		self._onStateUpdated(speed, self._isGrounded)
	end
end

function DoomMovementController.GetTelemetry(self: InternalMovementController): MovementTelemetry
	local speed = math.sqrt(self._vx * self._vx + self._vz * self._vz)
	local yaw = if self._lookSink then self._lookSink:GetYaw() else 0
	return {
		HorizontalSpeed = speed,
		HorizontalSpeedQuakeUnits = speed * ScaleConfig.QuakeUnitsPerStud,
		ForwardInput = self._forwardInput,
		StrafeInput = self._strafeInput,
		IsGrounded = self._isGrounded,
		IsRunning = not self._walkHeld,
		IsAirStrafing = self._isAirStrafing,
		AirAddSpeed = self._airAddSpeed,
		AirAccelSpeed = self._airAccelSpeed,
		AirWishSpeedCapped = self._airWishSpeedCapped,
		AirCurrentSpeed = self._airCurrentSpeed,
		AirBlocked = self._airBlocked,
		LastJumpSpeedGain = self._lastJumpSpeedGain,
		JumpsThisAirborne = self._jumpsThisAirborne,
		SpeedAtJumpStart = self._speedAtJumpStart,
		SimulationHz = MovementConfig.FixedStepHz,
		LastFrameSteps = self._stepsLastFrame,
		WalkKeyHeld = self._walkHeld,
		JumpHeld = self._jumpHeld,
		Yaw = yaw,
	}
end

function DoomMovementController.Destroy(self: InternalMovementController)
	if self._destroyed then
		return
	end
	self._destroyed = true

	self:DetachCharacter()
	for _, conn in self._connections do
		conn:Disconnect()
	end
	table.clear(self._connections)
end

return DoomMovementController

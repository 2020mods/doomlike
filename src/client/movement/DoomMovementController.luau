--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local sharedRoot = ReplicatedStorage:WaitForChild("DoomlikeShared")
local MovementConfig = require(sharedRoot:WaitForChild("config"):WaitForChild("MovementConfig"))
local DoomMovementMath =
	require(sharedRoot:WaitForChild("movement"):WaitForChild("DoomMovementMath"))

export type MovementTelemetry = {
	HorizontalSpeed: number,
	ForwardInput: number,
	StrafeInput: number,
	IsGrounded: boolean,
	IsRunning: boolean,
}

export type MovementController = {
	AttachCharacter: (self: MovementController, character: Model) -> (),
	DetachCharacter: (self: MovementController) -> (),
	GetTelemetry: (self: MovementController) -> MovementTelemetry,
	Destroy: (self: MovementController) -> (),
}

type InternalMovementController = MovementController & {
	_getYaw: () -> number,
	_onStateUpdated: ((horizontalSpeed: number, isGrounded: boolean) -> ())?,
	_character: Model?,
	_rootPart: BasePart?,
	_humanoid: Humanoid?,
	_isAlive: boolean,
	_vx: number,
	_vz: number,
	_isGrounded: boolean,
	_isRunning: boolean,
	_forwardInput: number,
	_strafeInput: number,
	_coyoteTimer: number,
	_jumpBufferTimer: number,
	_raycastParams: RaycastParams,
	_connections: { RBXScriptConnection },
	_characterConnections: { RBXScriptConnection },
	_destroyed: boolean,
	_readInputs: (self: InternalMovementController) -> (number, number, boolean),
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
	_onPreSimulation: (self: InternalMovementController, dt: number) -> (),
}

local DoomMovementController = {}
DoomMovementController.__index = DoomMovementController

function DoomMovementController.new(
	getYaw: () -> number,
	onStateUpdated: ((horizontalSpeed: number, isGrounded: boolean) -> ())?
): MovementController
	local raycastParams = RaycastParams.new()
	raycastParams.FilterType = Enum.RaycastFilterType.Exclude
	raycastParams.IgnoreWater = true

	local self = (
		setmetatable({
			_getYaw = getYaw,
			_onStateUpdated = onStateUpdated,
			_character = nil,
			_rootPart = nil,
			_humanoid = nil,
			_isAlive = false,
			_vx = 0,
			_vz = 0,
			_isGrounded = true,
			_isRunning = MovementConfig.AlwaysRunDefault,
			_forwardInput = 0,
			_strafeInput = 0,
			_coyoteTimer = 0,
			_jumpBufferTimer = 0,
			_raycastParams = raycastParams,
			_connections = {},
			_characterConnections = {},
			_destroyed = false,
		}, DoomMovementController) :: any
	) :: InternalMovementController

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
				return
			end
			if MovementConfig.JumpEnabled and input.KeyCode == Enum.KeyCode.Space then
				self._jumpBufferTimer = MovementConfig.JumpBufferTime
			end
		end)
	)

	table.insert(
		self._connections,
		RunService.PreSimulation:Connect(function(dt: number)
			self:_onPreSimulation(dt)
		end)
	)

	return self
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
	self._raycastParams.FilterDescendantsInstances = { character }

	-- Disable default Humanoid locomotion so no competing controller fights our physics.
	humanoid.WalkSpeed = 0
	humanoid.AutoRotate = false
	humanoid.UseJumpPower = true
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0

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

	self._character = nil
	self._rootPart = nil
	self._humanoid = nil
	self._isAlive = false
	self._vx = 0
	self._vz = 0
	self._raycastParams.FilterDescendantsInstances = {}
end

function DoomMovementController._readInputs(
	self: InternalMovementController
): (number, number, boolean)
	if UserInputService:GetFocusedTextBox() ~= nil then
		return 0, 0, MovementConfig.AlwaysRunDefault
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

	local isRunning = if MovementConfig.AlwaysRunDefault then not shiftHeld else shiftHeld

	return forward, strafe, isRunning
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

	-- R6 feet sit ~3.0 studs below HumanoidRootPart center.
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

	-- Check that space at MaxStepHeight above feet is clear.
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

	-- Raycast down onto the step top surface to find exact height.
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

		-- Only treat near-vertical surfaces as walls (ignore walkable floors/slopes).
		local maxSlopeCos = math.cos(math.rad(MovementConfig.MaxSlopeAngleDeg))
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

function DoomMovementController._onPreSimulation(self: InternalMovementController, dt: number)
	local rootPart = self._rootPart
	local humanoid = self._humanoid
	if not rootPart or not rootPart.Parent or not humanoid or not self._isAlive then
		return
	end

	-- Keep Humanoid passive in case any external script resets WalkSpeed.
	if humanoid.WalkSpeed ~= 0 then
		humanoid.WalkSpeed = 0
	end

	local forwardInput, strafeInput, isRunning = self:_readInputs()
	self._forwardInput = forwardInput
	self._strafeInput = strafeInput
	self._isRunning = isRunning

	local isGrounded = self:_probeGrounded(rootPart)
	self._isGrounded = isGrounded

	if isGrounded then
		self._coyoteTimer = MovementConfig.CoyoteTime
	else
		self._coyoteTimer = math.max(0, self._coyoteTimer - dt)
	end

	if self._jumpBufferTimer > 0 then
		self._jumpBufferTimer = math.max(0, self._jumpBufferTimer - dt)
	end

	local yaw = self._getYaw()
	local nextVx, nextVz = DoomMovementMath.stepHorizontalVelocity({
		vx = self._vx,
		vz = self._vz,
		forwardInput = forwardInput,
		strafeInput = strafeInput,
		yaw = yaw,
		isRunning = isRunning,
		isGrounded = isGrounded,
		dt = dt,
	}, MovementConfig)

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

	local currentVelocity = rootPart.AssemblyLinearVelocity
	local nextVy = currentVelocity.Y

	if MovementConfig.JumpEnabled and self._jumpBufferTimer > 0 and self._coyoteTimer > 0 then
		nextVy = MovementConfig.JumpVelocity
		self._jumpBufferTimer = 0
		self._coyoteTimer = 0
		self._isGrounded = false
	end

	rootPart.AssemblyLinearVelocity = Vector3.new(nextVx, nextVy, nextVz)

	-- Keep character root upright and aligned with camera yaw.
	rootPart.CFrame = CFrame.new(targetPosition) * CFrame.Angles(0, yaw, 0)
	rootPart.AssemblyAngularVelocity = Vector3.zero

	local horizontalSpeed = math.sqrt(nextVx * nextVx + nextVz * nextVz)
	if self._onStateUpdated then
		self._onStateUpdated(horizontalSpeed, isGrounded)
	end
end

function DoomMovementController.GetTelemetry(self: InternalMovementController): MovementTelemetry
	return {
		HorizontalSpeed = math.sqrt(self._vx * self._vx + self._vz * self._vz),
		ForwardInput = self._forwardInput,
		StrafeInput = self._strafeInput,
		IsGrounded = self._isGrounded,
		IsRunning = self._isRunning,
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

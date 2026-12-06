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
	* Wall sliding and step-up run after the pure math step.
	* The controller never branches on the mode. It holds a resolved
	  `MovementProfile` and asks `DoomMovementMath.stepMode` to advance the
	  velocity; the profile's `Family` selects the DOOM or the GoldSrc model.
	  Swapping the mode means swapping the profile, nothing else.

	Network ownership: the client simulates its own character, which is Roblox's
	default for player characters. Server-side movement validation is a later step.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local sharedRoot = ReplicatedStorage:WaitForChild("DoomlikeShared")
local configRoot = sharedRoot:WaitForChild("config")
local MovementConfig = require(configRoot:WaitForChild("MovementConfig"))
local MovementProfiles = require(configRoot:WaitForChild("MovementProfiles"))
local R6BodyCollider = require(script.Parent:WaitForChild("R6BodyCollider"))
local SinglePartBody = require(script.Parent:WaitForChild("SinglePartBody"))
local ScaleConfig = require(configRoot:WaitForChild("ScaleConfig"))
local DoomMovementMath =
	require(sharedRoot:WaitForChild("movement"):WaitForChild("DoomMovementMath"))
local GoldSrcMovement = require(sharedRoot:WaitForChild("movement"):WaitForChild("GoldSrcMovement"))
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
	ProfileId: string,
	FamiliesModel: string,
	LastFrameSteps: number,
	WalkKeyHeld: boolean,
	JumpHeld: boolean,
	IsDucking: boolean,
	JumpStaminaMs: number,
	-- Yaw in radians, owned by the fixed-step loop (distributed from mouse input).
	Yaw: number,
}

export type MovementController = {
	AttachCharacter: (self: MovementController, character: Model) -> (),
	DetachCharacter: (self: MovementController) -> (),
	GetTelemetry: (self: MovementController) -> MovementTelemetry,
	SetLookSink: (self: MovementController, sink: LookSink) -> (),
	-- Swaps the whole movement model by swapping the profile. Returns false if
	-- the profile id is unknown, leaving the current one in place.
	SetProfile: (self: MovementController, profileId: MovementProfiles.ProfileId) -> boolean,
	GetProfileId: (self: MovementController) -> MovementProfiles.ProfileId,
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
	duckHeld: boolean,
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
	_lastModel: string,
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
	_bodyCollider: any,
	_singlePartBody: any,
	_profile: MovementProfiles.MovementProfile,
	-- The engine-side state: velocities in MAP UNITS, duck/fatigue timers, the
	-- jump and duck button edges. Everything Roblox-facing converts at the
	-- boundary; nothing above this line thinks in studs.
	_engineState: any,
	_moveVars: any,
	_hullHeightUnits: number,
	_duckHeld: boolean,
	-- Camera eye offset above the hull centre, in STUDDS, refreshed every step
	-- from the engine's view_ofs.
	_viewOffsetStuds: number,
	-- Root -> soles distance for the ACTIVE profile's body. Cached because the
	-- body is rebuilt from the profile hull on every attach/profile change.
	_feetOffset: number,
	_bodyRadius: number,
	_stepSeconds: number,
	_setProfileInternal: (
		self: InternalMovementController,
		profile: MovementProfiles.MovementProfile
	) -> (),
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
	_tryStepDown: (self: InternalMovementController, rootPart: BasePart) -> number?,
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

-- The step is a property of the ACTIVE PROFILE, not a compile-time constant:
-- the campaign runs a 60 Hz model, the parkour mode a 100 Hz GoldSrc model.
local DEFAULT_PROFILE = MovementProfiles.DefaultProfileId

-- Step probe resolution lives in MovementConfig so it can be tuned without
-- touching this file.
local STEP_PROBE_SAMPLES = MovementConfig.StepProbeSamples
local STEP_PROBE_LIFT = MovementConfig.StepProbeLift
local STEP_PROBE_MIN_STEP = MovementConfig.StepProbeMinStep
-- How far past the blocking face the downward probe looks for the tread. Must be
-- shorter than the shallowest tread we expect to walk on (1.0 stud in the arena).
local TREAD_CLEARANCE = 0.35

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
				1 / (MovementProfiles.get(DEFAULT_PROFILE) :: any).SimulationRate,
				MovementConfig.MaxStepsPerFrame,
				MovementConfig.MaxAccumulatedSeconds
			),
			_pendingMouseX = 0,
			_pendingMouseY = 0,
			_walkHeld = false,
			_jumpHeld = false,
			_onStateUpdated = nil,
			_profile = MovementProfiles.get(DEFAULT_PROFILE) :: MovementProfiles.MovementProfile,
			_engineState = GoldSrcMovement.newState(0, 0, 0, true),
			_moveVars = MovementProfiles.toMoveVars(
				MovementProfiles.get(DEFAULT_PROFILE) :: MovementProfiles.MovementProfile
			),
			_hullHeightUnits = GoldSrcMovement.STANDING_HULL,
			_duckHeld = false,
			_viewOffsetStuds = GoldSrcMovement.STANDING_VIEW / 13.2,
			_stepSeconds = 1 / (MovementProfiles.get(DEFAULT_PROFILE) :: any).SimulationRate,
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

	--[=[
		Two things have to be true before a custom controller can work at all.
		Both were missing, and together they explain "the physics is terrible".

		1. THE HUMANOID MUST STOP SIMULATING.
		   Humanoid.EvaluateStateMachine = false is the documented switch that
		   disables the Humanoid's own physics, its floor/ladder sensors, its
		   automatic CanCollide changes and its state transitions, while leaving
		   health, appearance, camera and input wiring intact. Without it the
		   Humanoid keeps applying its own forces and re-asserting its own
		   collision layout between our writes -- the controller and the engine
		   fight over the same character every frame.

		2. THE BODY MUST BE ONE PART.
		   A six-part R6 rig is six convex shapes welded together. Even with the
		   Humanoid disabled, the engine still resolves each of them against the
		   world: legs catch on step edges and limbs wedge in corners. Replacing
		   the rig with a single GoldSrc-sized box removes that entire class of
		   bug: one shape, one contact, one place where collisions are decided.
	]=]
	humanoid.EvaluateStateMachine = false
	humanoid.PlatformStand = true
	humanoid.AutoRotate = false
	humanoid.WalkSpeed = 0
	humanoid.UseJumpPower = true
	humanoid.JumpPower = 0
	humanoid.JumpHeight = 0
	-- Disable the states that could otherwise hijack the character.
	for _, state in
		{
			Enum.HumanoidStateType.Climbing,
			Enum.HumanoidStateType.Jumping,
			Enum.HumanoidStateType.FallingDown,
			Enum.HumanoidStateType.Ragdoll,
			Enum.HumanoidStateType.GettingUp,
			Enum.HumanoidStateType.Swimming,
		}
	do
		pcall(function()
			humanoid:SetStateEnabled(state, false)
		end)
	end

	--[=[
		Body size follows the PROFILE, not one global constant.

		The two families do not share a player box: DOOM's marine is 56 units tall
		(radius 16), GoldSrc's hull is 72 (32x32). Building a fixed 72-unit body
		for both made the campaign player 28.6% taller than the character the
		campaign's speeds and step height were derived from, which is why
		campaign steps felt like they were sized for the wrong person.

		ScaleConfig.Body...() does the conversion, so a scale change still moves
		the body with the model; MovementConfig keeps the 72-unit defaults for
		anything that reads it before a profile is resolved.
	]=]
	if MovementConfig.SinglePartBody then
		if not self._singlePartBody then
			self._singlePartBody = SinglePartBody.new()
		end
		local hull = self._profile.StandingHullStuds
		self._feetOffset = hull.height * 0.5
		self._bodyRadius = hull.width * 0.5 + 0.06
		local bodyPart = self._singlePartBody:Apply(character, {
			Width = hull.width,
			Height = hull.height,
			Depth = hull.width,
			FeetOffset = self._feetOffset,
		})
		if bodyPart then
			-- The eye is view_ofs above the hull CENTRE: 28/72 of the way up a
			-- standing GoldSrc hull, 12/36 in a duck. The camera reads these two
			-- attributes; the ratio form is kept because it survives a body
			-- resize on its own.
			bodyPart:SetAttribute("DoomlikeEyeRatio", 64 / 72)
			bodyPart:SetAttribute("DoomlikeEyeOffsetStuds", GoldSrcMovement.STANDING_VIEW / 13.2)
			bodyPart:SetAttribute("DoomlikeFamily", self._profile.Family)
		end
		if bodyPart then
			-- From here on the body IS the root. Everything else in this module
			-- works off a single part, exactly as a Quake player hull does.
			rootPart = bodyPart
			self._rootPart = bodyPart
			-- If the body has real collision, the legacy anchored hull must NOT
			-- exist as well: two colliders on one character fight each other.
			if self._bodyCollider then
				self._bodyCollider:Restore()
				self._bodyCollider = nil
			end
		end
	else
		if not self._bodyCollider then
			self._bodyCollider = R6BodyCollider.new()
		end
		local profileForHull = self._profile
		self._bodyCollider:Apply(character, {
			Width = profileForHull.StandingHullStuds.width,
			Height = profileForHull.StandingHullStuds.height,
			Depth = profileForHull.StandingHullStuds.width,
		})
	end

	-- The project owns gravity. This MUST be set on the client too: if only the
	-- server did it, a client whose Workspace.Gravity still held Roblox's 196.2
	-- would apply the jump impulse against a 3.2x stronger pull and produce a
	-- 0.33-stud hop instead of the designed apex. That is the "the jump is tiny"
	-- play-test report, and it is why this is set here and defended every step.
	workspace.Gravity = MovementConfig.Gravity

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
	if self._bodyCollider then
		self._bodyCollider:Restore()
	end
	if self._singlePartBody then
		self._singlePartBody:Restore()
	end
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
			duckHeld = false,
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
		-- Ctrl is a duck in CS; LeftControl is also the default Roblox crouch
		-- bind, so muscle memory from either game works.
		duckHeld = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
			or UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt)
			or UserInputService:IsKeyDown(Enum.KeyCode.C),
		textBoxFocused = false,
	}
end

function DoomMovementController._probeGrounded(
	self: InternalMovementController,
	rootPart: BasePart
): boolean
	local result = workspace:Spherecast(
		rootPart.Position,
		self._bodyRadius * 0.65,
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
	PM_Friction's edge probe, verbatim: a trace from the feet, offset 16 units
	along the direction of travel, straight down 34 units. If it finds nothing,
	friction is multiplied by edgefriction (2 in CS), which is what makes a player
	stop at the lip of a ledge instead of drifting over it.

	The engine traces a point hull; this uses a small sphere so a 0.05-stud gap
	between two brushes does not read as a 2x friction cliff.
]=]
function DoomMovementController._probeGroundAhead(
	self: InternalMovementController,
	rootPart: BasePart,
	vxStuds: number,
	vzStuds: number
): boolean
	local speed = math.sqrt(vxStuds * vxStuds + vzStuds * vzStuds)
	if speed < 1e-3 then
		return true
	end
	local dirX, dirZ = vxStuds / speed, vzStuds / speed
	local feet = rootPart.Position - Vector3.new(0, self._feetOffset, 0)
	local origin = feet + Vector3.new(dirX, 0, dirZ) * (16 / 13.2)
	local result = workspace:Spherecast(
		origin + Vector3.new(0, 0.05, 0),
		0.15,
		Vector3.new(0, -(34 / 13.2), 0),
		self._raycastParams
	)
	return result ~= nil
end

--[=[
	PM_UnDuck's headroom test: can the 72-unit standing hull exist at the player's
	current origin? If a ceiling is closer than the standing height, the player
	stays in the duck hull -- this is why CS lets you crawl under low geometry and
	does not pop you into the ceiling when you release Ctrl.
]=]
function DoomMovementController._canStand(
	self: InternalMovementController,
	rootPart: BasePart
): boolean
	local feet = rootPart.Position - Vector3.new(0, self._feetOffset, 0)
	local standingStuds = (GoldSrcMovement.STANDING_HULL / 13.2) + 0.02
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = self._raycastParams.FilterDescendantsInstances
	params.IgnoreWater = true
	local hit = workspace:Spherecast(
		feet + Vector3.new(0, 0.05, 0),
		self._bodyRadius * 0.8,
		Vector3.new(0, standingStuds, 0),
		params
	)
	return hit == nil
end

--[=[
	Automatic step-up (spec section 2, "Шаг-ступенька").

	Why a height scan and not a sphere sweep
	----------------------------------------
	A spherecast whose centre sits just above the soles always overlaps the floor
	the character is standing on, so it reports a hit at distance zero and the
	step-up either never fires or fires on flat ground. That was a real bug in the
	previous two revisions of this function; it also started its probe at
	`feet + 0.6`, which silently ignored every step shorter than 0.6 studs.

	This version casts a fan of horizontal rays from the soles upwards:

	    for each sample height h in [0, MaxStepHeight]:
	        cast a ray forward from feet + h
	        record whether it is blocked

	  * blocked all the way to the top  -> wall, not a step  -> nil
	  * clear at some height            -> the obstacle ends there; the step top is
	                                       at or below it, so raycast down onto the
	                                       actual surface and use that exact height
	  * clear everywhere                -> nothing to step onto     -> nil

	The scan is monotonic: as soon as a ray is clear, everything above it is too
	(rays are horizontal and the obstacle is a solid), so the first clear sample
	gives an upper bound for the step height without needing a binary search.

	Returns the exact height of the surface to snap onto, or nil.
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

	local feetY = rootPart.Position.Y - self._feetOffset
	local probeDistance = MovementConfig.StepProbeDistance

	local maxStep = MovementConfig.MaxStepHeight
	local sampleCount = STEP_PROBE_SAMPLES
	local clearHeight: number? = nil
	-- Distance to the nearest blocked sample. Everything beyond it is already on
	-- top of the obstacle, which is exactly where the tread is.
	local blockDistance = probeDistance

	for sample = 0, sampleCount do
		local height = maxStep * (sample / sampleCount)
		local origin =
			Vector3.new(rootPart.Position.X, feetY + height + STEP_PROBE_LIFT, rootPart.Position.Z)
		local hit = workspace:Raycast(origin, dir * probeDistance, self._raycastParams)
		if not hit then
			clearHeight = height
			break
		end
		blockDistance = math.min(blockDistance, hit.Distance)
	end

	-- Blocked at every sampled height up to MaxStepHeight: this is a wall (or an
	-- obstacle taller than we are allowed to climb), so do not step up.
	if not clearHeight then
		return nil
	end

	-- Clear at the very first sample means there is nothing in front at all.
	if clearHeight < STEP_PROBE_MIN_STEP then
		return nil
	end

	-- Find the actual top surface just past where the lowest blocked ray stopped.
	--
	-- A SINGLE downward ray is not enough, and that was the second real
	-- step-up bug: the ray is one mathematical line, so it misses a step whose
	-- tread is narrow, and it misses entirely when the clamp lands it on the
	-- floor in front of the riser. Instead we sample a short series of distances
	-- across the tread and keep the best surface that is a valid step height.
	local maxSlopeCos = math.cos(math.rad(MovementConfig.MaxSlopeAngleDeg))
	local bestHeight: number? = nil
	local bestDistance = 0
	local DROP_SAMPLES = 4

	for sample = 0, DROP_SAMPLES do
		local frac = sample / DROP_SAMPLES
		local dropDistance = math.min(
			blockDistance + TREAD_CLEARANCE + (probeDistance - blockDistance) * frac,
			probeDistance
		)
		local downOrigin = Vector3.new(
			rootPart.Position.X + dirX * dropDistance,
			feetY + maxStep + 0.4,
			rootPart.Position.Z + dirZ * dropDistance
		)
		local surfaceHit =
			workspace:Raycast(downOrigin, Vector3.new(0, -(maxStep + 0.8), 0), self._raycastParams)
		if surfaceHit and surfaceHit.Normal.Y >= maxSlopeCos then
			local candidate = surfaceHit.Position.Y - feetY
			-- Accept the HIGHEST surface that is still a legal step: that is the
			-- tread of the step being climbed, not the floor we came from.
			if candidate > 0.02 and candidate <= maxStep + 1e-3 then
				if not bestHeight or candidate > bestHeight then
					bestHeight = candidate
					bestDistance = dropDistance
				end
			end
		end
	end

	if not bestHeight then
		return nil
	end
	local stepHeight = bestHeight
	local surfaceHit = {
		Position = Vector3.new(
			rootPart.Position.X + dirX * bestDistance,
			feetY + stepHeight,
			rootPart.Position.Z + dirZ * bestDistance
		),
	}

	-- Confirm the whole R6 body fits on the new surface, not just its centre.
	local headroomOrigin =
		Vector3.new(surfaceHit.Position.X, surfaceHit.Position.Y + 0.1, surfaceHit.Position.Z)
	local headroomHit =
		workspace:Raycast(headroomOrigin, Vector3.new(0, R6_BODY_HEIGHT, 0), self._raycastParams)
	if headroomHit then
		return nil
	end

	return stepHeight
end

--[=[
	Step-down snap.

	Without this, walking DOWN a staircase makes the character briefly airborne on
	every tread: the ground probe misses, the controller drops into the air branch,
	and descending feels like falling. DOOM has no such problem because floor height
	is resolved continuously.

	When grounded and moving, we look for the floor just below the soles and snap
	the root down onto it, as long as the drop is no deeper than MaxStepHeight. A
	plain downward ray is used rather than a spherecast, because a sphere centred
	near the soles overlaps the floor it is standing on and would always hit.

	Returns the vertical offset to apply (negative), or nil.
]=]
function DoomMovementController._tryStepDown(
	self: InternalMovementController,
	rootPart: BasePart
): number?
	if not MovementConfig.StepDownEnabled then
		return nil
	end

	local feetY = rootPart.Position.Y - self._feetOffset
	local origin = Vector3.new(rootPart.Position.X, feetY + 0.25, rootPart.Position.Z)
	local snapDistance = MovementConfig.MaxStepHeight + 0.6

	local hit = workspace:Raycast(origin, Vector3.new(0, -snapDistance, 0), self._raycastParams)
	if not hit then
		return nil
	end

	local maxSlopeCos = math.cos(math.rad(MovementConfig.MaxSlopeAngleDeg))
	if hit.Normal.Y < maxSlopeCos then
		return nil
	end

	local drop = hit.Position.Y - feetY
	-- Only snap for genuine small drops; a real ledge must stay a real fall.
	if drop < -0.02 and drop >= -MovementConfig.MaxStepHeight then
		return drop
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
			self._bodyRadius,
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

	The step is the engine's, in the engine's units:

	  * the inputs cross into map units the way the GoldSrc client sends them --
	    a full key is +-400 (cl_forwardspeed), which PM_CheckParameters turns
	    into the weapon's max speed; the duck is a BUTTON, and PM_Duck owns the
	    0.4 s transition and the x0.333 speed multiplier;
	  * velocities live in map units in `_engineState` and only become studs at
	    the two places Roblox needs them (the root's velocity and the probes);
	  * vertical velocity is the engine's: PM_Jump writes it, the ground zeroes
	    it, and between those Roblox integrates gravity.

	There is no jump buffer and no coyote time any more. Both were invented for a
	DOOM-derived controller; in CS a jump happens only while the key is down and
	only when the player is on the ground, and `oldbuttons` makes you release the
	key before the next one. The campaign keeps its auto-hop by faking that
	release (profile.AutoBhop), which is the only difference between the modes
	here.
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

	local profile = self._profile
	local state = self._engineState
	local vars = self._moveVars
	local studsPerUnit = ScaleConfig.StudsPerMapUnit

	-- Roblox yaw (0 = -Z) -> GoldSrc yaw (0 = +X): gs = roblox + 90 degrees.
	-- Getting this wrong turns every air-strafe into a ground-speed strafe.
	local gsYaw = yaw + math.pi / 2

	-- 1. Ground, edge and headroom probes, all in studs.
	local isGrounded = self:_probeGrounded(rootPart)
	local groundAhead = isGrounded and self:_probeGroundAhead(rootPart, self._vx, self._vz)
	local canStand = self:_canStand(rootPart)

	self._isGrounded = isGrounded
	if isGrounded and self._airborne then
		self._airborne = false
		self._jumpsThisAirborne = 0
	end

	-- 2. Build the command exactly as the client does: +-400 per key.
	-- A pressed duck multiplies BOTH horizontal axes by PLAYER_DUCKING_MULTIPLIER
	-- inside PM_Duck, so the raw +-400 is what has to be sent.
	local cmd = {
		forward = self._forwardInput * 400,
		side = self._strafeInput * 400,
		yaw = gsYaw,
		jump = self._jumpHeld,
		duck = self._duckHeld,
	}

	-- 3. Auto-bhop (campaign only): fake a key release on the landing frame so
	-- PM_Jump's oldbuttons gate lets the jump through. A CS hop cannot use this;
	-- that is the whole skill.
	if profile.AutoBhop and self._jumpHeld and isGrounded then
		state.jumpHeldLastStep = false
	end

	local world = {
		onGround = isGrounded,
		groundAhead = if isGrounded then groundAhead else false,
		canStand = canStand,
	}

	local result = GoldSrcMovement.step(state, cmd, vars, world, dt)
	state = result.state
	self._engineState = state
	self._hullHeightUnits = result.hullHeightUnits
	self._lastModel = if isGrounded then "GoldSrcGround" else "GoldSrcAir"

	-- 4. Duck transition: the engine moves the origin, not the body. On the
	-- frame the hull changes size the feet stay put and the centre shifts 18
	-- units (1.3636 studs). Skipping this makes the player sink into the floor
	-- when crouching and clip the ceiling when standing up.
	local originShiftStuds = result.events.duckOriginDeltaUnits * studsPerUnit
	if originShiftStuds ~= 0 then
		local shifted = rootPart.Position + Vector3.new(0, originShiftStuds, 0)
		rootPart.CFrame = CFrame.new(shifted) * CFrame.Angles(0, yaw, 0)
		if self._singlePartBody then
			self._singlePartBody:SetHeight(
				result.hullHeightUnits * studsPerUnit,
				result.hullHeightUnits * studsPerUnit * 0.5
			)
			self._feetOffset = result.hullHeightUnits * studsPerUnit * 0.5
		end
	end

	-- 5. The jump: one exact impulse, written straight into vertical velocity.
	local currentVy = rootPart.AssemblyLinearVelocity.Y
	local nextVy = currentVy
	if result.events.jumped then
		nextVy = state.vz * studsPerUnit
		self._speedAtJumpStart = math.sqrt(self._vx * self._vx + self._vz * self._vz)
		self._jumpsThisAirborne += 1
		self._airborne = true
		self._isGrounded = false
	end

	-- 6. Horizontal velocity in studs, and the Roblox-side obstacles.
	local nextVx = state.vx * studsPerUnit
	local nextVz = state.vy * studsPerUnit

	-- The horizontal axes: engine +X is Roblox -Z, engine +Y is Roblox +X.
	-- Applying the engine vector without this swap makes WASD strafe-relative.
	local worldVx = nextVz
	local worldVz = nextVx

	if isGrounded then
		local stepDelta = self:_tryStepUp(rootPart, worldVx, worldVz)
		if stepDelta then
			rootPart.CFrame = rootPart.CFrame + Vector3.new(0, stepDelta + 0.02, 0)
		else
			worldVx, worldVz = self:_resolveWallSlides(rootPart, worldVx, worldVz, dt)
			local stepDown = self:_tryStepDown(rootPart)
			if stepDown then
				rootPart.CFrame = rootPart.CFrame + Vector3.new(0, stepDown, 0)
			end
		end
	else
		worldVx, worldVz = self:_resolveWallSlides(rootPart, worldVx, worldVz, dt)
	end

	-- Convert back to engine axes for the state so the next step starts from
	-- whatever the collision resolution actually allowed.
	state.vx = worldVz / studsPerUnit
	state.vy = worldVx / studsPerUnit

	self._vx = worldVx
	self._vz = worldVz

	self._airAddSpeed = result.airAddSpeed * studsPerUnit
	self._airAccelSpeed = result.airAccelSpeed * studsPerUnit
	self._airWishSpeedCapped = if result.airAddSpeed > 0
		then (result.airAddSpeed + result.airAccelSpeed) * studsPerUnit
		else 0
	self._isAirStrafing = result.airAccelSpeed > 0
		and self._forwardInput == 0
		and self._strafeInput ~= 0

	rootPart.AssemblyLinearVelocity = Vector3.new(worldVx, nextVy, worldVz)
	rootPart.CFrame = CFrame.new(rootPart.Position) * CFrame.Angles(0, yaw, 0)
	rootPart.AssemblyAngularVelocity = Vector3.zero

	if self._bodyCollider then
		self._bodyCollider:Sync(rootPart, self._feetOffset)
	end

	-- 7. The camera reads this: view_ofs above the hull centre, in studs.
	-- Standing 28/72 of the way up a 72-unit hull is 0.3889 -> the eye sits
	-- 2.121 studs above a 5.4545-stud body, i.e. 64 units above the soles.
	local eyeUnits = result.viewOffsetUnits
	self._viewOffsetStuds = eyeUnits * studsPerUnit
	if rootPart:GetAttribute("DoomlikeBody") then
		rootPart:SetAttribute("DoomlikeEyeOffsetStuds", self._viewOffsetStuds)
		rootPart:SetAttribute("DoomlikeFamily", profile.Family)
		rootPart:SetAttribute("DoomlikeEyeRatio", (eyeUnits / result.hullHeightUnits) + 0.5)
	end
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
	-- Defend the gravity contract: a plugin, another script or a Studio session
	-- can restore the default at any time, and the symptom is a silently tiny
	-- jump. One comparison per frame is free.
	if workspace.Gravity ~= MovementConfig.Gravity then
		workspace.Gravity = MovementConfig.Gravity
	end

	local snapshot = self:_readInputs()
	self._forwardInput = snapshot.forward
	self._strafeInput = snapshot.strafe
	self._walkHeld = snapshot.walkKeyHeld
	self._jumpHeld = snapshot.jumpHeld
	self._duckHeld = snapshot.duckHeld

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
		self:_simulateStep(rootPart, self._stepSeconds, stepMouseX, stepMouseY)
	end

	if self._onStateUpdated then
		local speed = math.sqrt(self._vx * self._vx + self._vz * self._vz)
		self._onStateUpdated(speed, self._isGrounded)
	end
end

--[=[
	Swaps the active movement profile. Everything mode-specific -- simulation
	rate, speeds, friction model, gravity, jump impulse, step height, auto-bhop
	-- comes from the profile, so switching modes never touches the simulation
	loop. Rebuilds the fixed-step options for the new rate.
]=]
function DoomMovementController._setProfileInternal(
	self: InternalMovementController,
	profile: MovementProfiles.MovementProfile
)
	self._profile = profile
	self._moveVars = MovementProfiles.toMoveVars(profile)
	-- A profile swap mid-run changes hull, jump and friction, so the engine
	-- state must not carry a half-finished duck or a stale fatigue timer into
	-- the new rules.
	local wasGrounded = self._engineState ~= nil and self._engineState.onGround
	self._engineState = GoldSrcMovement.newState(0, 0, 0, wasGrounded)
	self._hullHeightUnits = GoldSrcMovement.STANDING_HULL
	self._vx = 0
	self._vz = 0
	self._stepSeconds = 1 / profile.SimulationRate
	self._fixedStepOptions = MathUtil.createFixedStepOptions(
		self._stepSeconds,
		MovementConfig.MaxStepsPerFrame,
		MovementConfig.MaxAccumulatedSeconds
	)
	-- Reset the accumulator so a rate change cannot dump a burst of catch-up.
	self._accumulator = 0
end

function DoomMovementController.SetProfile(
	self: InternalMovementController,
	profileId: MovementProfiles.ProfileId
): boolean
	local profile = MovementProfiles.get(profileId)
	if not profile then
		return false
	end
	self:_setProfileInternal(profile)
	return true
end

function DoomMovementController.GetProfileId(self: InternalMovementController): string
	return self._profile.Id
end

function DoomMovementController.GetTelemetry(self: InternalMovementController): MovementTelemetry
	local speed = math.sqrt(self._vx * self._vx + self._vz * self._vz)
	local yaw = if self._lookSink then self._lookSink:GetYaw() else 0
	return {
		HorizontalSpeed = speed,
		-- The HUD's "u/s" readout: studs back into ENGINE units. 1 unit is
		-- 1/13.2 stud, so at 250 u/s the number says 250.
		HorizontalSpeedQuakeUnits = speed * ScaleConfig.MapUnitsPerStud,
		IsDucking = self._engineState ~= nil and self._engineState.ducked,
		JumpStaminaMs = if self._engineState ~= nil then self._engineState.staminaMs else 0,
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
		SimulationHz = 1 / self._stepSeconds,
		ProfileId = self._profile.Id,
		FamiliesModel = self._lastModel,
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

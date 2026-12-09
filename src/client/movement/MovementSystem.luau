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
	  Position and ALL THREE velocity components are written from the core's
	  result: the core owns gravity, slopes and vertical collision response, and
	  Roblox never integrates the player's own motion.
	* Auto-bhop: while Space is held the jump buffer is refreshed every step, so
	  the character re-jumps the instant it touches the ground (spec 3.1 item 5).
	* Wall sliding and step-up run after the pure math step.
	* The controller never branches on the mode. It holds a resolved
	  `MovementProfile` and asks `GoldSrcPlayerMove.step` to advance the
	  position and velocity; the profile decides the parameter set. Swapping the
	  mode means swapping the profile, nothing else.
	* Everything about the move -- friction, acceleration, the jump, the duck,
	  the stair climb and PM_FlyMove's collision resolution -- happens inside
	  `src/shared/movement`. This module only converts units and input, and
	  writes the resulting CFrame and velocity into the character.

	Network ownership: the client simulates its own character, which is Roblox's
	default for player characters. Server-side movement validation is a later step.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local sharedRoot = ReplicatedStorage:WaitForChild("Shared")
local configRoot = sharedRoot:WaitForChild("config")
local MovementConfig = require(configRoot:WaitForChild("MovementConfig"))
local MovementProfiles = require(configRoot:WaitForChild("MovementProfiles"))
local CharacterCollider = require(script.Parent:WaitForChild("CharacterCollider"))
local CharacterBody = require(script.Parent:WaitForChild("CharacterBody"))
local ScaleConfig = require(configRoot:WaitForChild("ScaleConfig"))
local CameraConfig = require(configRoot:WaitForChild("CameraConfig"))
local GoldSrcMovement = require(sharedRoot:WaitForChild("movement"):WaitForChild("GoldSrcMovement"))
local CollisionWorld = require(sharedRoot:WaitForChild("movement"):WaitForChild("CollisionWorld"))
local GoldSrcPlayerMove =
	require(sharedRoot:WaitForChild("movement"):WaitForChild("GoldSrcPlayerMove"))
local CollisionAdapter = require(script.Parent:WaitForChild("CollisionAdapter"))

-- The movement core takes its collaborators by injection rather than by
-- `require`, so that the offline tests can hand it the same modules without a
-- Roblox DataModel. This is the one place the real ones are wired in.
GoldSrcPlayerMove.init(CollisionWorld, GoldSrcMovement)

-- Recorded so the diagnostics dump can prove the injection happened in THIS
-- context. A player-move that was never initialised fails at the first step
-- with "attempt to index nil", and that is indistinguishable in Output from a
-- wrong world until you can see which of the two was missing.
local PLAYER_MOVE_INJECTED = true
local MathUtil = require(sharedRoot:WaitForChild("util"):WaitForChild("MathUtil"))
-- The speedometer's rules, so the HUD and the engine agree on what a jump
-- gained rather than each computing it.
local Speedometer = require(sharedRoot:WaitForChild("maps"):WaitForChild("Speedometer"))
local ActionLog = require(sharedRoot:WaitForChild("diagnostics"):WaitForChild("ActionLog"))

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
	--[=[
		THE TWO NUMBERS A BHOP HUD CHANGES ITS MIND ON.

		`JumpsThisAirborne` above is the engine's own count and it RESETS to
		zero on the ground, which makes it useless as a session total: the
		counter would flicker 0, 1, 0, 1 for a player who is bhopping
		perfectly. These two are the monotonic versions the speedometer reads:

		  JumpsTotal        every jump the engine applied, since the character
		                    was created -- never reset, never inferred;
		  LandedTicksAgo    how many fixed steps ago the body last touched the
		                    ground, or a large number while it never has. A
		                    take-off one tick after a landing is a bhop; the
		                    same take-off ten ticks later is a normal jump.
	]=]
	JumpsTotal: number,
	LandedTicksAgo: number,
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
	--[=[
		The three axes the input mapping produces, as short words.

		Not diagnostics for their own sake: a mirrored input axis is invisible in
		a yaw readout (0 deg is 0 deg whether forward is forward or backward),
		and this project shipped that exact bug through three play-tests. Naming
		the world axis that W, D and the camera each follow makes it obvious at
		a glance, with no numbers to compare.
	]=]
	WorldForward: string,
	WorldRight: string,
	CameraForward: string,
}

export type MovementController = {
	AttachCharacter: (self: MovementController, character: Model) -> (),
	DetachCharacter: (self: MovementController) -> (),
	GetTelemetry: (self: MovementController) -> MovementTelemetry,
	-- The wide, fragile view used by the diagnostics dump. Separate from
	-- GetTelemetry on purpose: the HUD must not break when a diagnostic field
	-- is renamed, and a diagnostic must not claim what the HUD shows.
	GetDiagnostics: (self: MovementController) -> any,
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
	_airborne: boolean,
	_jumpsThisAirborne: number,
	_speedAtJumpStart: number,
	_lastJumpSpeedGain: number,
	-- Monotonic, unlike _jumpsThisAirborne: see the telemetry notes above.
	_jumpsTotal: number,
	-- Fixed steps since the last grounded step. Large means "not since spawn".
	_ticksSinceLanding: number,
	-- The horizontal speed at the end of the previous telemetry read, in engine
	-- units, so a jump's gain is a real difference and not a copy of itself.
	_speedAtPreviousRead: number,
	_isAirStrafing: boolean,
	_airAddSpeed: number,
	_airAccelSpeed: number,
	_airWishSpeedCapped: number,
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
	-- WHAT the player did, not just where they ended up. See ActionLog.
	_actionLog: any,
	-- Called at most once per summary window with one line of text. The
	-- controller never prints: whether a summary is shown, and where, is the
	-- caller's decision (ClientBootstrap prints it, a test collects it).
	_onActionSummary: ((text: string) -> ())?,
	-- Set once the step throws. Non-nil means the loop has stopped on purpose.
	_stepFailure: string?,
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
	_collisionWorld: any,
	_disconnectStreaming: (() -> ())?,
	_settleReasonAtSpawn: string?,
	_lastSettleReason: string?,
	_worldAdapter: any,
	_moveVars: any,
	_hullHeightUnits: number,
	_duckHeld: boolean,
	-- Camera eye offset above the hull centre, in STUDDS, refreshed every step
	-- from the engine's view_ofs.
	_viewOffsetStuds: number,
	-- Root -> soles distance for the ACTIVE profile's body. Cached because the
	-- body is rebuilt from the profile hull on every attach/profile change.
	_feetOffset: number,
	_stepSeconds: number,
	_lastStepSeconds: number,
	_tracesLastStep: number,
	_setProfileInternal: (
		self: InternalMovementController,
		profile: MovementProfiles.MovementProfile
	) -> (),
	_connections: { RBXScriptConnection },
	_characterConnections: { RBXScriptConnection },
	_destroyed: boolean,
	_readInputs: (self: InternalMovementController) -> InputSnapshot,
	_simulateStep: (
		self: InternalMovementController,
		rootPart: BasePart,
		dt: number,
		mouseDeltaX: number,
		mouseDeltaY: number
	) -> (),
	_onPreSimulation: (self: InternalMovementController, frameDt: number) -> (),
}

local MovementSystem = {}
MovementSystem.__index = MovementSystem

-- The step is a property of the ACTIVE PROFILE, not a compile-time constant:
-- every GoldSrc profile currently runs the engine's 100 Hz model, and a profile
-- that needed another rate would carry its own SimulationRate.
local DEFAULT_PROFILE = MovementProfiles.DefaultProfileId

function MovementSystem.new(): MovementController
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
			_airborne = false,
			_jumpsThisAirborne = 0,
			_jumpsTotal = 0,
			_ticksSinceLanding = 1000,
			_speedAtPreviousRead = 0,
			_speedAtJumpStart = 0,
			_lastJumpSpeedGain = 0,
			_isAirStrafing = false,
			_airAddSpeed = 0,
			_airAccelSpeed = 0,
			_airWishSpeedCapped = 0,
			_stepsLastFrame = 0,
			_accumulator = 0,
			_fixedStepOptions = MathUtil.createFixedStepOptions(
				1 / (MovementProfiles.get(DEFAULT_PROFILE) :: any).SimulationRate,
				MovementConfig.MaxStepsPerFrame,
				MovementConfig.MaxAccumulatedSeconds
			),
			_pendingMouseX = 0,
			_pendingMouseY = 0,
			_actionLog = ActionLog.new(),
			_onActionSummary = nil,
			_stepFailure = nil,
			_walkHeld = false,
			_jumpHeld = false,
			_onStateUpdated = nil,
			_profile = MovementProfiles.get(DEFAULT_PROFILE) :: MovementProfiles.MovementProfile,
			--[=[
				PLACED EVEN HERE.

				This is the controller before a character exists, and it is the
				one place a state may legitimately have no position -- except
				that it may not: GetDiagnostics reads `state.ox` and multiplies
				it, and a dump taken before the character appears (which is
				exactly when a dump is most useful) died on
				"attempt to perform arithmetic (mul) on nil" and lost every
				section after MOVEMENT.

				So the origin is (0, 0, 0) until AttachCharacter places it. A
				state is never unplaced, which is the invariant that makes the
				third crash impossible instead of unlikely.
			]=]
			_engineState = GoldSrcMovement.atPosition(0, 0, 0, false),
			_collisionWorld = nil,
			_disconnectStreaming = nil,
			_settleReasonAtSpawn = nil,
			_lastSettleReason = nil,
			_worldAdapter = nil,
			_moveVars = MovementProfiles.toMoveVars(
				MovementProfiles.get(DEFAULT_PROFILE) :: MovementProfiles.MovementProfile
			),
			_hullHeightUnits = GoldSrcMovement.STANDING_HULL,
			_duckHeld = false,
			_viewOffsetStuds = GoldSrcMovement.STANDING_VIEW / 13.2,
			_stepSeconds = 1 / (MovementProfiles.get(DEFAULT_PROFILE) :: any).SimulationRate,
			_lastStepSeconds = 0,
			_tracesLastStep = 0,
			_connections = {},
			_characterConnections = {},
			_destroyed = false,
		}, MovementSystem) :: any
	) :: InternalMovementController

	--[=[
		ONE ERROR, ONE LINE.

		This callback runs every frame. When it threw -- an unimported
		CameraConfig, in the field -- Studio printed the SAME stack trace about
		fifteen hundred times in ten seconds, which buried the report it was
		supposed to help read.

		So the first failure is reported in full and then the callback stops
		calling into the step. A broken frame does not heal by being retried
		60 times a second, and an error loop is worse than the error: it hides
		everything else in Output, including the dump.
	]=]
	table.insert(
		self._connections,
		RunService.PreSimulation:Connect(function(frameDt: number)
			if self._stepFailure then
				return
			end
			local ok, err = pcall(self._onPreSimulation, self, frameDt)
			if not ok then
				self._stepFailure = tostring(err)
				warn(string.format(
					"[godlike] movement step FAILED and is now disabled: %s",
					self._stepFailure
				))
				warn("[godlike] further frames will not run until the character respawns")
			end
		end)
	)

	return self
end

function MovementSystem.SetLookSink(self: InternalMovementController, sink: LookSink)
	self._lookSink = sink
end

--[=[
	Where the periodic action summary goes. One line per window at most, and
	the controller only calls it when the window actually elapsed.

	Deliberately a callback and not a `print` inside the controller: the
	controller runs in every test, and a module that prints cannot be tested
	for silence. ClientBootstrap decides that the line goes to Output.
]=]
function MovementSystem.SetActionSummaryCallback(
	self: InternalMovementController,
	callback: ((text: string) -> ())?
): ()
	self._onActionSummary = callback
end

function MovementSystem.SetStateCallback(
	self: InternalMovementController,
	callback: ((
		horizontalSpeed: number,
		isGrounded: boolean
	) -> ())?
)
	self._onStateUpdated = callback
end

function MovementSystem.AttachCharacter(self: InternalMovementController, character: Model)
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
	-- A new body is a new run: the monotonic counters restart with it, so the
	-- HUD cannot show the previous character's jumps on this one.
	self._jumpsTotal = 0
	self._ticksSinceLanding = 1000
	self._speedAtPreviousRead = 0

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
		Disabling a state is not the same as leaving it.

		`SetStateEnabled(FallingDown, false)` stops the humanoid ENTERING that
		state, but a humanoid that is already in it stays there, and the dump
		then reports `state=FallingDown` beside `onGround=true` -- which reads
		like the controller is fighting the engine even though it owns it
		completely. Put the machine in a neutral state explicitly, after the
		disables so nothing above can put it back.
	]=]
	pcall(function()
		humanoid:ChangeState(Enum.HumanoidStateType.Running)
	end)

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
	if MovementConfig.CharacterBody then
		if not self._singlePartBody then
			self._singlePartBody = CharacterBody.new()
		end
		local hull = self._profile.StandingHullStuds
		self._feetOffset = hull.height * 0.5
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
			bodyPart:SetAttribute("GodlikeEyeRatio", 64 / 72)
			bodyPart:SetAttribute("GodlikeEyeOffsetStuds", GoldSrcMovement.STANDING_VIEW / 13.2)
			bodyPart:SetAttribute("GodlikeFamily", self._profile.Family)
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
			self._bodyCollider = CharacterCollider.new()
		end
		local profileForHull = self._profile
		self._bodyCollider:Apply(character, {
			Width = profileForHull.StandingHullStuds.width,
			Height = profileForHull.StandingHullStuds.height,
			Depth = profileForHull.StandingHullStuds.width,
		})
	end

	--[=[
		The collision world.

		PM_FlyMove needs a world it can trace a hull against, and it needs that
		world to be made of numbers so the result is the same offline as it is
		here. CollisionAdapter converts the anchored, collidable parts around
		the player into axis-aligned boxes in map units; the player's own
		character is filtered out, and so is anything that is not axis-aligned
		(a sloped or rotated decorative part cannot be represented and is skipped
		rather than silently mis-clipped).

		The player's base position is snapped to the nearest walkable point at the
		start of the session, so a spawn dropped 4 studs above a floor does not
		begin with a fall.
	]=]
	--[=[
		THE MARKER FOLDER IS GONE.

		`__GodlikeWorldRoot` was an empty Folder in Workspace whose only use was
		the filter below, which skipped its descendants. It had no descendants
		and never did: nothing was ever parented to it. A folder that exists to
		be skipped is a line of code pretending to be an object, and it was the
		only thing this module created in Workspace.

		The filter still returns false for the player's own body, which is the
		one exclusion that is real.
	]=]
	self._worldAdapter = CollisionAdapter.new(workspace, function(part: BasePart): boolean
		return not part:IsDescendantOf(character)
	end)
	self._collisionWorld = self._worldAdapter:world()

	--[=[
		KEEP THE WORLD IN STEP WITH STREAMING.

		`workspace` on a client is a moving subset of the server's when
		`StreamingEnabled = true`, and this place has it on. The world built
		above is only what had loaded when the character spawned -- the dump
		showed 33 boxes where the arena has 44 -- so it has to grow as parts
		arrive. Without this the player walks at geometry the core thinks does
		not exist, and the spawn plate can be missing from the very first
		snapshot.
	]=]
	self._disconnectStreaming = self._worldAdapter:WireStreamingRefresh(0.25, function()
		self:_resettleAfterStream()
	end)

	-- Snap the engine state to the part's current position so the first step
	-- does not teleport the player to the origin.
	local startMap = self._worldAdapter.toMapUnits(rootPart.Position)
	--[=[
		Drop the hull onto the floor before the first step. A character spawns a
		few studs above the ground, and the core would otherwise accept that
		position happily: standing still with no input skips gravity, so the
		body hangs in the air and the camera ends up above its own head (the
		"eye 8.12, body top 6.40" report). The engine never sees this because a
		player always falls into contact first.
	]=]
	local settled, settleReason = GoldSrcPlayerMove.settleToGroundDiagnose(
		self._collisionWorld,
		{ startMap.X, startMap.Z, startMap.Y },
		GoldSrcPlayerMove.STAND_HULL,
		200
	)
	-- Remembered for the dump: "settled" and "gave up because the world is
	-- degenerate" are completely different states and used to print the same.
	self._settleReasonAtSpawn = settleReason
	self._engineState.ox, self._engineState.oy, self._engineState.oz =
		settled[1], settled[2], settled[3]
	self._engineState.onGround = false
	self._engineState.vx, self._engineState.vy, self._engineState.vz = 0, 0, 0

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

--[=[
	TELEPORT: TAKE THE BODY'S NEW POSITION AS THE ENGINE'S.

	THE BUG THIS EXISTS TO PREVENT.

	The controller integrates its own state (`_engineState`) and writes
	`rootPart.CFrame` from it at the end of every step. A server-side
	`character:PivotTo(target)` moves the BODY and leaves that state where it
	was, so on the very next step the controller writes the old position back
	and the player is snapped to where they were -- the teleport visibly
	happens and is immediately undone.

	The fix cannot be "write the CFrame and hope": the state is the source of
	truth for position, velocity and ground contact, and a teleport invalidates
	all three. So the state is rebuilt from the destination, with the velocity
	zeroed -- arriving from a teleport at running speed is how a player lands
	on a spawn plate and instantly slides off it.

	The body is moved here (the client is what owns the body's CFrame every
	step) and its new position becomes the new origin. Called by the client's
	movement service when the server reports a teleport.
]=]
---@param target Vector3
function MovementSystem.TeleportTo(self: InternalMovementController, target: Vector3)
	local rootPart = self._rootPart
	if not rootPart or not rootPart.Parent then
		return
	end

	-- Reset the visual body first: it is offset from the root and would
	-- otherwise trail the teleport by a frame.
	rootPart.AssemblyLinearVelocity = Vector3.zero
	rootPart.AssemblyAngularVelocity = Vector3.zero
	rootPart.CFrame = CFrame.new(target)

	--[=[
		THE SAME AXIS MAPPING as the rest of the file: engine (x, y) is world
		(x, z), and vertical is Y in both. Written out rather than taken from
		the adapter because the adapter is allowed to be nil here (a teleport
		can arrive before the collision world is built), and a teleport that
		only works once the geometry has streamed in is a teleport that fails
		exactly when it is needed.
	]=]
	local studsPerUnit = ScaleConfig.StudsPerMapUnit
	local mapUnits = Vector3.new(target.X / studsPerUnit, target.Z / studsPerUnit, target.Y / studsPerUnit)

	--[=[
		newState TAKES VELOCITIES, NOT A POSITION.

		This is the second bug in the same function, and it produced the first
		one's worth of damage: `newState(vx, vy, vz, onGround)` builds a state
		whose `ox/oy/oz` are NIL, because position is assigned afterwards by
		the caller (AttachCharacter does exactly that, three lines after it
		calls this). Passing the destination as if it were a velocity left the
		position nil, and the first step died in CollisionWorld's `sub3` with
		"attempt to perform arithmetic (sub) on nil" -- which the controller
		then reported as "movement step FAILED and is now disabled".

		So: zero velocity, then the position, in that order.
	]=]
	local wasGrounded = self._engineState ~= nil and self._engineState.onGround
	self._engineState = GoldSrcMovement.atPosition(mapUnits.X, mapUnits.Y, mapUnits.Z, wasGrounded)
	self._accumulator = 0
	self._vx, self._vz = 0, 0
	self._airborne = false
	self._jumpsThisAirborne = 0

	rootPart:SetAttribute("GodlikeEyeOffsetStuds", self._viewOffsetStuds)

	local collider = self._bodyCollider
	if collider then
		collider:Sync(rootPart, self._feetOffset)
	end
end

function MovementSystem.DetachCharacter(self: InternalMovementController)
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
	if self._disconnectStreaming then
		self._disconnectStreaming()
		self._disconnectStreaming = nil
	end
	self._collisionWorld = nil
	self._worldAdapter = nil
	self._isAlive = false
	self._vx = 0
	self._vz = 0

	if self._bodyCollider then
		self._bodyCollider:Restore()
	end
	if self._singlePartBody then
		self._singlePartBody:Restore()
	end
end

--[=[
	One fixed simulation step, run entirely through the GoldSrc movement core.

	This is the integration point that matters. Before this change the controller
	ran `GoldSrcMovement.step` (a pure velocity update) and then patched position
	with Roblox raycasts -- `_probeGrounded`, `_tryStepUp`, `_tryStepDown`,
	`_resolveWallSlides`. That is a different game: raycasts cannot express
	PM_FlyMove's multi-plane slide, the stair probe disagrees with PM_WalkMove
	about which move went further, and every disagreement shows up as lost speed
	on a ramp.

	Now the split is:

	  * `GoldSrcPlayerMove.step` owns EVERYTHING about the move: timers, duck,
	    jump, friction, acceleration, PM_WalkMove/PM_AirMove, PM_FlyMove collision
	    against the world, and PM_CategorizePosition.
	  * the world is a table of axis-aligned boxes in MAP UNITS, built by
	    CollisionAdapter from the parts around the player.
	  * the controller only carries numbers across the boundary: Roblox yaw ->
	    engine yaw, the world position in studs -> the state origin in map units,
	    and the result back into the root part's CFrame and linear velocity.

	Body physics is therefore deterministic and identical offline and in Studio;
	Roblox no longer resolves any of the player's own collision.
]=]
function MovementSystem._simulateStep(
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

	--[=[
		Roblox yaw -> GoldSrc yaw.

		This was `yaw + pi/2` and it drove the player BACKWARDS: W pulled away
		from where the camera looked, S pushed towards it. The bug hid for
		three play-tests because of where the two conventions disagree.

		Roblox: CFrame.Angles(0, t, 0) looks along (-sin t, 0, -cos t), so t
		increases CLOCKWISE seen from above.
		GoldSrc: yaw increases COUNTER-clockwise from +X, and forward is
		(cos y, sin y) in the engine's (X, Y) plane.

		The project maps engine +X -> world +X and engine +Y -> world +Z. So the
		engine forward that reproduces the camera must be (-sin t, -cos t),
		which is exactly (cos g, sin g) with g = -(t + pi/2).

		The two candidate formulas agree at t = +-90 degrees and differ by a
		sign flip at t = 0 and t = 180, so a player who only ever looks along X
		never sees it, and a player facing along Z gets pure reverse. That is
		precisely the report: "W pulls back, S pulls forward".

		Checked offline against the real core for yaw 0/45/90/180/-90: with
		+(t + pi/2) the walk direction has a NEGATIVE dot product with the
		camera's look vector at 0, 45 and 180; with -(t + pi/2) it is positive
		and equal in magnitude at every angle.
	]=]
	local gsYaw = MovementSystem.goldSrcYaw(yaw)
	--[=[
		The strafe axis flips for the same reason: the engine->world axis map
		(+X->+X, +Y->+Z) is a REFLECTION (determinant -1), not a rotation, so it
		preserves "forward" signs but mirrors "right". Without this negation D
		walks left and A walks right at every camera angle. Proven offline
		against the real core: with the un-negated side, W+D has a negative dot
		product with the camera's right vector at 45 degrees.
	]=]
	local sMove = -self._strafeInput * 400

	-- 1. The command, exactly as the client sends it: +-400 per key. PM_Duck
	-- applies the x0.333 multiplier to this raw value, so scaling it here would
	-- apply the duck penalty twice.
	local cmd = {
		forward = self._forwardInput * 400,
		side = sMove,
		yaw = gsYaw,
		jump = self._jumpHeld,
		duck = self._duckHeld,
	}

	-- 2. Auto-bhop (campaign only): fake a key release so PM_Jump's oldbuttons
	-- gate lets the jump through. A CS hop cannot use this; that is the skill.
	if profile.AutoBhop and self._jumpHeld then
		state.jumpHeldLastStep = false
	end

	-- 3. The world. Rebuilt by the adapter when geometry changes; nil only if the
	-- adapter was never attached, in which case there is nothing to stand on.
	local world = self._collisionWorld
	if not world then
		return
	end

	-- 4. Run the engine step. `state.oz` is the hull CENTRE in map units, so the
	-- feet are at oz - hullHeight/2 and the body's centre is the same point.
	local stepStart = os.clock()
	-- Captured BEFORE the step: "did the step start on the ground" is what
	-- distinguishes a jump from a landing, and after the step the answer has
	-- already changed.
	local onGroundBefore = state.onGround
	local result = GoldSrcPlayerMove.step(world, state, cmd, vars, dt)
	self._lastStepSeconds = os.clock() - stepStart
	self._tracesLastStep = if world.lastTraceCount then world.lastTraceCount else 0
	state = result.state
	self._engineState = state

	--[=[
		ACTION LOG, per step.

		The tick advances here rather than per frame: a frame runs 0..8 steps and
		a log stamped with frame numbers cannot be compared between a session at
		17 FPS and one at 60. Ticks are the engine's own clock, so the numbers
		mean the same thing in every report.
	]=]
	local log = self._actionLog
	--[=[
		Declared OUTSIDE the `if log` so the jump and landing entries below can
		use it. It was inside at first and the compiler did not object -- Luau
		would have failed at runtime instead, on the first jump, which is
		exactly the part of the log that matters most.
	]=]
	local posStuds = {
		state.ox * studsPerUnit,
		state.oz * studsPerUnit,
		state.oy * studsPerUnit,
	}
	if log then
		log:AdvanceTick()
		local speedStuds = math.sqrt(self._vx * self._vx + self._vz * self._vz) * studsPerUnit
		-- Every 10 ticks = 10 Hz sampling: a 5-second window fits in the ring
		-- and a straight sprint still reads as a line, not as noise.
		log:NotePosition(posStuds, speedStuds, state.onGround, 10)
	end
	-- The visual body follows the collision hull. The core already moved the
	-- origin for the duck (it is the engine's own PM_Duck), so the body only has
	-- to change height; moving it too would double the shift.
	if result.hullHeightUnits ~= self._hullHeightUnits then
		self._hullHeightUnits = result.hullHeightUnits
		if self._singlePartBody then
			self._feetOffset = result.hullHeightUnits * studsPerUnit * 0.5
			self._singlePartBody:SetHeight(result.hullHeightUnits * studsPerUnit)
		end
	end
	self._isGrounded = state.onGround
	self._lastModel = if state.onGround then "GoldSrcGround" else "GoldSrcAir"

	--[=[
		JUMP AND LAND, logged where the engine itself decides them.

		Reading `state.onGround` here rather than inferring it from the body's
		height is the whole point: the body is a visual follower, and a log that
		watched it would report the animation, not the physics. `jumpedThisStep`
		comes from the core, so a jump that the oldbuttons gate refused is not
		logged as a jump.
	]=]
	if log and result.jumped then
		-- `state.vz` right after PM_Jump IS the impulse the engine applied,
		-- so it is read rather than assumed: it already includes
		-- PM_PreventMegaBunnyJumping's scaling when the player was moving.
		local speedStuds = math.sqrt(state.vx * state.vx + state.vy * state.vy) * studsPerUnit
		log:NoteJump(posStuds, state.vz, speedStuds, self._jumpsThisAirborne > 0)
	end
	if log and not onGroundBefore and state.onGround then
		local speedStuds = math.sqrt(state.vx * state.vx + state.vy * state.vy) * studsPerUnit
		log:NoteLand(posStuds, speedStuds)
	end

	--[=[
		THE TWO COUNTERS, AND WHY THEY ARE NOT THE SAME COUNTER.

		`_jumpsThisAirborne` is the engine's, and it clears on the ground --
		correct for the oldbuttons gate, useless as a session total.

		`_jumpsTotal` counts the same events and never clears, so a player
		bhopping perfectly sees a number that goes up by one each jump rather
		than flickering 0,1,0,1. `_ticksSinceLanding` is what tells a bhop
		from a jump after a walk: it is reset on every grounded step and
		grows by one per step in the air, so a take-off one tick after a
		landing is a bhop and the same take-off ten ticks later is not.

		A jump and a landing CAN happen on the same step -- the body lands on
		the tick the jump is applied, which is exactly a bhop. The landing is
		counted first, so the take-off sees a fresh landing and the chain
		survives.
	]=]
	if state.onGround then
		self._airborne = false
		self._jumpsThisAirborne = 0
		self._ticksSinceLanding = 0
	else
		self._airborne = true
		self._ticksSinceLanding += 1
	end
	if result.events.jumped then
		self._speedAtJumpStart = math.sqrt(state.vx * state.vx + state.vy * state.vy)
		self._jumpsThisAirborne += 1
		self._jumpsTotal += 1
		self._airborne = true
	end

	-- 5. Position. The core already resolved floor, ceiling and walls through
	-- PM_FlyMove, so this is a straight copy, not a second integration.
	--
	-- Axis mapping between the engine and Roblox, used consistently in every
	-- file in this project: engine +X -> world +X, engine +Y -> world +Z, and
	-- vertical is Y in both. (The engine's Y is the lateral axis.)
	local worldX = state.ox * studsPerUnit
	local worldZ = state.oy * studsPerUnit
	local worldY = state.oz * studsPerUnit

	rootPart.CFrame = CFrame.new(Vector3.new(worldX, worldY, worldZ)) * CFrame.Angles(0, yaw, 0)
	--[=[
		Velocity is NOT written here any more, and that is deliberate.

		The body is anchored (see CharacterBody), so the solver never integrates
		it and a velocity vector on it is inert -- it would look like it drives
		the body while doing nothing at all, which is the kind of lie that costs
		a play-test to disprove. The engine's own velocity lives in
		`self._engineState` and reaches the HUD through telemetry. If the body
		ever has to become unanchored again (a ragdoll, a vehicle seat), the
		velocity write has to come back WITH the unanchoring, together.
	]=]
	rootPart.AssemblyAngularVelocity = Vector3.zero

	local collider = self._bodyCollider
	if collider then
		collider:Sync(rootPart, self._feetOffset)
	end

	-- 6. Telemetry for the debug HUD and the air-strafe readout.
	self._vx = state.vx * studsPerUnit
	self._vz = state.vy * studsPerUnit
	self._airAddSpeed = result.airAddSpeed * studsPerUnit
	self._airAccelSpeed = result.airAccelSpeed * studsPerUnit
	self._airWishSpeedCapped = if result.airAddSpeed > 0
		then (result.airAddSpeed + result.airAccelSpeed) * studsPerUnit
		else 0
	self._isAirStrafing = result.airAccelSpeed > 0
		and self._forwardInput == 0
		and self._strafeInput ~= 0

	-- 7. The camera reads this: view_ofs above the hull centre, in studs.
	-- Standing 28/72 of the way up a 72-unit hull is 0.3889 -> the eye sits
	-- 2.121 studs above a 5.4545-stud body, i.e. 64 units above the soles.
	local eyeUnits = result.viewOffsetUnits
	self._viewOffsetStuds = eyeUnits * studsPerUnit
	if rootPart:GetAttribute("GodlikeBody") then
		rootPart:SetAttribute("GodlikeEyeOffsetStuds", self._viewOffsetStuds)
		rootPart:SetAttribute("GodlikeFamily", profile.Family)
		rootPart:SetAttribute("GodlikeEyeRatio", (eyeUnits / result.hullHeightUnits) + 0.5)
	end
end
--[=[
	Reads the keyboard once per frame. `walk` is Counter-Strike's walk key:
	holding Shift halves the speed, and `IsRunning` is its inverse. MovementConfig
t	no longer carries a run/walk toggle -- the CS 1.6 bind is the contract.
]=]
function MovementSystem._readInputs(self: InternalMovementController): InputSnapshot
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

	return {
		forward = forward,
		strafe = strafe,
		--[=[
			LEFTSHIFT ONLY. The right one is unbound, here and everywhere else.

			It used to be "either shift", which meant the settings modal opened
			while the player was also walking -- and in a game where walking is
			a movement skill, a modal on a movement key is a modal in the way.
		]=]
		walkKeyHeld = UserInputService:IsKeyDown(Enum.KeyCode.LeftShift),
		jumpHeld = UserInputService:IsKeyDown(Enum.KeyCode.Space),
		-- Ctrl is duck in CS; LeftControl is also Roblox's default crouch, so
		-- muscle memory from either game works.
		duckHeld = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
			or UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt)
			or UserInputService:IsKeyDown(Enum.KeyCode.C),
		textBoxFocused = false,
	}
end

--[=[
	Re-settle after geometry streams in.

	The world at spawn can be missing the spawn plate itself; when it arrives
	the hull may be sitting inside it. `settleToGround` is exactly the routine
	that lifts a hull out of the floor and drops it back onto the surface, so
	it is the right thing to re-run -- but only while the player has not
	committed to a move. Re-settling a player who is mid-air would teleport
	them to the floor, so the guard is strict: grounded, nearly stationary,
	and never during a duck transition.

	This is the last line of defence for "I spawn inside the plate and get
	ejected". Even if streaming delivers the plate late, the player is put
	back on top of it instead of being left stuck inside.
]=]
--[=[
	THE LAST LINE OF DEFENCE AGAINST BEING STUCK IN GEOMETRY.

	Everything above this can fail for reasons outside the movement core: the
	collision world is built from streamed parts, the arena is replicated by
	the server after the client spawns, a respawn can drop the body onto a
	surface that was not in the snapshot. Any of those leaves the hull inside
	the spawn plate, and an embedded hull is ejected on every step -- which is
	the "it throws me into the air and I cannot interact with anything" report.

	Rather than reasoning about WHEN the world becomes correct, this runs every
	frame and asks the only question that matters: does the hull fit? If it does
	not, lift it out. It costs one trace per frame while healthy, because
	`hullFits` short-circuits on the first box that contains the hull.
]=]
--- True when a Terrain instance was deliberately left out of the world.
function MovementSystem.IsTerrainSkipped(self: InternalMovementController): boolean
	return self._worldAdapter ~= nil and self._worldAdapter:SkippedTerrain()
end

function MovementSystem._resettleAfterStream(self: InternalMovementController): ()
	local state = self._engineState
	if not state or not self._collisionWorld then
		return
	end
	if state.ducked or state.inDuck then
		return
	end

	--[=[
		Two reasons to settle, and the second one is the important one.

		(a) A grounded, nearly stationary player may simply be resting at the
		    wrong height because the floor under them only just arrived.

		(b) A player whose hull does NOT fit is stuck inside geometry. That is
		    the "I get ejected the moment I move" state, and it has to be
		    fixed even though `onGround` says true -- an embedded hull reports
		    grounded precisely because the floor is in reach. Waiting for a
		    "clean" ground state is what let the original bug survive.
	]=]
	local stuck = not CollisionWorld.hullFits(self._collisionWorld, { state.ox, state.oy, state.oz }, GoldSrcPlayerMove.STAND_HULL)
	if not stuck then
		if not state.onGround then
			return
		end
		local speed = math.sqrt(state.vx * state.vx + state.vy * state.vy)
		if speed > 1 then
			return
		end
	end
	-- The guard above already refuses a ducked or transitioning body, so the
	-- standing hull is the correct one here. Using a made-up "current hull"
	-- field would be a lie: the only two hulls are standing and ducked.
	local settled, reason = GoldSrcPlayerMove.settleToGroundDiagnose(
		self._collisionWorld,
		{ state.ox, state.oy, state.oz },
		GoldSrcPlayerMove.STAND_HULL,
		200
	)
	self._lastSettleReason = reason
	state.ox, state.oy, state.oz = settled[1], settled[2], settled[3]
end

function MovementSystem._onPreSimulation(self: InternalMovementController, frameDt: number)
	local rootPart = self._rootPart
	local humanoid = self._humanoid
	if not rootPart or not rootPart.Parent or not humanoid or not self._isAlive then
		return
	end

	if humanoid.WalkSpeed ~= 0 then
		humanoid.WalkSpeed = 0
	end
	self:_resettleAfterStream()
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

	--[=[
		KEY EDGES, once per frame.

		Only a CHANGE is logged. Held state is already in the dump under INPUT,
		and logging it every frame would push the interesting entries out of the
		ring within a second.
	]=]
	local log = self._actionLog
	if log then
		local state = self._engineState
		local studsPerUnit = ScaleConfig.StudsPerMapUnit
		log:NoteInput(snapshot.forward, snapshot.strafe, snapshot.jumpHeld, snapshot.duckHeld, {
			if state then state.ox * studsPerUnit else 0,
			if state then state.oz * studsPerUnit else 0,
			if state then state.oy * studsPerUnit else 0,
		})
	end

	--[=[
		Accumulate the frame's mouse delta so nothing is lost on frames that run
		zero steps (for example when the renderer is faster than 120 Hz).

		Only while the look is actually active. With the cursor free,
		UserInputService:GetMouseDelta() reports the pointer travelling across
		the window, and that is not an aiming input: the camera's own StepLook
		drops those frames, but this accumulator did not, so the deltas piled
		up and were spent in one burst the moment the cursor was recaptured.
		That is how the second play-test ended up staring at the floor with
		pitch at -80.8 degrees without touching the mouse.

		The look sink owns the definition of "active"; asking it keeps the two
		in step instead of duplicating the window/focus/alive rules here.
	]=]
	local lookActive = self._lookSink == nil or self._lookSink:IsLookActive()
	if not snapshot.textBoxFocused and lookActive then
		self._pendingMouseX += UserInputService:GetMouseDelta().X
		self._pendingMouseY += UserInputService:GetMouseDelta().Y
	else
		self._pendingMouseX = 0
		self._pendingMouseY = 0
	end

	local ticks, remainder =
		MathUtil.advanceFixedStep(self._accumulator, frameDt, self._fixedStepOptions)
	self._accumulator = remainder
	self._stepsLastFrame = ticks

	if ticks <= 0 then
		return
	end

	--[=[
		LOOK, once per frame.

		Logged BEFORE the delta is split across steps. After the split each step
		sees 1/Nth of a flick, and recording those would turn one 40-degree
		snap into seven unreadable fragments.
	]=]
	if log and (self._pendingMouseX ~= 0 or self._pendingMouseY ~= 0) then
		local state = self._engineState
		local studsPerUnit = ScaleConfig.StudsPerMapUnit
		log:NoteLook(self._pendingMouseX, self._pendingMouseY, {
			if state then state.ox * studsPerUnit else 0,
			if state then state.oz * studsPerUnit else 0,
			if state then state.oy * studsPerUnit else 0,
		}, math.deg(CameraConfig.SensitivityX))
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

	--[=[
		THE WINDOWED SUMMARY, and the reason this file prints nothing else.

		Roblox's own optimisation guide is blunt: printing is slow, `print()`
		costs memory, and a stream of it chokes lower-end devices. A log that
		announced every keypress would be the very lag it exists to diagnose.

		So the controller writes to the ring in silence and asks the log for a
		summary once per frame. `TakeSummary` returns nil until ten seconds have
		elapsed, which makes the common case a subtraction and a comparison.
	]=]
	local summary = self._actionLog and self._actionLog:TakeSummary()
	if summary and self._onActionSummary then
		self._onActionSummary(summary)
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
function MovementSystem._setProfileInternal(
	self: InternalMovementController,
	profile: MovementProfiles.MovementProfile
)
	self._profile = profile
	self._moveVars = MovementProfiles.toMoveVars(profile)
	--[=[
		A PROFILE SWAP KEEPS WHERE THE BODY IS.

		A new profile changes hull, jump and friction, so the engine state must
		not carry a half-finished duck or a stale fatigue timer into the new
		rules. It must carry the POSITION, though, and this line used to throw
		it away: `newState` does not place the body, so the state arrived with
		ox/oy/oz nil, and the next stream refresh called `hullFits` on it and
		crashed in `sub3`.

		That is how changing the movement profile in the settings screen
		disabled movement for the rest of the session. The fix is `atPosition`,
		which cannot forget.
	]=]
	local wasGrounded = self._engineState ~= nil and self._engineState.onGround
	local ox = if self._engineState then self._engineState.ox else 0
	local oy = if self._engineState then self._engineState.oy else 0
	local oz = if self._engineState then self._engineState.oz else 0
	self._engineState = GoldSrcMovement.atPosition(ox, oy, oz, wasGrounded)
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

function MovementSystem.SetProfile(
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

--[=[
	THE TOP SPEED THE HELD WEAPON ALLOWS, AS A CVAR.

	PM_PlayerMove already does this, and has since the movement core was
	written: with `weaponMaxSpeed` at 250 and `svMaxSpeed` at 320 it clamps the
	wish speed down to the knife's number, which is why every "CS runs at 250"
	statement is true. Nothing was writing the cvar, so the player has been
	moving with the knife's value by accident.

	Now `Loadout` writes it when the slot changes. The clamp itself is untouched
	-- this is a setter for a number the engine was already reading.
]=]

---@param maxSpeed number engine units per second; 0 means "no weapon limit"
function MovementSystem.SetWeaponMaxSpeed(self: InternalMovementController, maxSpeed: number)
	self._moveVars.weaponMaxSpeed = math.max(0, maxSpeed)
end

function MovementSystem.GetWeaponMaxSpeed(self: InternalMovementController): number
	return self._moveVars.weaponMaxSpeed
end

function MovementSystem.GetProfileId(self: InternalMovementController): string
	return self._profile.Id
end

--[=[
	Everything the diagnostics dump needs, in one table.

	This is deliberately NOT GetTelemetry. Telemetry is the narrow, stable set
	the HUD formats every frame; diagnostics is the wide, fragile view used
	when something is wrong: raw engine state, the movevars actually in force,
	which collaborators were injected, and the collision world the step really
	ran against. Keeping them apart means the HUD cannot break because a
	diagnostic field was renamed, and a diagnostic cannot lie about what the
	player sees.
]=]
function MovementSystem.GetDiagnostics(self: InternalMovementController): any
	local state = self._engineState
	local studsPerUnit = ScaleConfig.StudsPerMapUnit
	local adapterStats = if self._worldAdapter then self._worldAdapter:stats() else nil
	return {
		wiring = {
			playerMoveInjected = PLAYER_MOVE_INJECTED,
			worldAdapterPresent = self._worldAdapter ~= nil,
			singlePartBody = MovementConfig.CharacterBody,
			bodyCollider = self._bodyCollider ~= nil,
			profileId = self._profile and self._profile.Id,
			family = self._profile and self._profile.Family,
			simulationHz = 1 / self._stepSeconds,
			stepSeconds = self._stepSeconds,
			maxStepsPerFrame = MovementConfig.MaxStepsPerFrame,
		},
		moveVars = self._moveVars,
		engine = if state
			then {
				ox = state.ox,
				oy = state.oy,
				oz = state.oz,
				vx = state.vx,
				vy = state.vy,
				vz = state.vz,
				onGround = state.onGround,
				ducked = state.ducked,
				inDuck = state.inDuck,
				duckTimeMs = state.duckTimeMs,
				originStuds = Vector3.new(
					state.ox * studsPerUnit,
					state.oz * studsPerUnit,
					state.oy * studsPerUnit
				),
			}
			else nil,
		hullHeightUnits = self._hullHeightUnits,
		feetOffset = self._feetOffset,
		viewOffsetStuds = self._viewOffsetStuds,
		--[=[
			WHAT THE PLAYER DID, in order.

			`world` and `engine` above are a snapshot: they say where the body is
			now, and they are identical for a player who stood still and one who
			just ran, jumped and landed. This is the only part of the dump that
			can answer "why did I end up here".
		]=]
		actions = if self._actionLog
			then {
				tick = self._actionLog:Tick(),
				dropped = self._actionLog:Dropped(),
				entries = self._actionLog:Entries(),
			}
			else nil,
		world = {
			boxes = if self._collisionWorld then self._collisionWorld.count else 0,
			converted = adapterStats and adapterStats.converted or 0,
			skipped = adapterStats and adapterStats.skipped or 0,
			tracesLastStep = self._tracesLastStep,
			lastStepSeconds = self._lastStepSeconds,
			-- How many anchored+collidable parts the client has streamed in.
			-- Under StreamingEnabled this can be far below the arena's true
			-- count, and a small number means the core is missing geometry.
			StreamedIn = if self._worldAdapter
				then self._worldAdapter:StreamedInCount()
				else nil,
			SkippedTerrain = if self._worldAdapter
				then self._worldAdapter:SkippedTerrain()
				else nil,
			SkippedNames = if self._worldAdapter
				then self._worldAdapter:SkippedNames()
				else nil,
			SettleReasonAtSpawn = self._settleReasonAtSpawn,
			LastSettleReason = self._lastSettleReason,
		},
		input = {
			forward = self._forwardInput,
			strafe = self._strafeInput,
			walkHeld = self._walkHeld,
			jumpHeld = self._jumpHeld,
			duckHeld = self._duckHeld,
			pendingMouseX = self._pendingMouseX,
			pendingMouseY = self._pendingMouseY,
		},
		telemetry = self:GetTelemetry(),
	}
end

--- A world-axis name for a 2D direction, for the HUD. `+X`/`-X`/`+Z`/`-Z`,
--- or a combination when the angle is diagonal.
local function axisName(x: number, z: number): string
	local function part(value: number, positive: string, negative: string): string
		if value > 0.35 then
			return positive
		elseif value < -0.35 then
			return negative
		end
		return ""
	end
	local name = part(x, "+X", "-X") .. part(z, "+Z", "-Z")
	return if name == "" then "." else name
end

--[=[
	The one conversion from Roblox yaw to GoldSrc yaw. Used by the step AND by
	the telemetry that reports which way the step went, so the two can never
	disagree -- a private copy in each place is how the sign bug survived.

	Roblox: CFrame.Angles(0, t, 0) looks along (-sin t, 0, -cos t); t grows
	clockwise from above. GoldSrc: yaw grows counter-clockwise from +X, forward
	is (cos g, sin g) in the engine's (X, Y) plane, and the project maps engine
	+Y to world +Z. So the engine forward that reproduces the camera is
	(-sin t, -cos t) = (cos g, sin g) at g = -(t + pi/2).
]=]
function MovementSystem.goldSrcYaw(robloxYaw: number): number
	return -(robloxYaw + math.pi / 2)
end

function MovementSystem.GetTelemetry(self: InternalMovementController): MovementTelemetry
	local speed = math.sqrt(self._vx * self._vx + self._vz * self._vz)

	local yaw = if self._lookSink then self._lookSink:GetYaw() else 0
	local gsYawForTelemetry = MovementSystem.goldSrcYaw(yaw)
	--[=[
		THE PREVIOUS READ IS TAKEN BEFORE THIS ONE REPLACES IT.

		`_speedAtPreviousRead` is the other end of the next frame's gain. It is
		written at the END of this function, after the table is built, so the
		number the caller sees and the number stored for next time are the same
		read -- not the same value used as both ends, which would be a
		permanent zero.
	]=]
	local previousSpeed = self._speedAtPreviousRead
	local telemetry: MovementTelemetry = {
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
		--[=[
			THE GAIN WAS A FIELD NOTHING EVER WROTE.

			It stayed zero for the life of the process, and the HUD would have
			printed a confident "GAIN 0" on every jump. It is now the change in
			speed between two telemetry reads, through the speedometer's own
			rule, which the offline suite pins.

			THE JUMP USE CASE, STATED BECAUSE IT IS THE ONE THAT MATTERS: a jump
			is applied BETWEEN two reads, so `speed` here is already the speed
			after the impulse -- which is why there is a separate `_speedAtJumpStart`
			in the state. Reading `speed` for both ends would make every gain
			zero and look exactly like the bug this replaces.
		]=]
		LastJumpSpeedGain = Speedometer.jumpGain(previousSpeed, speed * ScaleConfig.MapUnitsPerStud),
		JumpsThisAirborne = self._jumpsThisAirborne,
		JumpsTotal = self._jumpsTotal,
		LandedTicksAgo = self._ticksSinceLanding,
		SpeedAtJumpStart = self._speedAtJumpStart,
		SimulationHz = 1 / self._stepSeconds,
		ProfileId = self._profile.Id,
		FamiliesModel = self._lastModel,
		LastFrameSteps = self._stepsLastFrame,
		WalkKeyHeld = self._walkHeld,
		JumpHeld = self._jumpHeld,
		Yaw = yaw,
		-- Roblox yaw t: look = (-sin t, 0, -cos t), right = (cos t, 0, -sin t).
		-- These are the camera's own basis, so the HUD shows what the player
		-- sees, not what the engine thinks it asked for.
		CameraForward = axisName(-math.sin(yaw), -math.cos(yaw)),
		-- What the controller ACTUALLY asked the engine to walk along, derived
		-- from the same gsYaw the step used. If this ever disagrees with
		-- CameraForward, the input mapping is wrong -- which is exactly the
		-- failure the old HUD could not show.
		WorldForward = axisName(math.cos(gsYawForTelemetry), math.sin(gsYawForTelemetry)),
		-- D is `side = -1` in the command, and the engine's own right is
		-- (sin g, -cos g), so what D actually does is the negation of that.
		-- Verified at yaw 0/45/90/180/-90 against the camera's right vector.
		WorldRight = axisName(-math.sin(gsYawForTelemetry), math.cos(gsYawForTelemetry)),
	}
	self._speedAtPreviousRead = telemetry.HorizontalSpeedQuakeUnits
	return telemetry
end

function MovementSystem.Destroy(self: InternalMovementController)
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

return MovementSystem

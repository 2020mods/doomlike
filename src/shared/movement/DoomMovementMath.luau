--!strict

--[=[
	Pure Luau math for the hybrid movement model: DOOM ground physics plus
	Quake `PM_AirAccelerate`, wall sliding, and camera angles.

	No Roblox Instance dependencies, so `tests/run_luau_tests.mjs` can verify it
	offline at a fixed timestep.

	Ground model (exact DOOM integration)
	-------------------------------------
	DOOM does, once per tic:
	    v = v * 0.90625 + thrust          -- thrust = forwardmove * 2048 / 65536
	This module reproduces the closed form of that recurrence for an arbitrary
	dt, which is why the result is identical at 30, 60, 144, and 240 FPS:

	    v(t+dt) = v * k^n + wish * (1 - k^n),      k = 0.90625, n = dt * 35

	Air model (Quake PM_AirAccelerate, reproduced verbatim)
	------------------------------------------------------
	From QuakeWorld/Quake `PM_AirAccelerate`:

	    wishspd_capped = min(|wishvel|, 30)
	    currentspeed  = dot(velocity, wishdir)
	    addspeed      = wishspd_capped - currentspeed
	    if addspeed <= 0: return
	    accelspeed    = accel * wishspeed * dt        -- wishspeed is NOT capped
	    accelspeed    = min(accelspeed, addspeed)
	    velocity     += accelspeed * wishdir

	The important subtleties, all preserved here:
	  * the 30 cap applies ONLY to the addspeed test; accelspeed uses the full
	    wish speed, so holding W above 30 u/s adds nothing while strafing still
	    does — that asymmetry is what makes air-strafing work;
	  * there is no automatic speed cap during the accelerate step, only the
	    optional `MaxAirSpeed` safety limit this project adds for parkour.
]=]

local DoomMovementMath = {}

export type Vec2 = {
	x: number,
	z: number,
}

export type MovementParams = {
	ReferenceTickRate: number,
	RunForwardSpeed: number,
	RunBackwardSpeed: number,
	RunStrafeSpeed: number,
	WalkForwardSpeed: number,
	WalkBackwardSpeed: number,
	WalkStrafeSpeed: number,
	DiagonalMode: "ClassicAdditive" | "Normalized",
	MaxRunDiagonalSpeed: number,
	MaxWalkDiagonalSpeed: number,
	GroundFrictionPerTick: number,
	StopSpeedThreshold: number,
	AirAccelerate: number,
	AirAddSpeedCap: number,
	AirWishSpeedCap: number,
	MaxAirSpeed: number,
	AirFrictionPerTick: number,
	MaxDeltaTime: number,
}

export type StepInput = {
	vx: number,
	vz: number,
	forwardInput: number, -- -1 (back) to +1 (forward)
	strafeInput: number, -- -1 (left) to +1 (right)
	yaw: number, -- radians, Roblox Y-axis rotation
	isRunning: boolean,
	isGrounded: boolean,
	dt: number,
}

export type AirAccelerateResult = {
	vx: number,
	vz: number,
	-- Diagnostics exposed for the debug HUD and for tests.
	addSpeed: number,
	accelSpeed: number,
	wishSpeedCapped: number,
	wishSpeedRaw: number,
	currentSpeed: number,
	blocked: boolean,
}

local DEG_TO_RAD = math.pi / 180
local TWO_PI = math.pi * 2

function DoomMovementMath.clamp(value: number, minValue: number, maxValue: number): number
	if value < minValue then
		return minValue
	elseif value > maxValue then
		return maxValue
	end
	return value
end

function DoomMovementMath.wrapAngleRadians(angle: number): number
	local wrapped = angle % TWO_PI
	if wrapped > math.pi then
		wrapped -= TWO_PI
	elseif wrapped <= -math.pi then
		wrapped += TWO_PI
	end
	return wrapped
end

--[=[
	Computes updated yaw and pitch (radians) from raw mouse delta pixels.
	Guarantees pitch stays within [minPitchDeg, maxPitchDeg] and never rolls.
]=]
function DoomMovementMath.applyMouseLook(
	yaw: number,
	pitch: number,
	deltaX: number,
	deltaY: number,
	sensitivityX: number,
	sensitivityY: number,
	invertY: boolean,
	minPitchDeg: number,
	maxPitchDeg: number
): (number, number)
	local nextYaw = DoomMovementMath.wrapAngleRadians(yaw - deltaX * sensitivityX)
	local ySign = if invertY then 1 else -1
	local rawPitch = pitch + deltaY * sensitivityY * ySign
	local nextPitch =
		DoomMovementMath.clamp(rawPitch, minPitchDeg * DEG_TO_RAD, maxPitchDeg * DEG_TO_RAD)
	return nextYaw, nextPitch
end

--[=[
	Computes the target horizontal velocity (x, z) from directional input and yaw.
	In Roblox coordinates:
	  forward = (-sin(yaw), -cos(yaw))
	  right   = ( cos(yaw), -sin(yaw))

	"ClassicAdditive" reproduces DOOM's straferun: forward and strafe thrusts are
	computed independently in fixed-tilt DOOM space, which yields SR40 (~128% of
	run speed). "Normalized" clamps the input to unit length instead.
]=]
function DoomMovementMath.computeWishVelocity(
	forwardInput: number,
	strafeInput: number,
	yaw: number,
	isRunning: boolean,
	params: MovementParams
): (number, number, number)
	local fwd = DoomMovementMath.clamp(forwardInput, -1, 1)
	local str = DoomMovementMath.clamp(strafeInput, -1, 1)

	local forwardSpeed: number
	if fwd >= 0 then
		forwardSpeed = if isRunning then params.RunForwardSpeed else params.WalkForwardSpeed
	else
		forwardSpeed = if isRunning then params.RunBackwardSpeed else params.WalkBackwardSpeed
	end

	local strafeSpeed = if isRunning then params.RunStrafeSpeed else params.WalkStrafeSpeed
	local localForward = fwd * forwardSpeed
	local localStrafe = str * strafeSpeed

	if params.DiagonalMode == "Normalized" then
		local inputMag = math.sqrt(fwd * fwd + str * str)
		if inputMag > 1 then
			localForward /= inputMag
			localStrafe /= inputMag
		end
	else
		--[=[
			ClassicAdditive: DOOM applies forward and strafe thrust to the X and Y
			axes SEPARATELY and never normalises the result, so holding both keys
			is faster than holding one. Forward thrust 50 and strafe thrust 40
			settle at 16.6667 and 13.3333 mu/tic, and the diagonal is
			sqrt(16.6667^2 + 13.3333^2) = 21.3438 mu/tic, which is +28.06%. That
			is SR40.

			The engine does NOT cap the combined vector. Its only clamp is
			MAXMOVE = 30 mu/tic PER AXIS, applied before the move, and SR40's
			15.09 mu/tic per axis is nowhere near it.

			This used to scale the combined vector down whenever it exceeded the
			documented SR40 value. It produced the right number for a full
			keyboard diagonal, but it also clipped every intermediate input: an
			analog/mouse-driven half press took a different path than a keyboard
			one, and the diagonal direction got silently rotated toward 45
			degrees. The clamp is removed; `maxDiagonalSpeed` is now only the
			value the tests assert against.
		]=]
	end

	local sinYaw = math.sin(yaw)
	local cosYaw = math.cos(yaw)

	local wishX = (-sinYaw * localForward) + (cosYaw * localStrafe)
	local wishZ = (-cosYaw * localForward) + (-sinYaw * localStrafe)
	local wishSpeed = math.sqrt(wishX * wishX + wishZ * wishZ)

	return wishX, wishZ, wishSpeed
end

--[=[
	Advances grounded velocity by dt seconds.

	Two behaviours are blended, because classic DOOM applies friction and thrust
	in a fixed order and the difference is audible in the movement feel:

	  with input   -> v = v * friction^n + wish * (1 - friction^n)
	  without input-> v = v * friction^n  (coasting), zeroed under STOPSPEED

	The first line is the exact closed form of repeating
	`v = v * 0.90625 + thrust` n times, which is why it is frame-rate independent.
]=]
function DoomMovementMath.stepGroundVelocity(
	input: StepInput,
	params: MovementParams,
	wishX: number,
	wishZ: number,
	wishSpeed: number
): (number, number)
	local dt = DoomMovementMath.clamp(input.dt, 0, params.MaxDeltaTime)
	if dt <= 0 then
		return input.vx, input.vz
	end

	local ticks = dt * params.ReferenceTickRate
	local decay = params.GroundFrictionPerTick ^ ticks

	if wishSpeed <= 0 then
		-- Coasting: DOOM still applies friction, and zeroes the velocity once it
		-- drops below STOPSPEED (0x1000 = 1/16 map unit per tic).
		local nextVx = input.vx * decay
		local nextVz = input.vz * decay
		local speedSq = nextVx * nextVx + nextVz * nextVz
		local stopThreshold = params.StopSpeedThreshold
		if speedSq < stopThreshold * stopThreshold then
			return 0, 0
		end
		return nextVx, nextVz
	end

	-- Accelerating: blend from the current velocity toward the wish velocity.
	local blend = 1 - decay
	local nextVx = input.vx * decay + wishX * blend
	local nextVz = input.vz * decay + wishZ * blend

	return nextVx, nextVz
end

--[=[
	Verbatim Quake `PM_AirAccelerate`.

	`wishX`/`wishZ` come from the same input mapping as on the ground. The 30 u/s
	cap is applied ONLY to the addspeed comparison; `accelSpeed` uses the raw wish
	speed, exactly as QuakeWorld does. Returns the new velocity plus diagnostics.
]=]
function DoomMovementMath.stepAirAccelerate(
	vx: number,
	vz: number,
	wishX: number,
	wishZ: number,
	params: MovementParams,
	dt: number
): AirAccelerateResult
	local wishSpeedRaw = math.sqrt(wishX * wishX + wishZ * wishZ)

	local wishDirX: number
	local wishDirZ: number
	if wishSpeedRaw > 1e-9 then
		wishDirX = wishX / wishSpeedRaw
		wishDirZ = wishZ / wishSpeedRaw
	else
		wishDirX, wishDirZ = 0, 0
	end

	-- Cap ONLY the addspeed check (Quake: `if (wishspd > 30) wishspd = 30;`).
	local wishSpeedCapped = math.min(wishSpeedRaw, params.AirAddSpeedCap)
	local currentSpeed = vx * wishDirX + vz * wishDirZ
	local addSpeed = wishSpeedCapped - currentSpeed

	if addSpeed <= 0 or wishSpeedRaw <= 0 then
		return {
			vx = vx,
			vz = vz,
			addSpeed = addSpeed,
			accelSpeed = 0,
			wishSpeedCapped = wishSpeedCapped,
			wishSpeedRaw = wishSpeedRaw,
			currentSpeed = currentSpeed,
			blocked = addSpeed <= 0,
		}
	end

	-- Un-capped wish speed here, matching `accelspeed = accel * wishspeed * frametime`.
	local accelSpeed = params.AirAccelerate * wishSpeedRaw * dt
	if accelSpeed > addSpeed then
		accelSpeed = addSpeed
	end

	local nextVx = vx + wishDirX * accelSpeed
	local nextVz = vz + wishDirZ * accelSpeed

	return {
		vx = nextVx,
		vz = nextVz,
		addSpeed = addSpeed,
		accelSpeed = accelSpeed,
		wishSpeedCapped = wishSpeedCapped,
		wishSpeedRaw = wishSpeedRaw,
		currentSpeed = currentSpeed,
		blocked = false,
	}
end

--[=[
	Advances horizontal velocity by dt seconds.

	Air path:
	  1. light air drag (AirFrictionPerTick),
	  2. PM_AirAccelerate,
	  3. optional MaxAirSpeed safety clamp for parkour control.
]=]
function DoomMovementMath.stepHorizontalVelocity(
	input: StepInput,
	params: MovementParams
): (number, number)
	local dt = DoomMovementMath.clamp(input.dt, 0, params.MaxDeltaTime)
	if dt <= 0 then
		return input.vx, input.vz
	end

	local wishX, wishZ, wishSpeed = DoomMovementMath.computeWishVelocity(
		input.forwardInput,
		input.strafeInput,
		input.yaw,
		input.isRunning,
		params
	)

	if input.isGrounded then
		return DoomMovementMath.stepGroundVelocity(input, params, wishX, wishZ, wishSpeed)
	end

	local ticks = dt * params.ReferenceTickRate
	local airDecay = params.AirFrictionPerTick ^ ticks
	local dragVx = input.vx * airDecay
	local dragVz = input.vz * airDecay

	local result = DoomMovementMath.stepAirAccelerate(dragVx, dragVz, wishX, wishZ, params, dt)
	local nextVx = result.vx
	local nextVz = result.vz

	-- Parkour safety limit: the one deviation from Quake, which has no cap here.
	-- It only ever trims the magnitude, so the direction (the strafe curve) is
	-- preserved.
	if params.MaxAirSpeed > 0 then
		local displaySpeed = math.sqrt(nextVx * nextVx + nextVz * nextVz)
		if displaySpeed > params.MaxAirSpeed then
			local scale = params.MaxAirSpeed / displaySpeed
			nextVx *= scale
			nextVz *= scale
		end
	end

	return nextVx, nextVz
end

--[=[
	GoldSrc ground movement (PM_Accelerate + PM_Friction).

	This is the Counter-Strike feel the parkour mode is built on, and it behaves
	very differently from DOOM's blend:

	  PM_Friction (GoldSrc / Quake, exact):
	    speed  = |velocity|
	    if speed < 0.1: return                      -- dead stop
	    control = max(speed, stopspeed)             -- note: MAX, not a difference
	    drop    = control * friction * dt           -- friction is a RATE here
	    newspeed = max(0, speed - drop) / speed

	The `control = max(speed, stopspeed)` term is the whole point: below 100 u/s
	the brake is computed as if the player were moving at 100 u/s, so low speeds
	stop *faster*. An earlier revision of this function used `stopspeed - speed`
	instead, which made the brake weakest exactly where GoldSrc makes it strongest
	and pinned the player at 32 u/s forever. The tests in the CSMovement suite pin
	the correct acceleration curve.

	  PM_Accelerate:
	    currentspeed = dot(velocity, wishdir)
	    addspeed     = wishspeed - currentspeed
	    if addspeed <= 0: return
	    accelspeed   = accel * wishspeed * dt
	    accelspeed   = min(accelspeed, addspeed)
	    velocity    += accelspeed * wishdir

	Consequences that make CS feel like CS, and that the tests pin:
	  * reaching maxspeed takes ~0.4-0.5 s, not DOOM's instant snap;
	  * stopping is fast at low speed because `stopspeed` dominates there;
	  * accelerating while already faster than maxspeed adds nothing, but the
	    velocity is NOT clamped back -- a bhop chain keeps its speed.

	`groundFriction` is the profile's `sv_friction` (4 for GoldSrc).
]=]
function DoomMovementMath.stepGoldSrcGround(
	vx: number,
	vz: number,
	wishX: number,
	wishZ: number,
	wishSpeed: number,
	accel: number,
	friction: number,
	stopSpeed: number,
	dt: number
): (number, number)
	if dt <= 0 then
		return vx, vz
	end

	local speed = math.sqrt(vx * vx + vz * vz)

	-- PM_Friction, applied first, exactly as GoldSrc does:
	--   control = max(speed, stopspeed); drop = control * friction * dt
	if speed >= 0.1 then
		local control = math.max(speed, stopSpeed)
		local drop = control * friction * dt
		local newSpeed = math.max(0, speed - drop)
		local scale = if speed > 0 then newSpeed / speed else 0
		vx *= scale
		vz *= scale
	else
		vx, vz = 0, 0
	end

	-- PM_Accelerate.
	if wishSpeed > 0 then
		local wishLen = math.sqrt(wishX * wishX + wishZ * wishZ)
		if wishLen > 1e-9 then
			local wishDirX = wishX / wishLen
			local wishDirZ = wishZ / wishLen
			local currentSpeed = vx * wishDirX + vz * wishDirZ
			local addSpeed = wishSpeed - currentSpeed
			if addSpeed > 0 then
				local accelSpeed = accel * wishSpeed * dt
				if accelSpeed > addSpeed then
					accelSpeed = addSpeed
				end
				vx += wishDirX * accelSpeed
				vz += wishDirZ * accelSpeed
			end
		end
	end

	return vx, vz
end

--[=[
	CS/GoldSrc-flavoured air acceleration (sv_airaccelerate 10).

	GoldSrc caps the wish speed at the ground maxspeed and then applies the same
	shape as PM_AirAccelerate. Note the two caps mean different things:

	  * `wishSpeedCap` (the profile's maxspeed, 320 u)  -- how much wish velocity
	    the accelerate step may aim for;
	  * `maxVelocity` -- the hard `sv_maxvelocity` ceiling applied afterwards.

	Strafing still beats holding W above the cap, because the addspeed term is
	measured along the wish direction: turning the mouse moves the wish direction
	off the velocity vector and re-opens `addspeed` every step.
]=]
function DoomMovementMath.stepGoldSrcAir(
	vx: number,
	vz: number,
	wishX: number,
	wishZ: number,
	airAccelerate: number,
	wishSpeedCap: number,
	maxVelocity: number,
	dt: number
): (number, number)
	if dt <= 0 then
		return vx, vz
	end

	local wishSpeedRaw = math.sqrt(wishX * wishX + wishZ * wishZ)
	if wishSpeedRaw > 1e-9 then
		local wishSpeed = math.min(wishSpeedRaw, wishSpeedCap)
		local wishDirX = wishX / wishSpeedRaw
		local wishDirZ = wishZ / wishSpeedRaw
		local currentSpeed = vx * wishDirX + vz * wishDirZ
		local addSpeed = wishSpeed - currentSpeed
		if addSpeed > 0 then
			local accelSpeed = airAccelerate * wishSpeedRaw * dt
			if accelSpeed > addSpeed then
				accelSpeed = addSpeed
			end
			vx += wishDirX * accelSpeed
			vz += wishDirZ * accelSpeed
		end
	end

	-- sv_maxvelocity, as a magnitude clamp (direction preserved).
	local speed = math.sqrt(vx * vx + vz * vz)
	if speed > maxVelocity and speed > 0 then
		local scale = maxVelocity / speed
		vx *= scale
		vz *= scale
	end

	return vx, vz
end

--[=[
	Edge friction (CS KZ/Zombie Plague practice): while grounded and moving fast
	along a ledge, friction is multiplied so the player does not "slide off" the
	last few centimetres of the platform.

	Applied only when grounded, only above a minimum speed, and only when a
	supplied `isNearEdge` flag is true -- the flag comes from the Roblox adapter,
	which is the only place that may call `workspace:Raycast`. Everything here
	stays pure.
]=]
function DoomMovementMath.applyEdgeFriction(
	friction: number,
	edgeFriction: number,
	speed: number,
	minSpeed: number,
	isNearEdge: boolean,
	isGrounded: boolean
): number
	if not isGrounded or not isNearEdge then
		return friction
	end
	if speed < minSpeed then
		return friction
	end
	return friction * edgeFriction
end

--[=[
	Mode strategy: the ONE place that decides which ground/air model runs.

	The controller never branches on the mode. It resolves a profile, passes it
	here, and this dispatcher selects the model from `profile.Family`. Adding a
	third family later means adding a function and one branch in this file, not
	editing the simulation loop.

	Returns (vx, vz, diagnostics) so the HUD can show which model produced the
	current velocity and the tests can assert on it.
]=]
export type ModeProfile = {
	Family: string,
	MaxSpeedStudsPerSecond: number,
	StrafeSpeedStudsPerSecond: number,
	GroundAccelerate: number,
	GroundFriction: number,
	StopSpeedStudsPerSecond: number,
	AirAccelerate: number,
	AirWishSpeedCapStudsPerSecond: number,
	MaxVelocityStudsPerSecond: number,
	StepHeightStuds: number,
}

export type ModeStepResult = {
	vx: number,
	vz: number,
	-- Which model ran, for the HUD and for assertions.
	Model: string,
	-- Raw wish speed before any mode-specific cap.
	wishSpeedRaw: number,
}

--[=[
	Advances horizontal velocity for one fixed step under a resolved profile.

	`wishSpeedRaw` is the raw wish speed: for the campaign it comes from the DOOM
	defensive-speed table (forward/strafe differ), for the GoldSrc family both axes
	use maxspeed, which is why the caller passes the right value in.
]=]
function DoomMovementMath.stepMode(
	profile: ModeProfile,
	vx: number,
	vz: number,
	wishX: number,
	wishZ: number,
	wishSpeedRaw: number,
	isGrounded: boolean,
	dt: number,
	edge: { isNearEdge: boolean, frictionMultiplier: number }
): ModeStepResult
	if isGrounded then
		if profile.Family == "GoldSrcLike" then
			local friction = profile.GroundFriction
			if edge.isNearEdge and edge.frictionMultiplier > 1 then
				friction *= edge.frictionMultiplier
			end
			local nextVx, nextVz = DoomMovementMath.stepGoldSrcGround(
				vx,
				vz,
				wishX,
				wishZ,
				wishSpeedRaw,
				profile.GroundAccelerate,
				friction,
				profile.StopSpeedStudsPerSecond,
				dt
			)
			return { vx = nextVx, vz = nextVz, Model = "GoldSrcGround", wishSpeedRaw = wishSpeedRaw }
		end

		-- DoomLike: exact closed-form DOOM recurrence, defensive speed table.
		local decay = profile.GroundFriction ^ (dt * 35)
		local nextVx: number
		local nextVz: number
		if wishSpeedRaw <= 0 then
			nextVx = vx * decay
			nextVz = vz * decay
			local stop = profile.StopSpeedStudsPerSecond
			if nextVx * nextVx + nextVz * nextVz < stop * stop then
				nextVx, nextVz = 0, 0
			end
		else
			local blend = 1 - decay
			nextVx = vx * decay + wishX * blend
			nextVz = vz * decay + wishZ * blend
		end
		return { vx = nextVx, vz = nextVz, Model = "DoomGround", wishSpeedRaw = wishSpeedRaw }
	end

	if profile.Family == "GoldSrcLike" then
		local nextVx, nextVz = DoomMovementMath.stepGoldSrcAir(
			vx,
			vz,
			wishX,
			wishZ,
			profile.AirAccelerate,
			profile.MaxSpeedStudsPerSecond,
			profile.MaxVelocityStudsPerSecond,
			dt
		)
		return { vx = nextVx, vz = nextVz, Model = "GoldSrcAir", wishSpeedRaw = wishSpeedRaw }
	end

	-- DoomLike keeps the verbatim Quake PM_AirAccelerate. The addspeed cap is the
	-- absolute Quake 30 u/s (2.2727 studs), and the wish speed fed in is the full
	-- run speed, exactly as `accelspeed = accel * wishspeed * dt` in Quake.
	local result = DoomMovementMath.stepAirAccelerate(vx, vz, wishX, wishZ, {
		ReferenceTickRate = 35,
		RunForwardSpeed = profile.MaxSpeedStudsPerSecond,
		RunBackwardSpeed = profile.MaxSpeedStudsPerSecond,
		RunStrafeSpeed = profile.StrafeSpeedStudsPerSecond,
		WalkForwardSpeed = profile.MaxSpeedStudsPerSecond * 0.5,
		WalkBackwardSpeed = profile.MaxSpeedStudsPerSecond * 0.5,
		WalkStrafeSpeed = profile.MaxSpeedStudsPerSecond * 0.4,
		DiagonalMode = "ClassicAdditive",
		MaxRunDiagonalSpeed = profile.MaxSpeedStudsPerSecond * 1.28,
		MaxWalkDiagonalSpeed = profile.MaxSpeedStudsPerSecond * 0.64,
		GroundFrictionPerTick = profile.GroundFriction,
		StopSpeedThreshold = profile.StopSpeedStudsPerSecond,
		AirAccelerate = profile.AirAccelerate,
		AirAddSpeedCap = profile.AirWishSpeedCapStudsPerSecond,
		AirWishSpeedCap = profile.MaxSpeedStudsPerSecond,
		MaxAirSpeed = profile.MaxVelocityStudsPerSecond,
		AirFrictionPerTick = 1.0,
		MaxDeltaTime = 0.25,
	}, dt)
	local nextVx, nextVz = result.vx, result.vz
	if profile.MaxVelocityStudsPerSecond > 0 then
		local speed = math.sqrt(nextVx * nextVx + nextVz * nextVz)
		if speed > profile.MaxVelocityStudsPerSecond then
			local scale = profile.MaxVelocityStudsPerSecond / speed
			nextVx *= scale
			nextVz *= scale
		end
	end
	return { vx = nextVx, vz = nextVz, Model = "DoomAir", wishSpeedRaw = wishSpeedRaw }
end

--[=[
	Projects horizontal velocity onto a wall plane defined by horizontal normal.
	Only removes velocity moving INTO the wall (dot < 0), preserving tangential
	speed — the same idea as Quake's ClipVelocity, used here for DOOM's wall slide.
]=]
function DoomMovementMath.clipVelocityAgainstWall(
	vx: number,
	vz: number,
	normalX: number,
	normalZ: number
): (number, number)
	local normalLen = math.sqrt(normalX * normalX + normalZ * normalZ)
	if normalLen <= 1e-6 then
		return vx, vz
	end

	local nx = normalX / normalLen
	local nz = normalZ / normalLen
	local dot = vx * nx + vz * nz

	if dot < 0 then
		return vx - nx * dot, vz - nz * dot
	end

	return vx, vz
end

--[=[
	Utility used by the HUD: converts a horizontal speed to Quake units/second so
	the derived air constants can be compared against Quake's originals.
]=]
function DoomMovementMath.speedToQuakeUnits(speedStuds: number, quakeUnitsPerStud: number): number
	return speedStuds * quakeUnitsPerStud
end

return DoomMovementMath

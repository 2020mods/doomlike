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
	local maxDiagonalSpeed = if isRunning
		then params.MaxRunDiagonalSpeed
		else params.MaxWalkDiagonalSpeed

	local localForward = fwd * forwardSpeed
	local localStrafe = str * strafeSpeed

	if params.DiagonalMode == "Normalized" then
		local inputMag = math.sqrt(fwd * fwd + str * str)
		if inputMag > 1 then
			localForward /= inputMag
			localStrafe /= inputMag
		end
	else
		-- ClassicAdditive: combine both axes, then clamp to the SR40 ceiling.
		local combinedMag = math.sqrt(localForward * localForward + localStrafe * localStrafe)
		if combinedMag > maxDiagonalSpeed and combinedMag > 0 then
			local scale = maxDiagonalSpeed / combinedMag
			localForward *= scale
			localStrafe *= scale
		end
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

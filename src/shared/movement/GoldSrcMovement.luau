--!strict

--[=[
	Counter-Strike 1.6 player movement, ported from the engine source.

	Reference: ReGameDLL_CS `regamedll/pm_shared/pm_shared.cpp` (the server-side
	mirror of the GoldSrc player-move code) and `pm_shared.h` for the constants,
	`dlls/util.h` from the HLSDK for the hull and eye offsets. Every function
	below names the C function it reproduces.

	This module works ENTIRELY in map units and seconds, exactly like the engine.
	That is deliberate. Earlier in this project the constants were pre-converted
	into studs, and the conversions drifted: an air cap became a ratio, a Quake
	unit became 7.24 studs, one body size was applied to two different games.
	Keeping the port in the engine's own units means any line here can be checked
	against the C by reading it, and the single conversion into Roblox studs
	happens in exactly one adapter function.

	Order of a step, from PM_PlayerMove (pm_shared.cpp:3152):

	    1. PM_CheckParameters  -- client +-400 per key -> weapon max speed
	    2. PM_Duck             -- 0.4 s on the ground, instant in the air, x0.333
	    3. PM_Jump             -- only if onground and the key was NOT down last step
	    4. PM_PreventMegaBunnyJumping -- inside PM_Jump: 3D speed > 1.2*maxspeed
	    5. if onground: vz = 0; PM_Friction
	    6. PM_CheckVelocity    -- per-axis sv_maxvelocity clamp
	    7. onground ? PM_WalkMove : PM_AirMove
	    8. if onground: vz = 0

	Position integration, hull traces and step-up stay in the Roblox adapter --
	they need the world. This module owns everything that decides how the
	character FEELS: acceleration, stopping, air turning, the jump, the jump
	penalty, and how long standing up takes.
]=]

local GoldSrcMovement = {}

--- One step of player input, in engine units. A full key press is +-400
-- (cl_forwardspeed); `yaw` is the GoldSrc yaw in radians (0 = +X).
export type Command = {
	forward: number,
	side: number,
	yaw: number,
	jump: boolean,
	duck: boolean,
}

--- Every cvar the movement code reads, at its Counter-Strike 1.6 default.
export type MoveVars = {
	-- sv_maxspeed (320 on a stock server).
	svMaxSpeed: number,
	-- The held weapon's speed: knife 250, AK-47 221, AWP 210.
	weaponMaxSpeed: number,
	-- sv_accelerate (5 in 1.6 -- NOT 10, that is the engine default).
	accelerate: number,
	-- sv_airaccelerate (10; surf servers run 100-800).
	airaccelerate: number,
	-- sv_friction (4, locked in 1.6).
	friction: number,
	-- sv_stopspeed (75).
	stopspeed: number,
	-- edgefriction (2).
	edgeFriction: number,
	-- sv_gravity (800).
	gravity: number,
	-- sv_maxvelocity (2000), per axis.
	maxvelocity: number,
	-- PLAYER_DUCKING_MULTIPLIER (0.333).
	duckMultiplier: number,
	-- TIME_TO_DUCK (0.4 s).
	timeToDuck: number,
	-- BUNNYJUMP_MAX_SPEED_FACTOR (1.2).
	bunnyFactor: number,
	-- The 0.8 inside PM_PreventMegaBunnyJumping.
	bunnySlowdown: number,
	-- sv_enablebunnyhopping: a ReGameDLL addition, off on a stock 1.6 server.
	allowBunnyhopping: boolean,
	-- PM_JumpHeight hardcodes 800 gravity and 45 units of height; it does NOT
	-- read sv_gravity, so sv_gravity changes the arc, not the impulse.
	jumpGravity: number,
	jumpHeightUnits: number,
}

--- Player state that survives between steps.
export type PlayerState = {
	vx: number,
	vy: number,
	vz: number,
	onGround: boolean,
	-- FL_DUCKING: the hull is already the 36-unit duck hull.
	ducked: boolean,
	-- bInDuck: the 0.4 s transition is running.
	inDuck: boolean,
	-- flDuckTime, counts DOWN in milliseconds from 1000.
	duckTimeMs: number,
	-- fuser2: jump stamina, counts down in milliseconds from 1315.789429.
	staminaMs: number,
	-- `oldbuttons & IN_JUMP`: the key was down last step. This one flag is why a
	-- CS hop has to be timed -- you cannot re-jump until you release.
	jumpHeldLastStep: boolean,
	-- `oldbuttons & IN_DUCK`, for the press edge.
	duckHeldLastStep: boolean,
}

--- What the adapter knows about the world, in map units.
export type WorldInfo = {
	-- A trace 2 units down hit a plane with normal.z >= 0.7.
	onGround: boolean,
	-- The friction probe 16 units ahead at the feet found ground. When it does
	-- not, edgefriction multiplies friction -- this is what keeps you from
	-- sliding off the last centimetres of a ledge.
	groundAhead: boolean,
	-- The 72-unit standing hull fits at the current origin.
	canStand: boolean,
}

export type StepEvents = {
	jumped: boolean,
	-- The hull shrank to 36 units: the caller must drop the origin 18 units
	-- (PM_Duck: `origin[2] = origin[2] - 18`).
	duckOriginDeltaUnits: number,
	-- PM_PreventMegaBunnyJumping fired; the speed it cut from, for the HUD.
	bunnyCappedFrom: number,
	-- PM_Jump scaled the impulse down because stamina was still running.
	jumpFatigueRatio: number,
}

export type StepResult = {
	state: PlayerState,
	events: StepEvents,
	-- Eye height above the hull centre (origin), and the hull height in units.
	-- Standing: 28 above centre = 64 above the floor. Ducked: 12 above the
	-- dropped centre = 30 above the floor (HLSDK dlls/util.h).
	viewOffsetUnits: number,
	hullHeightUnits: number,
	-- Diagnostics for the HUD and the tests.
	wishSpeed: number,
	airAddSpeed: number,
	airAccelSpeed: number,
}

-- Hull and eye geometry, HLSDK dlls/util.h.
--   VEC_HULL_MIN  -36, VEC_HULL_MAX  36  -> 72 tall, origin at the centre.
--   VEC_VIEW       28 above the centre   -> 64 above the floor.
--   VEC_DUCK_HULL_MIN -18, MAX 18        -> 36 tall, origin drops 18.
--   VEC_DUCK_VIEW  12 above the centre   -> 30 above the floor.
GoldSrcMovement.STANDING_HULL = 72
GoldSrcMovement.DUCKING_HULL = 36
GoldSrcMovement.STANDING_VIEW = 28
GoldSrcMovement.DUCKING_VIEW = 12
GoldSrcMovement.DUCK_ORIGIN_DROP = 18

--[=[
	AngleVectors(yaw), pitch and roll zero.

	    forward = ( cos yaw,  sin yaw, 0)
	    right   = ( sin yaw, -cos yaw, 0)

	PM_WalkMove and PM_AirMove zero the z component and re-normalise both; that
	is a no-op at zero pitch and is reproduced so a later pitch feature cannot
	silently change ground speed.
]=]
function GoldSrcMovement.angleVectors(yaw: number): (number, number, number, number)
	local cosYaw, sinYaw = math.cos(yaw), math.sin(yaw)
	return cosYaw, sinYaw, sinYaw, -cosYaw
end

--[=[
	The identical block at the top of PM_WalkMove and PM_AirMove:

	    wishvel   = forward * fmove + right * smove      (z zeroed)
	    wishdir   = normalize(wishvel)
	    wishspeed = |wishvel|, clamped to maxspeed (wishvel scaled with it)

	Returned as a unit direction plus a scalar, which is what both accelerate
	functions consume.
]=]
function GoldSrcMovement.wishVelocity(
	forwardMove: number,
	sideMove: number,
	yaw: number,
	maxSpeed: number
): (number, number, number)
	local fwdX, fwdY, rightX, rightY = GoldSrcMovement.angleVectors(yaw)
	local wishX = fwdX * forwardMove + rightX * sideMove
	local wishY = fwdY * forwardMove + rightY * sideMove
	local wishSpeed = math.sqrt(wishX * wishX + wishY * wishY)
	if wishSpeed < 1e-6 then
		return 0, 0, 0
	end
	local dirX, dirY = wishX / wishSpeed, wishY / wishSpeed
	if wishSpeed > maxSpeed then
		wishSpeed = maxSpeed
	end
	return dirX, dirY, wishSpeed
end

--[=[
	PM_Accelerate. The push is proportional to the clamped wish speed and is
	capped by the remaining headroom along the wish direction -- which is why a
	sharp turn costs speed and why a CS player accelerates so fast from rest:
	at 5 * 250 * 0.01 every 100 Hz step adds 12.5 u/s.
]=]
function GoldSrcMovement.accelerate(
	vx: number,
	vy: number,
	dirX: number,
	dirY: number,
	wishSpeed: number,
	accel: number,
	dt: number
): (number, number, number)
	local currentSpeed = vx * dirX + vy * dirY
	local addSpeed = wishSpeed - currentSpeed
	if addSpeed <= 0 then
		return vx, vy, 0
	end
	local accelSpeed = accel * dt * wishSpeed
	if accelSpeed > addSpeed then
		accelSpeed = addSpeed
	end
	return vx + accelSpeed * dirX, vy + accelSpeed * dirY, accelSpeed
end

--[=[
	PM_AirAccelerate. The two speeds differ and that is the entire trick:

	  * the ADDTEST uses min(wishspeed, 30): you can never push yourself past
	    30 u/s along the wish direction;
	  * the ACCELERATION uses the full wishspeed (up to maxspeed, 250), so every
	    step may add airaccelerate * wishspeed * dt = 10 * 250 * 0.01 = 25 u/s.

	Holding W stops working once you are faster than 30 u/s along your view, but
	turning the mouse moves the wish direction away from the velocity vector and
	re-opens `addspeed`. That is air-strafing, and it is why you can beat 250.
]=]
function GoldSrcMovement.airAccelerate(
	vx: number,
	vy: number,
	dirX: number,
	dirY: number,
	wishSpeed: number,
	accel: number,
	dt: number
): (number, number, number, number)
	local wishSpd = wishSpeed
	if wishSpd > 30 then
		wishSpd = 30
	end
	local currentSpeed = vx * dirX + vy * dirY
	local addSpeed = wishSpd - currentSpeed
	if addSpeed <= 0 then
		return vx, vy, addSpeed, 0
	end
	local accelSpeed = accel * wishSpeed * dt
	if accelSpeed > addSpeed then
		accelSpeed = addSpeed
	end
	return vx + accelSpeed * dirX, vy + accelSpeed * dirY, addSpeed, accelSpeed
end

--[=[
	PM_Friction, including its three unusual details:

	  * the measured speed is the FULL 3D speed, vertical included;
	  * it removes a constant `friction * max(speed, stopspeed) * dt` of speed,
	    so below sv_stopspeed the pull is constant -- the crisp CS stop;
	  * it scales all three components, which is why landing on flat ground
	    bleeds a little horizontal speed for one frame.
]=]
function GoldSrcMovement.friction(
	vx: number,
	vy: number,
	vz: number,
	vars: MoveVars,
	dt: number,
	groundAhead: boolean
): (number, number, number, number)
	local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
	if speed < 0.1 then
		return vx, vy, vz, speed
	end

	local fric = vars.friction
	if not groundAhead then
		fric = fric * vars.edgeFriction
	end

	local control = math.max(speed, vars.stopspeed)
	local newSpeed = speed - fric * (control * dt)
	if newSpeed < 0 then
		newSpeed = 0
	end
	local scale = newSpeed / speed
	return vx * scale, vy * scale, vz * scale, speed
end

--[=[
	PM_CheckVelocity: a PER-AXIS clamp, not a magnitude clamp. At sv_maxvelocity
	2000 a diagonal may exceed 2000 in total while neither component does, which
	is exactly how surf servers reach 3000+ u/s.
]=]
function GoldSrcMovement.clampVelocityAxes(
	vx: number,
	vy: number,
	vz: number,
	maxVelocity: number
): (number, number, number)
	local function axis(value: number): number
		if value ~= value then
			return 0
		end
		if value > maxVelocity then
			return maxVelocity
		elseif value < -maxVelocity then
			return -maxVelocity
		end
		return value
	end
	return axis(vx), axis(vy), axis(vz)
end

--[=[
	PM_PreventMegaBunnyJumping. Called from PM_Jump only, before the impulse,
	and it looks at the full 3D speed:

	    maxscaledspeed = 1.2 * maxspeed
	    if |v| > maxscaledspeed then v *= (maxscaledspeed / |v|) * 0.8

	With the knife (250) the trigger is 300 and the result is 240, which is the
	"1 FOG" hop speed. Note the cap is 300 but the result is 240: the fraction is
	(maxscaledspeed / speed) * 0.8, so at exactly the cap you keep 80%.
]=]
function GoldSrcMovement.preventMegaBunnyJumping(
	vx: number,
	vy: number,
	vz: number,
	maxSpeed: number,
	factor: number,
	slowdown: number
): (number, number, number, number)
	local maxScaledSpeed = factor * maxSpeed
	if maxScaledSpeed <= 0 then
		return vx, vy, vz, 0
	end
	local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
	if speed <= maxScaledSpeed then
		return vx, vy, vz, 0
	end
	local fraction = (maxScaledSpeed / speed) * slowdown
	return vx * fraction, vy * fraction, vz * fraction, speed
end

--[=[
	PM_JumpHeight: sqrt(2 * 800 * 45) = 268.3281572999747 u/s.

	The 800 is hardcoded, not sv_gravity: with sv_gravity 800 this clears exactly
	45 units (57 to the feet with the 12-unit tuck), and a 64-unit crate is only
	clearable by crouch-jumping.
]=]
function GoldSrcMovement.jumpVelocity(vars: MoveVars): number
	return math.sqrt(2 * vars.jumpGravity * vars.jumpHeightUnits)
end

--[=[
	The stamina ratio, used by PM_Jump on the impulse and by PM_WalkMove on the
	horizontal velocity:

	    flRatio = (100 - fuser2 * 0.001 * 19) * 0.01

	fuser2 is set to 1315.789429 on every jump and drained by the frame time in
	milliseconds. A jump with the timer still full gives (100 - 25) * 0.01 = 0.75:
	the second jump in a row is 75% as high and you are slowed by the same ratio
	while on the ground. This is the biggest difference between 1.6 bunny-hopping
	and Half-Life's, and the reason 1.6 hops need timing, not just a scroll wheel.
]=]
function GoldSrcMovement.fatigueRatio(staminaMs: number): number
	if staminaMs <= 0 then
		return 1
	end
	local ratio = (100.0 - staminaMs * 0.001 * 19.0) * 0.01
	if ratio < 0 then
		return 0
	end
	return ratio
end

--[=[
	PM_CheckParameters: the client sends +-400 per key and this turns it into the
	weapon's max speed. `spd` is the length of the 3D command vector, so forward
	plus strafe (400, 400) has length 566 and is scaled to (250, 250) -- a CS
	diagonal is 1.414 * maxspeed, not maxspeed. That is why strafe-running is
	faster than running forward, and why the "diagonal" is not a bug.
]=]
function GoldSrcMovement.checkParameters(
	forward: number,
	side: number,
	up: number,
	vars: MoveVars
): (number, number, number, number)
	local maxSpeed = vars.svMaxSpeed
	-- Nested on purpose: `x ~= 0 and x < y` evaluates with x present only, but
	-- Luau's `and` does not short-circuit a following comparison against a nil
	-- field, which is how a zero weapon speed used to crash this function.
	if vars.weaponMaxSpeed ~= 0 then
		if vars.weaponMaxSpeed < maxSpeed then
			maxSpeed = vars.weaponMaxSpeed
		end
	end
	local speed = math.sqrt(forward * forward + side * side + up * up)
	if speed ~= 0 and speed > maxSpeed then
		local ratio = maxSpeed / speed
		return forward * ratio, side * ratio, up * ratio, maxSpeed
	end
	return forward, side, up, maxSpeed
end

--[=[
	PM_Duck: the command multiplier plus the transition bookkeeping.

	The 0.4 s applies ON THE GROUND only -- in the air the duck completes on the
	first frame. That asymmetry is the crouch-jump, and it is why ducking matters
	in a CS jump: the hull becomes 36 units tall instantly, so the feet tuck up
	12 units and a normal 268 jump clears a 64-unit crate.

	While the transition runs the ORIGIN does not move; only the eye interpolates
	along the spline 3t^2 - 2t^3. The origin drops only when the hull shrinks, by
	exactly 18 units.
]=]
function GoldSrcMovement.duckStep(
	state: PlayerState,
	cmd: Command,
	vars: MoveVars,
	world: WorldInfo
): (PlayerState, number, number)
	local nextState: PlayerState = table.clone(state)
	local pressed = cmd.duck and not state.duckHeldLastStep
	nextState.duckHeldLastStep = cmd.duck

	-- Early out, verbatim: not holding duck, not transitioning, not ducked.
	if not cmd.duck and not state.inDuck and not state.ducked then
		return nextState, 1, 0
	end

	local originDelta = 0

	if cmd.duck then
		if pressed and not state.ducked then
			nextState.duckTimeMs = 1000
			nextState.inDuck = true
		end

		if nextState.inDuck then
			-- PM_ReduceTimers already took this frame's milliseconds away.
			if (nextState.duckTimeMs / 1000.0) <= (1.0 - vars.timeToDuck) or not world.onGround then
				nextState.ducked = true
				nextState.inDuck = false
				nextState.duckTimeMs = 0
				if world.onGround then
					originDelta = -GoldSrcMovement.DUCK_ORIGIN_DROP
				end
			end
		end
	else
		-- Released. PM_UnDuck only succeeds when the standing hull fits.
		if state.inDuck and not state.ducked then
			nextState.inDuck = false
			nextState.duckTimeMs = 0
		elseif state.ducked and world.canStand then
			nextState.ducked = false
			nextState.duckTimeMs = 0
			originDelta = GoldSrcMovement.DUCK_ORIGIN_DROP
		end
	end

	local mult = 1
	if cmd.duck or nextState.ducked or nextState.inDuck then
		mult = vars.duckMultiplier
	end

	return nextState, mult, originDelta
end

--[=[
	The eye height above the origin for the current duck state, following the C:

	    bInDuck:  spline blend from the standing view toward the duck view,
	              offset by the hull difference (fMore = 18)
	    FL_DUCKING: 12
	    otherwise: 28
]=]
local function viewOffset(state: PlayerState, vars: MoveVars): number
	if state.ducked then
		return GoldSrcMovement.DUCKING_VIEW
	end
	if not state.inDuck then
		return GoldSrcMovement.STANDING_VIEW
	end
	local time = 1.0 - state.duckTimeMs / 1000.0
	if time < 0 then
		time = 0
	end
	local scaled = time * (1.0 / vars.timeToDuck)
	if scaled > 1 then
		scaled = 1
	end
	local spline = 3 * scaled * scaled - 2 * scaled * scaled * scaled
	local fMore = GoldSrcMovement.DUCK_ORIGIN_DROP
	return ((GoldSrcMovement.DUCKING_VIEW - fMore) * spline)
		+ (GoldSrcMovement.STANDING_VIEW * (1 - spline))
end
GoldSrcMovement.viewOffset = viewOffset

--[=[
	One PM_PlayerMove step for MOVETYPE_WALK, without water and without ladders.

	`dt` is pmove->frametime. Pass a fixed 1/100: friction and acceleration are
	both first order in dt exactly as in the engine, so a fixed 100 Hz step
	reproduces a 100 tick server, and any other rate produces a measurably
	different hop distance.

	Gravity is the caller's: Roblox integrates it continuously, which matches
	pmove's two half-steps in total. This function only ever writes vz to zero
	(grounded) or to the jump impulse, which is the one vertical velocity that has
	to be exact.
]=]
function GoldSrcMovement.step(
	state: PlayerState,
	cmd: Command,
	vars: MoveVars,
	world: WorldInfo,
	dt: number
): StepResult
	local nextState: PlayerState = table.clone(state)

	local events: StepEvents = {
		jumped = false,
		duckOriginDeltaUnits = 0,
		bunnyCappedFrom = 0,
		jumpFatigueRatio = 1,
	}

	-- 1. PM_CheckParameters --------------------------------------------------
	local fmove, smove = GoldSrcMovement.checkParameters(cmd.forward, cmd.side, 0, vars)

	local maxSpeed = vars.svMaxSpeed
	if vars.weaponMaxSpeed ~= 0 and vars.weaponMaxSpeed < maxSpeed then
		maxSpeed = vars.weaponMaxSpeed
	end

	-- 2. PM_Duck -------------------------------------------------------------
	local duckState, mult, originDelta = GoldSrcMovement.duckStep(nextState, cmd, vars, world)
	nextState = duckState
	events.duckOriginDeltaUnits = originDelta

	fmove *= mult
	smove *= mult

	local vx, vy, vz = nextState.vx, nextState.vy, nextState.vz

	-- 3./4. PM_Jump ---------------------------------------------------------
	local onGround = world.onGround
	if cmd.jump then
		-- `oldbuttons & IN_JUMP` -- holding the key never re-jumps.
		-- Boolean build-up in separate statements: mixing a truthiness test and a
		-- comparison in one Luau `and` chain compares nil when the field is absent.
		local blockedByHold = state.jumpHeldLastStep and not vars.allowBunnyhopping
		local blockedByDuck = state.inDuck and state.ducked
		local canJump = onGround
		if blockedByHold then
			canJump = false
		end
		if blockedByDuck then
			canJump = false
		end
		if canJump then
			if not vars.allowBunnyhopping then
				local nvx, nvy, nvz, cappedFrom = GoldSrcMovement.preventMegaBunnyJumping(
					vx,
					vy,
					vz,
					maxSpeed,
					vars.bunnyFactor,
					vars.bunnySlowdown
				)
				vx, vy, vz = nvx, nvy, nvz
				events.bunnyCappedFrom = cappedFrom
			end

			local impulse = GoldSrcMovement.jumpVelocity(vars)
			if nextState.staminaMs > 0 then
				local ratio = GoldSrcMovement.fatigueRatio(nextState.staminaMs)
				impulse *= ratio
				events.jumpFatigueRatio = ratio
			end
			vz = impulse
			-- PM_ReduceTimers drains the timer AFTER the jump is written, so a
			-- jump on the same frame it landed still sees the value the previous
			-- jump left behind. Setting it before the decrement (which happens at
			-- the end of this function) is what makes the 75% penalty apply.
			nextState.staminaMs = 1315.789429
			events.jumped = true
			onGround = false
		end
	end
	nextState.jumpHeldLastStep = cmd.jump

	-- 5. Ground friction -----------------------------------------------------
	if onGround then
		vz = 0
		vx, vy, vz = GoldSrcMovement.friction(vx, vy, vz, vars, dt, world.groundAhead)
	end

	-- 6. PM_CheckVelocity ----------------------------------------------------
	vx, vy, vz = GoldSrcMovement.clampVelocityAxes(vx, vy, vz, vars.maxvelocity)

	-- 7. PM_WalkMove / PM_AirMove --------------------------------------------
	-- Engine axis convention: velocity[0] and velocity[1] are the horizontal
	-- plane, velocity[2] is vertical. `vx, vy` are horizontal here and `vz` is
	-- vertical, exactly as in pm_shared -- mixing these up is what put the
	-- vertical component into the walk accelerate call the first time.
	local dirX, dirY, wishSpeed = GoldSrcMovement.wishVelocity(fmove, smove, cmd.yaw, maxSpeed)
	local airAddSpeed, airAccelSpeed = 0, 0

	if onGround then
		local ratio = GoldSrcMovement.fatigueRatio(nextState.staminaMs)
		if ratio < 1 then
			vx *= ratio
			vy *= ratio
		end
		if wishSpeed > 0 then
			vx, vy = GoldSrcMovement.accelerate(vx, vy, dirX, dirY, wishSpeed, vars.accelerate, dt)
		end
	else
		if wishSpeed > 0 then
			vx, vy, airAddSpeed, airAccelSpeed =
				GoldSrcMovement.airAccelerate(vx, vy, dirX, dirY, wishSpeed, vars.airaccelerate, dt)
		end
	end

	-- 8. `if (onground != -1) velocity[2] = 0;`
	if onGround then
		vz = 0
	end

	-- PM_ReduceTimers runs before everything else and drains fuser2 and
	-- flDuckTime by the frame time in milliseconds.
	if nextState.staminaMs > 0 then
		nextState.staminaMs = math.max(0, nextState.staminaMs - dt * 1000)
	end
	if nextState.inDuck and nextState.duckTimeMs > 0 then
		nextState.duckTimeMs = math.max(0, nextState.duckTimeMs - dt * 1000)
	end

	nextState.vx = vx
	nextState.vy = vy
	nextState.vz = vz
	nextState.onGround = onGround

	return {
		state = nextState,
		events = events,
		viewOffsetUnits = viewOffset(nextState, vars),
		hullHeightUnits = if nextState.ducked or nextState.inDuck
			then GoldSrcMovement.DUCKING_HULL
			else GoldSrcMovement.STANDING_HULL,
		wishSpeed = wishSpeed,
		airAddSpeed = airAddSpeed,
		airAccelSpeed = airAccelSpeed,
	}
end

-- Status jump speed, sqrt(2 * 800 * 45). Exposed so tests and the guide quote
-- the number the engine computes instead of a rounded one.
GoldSrcMovement.STATUS_JUMP_VELOCITY = math.sqrt(2 * 800 * 45)

--[=[
	A stock Counter-Strike 1.6 server's movement cvars.

	  sv_accelerate 5    -- 1.6 ships 5; 10 is the ENGINE default, not CS's
	  sv_friction 4      -- locked in 1.6
	  sv_stopspeed 75    -- engine default 100, CS ships 75
	  sv_airaccelerate 10
	  sv_maxspeed 320
	  sv_gravity 800
	  sv_maxvelocity 2000
	  edgefriction 2
	  sv_stepsize 18

	The knife is the weapon with maxspeed 250 -- the value `pmove->maxspeed`
	takes in every "CS runs at 250" statement, and the denominator of the
	1.2 * 250 = 300 bunny cap.
]=]
function GoldSrcMovement.defaultVars(): MoveVars
	return {
		svMaxSpeed = 320,
		weaponMaxSpeed = 250,
		accelerate = 5,
		airaccelerate = 10,
		friction = 4,
		stopspeed = 75,
		edgeFriction = 2,
		gravity = 800,
		maxvelocity = 2000,
		duckMultiplier = 0.333,
		timeToDuck = 0.4,
		bunnyFactor = 1.2,
		bunnySlowdown = 0.8,
		allowBunnyhopping = false,
		jumpGravity = 800,
		jumpHeightUnits = 45,
		-- sv_stepsize. PM_WalkMove raises the player by this much for the stair
		-- probe and pushes them back down by the same amount afterwards.
		stepSize = 18,
		-- Maximum speed sv_maxspeed can reach in Counter-Strike.
		bounce = 1,
		-- pmove->friction: a MULTIPLIER, not sv_friction. It is 1.0 for a
		-- multiplayer walker; PM_FlyMove's wall overbounce is
		-- 1 + bounce * (1 - playerFriction), which is 1 with these values.
		playerFriction = 1,
	}
end

--[=[
	newState TAKES VELOCITIES AND LEAVES THE POSITION UNSET.

	That is deliberate -- the spawn path places the state itself from the body
	it just snapped -- but it is also a trap, and it has now produced the same
	crash THREE TIMES:

	    CollisionWorld: attempt to perform arithmetic (sub) on nil

	from a state whose `ox/oy/oz` were nil because the constructor does not set
	them. Once in TeleportTo, once in _setProfileInternal (reached from the
	settings screen), and each time the movement controller responded by
	disabling itself for the rest of the session.

	So the trap has a fixed variant now: use `atPosition` unless you genuinely
	have no position to give. The unsafe constructor stays because the spawn
	path legitimately builds a state before it knows where the body will end up
	-- but a state that never gets placed is a crash waiting for the next
	person to edit this file, and "remember to assign three fields" is not a
	contract anyone can keep.
]=]
function GoldSrcMovement.newState(
	vx: number,
	vy: number,
	vz: number,
	onGround: boolean
): PlayerState
	return {
		vx = vx,
		vy = vy,
		vz = vz,
		onGround = onGround,
		ducked = false,
		inDuck = false,
		duckTimeMs = 0,
		staminaMs = 0,
		jumpHeldLastStep = false,
		duckHeldLastStep = false,
	}
end

--[=[
	THE PLACED VARIANT: the position is part of the call.

	`x, y, z` are MAP UNITS, in the ENGINE's axis order (x = world X, y = world
	Z, z = world Y) -- the same order the state stores them in, so a caller
	that has a position in engine coordinates does not have to remember which
	field is which.
]=]
function GoldSrcMovement.atPosition(
	x: number,
	y: number,
	z: number,
	onGround: boolean
): PlayerState
	local state = GoldSrcMovement.newState(0, 0, 0, onGround)
	state.ox, state.oy, state.oz = x, y, z
	return state
end

return table.freeze(GoldSrcMovement)

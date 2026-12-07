--!strict

--[=[
	The whole PM_PlayerMove, with collision.

	`GoldSrcMovement` owns the numbers: acceleration, friction, the jump, the duck
	timer, the fatigue. This module owns the STEP: gravity, the duck hull switch,
	the ground categorisation, PM_WalkMove's two-attempt stair climb, and
	PM_FlyMove. Splitting them keeps the arithmetic testable without a world and
	the world testable without a clock.

	Reference: ReGameDLL_CS `pm_shared.cpp`
	    PM_PlayerMove      3152   the order of calls
	    PM_AddCorrectGravity 606    v -= g * 0.5 * dt
	    PM_FixupGravityVelocity 628 v -= g * 0.5 * dt
	    PM_Friction        1251
	    PM_WalkMove        1039   stair attempt, PM_FlyMove twice
	    PM_AirMove         1490
	    PM_CategorizePosition     onground test, 2 units down, normal.z >= 0.7
	    PM_Duck / PM_UnDuck      hull swap, origin drop, 18 unit step up

	The one thing this file does NOT reproduce is `PM_PlayerTrace` itself: the
	world supplies it (CollisionWorld). Everything above it is verbatim.
]=]

local GoldSrcPlayerMove = {}

--- Local copy of a 3-vector; the movement core must not share tables between
--- state snapshots, or a later mutation silently rewrites history.
local function copyVec(v: { number }): { number }
	return { v[1], v[2], v[3] }
end

--[=[
	Dependency injection instead of `require`.

	The offline test harness loads these modules by wrapping each file in a
	function, so a `require(script.Parent...)` here would resolve against the
	harness, not Roblox, and a global lookup would silently reach the wrong table.
	`init` takes both collaborators explicitly, which also lets a test world be
	substituted for a real one.

	The controller calls `init(CollisionWorld, GoldSrcMovement)` once at startup;
	every function below then uses the injected tables.
]=]
local CollisionWorld: any = nil
local GoldSrcMovement: any = nil

function GoldSrcPlayerMove.init(collisionWorld: any, movement: any): ()
	CollisionWorld = collisionWorld
	GoldSrcMovement = movement
end

export type Vec3 = { number }

-- Hulls from dlls/util.h, already in map units.
local STAND_HULL = {
	mins = { -16, -16, -36 },
	maxs = { 16, 16, 36 },
}
local DUCK_HULL = {
	mins = { -16, -16, -18 },
	maxs = { 16, 16, 18 },
}
-- "point" hull, hull index 2 in the engine, used for the ground trace of the
-- friction probe and for PM_UnDuck's first pass.
local POINT_HULL = {
	mins = { 0, 0, 0 },
	maxs = { 0, 0, 0 },
}

GoldSrcPlayerMove.STAND_HULL = STAND_HULL
GoldSrcPlayerMove.DUCK_HULL = DUCK_HULL

export type PlayerMoveState = GoldSrcMovement.PlayerState & {
	ox: number,
	oy: number,
	oz: number,
	-- The eye offset above the origin, in units (28 standing, 12 crouched).
	viewOffset: number,
}

export type MoveEvents = {
	jumped: boolean,
	duckChanged: boolean,
	landed: boolean,
	-- Set when the player is on the ground, for the controller's HUD.
	onGround: boolean,
	-- speed of the impact when landing, for a landing sound / screen punch.
	fallSpeed: number,
	bunnyCappedFrom: number,
	jumpFatigueRatio: number,
}

export type MoveResult = {
	state: PlayerMoveState,
	events: MoveEvents,
	hullHeightUnits: number,
	wishSpeed: number,
	airAddSpeed: number,
	airAccelSpeed: number,
	-- Eye height above the hull centre in map units: 28 standing, 12 ducked.
	viewOffsetUnits: number,
	traces: number,
}

--[=[
	The collision hull for this frame.

	Only a COMPLETED duck switches the hull. While the duck timer is still
	running (`inDuck`, `FL_DUCKING` not set yet) the engine keeps usehull = 0 --
	the standing hull -- and merely lowers the view. Switching the hull at the
	START of the duck, which is what this function used to do, gives a hull
	+-18 centred on a standing origin: its feet float 18 units above the floor,
	PM_CategorizePosition finds no ground under them, and the player sinks
	through the map during the transition.
]=]
local function hullFor(state: GoldSrcMovement.PlayerState): any
	if state.ducked then
		return DUCK_HULL
	end
	return STAND_HULL
end

--[=[
	PM_CategorizePosition, reduced to what a parkour map needs:

	  * a trace of the hull, 2 units straight down, against the world;
	  * a plane whose normal.z is at least 0.7 counts as ground, anything steeper
	    (a ramp you cannot stand on in CS is 46 degrees, cos = 0.69) is a slide;
	  * if the trace is not blocked, the player is airborne;
	  * if it is blocked, the player is dropped onto the surface by the trace's
	    fraction -- PM_CategorizePosition does the same `endpos` copy.

	The `velocity[2] > 180` early-out from the engine (jumping up fast is never
	"on ground") is reproduced because it prevents a false ground contact during
	the first frames of a jump.
]=]
function GoldSrcPlayerMove.categorize(
	world: any,
	state: GoldSrcMovement.PlayerState
): (boolean, Vec3)
	-- CONVENTION: state.oz is the CENTRE of the collision hull, exactly like
	-- pmove->origin in GoldSrc. The standing hull is +-36, the ducked one +-18,
	-- and ducking LOWERS the origin by 18 so the feet stay put while the head
	-- comes down. Mixing "feet" and "centre" between the modules is what made a
	-- crouched player sink through the floor.
	local origin = { state.ox, state.oy, state.oz }
	local hull = hullFor(state)
	local vz = state.vz

	if vz > 180 then
		return false, origin
	end

	local down = { origin[1], origin[2], origin[3] - 2 }
	local trace = CollisionWorld.trace(world, origin, down, hull)
	if trace.allSolid or trace.normal[3] < 0.7 then
		return false, origin
	end
	if trace.fraction == 1 then
		return false, origin
	end
	--[=[
		The engine drops the player onto the surface ONLY when the trace was
		clean:

			if (waterlevel < 2 && !tr.startsolid && !tr.allsolid)
				VectorCopy(tr.endpos, pmove->origin);

		A hull that starts inside the floor keeps its origin. Copying endpos
		instead would push the body up out of the floor every single frame it
		rested, which is how the body ended up hovering about two studs above
		the arena in the second play-test. Depenetration belongs to the move,
		not to the ground test.
	]=]
	if trace.startSolid or trace.allSolid then
		return true, origin
	end
	return true, trace.endPos
end

--[=[
	Settles a freshly attached hull onto the floor beneath it.

	Roblox hands us whatever position the character spawned at, which in an
	arena is a few studs above the floor. From there the core is happy to
	report onGround and never move: standing still with no input, gravity is
	skipped (`if onground velocity[2] = 0`) and PM_WalkMove has no wish
	direction, so the body stays exactly where it was put -- about two studs in
	the air, which is what the second play-test saw. The engine never has this
	problem because a player always falls into contact through SV_Physics.

	This runs the same down-trace PM_CatagorizePosition does, but with a real
	distance, and returns the origin to start from.
]=]
function GoldSrcPlayerMove.settleToGround(
	world: any,
	originIn: { number },
	hull: any,
	maxDrop: number
): { number }
	--[=[
		PM_UnDuck's unstick, but for the spawn point.

		A character does not spawn exactly on a surface: Roblox places the R6
		root at its own height over the plate, and the plate has thickness, so
		the standing hull routinely starts INSIDE the spawn geometry. The old
		version refused to move a hull whose downward trace began solid and
		returned it unchanged. The hull then stayed embedded, `categorize`
		reported it grounded because the floor was in reach, and the first
		movement command resolved 2.9 units of penetration in a single 10 ms
		step -- which the player sees as being teleported upward the instant
		they touch a key. Standing still never fixed it, because with no input
		PM_WalkMove does not run at all.

		So: if the hull does not fit, walk it upward looking for a clear spot,
		exactly as PM_UnDuck does when a crouched body is a hair inside the
		floor. Pick the first fit, then settle DOWN from there so the result
		rests on the surface instead of hovering at a lift height.
	]=]
	if not CollisionWorld.hullFits(world, originIn, hull) then
		for _, lift in ipairs({ 1, 2, 4, 8, 16, 18, 24, 32, 48, 64 }) do
			local lifted = { originIn[1], originIn[2], originIn[3] + lift }
			if CollisionWorld.hullFits(world, lifted, hull) then
				local drop = { lifted[1], lifted[2], lifted[3] - (maxDrop or 200) }
				local dropTrace = CollisionWorld.trace(world, lifted, drop, hull)
				if not dropTrace.startSolid and not dropTrace.allSolid and dropTrace.fraction < 1 then
					return { dropTrace.endPos[1], dropTrace.endPos[2], dropTrace.endPos[3] }
				end
				return { lifted[1], lifted[2], lifted[3] }
			end
		end
		--[=[
			NOTHING ABOVE FITS EITHER -- and that is the Terrain bug.

			When some box contains the hull at EVERY height (a 2044x252x2044
			Terrain converted to one brush does exactly that), no lift ever
			finds a free spot and this loop falls through. The old code returned
			the point unchanged and said nothing, so the caller could not tell
			"settled, nothing to do" from "the world is degenerate". Five
			play-tests were spent on that silence.

			`Diagnose` reports the reason; the plain function stays silent so
			the hot path keeps its shape.
		]=]
		return { originIn[1], originIn[2], originIn[3] }
	end

	local down = { originIn[1], originIn[2], originIn[3] - (maxDrop or 200) }
	local trace = CollisionWorld.trace(world, originIn, down, hull)
	if trace.allSolid or trace.fraction == 1 then
		return { originIn[1], originIn[2], originIn[3] }
	end
	return { trace.endPos[1], trace.endPos[2], trace.endPos[3] }
end

--[=[
	settleToGround, but it tells you WHY when it cannot help.

	Returns (position, reason) where reason is one of:
	  "ok"          -- the hull was moved to a surface
	  "already"     -- the hull already fitted and was resting; nothing to do
	  "no-geometry" -- the world is empty under the hull
	  "degenerate"  -- the hull is embedded and no height above it fits either

	Only "degenerate" means the collision world is poisoned by a box that
	contains the whole playfield. That is the state that produced the endless
	"it throws me upward" reports, and it must be visible, not silent.
]=]
function GoldSrcPlayerMove.settleToGroundDiagnose(
	world: any,
	originIn: { number },
	hull: any,
	maxDrop: number
): ({ number }, string)
	if CollisionWorld.hullFits(world, originIn, hull) then
		local down = { originIn[1], originIn[2], originIn[3] - (maxDrop or 200) }
		local trace = CollisionWorld.trace(world, originIn, down, hull)
		if trace.allSolid or trace.fraction == 1 then
			return { originIn[1], originIn[2], originIn[3] }, "no-geometry"
		end
		return { trace.endPos[1], trace.endPos[2], trace.endPos[3] }, "ok"
	end

	for _, lift in ipairs({ 1, 2, 4, 8, 16, 18, 24, 32, 48, 64 }) do
		local lifted = { originIn[1], originIn[2], originIn[3] + lift }
		if CollisionWorld.hullFits(world, lifted, hull) then
			local drop = { lifted[1], lifted[2], lifted[3] - (maxDrop or 200) }
			local dropTrace = CollisionWorld.trace(world, lifted, drop, hull)
			if not dropTrace.startSolid and not dropTrace.allSolid and dropTrace.fraction < 1 then
				return { dropTrace.endPos[1], dropTrace.endPos[2], dropTrace.endPos[3] }, "ok"
			end
			return { lifted[1], lifted[2], lifted[3] }, "ok"
		end
	end
	return { originIn[1], originIn[2], originIn[3] }, "degenerate"
end

--[=[
	PM_Friction's edge probe: a trace from the feet, 16 units along the direction
	of travel, 34 units down. If it hits nothing, friction is multiplied by
	edgefriction. This is the reason a CS player can stop on the very lip of a
	ledge instead of drifting off it, and it only exists on the ground.
]=]
function GoldSrcPlayerMove.groundAhead(world: any, state: GoldSrcMovement.PlayerState): boolean
	local origin = { state.ox, state.oy, state.oz }
	local speed = math.sqrt(state.vx * state.vx + state.vy * state.vy)
	if speed < 1e-3 then
		return true
	end
	local dirx, diry = state.vx / speed, state.vy / speed
	-- Feet, not centre: the engine's probe starts at
	-- origin[2] + player_mins[usehull][2], i.e. the soles.
	local hull = hullFor(state)
	local start = {
		origin[1] + dirx * 16,
		origin[2] + diry * 16,
		origin[3] + hull.mins[3],
	}
	local stop = { start[1], start[2], start[3] - 34 }
	local trace = CollisionWorld.trace(world, start, stop, POINT_HULL)
	return trace.fraction < 1
end

--[=[
	PM_PlayerMove. The order below is the engine's, and the order is load-bearing:

	  1. PM_ReduceTimers       -- drain the duck and fatigue timers
	  2. PM_CategorizePosition -- ground flag
	  3. PM_Duck               -- the hull swap and the 0.4 s transition
	  4. gravity               -- only when not in water (no water here)
	  5. PM_Jump               -- velocity[2] = 268.33, then gravity is fixed up
	  6. friction if grounded, then PM_WalkMove; otherwise PM_AirMove
	  7. PM_CategorizePosition -- ground flag again, after the move

	Gravity is split into two half-steps around the jump, which is why a jump
	reaches exactly v^2 / 2g above the launch point even though the trace runs
	between the halves.
]=]
function GoldSrcPlayerMove.step(
	world: any,
	stateIn: GoldSrcMovement.PlayerState & { ox: number, oy: number, oz: number },
	cmd: GoldSrcMovement.Command,
	vars: GoldSrcMovement.MoveVars,
	dt: number
): MoveResult
	local state = table.clone(stateIn) :: any
	local events: MoveEvents = {
		jumped = false,
		duckChanged = false,
		landed = false,
		onGround = false,
		fallSpeed = 0,
		bunnyCappedFrom = 0,
		jumpFatigueRatio = 1,
	}

	local traces = 0
	local wasGrounded = state.onGround

	-- 1. PM_ReduceTimers
	if state.staminaMs > 0 then
		state.staminaMs = math.max(0, state.staminaMs - dt * 1000)
	end
	if state.inDuck and state.duckTimeMs > 0 then
		state.duckTimeMs = math.max(0, state.duckTimeMs - dt * 1000)
	end

	-- 2. PM_CategorizePosition
	local grounded, snapped = GoldSrcPlayerMove.categorize(world, state)
	state.onGround = grounded
	state.ox, state.oy, state.oz = snapped[1], snapped[2], snapped[3]

	-- 3. PM_Duck. The command multiplier is applied to the raw +-400 here, which
	-- is what PM_Duck does before PM_WalkMove sees the move.
	--
	-- `canStand` is PM_UnDuck's test: with the standing hull raised back to
	-- +-36 from the crouched origin (the origin moves UP by 18 as the hull
	-- grows), does it fit? If a ceiling is in the way, the player stays ducked.
	-- Hardcoding `true` here let a crouched player pop upright inside a duct and
	-- get shoved out through the roof.
	local canStand = true
	local standLift = 0
	if state.ducked and not cmd.duck then
		local standOrigin = { state.ox, state.oy, state.oz + GoldSrcMovement.DUCK_ORIGIN_DROP }
		canStand = CollisionWorld.hullFits(world, standOrigin, STAND_HULL)
		if not canStand then
			--[=[
				PM_UnDuck's unstick. The engine does not simply refuse to
				stand: when the standing hull starts inside something it walks
				it upward looking for a clear spot, and only stays ducked when
				even that fails.

				This is the case that made the first play-test feel broken --
				a crouched body resting on the floor is always a hair inside
				it, the raised hull therefore starts solid, and the player was
				locked crouched until they fell off the map.

				A ceiling still refuses: the lift below a low roof keeps
				starting solid, so `canStand` stays false.
			]=]
			for _, lift in ipairs({ 1, 2, 4, 8, 16, 18 }) do
				local lifted = {
					state.ox,
					state.oy,
					state.oz + GoldSrcMovement.DUCK_ORIGIN_DROP + lift,
				}
				if CollisionWorld.hullFits(world, lifted, STAND_HULL) then
					canStand = true
					standLift = lift
					break
				end
			end
		end
	end
	local duckState, mult, originDelta = GoldSrcMovement.duckStep(
		state,
		cmd,
		vars,
		{ onGround = grounded, groundAhead = true, canStand = canStand }
	)
	state.ducked = duckState.ducked
	state.inDuck = duckState.inDuck
	state.duckTimeMs = duckState.duckTimeMs
	state.duckHeldLastStep = duckState.duckHeldLastStep
	if originDelta ~= 0 then
		-- PM_Duck / PM_UnDuck move the origin, not the hull: the feet stay put.
		state.oz += originDelta
		-- ... except when the engine had to unstick the standing hull, in which
		-- case the origin also rises by the lift that found a clear spot.
		state.oz += standLift
		events.duckChanged = true
	end

	local fmove = cmd.forward * mult
	local smove = cmd.side * mult

	-- PM_CheckParameters: the clamp happens on the RAW command, before PM_Duck
	-- scales it, so a crouched player still aims at 250 * 0.333.
	local cfm, csm = GoldSrcMovement.checkParameters(cmd.forward, cmd.side, 0, vars)
	fmove = cfm * mult
	smove = csm * mult

	local maxSpeed = vars.svMaxSpeed
	if vars.weaponMaxSpeed ~= 0 and vars.weaponMaxSpeed < maxSpeed then
		maxSpeed = vars.weaponMaxSpeed
	end

	-- 4. Gravity, first half. `if (onground) velocity[2] = 0` is what keeps a
	-- standing player from accumulating gravity at all.
	if grounded then
		state.vz = 0
	else
		state.vz = state.vz - vars.gravity * 0.5 * dt
	end

	-- 5. PM_Jump
	if cmd.jump then
		if grounded and not state.jumpHeldLastStep then
			-- ORDER MATTERS, and the first version got it wrong the other way
			-- round: PM_Jump calls PM_PreventMegaBunnyJumping BEFORE it writes the
			-- impulse, so the cap sees only the HORIZONTAL speed the player
			-- brought into the jump. Calling it afterwards feeds the 268 u/s
			-- impulse into `|v|`, the cap fires on every jump, and the player is
			-- scaled to 214/268 of the arc -- a jump that looks like it never left
			-- the ground.
			if not vars.allowBunnyhopping then
				local nx, ny, nz, cappedFrom = GoldSrcMovement.preventMegaBunnyJumping(
					state.vx,
					state.vy,
					state.vz,
					maxSpeed,
					vars.bunnyFactor,
					vars.bunnySlowdown
				)
				events.bunnyCappedFrom = cappedFrom
				state.vx, state.vy, state.vz = nx, ny, nz
			end

			local impulse = GoldSrcMovement.jumpVelocity(vars)
			if state.staminaMs > 0 then
				local ratio = GoldSrcMovement.fatigueRatio(state.staminaMs)
				impulse *= ratio
				events.jumpFatigueRatio = ratio
			end
			state.vz = impulse
			state.staminaMs = 1315.789429
			state.onGround = false
			grounded = false
			events.jumped = true

			-- PM_FixupGravityVelocity's second half, applied right after the jump
			-- so the arc is symmetric.
			state.jumpHeldLastStep = true
		end
	else
		state.jumpHeldLastStep = false
	end

	-- 6. Movement
	local dirX, dirY, wishSpeed = GoldSrcMovement.wishVelocity(fmove, smove, cmd.yaw, maxSpeed)

	local origin = { state.ox, state.oy, state.oz }
	local velocity = { state.vx, state.vy, state.vz }
	local hull = hullFor(state)
	local airAddSpeed, airAccelSpeed = 0, 0

	if grounded then
		-- Jump penalty from the top of PM_WalkMove.
		local ratio = GoldSrcMovement.fatigueRatio(state.staminaMs)
		if ratio < 1 then
			velocity[1] *= ratio
			velocity[2] *= ratio
		end
		velocity[3] = 0

		-- PM_Friction, with the edge probe.
		local ahead = GoldSrcPlayerMove.groundAhead(world, state)
		local fx, fy, fz =
			GoldSrcMovement.friction(velocity[1], velocity[2], velocity[3], vars, dt, ahead)
		velocity[1], velocity[2], velocity[3] = fx, fy, fz

		-- PM_Accelerate.
		if wishSpeed > 0 then
			local ax, ay = GoldSrcMovement.accelerate(
				velocity[1],
				velocity[2],
				dirX,
				dirY,
				wishSpeed,
				vars.accelerate,
				dt
			)
			velocity[1], velocity[2] = ax, ay
		end

		-- PM_WalkMove. Ported from regamedll/pm_shared/pm_shared.cpp.
		--
		-- The engine first tries a straight horizontal trace. If that reaches
		-- its destination the player simply moves and the step logic never
		-- runs; otherwise it tries a ground slide move and a raised slide move
		-- and keeps whichever travelled further horizontally, provided the
		-- raised one came back down onto something walkable.
		--
		-- This is the whole reason a 250 u/s player can run up an 18 unit step
		-- without losing speed, and it has to follow the engine's exact order:
		-- the drop trace happens BEFORE the two distances are compared, and its
		-- endPos becomes the new origin.
		do
			local spd = math.sqrt(velocity[1] ^ 2 + velocity[2] ^ 2 + velocity[3] ^ 2)
			if spd < 1 then
				velocity = { 0, 0, 0 }
			else
				local dest = {
					origin[1] + velocity[1] * dt,
					origin[2] + velocity[2] * dt,
					origin[3],
				}
				local directTrace = CollisionWorld.trace(world, origin, dest, hull)
				traces += 1

				if directTrace.fraction == 1 then
					origin = copyVec(directTrace.endPos)
				else
					-- Slide move from where we are, keeping its result aside.
					local down = CollisionWorld.flyMove(world, origin, velocity, hull, dt, vars)
					traces += down.traces

					-- Raised slide move: up by sv_stepsize, slide, then back down.
					local upDest = { origin[1], origin[2], origin[3] + vars.stepSize }
					local upTrace = CollisionWorld.trace(world, origin, upDest, hull)
					traces += 1
					local upStart = origin
					if not upTrace.startSolid and not upTrace.allSolid then
						upStart = copyVec(upTrace.endPos)
					end
					local up = CollisionWorld.flyMove(world, upStart, velocity, hull, dt, vars)
					traces += up.traces

					local dropTo = { up.origin[1], up.origin[2], up.origin[3] - vars.stepSize }
					local dropTrace = CollisionWorld.trace(world, up.origin, dropTo, hull)
					traces += 1

					local steppedOk = dropTrace.normal[3] >= 0.7
					local stepEnd = up.origin
					if steppedOk and not dropTrace.startSolid and not dropTrace.allSolid then
						stepEnd = copyVec(dropTrace.endPos)
					end

					local downDist = (down.origin[1] - origin[1]) ^ 2
						+ (down.origin[2] - origin[2]) ^ 2
					local upDist = (stepEnd[1] - origin[1]) ^ 2 + (stepEnd[2] - origin[2]) ^ 2

					if downDist > upDist or not steppedOk then
						origin = copyVec(down.origin)
						velocity = copyVec(down.velocity)
					else
						origin = copyVec(stepEnd)
						-- PM_WalkMove copies only the Z component from the slide
						-- move; the horizontal part stays the raised move's.
						velocity[1], velocity[2] = up.velocity[1], up.velocity[2]
						velocity[3] = down.velocity[3]
					end
				end
			end
		end
	else
		if wishSpeed > 0 then
			local ax, ay, addSpeed, accelSpeed = GoldSrcMovement.airAccelerate(
				velocity[1],
				velocity[2],
				dirX,
				dirY,
				wishSpeed,
				vars.airaccelerate,
				dt
			)
			velocity[1], velocity[2] = ax, ay
			airAddSpeed, airAccelSpeed = addSpeed, accelSpeed
		end

		local air = CollisionWorld.flyMove(world, origin, velocity, hull, dt, vars)
		traces += air.traces
		origin = air.origin
		velocity = air.velocity

		-- PM_CategorizePosition after the move: landing.
		--
		-- The snapped position must be written back, exactly as the engine does
		-- (`VectorCopy(trace.endpos, pmove->origin)`, the one-pixel drop). Without
		-- it the player is marked onGround while their origin still hangs in the
		-- air above the surface, PM_WalkMove's ground branch then runs a slide
		-- move from mid-air, and a normal landing looks like sinking.
		state.ox, state.oy, state.oz = origin[1], origin[2], origin[3]
		local nowGrounded, snapped = GoldSrcPlayerMove.categorize(world, state)
		if nowGrounded then
			origin[1], origin[2], origin[3] = snapped[1], snapped[2], snapped[3]
			state.ox, state.oy, state.oz = snapped[1], snapped[2], snapped[3]
			if not state.onGround then
				events.landed = true
				events.fallSpeed = -state.vz
			end
		end
		state.onGround = nowGrounded
	end

	-- PM_FixupGravityVelocity: the second half-step of gravity, applied at the
	-- END of every airborne move. PM_AddCorrectGravity has already added the
	-- first half at the top of PM_PlayerMove; without this second half the
	-- player falls at g/2 and a jump peaks at 88 units instead of 45.
	--
	-- It used to be applied only inside the jump branch, which made the jump
	-- arc symmetric but every OTHER airborne frame half-gravity -- so the
	-- rising half was right and the falling half took twice as long. Airtime
	-- measured 1.33 s against a theoretical 0.67 s, which is exactly 2x.
	if not state.onGround then
		velocity[3] = velocity[3] - vars.gravity * 0.5 * dt
	end

	-- PM_CheckVelocity, per axis.
	local cvx, cvy, cvz =
		GoldSrcMovement.clampVelocityAxes(velocity[1], velocity[2], velocity[3], vars.maxvelocity)
	state.vx, state.vy, state.vz = cvx, cvy, cvz
	state.ox, state.oy, state.oz = origin[1], origin[2], origin[3]

	if state.onGround then
		state.vz = 0
	end

	-- Eye offset: 28 standing, 12 crouched, spline between them.
	state.viewOffset = GoldSrcMovement.viewOffset(state, vars)
	events.onGround = state.onGround
	events.jumped = events.jumped or (wasGrounded and not state.onGround and state.vz > 0)

	return {
		state = state,
		events = events,
		hullHeightUnits = if state.ducked
			then GoldSrcMovement.DUCKING_HULL
			else GoldSrcMovement.STANDING_HULL,
		wishSpeed = wishSpeed,
		airAddSpeed = airAddSpeed,
		airAccelSpeed = airAccelSpeed,
		-- eye height above the hull CENTRE, in map units (28 standing, 12
		-- ducked, spline between them while the duck transition runs). The
		-- controller converts this to studs and hands it to the camera.
		viewOffsetUnits = state.viewOffset,
		traces = traces,
	}
end

return GoldSrcPlayerMove

--!strict

--[=[
	Collision world, Quake/GoldSrc style.

	This module exists because a faithful port of Counter-Strike movement is not
	the acceleration functions -- those are forty lines each -- it is PM_FlyMove,
	which needs the same kind of world the engine has:

	  * every solid is an AXIS-ALIGNED BOX, because a GoldSrc map is a BSP of
	    planes and every leaf is an AABB;
	  * a player is a 32x32x72 box (36 crouched) that slides along planes;
	  * a move is traced from the current origin to the end of the step, and if
	    it is blocked the velocity is clipped against the plane it hit, then the
	    remaining time is re-traced -- up to four bumps.

	Roblox would normally do all of that in its own solver, with its own
	penetration resolution and its own idea of what a surface is. That solver is
	why the earlier versions of this project never matched CS: it slides along
	mesh triangles, it applies its own friction, and it cannot be told to stop at
	a plane. So the player is moved HERE, and Roblox's solver is not involved in
	the movement of the player at all (the body is anchored while this runs).

	Units: the whole module is in MAP UNITS, like the engine. The adapter
	converts once (13.2 units per stud).

	Deliberately out of scope: ladders, water, moving platforms, rotating brushes,
	and entity-vs-entity pushing. A parkour map is static AABBs, which the engine
	itself treats identically.
]=]

local CollisionWorld = {}

-- Hull sizes from HLSDK dlls/util.h, as half-extents around the origin.
--   VEC_HULL_MIN  = (-16, -16, -36)   VEC_HULL_MAX  = (16, 16, 36)
--   VEC_DUCK_HULL_MIN = (-16, -16, -18)  VEC_DUCK_HULL_MAX = (16, 16, 18)
export type Hull = {
	mins: { number },
	maxs: { number },
}

export type Box = {
	-- Stable identifier so a trace can report which brush was hit.
	id: number,
	-- World-space AABB, Quake convention: mins/maxs, origin is the player centre.
	mins: { number },
	maxs: { number },
}

export type Trace = {
	-- 0 = blocked at the start, 1 = travelled all the way.
	fraction: number,
	-- Where the hull ended up.
	endPos: { number },
	-- Plane the hull hit; normal points away from the surface, into the player.
	normal: { number },
	-- True when the start position is already inside the brush.
	startSolid: boolean,
	-- True when the start and the end are both inside the brush.
	allSolid: boolean,
	-- Brush id, 0 when nothing was hit.
	hitId: number,
}

--- Quadruple precision matters here: PM_FlyMove re-traces from `end + normal *
--- 0.03125`, which is one 1/32 unit in the engine's float world.
local STOP_EPSILON = 0.1
local DIST_EPSILON = 0.03125

local function copy3(v: { number }): { number }
	return { v[1], v[2], v[3] }
end

local function add3(a: { number }, b: { number }): { number }
	return { a[1] + b[1], a[2] + b[2], a[3] + b[3] }
end

local function sub3(a: { number }, b: { number }): { number }
	return { a[1] - b[1], a[2] - b[2], a[3] - b[3] }
end

local function scale3(a: { number }, s: number): { number }
	return { a[1] * s, a[2] * s, a[3] * s }
end

local function dot3(a: { number }, b: { number }): number
	return a[1] * b[1] + a[2] * b[2] + a[3] * b[3]
end

local function cross3(a: { number }, b: { number }): { number }
	return {
		a[2] * b[3] - a[3] * b[2],
		a[3] * b[1] - a[1] * b[3],
		a[1] * b[2] - a[2] * b[1],
	}
end

local function length3(a: { number }): number
	return math.sqrt(a[1] * a[1] + a[2] * a[2] + a[3] * a[3])
end

CollisionWorld.copy3 = copy3
CollisionWorld.add3 = add3
CollisionWorld.sub3 = sub3
CollisionWorld.scale3 = scale3
CollisionWorld.dot3 = dot3
CollisionWorld.cross3 = cross3
CollisionWorld.length3 = length3
CollisionWorld.DIST_EPSILON = DIST_EPSILON
CollisionWorld.STOP_EPSILON = STOP_EPSILON

--[=[
	Builds a world from a flat list of boxes. Kept as a plain array: a parkour map
	is tens or hundreds of brushes, and a linear scan over an array of number
	pairs is faster in Luau than any table-of-tables index at this size.
]=]
--[=[
	NO SIZE HEURISTIC LIVES HERE, AND THAT IS DELIBERATE.

	The obvious fix for the Terrain bug -- "reject boxes thicker than a hull" --
	is wrong in both directions. A legitimate stone ceiling is 164 units thick
	and a legitimate floor is 16000 units wide; rejecting either breaks real
	maps. Meanwhile a box only becomes poison when the HULL IS INSIDE IT at
	every height, which is a property of the hull and the world, not of the box
	in isolation.

	So the exclusion belongs where the Instances are known, in the adapter: a
	`Terrain` instance is not a brush and is skipped by class. And the engine
	gets a guard that answers the question that actually matters -- see
	`CollisionWorld.containsPoint` below, used to detect a degenerate world.
]=]
function CollisionWorld.new(boxes: { Box }): any
	local self = {
		boxes = boxes,
		count = #boxes,
		-- Diagnostics: how many box tests a single step used. The tests assert
		-- this stays sane, because a runaway trace would mean a degenerate world.
		lastTraceCount = 0,
	}
	setmetatable(self, { __index = CollisionWorld })
	return self
end

--[=[
	True when `point` is inside some brush at EVERY height the hull can occupy.

	This is the Terrain signature: a volume that spans the whole map vertically,
	so a hull anywhere inside it is start-solid forever and no unstick can ever
	find a free spot. Detecting it by BEHAVIOUR rather than by size means the
	engine can report it instead of silently refusing to lift the player.
]=]
function CollisionWorld.containsPoint(self: any, point: { number }): boolean
	for i = 1, self.count do
		local box = self.boxes[i]
		if
			point[1] > box.mins[1]
			and point[1] < box.maxs[1]
			and point[2] > box.mins[2]
			and point[2] < box.maxs[2]
			and point[3] > box.mins[3]
			and point[3] < box.maxs[3]
		then
			return true
		end
	end
	return false
end

--[=[
	The sweep itself: a moving AABB against a static AABB, slab method per axis.

	The distinction that matters, and that the first version got wrong, is between

	  * ALL SOLID   -- the sweep never leaves the brush: the caller is inside a
	                   solid and must be stopped dead;
	  * START SOLID -- the start position is inside, but the move pushes out. The
	                   engine allows this: PM_PlayerTrace returns startsolid with
	                   a real fraction. Refusing it is what made a standing
	                   player read as "inside the floor" and sink through the map.

	Returns (fraction, normal, startSolid, allSolid).
]=]
--[=[
	One hull-vs-brush sweep, Quake style.

	IMPORTANT: the reported `endPos` is the contact point pushed out by
	DIST_EPSILON along the surface normal, exactly as SV_Move does. Without that
	push, a hull stopped by a wall sits exactly ON the plane, `trace` reports
	`startSolid` for the next move away from it, and PM_WalkMove's step retry --
	which begins at the contact point -- can never move. That single detail is
	the difference between a player who can climb an 18 unit step and one who
	stands still in front of it forever.
]=]
--[=[
	Strict overlap of a hull at `pos` against one brush.

	Touching faces (hull edge exactly on a brush face) are NOT overlap, and this
	is the single most important detail in the whole collision layer. A player
	stands with the soles exactly on the floor plane: that must be "not solid",
	otherwise every jump starts inside the world.
]=]
local function overlaps(pos: { number }, hull: Hull, box: Box): boolean
	for axis = 1, 3 do
		local hmin = pos[axis] + hull.mins[axis]
		local hmax = pos[axis] + hull.maxs[axis]
		if hmax <= box.mins[axis] or hmin >= box.maxs[axis] then
			return false
		end
	end
	return true
end

--[=[
	One hull-vs-brush sweep.

	Returns (fraction, normal, startSolid, allSolid).

	The shape of the test, and why each part is there:

	  * the sweep over a convex brush produces ONE entry and ONE exit time, so
	    the hull overlaps the brush exactly on [tEnter, tExit];
	  * `tEnter > tExit` and `tExit <= 0` with no overlap at the start are
	    misses -- the second one is "touching the floor and moving up";
	  * a hull that overlaps at the start is start-solid; because both bodies
	    are convex, overlapping at the end as well means it never left, which is
	    all-solid;
	  * otherwise the fraction is the entry time and the normal is the face that
	    was crossed, pointing out of the brush.

	The reported `endPos` is the contact point pushed out by DIST_EPSILON along
	the normal, exactly as SV_Move does. Without that push, a hull stopped by a
	wall sits exactly ON the plane, the next trace from there start-solids, and
	PM_WalkMove's step retry -- which begins at that point -- can never move.
]=]
local function sweepBox(
	pos: { number },
	hull: Hull,
	delta: { number },
	box: Box
): (number, { number }?, boolean, boolean, number)
	local startSolid = overlaps(pos, hull, box)

	local tEnter = -math.huge
	local tExit = math.huge
	local enterAxis = 0
	local enterSign = 0

	for axis = 1, 3 do
		local p = pos[axis]
		local d = delta[axis]
		local hmin = p + hull.mins[axis]
		local hmax = p + hull.maxs[axis]
		local bmin = box.mins[axis]
		local bmax = box.maxs[axis]

		if math.abs(d) < 1e-9 then
			if hmax <= bmin or hmin >= bmax then
				-- Never overlaps this brush, and no movement on this axis can
				-- change that.
				return 1, nil, startSolid, false
			end
		else
			local t1, t2
			if d > 0 then
				t1 = (bmin - hmax) / d
				t2 = (bmax - hmin) / d
			else
				t1 = (bmax - hmin) / d
				t2 = (bmin - hmax) / d
			end
			if t1 > tEnter then
				tEnter = t1
				enterAxis = axis
				enterSign = if d > 0 then -1 else 1
			end
			if t2 < tExit then
				tExit = t2
			end
		end
	end

	if tEnter > tExit then
		return 1, nil, startSolid, false
	end

	local endSolid =
		overlaps({ pos[1] + delta[1], pos[2] + delta[2], pos[3] + delta[3] }, hull, box)

	if startSolid then
		--[=[
			Already inside at t = 0. The move is not blocked at a face, so the
			fraction stays 0 and all-solid is reported only when the hull never
			leaves -- exactly as the engine's SV_RecursiveHullCheck does.

			The NORMAL still has to be reported, and this is what broke the
			first play-test. Returning `nil` here made PM_CategorizePosition's
			`normal[2] < 0.7` test read a nil on the ground trace, so a hull
			that had sunk even 1/1000 of a unit into the floor was "not on
			ground" forever. Roblox always leaves that penetration, so the
			player was marked airborne for the whole session: PM_AirMove's
			accelerate 10 replaced the ground's accelerate 5 + friction, and
			walking felt broken.

			The shallowest axis of penetration is the face the hull came
			through, so its outward direction is the surface normal, which is
			what the engine derives from its node plane.
		]=]
		local bestAxis = 1
		local bestDepth = math.huge
		local bestSign = 1
		for axis = 1, 3 do
			local hmin = pos[axis] + hull.mins[axis]
			local hmax = pos[axis] + hull.maxs[axis]
			local bmin = box.mins[axis]
			local bmax = box.maxs[axis]
			-- How far the hull is inside the brush, measured from each face.
			local fromMin = hmax - bmin -- exited through the low face
			local fromMax = bmax - hmin -- exited through the high face
			local depth, sign
			if fromMin < fromMax then
				depth, sign = fromMin, -1
			else
				depth, sign = fromMax, 1
			end
			if depth < bestDepth then
				bestDepth, bestAxis, bestSign = depth, axis, sign
			end
		end
		local solidNormal = { 0, 0, 0 }
		solidNormal[bestAxis] = bestSign
		return 0, solidNormal, true, endSolid, bestDepth
	end

	if tExit <= 0 then
		-- The hull only ever touched the brush before the move began: it was
		-- beside a wall, or standing on a floor and moving UP. Nothing to hit.
		return 1, nil, false, false
	end

	if enterAxis == 0 then
		return 1, nil, false, false
	end

	local fraction = tEnter
	if fraction < 0 then
		fraction = 0
	end
	if fraction >= 1 then
		return 1, nil, false, endSolid
	end

	local normal = { 0, 0, 0 }
	normal[enterAxis] = enterSign
	return fraction, normal, false, false
end

function CollisionWorld.trace(self: any, start: { number }, endPos: { number }, hull: Hull): Trace
	local delta = sub3(endPos, start)
	local best = 1.0
	local bestNormal: { number }? = nil
	local bestId = 0
	local bestPenetration = 0
	local anyStartSolid = false
	local allSolidId = 0
	self.lastTraceCount = 0

	for i = 1, self.count do
		local box = self.boxes[i]
		self.lastTraceCount += 1
		local frac, normal, startSolid, allSolid, penetration = sweepBox(start, hull, delta, box)
		if startSolid then
			anyStartSolid = true
		end
		if allSolid then
			allSolidId = box.id
		end
		if normal and frac < best then
			best = frac
			bestNormal = normal
			bestId = box.id
			bestPenetration = penetration or 0
		end
	end

	if best >= 1 then
		if allSolidId ~= 0 then
			return {
				fraction = 0,
				endPos = copy3(start),
				normal = { 0, 0, 0 },
				startSolid = true,
				allSolid = true,
				hitId = allSolidId,
			}
		end
		return {
			fraction = 1,
			endPos = copy3(endPos),
			normal = { 0, 0, 0 },
			startSolid = anyStartSolid,
			allSolid = false,
			hitId = 0,
			penetration = 0,
		}
	end

	local normal = bestNormal :: { number }
	local travel = best * length3(delta)
	local backoff = math.min(DIST_EPSILON, travel)
	-- Back the hull off ALONG THE NORMAL, i.e. away from the surface. The normal
	-- points out of the brush, so the removed fraction of the move is
	-- `+normal * DIST_EPSILON`, never minus: subtracting pushed the hull 1/32 of
	-- a unit INTO the wall, every trace from there started solid, and the stair
	-- probe (which starts exactly on the contact point) could never move.
	local hitPos = add3(start, scale3(delta, best))
	hitPos = sub3(hitPos, scale3(normal, -backoff))
	-- (kept as a subtraction of a negated normal to make the sign impossible to
	--  misread: hitPos = contact + normal * backoff)

	return {
		fraction = best,
		endPos = hitPos,
		normal = normal,
		startSolid = anyStartSolid,
		allSolid = false,
		hitId = bestId,
		penetration = bestPenetration,
	}
end

--[=[
	PM_ClipVelocity. Projects the velocity onto the plane, scaled by
	`overbounce`: 1.0 is a pure slide, values above 1 bounce. The result is
	zeroed component-wise below STOP_EPSILON, which is what kills the residual
	jitter when a player is wedged in a corner.

	Returns the blocked flags the engine returns:
	  0x01 floor (normal.z > 0), 0x02 wall (normal.z == 0).
]=]
function CollisionWorld.clipVelocity(
	vin: { number },
	normal: { number },
	overbounce: number
): ({ number }, number)
	local blocked = 0
	local angle = normal[3]
	if angle > 0 then
		blocked = blocked + 1
	end
	if angle == 0 then
		blocked = blocked + 2
	end

	local backoff = dot3(vin, normal) * overbounce
	local out = { 0, 0, 0 }
	for i = 1, 3 do
		local change = vin[i] - normal[i] * backoff
		if change > -STOP_EPSILON and change < STOP_EPSILON then
			change = 0
		end
		out[i] = change
	end
	return out, blocked
end

--[=[
	PM_FlyMove, the four-bump slide.

	This is the function that decides where the player actually ends up, and it is
	the reason a port without it never feels like GoldSrc: the speed you can carry
	around a corner lives here, not in PM_Accelerate.

	Behaviour worth knowing when reading the code:

	  * up to FOUR bumps per step; each bump traces to the end of the remaining
	    time and clips against up to five planes;
	  * on the first bump against a single plane while walking, a floor plane
	    clips with overbounce 1.0 and a wall with 1.0 + bounce*(1-friction),
	    which at sv_bounce 1 and friction 1 is 1.0 (a pure slide);
	  * two planes meeting are resolved by projecting along their crease
	    (cross product), which is the "walk into a corner and keep sliding"
	    behaviour;
	  * if the resulting velocity points back against the original move
	    direction, it is zeroed -- that is the dead stop against a wall.

	`velocity` is mutated in place and also returned, together with the new
	origin and the blocked flags.
]=]
export type FlyMoveResult = {
	origin: { number },
	velocity: { number },
	blocked: number,
	traces: number,
}

function CollisionWorld.flyMove(
	self: any,
	originIn: { number },
	velocityIn: { number },
	hull: Hull,
	frametime: number,
	movevars: any
): FlyMoveResult
	local origin = copy3(originIn)
	local velocity = copy3(velocityIn)
	local original = copy3(velocityIn)
	local primal = copy3(velocityIn)

	local numbumps = 4
	local blocked = 0
	local planes: { { number } } = {}
	local timeLeft = frametime
	local allFraction = 0
	local traces = 0

	for _ = 1, numbumps do
		if velocity[1] == 0 and velocity[2] == 0 and velocity[3] == 0 then
			break
		end

		local endPos = add3(origin, scale3(velocity, timeLeft))
		local trace = CollisionWorld.trace(self, origin, endPos, hull)
		traces += 1
		allFraction += trace.fraction

		--[=[
			Depenetration. The engine never has to deal with a hull that is
			INSIDE a brush: its sweeps always back off by DIST_EPSILON, so a
			resting player sits a hair ABOVE the floor and every trace starts
			free. Roblox does the opposite -- a collidable part resting on
			another is always slightly inside it -- and here that meant the
			first trace of every step reported start-solid at fraction 0, the
			clip below zeroed the velocity against the floor plane, and the
			player could not move at all.

			So: if the hull starts inside geometry, push it out along the
			shallowest normal by the depth of the overlap, and move nothing
			along the velocity yet. That is the smallest correction that
			restores the engine's own invariant, and it leaves the caller's
			ground/air decision to the next categorize, which will now see a
			clean trace.
		]=]
		if trace.startSolid and not trace.allSolid and (trace.penetration or 0) > 0 then
			local n = trace.normal
			local push = (trace.penetration or 0) + DIST_EPSILON
			origin = { origin[1] + n[1] * push, origin[2] + n[2] * push, origin[3] + n[3] * push }
			-- Keep the velocity: a body resting on the floor must not lose the
			-- horizontal speed it is trying to use, only the component that
			-- pushed into the surface.
			velocity = CollisionWorld.clipVelocity(velocity, n, 1)
			if velocity[1] == 0 and velocity[2] == 0 and velocity[3] == 0 then
				break
			end
			continue
		end

		if trace.allSolid then
			return { origin = origin, velocity = { 0, 0, 0 }, blocked = 4, traces = traces }
		end

		if trace.fraction > 0 then
			origin = copy3(trace.endPos)
			velocity = copy3(original)
			planes = {}
		end

		if trace.fraction == 1 then
			break
		end

		-- floor flag
		if trace.normal[3] > 0.7 then
			blocked = blocked - blocked % 2 + 1
		end
		-- step / wall flag (normal[2] == 0)
		if trace.normal[3] == 0 then
			blocked = blocked - blocked % 4 + (if blocked % 4 >= 2 then 2 else 0) + 2
		end

		timeLeft -= timeLeft * trace.fraction

		if #planes >= 5 then
			velocity = { 0, 0, 0 }
			break
		end

		table.insert(planes, copy3(trace.normal))

		local numplanes = #planes
		-- PM_FlyMove: `if (numplanes == 1 && movetype == WALK && (onground == -1 || friction != 1))`
		-- In this port the caller is always MOVETYPE_WALK, and friction for a
		-- walker is never exactly 1, so the branch is taken whenever a single
		-- plane was hit.
		if numplanes == 1 then
			local plane = planes[1]
			local newVelocity
			if plane[3] > 0.7 then
				newVelocity = CollisionWorld.clipVelocity(original, plane, 1)
			else
				-- `pmove->movevars->bounce` and `pmove->friction` -- NOT
				-- sv_friction. sv_friction is 4 (a coefficient); the per-player
				-- `pmove->friction` is a MULTIPLIER that stays at 1.0 for a
				-- multiplayer walker, so the overbounce here is 1 + bounce*0 = 1.
				--
				-- Feeding sv_friction into this expression instead gives
				-- 1 + 1*(1-4) = -2, and a velocity scaled by -2 per bump:
				-- a player pressed against a wall was thrown to 16605 u/s.
				local nbounce = movevars.bounce or 1
				local playerFriction = movevars.playerFriction or 1
				newVelocity = CollisionWorld.clipVelocity(
					original,
					plane,
					1.0 + nbounce * (1.0 - playerFriction)
				)
			end
			velocity = newVelocity
			original = copy3(newVelocity)
		else
			local found = false
			for i = 1, numplanes do
				local clipped = CollisionWorld.clipVelocity(original, planes[i], 1)
				local ok = true
				for jj = 1, numplanes do
					if jj ~= i and dot3(clipped, planes[jj]) < 0 then
						ok = false
						break
					end
				end
				if ok then
					velocity = clipped
					found = true
					break
				end
			end

			if not found then
				if numplanes ~= 2 then
					velocity = { 0, 0, 0 }
					break
				end
				local dir = cross3(planes[1], planes[2])
				local d = dot3(dir, velocity)
				velocity = scale3(dir, d)
			end

			if dot3(velocity, primal) <= 0 then
				velocity = { 0, 0, 0 }
				break
			end
		end
	end

	if allFraction == 0 then
		velocity = { 0, 0, 0 }
	end

	return { origin = origin, velocity = velocity, blocked = blocked, traces = traces }
end

--[=[
	Standing hull test for PM_UnDuck: is the 72-unit hull valid at this origin?
	The engine traces a point (start == end) with the standing hull and checks
	`startsolid`.
]=]
function CollisionWorld.hullFits(self: any, origin: { number }, hull: Hull): boolean
	local trace = CollisionWorld.trace(self, origin, origin, hull)
	return not trace.startSolid
end

return CollisionWorld

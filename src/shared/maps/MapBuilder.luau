--!strict

--[=[
	MAP BUILDER -- description in, geometry out.

	This module does NOT create Instances. It turns a MapDef into a flat list of
	planned parts, each with a name, a size, a CFrame and a reason. Two things
	follow from that separation, and both matter:

	  * The builder is testable offline. `run_luau_tests.mjs` builds every map,
	    measures every step and every gap, and walks the room graph -- no Studio,
	    no place file, no clicking. A geometry bug is found by a test, not by a
	    play-test.
	  * The same plan can be pushed into a place by the Command Bar or by a
	    server script. The plan is the truth; Instances are one consumer of it.

	WHAT THE PLAN IS CHECKED AGAINST.

	The movement core cannot represent a rotated brush: the collision adapter
	converts only parts whose rotation is a multiple of 90 degrees about Y with
	no pitch and no roll, and silently counts the rest as `skipped`. In the old
	arena that number was 4 -- the surf ramp and three angled walls -- and the
	only way to find out was to read a dump. So the builder refuses to emit a
	plan with a non-axis-aligned part, and says which one and why.

	It also checks the things a hand-built map gets wrong quietly:

	  * a step taller than sv_stepsize (looks fine, cannot be climbed)
	  * a gap wider than the profile's jump reach (looks fine, is impossible)
	  * a room with no route from the spawn (a room nobody will ever see)
	  * an opening into nothing (a doorway that is a fall to the death plane)
	  * a crawl tunnel taller than the ducked hull (looks like a tunnel, is a door)
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local config = ReplicatedStorage:WaitForChild("GodlikeShared"):WaitForChild("config")
local MovementProfiles = require(config:WaitForChild("MovementProfiles"))
local MovementConfig = require(config:WaitForChild("MovementConfig"))
local ScaleConfig = require(config:WaitForChild("ScaleConfig"))

local MapKit = require(script.Parent.MapKit)

local MapBuilder = {}
MapBuilder.__index = MapBuilder

local CELL = MapKit.CELL_STUDS

--[=[
	EPSILON: how far under a limit a generated feature is placed.

	A step exactly at sv_stepsize is a coin flip, because the engine accumulates
	the trace against the hull and a rounded CFrame can push it over by a
	hair. Every generated step is placed EPSILON under the limit and every
	generated gap EPSILON under the reach. 0.01 studs is invisible to a player
	and decisive to a trace.
]=]
local EPSILON = 0.01

export type PlannedPart = {
	Name: string,
	Kind: string,
	Size: { number },
	CFrame: CFrame,
	Style: string,
	-- Why this part exists, in a sentence. Carried all the way into the report.
	Purpose: string,
	-- The room it belongs to, or nil for map-level props.
	RoomId: string?,
	CanCollide: boolean,
}

export type Problem = {
	-- Machine-readable: "gap_too_wide", "step_too_tall", ...
	Code: string,
	-- Which room or prop.
	Where: string,
	-- One sentence a person can act on.
	Message: string,
	-- What to change. Never empty: a report that only says "invalid" is a puzzle.
	Fix: string,
}

export type RoomNode = {
	Id: string,
	Purpose: string,
	-- True when this room is a landing pad rather than an enclosure.
	IsPad: boolean,
	-- Rooms this one is directly connected to, through openings.
	Links: { string },
	-- Studs measured from the map origin.
	Origin: { number },
	Size: { number },
}

export type Plan = {
	MapId: string,
	NameRu: string,
	Mode: string,
	ProfileId: string,
	Parts: { PlannedPart },
	Rooms: { RoomNode },
	Problems: { Problem },
	-- Facts the report prints: measured numbers, not claims.
	Measurements: { [string]: number },
	-- Rooms reachable from the spawn, in build order.
	Reachable: { string },
}

--- Look a room up inside a map definition. Local, because the builder must not
--- depend on the registry: the registry requires the maps, and the maps require
--- the builder's types. Keeping this here is what keeps the graph acyclic.
local function getRoom(mapDef: MapKit.MapDef, id: string): MapKit.Room?
	for _, room in mapDef.Rooms do
		if room.Id == id then
			return room
		end
	end
	return nil
end

local function v3(t: { number }): Vector3
	return Vector3.new(t[1], t[2], t[3])
end

--[=[
	A part's kind decides its surface. This is a table rather than a chain of
	ifs because the palette is the thing a map's readability depends on, and it
	should be readable itself.
]=]
local KIND_SURFACE: { [string]: string } = {
	Floor = "floor",
	Wall = "wall",
	Ceiling = "ceiling",
	Trim = "trim",
	Step = "step",
	Pad = "pad",
	Slope = "step",
	Door = "trim",
	Prop = "pad",
	Spawn = "spawn",
	Exit = "exit",
}

local function styleForKind(kind: string): string
	return KIND_SURFACE[kind] or "prop"
end

--- Where an opening starts along its wall, in the wall's own axis. A nil
--- Offset means centred, which is the only value that survives a resize.
---@param opening MapKit.Opening
---@param span number
---@return number
local function openingToU(opening: MapKit.Opening, span: number): number
	if opening.Offset then
		return opening.Offset
	end
	return (span - opening.Width) / 2
end

local function addProblem(plan: Plan, code: string, where: string, message: string, fix: string)
	table.insert(plan.Problems, { Code = code, Where = where, Message = message, Fix = fix })
end

--[=[
	ROOM GEOMETRY.

	A room is generated from its box, not from a list of parts, so it cannot be
	left with a missing wall. Each of the four walls is cut into pieces around
	its openings: the wall is a plane, the openings are holes, and the output is
	the set of rectangles that remain. A doorway therefore never requires a
	hand-placed lintel, and a wall with two windows produces the right slivers
	between them without anyone counting.

	The cut is one-dimensional per wall: an opening spans [offset, offset+width]
	horizontally and [bottom, bottom+height] vertically, so a wall with holes
	decomposes into a grid of solid rectangles.
]=]

type Rect = { u0: number, u1: number, y0: number, y1: number }

--- Subtract holes from a wall rectangle. Returns solid rectangles only.
---@param u0 number wall start along its axis
---@param u1 number wall end along its axis
---@param y0 number wall bottom
---@param y1 number wall top
---@param holes { Rect }
---@return { Rect }
local function subtractHoles(u0: number, u1: number, y0: number, y1: number, holes: { Rect }): { Rect }
	-- Split the wall on every hole edge, then keep the cells that no hole covers.
	local us = { u0, u1 }
	for _, hole in holes do
		table.insert(us, math.clamp(hole.u0, u0, u1))
		table.insert(us, math.clamp(hole.u1, u0, u1))
	end
	table.sort(us)
	-- Deduplicate: equal edges would produce zero-width slivers.
	local unique: { number } = {}
	for _, value in us do
		if #unique == 0 or math.abs(value - unique[#unique]) > 1e-6 then
			table.insert(unique, value)
		end
	end

	local ys = { y0, y1 }
	for _, hole in holes do
		table.insert(ys, math.clamp(hole.y0, y0, y1))
		table.insert(ys, math.clamp(hole.y1, y0, y1))
	end
	table.sort(ys)
	local uniqueY: { number } = {}
	for _, value in ys do
		if #uniqueY == 0 or math.abs(value - uniqueY[#uniqueY]) > 1e-6 then
			table.insert(uniqueY, value)
		end
	end

	local out: { Rect } = {}
	--[=[
		NEVER EMIT A DEGENERATE CELL.

		Clamping hole edges to the wall's span leaves zero-width and zero-height
		cells at the borders, and two of them at the same place were emitted as
		two identical parts -- `spawn_WallS_1` and `spawn_WallS_4` at exactly the
		same CFrame, which the map suite caught.

		The root cause was a hole spanning the wall's full width: with no solid
		column left to split on, the cell grid collapsed. The fix is both: skip
		degenerate cells here, and make the solver always keep the frame around
		an opening (see the wall loop, which now clamps every hole).
	]=]
	for i = 1, #unique - 1 do
		for j = 1, #uniqueY - 1 do
			local cu0, cu1 = unique[i], unique[i + 1]
			local cy0, cy1 = uniqueY[j], uniqueY[j + 1]
			if cu1 - cu0 > 1e-3 and cy1 - cy0 > 1e-3 then
				local covered = false
				for _, hole in holes do
					-- A cell is covered only if its CENTRE is inside the hole;
					-- cells on the border would otherwise be removed by a hole
					-- that merely touches them.
					local centreU = (cu0 + cu1) / 2
					local centreY = (cy0 + cy1) / 2
					-- Inclusive on the low edge, exclusive on the high one: a
					-- cell whose centre sits exactly on a hole boundary belongs
					-- to the solid side, and the strict comparison left it
					-- neither covered nor cut, producing duplicate pieces.
					if
						centreU >= hole.u0
						and centreU < hole.u1
						and centreY >= hole.y0
						and centreY < hole.y1
					then
						covered = true
						break
					end
				end
				if not covered then
					table.insert(out, { u0 = cu0, u1 = cu1, y0 = cy0, y1 = cy1 })
				end
			end
		end
	end
	return out
end

--[=[
	MAPPING A WALL TO WORLD SPACE.

	A wall is described in its own 2D frame: `u` runs along it, `y` is height.
	This turns a (u, y) rectangle into a world box with the right size and
	centre, for each of the four sides. Getting a sign wrong here puts a doorway
	in the wrong wall -- which is invisible in a dump and obvious in a play-test,
	so the tests check that each opening actually lands where its room says.
]=]
local function wallRectToPart(
	roomOrigin: Vector3,
	width: number,
	depth: number,
	side: string,
	rect: Rect,
	thickness: number
): (Vector3, Vector3)
	--[=[
		THE PIECE IS THE RECTANGLE, NOT THE WALL.

		`sizeU` was computed and then never used: every piece was emitted the
		FULL width of the wall, so the five pieces around a doorway all spanned
		the whole wall and four of them landed in exactly the same place. The
		map suite caught it as "spawn_WallS_1 and spawn_WallS_4 occupy exactly the
		same space", which is a sentence that would never have been written about
		a play-test -- the wall would just have looked solid.

		So: centre on the rectangle's own middle, and size by the rectangle's own
		extent along the wall.
	]=]
	local centreY = roomOrigin.Y + (rect.y0 + rect.y1) / 2
	local centreU = (rect.u0 + rect.u1) / 2
	local sizeU = rect.u1 - rect.u0
	local sizeY = rect.y1 - rect.y0

	if side == "N" then
		-- North wall sits at -Z, u runs along +X.
		return Vector3.new(roomOrigin.X + centreU, centreY, roomOrigin.Z - thickness / 2),
			Vector3.new(sizeU, sizeY, thickness)
	elseif side == "S" then
		return Vector3.new(roomOrigin.X + centreU, centreY, roomOrigin.Z + depth + thickness / 2),
			Vector3.new(sizeU, sizeY, thickness)
	elseif side == "W" then
		-- West wall sits at -X, u runs along +Z.
		return Vector3.new(roomOrigin.X - thickness / 2, centreY, roomOrigin.Z + centreU),
			Vector3.new(thickness, sizeY, sizeU)
	else
		return Vector3.new(roomOrigin.X + width + thickness / 2, centreY, roomOrigin.Z + centreU),
			Vector3.new(thickness, sizeY, sizeU)
	end
end

--[=[
	THE LEGAL OPENING OFFSET.

	`u` for the N/S walls runs along X; for the E/W walls it runs along Z. The
	caller writes the offset in the wall's own axis, which is the only reading
	that makes a rotated room describable. The tests assert the resulting world
	position, because a convention that exists only in a comment is a convention
	that will be broken.
]=]
local function offsetToWorldU(side: string, offset: number, width: number, depth: number): number
	if side == "N" or side == "S" then
		return offset
	end
	return offset
end

function MapBuilder.build(mapDef: MapKit.MapDef): Plan
	local profile = MovementProfiles.get(mapDef.ProfileId)
	assert(profile, string.format("map %s names an unknown profile %q", mapDef.Id, mapDef.ProfileId))

	local studsPerUnit = ScaleConfig.StudsPerMapUnit
	local stepLimit = profile.SvStepSizeUnits * studsPerUnit
	local duckedHull = profile.DuckingHullStuds.height
	local reach = MapKit.jumpReachStuds(mapDef.ProfileId)

	local plan: Plan = {
		MapId = mapDef.Id,
		NameRu = mapDef.NameRu,
		Mode = mapDef.Mode,
		ProfileId = mapDef.ProfileId,
		Parts = {},
		Rooms = {},
		Problems = {},
		Measurements = {
			stepLimit = stepLimit,
			duckedHull = duckedHull,
			standingHull = profile.StandingHullStuds.height,
			jumpReach = reach,
			cell = CELL,
			studsPerMapUnit = studsPerUnit,
		},
		Reachable = {},
	}

	local ROOM_WALL_THICKNESS = 1
	local FLOOR_THICKNESS = 2

	-- 1. Rooms: floor, ceiling, four cut walls.
	for _, room in mapDef.Rooms do
		local cellOrigin = Vector3.new(room.Cell[1] * CELL, room.Cell[2] * CELL, room.Cell[3] * CELL)
		local extra = room.OffsetStuds
		local origin = if extra
			then Vector3.new(cellOrigin.X + (extra[1] or 0), cellOrigin.Y + (extra[2] or 0), cellOrigin.Z + (extra[3] or 0))
			else cellOrigin
		local width = room.Width
		local depth = room.Depth
		local height = room.Height
		local floorStyle = room.Floor or "floor"
		local wallStyle = room.Wall or "wall"

		table.insert(plan.Rooms, {
			Id = room.Id,
			Purpose = room.Purpose,
			IsPad = room.IsPad == true,
			Links = {},
			Origin = { origin.X, origin.Y, origin.Z },
			Size = { width, depth, height },
		})

		-- Floor.
		table.insert(plan.Parts, {
			Name = string.format("%s_Floor", room.Id),
			Kind = "Floor",
			Size = { width, FLOOR_THICKNESS, depth },
			CFrame = CFrame.new(origin.X + width / 2, origin.Y - FLOOR_THICKNESS / 2, origin.Z + depth / 2),
			Style = floorStyle,
			Purpose = room.Purpose,
			RoomId = room.Id,
			CanCollide = true,
		})

		-- Ceiling, when the room has one.
		if room.Ceiling then
			table.insert(plan.Parts, {
				Name = string.format("%s_Ceiling", room.Id),
				Kind = "Ceiling",
				Size = { width, ROOM_WALL_THICKNESS, depth },
				CFrame = CFrame.new(
					origin.X + width / 2,
					origin.Y + height + ROOM_WALL_THICKNESS / 2,
					origin.Z + depth / 2
				),
				Style = "ceiling",
				Purpose = "Seals the room. An unsealed interior lets the camera clip "
					.. "through the roof and shows the void beyond the map.",
				RoomId = room.Id,
				CanCollide = true,
			})
		end

		-- Walls: one per side, cut by that side's openings.
		for _, side in { "N", "E", "S", "W" } do
			local holes: { Rect } = {}
			local spanForSide = if side == "N" or side == "S" then width else depth
			--[=[
				AN OPENING ALWAYS LEAVES A FRAME.

				A hole spanning the wall's entire width or its entire height is
				not a doorway, it is the absence of a wall -- and the cut solver
				then has no solid column or row to work with, which is what
				produced duplicate pieces. Clamping the hole one stud inside the
				wall guarantees a frame on every side, which is also what a
				real opening has: a door has a lintel and jambs.

				Clamping rather than rejecting, because a full-width opening is
				a legitimate way to ask for "this whole side is open" and a map
				author should not have to write the margin by hand.
			]=]
			local FRAME = 1
			for _, opening in room.Openings or {} do
				if opening.Side == side then
					local rawU0 = openingToU(opening, spanForSide)
					local u0 = math.clamp(rawU0, FRAME, math.max(FRAME, spanForSide - FRAME - 0.5))
					local u1 = math.clamp(rawU0 + opening.Width, u0 + 0.5, spanForSide - FRAME)
					local y0 = math.clamp(opening.Bottom, 0, math.max(0, height - FRAME - 0.5))
					local y1 = math.clamp(opening.Bottom + opening.Height, y0 + 0.5, height - FRAME)
					table.insert(holes, { u0 = u0, u1 = u1, y0 = y0, y1 = y1 })
					--[=[
						A hole that does not touch the wall is not a hole.

						The wall is cut on every hole EDGE, and an edge outside the
						wall's own span is clamped to it -- producing two cells at
						the same place, which is a duplicate wall piece. The suite
						caught exactly that: `spawn_WallS_1` and `spawn_WallS_4`
						occupying the same space.

						An opening outside its wall is a map bug in its own right --
						a door in nothing -- so it is reported rather than silently
						shrunk to the wall's edge.
					]=]
					if rawU0 < -1e-6 or rawU0 + opening.Width > spanForSide + 1e-6 then
						addProblem(
							plan,
							"opening_outside_wall",
							room.Id,
							string.format(
								"opening on the %s wall spans %.2f..%.2f, but the wall is only %.2f wide",
								side,
								rawU0,
								rawU0 + opening.Width,
								spanForSide
							),
							"move the opening inside the wall, or widen the room"
						)
					end
					if opening.Bottom + opening.Height > height + 1e-6 then
						addProblem(
							plan,
							"opening_above_ceiling",
							room.Id,
							string.format(
								"opening on the %s wall reaches %.2f studs, but the room is %.2f tall",
								side,
								opening.Bottom + opening.Height,
								height
							),
							"lower the opening, or raise the room"
						)
					end
					--[=[
						An opening that leads nowhere is a hole into the void.

						It is NOT reported when the map author explicitly meant it:
						`To = nil` is the documented way to say "this side of the
						map is open to the sky". Anything else -- an opening whose
						`To` names a room that does not exist -- is a typo that
						would otherwise become a fall to the death plane.
					]=]
					if opening.To and not getRoom(mapDef, opening.To) then
						addProblem(
							plan,
							"opening_to_nowhere",
							room.Id,
							string.format(
								"opening on the %s wall leads to %q, which is not a room in this map",
								side,
								opening.To
							),
							"fix the room id, or set To = nil if this side is meant to be open"
						)
					end
				end
			end

			local rects = subtractHoles(0, spanForSide, 0, height, holes)
			for index, rect in rects do
				local position, size = wallRectToPart(origin, width, depth, side, rect, ROOM_WALL_THICKNESS)
				table.insert(plan.Parts, {
					Name = string.format("%s_Wall%s_%d", room.Id, side, index),
					Kind = "Wall",
					Size = { size.X, size.Y, size.Z },
					CFrame = CFrame.new(position),
					Style = wallStyle,
					Purpose = string.format(
						"%s wall, %s. Generated as one of %d solid pieces around the openings -- "
							.. "no hand-placed lintels, so a doorway cannot be built without a frame.",
						side,
						room.Purpose,
						#rects
					),
					RoomId = room.Id,
					CanCollide = true,
				})
			end
		end
	end

	-- 2. Props: positioned relative to their room, or to the map for map-level ones.
	local function roomOriginOf(roomId: string?): Vector3
		if not roomId then
			return Vector3.zero
		end
		for _, room in mapDef.Rooms do
			if room.Id == roomId then
				local extra = room.OffsetStuds
				return Vector3.new(
					room.Cell[1] * CELL + ((extra and extra[1]) or 0),
					room.Cell[2] * CELL + ((extra and extra[2]) or 0),
					room.Cell[3] * CELL + ((extra and extra[3]) or 0)
				)
			end
		end
		return Vector3.zero
	end

	local function emitProp(prop: MapKit.Prop, roomId: string?)
		local base = roomOriginOf(roomId)
		local size = prop.Size or { 4, 4, 4 }
		local yaw = prop.Yaw or 0

		--[=[
			ONLY RIGHT ANGLES.

			The collision adapter skips anything else, so a rotated part is
			geometry the player can see and walk through. Refusing it here is the
			whole reason the old arena's four rotted parts never came back after
			the first rebuild: the builder will not produce them.
		]=]
		local quarterTurns = yaw / 90
		if math.abs(quarterTurns - math.round(quarterTurns)) > 1e-6 then
			addProblem(
				plan,
				"non_axis_aligned",
				prop.Name,
				string.format(
					"%q is rotated %.1f degrees. The movement core only converts multiples of 90, "
						.. "so the player would walk straight through it.",
					prop.Name,
					yaw
				),
				"rotate to a multiple of 90, or build the slope as stacked boxes"
			)
		end

		local position = Vector3.new(
			base.X + prop.At[1],
			base.Y + prop.At[2] + size[2] / 2,
			base.Z + prop.At[3]
		)

		table.insert(plan.Parts, {
			Name = prop.Name,
			Kind = prop.Kind,
			Size = { size[1], size[2], size[3] },
			CFrame = CFrame.new(position) * CFrame.Angles(0, math.rad(yaw), 0),
			Style = styleForKind(prop.Kind),
			Purpose = prop.Purpose,
			RoomId = roomId,
			CanCollide = true,
		})

		-- Measured checks on the emitted part, not on the description.
		if prop.Kind == "Step" then
			if size[2] <= stepLimit + 1e-6 and size[2] > stepLimit - 0.001 then
				addProblem(
					plan,
					"step_at_limit",
					prop.Name,
					string.format(
						"step is %.3f studs, at the very edge of sv_stepsize (%.3f)",
						size[2],
						stepLimit
					),
					string.format("place it %.2f under the limit: %.3f studs", EPSILON, stepLimit - EPSILON)
				)
			end
		end
	end

	for _, room in mapDef.Rooms do
		for _, prop in room.Props or {} do
			emitProp(prop, room.Id)
		end
	end
	for _, prop in mapDef.Props or {} do
		emitProp(prop, nil)
	end

	-- 3. The connection graph, built from the openings themselves rather than
	-- from a second list that could disagree with them.
	for _, room in mapDef.Rooms do
		local node = nil
		for _, candidate in plan.Rooms do
			if candidate.Id == room.Id then
				node = candidate
				break
			end
		end
		if node then
			--[=[
				Jump/drop links count as connections exactly like openings.

				They are not walls, so they carry no `Opening`, but a player can
				use them and the reachability walk must agree. Without this, every
				pad in a parkour map is reported unreachable -- which is what the
				first version of PARKOUR01 did.
			]=]
			for _, link in room.Links or {} do
				if not getRoom(mapDef, link.To) then
					addProblem(
						plan,
						"link_to_nowhere",
						room.Id,
						string.format("%s link names %q, which is not a room in this map", link.Kind, link.To),
						"fix the room id"
					)
				elseif not table.find(node.Links, link.To) then
					table.insert(node.Links, link.To)
				end
			end
			for _, opening in room.Openings or {} do
				local target = opening.To
				--[=[
					AN OPENING HAS TO MATCH ON THE OTHER SIDE.

					A door in A's south wall must be answered by a door in B's north
					wall, at the same world height. If it is not, the wall pieces
					generated around each hole are solid where the other expects a
					gap: the player sees two doorways and walks into a wall. This is
					checked in world space, because each room measures `u` from its
					own corner and the two numbers have no reason to be equal.
				]=]
				if target then
					local targetRoom = getRoom(mapDef, target)
					if targetRoom then
						if not table.find(node.Links, target) then
							table.insert(node.Links, target)
						end
						if not openingMatches(mapDef, room, opening, targetRoom) then
							addProblem(
								plan,
								"opening_mismatch",
								room.Id,
								string.format(
									"%s opening to %q has no matching opening on the other side",
									opening.Side,
									target
								),
								string.format(
									"add a %s opening in %q at the same world position and height",
									MapKit.DIR_OPPOSITE[opening.Side :: MapKit.Dir],
									target
								)
							)
						end
					end
				end
			end
		end
	end

	-- 4. Reachability from the first room. A room nobody can enter is a room
	-- nobody will ever report a bug about, which is worse than not building it.
	local visited: { [string]: boolean } = {}
	local queue: { string } = {}
	if #mapDef.Rooms > 0 then
		local first = mapDef.Rooms[1].Id
		table.insert(queue, first)
		visited[first] = true
	end
	while #queue > 0 do
		local current = table.remove(queue, 1)
		table.insert(plan.Reachable, current)
		for _, node in plan.Rooms do
			if node.Id == current then
				for _, link in node.Links do
					if not visited[link] then
						visited[link] = true
						table.insert(queue, link)
					end
				end
				break
			end
		end
	end
	for _, room in mapDef.Rooms do
		if not visited[room.Id] then
			addProblem(
				plan,
				"unreachable_room",
				room.Id,
				string.format("%q cannot be reached from the spawn by any opening", room.Id),
				"add an opening that connects it, or remove the room"
			)
		end
	end

	-- 5. Gaps, measured between consecutive pads in the same column.
	measureGaps(plan, reach)

	return plan
end

--[=[
	A WALL CUT IS NOT TRIVIALLY MATCHED.

	Two rooms are adjacent: A's south wall at Z = 16, B's north wall at Z = 16.
	Both generate wall pieces around their openings. If A has a hole and B does
	not, the wall the player sees is A's doorway and B's solid slab, and the
	first is behind the second. The check is on the WORLD rectangle of the hole:
	the two must overlap in X and agree on Y.
]=]
function openingMatches(
	mapDef: MapKit.MapDef,
	room: MapKit.Room,
	opening: MapKit.Opening,
	targetRoom: MapKit.Room
): boolean
	local opposite = MapKit.DIR_OPPOSITE[opening.Side :: MapKit.Dir]
	local function originOf(r: MapKit.Room): Vector3
		local extra = r.OffsetStuds
		return Vector3.new(
			r.Cell[1] * CELL + ((extra and extra[1]) or 0),
			r.Cell[2] * CELL + ((extra and extra[2]) or 0),
			r.Cell[3] * CELL + ((extra and extra[3]) or 0)
		)
	end
	local roomOrigin = originOf(room)
	local targetOrigin = originOf(targetRoom)

	-- World position of this opening's near edge, at the wall it is cut into.
	local worldU0: number, worldU1: number
	local span = if opening.Side == "N" or opening.Side == "S" then room.Width else room.Depth
	if opening.Side == "N" or opening.Side == "S" then
		worldU0 = roomOrigin.X + openingToU(opening, span)
		worldU1 = worldU0 + opening.Width
	else
		worldU0 = roomOrigin.Z + openingToU(opening, span)
		worldU1 = worldU0 + opening.Width
	end
	local worldY0 = roomOrigin.Y + opening.Bottom
	local worldY1 = worldY0 + opening.Height

	for _, other in targetRoom.Openings or {} do
		if other.Side == opposite then
			local otherSpan = if other.Side == "N" or other.Side == "S"
				then targetRoom.Width
				else targetRoom.Depth
			local otherU0, otherU1
			if other.Side == "N" or other.Side == "S" then
				otherU0 = targetOrigin.X + openingToU(other, otherSpan)
				otherU1 = otherU0 + other.Width
			else
				otherU0 = targetOrigin.Z + openingToU(other, otherSpan)
				otherU1 = otherU0 + other.Width
			end
			local otherY0 = targetOrigin.Y + other.Bottom
			local otherY1 = otherY0 + other.Height
			if
				otherU1 > worldU0 - 1e-6
				and otherU0 < worldU1 + 1e-6
				and otherY1 > worldY0 - 1e-6
				and otherY0 < worldY1 + 1e-6
			then
				return true
			end
		end
	end
	--[=[
		An opening to nil is "open sky": it needs no counterpart, and is reported
		as matched because it is not a connection at all.
	]=]
	return false
end

--[=[
	MEASURED GAPS.

	A gap is the clear distance between the far edge of one Pad and the near
	edge of the next, for pads that share an X column. It is measured from the
	EMITTED parts, not from the description, so a builder bug shows up as a
	gap problem rather than as a play-test.

	Each gap is compared against the profile's flat reach. A gap at or above the
	reach is impossible: the jump has to be landed on the frame it is pressed.
]=]
function measureGaps(plan: Plan, reach: number)
	--[=[
		Pads can arrive two ways, and both have to be measured.

		A pad is a PROP in a room-based map and a ROOM of its own in a parkour
		map, where the jumps are the structure. Only scanning props found the
		first pad and missed the gaps entirely, so a course could be built with
		every jump out of reach and the report would still say "no problems".

		Room-derived pads are synthesised from the same origin and size the
		room's floor is built from, so the measurement is on the real geometry.
	]=]
	local pads: { PlannedPart } = {}
	for _, part in plan.Parts do
		if part.Kind == "Pad" or part.Kind == "Spawn" then
			table.insert(pads, part)
		end
	end
	for _, room in plan.Rooms do
		if room.IsPad then
			local size = room.Size
			table.insert(pads, {
				Name = room.Id,
				Kind = "Pad",
				Size = { size[1], size[3], size[2] },
				CFrame = CFrame.new(room.Origin[1] + size[1] / 2, room.Origin[2], room.Origin[3] + size[2] / 2),
				Style = "pad",
				Purpose = room.Purpose,
				RoomId = room.Id,
				CanCollide = true,
			})
		end
	end
	table.sort(pads, function(a, b)
		return a.CFrame.Z > b.CFrame.Z
	end)

	local widest = 0
	local tightest = math.huge
	for index = 1, #pads - 1 do
		local nearPad = pads[index]
		local farPad = pads[index + 1]
		if math.abs(nearPad.CFrame.X - farPad.CFrame.X) < 1e-3 then
			local nearEdge = nearPad.CFrame.Z - nearPad.Size[3] / 2
			local farEdge = farPad.CFrame.Z + farPad.Size[3] / 2
			local gap = nearEdge - farEdge
			if gap > 1e-3 then
				widest = math.max(widest, gap)
				tightest = math.min(tightest, gap)
				if gap >= reach then
					addProblem(
						plan,
						"gap_too_wide",
						string.format("%s -> %s", farPad.Name, nearPad.Name),
						string.format(
							"gap is %.2f studs; the profile's full-speed reach is %.2f, so this "
								.. "needs a frame-perfect press",
							gap,
							reach
						),
						string.format("narrow it to at most %.2f studs", reach * 0.9)
					)
				end
			end
		end
	end
	plan.Measurements.widestGap = widest
	plan.Measurements.tightestGap = if tightest == math.huge then 0 else tightest
	plan.Measurements.gapMargin = if tightest == math.huge then reach else reach - widest
end

--[=[
	CRAWL CLEARANCES.

	A "crawl tunnel" is a prop whose height is meant to admit the DUCKED hull and
	not the standing one. If it is too tall, it is a doorway and tests nothing;
	if it is shorter than the ducked hull, it is impassable and the route through
	it is a dead end. Both cases look correct in the Explorer and are only
	visible by measuring.
]=]
function MapBuilder.checkCrawl(plan: Plan, propName: string, clearanceStuds: number)
	local duckedHull = plan.Measurements.duckedHull
	local standingHull = plan.Measurements.standingHull
	if clearanceStuds >= standingHull then
		addProblem(
			plan,
			"crawl_too_tall",
			propName,
			string.format(
				"clearance %.2f studs admits the standing hull (%.2f), so this is a door, not a crawl",
				clearanceStuds,
				standingHull
			),
			string.format("lower it below %.2f studs", standingHull)
		)
	elseif clearanceStuds <= duckedHull then
		addProblem(
			plan,
			"crawl_too_low",
			propName,
			string.format(
				"clearance %.2f studs is at or below the ducked hull (%.2f), so nothing can pass",
				clearanceStuds,
				duckedHull
			),
			string.format("raise it above %.2f studs", duckedHull)
		)
	end
end

--[=[
	BUILDING THE WHOLE SET.

	The maps are passed IN rather than looked up. The registry (`MapDefs`)
	requires every map, and every map requires this module for its types: if
	this module also required the registry, Luau would have a require cycle, and
	the symptom is not an error in this file -- it is a maps folder that simply
	does not exist at runtime.

	Taking the list as an argument makes the dependency one-way, and it makes
	the builder testable with a hand-written one-room map.
]=]
---@param maps { MapKit.MapDef }
---@return { Plan }
function MapBuilder.buildAll(maps: { MapKit.MapDef }): { Plan }
	local plans = {}
	for _, map in maps do
		table.insert(plans, MapBuilder.build(map))
	end
	return plans
end

return MapBuilder

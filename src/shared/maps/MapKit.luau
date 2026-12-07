--!strict

--[=[
	MAPS AS DATA, NOT AS AN AUTO-BUILDER.

	The test arena was a script that called `makePart` sixty times with absolute
	coordinates. It worked, and it could not answer a single question a real map
	needs: which room is this wall part of, what does this door connect, which
	side is outside, what is this pad FOR.

	So a map is now a TABLE. Each room says what it is; each opening says what it
	joins; each prop says what it exercises. The builder turns that description
	into geometry, and -- more importantly -- into a report: the connection graph
	between rooms, the purpose of every walkable surface, and a list of anything
	that is physically impossible for the movement core.

	WHY CODE AND NOT PARTS IN A .rbxl.

	Two reasons, both learned the hard way in this project:

	  * A part in a place file has no review. The rotated walls sat in the arena
	    for months, were skipped by the collision adapter, and the only way to
	    find out was to read `skipped 4` in a dump. As data, the build report
	    says it before anyone plays.
	  * Geometry that matters is derived from the PHYSICS PROFILE, not typed by
	    hand. A step is built one millimetre under `sv_stepsize`; a gap is
	    derived from the jump reach. Typing those numbers into a place file
	    guarantees they drift the moment the profile changes.

	The Command Bar is still the tool: it builds a preview into the workspace so
	the map can be flown around and edited live. What it is not is the place
	where the map lives.

	WHAT THE MOVEMENT CORE CAN AND CANNOT SEE.

	This is the constraint the whole format is shaped around. The collision
	adapter converts a part only when it is axis-aligned in map space: yaw in
	multiples of 90 degrees, no pitch, no roll. Everything else is skipped, so
	the player walks through it. `Slope` exists as a kind anyway, because the
	report has to NAME the geometry it cannot use instead of silently dropping
	it -- a ramp you can see and fall through is the single most confusing thing
	a play-tester can meet.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local config = ReplicatedStorage:WaitForChild("GodlikeShared"):WaitForChild("config")
local MovementProfiles = require(config:WaitForChild("MovementProfiles"))
local MovementConfig = require(config:WaitForChild("MovementConfig"))

--[=[
	THE PALETTE.

	Deliberately narrow. A map built from eight styles reads as a place; a map
	built from eight hundred colours reads as a pile of parts. Every style is a
	(colour, material) pair chosen so that a player can tell what a surface DOES
	from across the room, without a HUD:

	  * floor / floorAccent -- where you may walk
	  * wall                -- what stops you; also the map's silhouette
	  * trim                -- the edge between floor and wall, so a corridor
	                           reads as a corridor and not as an open plane
	  * pad                 -- a platform you are meant to land on
	  * step                -- something you are meant to walk up
	  * hazard              -- something you are meant NOT to touch
	  * spawn / exit        -- the two points the map exists between

	Colours are muted on purpose: this is a Quake-era concrete-and-rust
	palette, not a Roblox obby. A saturated colour means "this is interactive",
	and it only works if almost nothing else is saturated.
]=]
export type SurfaceStyle = {
	Color: Color3,
	Material: Enum.Material,
	-- Roughness reads at a distance better than colour in a dim interior, so it
	-- is part of the style rather than a per-part afterthought.
	Reflectance: number,
}

local function style(color: Color3, material: Enum.Material, reflectance: number?): SurfaceStyle
	return { Color = color, Material = material, Reflectance = reflectance or 0 }
end

local SURFACES: { [string]: SurfaceStyle } = {
	floor = style(Color3.fromRGB(78, 82, 88), Enum.Material.Concrete),
	floorAccent = style(Color3.fromRGB(96, 88, 76), Enum.Material.Concrete),
	wall = style(Color3.fromRGB(104, 106, 112), Enum.Material.Brick),
	wallDark = style(Color3.fromRGB(72, 74, 80), Enum.Material.Brick),
	trim = style(Color3.fromRGB(126, 122, 110), Enum.Material.Metal),
	ceiling = style(Color3.fromRGB(58, 60, 66), Enum.Material.Concrete),
	pad = style(Color3.fromRGB(88, 118, 148), Enum.Material.SmoothPlastic),
	step = style(Color3.fromRGB(132, 122, 92), Enum.Material.Concrete),
	hazard = style(Color3.fromRGB(150, 74, 66), Enum.Material.DiamondPlate, 0.05),
	spawn = style(Color3.fromRGB(70, 130, 180), Enum.Material.SmoothPlastic, 0.1),
	exit = style(Color3.fromRGB(96, 150, 92), Enum.Material.Neon, 0.2),
	sign = style(Color3.fromRGB(200, 176, 104), Enum.Material.SmoothPlastic),
}

--- A named surface, or the escape hatch for a one-off colour.
---@param name string
---@return SurfaceStyle
local function surface(name: string): SurfaceStyle
	local found = SURFACES[name]
	if not found then
		error(string.format(
			"unknown surface style %q; the palette is: floor, floorAccent, wall, wallDark, trim, ceiling, pad, step, hazard, spawn, exit, sign",
			name
		))
	end
	return found
end

--[=[

	DIRECTIONS.

	Rooms are described in a grid of cells, not in studs. A cell is a cube of
	CELL_STUDS, which is the only unit a hand-written map should have to think
	about: "a corridor three cells long" survives a scale change, "a corridor 24
	studs long" does not.

	North is -Z. This is not arbitrary: the spawn faces north, the camera's
	forward at yaw 0 is -Z, and every comment in the movement code says "-Z". A
	map that used a different convention would put the player's back to the exit
	of the first corridor.

	[0,0,0] is the floor of the map's north-west corner cell, at Y = 0.

]=]

export type Dir = "N" | "E" | "S" | "W"

local DIR_VECTORS: { [Dir]: Vector3 } = {
	N = Vector3.new(0, 0, -1),
	E = Vector3.new(1, 0, 0),
	S = Vector3.new(0, 0, 1),
	W = Vector3.new(-1, 0, 0),
}

local DIR_OPPOSITE: { [Dir]: Dir } = { N = "S", S = "N", E = "W", W = "E" }

local DIR_YAW_DEGREES: { [Dir]: number } = { N = 180, E = 270, S = 0, W = 90 }

--[=[
	MESSAGES ARE PICKED HERE, NOT AT THE CALL SITE.

	Every failure in this file has to say three things: what is wrong, where,
	and -- the one that gets forgotten -- what to do about it. A message that
	only reports a symptom is a puzzle; the person reading it is in the middle
	of building a map and wants to be told which line to change.

	The wording is kept in one place so it stays consistent, and so a test can
	assert that a failure is never just a shrug.
]=]

export type Kind =
	| "Floor"
	| "Wall"
	| "Ceiling"
	| "Trim"
	| "Step"
	| "Pad"
	| "Slope"
	| "Door"
	| "Prop"
	| "Spawn"
	| "Exit"

--[=[
	WHY EACH PART EXISTS.

	This is the field that makes the whole thing worth doing. The old arena had
	parts called `StepTest_OverHeight2` -- a name that states a claim -- and
	nothing checked the claim. A `purpose` is a sentence a person reads in the
	build report: "the riser is one millimetre under sv_stepsize, so it MUST be
	walked up without jumping".

	The report prints these next to the measured geometry, so "is this map
	still testing what it was built to test" is answered by reading, not by
	remembering.
]=]

--[=[

	DESCRIBING A ROOM.

	A room is an axis-aligned box: Width along X, Depth along Z, Height along Y.
	Everything inside it -- floor, ceiling, four walls with holes in them -- is
	generated, so a room cannot be left with a missing wall by a typo.

	Coordinate convention for openings and props inside a room: `u` runs along
	the wall in studs from its -most end, `y` is the height of the opening's
	BOTTOM above the room floor. Both are in studs rather than cells because
	the interesting numbers (step height, duck clearance, door width) are
	derived from the physics and land between cell boundaries.

]=]

export type Opening = {
	-- Which wall it is cut into.
	Side: Dir,
	--[=[
		Offset along the wall, measured to the opening's NEAR EDGE -- or nil,
		which means "centred".

		Centred is the default for a reason. Two rooms that share a doorway
		measure `u` from their own corners, and the corners are different world
		points: a 16-stud room and a 24-stud room both with a door "4 studs from
		the end" put those doors 4 studs apart in world space. The builder
		catches it as `opening_mismatch`, but the honest fix is not to write the
		offset at all -- a centred door is centred from either side, by
		construction, and cannot drift when a room is resized.
	]=]
	Offset: number?,
	Width: number,
	-- Height of the opening's bottom above the room floor, and its height.
	-- The bottom is normally 0 (a doorway you walk through); a window or a
	-- crawl tunnel raises it.
	Bottom: number,
	Height: number,
	-- What lies beyond. nil means "outside the map" and is an error unless the
	-- room itself is the map's boundary -- the builder refuses to leave a hole
	-- into nothing, because that is a fall to the death plane, not a door.
	To: string?,
	-- Why this opening is the size it is. Printed in the report.
	Purpose: string,
}

--- How two rooms connect when there is no wall between them.
export type RoomLink = {
	To: string,
	Kind: "Jump" | "Drop" | "Walk",
	Purpose: string,
}

export type Room = {
	Id: string,
	-- What the room is FOR, in one sentence. Shown in the report and, later,
	-- in the intermission screen.
	Purpose: string,
	-- Position of the room's north-west floor corner, in cells.
	Cell: { number },
	--[=[
		Extra offset from the cell corner, in studs.

		Cells are the right unit for rooms that sit on a grid, and the wrong one
		for a landing pad: a parkour gap is 8.6 studs, not "half a cell", and a
		pad rounded to the grid turns a measured 8.6-stud jump into a 22-stud
		one. The builder measured that, and this field is the honest fix: the
		cell stays the coarse position, this stays exact.
	]=]
	OffsetStuds: { number }?,
	Width: number,
	Depth: number,
	Height: number,
	-- A room with no ceiling is open to the sky; the builder then adds a lip
	-- to every wall opening so the player cannot walk off the top.
	Ceiling: boolean,
	Floor: string?,
	Wall: string?,
	Openings: { Opening }?,
	--[=[
		Non-wall connections: a jump between pads, a drop off a ledge.

		A parkour gap is not a doorway -- there is no wall on either side, so
		there is no `Opening` to cut. But the rooms ARE connected, and a map
		where the connection graph does not know that reports every pad as
		unreachable. `Links` is the honest way to say "you get here by jumping".

		Each entry names the room on the other side and how, so the report can
		say "pad_2 to pad_3 by a 8.6-stud jump" instead of a bare edge.
	]=]
	Links: { RoomLink }?,
	--[=[
		A pad: a platform whose purpose is to be landed on. Marked explicitly
		rather than inferred from its name or its purpose text, because the gap
		measurement keys off it and a rename must not silently disable every
		jump check in the map.
	]=]
	IsPad: boolean?,
	-- Doors are the openings' moving parts: a frame and a slab. A locked door
	-- needs a key, and a key is not in this iteration.
	Tags: { string }?,
}

export type Prop = {
	-- A name a person can search for in the Explorer.
	Name: string,
	Kind: Kind,
	-- Position relative to the room's north-west floor corner, in studs:
	-- X along the room's width, Y up from its floor, Z along its depth.
	At: { number },
	-- Size in studs. nil means "derive it from Kind and the profile".
	Size: { number }?,
	-- Degrees about Y. Only multiples of 90 are legal: the collision adapter
	-- cannot represent anything else, and this format refuses to lie about it.
	Yaw: number?,
	Purpose: string,
}

--[=[
	THE CONNECTION GRAPH, AND WHY IT IS CHECKED.

	A map whose rooms are not connected is not a map, it is a set of rooms. The
	builder walks the openings from the spawn and reports every room it could
	not reach. That check has caught more real map bugs in this format's first
	day than any other.
]=]

export type MapDef = {
	Id: string,
	NameEn: string,
	NameRu: string,
	-- Which movement profile the map is built for. Geometry is sized from it,
	-- so a campaign map built against the parkour reach would be unfair in a
	-- way no amount of play-testing would fix.
	ProfileId: string,
	-- Which game mode this map belongs to. The main menu routes by this.
	Mode: "Campaign" | "Parkour",
	-- One line under the map's name in the menu.
	BlurbRu: string,
	-- Rooms in build order. The spawn room must exist and must be listed first.
	Rooms: { Room },
	-- Props outside any room (corridors, outdoor pieces). Kept, but rooms are
	-- the normal way to build.
	Props: { Prop }?,
	-- Stamp that goes on the built Model, so a stale map in a place is
	-- unambiguous.
	BuildStamp: string,
}

local MapKit = {}

MapKit.surface = surface
MapKit.SURFACES = SURFACES
MapKit.DIR_VECTORS = DIR_VECTORS
MapKit.DIR_OPPOSITE = DIR_OPPOSITE
MapKit.DIR_YAW_DEGREES = DIR_YAW_DEGREES

--[=[
	A cell is one second of run at the profile's speed, rounded to a stud. That
	is a deliberate unit: it makes a room "about a second across", which is a
	number a level designer can reason about when placing a jump. It also keeps
	cells comfortably bigger than the hull, so a one-cell corridor is always
	walkable.
]=]
MapKit.CELL_STUDS = 16

--- The step height the map must be built against: one `sv_stepsize`, used as
--- a LIMIT rather than a target. Generated steps sit just under it; anything
--- at or above it is a wall that looks like a step.
---@return number
function MapKit.stepLimitStuds(): number
	local profile = MovementProfiles.get(MovementProfiles.DefaultProfileId)
	return profile.SvStepSizeUnits * MovementConfig.StudsPerMapUnit
end

--- How far a full-speed jump carries, in studs, for the given profile.
---@param profileId string
---@return number
function MapKit.jumpReachStuds(profileId: string): number
	local profile = MovementProfiles.get(profileId)
	local air = 2 * profile.JumpVelocityStudsPerSecond / profile.GravityStudsPerSecondSquared
	return profile.MaxSpeedStudsPerSecond * air
end

return MapKit

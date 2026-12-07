--!strict

--[=[
	PARKOUR01 -- "Разминка" / Warm-up.

	THE SIMPLEST PARKOUR MAP THAT IS STILL A MAP. A run-up and four landing pads
	with three measured gaps between them. No maze, no dead end, no decoration:
	the player spawns, runs north, and jumps three times.

	It exists to answer one question: does the jump clear the gaps the profile
	says it should? The first version of a course like this asked that question
	badly -- gaps were picked by eye, the widest came out 62% over the real
	reach, and nothing said so. Now every gap is a FRACTION of the computed flat
	reach:

	    0.45 of reach -- a walk-up. Impossible to miss.
	    0.68 of reach -- needs a committed run, forgiving timing.
	    0.87 of reach -- needs a clean line and a late press.

	At 1.0 the gap IS the reach, which means the jump must be pressed on the
	exact frame: a coin flip that teaches nothing and reads as a bug. The
	hardest gap here leaves 13% in hand -- the difference between "that was
	tight" and "that was impossible".

	WHY CS_PARKOUR AND NOT THE CAMPAIGN PROFILE.

	The parkour mode is where the jump is the entire game, so it is the mode a
	jump-reach bug hurts most. The campaign runs the same physics; the
	differences live in the profile, not in the map.

	GEOMETRY DISCIPLINE.

	Every pad is axis-aligned. There is no ramp and no angled wall, because the
	collision adapter cannot represent them: it converts only parts rotated by a
	multiple of 90 degrees about Y, with no pitch and no roll, and silently
	counts the rest as `skipped`. The old arena had four such parts -- a surf
	ramp and three angled walls -- and the player walked through all of them.
	This map is built so that cannot happen, and the build report says so.
]=]

local MapKit = require(script.Parent.MapKit)

local REACH = MapKit.jumpReachStuds("CS_PARKOUR")

--[=[
	The gaps, as fractions of the computed reach. Derived, never typed: if the
	profile's speed or jump velocity changes, the gaps change with it and the
	map stays honest about what it is testing.
]=]
local FRACTIONS = { 0.45, 0.68, 0.87 }
local GAP_STUDS: { number } = {}
for _, fraction in FRACTIONS do
	table.insert(GAP_STUDS, REACH * fraction)
end

local PAD_SIZE = 10
local PAD_HEIGHT = 2
local CELL = MapKit.CELL_STUDS

local PARKOUR01: MapKit.MapDef = {
	Id = "PARKOUR01",
	NameEn = "Warm-up",
	NameRu = "РАЗМИНКА",
	ProfileId = "CS_PARKOUR",
	Mode = "Parkour",
	BlurbRu = string.format(
		"Три прыжка: %.1f, %.1f и %.1f студа при пределе %.1f.",
		GAP_STUDS[1],
		GAP_STUDS[2],
		GAP_STUDS[3],
		REACH
	),
	BuildStamp = "2026-12-07/parkour01-data-v2",

	Rooms = {
		{
			Id = "start",
			Purpose = "The run-up. Long enough to reach full speed before the first edge, "
				.. "because a jump taken below full speed measures nothing.",
			Cell = { 0, 0, 0 },
			Width = 16,
			Depth = 32,
			Height = 24,
			-- Open to the sky: a parkour map with a ceiling is a corridor, and the
			-- player must see the next pad from the current one.
			Ceiling = false,
			Floor = "floor",
			Wall = "wallDark",
			Openings = {
				--[=[
					The only opening leads south into open air, and `To` is nil:
					the one documented way to say "the map ends here on purpose".
					A nil target is not a connection and needs no counterpart.
				]=]
				{
					Side = "S",
					Width = 8,
					Bottom = 0,
					Height = 12,
					To = nil,
					Purpose = "Out into open air. There is no door here on purpose: the "
						.. "first gap must be visible before it is reached.",
				},
			},
			Props = {
				{
					Name = "StartPad",
					Kind = "Spawn",
					At = { 8, 0, 24 },
					Size = { 8, 1, 8 },
					Purpose = "Where the player starts, facing south down the pad.",
				},
			},
		},
	},

	--[=[
		PADS ARE ROOMS, NOT PROPS.

		A pad has no walls and no ceiling, but it is the map's actual structure --
		the thing the jumps are measured between -- so it belongs in the room
		list. A pad in `Props` is invisible to the connection graph, and the
		builder then cannot answer whether the last pad is reachable at all.
	]=]

	Props = {},
}

--[=[
	PLACING THE PADS.

	Each pad's Z is the previous pad's far edge, minus the gap, minus the pad.
	Written as a loop rather than four literals so the fractions above stay the
	only numbers that decide the layout: change one, and the map moves with it.

	The first pad is where the run-up ends: the first measured gap begins at its
	far edge.
]=]
local startPadZ = 24 - 16 - PAD_SIZE / 2

local function padRoom(id: string, z: number, gap: number?, fraction: number?): MapKit.Room
	return {
		Id = id,
		Purpose = if gap and fraction
			then string.format(
				"Landing pad %.1f studs behind the previous one (%.0f%% of the %.1f-stud reach).",
				gap,
				fraction * 100,
				REACH
			)
			else "The pad the run-up ends on. The first measured gap begins at its far edge.",
		-- Cells are 16 and pads are 10, so the cell grid is not the unit here; a
		-- pad is placed at a computed Z inside a nominal cell.
		Cell = { 0, 0, math.floor(z / CELL) },
		-- The exact Z, because the cell rounds it and a rounded pad turns a
		-- measured 8.6-stud jump into a 22-stud one.
		OffsetStuds = { 0, 0, z - math.floor(z / CELL) * CELL },
		Width = PAD_SIZE,
		Depth = PAD_SIZE,
		Height = PAD_HEIGHT,
		Ceiling = false,
		Floor = "pad",
		Openings = {},
		Links = {},
		IsPad = true,
	}
end

table.insert(PARKOUR01.Rooms, padRoom("pad_0", startPadZ, nil, nil))

local previousZ = startPadZ
local previousId = "pad_0"
for index, gap in GAP_STUDS do
	local farEdge = previousZ - PAD_SIZE / 2
	local nextZ = farEdge - gap - PAD_SIZE / 2
	local id = string.format("pad_%d", index)
	table.insert(PARKOUR01.Rooms, padRoom(id, nextZ, gap, FRACTIONS[index]))
	previousZ = nextZ
	previousId = id
end

--[=[
	CONNECTING THE ROUTE.

	After the pads exist, because the links are the OUTPUT of the layout, not an
	input to it. `Links` says "you get here by jumping" -- there is no wall to
	cut an opening into, so an opening would be a lie. Without these the
	builder reports every pad as unreachable, which is exactly what it did on
	the first run of this map.
]=]
-- start -> pad_0 is a step off the platform, then pad_0 -> pad_1 is the first
-- measured jump. Written as its own link because the jump loop below is about
-- GAPS, and there is no gap before the first pad.
for _, room in PARKOUR01.Rooms do
	if room.Id == "start" then
		room.Links = {
			{ To = "pad_0", Kind = "Drop", Purpose = "Off the run-up platform onto the first pad." },
		}
		break
	end
end

for index = 0, #GAP_STUDS - 1 do
	local fromId = string.format("pad_%d", index)
	local toId = string.format("pad_%d", index + 1)
	for _, room in PARKOUR01.Rooms do
		if room.Id == fromId then
			local links = room.Links or {}
			table.insert(links, {
				To = toId,
				Kind = "Jump",
				Purpose = string.format(
					"A %.1f-stud jump -- %.0f%% of the %.1f-stud reach.",
					GAP_STUDS[index + 1],
					FRACTIONS[index + 1] * 100,
					REACH
				),
			})
			room.Links = links
			break
		end
	end
end

--[=[
	THE EXIT SITS ON THE LAST PAD.

	It is a prop, not a room: a marker on a pad rather than a place. Reaching it
	IS the test.
]=]
table.insert(PARKOUR01.Props, {
	Name = "ExitPad",
	Kind = "Exit",
	At = { PAD_SIZE / 2, PAD_HEIGHT, previousZ },
	Size = { 6, 0.4, 6 },
	Purpose = "The finish, on the pad after the hardest gap. Reaching it IS the test.",
})

--[=[
	CONNECTING THE ROUTE.

	Written after the pads exist because the links are the OUTPUT of the layout,
	not an input to it. The graph runs start -> pad_0 -> pad_1 -> ..., so the
	builder's reachability walk reports the route itself -- and a pad placed out
	of order shows up as an unreachable room instead of as a silent no-op.

	A parkour gap is modelled as an opening with a target but no counterpart on
	the far side, because there IS no wall on either side: pads are open. The
	builder would call that an `opening_mismatch`. So the route is expressed the
	way the format intends for pads -- pads carry no openings, and the builder's
	gap measurement is what proves the route is continuous.
]=]

return PARKOUR01

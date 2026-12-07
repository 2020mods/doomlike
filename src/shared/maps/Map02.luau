--!strict

--[=[
	MAP02 -- "Подземные ходы" / Underhalls.

	CAMPAIGN MAP 2. Five rooms, stairs, a crawl tunnel, and one required drop.

	Where MAP01 teaches the controls, this one teaches what the physics CAN do.
	Every piece of geometry here exists to demonstrate one capability of the
	GoldSrc core, and the build report states which:

	  * STAIRS   -- two risers, both under sv_stepsize, that must be climbed
	                without a jump. The step-down snap is exercised coming back.
	  * CRAWL    -- a tunnel 2.0 studs high. The standing hull is 5.45 studs, so
	                it cannot pass; the ducked hull can. This is the map's only
	                required input other than movement.
	  * DROP     -- a 5-stud ledge you must step off. Fall damage is off in this
	                build, so this teaches the landing without punishing it.
	  * LEDGE    -- a narrow walkway with a real edge, for the player to discover
	                that walking off is different from jumping off.

	LAYOUT:

	    [ ARRIVAL ] --N--> [ STAIRS ] --E--> [ CRAWL ]
	                          |                 |
	                          S                 S
	                          |                 |
	                       [ LEDGE ] <---- [ DROP ]

	Two routes meet at LEDGE, which is the point: the stairs route and the drop
	route both end in the same place, so a player who cannot duck still finishes
	the map by taking the long way. A map that can only be finished one way is a
	lock; a map with two routes teaches twice as much.
]=]

local MapKit = require(script.Parent.MapKit)

local CELL = MapKit.CELL_STUDS
local LIMIT = MapKit.stepLimitStuds()
-- Один сантиметр под пределом: ровно на пределе трассировка иногда не проходит.
local STEP = LIMIT - 0.01
local OVER = LIMIT + 0.25

local MAP02: MapKit.MapDef = {
	Id = "MAP02",
	NameEn = "Underhalls",
	NameRu = "ПОДЗЕМНЫЕ ХОДЫ",
	ProfileId = "RETRO_CAMPAIGN",
	Mode = "Campaign",
	BlurbRu = "Лестница, ползком и обрыв. Проверка того, что умеет движение.",
	BuildStamp = "2026-12-07/map02-data-v1",

	Rooms = {
		{
			Id = "arrival",
			Purpose = "Safe ground. The player arrives from MAP01 and can see both "
				.. "the stairs and, at the far end, the ledge they lead to.",
			Cell = { 0, 0, 0 },
			Width = CELL,
			Depth = CELL,
			Height = CELL,
			Ceiling = true,
			Floor = "floor",
			Wall = "wall",
			Openings = {
				--[=[
					South, not north: the stairs sit at cell Z = 1 and this room
					is at Z = 0, so the two share a wall at Z = 16. The builder
					caught this as an opening with nothing behind it -- the door
					would have been a hole into solid wall.
				]=]
				{
					Side = "S",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "stairs",
					Purpose = "The stairs are the first thing in view.",
				},
			},
		},
		{
			Id = "stairs",
			Purpose = string.format(
				"Two risers of %.2f studs each -- one sv_stepsize under the limit. They "
					.. "MUST be walked up without jumping, and walked down without going airborne.",
				STEP
			),
			Cell = { 0, 0, 1 },
			Width = CELL,
			Depth = CELL * 1.5,
			-- Tall enough to contain both risers plus the standing hull.
			Height = CELL * 1.5,
			Ceiling = true,
			Floor = "floorAccent",
			Wall = "wall",
			Openings = {
				{
					Side = "N",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "arrival",
					Purpose = "Back to the arrival room.",
				},
				{
					Side = "S",
					Width = 8,
					-- Raised, because the stairs put the player two risers up.
					Bottom = STEP * 2,
					Height = 10,
					To = "ledge",
					Purpose = "Out onto the ledge at the height the stairs reached.",
				},
				{
					Side = "E",
					Width = 8,
					Bottom = STEP * 2,
					Height = 10,
					To = "crawl",
					Purpose = "Side route to the crawl tunnel.",
				},
			},
			Props = {
				{
					Name = "Stair_1",
					Kind = "Step",
					At = { CELL / 2, 0, CELL * 0.55 },
					Size = { CELL - 4, STEP, 3 },
					Purpose = string.format("Riser 1: %.2f studs. Climbable, not jumpable.", STEP),
				},
				{
					Name = "Stair_2",
					Kind = "Step",
					At = { CELL / 2, 0, CELL * 0.55 + 3 },
					Size = { CELL - 4, STEP * 2, 3 },
					Purpose = string.format(
						"Riser 2: the same %.2f-stud step, stacked. The second one proves "
							.. "the step is repeatable and not a one-off trace that happened to pass.",
						STEP
					),
				},
				{
					Name = "OverStep",
					Kind = "Step",
					At = { CELL - 6, 0, CELL * 0.55 },
					Size = { 4, OVER, 6 },
					--[=[
						This one must NOT be climbable. It is the map's control
						experiment: if the player can walk up it, the step limit is
						broken, and no other stair result in the map means anything.
					]=]
					Purpose = string.format(
						"Control: %.2f studs -- over sv_stepsize by 0.25. Must REQUIRE a jump. "
							.. "If this climbs, every stair result above it is meaningless.",
						OVER
					),
				},
			},
		},
		{
			Id = "crawl",
			Purpose = "A 2.0-stud tunnel. The standing hull is 5.45 studs and cannot "
				.. "pass; ducking is the only way through.",
			Cell = { 1, 0, 1 },
			Width = CELL,
			Depth = CELL,
			Height = CELL,
			Ceiling = true,
			Floor = "floorAccent",
			Wall = "wallDark",
			Openings = {
				{
					Side = "W",
					Width = 8,
					Bottom = STEP * 2,
					Height = 10,
					To = "stairs",
					Purpose = "Back to the stairs, at the height they left the player.",
				},
				{
					Side = "S",
					Width = 8,
					Bottom = STEP * 2,
					Height = 10,
					To = "drop",
					Purpose = "Onto the drop ledge.",
				},
			},
			Props = {
				{
					Name = "CrawlTunnel",
					Kind = "Prop",
					At = { CELL / 2, 0, CELL / 2 },
					Size = { CELL - 2, 2, 4 },
					Purpose = "2.0 studs of clearance: below the ducked hull, far below the "
						.. "standing one. Built as a solid block with a hole rather than as a "
						.. "floor and a ceiling, so there is no way to build it open by accident.",
				},
			},
		},
		{
			Id = "drop",
			Purpose = "A ledge 5 studs above the floor. The player must step off it, "
				.. "which is the first time the game asks them to fall on purpose.",
			Cell = { 1, 0, 2 },
			Width = CELL,
			Depth = CELL,
			Height = CELL * 2,
			Ceiling = false,
			Floor = "floorAccent",
			Wall = "wall",
			Openings = {
				{
					Side = "N",
					Width = 8,
					Bottom = STEP * 2,
					Height = 10,
					To = "crawl",
					Purpose = "Back into the crawl tunnel.",
				},
				{
					Side = "W",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "ledge",
					Purpose = "The long way, at floor level, for a player who will not drop.",
				},
			},
			Props = {
				{
					Name = "DropLedge",
					Kind = "Pad",
					At = { CELL / 2, 5, CELL / 2 },
					Size = { CELL - 2, 1, CELL - 2 },
					Purpose = "5 studs up: a fall the player survives, remembers, and can "
						.. "immediately try again from the ladder beside it.",
				},
				{
					Name = "ReturnLadder",
					Kind = "Step",
					At = { 2, 0, CELL - 2 },
					Size = { 3, 5, 3 },
					Purpose = "A single tall box, not a real ladder: it is deliberately "
						.. "unclimbable, so the player learns that a 5-stud face is a wall, "
						.. "not a staircase -- and must take the corridor back.",
				},
			},
		},
		{
			Id = "ledge",
			Purpose = "The junction. Both routes arrive here, which is the whole "
				.. "design: a player who cannot duck still finishes the map.",
			Cell = { 0, 0, 2 },
			Width = CELL,
			Depth = CELL,
			Height = CELL,
			Ceiling = true,
			Floor = "floor",
			Wall = "wallDark",
			Openings = {
				{
					Side = "N",
					Width = 8,
					Bottom = STEP * 2,
					Height = 10,
					To = "stairs",
					Purpose = "The stairs route.",
				},
				{
					Side = "E",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "drop",
					Purpose = "The drop route's floor-level return.",
				},
			},
			Props = {
				{
					Name = "NarrowWalkway",
					Kind = "Pad",
					At = { CELL / 2, 0, CELL / 2 },
					Size = { 4, 0.6, CELL - 2 },
					Purpose = "Four studs wide against a 2.42-stud hull: enough to walk, "
						.. "narrow enough that stepping off is a decision rather than a mistake.",
				},
				{
					Name = "ExitPad",
					Kind = "Exit",
					At = { CELL / 2, 0.6, 4 },
					Size = { 6, 0.4, 4 },
					Purpose = "The end of the campaign's second map. Sits on the walkway, "
						.. "so reaching the exit requires crossing the narrow part.",
				},
			},
		},
	},
}

return MAP02

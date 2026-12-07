--!strict

--[=[
	MAP01 -- "Парадный вход" / Entryway.

	CAMPAIGN MAP 1. Three rooms, one corridor, one jump.

	The job of the first map in a campaign is not to be interesting. It is to
	teach the player exactly three things and then get out of the way:

	  1. W moves where the camera looks.
	  2. Space makes you jump, and the jump has a real reach you must respect.
	  3. There is an exit, and it is visible from the second you arrive.

	Everything else in a Quake-era opening map -- doors that open on touch,
	keys, monsters -- can wait for map 2. What cannot wait is the player
	learning the CONTROLS, because every bug report in this project so far has
	been a controls report wearing a physics costume.

	LAYOUT (north is -Z, the spawn faces north):

	    [ SPAWN ]  -->  [ LINK ]  -->  [ JUMP ]  -->  [ EXIT ]
	     8x8             8x6           8x8           8x8

	The SPAWN room is deliberately generous: a player who spawns in a tight
	space cannot tell whether the movement is wrong or the room is. The LINK
	corridor is one cell wide -- an actual corridor, so the player experiences
	wall sliding before they need it. The JUMP room has a 6-stud gap, which is
	under half the profile's flat reach: clearable at a walk, obvious if the
	jump key does nothing. The EXIT room is the reward, and it is lit.

	WHY NO PROPS YET.

	A prop that does not test anything is decoration, and decoration is what
	the second map is for. This map carries exactly one authored prop -- the
	exit pad -- so that the build report has one line about purpose to show.
]=]

local MapKit = require(script.Parent.MapKit)

local CELL = MapKit.CELL_STUDS

local MAP01: MapKit.MapDef = {
	Id = "MAP01",
	NameEn = "Entryway",
	NameRu = "ПАРАДНЫЙ ВХОД",
	ProfileId = "RETRO_CAMPAIGN",
	Mode = "Campaign",
	BlurbRu = "Три комнаты и один прыжок. Здесь учатся ходить.",
	BuildStamp = "2026-12-07/map01-data-v1",

	Rooms = {
		{
			Id = "spawn",
			Purpose = "The player's first ten seconds: an empty room big enough to feel "
				.. "the acceleration without hitting anything.",
			Cell = { 0, 0, 0 },
			Width = CELL,
			Depth = CELL,
			Height = CELL,
			Ceiling = true,
			Floor = "floor",
			Wall = "wall",
			Openings = {
				{
					Side = "S",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "link",
					Purpose = "The only way out, straight ahead of the spawn so the player "
						.. "cannot get lost in the first room.",
				},
			},
		},
		{
			Id = "link",
			Purpose = "A corridor one cell wide. Wall sliding and the camera's field of "
				.. "view are both judged here, before anything can kill the player.",
			Cell = { 0, 0, 1 },
			Width = CELL,
			Depth = CELL * 1.5,
			Height = 10,
			Ceiling = true,
			Floor = "floorAccent",
			Wall = "wallDark",
			Openings = {
				{
					Side = "N",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "spawn",
					Purpose = "Back to the spawn.",
				},
				{
					Side = "S",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "jump",
					Purpose = "Into the jump room.",
				},
			},
		},
		{
			Id = "jump",
			Purpose = "One gap at 6 studs -- well under the profile's flat reach -- so a "
				.. "jump that does not work is unmistakable.",
			Cell = { 0, 0, 2.5 },
			Width = CELL,
			Depth = CELL * 1.5,
			Height = CELL,
			Ceiling = true,
			Floor = "floorAccent",
			Wall = "wall",
			Openings = {
				{
					Side = "N",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "link",
					Purpose = "Back down the corridor.",
				},
				{
					Side = "S",
					Width = 8,
					Bottom = 0,
					Height = 10,
					To = "exit",
					Purpose = "The exit is visible from the moment the player lands.",
				},
			},
			Props = {
				{
					Name = "GapPit",
					Kind = "Hazard",
					-- Centred in the room, 6 studs across, so the drop is the point.
					At = { CELL / 2, -2, CELL * 0.75 },
					Size = { CELL - 2, 4, 6 },
					Purpose = "A 6-stud pit. Falls here are survivable on purpose: the "
						.. "first jump in the game must not be able to kill.",
				},
			},
		},
		{
			Id = "exit",
			Purpose = "The goal. Lit, empty, and visible from the jump room.",
			Cell = { 0, 0, 4 },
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
					Bottom = 0,
					Height = 10,
					To = "jump",
					Purpose = "Back into the jump room.",
				},
			},
			Props = {
				{
					Name = "ExitPad",
					Kind = "Exit",
					At = { CELL / 2, 0, CELL / 2 },
					Size = { 6, 0.4, 6 },
					Purpose = "Stands where the next map will begin. Its colour is the only "
						.. "saturated green in the map, so it reads from the doorway.",
				},
			},
		},
	},
}

return MAP01

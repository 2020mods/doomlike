--!strict

--[=[
	Movement configuration: the handful of engine-independent numbers the
	controller and the movement core need, and nothing else.

	The actual physics parameters are NOT here. They live in MovementProfiles as
	Counter-Strike 1.6 cvars (`sv_accelerate`, `sv_friction`, `sv_stopspeed`,
	`sv_airaccelerate`, `sv_gravity`, `sv_maxspeed`, `sv_stepsize`, ...), because
	the movement model is a port of GoldSrc's and a cvar table is the only honest
	way to describe it. This module holds what is left after that:

	  * the fixed-step budget, which belongs to Roblox's frame loop rather than
	    to the engine;
	  * the gravity the project enforces on the client, mirrored from ScaleConfig;
	  * one body switch, `SinglePartBody`, which decides whether the character is
	    replaced by a single GoldSrc-sized box.

	Nothing here is a physics constant that a profile should own. If a number
	describes how the player MOVES, it belongs to the profile.

	Conversion, used throughout
	---------------------------
	1 map unit = 13.2 studs (the project's chosen scale: the midpoint between
	GoldSrc's 16 units = 1 Roblox character height and KZ's 12). A CS 1.6 knife
	run of 250 u/s is therefore 18.94 studs/s, gravity 800 u/s^2 is 60.6
	studs/s^2, and the 18-unit step is 1.364 studs.
]=]

-- Mirrored as plain numbers, not `require`d: this module has to be loadable by
-- the offline test harness, where `script.Parent` does not exist. The
-- MovementProfiles suite asserts these still agree with ScaleConfig, so the two
-- cannot drift apart in silence.
local MU = 13.2
local GRAVITY_STUDS = 800 / MU

local MovementConfig = {}

MovementConfig.MapUnitsPerStud = MU
MovementConfig.StudsPerMapUnit = 1 / MU

--[=[
	Fixed timestep budget.

	The controller accumulates real frame time and runs whole steps of
	1/SimulationRate seconds (100 Hz for every GoldSrc profile). `MaxStepsPerFrame`
	bounds the catch-up after a hitch and `MaxAccumulatedSeconds` bounds what can
	be carried over, so a stall cannot turn into a burst of simulated distance.
]=]
MovementConfig.MaxStepsPerFrame = 8
MovementConfig.MaxAccumulatedSeconds = 0.25
MovementConfig.MaxDeltaTime = 0.25

--[=[
	The project owns gravity.

	The controller writes vertical velocity itself every fixed step and defends
	this value each frame, because a Workspace.Gravity left at Roblox's 196.2
	would scale a 268 u/s GoldSrc jump into a third of its designed arc. Mirrored
	from ScaleConfig so a profile change cannot desynchronise them.
]=]
MovementConfig.Gravity = GRAVITY_STUDS

--[=[
	One-part body.

	When true the character's visual rig is replaced by a single box the size of
	the GoldSrc collision hull (32 x 72 x 32 units standing, 32 x 36 x 32 ducked)
	and Roblox resolves no collision for the player at all: collision comes from
	the movement core against the box world. This is what makes offline results
	and Studio results identical.

	The gold-source collision geometry itself lives in the movement modules;
	this flag only decides whether the visual body follows it.
]=]
MovementConfig.SinglePartBody = true

--[=[
	The GoldSrc standing hull, in studs, for the body builder.

	32 units wide, 72 tall. These are the engine's hull numbers (dlls/util.h),
	not a design choice, and they must match GoldSrcPlayerMove's STAND_HULL.
]=]
MovementConfig.StandingHullStuds = {
	width = 32 / MU,
	height = 72 / MU,
}
MovementConfig.DuckingHullStuds = {
	width = 32 / MU,
	height = 36 / MU,
}

return table.freeze(MovementConfig)

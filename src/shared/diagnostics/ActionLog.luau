--!strict

--[=[
	Action log: WHAT the player did, not just WHERE they ended up.

	The dump already answers "where is the body". It could not answer "how did
	it get there": every play-test report arrived as a single snapshot after
	the fact, and reconstructing the last two seconds from it was guesswork.
	Five rounds of that is what this module exists to stop.

	What is recorded, and why each one:

	  * KEY changes -- W/A/S/D, Space, Ctrl. Only the EDGE is stored, not the
	    held state, because "W down for 400 steps" is one fact and four hundred
	    copies of it bury every other fact.
	  * JUMPs -- the tick, the speed at take-off, and whether it was a bhop.
	    The single most useful number when a player says "my jump is wrong".
	  * LANDINGS -- with the fall distance, which is what proves or disproves
	    fall damage and the air-time feel.
	  * LOOK -- mouse movement, accumulated per sample rather than per step, so
	    a flick of the mouse reads as one line instead of being averaged to
	    nothing across the frame's steps.
	  * MOVEMENT -- a position sample every N ticks, so the trace of the walk
	    exists without needing a screenshot.

	The log is a RING: fixed size, oldest entries dropped. A play-test runs for
	hours and an unbounded log would be a memory leak, so the size is the point
	-- the last few seconds before the report matter, not the first.

	Time is in SIMULATION TICKS, not wall clock. A tick is 1/100 s in every
	profile, so the numbers line up with the engine and can be compared between
	runs on different hardware.
]=]

local ActionLog = {}
--[=[
	WITHOUT THIS LINE every method call fails at runtime.

	`setmetatable({}, ActionLog)` makes ActionLog the metatable, but Lua only
	looks up missing keys through `__index`. Without it `log:AdvanceTick()` is
	"attempt to call missing method" -- and the compiler says nothing, because
	the type annotation said the method exists.

	Every other module here does the same thing on one line near the top
	(WorldCollisionAdapter line 38, CollisionWorld inside `new`). This one
	forgot it, and the first action ever recorded would have crashed the
	controller on the spawn frame.
]=]
ActionLog.__index = ActionLog

-- How many entries are kept. 512 ticks is about five seconds of simulation at
-- 100 Hz, which covers "what did I just do" without holding a whole session.
ActionLog.CAPACITY = 512

export type Entry = {
	-- Simulation tick, 100 per second.
	tick: number,
	-- "key", "jump", "land", "look", "pos", "spawn", "teleport"
	kind: string,
	-- Position at the moment of the entry, in studs. Always present.
	pos: { number },
	-- Human-readable one-liner for the dump.
	text: string,
	-- Optional numbers the dump prints as key=value pairs.
	data: { [string]: number }?,
}

export type ActionLog = typeof(setmetatable(
	{} :: {
		_entries: { Entry },
		_write: number,
		_count: number,
		_tick: number,
		_dropped: number,
		_lastLookX: number,
		_lastLookY: number,
		_lastSampleTick: number,
		-- Edge detection for keys: previous held state.
		_prevForward: number,
		_prevStrafe: number,
		_prevJump: boolean,
		_prevDuck: boolean,
		-- Jump bookkeeping.
		_inAir: boolean,
		_airStartTick: number,
		_airStartY: number,
		_lastLandY: number,
	},
	ActionLog
))

function ActionLog.new(): ActionLog
	local self = setmetatable({}, ActionLog)
	self._entries = {}
	self._write = 0
	self._count = 0
	self._tick = 0
	self._dropped = 0
	self._lastLookX = 0
	self._lastLookY = 0
	self._lastSampleTick = 0
	self._prevForward = 0
	self._prevStrafe = 0
	self._prevJump = false
	self._prevDuck = false
	self._inAir = false
	self._airStartTick = 0
	self._airStartY = 0
	self._lastLandY = 0
	return self :: any
end

--- Advance the simulation clock. Called once per engine step.
function ActionLog.AdvanceTick(self: ActionLog): ()
	self._tick += 1
end

function ActionLog.Tick(self: ActionLog): number
	return self._tick
end

local function push(self: ActionLog, kind: string, pos: { number }, text: string, data: { [string]: number }?): ()
	self._write = (self._write % ActionLog.CAPACITY) + 1
	local index = self._write
	if self._count < ActionLog.CAPACITY then
		self._count += 1
	else
		self._dropped += 1
	end
	self._entries[index] = {
		tick = self._tick,
		kind = kind,
		pos = { pos[1], pos[2], pos[3] },
		text = text,
		data = data,
	}
end

--- Record a change in the held keys. Only EDGES produce an entry.
function ActionLog.NoteInput(
	self: ActionLog,
	forward: number,
	strafe: number,
	jump: boolean,
	duck: boolean,
	pos: { number }
): ()
	local parts: { string } = {}
	if forward ~= self._prevForward then
		parts[#parts + 1] = if forward > 0 then "W down" elseif forward < 0 then "S down" else "W/S up"
	end
	if strafe ~= self._prevStrafe then
		parts[#parts + 1] = if strafe > 0 then "D down" elseif strafe < 0 then "A down" else "A/D up"
	end
	if jump ~= self._prevJump then
		parts[#parts + 1] = if jump then "SPACE down" else "SPACE up"
	end
	if duck ~= self._prevDuck then
		parts[#parts + 1] = if duck then "CTRL down" else "CTRL up"
	end

	self._prevForward = forward
	self._prevStrafe = strafe
	self._prevJump = jump
	self._prevDuck = duck

	if #parts > 0 then
		push(self, "key", pos, table.concat(parts, " + "), {
			forward = forward,
			strafe = strafe,
			jump = if jump then 1 else 0,
			duck = if duck then 1 else 0,
		})
	end
end

--[=[
	Record accumulated mouse movement.

	Called once per FRAME with the delta that frame produced, not per step: the
	controller splits a frame's delta evenly across its steps, so sampling per
	step would record 1/7th of a flick seven times. One entry per frame keeps
	"the player snapped the view 40 degrees right at tick 310" legible.

	Yaw change is derived here rather than taken from the camera so the log
	survives the look sink being absent in a test.
]=]
function ActionLog.NoteLook(self: ActionLog, dx: number, dy: number, pos: { number }, degreesPerPixel: number): ()
	if dx == 0 and dy == 0 then
		return
	end
	local yawDeg = -dx * degreesPerPixel
	local pitchDeg = -dy * degreesPerPixel
	self._lastLookX = dx
	self._lastLookY = dy
	push(
		self,
		"look",
		pos,
		string.format("mouse %+.0f,%+.0f px", dx, dy),
		{ dYawDeg = yawDeg, dPitchDeg = pitchDeg }
	)
end

--- Record a jump take-off, with the speed that the engine gave it.
function ActionLog.NoteJump(self: ActionLog, pos: { number }, speedUp: number, groundSpeed: number, bunnyHop: boolean): ()
	self._inAir = true
	self._airStartTick = self._tick
	-- pos is {x, y, z} with y = height, so the take-off height is pos[2].
	-- It was pos[3] here, i.e. the Z coordinate, which made every recorded
	-- fall read 0.00 studs -- a plausible-looking number that was measuring
	-- the wrong axis. The ActionLog suite catches it.
	self._airStartY = pos[2]
	push(
		self,
		"jump",
		pos,
		string.format("JUMP  up %.2f u/s  run %.2f u/s%s", speedUp, groundSpeed, if bunnyHop then "  (bhop)" else ""),
		{ jumpSpeed = speedUp, groundSpeed = groundSpeed, bhop = if bunnyHop then 1 else 0 }
	)
end

--- Record a landing, with how far the body fell.
function ActionLog.NoteLand(self: ActionLog, pos: { number }, speed: number): ()
	local airTicks = self._tick - self._airStartTick
	--[=[
		The fall distance is derived from the take-off height, not passed in.

		The first version took `fallStuds` as an argument and the caller passed
		0, so every landing printed "fell 0.00 studs" -- a real-looking number
		that was simply never measured. Deriving it here means it cannot be
		wrong at the call site.
	]=]
	local drop = math.max(0, self._airStartY - pos[2])
	push(
		self,
		"land",
		pos,
		string.format("LAND  fell %.2f studs  %d ticks in air  %.1f studs/s", drop, airTicks, speed),
		{ fall = drop, airTicks = airTicks, speed = speed }
	)
	self._inAir = false
	self._lastLandY = pos[2]
end

--- Record a position sample. Called every N ticks, not every tick.
function ActionLog.NotePosition(self: ActionLog, pos: { number }, speed: number, onGround: boolean, intervalTicks: number): ()
	if self._tick - self._lastSampleTick < intervalTicks then
		return
	end
	self._lastSampleTick = self._tick
	push(
		self,
		"pos",
		pos,
		string.format("at (%.1f, %.1f, %.1f)  %.1f studs/s  %s", pos[1], pos[2], pos[3], speed, if onGround then "ground" else "air"),
		{ speed = speed, onGround = if onGround then 1 else 0 }
	)
end

--- Record an event that is not any of the above (spawn, terrain refresh...).
function ActionLog.Note(self: ActionLog, kind: string, pos: { number }, text: string): ()
	push(self, kind, pos, text, nil)
end

--[=[
	The entries in chronological order, oldest first.

	The buffer is a ring, so the oldest live entry is at `_write % capacity + 1`
	once it has wrapped. Walking it forwards from there reproduces the order the
	player actually did things -- which is the only order that makes sense when
	reading a log.
]=]
function ActionLog.Entries(self: ActionLog): { Entry }
	local out: { Entry } = {}
	for i = 1, self._count do
		local index = if self._count < ActionLog.CAPACITY
			then i
			else (self._write % ActionLog.CAPACITY) + i
		local wrapped = ((index - 1) % ActionLog.CAPACITY) + 1
		local entry = self._entries[wrapped]
		if entry then
			out[#out + 1] = entry
		end
	end
	return out
end

--- How many entries fell off the back of the ring.
function ActionLog.Dropped(self: ActionLog): number
	return self._dropped
end

return ActionLog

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

	PRINTING: NEVER PER ACTION. Roblox's own optimisation guide says printing
	is slow, that `print()` costs memory, and that it should be reserved for
	Studio -- lower-end devices choke on a stream of it. A log that printed
	every key and every jump would be the very lag it exists to diagnose.

	So the log is written to silently, and a SUMMARY is emitted once per
	window (10 s by default). The summary is one `print` of at most a few
	lines: what the player did, counted. Nothing is lost, because the detail
	stays in the ring and the full dump can still show it entry by entry.

	Errors are the one exception: they print immediately. Sampling rules from
	production logging are unanimous that a dropped error is worse than a
	thousand lines of noise.
]=]

--[=[
	A sample covers ten ticks at 100 Hz. Even at the engine's 2000 u/s speed cap
	that is about fifteen studs, so anything past sixty between two samples is a
	teleport (respawn, failed fall, map load) and not distance walked.
]=]
local TELEPORT_STUDS = 60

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
		-- False until a JUMP records a take-off. A walk-off ledge lands with no
		-- take-off at all, and billing that from tick 0 reported the whole
		-- session as air time.
		_hasTakeoff: boolean,
		_airStartY: number,
		_lastLandY: number,
		-- Where the player last LEFT the ground, for a walk-off that has no jump.
		_lastLandTick: number,
		-- Per-window counters. Reset every summary, so the numbers describe
		-- the last window rather than the whole session.
		_winStartTick: number,
		_winKeys: number,
		_winJumps: number,
		_winJumpsBhop: number,
		_winLands: number,
		_winMaxSpeed: number,
		_winAirTicks: number,
		_winFallMax: number,
		_winLookPx: number,
		_winStillTicks: number,
		-- Distance travelled, summed per window from the position samples.
		-- Taken from the ring instead, the FIRST window after a run still
		-- contained that run's samples and every idle window that followed
		-- kept reporting motion that ended half a minute ago.
		_winMoved: number,
		-- Samples where the body jumped further than any leg could carry it.
		-- Reported instead of silently inflating "moved".
		_winTeleports: number,
		_winLastX: number,
		_winLastZ: number,
		_winHasLast: boolean,
		_winWentAirborne: boolean,
		_summaryEveryTicks: number,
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
	self._hasTakeoff = false
	self._airStartY = 0
	self._lastLandY = 0
	self._lastLandTick = 0
	self._winStartTick = 0
	self._winKeys = 0
	self._winJumps = 0
	self._winJumpsBhop = 0
	self._winLands = 0
	self._winMaxSpeed = 0
	self._winAirTicks = 0
	self._winFallMax = 0
	self._winLookPx = 0
	self._winStillTicks = 0
	self._winWentAirborne = false
	self._winMoved = 0
	self._winLastX = 0
	self._winLastZ = 0
	self._winHasLast = false
	self._winTeleports = 0
	-- 10 s at 100 Hz. Ten is long enough that the line rate is trivial and
	-- short enough that a `print` still lines up with what is on screen.
	self._summaryEveryTicks = 1000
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
		self._winKeys += 1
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
	self._winLookPx += math.sqrt(dx * dx + dy * dy)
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
	self._winJumps += 1
	if bunnyHop then
		self._winJumpsBhop += 1
	end
	self._airStartTick = self._tick
	self._hasTakeoff = true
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
		--[=[
		Only a JUMP starts a measured flight. Landing without one means the
		player walked off a ledge: the take-off tick and height are both
		unknown, so billing the air time from tick 0 is how a 10-second window
		reported "84.3s air", then 465.2s, then 855.1s -- growing every window
		because the start never moved.

		For a walk-off, the air time is measured from the previous landing
		(which IS where the player left the ground), and the drop is reported as
		unmeasured rather than as "fell 0.00" or a number read off the wrong
		axis.
	]=]
	local fell = self._hasTakeoff
	local airTicks = if fell
		then self._tick - self._airStartTick
		else self._tick - self._lastLandTick
	--[=[
		The fall distance is derived from the take-off height, not passed in.

		The first version took `fallStuds` as an argument and the caller passed
		0, so every landing printed "fell 0.00 studs" -- a real-looking number
		that was simply never measured. Deriving it here means it cannot be
		wrong at the call site.
	]=]
	local drop = if fell then math.max(0, self._airStartY - pos[2]) else nil
	self._winLands += 1
	if drop and drop > self._winFallMax then
		self._winFallMax = drop
	end
	push(
		self,
		"land",
		pos,
		if fell
			then string.format("LAND  fell %.2f studs  %d ticks in air  %.1f studs/s", drop or 0, airTicks, speed)
			else string.format("LAND  walked off  %d ticks since the last landing  %.1f studs/s", airTicks, speed),
		if fell
			then { fall = drop, airTicks = airTicks, speed = speed }
			else { airTicks = airTicks, walkedOff = 1, speed = speed }
	)
	self._inAir = false
	self._hasTakeoff = false
	self._lastLandY = pos[2]
	self._lastLandTick = self._tick
end

--- Record a position sample. Called every N ticks, not every tick.
function ActionLog.NotePosition(self: ActionLog, pos: { number }, speed: number, onGround: boolean, intervalTicks: number): ()
	--[=[
		Air time is accumulated PER STEP, before the sampling gate below.

		It used to be added at the landing, as `tick - _airStartTick`. When the
		player never jumped -- walking off a ledge, dying, respawning -- that
		start was still 0, so every landing billed the entire session: the field
		summary said "84.3s air" in a 10-second window, then 465.2s, then 855.1s,
		growing every window.

		Counted per step, the number is bounded by the window by construction:
		a 10-second window physically cannot report more than 10 seconds of air.
	]=]
	if not onGround then
		self._winAirTicks += 1
	end
	if self._tick - self._lastSampleTick < intervalTicks then
		return
	end
	self._lastSampleTick = self._tick
	if speed > self._winMaxSpeed then
		self._winMaxSpeed = speed
	end
	local step = 0
	if self._winHasLast then
		local dx = pos[1] - self._winLastX
		local dz = pos[3] - self._winLastZ
		step = math.sqrt(dx * dx + dz * dz)
		--[=[
			A jump between two samples that no leg could have covered is a
			TELEPORT -- a respawn, a failed fall, a map load. Counting it as
			distance is how a window reported "moved 140 studs" beside
			"max 1.5 studs/s": forty studs of walking plus a hundred of respawn.
		]=]
		if step <= TELEPORT_STUDS then
			self._winMoved += step
		else
			self._winTeleports += 1
			step = 0
		end
	end
	self._winLastX = pos[1]
	self._winLastZ = pos[3]
	self._winHasLast = true
	-- "still" is measured by not moving, not by the speed number: speed is
	-- sampled once per interval and a slow drift read as motionless, which
	-- printed "still 100%" next to "moved 47 studs".
	if step < 0.05 then
		self._winStillTicks += intervalTicks
	end
	if not onGround then
		self._winWentAirborne = true
	end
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

--[=[
	The 10-second summary, or nil when the window has not elapsed.

	Called once per frame from the controller. It does no work at all until the
	tick count crosses the window, which is why the per-frame cost is a
	subtraction and a comparison.

	The summary has to answer the question a play-test report actually asks --
	"what was happening before it broke" -- in a couple of lines, so it carries
	only facts that CHANGE an interpretation:

	  * how far and how fast the player moved (distance from the position ring)
	  * how much of the window was spent standing still
	  * jumps, and how many were bhops
	  * landings, the hardest fall, the longest time in the air
	  * how far the mouse travelled
	  * nothing at all, if the player did nothing -- silent windows print
	    nothing, which is the whole point of windowing

	Ticks, not seconds, are compared here; the seconds are only for the label.
]=]
function ActionLog.TakeSummary(self: ActionLog): string?
	if self._tick - self._winStartTick < self._summaryEveryTicks then
		return nil
	end

	local windowTicks = self._tick - self._winStartTick
	self._winStartTick = self._tick

	--[=[
		Distance comes from the per-window accumulator, not from the ring.

		The first version scanned the ring for the first and last "pos" entry
		and measured the span. That reported motion from BEFORE the window:
		after a 20-second run, every idle window for the next five seconds kept
		printing "moved 378 studs" because the ring still held the run. An idle
		player must produce no line, and this is what makes that true.
	]=]
	local moved = self._winMoved

	local parts: { string } = {}
	local seconds = windowTicks / 100

	--[=[
		An IDLE window prints NOTHING.

		This is the difference between a log that is useful and one that is
		muted: a player standing in a menu for a minute must not produce six
		lines. The report only gets a line when something happened.
	]=]
	local didSomething = self._winKeys > 0
		or self._winJumps > 0
		or self._winLands > 0
		or moved >= 1.0
		or self._winLookPx >= 40
		or self._winTeleports > 0

	if not didSomething then
		self._winKeys = 0
		self._winJumps = 0
		self._winJumpsBhop = 0
		self._winLands = 0
		self._winMaxSpeed = 0
		self._winAirTicks = 0
		self._winFallMax = 0
		self._winLookPx = 0
		self._winStillTicks = 0
		self._winWentAirborne = false
		self._winMoved = 0
		self._winTeleports = 0
		self._winHasLast = false
		return nil
	end

	parts[#parts + 1] = string.format("%.0fs", seconds)

	if moved >= 0.05 then
		parts[#parts + 1] = string.format("moved %.0f studs", moved)
	end
	if self._winTeleports > 0 then
		parts[#parts + 1] = string.format("%d respawn%s", self._winTeleports,
			if self._winTeleports > 1 then "s" else "")
	end
	if self._winMaxSpeed >= 0.5 then
		parts[#parts + 1] = string.format("max %.1f studs/s", self._winMaxSpeed)
	end
	if self._winJumps > 0 then
		local jumps = string.format("%d jump", self._winJumps)
		if self._winJumps > 1 then
			jumps = string.format("%d jumps", self._winJumps)
		end
		if self._winJumpsBhop > 0 then
			jumps = jumps .. string.format(" (%d bhop)", self._winJumpsBhop)
		end
		parts[#parts + 1] = jumps
	end
	if self._winLands > 0 then
		local lands = string.format("%d land", self._winLands)
		if self._winLands > 1 then
			lands = string.format("%d lands", self._winLands)
		end
		parts[#parts + 1] = lands
	end
	if self._winFallMax >= 0.5 then
		parts[#parts + 1] = string.format("fell up to %.1f", self._winFallMax)
	end
	if self._winAirTicks > 0 then
		parts[#parts + 1] = string.format("%.1fs air", self._winAirTicks / 100)
	end
	if self._winLookPx >= 40 then
		parts[#parts + 1] = string.format("mouse %.0f px", self._winLookPx)
	end
	if self._winStillTicks > 0 and self._winStillTicks >= windowTicks * 0.5 then
		parts[#parts + 1] = string.format("still %.0f%%", self._winStillTicks / windowTicks * 100)
	end

	self._winKeys = 0
	self._winJumps = 0
	self._winJumpsBhop = 0
	self._winLands = 0
	self._winMaxSpeed = 0
	self._winAirTicks = 0
	self._winFallMax = 0
	self._winLookPx = 0
	self._winStillTicks = 0
	self._winWentAirborne = false
	self._winMoved = 0
	self._winTeleports = 0
	self._winHasLast = false

	return table.concat(parts, "  |  ")
end

--- The window length in seconds, for documentation and the dump header.
function ActionLog.SummarySeconds(self: ActionLog): number
	return self._summaryEveryTicks / 100
end

return ActionLog

--!strict

--[=[

	CHECKPOINTS, AS A STATE MACHINE.

	The KZ/bhop server model, reduced to what one player needs: a run is a
	sequence of stages, a stage is finished when the player reaches its exit,
	and falling sends them back to the last stage they reached.

	WHY THIS FILE HAS NO ROBLOX IN IT

	The three interesting questions here are arithmetic, not engine calls:

	  * WHICH stage is the player in -- not the one they were in, since a map
	    can be a spiral and the same XY can happen twice;
	  * DID they fall -- and falling means "below the floor of the stage they
	    reached", not "below some fixed Y", because a map is allowed to go
	    downwards;
	  * WHAT is the time -- and a checkpoint has to cost the player the time
	    between it and the moment they fell, or the checkpoint is a way to
	    farm a good total by dying on purpose at the easy part.

	The last one is the reason this is a module and not ten lines in the
	service: the accounting is the whole feature, and it is the part that a
	play test cannot check -- a wrong number looks like a right one.

	HOW THE CLOCK BEHAVES ACROSS A RESPAWN

	A checkpoint stores the run's total at the moment it was taken. On a
	respawn the clock is set back to that total and keeps running. So dying
	removes exactly the time spent between the checkpoint and the fall, and
	keeps everything before it. The alternative -- restarting the stage timer
	-- would make a stage's time depend on how many times it was attempted,
	which is not what a speedrun timer means.

	NO CHECKPOINTS ON A MAP MEANS NO RESPAWNS.

	A map with no `CheckpointNN` parts is a single stage: there is nowhere to
	put the player back, so a fall costs nothing the server can act on. That
	is reported as `Respawns = false` rather than silently doing nothing.
]=]

local Checkpoints = {}

export type Point = {
	Id: string,
	Number: number,
	Position: Vector3,
	Size: Vector3,
	-- The lowest point the player may stand on before Countdown says they
	-- fell. Lives on the checkpoint so a map can have a pit at one end and a
	-- basement at the other.
	FloorY: number,
}

export type Result = {
	-- Which stage the player is in now, or "" before the first one.
	Stage: string,
	-- True when that stage is a different one from before.
	Changed: boolean,
	-- True when the player crossed the map's finish.
	Finished: boolean,
}

--[=[

	THE STAGE TEST.

	A stage ends where the next one begins, so the player is "in stage N" from
	`CheckpointN` until `Checkpoint(N+1)`. The last stage runs to the finish.
	`Checkpoint01` is placed on the start plate, which is what makes the first
	stage exist at all: without it a player who has not crossed anything has no
	stage to be returned to.

	A position test against a plane rather than a volume, on purpose. The
	volumes already exist for zones and splits; a checkpoint is not a place the
	player stands, it is a line they cross, and a thick volume means standing
	next to it can be "inside" it.

]=]

--- How many stages this map has. Zero means the map is a single run.
---@param points { Point }
---@return number
function Checkpoints.stages(points: { Point }): number
	return #points
end

--[=[

	WHICH STAGE IS `position` IN?

	The answer is the highest-numbered checkpoint the player has already
	passed, where "passed" means the hull overlaps its box. Boxes, not a plane,
	because the parts are authored as boxes and a half-stud marker is a box
	like any other -- and because overlapping the marker is a fact the map can
	be read for, while "which side of it am I" is a convention the map author
	would have to be told about.

	Highest, not first: checkpoints are allowed to be placed out of order in
	the tree, and a later stage is a later stage. The scan is over a handful of
	parts, once every test period, so it does not need to be clever.

]=]

--- The stage id at `position`, or "" when the player has not reached any.
---@param points { Point }
---@param position Vector3
---@return string
function Checkpoints.stageAt(points: { Point }, position: Vector3): string
	local best = ""
	local bestNumber = -1
	for _, point in points do
		local half = point.Size * 0.5
		local insideX = math.abs(position.X - point.Position.X) <= half.X
		local insideY = math.abs(position.Y - point.Position.Y) <= half.Y
		local insideZ = math.abs(position.Z - point.Position.Z) <= half.Z
		if insideX and insideY and insideZ and point.Number > bestNumber then
			best = point.Id
			bestNumber = point.Number
		end
	end
	return best
end

--[=[

	DID THE PLAYER FALL OUT OF `stage`?

	The test is against the FLOOR OF THE STAGE THE PLAYER HAS REACHED, not
	against the map's lowest geometry:

	  * a map that descends is legal, and a fixed world-wide "kill Y" would
	    teleport a player back the moment they walked into the lower half;
	  * the checkpoint part carries its own floor value, so a stage with a pit
	    can be strict while the stage after it is not.

	Feet, not the body's centre: the caller passes the soles, because a
	standing hull's centre is 2.7 studs above the floor it is standing on and
	testing the centre against a floor value compares two different things.

	The tolerance is what stops a player standing exactly on the threshold from
	being respawned on every frame of the 20 Hz test.

]=]

---@param points { Point }
---@param stage string
---@param feetY number
---@return boolean
function Checkpoints.fell(points: { Point }, stage: string, feetY: number): boolean
	if stage == "" then
		return false
	end
	for _, point in points do
		if point.Id == stage then
			-- Two studs under the floor: a body standing on it is at 0.0 +/- the
			-- settle tolerance, a body that has fallen through is well below.
			return feetY < point.FloorY - 2
		end
	end
	return false
end

--- The checkpoint record for `stage`, or nil.
---@param points { Point }
---@param stage string
---@return Point?
function Checkpoints.find(points: { Point }, stage: string): Point?
	for _, point in points do
		if point.Id == stage then
			return point
		end
	end
	return nil
end

--[=[

	THE ACCOUNTING OF A RUN, AS ONE REDUCER.

	Everything that changes the clock goes through `Checkpoints.apply`, so
	there is exactly one place where a time can be added, removed or reset,
	and the offline suite can drive it with a clock it owns.

	`state.Now` is the clock the caller supplies. It is not read from os.clock
	here for the same reason RunCore does not: a test that reads the real clock
	is a test that sometimes passes.

]=]

export type Run = {
	-- "idle" | "running" | "finished"
	Phase: string,
	Stage: string,
	-- The run's TOTAL at the moment this stage started. Adding the live stage
	-- to it is what the clock shows; freezing it is what a respawn does.
	Elapsed: number,
	-- The caller's clock at the moment this stage started, on the same scale
	-- as `now` in every call here.
	StageStartedAt: number,
	-- How many times the player has been returned to a checkpoint.
	Respawns: number,
	-- How many stages the player has reached, ever.
	Passed: number,
}

--- The run's total right now. The same question RunCore answers, and the same
--- reason: a changing number is a question, not a field.
---@param run Run
---@param now number
---@return number
function Checkpoints.total(run: Run, now: number): number
	if run.Phase == "idle" then
		return 0
	end
	if run.Phase == "finished" then
		return run.Elapsed
	end
	return run.Elapsed + (now - run.StageStartedAt)
end

--- A run that has not started.
---@return Run
function Checkpoints.newRun(): Run
	return {
		Phase = "idle",
		Stage = "",
		Elapsed = 0,
		StageStartedAt = 0,
		Respawns = 0,
		Passed = 0,
	}
end

--[=[

	CROSSING A STAGE LINE.

	`Changed` is true only when the stage actually moves, and only forward. A
	player who steps back into the previous stage -- a map with a shortcut, or
	a body straddling two markers -- keeps the stage they reached. Going
	backwards would let a player undo a checkpoint by walking back over it,
	and then a fall would send them further back than the progress they have
	already earned.

	Crossing a line banks the time spent so far and starts the next stage at
	the same total, so the transition itself costs the player nothing.

]=]

---@param run Run
---@param points { Point }
---@param position Vector3
---@param now number
---@return Run, Result
function Checkpoints.apply(run: Run, points: { Point }, position: Vector3, now: number): (Run, Result)
	local next = table.clone(run)
	local stage = Checkpoints.stageAt(points, position)
	local reached = Checkpoints.find(points, stage)
	local current = Checkpoints.find(points, run.Stage)

	--[=[
		FORWARD ONLY, AND THE COMPARISON IS AGAINST `run`, NOT `next`.

		The first version assigned `next.Stage` and only then asked whether the
		id had changed, so `changed` was always false -- the crossing was
		silently not reported. Worse, the guard itself read `next.Stage`, so
		walking back onto an earlier marker rewound the stage. Both are the
		same mistake: a reducer that mutates its accumulator before deciding.

		The rule the offline suite pins: progress only moves forward, and a
		player who walks back over a marker keeps the stage they reached.
	]=]
	local forward = reached ~= nil
		and (current == nil or reached.Number > current.Number)
	local changed = forward and next.Stage ~= reached.Id

	if forward then
		local total = Checkpoints.total(run, now)
		next.Stage = reached.Id
		next.Elapsed = if next.Phase == "idle" then 0 else total
		next.StageStartedAt = now
		if changed then
			next.Passed += 1
		end
		if next.Phase == "idle" then
			next.Phase = "running"
		end
	end

	return next, { Stage = next.Stage, Changed = changed, Finished = false }
end

--[=[

	A RESPAWN. The player fell, or asked to go back.

	The clock is set back to the total the stage was entered at, so the time
	spent since the checkpoint is what the fall costs. `StageStartedAt` moves
	to `now` -- otherwise the next call would add the lost time straight back
	on.

	Returns the same run when there is no checkpoint to return to, because
	"respawn to nothing" has to be a decision the caller can see in the return
	value. The service logs it once; the movement core is not asked to
	teleport the player to their own feet.

]=]

---@param run Run
---@param points { Point }
---@param now number
---@return Run, Point?
function Checkpoints.respawn(run: Run, points: { Point }, now: number): (Run, Point?)
	local point = Checkpoints.find(points, run.Stage)
	if not point then
		return run, nil
	end
	local next = table.clone(run)
	next.StageStartedAt = now
	next.Respawns += 1
	return next, point
end

--- The run is over: the clock stops where it is.
---@param run Run
---@param now number
---@return Run
function Checkpoints.finish(run: Run, now: number): Run
	local next = table.clone(run)
	next.Elapsed = Checkpoints.total(run, now)
	next.StageStartedAt = now
	next.Phase = "finished"
	return next
end

--[=[

	A CHECKPOINT COSTS THE PLAYER THEIR BEST TIME FOR THE REST OF THE RUN.

	The rule every KZ server has, and the one that keeps a checkpoint from
	being a free retry: once a run has used one, it is not comparable to a run
	that did not. So the result is marked, and the record is not written.

	`Checkpoints.ranked` answers that question in the one place it can be
	answered consistently.

]=]

---@param run Run
---@return boolean
function Checkpoints.ranked(run: Run): boolean
	return run.Respawns == 0
end

return Checkpoints

--!strict

--[=[

	THE SPEEDOMETER, AS ARITHMETIC.

	Every KZ/bhop HUD shows the same three things, and they are three because
	each one is the answer to a different question:

	  SPEED   how fast am I, in engine units, because 250 means "running
	          speed" to anyone who has played this game and 18.9 means
	          nothing;
	  JUMPS   how many times I have left the ground -- the number a bhop run
	          is judged by, and the one that tells a player the timing is
	          landing;
	  GAIN    how much this jump added or cost, signed, because that is the
	          only feedback that says "that strafe worked" before the speed
	          number has visibly moved.

	WHY A MODULE AND NOT THREE LINES IN THE HUD.

	The HUD runs every frame and can print anything; the RULES are what has
	to be true:

	  * a jump counts once, and only when the engine says the impulse was
	    applied -- not when the key went down, since the `oldbuttons` gate
	    refuses a hold;
	  * the gain of a jump is the speed after it minus the speed before it,
	    not the speed itself, and it belongs to the jump, so it must not be
	    recomputed when the next frame moves the body;
	  * the peak is the highest speed of the run, which is not the highest
	    speed seen -- it must not be reset by a respawn, because a bhop
	    player's peak is a property of the run, not of the current stage.

	Getting any of those wrong produces a number that looks right, which is
	the failure mode this project keeps paying for. So the rules live here,
	are driven by the offline suite, and the HUD only formats them.

	NO ROBLOX HERE. The caller passes numbers in and gets numbers out.
]=]

local Speedometer = {}

export type Reading = {
	-- Speed in engine units per second: 250 is the CS run speed.
	Speed: number,
	-- The highest speed since the run started.
	Peak: number,
	-- How many times the engine applied a jump impulse.
	Jumps: number,
	-- Signed change in speed across the last jump, in engine units.
	LastJumpGain: number,
	-- The number of consecutive jumps that took off within the bhop window.
	Chain: number,
}

--- How close to the last landing a take-off has to be to count as a chain.
---
--- One tick. A bhop is a jump on the very first grounded tick, which at the
--- 100 Hz simulation is 10 ms; half a tick of slack covers the frame the
--- test samples on without ever including a player who landed, stood, and
--- then jumped. Deliberately not "the frame" -- frames move.
local CHAIN_WINDOW_TICKS = 1

--- How many fixed steps after a landing a take-off still counts as a bhop.
Speedometer.CHAIN_WINDOW_TICKS = CHAIN_WINDOW_TICKS

--- Is a take-off `ticks` after a landing part of a chain?
---@param ticks number
---@return boolean
function Speedometer.inChain(ticks: number): boolean
	return ticks <= CHAIN_WINDOW_TICKS
end

--- A reading at rest.
---@return Reading
function Speedometer.new(): Reading
	return {
		Speed = 0,
		Peak = 0,
		Jumps = 0,
		LastJumpGain = 0,
		Chain = 0,
	}
end

--[=[

	ONE FRAME OF TELEMETRY.

	`speed` is the engine's horizontal speed in its own units, already
	converted by the caller (studs x 13.2). Doing the conversion here would
	mean this module needed the scale, and the scale is a config the movement
	core owns -- two owners of a constant is how the HUD and the physics
	started disagreeing before.

	`grounded` is passed rather than inferred: the caller has the engine's
	own answer, and a speedometer that guessed would be a second opinion
	about physics.

]=]

---@param reading Reading
---@param speed number engine units per second
---@return Reading
function Speedometer.sample(reading: Reading, speed: number): Reading
	local next = table.clone(reading)
	next.Speed = speed
	if speed > next.Peak then
		next.Peak = speed
	end
	return next
end

--[=[

	A JUMP THE ENGINE ACTUALLY APPLIED.

	`tookOffSpeed` is the horizontal speed at the take-off, and `sinceLanding`
	is how long ago the previous landing was, in ticks. A take-off on the
	first grounded tick chains; deliberately holding space does not, because
	the core refuses the second jump and never calls this at all.

]=]

---@param reading Reading
---@param tookOffSpeed number engine units per second
---@param sinceLandingTicks number how many fixed steps since the last landing
---@return Reading
function Speedometer.jump(reading: Reading, tookOffSpeed: number, sinceLandingTicks: number): Reading
	local next = table.clone(reading)
	next.Jumps += 1
	-- The gain is measured against the speed the SAMPLE last saw, which is the
	-- run-up. A jump out of a standstill is a gain of zero, not a gain of the
	-- whole speed.
	next.LastJumpGain = tookOffSpeed - reading.Speed
	local chained = Speedometer.inChain(sinceLandingTicks)
	next.Chain = if chained then reading.Chain + 1 else 1
	return next
end

--[=[
	THE GAIN ACROSS A JUMP, FROM TWO SPEEDS IN ENGINE UNITS.

	Factored out of the movement core, which had a `LastJumpSpeedGain` field
	that nothing ever wrote: it was zero for the life of the process, and the
	HUD would have printed a confident "GAIN 0" on every jump. The rule is
	one subtraction, and the reason it lives here is that the suite can pin
	the two things that make it useful -- the sign, and the fact that it is a
	difference rather than the speed itself.
]=]

---@param before number engine units per second, at the previous read
---@param atJump number engine units per second, at the take-off
---@return number
function Speedometer.jumpGain(before: number, atJump: number): number
	return atJump - before
end

--[=[

	A LANDING CLEARS THE CHAIN BUT NOT THE PEAK.

	A started-from-a-standstill session ends its chain on the next landing that
	is not followed by an immediate take-off. The peak never resets: it is the
	run's best, and a player who respawned still earned it.

]=]

---@param reading Reading
---@return Reading
function Speedometer.land(reading: Reading): Reading
	local next = table.clone(reading)
	next.Speed = reading.Speed
	return next
end

--[=[

	COLOUR BY SPEED, WHICH IS THE ONLY FEEDBACK A HUD GIVES WITHOUT A NUMBER.

	Thresholds are the ones a CS player already knows: the run speed of a
	knife (250), the strafe-accelerated band above it, and the point at which
	a bhop chain is genuinely fast (400+). Below 250 is walking speed and is
	shown as such -- a speedometer that calls 100 u/s "fast" teaches nothing.

	Returns a band name; the widget owns the colours, because colours are a
	look and the look lives in the theme.

]=]

---@param speed number engine units per second
---@return string
function Speedometer.band(speed: number): string
	if speed >= 400 then
		return "fast"
	end
	if speed >= 250 then
		return "run"
	end
	return "slow"
end

--[=[

	THE WINDOW A BHOP PLAYER WATCHES.

	`Speedometer.window` is the last few seconds of speed, oldest first, so
	the widget can report a trend rather than a single number. It is bounded
	because a session is hours long: the interesting question is "am I
	accelerating right now", and a sample from four minutes ago answers a
	different one.

]=]

local WINDOW_SAMPLES = 60

---@param window { number }
---@param speed number
---@return { number }
function Speedometer.pushWindow(window: { number }, speed: number): { number }
	local next = table.clone(window)
	table.insert(next, speed)
	while #next > WINDOW_SAMPLES do
		table.remove(next, 1)
	end
	return next
end

--[=[

	THE NUMBER ON THE HUD, FORMATTED THE WAY A CS PLAYER READS IT.

	Whole units, no decimals: 249 and 250 are the same speed to a player, and
	a readout that flickers a decimal invites watching the decimal instead of
	the game. The one exception is the peak, which is quoted with one decimal
	because a personal best is compared to someone else's.

]=]

---@param speed number
---@return string
function Speedometer.format(speed: number): string
	return string.format("%d", math.floor(speed + 0.5))
end

---@param speed number
---@return string
function Speedometer.formatPrecise(speed: number): string
	return string.format("%.1f", speed)
end

--[=[

	A SIGNED GAIN, BECAUSE "+14" AND "14" ARE DIFFERENT CLAIMS.

	The gain is signed on purpose: a jump that lost speed is the single most
	useful thing a bhop HUD can tell a player, and an unsigned number hides
	it.

]=]

---@param gain number
---@return string
function Speedometer.formatGain(gain: number): string
	if math.abs(gain) < 0.5 then
		return "0"
	end
	-- Round half away from zero, then format. "%+d" needs an integer, and the
	-- only reason this is not `math.floor(x + 0.5)` is that a negative gain
	-- would then round towards zero and a -0.6 loss would print as "0".
	local rounded = if gain > 0 then math.floor(gain + 0.5) else -math.floor(-gain + 0.5)
	return string.format("%+d", rounded)
end

--[=[

	THE SPLIT LINE FOR A RESPAWN, WHICH THE PLAYER NEEDS TO SEE ONCE.

	A checkpoint that silently teleports the player is indistinguishable from
	a bug: the body moves, the clock jumps back, and nothing says why. So the
	message is a function here, not a string in a widget, and the test pins
	the wording -- a log line nobody reads is worse than no line at all.

]=]

---@param stage string
---@param respawns number
---@return string
function Speedometer.respawnMessage(stage: string, respawns: number): string
	return string.format("back to %s  (respawn %d -- this run is unranked)", stage, respawns)
end

return Speedometer

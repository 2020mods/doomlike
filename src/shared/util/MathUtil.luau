--!strict

--[=[
	Small dependency-free math helpers shared by movement, combat, and UI code.
	This module must not touch Roblox APIs so it can be unit-tested offline.
]=]

local MathUtil = {}

local TWO_PI = math.pi * 2
local DEG_TO_RAD = math.pi / 180

function MathUtil.clamp(value: number, minValue: number, maxValue: number): number
	if value < minValue then
		return minValue
	elseif value > maxValue then
		return maxValue
	end
	return value
end

function MathUtil.lerp(a: number, b: number, alpha: number): number
	return a + (b - a) * MathUtil.clamp(alpha, 0, 1)
end

function MathUtil.sign(value: number): number
	if value > 0 then
		return 1
	elseif value < 0 then
		return -1
	end
	return 0
end

function MathUtil.wrapAngleRadians(angle: number): number
	local wrapped = angle % TWO_PI
	if wrapped > math.pi then
		wrapped -= TWO_PI
	elseif wrapped <= -math.pi then
		wrapped += TWO_PI
	end
	return wrapped
end

--[=[
	Updated yaw and pitch (radians) from a raw mouse delta in pixels.

	Pitch is clamped to [minPitchDeg, maxPitchDeg] and yaw is wrapped, so the
	camera can never roll or spin past a full turn. This used to live in
	MovementMath, which was the DOOM-era velocity integrator; the integrator is
	gone and this is the only part of it the camera needed.
]=]
function MathUtil.applyMouseLook(
	yaw: number,
	pitch: number,
	deltaX: number,
	deltaY: number,
	sensitivityX: number,
	sensitivityY: number,
	invertY: boolean,
	minPitchDeg: number,
	maxPitchDeg: number
): (number, number)
	local nextYaw = MathUtil.wrapAngleRadians(yaw - deltaX * sensitivityX)
	local ySign = if invertY then 1 else -1
	local rawPitch = pitch + deltaY * sensitivityY * ySign
	local nextPitch = MathUtil.clamp(rawPitch, minPitchDeg * DEG_TO_RAD, maxPitchDeg * DEG_TO_RAD)
	return nextYaw, nextPitch
end

-- Shortest signed difference from `from` to `to`, in radians.
function MathUtil.angleDifference(from: number, to: number): number
	return MathUtil.wrapAngleRadians(to - from)
end

--[=[
	Chebyshev ("chessboard") distance, which is how DOOM measures blast distance
	(P_RadiusAttack in p_map.c uses max(|dx|, |dy|), not the euclidean length).
]=]
function MathUtil.chessboardDistance(dx: number, dz: number): number
	return math.max(math.abs(dx), math.abs(dz))
end

--[=[
	Blast damage of an explosion, mirroring PIT_RadiusAttack in p_map.c:

	    dist = max(|dx|, |dy|) - targetRadius
	    damage = max(0, blastRadius - dist)

	Vertical distance is intentionally ignored: DOOM treats blasts as infinitely
	tall square boxes. Returns 0 when the target is outside the radius.
]=]
function MathUtil.blastDamage(
	blastRadius: number,
	dx: number,
	dz: number,
	targetRadius: number
): number
	local distance = MathUtil.chessboardDistance(dx, dz) - targetRadius
	if distance < 0 then
		distance = 0
	end
	if distance >= blastRadius then
		return 0
	end
	return blastRadius - distance
end

--[=[
	Fixed-timestep accumulator (section 3.4 of the specification).

	Usage per frame:
	    local ticks, newAccumulator = MathUtil.advanceFixedStep(accumulator, dt)
	`accumulator` is the leftover time in seconds. `ticks` is the whole number of
	simulation steps that should run this frame, clamped by MaxSteps so a long
	frame hitch cannot spiral. The returned remainder must be stored back.
]=]
export type FixedStepOptions = {
	StepSeconds: number,
	MaxStepsPerFrame: number,
	MaxAccumulatedSeconds: number,
}

function MathUtil.createFixedStepOptions(
	stepSeconds: number,
	maxStepsPerFrame: number,
	maxAccumulatedSeconds: number
): FixedStepOptions
	return {
		StepSeconds = stepSeconds,
		MaxStepsPerFrame = maxStepsPerFrame,
		MaxAccumulatedSeconds = maxAccumulatedSeconds,
	}
end

function MathUtil.advanceFixedStep(
	accumulator: number,
	deltaTime: number,
	options: FixedStepOptions
): (number, number)
	local step = options.StepSeconds
	if step <= 0 then
		return 0, 0
	end

	local total = accumulator + math.max(deltaTime, 0)
	total = math.min(total, options.MaxAccumulatedSeconds)

	local ticks = math.floor(total / step)
	if ticks > options.MaxStepsPerFrame then
		ticks = options.MaxStepsPerFrame
	end

	local remainder = total - ticks * step
	if remainder < 0 then
		remainder = 0
	end

	return ticks, remainder
end

return table.freeze(MathUtil)

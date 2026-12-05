--!strict

--[=[
	Pure Luau math for Doom-style horizontal movement, wall sliding, and camera angles.
	Contains no Roblox Instance dependencies so it can be unit-tested offline.
]=]

local DoomMovementMath = {}

export type Vec2 = {
	x: number,
	z: number,
}

export type MovementParams = {
	ReferenceTickRate: number,
	RunForwardSpeed: number,
	RunBackwardSpeed: number,
	RunStrafeSpeed: number,
	WalkForwardSpeed: number,
	WalkBackwardSpeed: number,
	WalkStrafeSpeed: number,
	DiagonalMode: "ClassicAdditive" | "Normalized",
	MaxRunDiagonalSpeed: number,
	MaxWalkDiagonalSpeed: number,
	GroundFrictionPerTick: number,
	StopSpeedThreshold: number,
	AirAccelerate: number,
	AirWishSpeedCap: number,
	MaxAirSpeed: number,
	AirFrictionPerTick: number,
	MaxDeltaTime: number,
}

export type StepInput = {
	vx: number,
	vz: number,
	forwardInput: number, -- -1 (back) to +1 (forward)
	strafeInput: number, -- -1 (left) to +1 (right)
	yaw: number, -- radians, Roblox Y-axis rotation
	isRunning: boolean,
	isGrounded: boolean,
	dt: number,
}

local DEG_TO_RAD = math.pi / 180
local TWO_PI = math.pi * 2

function DoomMovementMath.clamp(value: number, minValue: number, maxValue: number): number
	if value < minValue then
		return minValue
	elseif value > maxValue then
		return maxValue
	end
	return value
end

function DoomMovementMath.wrapAngleRadians(angle: number): number
	local wrapped = angle % TWO_PI
	if wrapped > math.pi then
		wrapped -= TWO_PI
	elseif wrapped <= -math.pi then
		wrapped += TWO_PI
	end
	return wrapped
end

--[=[
	Computes updated yaw and pitch (radians) from raw mouse delta pixels.
	Guarantees pitch stays within [minPitchDeg, maxPitchDeg] and never introduces roll.
]=]
function DoomMovementMath.applyMouseLook(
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
	local nextYaw = DoomMovementMath.wrapAngleRadians(yaw - deltaX * sensitivityX)
	local ySign = if invertY then 1 else -1
	local rawPitch = pitch + deltaY * sensitivityY * ySign
	local nextPitch =
		DoomMovementMath.clamp(rawPitch, minPitchDeg * DEG_TO_RAD, maxPitchDeg * DEG_TO_RAD)
	return nextYaw, nextPitch
end

--[=[
	Computes the target horizontal velocity (x, z) from directional input and yaw.
	In Roblox coordinates:
	  forward = (-sin(yaw), -cos(yaw))
	  right   = ( cos(yaw), -sin(yaw))
]=]
function DoomMovementMath.computeWishVelocity(
	forwardInput: number,
	strafeInput: number,
	yaw: number,
	isRunning: boolean,
	params: MovementParams
): (number, number, number)
	local fwd = DoomMovementMath.clamp(forwardInput, -1, 1)
	local str = DoomMovementMath.clamp(strafeInput, -1, 1)

	local forwardSpeed: number
	if fwd >= 0 then
		forwardSpeed = if isRunning then params.RunForwardSpeed else params.WalkForwardSpeed
	else
		forwardSpeed = if isRunning then params.RunBackwardSpeed else params.WalkBackwardSpeed
	end

	local strafeSpeed = if isRunning then params.RunStrafeSpeed else params.WalkStrafeSpeed
	local maxDiagonalSpeed = if isRunning
		then params.MaxRunDiagonalSpeed
		else params.MaxWalkDiagonalSpeed

	local localForward = fwd * forwardSpeed
	local localStrafe = str * strafeSpeed

	if params.DiagonalMode == "Normalized" then
		local inputMag = math.sqrt(fwd * fwd + str * str)
		if inputMag > 1 then
			localForward /= inputMag
			localStrafe /= inputMag
		end
	else
		-- ClassicAdditive: forward and strafe combine independently, then clamp to diagonal cap.
		local combinedMag = math.sqrt(localForward * localForward + localStrafe * localStrafe)
		if combinedMag > maxDiagonalSpeed and combinedMag > 0 then
			local scale = maxDiagonalSpeed / combinedMag
			localForward *= scale
			localStrafe *= scale
		end
	end

	local sinYaw = math.sin(yaw)
	local cosYaw = math.cos(yaw)

	local wishX = (-sinYaw * localForward) + (cosYaw * localStrafe)
	local wishZ = (-cosYaw * localForward) + (-sinYaw * localStrafe)
	local wishSpeed = math.sqrt(wishX * wishX + wishZ * wishZ)

	return wishX, wishZ, wishSpeed
end

--[=[
	Advances horizontal velocity by dt seconds using exact exponential integration.
	Because v_next = v * decay + wish * (1 - decay), ground acceleration and deceleration
	are mathematically frame-rate independent across 30/60/144/240 FPS.
]=]
function DoomMovementMath.stepHorizontalVelocity(
	input: StepInput,
	params: MovementParams
): (number, number)
	local dt = DoomMovementMath.clamp(input.dt, 0, params.MaxDeltaTime)
	if dt <= 0 then
		return input.vx, input.vz
	end

	local wishX, wishZ, wishSpeed = DoomMovementMath.computeWishVelocity(
		input.forwardInput,
		input.strafeInput,
		input.yaw,
		input.isRunning,
		params
	)

	local ticks = dt * params.ReferenceTickRate
	local groundDecay = params.GroundFrictionPerTick ^ ticks

	local nextVx: number
	local nextVz: number

	if input.isGrounded then
		local blend = 1 - groundDecay
		nextVx = input.vx * groundDecay + wishX * blend
		nextVz = input.vz * groundDecay + wishZ * blend

		-- Snap tiny residual coasting velocity to zero when no input is held.
		if wishSpeed == 0 then
			local speedSq = nextVx * nextVx + nextVz * nextVz
			local stopThreshold = params.StopSpeedThreshold
			if speedSq < stopThreshold * stopThreshold then
				return 0, 0
			end
		end
	else
		-- Nerfed Quake PM_AirAccelerate: preserves momentum while allowing curved air-strafes
		-- up to a hard MaxAirSpeed cap.
		local airDecay = params.AirFrictionPerTick ^ ticks
		nextVx = input.vx * airDecay
		nextVz = input.vz * airDecay

		if wishSpeed > 0 and params.AirAccelerate > 0 then
			local wishDirX = wishX / wishSpeed
			local wishDirZ = wishZ / wishSpeed
			local cappedWishSpeed = math.min(wishSpeed, params.AirWishSpeedCap)

			local currentProj = nextVx * wishDirX + nextVz * wishDirZ
			local addSpeed = cappedWishSpeed - currentProj

			if addSpeed > 0 then
				local accelSpeed = params.AirAccelerate * cappedWishSpeed * dt
				if accelSpeed > addSpeed then
					accelSpeed = addSpeed
				end

				nextVx += wishDirX * accelSpeed
				nextVz += wishDirZ * accelSpeed

				-- Nerf: clamp horizontal air speed so air-strafing cannot accelerate indefinitely.
				local airSpeed = math.sqrt(nextVx * nextVx + nextVz * nextVz)
				if airSpeed > params.MaxAirSpeed and airSpeed > 0 then
					local scale = params.MaxAirSpeed / airSpeed
					nextVx *= scale
					nextVz *= scale
				end
			end
		end
	end

	return nextVx, nextVz
end

--[=[
	Projects horizontal velocity onto a wall plane defined by horizontal normal (normalX, normalZ).
	Only removes velocity moving INTO the wall (dot < 0), preserving tangential wall-sliding speed.
]=]
function DoomMovementMath.clipVelocityAgainstWall(
	vx: number,
	vz: number,
	normalX: number,
	normalZ: number
): (number, number)
	local normalLen = math.sqrt(normalX * normalX + normalZ * normalZ)
	if normalLen <= 1e-6 then
		return vx, vz
	end

	local nx = normalX / normalLen
	local nz = normalZ / normalLen
	local dot = vx * nx + vz * nz

	if dot < 0 then
		return vx - nx * dot, vz - nz * dot
	end

	return vx, vz
end

return DoomMovementMath

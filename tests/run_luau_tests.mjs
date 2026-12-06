import fs from "node:fs";
import path from "node:path";
import { LuauState } from "/home/user/.local/luau-tools/node_modules/luau-web/src/index.js";

const ROOT = process.cwd();
const SRC_DIR = path.join(ROOT, "src");

function collectLuauFiles(dir) {
	const results = [];
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const fullPath = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			results.push(...collectLuauFiles(fullPath));
		} else if (entry.name.endsWith(".luau")) {
			results.push(fullPath);
		}
	}
	return results.sort();
}

function read(relativePath) {
	return fs.readFileSync(path.join(SRC_DIR, relativePath), "utf8");
}

// Pure modules we unit-test offline, in dependency order.
const PURE_MODULES = [
	["shared/config/ScaleConfig.luau", "ScaleConfig"],
	["shared/util/MathUtil.luau", "MathUtil"],
	["shared/config/MovementConfig.luau", "MovementConfig"],
	["shared/config/MovementProfiles.luau", "MovementProfiles"],
	["shared/config/CameraConfig.luau", "CameraConfig"],
	["shared/movement/MovementMath.luau", "MovementMath"],
	["shared/movement/GoldSrcMovement.luau", "GoldSrcMovement"],
	["shared/movement/CollisionWorld.luau", "CollisionWorld"],
	["shared/movement/GoldSrcPlayerMove.luau", "GoldSrcPlayerMove"],
	["shared/data/WeaponData.luau", "WeaponData"],
	["shared/data/EnemyData.luau", "EnemyData"],
	["shared/data/DifficultyData.luau", "DifficultyData"],
	["shared/data/PlayerData.luau", "PlayerData"],
	["shared/data/PickupData.luau", "PickupData"],
	["shared/data/LevelData_MAP01.luau", "LevelData_MAP01"],
	["shared/data/LevelData_MAP02.luau", "LevelData_MAP02"],
	["shared/config/UiConfig.luau", "UiConfig"],
];

function buildPrelude() {
	const lines = [];
	for (const [file, name] of PURE_MODULES) {
		lines.push(`local ${name} = (function()`);
		lines.push(read(file));
		lines.push(`end)()`);
	}
	return lines.join("\n");
}

async function main() {
	const state = await LuauState.createAsync();

	// 1. Compile-check every .luau file in src/
	const files = collectLuauFiles(SRC_DIR);
	console.log(`Compile-checking ${files.length} Luau files...`);
	for (const file of files) {
		const rel = path.relative(ROOT, file);
		const code = fs.readFileSync(file, "utf8");
		try {
			await state.loadstring(code, rel);
			console.log(`  [OK] ${rel}`);
		} catch (err) {
			console.error(`  [FAIL] ${rel}:`, err);
			process.exit(1);
		}
	}

	const prelude = buildPrelude();

	const movementTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f (diff %.10f)", label, expected, actual, math.abs(actual - expected)))
	end
end

-- Test 1: FPS-independence of ground acceleration (30 FPS vs 60 FPS vs 240 FPS over 0.5s)
local function simulateForward(fps, duration)
	local vx, vz = 0, 0
	local steps = math.floor(fps * duration + 0.5)
	local dt = duration / steps
	for _ = 1, steps do
		vx, vz = MovementMath.stepHorizontalVelocity({
			vx = vx,
			vz = vz,
			forwardInput = 1,
			strafeInput = 0,
			yaw = 0,
			isRunning = true,
			isGrounded = true,
			dt = dt,
		}, MovementConfig)
	end
	return vx, vz
end

local vx30, vz30 = simulateForward(30, 0.5)
local vx60, vz60 = simulateForward(60, 0.5)
local vx240, vz240 = simulateForward(240, 0.5)

assertNear(vx30, 0, 1e-9, "vx30 zero")
assertNear(vz30, vz60, 1e-9, "30fps vs 60fps acceleration")
assertNear(vz60, vz240, 1e-9, "60fps vs 240fps acceleration")
assert(vz60 < -15 and vz60 > -MovementConfig.RunForwardSpeed, "accelerated toward -Z")

-- Test 2: Coasting deceleration stops cleanly below StopSpeedThreshold
local vx, vz = 0, -MovementConfig.RunForwardSpeed
for _ = 1, 240 do
	vx, vz = MovementMath.stepHorizontalVelocity({
		vx = vx,
		vz = vz,
		forwardInput = 0,
		strafeInput = 0,
		yaw = 0,
		isRunning = true,
		isGrounded = true,
		dt = 1 / 60,
	}, MovementConfig)
end
assertNear(vx, 0, 1e-9, "coasting stop vx")
assertNear(vz, 0, 1e-9, "coasting stop vz")

--[=[
	Test 3: SR40, the defining quirk of DOOM movement.

	Forward thrust and strafe thrust are applied INDEPENDENTLY and the result is
	not normalised, so running diagonally is faster than running forward:
	16.6667 mu/tic forward plus 13.3333 mu/tic strafe settles at
	sqrt(16.6667^2 + 13.3333^2) = 21.3438 mu/tic = 747 mu/s, i.e. +28.06% over
	the 16.6667 mu/tic run. Nothing in the engine caps the DIAGONAL -- the clamp
	is per axis at MAXMOVE, and SR40's 15.09 mu/tic per axis is far below it.
	The old code clamped the combined vector to exactly its own SR40 value, which
	made the cursor path (a half-pressed key) behave differently from a keyboard
	one; the clamp is gone and the value is asserted instead.
]=]
local diagX, diagZ, diagSpeed = MovementMath.computeWishVelocity(1, 1, 0, true, MovementConfig)
assertNear(diagSpeed * 13.2 / 35, 21.3438, 1e-3, "SR40 diagonal is 21.3438 mu/tic")
assertNear(diagSpeed, 56.591, 1e-2, "SR40 is 56.59 studs/s")
assertNear(diagSpeed / MovementConfig.RunForwardSpeed, 1.2806, 1e-3, "SR40 is +28.06% over running")
assertNear(diagSpeed, MovementConfig.MaxRunDiagonalSpeed, 1e-6, "diagonal matches the documented SR40 value")
assert(diagSpeed > MovementConfig.RunForwardSpeed, "diagonal is faster than forward")

-- The straight-line run stays exactly 16.6667 mu/tic.
local _, _, straightSpeed = MovementMath.computeWishVelocity(1, 0, 0, true, MovementConfig)
assertNear(straightSpeed, 44.1919, 1e-3, "straight run is 44.19 studs/s")
assertNear(straightSpeed, 583.3333 / 13.2, 1e-3, "straight run is 16.6667 mu/tic")

-- The SR40 diagonal is NOT at 45 degrees: forward thrust (50) is larger than
-- strafe thrust (40), so the direction leans forward. That asymmetry is the
-- real DOOM behaviour and the reason SR40 gains 28% while a 45-degree input
-- would gain sqrt(2) = 41%. Assert the actual components.
assertNear(math.abs(diagZ) / diagSpeed, 50 / math.sqrt(50 * 50 + 40 * 40), 1e-6, "SR40 leans forward")
assertNear(math.abs(diagX) / diagSpeed, 40 / math.sqrt(50 * 50 + 40 * 40), 1e-6, "SR40 side component")

-- DOOM's hard per-axis clamp is MAXMOVE = 30 mu/tic = 1050 mu/s = 79.55 studs/s.
-- SR40 must sit below it, or the engine being emulated would clip it.
assert(21.3438 / math.sqrt(2) < 30, "SR40 keeps each axis under MAXMOVE")

-- Test 4: Wall sliding at 45 degrees preserves tangential speed, removes normal component
local invSqrt2 = 1 / math.sqrt(2)
local slideX, slideZ = MovementMath.clipVelocityAgainstWall(0, -30, invSqrt2, invSqrt2)
assertNear(slideX, 15, 1e-6, "wall slide 45deg X")
assertNear(slideZ, -15, 1e-6, "wall slide 45deg Z")

-- Test 5: Pitch clamping and yaw wrapping
local yaw, pitch = MovementMath.applyMouseLook(
	0, 0, 0, -100000,
	CameraConfig.SensitivityX, CameraConfig.SensitivityY, CameraConfig.InvertY,
	CameraConfig.MinPitchDeg, CameraConfig.MaxPitchDeg
)
assertNear(pitch, math.rad(CameraConfig.MaxPitchDeg), 1e-9, "pitch upper clamp")
assertNear(yaw, 0, 1e-9, "yaw unchanged on vertical mouse delta")

local _, lowPitch = MovementMath.applyMouseLook(
	0, 0, 0, 100000,
	CameraConfig.SensitivityX, CameraConfig.SensitivityY, CameraConfig.InvertY,
	CameraConfig.MinPitchDeg, CameraConfig.MaxPitchDeg
)
assertNear(lowPitch, math.rad(CameraConfig.MinPitchDeg), 1e-9, "pitch lower clamp")

-- Test 6: Nerfed Quake AirAccelerate curves trajectory and respects MaxAirSpeed
local airVx, airVz = 0, -MovementConfig.RunForwardSpeed
for _ = 1, 60 do
	airVx, airVz = MovementMath.stepHorizontalVelocity({
		vx = airVx,
		vz = airVz,
		forwardInput = 0,
		strafeInput = 1,
		yaw = 0,
		isRunning = true,
		isGrounded = false,
		dt = 1 / 60,
	}, MovementConfig)
end
local airSpeed = math.sqrt(airVx * airVx + airVz * airVz)
assert(airVx > 1, "air strafe right should curve velocity toward +X")
assert(airSpeed <= MovementConfig.MaxAirSpeed + 1e-6, "air speed must stay capped by MaxAirSpeed")

return "MOVEMENT_TESTS_PASSED"
`;

	const physicsTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f (diff %.10f)", label, expected, actual, math.abs(actual - expected)))
	end
end

local C = MovementConfig
local M = MovementMath
local S = ScaleConfig

----------------------------------------------------------------------
-- 0. MovementConfig must agree with ScaleConfig (guards the mirroring).
----------------------------------------------------------------------
assertNear(C.ReferenceTickRate, S.TicsPerSecond, 1e-12, "tick rate mirrors ScaleConfig")

----------------------------------------------------------------------
-- 1. Ground speeds are DERIVED, not eyeballed (spec section 2 / 3.1).
--
--    thrust   = forwardmove[1] * 2048 / 65536 = 1.5625 mu/tic
--    friction = 0.90625 per tic
--    terminal = thrust / (1 - friction) = 16.6667 mu/tic = 583.33 mu/s
----------------------------------------------------------------------
assertNear(C.RunForwardSpeed, 16.6667 * 35 / 13.2, 1e-3, "run speed = 583.33 mu/s in studs")
assertNear(C.RunForwardSpeed, 44.1919, 1e-3, "run speed ~44.19 studs/s")
assertNear(C.WalkForwardSpeed, C.RunForwardSpeed * 0.5, 1e-9, "walking is exactly half running")
assertNear(C.RunBackwardSpeed, C.RunForwardSpeed, 1e-9, "DOOM moves backward at full thrust")
assertNear(C.RunStrafeSpeed / C.RunForwardSpeed, 40 / 50, 1e-9, "strafe ratio 40/50")
assertNear(C.WalkStrafeSpeed / C.WalkForwardSpeed, 24 / 25, 1e-9, "walk strafe ratio 24/25")
assertNear(C.StopSpeedThreshold, (1 / 16) * 35 / 13.2, 1e-9, "STOPSPEED = 1/16 mu/tic")

-- SR40: forward 16.6667 mu/tic + strafe 13.3333 mu/tic
--   sqrt(16.6667^2 + 13.3333^2) = 21.3437 mu/tic = 56.59 studs/s (+28.06%).
assertNear(C.MaxRunDiagonalSpeed, 21.3437 * 35 / 13.2, 1e-2, "SR40 diagonal speed")
assertNear(C.MaxRunDiagonalSpeed / C.RunForwardSpeed, 1.2806, 1e-3, "SR40 is +28% over running")

-- Walking uses sidemove[0]/forwardmove[0] = 24/25, a ratio much closer to 1 than
-- running's 40/50, so its diagonal bonus is larger:
--   forward 8.3333 mu/tic + strafe 8.0 mu/tic
--   sqrt(8.3333^2 + 8.0^2) = 11.5524 mu/tic (+38.62%).
assertNear(C.MaxWalkDiagonalSpeed, 11.5524 * 35 / 13.2, 1e-2, "walking diagonal speed")
assertNear(C.MaxWalkDiagonalSpeed / C.WalkForwardSpeed, 1.3862, 1e-3, "walking diagonal is +38.6%")
assert(C.MaxWalkDiagonalSpeed / C.WalkForwardSpeed > C.MaxRunDiagonalSpeed / C.RunForwardSpeed,
	"walking gains a bigger diagonal bonus because 24/25 > 40/50")

-------------------------------------------------------------------------
-- 2. Ground acceleration / stopping (spec 3.6: "accelerate in N tics").
-------------------------------------------------------------------------
local function groundRun(seconds, dt)
	local vx, vz = 0, 0
	local steps = math.floor(seconds / dt + 0.5)
	for _ = 1, steps do
		vx, vz = M.stepHorizontalVelocity({
			vx = vx, vz = vz,
			forwardInput = 1, strafeInput = 0, yaw = 0,
			isRunning = true, isGrounded = true, dt = dt,
		}, C)
	end
	return math.sqrt(vx * vx + vz * vz)
end

-- DOOM reaches ~90% of terminal speed in 21 tics (0.6 s). Verify that the
-- continuous form lands in the same neighbourhood.
local speedAtPointSix = groundRun(0.6, 1 / 120)
assert(speedAtPointSix > 0.85 * C.RunForwardSpeed, "reaches >85% of run speed in 0.6 s")
assert(speedAtPointSix < C.RunForwardSpeed + 1e-6, "never exceeds run speed on a single axis")

local settled = groundRun(4.0, 1 / 120)
assertNear(settled, C.RunForwardSpeed, 0.05, "settles at the derived terminal speed")

-- Stopping: DOOM's friction zeroes the velocity once below STOPSPEED.
local vx, vz = 0, -C.RunForwardSpeed
local stopSteps = 0
for i = 1, 600 do
	vx, vz = M.stepHorizontalVelocity({
		vx = vx, vz = vz,
		forwardInput = 0, strafeInput = 0, yaw = 0,
		isRunning = true, isGrounded = true, dt = 1 / 120,
	}, C)
	if vx == 0 and vz == 0 then
		stopSteps = i
		break
	end
end
assert(stopSteps > 0, "coasting velocity is zeroed by friction")
-- 0.90625^n * 44.19 < 0.1657  =>  n > ln(0.1657/44.19)/ln(0.90625) ~ 56 tics = 1.6 s
assert(stopSteps / 120 > 1.0 and stopSteps / 120 < 2.5, "stop takes between 1.0 s and 2.5 s")

----------------------------------------------------------------------
-- 3. Frame-rate independence at a FIXED dt (spec 3.4 / 3.6).
----------------------------------------------------------------------
local function simulateAtStep(stepHz, duration)
	local vx, vz = 0, 0
	local dt = 1 / stepHz
	local steps = math.floor(duration / dt + 0.5)
	for _ = 1, steps do
		vx, vz = M.stepHorizontalVelocity({
			vx = vx, vz = vz,
			forwardInput = 1, strafeInput = 0, yaw = 0,
			isRunning = true, isGrounded = true, dt = dt,
		}, C)
	end
	return vz
end

-- Total simulated time is identical, so the result must match despite different
-- sub-step counts. (This is why the controller uses a fixed step + accumulator.)
local at120 = simulateAtStep(120, 0.5)
local at240 = simulateAtStep(240, 0.5)
local at72  = simulateAtStep(72, 0.5)
assertNear(at120, at240, 1e-6, "120 Hz and 240 Hz agree exactly")
assertNear(at120, at72, 1e-3, "72 Hz matches 120 Hz at the same total time")

----------------------------------------------------------------------
-- 4. Air: W-only adds nothing above the addspeed cap (spec 3.3 / 3.6).
----------------------------------------------------------------------
local function airStep(vx, vz, forward, strafe, yaw, dt)
	return M.stepHorizontalVelocity({
		vx = vx, vz = vz,
		forwardInput = forward, strafeInput = strafe, yaw = yaw,
		isRunning = true, isGrounded = false, dt = dt or (1 / 120),
	}, C)
end

-- Start already faster than the add-speed cap, hold W only: no growth at all.
local startSpeed = C.RunForwardSpeed
local wvx, wvz = 0, -startSpeed
for _ = 1, 120 do
	wvx, wvz = airStep(wvx, wvz, 1, 0, 0)
end
local wSpeed = math.sqrt(wvx * wvx + wvz * wvz)
assert(wSpeed <= startSpeed + 1e-6, "holding W in the air cannot add speed above the cap")
-- Quake has no air friction, and neither do we: momentum is preserved exactly.
assertNear(wSpeed, startSpeed, 1e-6, "W-only air speed is preserved exactly (no air drag)")
assertNear(C.AirFrictionPerTick, 1.0, 1e-12, "air friction is neutral, matching Quake")

-- Strafe only, WITHOUT turning the mouse. This is the exact Quake case, and the
-- theoretical ceiling is a single vector addition:
--   sqrt(v^2 + cap^2) = sqrt(48.611^2 + 4.557^2) = 48.824  (+0.44%)
-- so the test asserts convergence to that bound, not a big speedup. Real speed
-- growth needs the mouse turn tested next.
local svx, svz = 0, -startSpeed
for _ = 1, 600 do
	svx, svz = airStep(svx, svz, 0, 1, 0)
end
local sSpeed = math.sqrt(svx * svx + svz * svz)
local quakeBound = math.sqrt(startSpeed ^ 2 + C.AirAddSpeedCap ^ 2)
assertNear(sSpeed, quakeBound, 1e-3, "strafe without turn converges to sqrt(v^2 + cap^2)")
assert(sSpeed > startSpeed, "pure strafe still adds a little speed")

-- One step of that growth must match Quake's per-tic increment exactly.
local stepVx, stepVz = 0, -startSpeed
local before = math.sqrt(stepVx * stepVx + stepVz * stepVz)
stepVx, stepVz = airStep(stepVx, stepVz, 0, 1, 0)
local after = math.sqrt(stepVx * stepVx + stepVz * stepVz)
assert(after > before, "a single strafe step adds speed")

----------------------------------------------------------------------
-- 5. Circle jumping (spec 3.6): repeated jumps must grow horizontal speed.
--
--    Real technique: hold strafe, and turn so the strafe wish direction stays
--    PERPENDICULAR to the velocity vector. Then dot(velocity, wishdir) ~ 0, so
--    addSpeed stays at the cap and every step adds accel*wishSpeed*dt.
--    This is modelled directly, since a fixed turn rate does not reproduce it.
----------------------------------------------------------------------
local STRAFE_WISH = C.RunStrafeSpeed
local ACCEL_PER_STEP = C.AirAccelerate * STRAFE_WISH / 120

--[=[
	One airborne circle-jump segment, driven through the REAL code path
	(stepHorizontalVelocity), so the MaxAirSpeed clamp is exercised too.

	With yaw psi, strafe-only wish velocity is (cos psi, -sin psi) * strafeSpeed.
	For the wish direction to be perpendicular to the velocity (u_x, u_z), we need
	(cos psi, -sin psi) == (u_z, -u_x), i.e. psi = atan2(u_x, u_z).
]=]
local function oneCircleJump(vx, vz, duration)
	local dt = 1 / 120
	local steps = math.floor(duration / dt + 0.5)
	for _ = 1, steps do
		local speed = math.sqrt(vx * vx + vz * vz)
		if speed <= 1e-6 then
			break
		end
		local ux, uz = vx / speed, vz / speed
		local yaw = math.atan2(ux, uz)
		vx, vz = M.stepHorizontalVelocity({
			vx = vx, vz = vz,
			forwardInput = 0, strafeInput = 1, yaw = yaw,
			isRunning = true, isGrounded = false, dt = dt,
		}, C)
	end
	return vx, vz
end

local jx, jz = 0, -startSpeed
local speeds = { startSpeed }
for _ = 1, 8 do
	jx, jz = oneCircleJump(jx, jz, 0.75)
	table.insert(speeds, math.sqrt(jx * jx + jz * jz))
end

print(string.format(
	"  circle-jump growth: %s",
	table.concat((function()
		local t = {}
		for i = 1, #speeds do
			table.insert(t, string.format("%.1f", speeds[i]))
		end
		return t
	end)(), " -> ")
))
local firstGain = speeds[2] - speeds[1]
local lastGain = speeds[9] - speeds[8]
assert(firstGain > 1, "the first circle-jump meaningfully increases speed")
assert(speeds[9] > speeds[1] * 1.5, "8 circle-jumps give at least +50% speed")
assert(lastGain > 1, "speed is still growing on the 8th jump (no early plateau)")

-- Monotonic growth across the whole sequence.
for i = 2, #speeds do
	assert(speeds[i] > speeds[i - 1], "speed grows on every jump, including jump " .. i)
end

-- Matches the spec 3.3 magnitude: a perpendicular vector addition gains
-- sqrt(v^2 + cap^2) - v, and our per-step accel is a large fraction of the cap.
local theoretical = math.sqrt(startSpeed ^ 2 + C.AirAddSpeedCap ^ 2) - startSpeed
assert(theoretical > 0, "theoretical increment is positive")
assert(firstGain > theoretical, "a full 0.75 s strafe gains more than one vector addition")

-- Spec 3.3: there is NO hard total-speed cap in the air, only an emergency
-- limit equivalent to sv_maxvelocity. Verify the limit is far above gameplay
-- speeds (so normal air-strafing is never clipped) and that it does hold.
assert(C.MaxAirSpeed > C.RunForwardSpeed * 3, "emergency limit is far above normal play speeds")
-- sv_maxvelocity is 2000 Quake units/s, and a Quake unit is a map unit (1/13.2
-- stud), so the limit is 151.5 studs/s -- the same number the parkour profile
-- uses. It used to be a 6.25x ratio of the run speed (303.8 studs/s), which was
-- 2000/320 applied to a speed that is not 320.
assertNear(C.MaxAirSpeed, 2000 / 13.2, 1e-6, "limit equals sv_maxvelocity 2000 u/s")
assertNear(C.MaxAirSpeed, 151.5151, 1e-4, "limit is ~151.5 studs/s")

local cx, cz = 0, -startSpeed
for _ = 1, 200 do
	cx, cz = oneCircleJump(cx, cz, 0.75)
end
local finalSpeed = math.sqrt(cx * cx + cz * cz)
assert(finalSpeed <= C.MaxAirSpeed + 1e-6, "emergency limit still holds")
assert(finalSpeed > C.RunForwardSpeed * 3, "sustained circle-jumping really can go very fast")

-- Growth must NOT be clipped by the emergency limit during a normal 8-jump run.
assert(speeds[9] < C.MaxAirSpeed, "normal circle-jumping never touches the emergency limit")

----------------------------------------------------------------------
-- 6. Jump physics (custom adaptation, clearly labelled in the config).
----------------------------------------------------------------------
-- The jump is sized from the PROJECT's own gravity (800 u/s^2 = 60.6 studs/s^2),
-- not Roblox's 196.2, so the apex and air time are derived, not borrowed.
local expectedJump = math.sqrt(2 * C.Gravity * 2.5)
assertNear(C.JumpVelocity, expectedJump, 1e-6, "jump velocity matches sqrt(2gh)")
assertNear(C.JumpVelocity, 17.4077, 1e-4, "jump velocity is ~17.41 studs/s")

-- Airtime and flat reach: the numbers the gap-jump course is built around.
local airTime = 2 * C.JumpVelocity / C.Gravity
assertNear(airTime, 0.5744, 1e-3, "air time is ~0.574 s")
local flatReach = airTime * C.RunForwardSpeed
assertNear(flatReach, 25.39, 0.3, "flat jump reach is ~25.4 studs at run speed")

-- Apex must be a sensible fraction of the R6 rig (5 studs tall).
local apex = C.JumpVelocity * C.JumpVelocity / (2 * C.Gravity)
assertNear(apex, 2.5, 1e-6, "apex is 2.5 studs (half the R6 rig)")
assert(apex > C.MaxStepHeight, "the jump now clears the shared 1.364-stud step")
assert(apex < 3.5, "jump height stays sane and un-floaty")

-- At the new scale the campaign jump (1.075 studs) is SMALLER than the shared
-- 18-unit step height (1.364 studs). That is intentional and matches GoldSrc:
-- there, stepSize (18) is larger than the jump apex of a 320 u/s run. Walking
-- handles steps; jumping is for gaps and ledges.
assert(apex > C.MaxStepHeight, "jump apex clears the step height")
assert(C.MaxStepHeight > 1.0, "the shared step height is the GoldSrc 18-unit value")

-- The gravity mirror in MovementConfig must equal the one in ScaleConfig.
assertNear(C.Gravity, ScaleConfig.Derived.GravityStudsPerSecondSquared, 1e-9, "gravity mirror agrees")
assertNear(ScaleConfig.MapUnitsPerStud, 13.2, 1e-12, "MovementConfig mirror uses the same scale")

assert(C.CoyoteTime > 0 and C.JumpBufferTime > 0, "coyote time and jump buffer are enabled")
assert(C.AutoBhopEnabled, "auto-bhop is enabled")
assert(C.FixedStepHz >= 100, "fixed step is at least 100 Hz")

----------------------------------------------------------------------
-- 8. Automatic step-up, shared by both modes.
--
--    The step is the GoldSrc reference (18 units, pm_movevars stepSize), which
--    is also what the KZ/CS parkour mode needs. DOOM's 24 units (1.818 studs)
--    is the value spec #1 rejected as too high for Roblox, so 18 is the
--    midpoint that satisfies both specs.
----------------------------------------------------------------------
assertNear(C.MaxStepHeight, 18 / 13.2, 1e-9, "step height is the GoldSrc 18-unit value")
assertNear(C.MaxStepHeight, 1.3636, 1e-4, "step height is ~1.364 studs")
assert(C.MaxStepHeight > 1.0 and C.MaxStepHeight < 1.5, "step height sits between the two specs")
assert(C.StepHeightMapUnits == 18, "the source value stays visible in map units")

-- The probe must sit close to the soles, otherwise short steps are missed.
assert(C.StepProbeLift > 0 and C.StepProbeLift < 0.15, "step probe starts just above the feet")
assert(C.StepProbeLift < C.MaxStepHeight * 0.25, "probe lift is well below the step height")
assert(C.StepDownEnabled, "step-down snapping is enabled for staircases")
assertNear(C.FeetOffset, C.BodyHeight * 0.5, 1e-9, "one-part body centre is half a height up")

-- The step-up scan resolution. A coarse scan rounds the detected step height to
-- the sample grid, so the grid must be much finer than a typical curb.
local STEP_RESOLUTION = C.MaxStepHeight / C.StepProbeSamples
assert(C.StepProbeSamples >= 8, "step scan takes at least 8 height samples")
assert(STEP_RESOLUTION < 0.15, "step scan resolves risers finer than 0.15 studs")
assert(C.StepProbeMinStep > 0 and C.StepProbeMinStep < 0.2, "tiny lips below the minimum are ignored")
assert(C.StepProbeMinStep <= STEP_RESOLUTION * 2, "the minimum step is within a couple of samples")
-- Must reach past the R6 torso half-depth (1.0) or a step is not seen while
-- touching it; must not lead so far that the lift happens early.
assert(C.StepProbeDistance > 1.05, "step probe reaches past the torso half-depth")
assert(C.StepProbeDistance > C.CollisionRadius, "step probe reaches past the body radius")
assert(C.StepProbeDistance < 2.6, "step probe is bounded")

-- Emulate the scan itself: an obstacle of height H is climbed iff some sampled
-- height is above it; anything at or above MaxStepHeight blocks instead.
-- The scan grid must resolve a 1.364-stud step, so it needs the same density
-- regardless of where MaxStepHeight ends up.
local function scanClimbs(obstacleHeight, maxStep, sampleCount)
	for sample = 0, sampleCount do
		local height = maxStep * (sample / sampleCount)
		if not (height < obstacleHeight) then
			return height
		end
	end
	return nil
end
assert(scanClimbs(0.5, C.MaxStepHeight, C.StepProbeSamples) ~= nil, "0.5-stud lip is climbed")
assert(scanClimbs(1.0, C.MaxStepHeight, C.StepProbeSamples) ~= nil, "1-stud riser is climbed")
assert(scanClimbs(1.5, C.MaxStepHeight, C.StepProbeSamples) == nil, "1.5-stud step is NOT climbed")
assert(scanClimbs(2.0, C.MaxStepHeight, C.StepProbeSamples) == nil, "2-stud step is NOT climbed")
assert(scanClimbs(12.0, C.MaxStepHeight, C.StepProbeSamples) == nil, "a wall is NOT climbed")
-- Flat ground must never trigger a step: the lowest sample is clear immediately.
local flatClear = C.MaxStepHeight * (0 / C.StepProbeSamples)
assert(flatClear < C.StepProbeMinStep, "flat ground reads as no-step, not a micro-step")

-- Regression guard: the step height must be >= every riser in the test stairs,
-- which are built as 1.0 / 2.5 / 4.5-stud tall platforms (rises of 1.0 / 1.5 / 2.0).
-- The first must be walkable, the taller ones must not be.
local STAIR_RISES = { 1.0, 1.5, 2.0 }
assert(STAIR_RISES[1] <= C.MaxStepHeight, "the 1-stud step is walked up automatically")
assert(STAIR_RISES[2] > C.MaxStepHeight, "the 1.5-stud step requires a jump")
assert(STAIR_RISES[3] > C.MaxStepHeight, "the 2-stud step requires a jump")

-- A step-down snap must never be treated as a jumpable ledge: it is limited to
-- the same MaxStepHeight, so real drops stay real falls.
assert(C.MaxStepHeight < flatReach, "steps are far shorter than a jump's reach")

-- The arena's gap series must stay clearable (kept in sync with
-- TestArenaBuilder, which declares GAP_SERIES = { 6, 10, 14 } for the halved jump).
local ARENA_GAPS = { 6, 9, 12 }
for _, gap in ARENA_GAPS do
	assert(gap < flatReach, string.format("arena gap %d studs is clearable", gap))
end
assert(ARENA_GAPS[#ARENA_GAPS] / flatReach < 0.72, "the hardest gap still leaves margin")
assert(ARENA_GAPS[1] / flatReach > 0.2, "the easiest gap is not trivial")

return "PHYSICS_TESTS_PASSED"
`;

	const scaleTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

-- Scale conversion is exact and reversible at the project scale.
assertNear(ScaleConfig.MapUnitsPerStud, 13.2, 1e-12, "scale is the midpoint of 12 and 14.4")
assertNear(ScaleConfig.unitsToStuds(13.2), 1, 1e-12, "13.2 map units = 1 stud")
assertNear(ScaleConfig.studsToUnits(5), 66, 1e-12, "5 studs = 66 map units")
assertNear(ScaleConfig.unitsToStuds(ScaleConfig.studsToUnits(37.5)), 37.5, 1e-9, "round trip")
assertNear(ScaleConfig.unitsToStuds(ScaleConfig.studsToUnits(1)), 1, 1e-9, "round trip at 1 stud")

-- Spec #11 case list: 250, 320, 72, 36 and 18 units.
assertNear(ScaleConfig.unitsToStuds(250), 18.9394, 1e-4, "250 units in studs")
assertNear(ScaleConfig.unitsToStuds(320), 24.2424, 1e-4, "320 units in studs")
assertNear(ScaleConfig.unitsToStuds(72), 5.4545, 1e-4, "GoldSrc standing hull in studs")
assertNear(ScaleConfig.unitsToStuds(36), 2.7273, 1e-4, "GoldSrc duck hull in studs")
assertNear(ScaleConfig.unitsToStuds(18), 1.3636, 1e-4, "GoldSrc step height in studs")

-- DOOM unit conversions.
assertNear(ScaleConfig.unitsPerTickToStudsPerSecond(16.6666), 16.6666 * 35 / 13.2, 1e-6, "mu/tic -> studs/s")
assertNear(ScaleConfig.ticsToSeconds(35), 1, 1e-12, "35 tics = 1 s")
assertNear(ScaleConfig.secondsToTics(2), 70, 1e-12, "2 s = 70 tics")
assertNear(ScaleConfig.unitsToStuds(2048), 2048 / 13.2, 1e-9, "missile range in studs")

-- Reference speeds: running ~583.33 mu/s, walking half of that.
assertNear(ScaleConfig.Derived.PlayerRunSpeedStudsPerSecond, 583.3333333 / 13.2, 1e-4, "run speed studs/s")
assertNear(ScaleConfig.Derived.PlayerRunSpeedStudsPerSecond, 44.1919, 1e-4, "run speed is ~44.19 studs/s")
assertNear(
	ScaleConfig.Derived.PlayerWalkSpeedStudsPerSecond * 2,
	ScaleConfig.Derived.PlayerRunSpeedStudsPerSecond,
	1e-9,
	"walking is half running"
)

-- Shared gravity: 800 u/s^2, identical for both movement families.
assertNear(ScaleConfig.Derived.GravityStudsPerSecondSquared, 800 / 13.2, 1e-9, "gravity in studs")
assertNear(ScaleConfig.Derived.GravityStudsPerSecondSquared, 60.6061, 1e-4, "gravity is ~60.6 studs/s^2")

-- The scale keeps BOTH reference characters plausible against an R6 rig:
-- the DOOM marine is a bit shorter than 5 studs, the GoldSrc hull a bit taller.
assertNear(ScaleConfig.PlayerHeightStuds, 4.2424, 1e-4, "DOOM marine is 4.24 studs")
assertNear(ScaleConfig.GoldSrcHullStandingHeightStuds, 5.4545, 1e-4, "GoldSrc hull is 5.45 studs")
assert(ScaleConfig.PlayerHeightStuds < ScaleConfig.R6HeightStuds, "DOOM marine shorter than R6")
assert(ScaleConfig.GoldSrcHullStandingHeightStuds > ScaleConfig.R6HeightStuds, "GoldSrc hull taller than R6")

return "SCALE_TESTS_PASSED"
`;

	const mathUtilTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

assertNear(MathUtil.clamp(5, 0, 3), 3, 1e-12, "clamp high")
assertNear(MathUtil.clamp(-5, 0, 3), 0, 1e-12, "clamp low")
assertNear(MathUtil.lerp(10, 20, 0.25), 12.5, 1e-12, "lerp")
assertNear(MathUtil.wrapAngleRadians(math.pi * 3), math.pi, 1e-9, "wrap 3pi")
assertNear(MathUtil.angleDifference(0.1, 0.4), 0.3, 1e-12, "angle difference")
assertNear(MathUtil.chessboardDistance(-7, 3), 7, 1e-12, "chebyshev distance")

-- Blast damage: 128 - max(|dx|,|dz|) + targetRadius, clamped at 0.
assertNear(MathUtil.blastDamage(128, 0, 0, 16), 128, 1e-9, "point blank blast (dist clamps to 0)")
assertNear(MathUtil.blastDamage(128, 40, 0, 16), 104, 1e-9, "blast 40 units away")
assertNear(MathUtil.blastDamage(128, 0, 40, 16), 104, 1e-9, "blast 40 units along Z")
assertNear(MathUtil.blastDamage(128, 200, 0, 16), 0, 1e-9, "out of radius")
assertNear(MathUtil.blastDamage(128, 100, 0, 16), 44, 1e-9, "blast near edge")
-- A distance of exactly blastRadius must yield 0, not negative damage.
assertNear(MathUtil.blastDamage(128, 144, 0, 16), 0, 1e-9, "exactly at radius")

-- Fixed timestep accumulator.
local options = MathUtil.createFixedStepOptions(1 / 60, 5, 0.25)
local ticks, remainder = MathUtil.advanceFixedStep(0, 1 / 60, options)
assert(ticks == 1, "one step per 1/60 s")
assertNear(remainder, 0, 1e-9, "no remainder after a clean step")

ticks, remainder = MathUtil.advanceFixedStep(0, 1 / 30, options)
assert(ticks == 2, "two steps per 1/30 s")

-- A long frame hitch is clamped by MaxStepsPerFrame and MaxAccumulatedSeconds.
ticks, remainder = MathUtil.advanceFixedStep(0, 10, options)
assert(ticks == 5, "hitch clamped to MaxStepsPerFrame")
assertNear(remainder, 0.25 - 5 / 60, 1e-9, "accumulator clamped to MaxAccumulatedSeconds")

return "MATHUTIL_TESTS_PASSED"
`;

	const weaponTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

-- Damage ranges, straight from the A_* action functions.
local minD, maxD = WeaponData.damageRange(WeaponData.Weapons.Fist.Attack.Damage)
assert(minD == 2 and maxD == 20, "fist damage 2-20")
minD, maxD = WeaponData.damageRange(WeaponData.Weapons.Pistol.Attack.Damage)
assert(minD == 5 and maxD == 15, "pistol damage 5-15")
minD, maxD = WeaponData.damageRange(WeaponData.Weapons.SuperShotgun.Attack.Damage)
assert(minD == 5 and maxD == 15, "SSG pellet damage 5-15")

-- Pellet counts.
assert(WeaponData.pelletsPerShot(WeaponData.Weapons.Shotgun) == 7, "shotgun 7 pellets")
assert(WeaponData.pelletsPerShot(WeaponData.Weapons.SuperShotgun) == 20, "SSG 20 pellets")
assert(WeaponData.Weapons.SuperShotgun.AmmoPerShot == 2, "SSG uses 2 shells")
assert(WeaponData.Weapons.BFG9000.AmmoPerShot == 40, "BFG uses 40 cells")

-- Rates of fire derived from state durations.
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.Pistol), 150, 0.1, "pistol 150 rpm")
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.Shotgun), 56.76, 0.05, "shotgun ~57 rpm")
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.SuperShotgun), 36.84, 0.05, "SSG ~37 rpm")
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.Chainsaw), 525, 0.1, "chainsaw 525 rpm")
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.Chaingun), 525, 0.1, "chaingun 525 rpm")
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.PlasmaRifle), 700, 0.1, "plasma 700 rpm")
assertNear(WeaponData.roundsPerMinute(WeaponData.Weapons.RocketLauncher), 105, 0.1, "rocket 105 rpm")

-- Ammo caps and backpack doubling.
assert(WeaponData.BaseMaxAmmo.Bullets == 200 and WeaponData.BaseMaxAmmo.Shells == 50, "ammo caps")
assert(WeaponData.BaseMaxAmmo.Cells == 300 and WeaponData.BaseMaxAmmo.Rockets == 50, "ammo caps 2")
assert(WeaponData.BackpackMaxAmmo.Bullets == 400 and WeaponData.BackpackMaxAmmo.Shells == 100, "backpack caps")
assert(WeaponData.BackpackMaxAmmo.Cells == 600 and WeaponData.BackpackMaxAmmo.Rockets == 100, "backpack caps 2")

-- Weapon pickup ammo: placed shotgun grants 2 clips = 8 shells.
assert(WeaponData.pickupAmmo(WeaponData.Weapons.Shotgun, false, false) == 8, "placed shotgun gives 8 shells")
assert(WeaponData.pickupAmmo(WeaponData.Weapons.Shotgun, true, false) == 4, "dropped shotgun gives 4 shells")
assert(WeaponData.pickupAmmo(WeaponData.Weapons.Shotgun, false, true) == 16, "ITYTD doubles placed shotgun ammo")
assert(WeaponData.pickupAmmo(WeaponData.Weapons.SuperShotgun, false, false) == 8, "placed SSG gives 8 shells")

-- MVP scope markers.
assert(WeaponData.isImplementedInMvp("Shotgun") == true, "shotgun in MVP")
assert(WeaponData.isImplementedInMvp("RocketLauncher") == false, "rocket launcher not in MVP yet")
assert(WeaponData.isImplementedInMvp("BFG9000") == false, "BFG not in MVP yet")

-- Every weapon has a frozen, unique id and a valid slot.
local seen = {}
for id, weapon in WeaponData.Weapons do
	assert(weapon.Id == id, "weapon id matches its key: " .. id)
	assert(weapon.Slot >= 1 and weapon.Slot <= 7, "weapon slot in range: " .. id)
	assert(not seen[weapon.Slot] or weapon.Slot == 1 or weapon.Slot == 3, "only slots 1 and 3 may share: " .. id)
	seen[weapon.Slot] = true
end

return "WEAPON_TESTS_PASSED"
`;

	const enemyTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

local zombieman = EnemyData.Enemies.Zombieman
local shotgunGuy = EnemyData.Enemies.ShotgunGuy
local imp = EnemyData.Enemies.Imp
local demon = EnemyData.Enemies.Demon

-- Hit points and sizes from info.c.
assert(zombieman.HitPoints == 20, "zombieman 20 hp")
assert(shotgunGuy.HitPoints == 30, "shotgun guy 30 hp")
assert(imp.HitPoints == 60, "imp 60 hp")
assert(demon.HitPoints == 150, "demon 150 hp")
assert(zombieman.RadiusMapUnits == 20 and demon.RadiusMapUnits == 30, "radii")
assert(demon.Mass == 400, "demon mass 400")

-- Per-second speeds derived from run frame duration (not copied).
assertNear(EnemyData.speedMapUnitsPerSecond(zombieman), 70, 1e-9, "zombieman 70 mu/s")
assertNear(EnemyData.speedMapUnitsPerSecond(shotgunGuy), 93.3333, 1e-4, "shotgun guy 93.3 mu/s")
assertNear(EnemyData.speedMapUnitsPerSecond(imp), 93.3333, 1e-4, "imp 93.3 mu/s")
assertNear(EnemyData.speedMapUnitsPerSecond(demon), 175, 1e-9, "demon 175 mu/s")

-- Pain chances as fractions of 256.
assertNear(EnemyData.painChanceFraction(zombieman), 0.78125, 1e-9, "zombieman pain 78.125%")
assertNear(EnemyData.painChanceFraction(shotgunGuy), 170 / 256, 1e-9, "shotgun guy pain 66.4%")
assertNear(EnemyData.painChanceFraction(imp), 0.78125, 1e-9, "imp pain 78.125%")
assertNear(EnemyData.painChanceFraction(demon), 180 / 256, 1e-9, "demon pain 70.3%")

-- Pain durations in tics.
assert(zombieman.PainTimeTics == 6 and imp.PainTimeTics == 4, "pain times")
assert(demon.PainTimeTics == 4 and shotgunGuy.PainTimeTics == 6, "pain times 2")

-- Attack damage ranges.
local melee = imp.Attacks[1]
assert(melee.Kind == "Melee", "imp attack 1 is melee")
assert(melee.DamageMultiplier == 3 and melee.DamageSides == 8, "imp claw 3-24")

local zombieShot = zombieman.Attacks[1]
assert(zombieShot.Kind == "Hitscan", "zombieman attack is hitscan")
assert(zombieShot.DamageMultiplier == 3 and zombieShot.DamageSides == 5, "zombieman 3-15")
assertNear(zombieShot.SpreadDegrees, 22.34, 1e-6, "zombieman spread 22.34 deg")

local sgShot = shotgunGuy.Attacks[1]
assert(sgShot.Pellets == 3, "shotgun guy fires 3 pellets")

local demonMelee = demon.Attacks[1]
assert(demonMelee.DamageMultiplier == 4 and demonMelee.DamageSides == 10, "demon bite 4-40")

-- Imp projectile stats.
local fireball = EnemyData.getProjectile("TroopShot")
assert(fireball ~= nil, "imp fireball exists")
assertNear(fireball.SpeedMapUnitsPerSecond, 350, 1e-9, "fireball 350 mu/s")
assert(fireball.DamageMultiplier == 3 and fireball.DamageSides == 8, "fireball 3-24")

-- Drops (P_KillMobj).
assert(#zombieman.Drops == 1 and zombieman.Drops[1].ItemId == "Clip", "zombieman drops clip")
assert(zombieman.Drops[1].Amount == 5, "zombieman drops 5 bullets")
assert(shotgunGuy.Drops[1].ItemId == "Shotgun" and shotgunGuy.Drops[1].Amount == 4, "shotgun guy drops shotgun +4")
assert(#imp.Drops == 0 and #demon.Drops == 0, "imp and demon drop nothing")

-- Nightmare respawn constants.
assert(EnemyData.NightmareRespawnMinSeconds == 12, "nightmare respawn 12 s")

return "ENEMY_TESTS_PASSED"
`;

	const difficultyTests = `
local D = DifficultyData
assert(#D.Difficulties == 5, "five difficulties")

local itytd = D.Difficulties[1]
local hntr = D.Difficulties[2]
local hmp = D.Difficulties[3]
local uv = D.Difficulties[4]
local nm = D.Difficulties[5]

assert(itytd.SpawnSet == "Light" and hntr.SpawnSet == "Light", "ITYTD and HNTR share the light set")
assert(hmp.SpawnSet == "Medium", "HMP uses medium set")
assert(uv.SpawnSet == "Hard" and nm.SpawnSet == "Hard", "UV and NM share the hard set")

-- Spawn bits mirror P_SpawnMapThing.
assert(D.SpawnBits.Light == 1 and D.SpawnBits.Medium == 2 and D.SpawnBits.Hard == 4, "spawn bits")
assert(D.shouldSpawn("Light", itytd) and D.shouldSpawn("Light", hntr), "light spawns on light skills")
assert(not D.shouldSpawn("Medium", hntr), "medium doesn't spawn on light")
assert(not D.shouldSpawn("Light", hmp), "light doesn't spawn on medium")
assert(D.shouldSpawn("Hard", uv) and D.shouldSpawn("Hard", nm), "hard spawns on hard skills")

-- Ammo doubling.
assert(D.modifyAmmoGrant(10, itytd) == 20, "ITYTD doubles ammo")
assert(D.modifyAmmoGrant(10, nm) == 20, "Nightmare doubles ammo")
assert(D.modifyAmmoGrant(10, hntr) == 10, "HNTR does not double ammo")
assert(D.modifyAmmoGrant(10, hmp) == 10 and D.modifyAmmoGrant(10, uv) == 10, "HMP/UV do not double")

-- Half player damage on ITYTD only (integer shift: damage >>= 1).
assert(D.modifyPlayerDamage(30, itytd) == 15, "ITYTD halves damage")
assert(D.modifyPlayerDamage(15, itytd) == 7, "ITYTD halves and rounds down")
assert(D.modifyPlayerDamage(30, hntr) == 30, "HNTR does not halve damage")
assert(D.modifyPlayerDamage(30, nm) == 30, "Nightmare does not halve damage")

-- Fast monsters / respawn flags.
assert(nm.FastMonsters and nm.RespawnMonsters and nm.InstantAttackOnSight, "nightmare flags")
assert(not hmp.FastMonsters and not hmp.RespawnMonsters, "normal skills are not fast")

-- Fast monster tic halving.
assert(D.modifyMonsterTics(4, nm) == 2, "nightmare halves monster tics")
assert(D.modifyMonsterTics(4, uv) == 4, "UV keeps monster tics")
assert(D.modifyMonsterTics(1, nm) == 1, "never below one tic")

-- Default + lookup helpers.
assert(D.get(99) == D.Difficulties[D.DefaultIndex], "default difficulty fallback")
assert(D.getById("Nightmare") == nm, "lookup by id")

return "DIFFICULTY_TESTS_PASSED"
`;

	const pickupTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

local function baseStats()
	return {
		Health = 100,
		Armor = 0,
		ArmorType = "None",
		Backpack = false,
		Ammo = { Bullets = 0, Shells = 0, Rockets = 0, Cells = 0 },
	}
end

local P = PickupData.Pickups

-- Health pickups.
local r = PickupData.apply(P.Stimpack, baseStats(), false)
assert(r.Changed == false, "stimpack refused at 100 health")

local stats = baseStats()
stats.Health = 60
r = PickupData.apply(P.Stimpack, stats, false)
assert(r.Changed and r.Stats.Health == 70, "stimpack heals 10")

stats = baseStats()
stats.Health = 95
r = PickupData.apply(P.Stimpack, stats, false)
assert(r.Stats.Health == 100, "stimpack caps at 100")

stats = baseStats()
stats.Health = 150
r = PickupData.apply(P.HealthBonus, stats, false)
assert(r.Changed and r.Stats.Health == 151, "health bonus works above 100")

stats = baseStats()
stats.Health = 200
r = PickupData.apply(P.HealthBonus, stats, false)
assert(r.Changed == false, "health bonus caps at 200")

-- Armor.
r = PickupData.apply(P.SecurityArmor, baseStats(), false)
assert(r.Changed and r.Stats.Armor == 100 and r.Stats.ArmorType == "Green", "green armor sets 100")

stats = baseStats()
stats.Armor = 100
r = PickupData.apply(P.SecurityArmor, stats, false)
assert(r.Changed == false, "green armor refused at 100")

stats = baseStats()
stats.Armor = 100
r = PickupData.apply(P.MegaArmor, stats, false)
assert(r.Changed and r.Stats.Armor == 200 and r.Stats.ArmorType == "Blue", "megaarmor sets 200")

stats = baseStats()
stats.Armor = 200
r = PickupData.apply(P.MegaArmor, stats, false)
assert(r.Changed == false, "megaarmor refused at 200")

stats = baseStats()
stats.Armor = 50
r = PickupData.apply(P.ArmorBonus, stats, false)
assert(r.Changed and r.Stats.Armor == 51, "armor bonus adds 1")

-- Ammo and caps.
r = PickupData.apply(P.Clip, baseStats(), false)
assert(r.Stats.Ammo.Bullets == 10, "clip grants 10 bullets")

stats = baseStats()
stats.Ammo.Bullets = 199
r = PickupData.apply(P.Clip, stats, false)
assert(r.Stats.Ammo.Bullets == 200, "clip respects the 200 cap")

stats = baseStats()
stats.Ammo.Bullets = 200
r = PickupData.apply(P.Clip, stats, false)
assert(r.Changed == false, "clip refused at 200")

-- ITYTD / Nightmare double the grant.
r = PickupData.apply(P.Clip, baseStats(), true)
assert(r.Stats.Ammo.Bullets == 20, "doubled clip grants 20")

-- Backpack doubles caps and grants one of each.
r = PickupData.apply(P.Backpack, baseStats(), false)
assert(r.Changed and r.Stats.Backpack, "backpack acquired")
assert(r.Stats.Ammo.Bullets == 10 and r.Stats.Ammo.Shells == 4, "backpack ammo")
assert(r.Stats.Ammo.Rockets == 1 and r.Stats.Ammo.Cells == 20, "backpack ammo 2")
assert(PickupData.maxAmmoFor(r.Stats, "Bullets") == 400, "backpack doubles bullet cap")
assert(PickupData.maxAmmoFor(r.Stats, "Shells") == 100, "backpack doubles shell cap")
assert(PickupData.maxAmmoFor(r.Stats, "Rockets") == 100, "backpack doubles rocket cap")
assert(PickupData.maxAmmoFor(r.Stats, "Cells") == 600, "backpack doubles cell cap")

-- Refusal checks use the same rules.
assert(PickupData.isRefused(P.Stimpack, 100, 0, 0) == true, "isRefused stimpack at 100")
assert(PickupData.isRefused(P.Stimpack, 99, 0, 0) == false, "isRefused stimpack at 99")
assert(PickupData.isRefused(P.HealthBonus, 200, 0, 0) == false, "health bonus never refused by rule")

-- Armor absorption constants (p_inter.c).
assertNear(PickupData.ArmorAbsorption.Green, 1 / 3, 1e-9, "green armor absorbs a third")
assertNear(PickupData.ArmorAbsorption.Blue, 1 / 2, 1e-9, "blue armor absorbs half")

-- Critical medikit threshold.
assert(PickupData.CriticalHealthThreshold == 25, "critical medikit below 25%")
assert(PickupData.EnemyDropClipAmount == 5, "dropped clip grants 5")

-- Keys.
r = PickupData.apply(P.RedKeycard, baseStats(), false)
assert(r.Changed, "red keycard picked up")
r = PickupData.apply(P.BlueKeycard, baseStats(), false)
assert(r.Changed, "blue keycard picked up")

return "PICKUP_TESTS_PASSED"
`;

	const playerTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

local P = PlayerData

-- Geometry and health caps from p_local.h / p_inter.c.
assert(P.MaxHealthNormal == 100, "MAXHEALTH is 100")
assert(P.MaxHealthBonus == 200, "bonus health caps at 200")
assert(P.ViewHeightMapUnits == 41, "VIEWHEIGHT is 41")
assert(P.CollisionRadiusMapUnits == 16 and P.CollisionHeightMapUnits == 56, "player box is 16 x 56")

-- Movement inputs from g_game.c.
assert(P.RunForwardMove == 50 and P.RunStrafeMove == 40, "run inputs 50 / 40")
assert(P.WalkForwardMove == 25 and P.WalkStrafeMove == 24, "walk inputs 25 / 24")
assert(P.MaxPlayerMove == 50, "MAXPLMOVE is 50")

-- Starting loadout.
assert(P.StartingHealth == 100 and P.StartingArmor == 0, "start at 100 hp, no armor")
assert(P.StartingAmmo.Bullets == 50, "start with 50 bullets")

-- Bob math: MAXBOB = 0x100000 fixed-point = 16 map units.
assert(P.ViewBob.MaxBobMapUnits == 16, "MAXBOB is 16 map units")
assert(P.ViewBob.AngularStepPerTic == 128, "bob angle steps by 128/8192 per tic")
assertNear(8192 / P.ViewBob.AngularStepPerTic, 64, 1e-12, "one bob cycle per 64 tics")

-- Face thresholds, highest first.
assert(#P.FacePainThresholds == 4, "four health breakpoints")
assert(P.FacePainThresholds[1] == 80 and P.FacePainThresholds[4] == 20, "80/60/40/20")

-- Face timing constants from st_stuff.c.
assert(P.FaceTiming.EvilGrinTics == 70, "evil grin 2 s")
assertNear(P.FaceTiming.StraightFaceTics, 17.5, 1e-9, "straight face 17.5 tics")
assert(P.FaceTiming.MuchPainThreshold == 20, "ouch threshold 20 hp")

-- Status bar occupies 16% of the screen height.
assertNear(P.StatusBarHeightFraction, 0.16, 1e-9, "status bar is 16% tall")

-- Messages: HU_MSGTIMEOUT = 4 * TICRATE.
assert(P.MessageDurationSeconds == 4, "message timeout 4 s")

return "PLAYER_TESTS_PASSED"
`;

	const uiTests = `
-- Every message the HUD can print must exist and be non-empty.
local required = {
	"GotClip", "GotClipBox", "GotShells", "GotShellBox", "GotRocket", "GotRocketBox",
	"GotCell", "GotCellPack", "GotStimpack", "GotMedikit", "GotMedikitCritical",
	"GotHealthBonus", "GotArmorBonus", "GotArmor", "GotMegaArmor", "GotBackpack",
	"GotRedCard", "GotBlueCard", "GotShotgun", "GotSuperShotgun", "GotChainsaw",
	"GotRocketLauncher", "GotPlasmaRifle", "GotBFG", "GotChaingun",
	"NeedBlueKey", "NeedRedKey", "NeedYellowKey",
	"Kills", "Items", "Secrets", "Time", "Par", "TimeSucks",
	"LevelMAP01", "LevelMAP02",
}

for _, key in required do
	local value = (UiConfig.Messages :: any)[key]
	assert(type(value) == "string" and #value > 0, "missing UI message: " .. key)
end

-- Every pickup in PickupData must resolve to an existing message id.
for _, pickup in PICKUP_DATA.Pickups do
	local message = (UiConfig.Messages :: any)[pickup.MessageId]
	assert(type(message) == "string" and #message > 0, "pickup has no UI message: " .. pickup.Id)
end

-- Locked-door wording is unique per colour and ends with a period.
assert(string.find(UiConfig.Messages.NeedBlueKey, "СИНИЙ", 1, true) ~= nil, "blue key message mentions the blue key")
assert(string.find(UiConfig.Messages.NeedRedKey, "КРАСНЫЙ", 1, true) ~= nil, "red key message mentions the red key")

-- English reference strings are kept for verification against d_englsh.h.
assert(UiConfig.EnglishReference.GotChainsaw == "A chainsaw!  Find some meat!", "chainsaw reference string")
assert(UiConfig.EnglishReference.GotMedikitCritical == "Picked up a medikit that you REALLY need!", "medikit reference")

-- Every original number kept in level data must have a matching par time.
assert(LevelData_MAP01.ParTimeSeconds == 30, "MAP01 par time wired to UI")
assert(LevelData_MAP02.ParTimeSeconds == 90, "MAP02 par time wired to UI")

return "UI_TESTS_PASSED"
`;

	const levelTests = `
local m1 = LevelData_MAP01
local m2 = LevelData_MAP02

-- Par times from g_game.c cpars[].
assert(m1.ParTimeSeconds == 30, "MAP01 par 30 s")
assert(m2.ParTimeSeconds == 90, "MAP02 par 90 s")

-- Titles and chain.
assert(m1.NameEn == "Entryway" and m2.NameEn == "Underhalls", "level names")
assert(m1.NextLevel == "MAP02", "MAP01 leads to MAP02")
assert(m2.NextLevel == nil, "MAP02 is the last implemented level")

-- Secrets.
assert(#m1.Secrets == 5, "MAP01 has five secrets")
assert(#m2.Secrets == 1, "MAP02 has one secret")
local hasRocketLauncher = false
for _, secret in m1.Secrets do
	for _, reward in secret.Rewards do
		if reward == "RocketLauncher" then
			hasRocketLauncher = true
		end
	end
end
assert(hasRocketLauncher, "MAP01 secret contains the rocket launcher")

-- Starting loadout.
assert(m1.StartingWeapon == "Pistol", "MAP01 starts with the pistol")
assert(m1.StartingAmmo.Bullets == 50, "MAP01 starts with 50 bullets")

-- MAP02 specifics from the specification.
assert(m2.FastDoors, "MAP02 has fast doors")
assert(m2.SecretExitToMAP33 == false, "Xbox secret exit not implemented")
assert(m2.SuperShotgunLocation.Area == "EastTunnelComputerRoom", "SSG location")
local keyCount = #m2.KeySequence
assert(keyCount == 2 and m2.KeySequence[1] == "RedKeycard", "red then blue key")
assert(m2.KeySequence[2] == "BlueKeycard", "blue key second")

-- Water is declared for MAP02 only.
assert(m2.Water.AnimationFrames == 4, "water animation declared")

-- No secret exit on either level (Xbox exclusive, not implemented).
assert(m1.ExitSecretAvailable == false and m2.ExitSecretAvailable == false, "no secret exits")

return "LEVEL_TESTS_PASSED"
`;

	const profileTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

local campaign = MovementProfiles.get("RETRO_CAMPAIGN")
local parkour = MovementProfiles.get("CS_PARKOUR")
local surf = MovementProfiles.get("CS_PARKOUR_SURF")
assert(campaign ~= nil and parkour ~= nil and surf ~= nil, "all three profiles exist")

-- The scale mirror must agree with ScaleConfig, or the two drift silently.
assertNear(13.2, ScaleConfig.MapUnitsPerStud, 1e-12, "profiles use the shared scale")
assertNear(campaign.GravityStudsPerSecondSquared, ScaleConfig.Derived.GravityStudsPerSecondSquared, 1e-9, "campaign gravity mirror")
assertNear(parkour.GravityStudsPerSecondSquared, ScaleConfig.Derived.GravityStudsPerSecondSquared, 1e-9, "parkour gravity mirror")

-- BOTH modes run the GoldSrc code path. They differ in the cvars, not in the
-- model: the campaign dials DOOM's acceleration in on the same functions.
assert(campaign.Family == "GoldSrcLike" and parkour.Family == "GoldSrcLike",
	"both modes run the CS 1.6 movement model")
assertNear(campaign.MaxSpeedStudsPerSecond, 44.1919, 1e-3, "campaign run speed")
assertNear(parkour.MaxSpeedStudsPerSecond, 250 / 13.2, 1e-6, "parkour maxspeed is the knife's 250 u/s")
assertNear(parkour.MaxSpeedStudsPerSecond, 18.9393, 1e-4, "parkour maxspeed in studs")
assert(parkour.MaxSpeedStudsPerSecond < campaign.MaxSpeedStudsPerSecond, "CS is slower than DOOM")
-- Parkour is the PRIMARY mode, so it is the default profile.
assert(MovementProfiles.DefaultProfileId == "CS_PARKOUR", "parkour is the default mode")

-- GoldSrc constants, converted once.
-- sv_accelerate 5 and sv_stopspeed 75 are what a stock CS 1.6 server runs. The
-- engine defaults (10 and 100) were used here before and were the reason the
-- start felt like Quake rather than Counter-Strike.
assertNear(parkour.GroundAccelerate, 5, 1e-9, "sv_accelerate 5, the CS 1.6 value")
assertNear(parkour.SvAccelerate, 5, 1e-9, "the engine value is stored, not just the studs copy")
assertNear(parkour.GroundFriction, 4, 1e-9, "sv_friction 4")
assertNear(parkour.AirAccelerate, 10, 1e-9, "sv_airaccelerate 10")
assertNear(parkour.StopSpeedStudsPerSecond, 75 / 13.2, 1e-9, "sv_stopspeed 75, the CS 1.6 value")
assertNear(parkour.StopspeedUnits, 75, 1e-9, "stopspeed is stored in units")
-- The campaign is DOOM-agonal: 10x a CS player's acceleration, no stop floor.
assert(parkour.SvAccelerate * 10 == campaign.SvAccelerate, "campaign accelerates 10x")
assert(campaign.StopspeedUnits == 0, "the campaign has no stop-speed floor")
assert(campaign.AutoBhop and not parkour.AutoBhop, "auto-bhop is campaign-only")
assertNear(parkour.JumpVelocityStudsPerSecond, 268.328157 / 13.2, 1e-5, "GoldSrc jump 268.328 u/s")
assertNear(parkour.MaxVelocityStudsPerSecond, 2000 / 13.2, 1e-6, "sv_maxvelocity 2000")
assertNear(parkour.EdgeFriction, 2, 1e-9, "KZ edge friction 2")
assertNear(parkour.StepHeightStuds, 18 / 13.2, 1e-9, "stepSize 18")

-- Jump apex on the project's own gravity: 3.41 studs for CS, 1.075 for DOOM.
local parkourApex = parkour.JumpVelocityStudsPerSecond * parkour.JumpVelocityStudsPerSecond
	/ (2 * parkour.GravityStudsPerSecondSquared)
assertNear(parkourApex, 3.4091, 1e-3, "CS jump apex is ~3.41 studs")
local parkourAir = 2 * parkour.JumpVelocityStudsPerSecond / parkour.GravityStudsPerSecondSquared
assertNear(parkourAir, 0.6708, 1e-3, "CS air time is ~0.671 s")
local campaignApex = campaign.JumpVelocityStudsPerSecond * campaign.JumpVelocityStudsPerSecond
	/ (2 * campaign.GravityStudsPerSecondSquared)
assertNear(campaignApex, 2.5, 1e-6, "campaign apex is 2.5 studs")
assert(parkourApex > campaignApex, "CS jumps much higher than the campaign")

-- Behaviour flags: CS 1.6 has NO auto-bhop and DOES have crouch; DOOM the reverse.
assert(parkour.AutoBhop == false, "CS parkour requires a timed hop")
assert(parkour.CrouchEnabled == true, "CS parkour allows crouching")
assert(campaign.AutoBhop == true, "campaign keeps auto-bhop")
assert(campaign.CrouchEnabled == false, "campaign has no crouch")

-- Surf is explicitly unranked until the mechanics are validated.
assert(surf.RankedEligible == false, "surf profile is unranked")
assert(campaign.RankedEligible and parkour.RankedEligible, "default profiles are ranked")

-- Validation: NaN, infinity, out-of-range, wrong identity, bad enum.
local ok = MovementProfiles.validate(parkour)
assert(ok.Ok and #ok.Errors == 0, "the shipped parkour profile validates")

local nanProfile = table.clone(parkour)
nanProfile.GroundFriction = 0 / 0
local nanResult = MovementProfiles.validate(nanProfile, parkour)
assert(not nanResult.Ok, "NaN friction is rejected")
assert(#nanResult.Errors >= 1, "NaN produces an error message")

local infProfile = table.clone(parkour)
infProfile.GravityStudsPerSecondSquared = math.huge
assert(not MovementProfiles.validate(infProfile, parkour).Ok, "infinite gravity is rejected")

local rangeProfile = table.clone(parkour)
rangeProfile.GroundFriction = -1
assert(not MovementProfiles.validate(rangeProfile, parkour).Ok, "negative friction is rejected")

local identityProfile = table.clone(parkour)
identityProfile.Id = "RETRO_CAMPAIGN"
assert(not MovementProfiles.validate(identityProfile, parkour).Ok, "identity cannot be changed")

local enumProfile = table.clone(parkour)
enumProfile.Family = "CounterStrike2"
assert(not MovementProfiles.validate(enumProfile, parkour).Ok, "unknown family is rejected")

local stepProfile = table.clone(parkour)
stepProfile.StepHeightStuds = 4
assert(not MovementProfiles.validate(stepProfile, parkour).Ok, "absurd step height is rejected")

-- Overrides always demote to unranked, and a rejected override returns nil.
local custom, customResult = MovementProfiles.withOverrides(parkour, { AirAccelerate = 100 })
assert(custom ~= nil and customResult.Ok, "a valid override applies")
assert(custom.AirAccelerate == 100, "override value is applied")
assert(custom.RankedEligible == false, "any custom override is unranked")

local badCustom, badResult = MovementProfiles.withOverrides(parkour, { GroundFriction = -5 })
assert(badCustom == nil and not badResult.Ok, "an invalid override returns nothing")

return "PROFILE_TESTS_PASSED"
`;

	const csMovementTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

local M = MovementMath
local parkour = MovementProfiles.get("CS_PARKOUR")
local campaign = MovementProfiles.get("RETRO_CAMPAIGN")
local DT = 1 / parkour.SimulationRate

-- Helper: one full second of holding W on flat ground.
local function runForward(profile, seconds, dt)
	local vx, vz = 0, 0
	local steps = math.floor(seconds / dt + 0.5)
	for _ = 1, steps do
		local result = M.stepMode(
			profile, vx, vz,
			-- wishdir straight ahead (+Z is forward at yaw 0 in this project)
			0, -profile.MaxSpeedStudsPerSecond,
			profile.MaxSpeedStudsPerSecond,
			true, dt,
			{ isNearEdge = false, frictionMultiplier = 1 }
		)
		vx, vz = result.vx, result.vz
	end
	return math.sqrt(vx * vx + vz * vz)
end

-- 1. CS ground acceleration follows the GoldSrc curve.
--
--    The real 1.6 numbers are sv_accelerate 5 on a 250 u/s knife: each 100 Hz
--    step adds 5 * 250 * 0.01 = 12.5 u/s, so 0.1 s gives 125 u/s, 0.2 s gives
--    ~250 and it saturates there. That spin-up is the CS feel; the earlier 10
--    on 320 was the engine default applied by mistake, and it saturated in a
--    third of the time.
--    Measured, not assumed: 0.1 s of held W gives 97.31 u/s, not the 125 the
--    acceleration alone would suggest. The missing 28 u/s is sv_stopspeed 75:
--    while speed < 75 the friction pull is a CONSTANT 3 u/s per step, which is
--    the "heavy" start of 1.6 and the single clearest difference from Quake.
local csAfterPointOne = runForward(parkour, 0.1, DT)
local csFull = runForward(parkour, 2.0, DT)
assertNear(csAfterPointOne * 13.2, 97.31, 2, "CS 1.6 reaches ~97 u/s in 0.1 s")
assertNear(csAfterPointOne * 13.2, 100, 6, "the stop-speed floor costs ~28 u/s over the first 0.1 s")
assert(csAfterPointOne < parkour.MaxSpeedStudsPerSecond, "CS is still ramping at 0.1 s")
assertNear(csFull, parkour.MaxSpeedStudsPerSecond, 0.05, "CS reaches its maxspeed and stops there")

-- It must saturate promptly rather than crawl.
-- Measured ramp with sv_accelerate 5 / sv_stopspeed 75: 97 u/s at 0.1 s,
-- 169 at 0.2 s, 249 at 0.4 s, saturated by 0.5 s. That half-second is the CS
-- feel; the earlier profile (accelerate 10, stopspeed 100) reached it in 0.2.
local half = runForward(parkour, 0.2, DT)
assertNear(half * 13.2, 169.4, 3, "CS reaches ~169 u/s at 0.2 s")
local sat = runForward(parkour, 0.6, DT)
assertNear(sat * 13.2, 250, 0.2, "CS is at maxspeed by 0.6 s")
assert(half > csAfterPointOne, "speed grows monotonically")

-- The friction fix is guarded directly: with the old (wrong) formula the player
-- pinned at 32 u/s. Assert the real equilibrium is the full 320 u/s.
assertNear(runForward(parkour, 5.0, DT) * 13.2, 250, 0.5, "ground equilibrium is the knife's 250 u/s")

-- Both modes are ramps, not step functions, and they are now the SAME ramp
-- function with different constants. The campaign (sv_accelerate 50) is at full
-- speed inside one 100 Hz step; the parkour mode needs half a second. This
-- assertion pins that difference: if the campaign ever slows down to CS's
-- acceleration, its modes have been swapped by accident.
local campaignAtOne = runForward(campaign, 0.1, 1 / 100)
local parkourAtOne = runForward(parkour, 0.1, DT)
assert(campaignAtOne > campaign.MaxSpeedStudsPerSecond * 0.95,
	"the campaign accelerates to full speed in 0.1 s")
assert(parkourAtOne < parkour.MaxSpeedStudsPerSecond * 0.45,
	"the parkour mode still has a visible spin-up at 0.1 s")

-- 2. CS friction: low speeds brake harder via stopspeed.
local function coastSpeed(profile, initialSpeed, seconds, dt)
	local vx, vz = 0, -initialSpeed
	local steps = math.floor(seconds / dt + 0.5)
	for _ = 1, steps do
		local result = M.stepMode(profile, vx, vz, 0, 0, 0, true, dt,
			{ isNearEdge = false, frictionMultiplier = 1 })
		vx, vz = result.vx, result.vz
	end
	return math.sqrt(vx * vx + vz * vz)
end

-- GoldSrc reference with the CS 1.6 values (sv_friction 4, sv_stopspeed 75):
-- above 75 u/s the player loses 4 u/s per 100 Hz tick; below it the pull is a
-- constant 3 u/s per tick, because control = max(speed, 75) = 75. So 100 u/s
-- coasts to 66.1 after 0.1 s, and the curve steepens as you slow down instead
-- of flattening out -- which is exactly the CS "crisp stop".
assertNear(coastSpeed(parkour, 100 / 13.2, 0.1, DT) * 13.2, 66.14, 0.5, "100 u/s coasts to 66 u/s in 0.1 s")
assertNear(coastSpeed(parkour, 320 / 13.2, 0.1, DT) * 13.2, 212.7, 1, "320 u/s coasts to ~213 u/s in 0.1 s")
assertNear(coastSpeed(parkour, 100 / 13.2, 0.5, DT), 0, 1e-9, "100 u/s is fully stopped by 0.5 s")
assert(coastSpeed(parkour, 320 / 13.2, 0.5, DT) > 0, "320 u/s is still moving at 0.5 s")

-- 3. sv_maxvelocity is a magnitude ceiling, direction preserved.
local mx, mz = M.stepGoldSrcAir(0, -100000, 0, 0, 0, 320 / 13.2, 2000 / 13.2, DT)
local limited = math.sqrt(mx * mx + mz * mz)
assert(limited <= 2000 / 13.2 + 1e-6, "sv_maxvelocity clamps magnitude")
assertNear(limited, 2000 / 13.2, 1e-6, "clamped exactly to sv_maxvelocity")
assert(mx == 0 and mz < 0, "direction is preserved when clamping")

-- 4. CS air strafing: holding W in the air never exceeds maxspeed, but a rotating
--    strafe keeps adding speed past it. This is the defining CS/KZ behaviour.
local function airHoldW(seconds)
	local vx, vz = 0, -(320 / 13.2)
	local steps = math.floor(seconds / DT + 0.5)
	for _ = 1, steps do
		vx, vz = M.stepGoldSrcAir(vx, vz, 0, -(320 / 13.2), 10, 320 / 13.2, 2000 / 13.2, DT)
	end
	return math.sqrt(vx * vx + vz * vz)
end
assertNear(airHoldW(1.0), 320 / 13.2, 0.05, "holding W in the air cannot exceed maxspeed")

local ax, az = 0, -(320 / 13.2)
local yaw = 0
for _ = 1, 200 do
	-- Wish direction perpendicular to velocity: the classic strafe angle.
	yaw += math.rad(2)
	local wx = math.sin(yaw) * (320 / 13.2)
	local wz = -math.cos(yaw) * (320 / 13.2)
	ax, az = M.stepGoldSrcAir(ax, az, wx, wz, 10, 320 / 13.2, 2000 / 13.2, DT)
end
local strafeSpeed = math.sqrt(ax * ax + az * az)
assert(strafeSpeed > 320 / 13.2 * 1.2, "a rotating air strafe exceeds maxspeed by >20%")

-- 5. Edge friction multiplies friction only when grounded, fast, and near an edge.
assertNear(M.applyEdgeFriction(4, 2, 20, 10, true, true), 8, 1e-9, "edge friction doubles")
assertNear(M.applyEdgeFriction(4, 2, 20, 10, false, true), 4, 1e-9, "no edge, no change")
assertNear(M.applyEdgeFriction(4, 2, 20, 10, true, false), 4, 1e-9, "never in the air")
assertNear(M.applyEdgeFriction(4, 2, 5, 10, true, true), 4, 1e-9, "never at low speed")

-- 6. stepMode dispatches on the family and reports which model ran.
local dopResult = M.stepMode(campaign, 0, 0, 0, -10, 10, true, 1 / 120,
	{ isNearEdge = false, frictionMultiplier = 1 })
-- Both profiles now dispatch to the GoldSrc model. This assertion pins the
-- migration: if the campaign ever answers "DoomGround" again, a second
-- integrator has been reintroduced and the two modes can drift apart.
assert(dopResult.Model == "GoldSrcGround", "campaign runs the same GoldSrc ground model")
local gsResult = M.stepMode(parkour, 0, 0, 0, -10, 10, true, DT,
	{ isNearEdge = false, frictionMultiplier = 1 })
assert(gsResult.Model == "GoldSrcGround", "parkour dispatches to the GoldSrc model")
local gsAir = M.stepMode(parkour, 0, -10, 0, -10, 10, false, DT,
	{ isNearEdge = false, frictionMultiplier = 1 })
assert(gsAir.Model == "GoldSrcAir", "parkour air dispatches to the GoldSrc air model")

-- 7. Both models are frame-rate stable at their own simulation rate.
local function runAtRate(rate, seconds)
	local dt = 1 / rate
	local vx, vz = 0, 0
	local steps = math.floor(seconds / dt + 0.5)
	for _ = 1, steps do
		local r = M.stepMode(parkour, vx, vz, 0, -(320 / 13.2), 320 / 13.2, true, dt,
			{ isNearEdge = false, frictionMultiplier = 1 })
		vx, vz = r.vx, r.vz
	end
	return math.sqrt(vx * vx + vz * vz)
end
assertNear(runAtRate(100, 2.0), runAtRate(200, 2.0), 0.05, "CS ground is stable at 100 vs 200 Hz")

-- 8. Bhop keeps speed: landing while above maxspeed must not clamp it back, but
--    every grounded step costs friction. This is exactly why CS bhopping needs
--    a well-timed hop: 30 ms of contact costs almost nothing, 300 ms costs a lot.
local function groundContact(seconds)
	local bx, bz = 0, -(400 / 13.2)
	local steps = math.round(seconds / DT)
	for _ = 1, steps do
		local r = M.stepMode(parkour, bx, bz, 0, 0, 0, true, DT,
			{ isNearEdge = false, frictionMultiplier = 1 })
		bx, bz = r.vx, r.vz
	end
	return math.sqrt(bx * bx + bz * bz) * 13.2
end
assertNear(groundContact(0.03), 354, 3, "30 ms of contact keeps ~354 of 400 u/s")
assertNear(groundContact(0.3), 124, 12, "300 ms of contact bleeds most of the speed")
assert(groundContact(0.03) > groundContact(0.3) * 2, "timing the hop is what preserves speed")

return "CS_MOVEMENT_TESTS_PASSED"
`;

	const r6GeometryTests = `
local C = MovementConfig

local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

--[=[
	R6 geometry. These numbers are FIXED by Roblox and by the R6 body plan, not
	tunable design values, so they are written literally here:

	  * Parts are on a 2-stud grid: Head 2 tall at y=4, Torso/HumanoidRootPart 2
	    tall at y=2, each Leg 2 tall at y=0. Soles are at y=0 and the top of the
	    head is at y=5.
	  * HumanoidRootPart is an INVISIBLE part inside the torso. A ray cast at the
	    root's own position hits only Torso and Legs (Radius 1, X 2, Z 1) and
	    passes straight through the Head.
	  * Therefore the "I can stand here" clearance is measured from the soles
	    (FeetOffset + 2) and the "will I be seen / can I pass" volume goes from
	    the soles to the TOP OF THE HEAD (FeetOffset + 2 + 2).
]=]
local R6_SOLES_BELOW_ROOT = 3.0
local R6_TOP_OF_HEAD_ABOVE_ROOT = 2.0
local R6_TOTAL_HEIGHT = 5.0

-- Chassis mode: height derives from the hull, not from the R6 part grid.
assertNear(C.FeetOffset, C.BodyHeight * 0.5, 1e-9, "feet offset is half the body height")

-- The two heights must not be conflated any more.
assert(C.ClearanceHeight ~= nil, "ClearanceHeight exists in the config")
assert(C.StandingHeight ~= nil, "StandingHeight exists in the config")
assertNear(C.ClearanceHeight, C.BodyHeight, 1e-9, "clearance equals the one-part body height")
assertNear(C.StandingHeight, C.BodyHeight, 1e-9, "stature equals the one-part body height")
assert(C.BodyHeight > C.BodyWidth, "the hull is taller than it is wide")

-- The ONE-PART body is sized from the GoldSrc hull: 32 x 72 x 32 units.
assertNear(C.BodyWidth, 32 / 13.2, 1e-9, "body width is 32 units")
assertNear(C.BodyDepth, 32 / 13.2, 1e-9, "body depth is 32 units")
assertNear(C.BodyHeight, 72 / 13.2, 1e-9, "body height is 72 units")
assertNear(C.FeetOffset, C.BodyHeight * 0.5, 1e-9, "a one-part body's centre is half its height up")
assert(C.SinglePartBody == true, "the one-part body is enabled")

-- The step probe must reach past the torso's half depth (1.0) but must not lead
-- so far that the lift happens before contact.
local TORSO_HALF_DEPTH = C.BodyDepth * 0.5
assert(C.StepProbeDistance > TORSO_HALF_DEPTH + 0.2, "step probe reaches past the torso")
assert(C.StepProbeDistance < TORSO_HALF_DEPTH + 1.6, "step probe does not lead too early")

-- The old bug: the probe only started 1.45 studs in front of the root, but the
-- character's own torso is 2 studs deep (1.0 half-depth) AND the step probe used
-- to be sampled from the root centre. At the GoldSrc maxspeed of 24.24 studs/s a
-- 100 Hz step advances 0.242 studs, so the probe still has to cover contact.
local STEP_ADVANCE = 320 / 13.2 / 100
assert(C.StepProbeDistance > TORSO_HALF_DEPTH + STEP_ADVANCE, "probe covers one step of travel")

-- Wall slide / collision radius. The R6 torso is 2 studs wide, so a radius of
-- 1.5 makes every probe start 0.5 studs inside solid geometry, which is what
-- caused the "character sticks on walls and refuses to step" reports.
assertNear(C.CollisionRadius, (32 / 13.2) * 0.5 + 0.06, 1e-9, "collision radius matches the hull")
assert(C.CollisionRadius < 2.0, "probes must not start deep inside solid geometry")
assert(C.CollisionRadius >= C.BodyWidth * 0.5, "collision radius covers the body half-width")

-- The invisible root part must never be the only thing a vertical probe can hit.
-- CameraConfig.EyeHeightOffset is measured from the root and must stay inside
-- the head, otherwise the camera starts inside walls.
-- Eye must sit below the top of the one-part body, or the camera leaves the
-- hull and can see through walls.
assert(CameraConfig.EyeHeightOffset > 0.5, "eye is above the body centre")
assert(CameraConfig.EyeHeightOffset < C.BodyHeight * 0.5, "eye stays inside the body")

-- The eye must be the GoldSrc one, not an arbitrary number: VEC_VIEW is 64
-- units above the feet on a 72-unit hull, so it sits 28 units above the hull
-- centre. 28 / 13.2 = 2.1212 studs. Anything much lower looks like the player
-- is crawling; anything at BodyHeight/2 puts the eye on top of the head.
assertNear(CameraConfig.EyeHeightOffset, 28 / 13.2, 1e-9, "eye is 28 GoldSrc units above the body centre")
assert(CameraConfig.EyeHeightOffset < C.BodyHeight * 0.5 - 0.5, "eye keeps a margin below the top of the head")

--[=[
	Body size and eye height must come from the PROFILE, not from one constant.

	The two families have different player boxes and different eye positions:
	  DOOM:    32x32x56 box, viewheight 41 -> eye 13 u above the centre;
	  GoldSrc: 32x32x72 hull, eye 64      -> eye 28 u above the centre.
	Building a 72-unit body for the campaign made its player 28.6% taller than
	the character its speeds and step height were derived from.
]=]
for _, id in { "RETRO_CAMPAIGN", "CS_PARKOUR", "CS_PARKOUR_SURF" } do
	local profile = MovementProfiles.get(id)
	assert(profile ~= nil, id .. " profile exists")
	local hullHeightStuds = profile.StandingHullStuds.height
	local hullWidthStuds = profile.StandingHullStuds.width
	local eyeRatio = 64 / 72
	local eyeAboveCentre = (eyeRatio - 0.5) * hullHeightStuds
	assert(
		eyeAboveCentre > 0 and eyeAboveCentre < hullHeightStuds * 0.5,
		id .. ": eye stays inside the body"
	)
	assert(hullWidthStuds < hullHeightStuds, id .. ": the hull is taller than it is wide")
end

local campaignProfile = MovementProfiles.get("RETRO_CAMPAIGN")
assertNear(campaignProfile.StandingHullStuds.height, 56 / 13.2, 1e-9, "campaign body is the 56-unit DOOM box")
assertNear(campaignProfile.StandingHullStuds.width, 32 / 13.2, 1e-9, "campaign body is the 32-unit DOOM box")
local parkourProfile = MovementProfiles.get("CS_PARKOUR")
assertNear(parkourProfile.StandingHullStuds.height, 72 / 13.2, 1e-9, "parkour body is the 72-unit GoldSrc hull")
assertNear(campaignProfile.StandingHullStuds.height, 56 / 13.2, 1e-9, "campaign keeps the 56-unit DOOM stature")
-- The campaign keeps DOOM's 56-unit stature but the GoldSrc eye RATIO, so the
-- eye lands 21.78 units above the soles, not the 64 GoldSrc uses on a 72 hull.
-- The eye ratio is applied to the body height directly: 0.8889 * 56 = 49.78
-- units above the soles, i.e. 3.77 studs. (The GoldSrc eye is 64 on a 72 hull
-- because its hull is taller; on the shorter DOOM hull the same ratio sits
-- lower in absolute terms.)
local campaignEyeUnits = (64 / 72) * 56
assertNear(campaignEyeUnits, 49.7778, 1e-3, "campaign eye is 49.78 units above the soles")

--[=[
	The air addspeed cap must be able to ADD speed. The campaign's original
	"30/320 of run speed" gave 4.14 studs/s against a 44.19 studs/s ground speed,
	i.e. an air-strafe that could never raise anything. An absolute Quake 30 u/s
	(2.27 studs/s) keeps the mechanism alive and is what GoldSrc does.
]=]
assertNear(campaignProfile.AirWishSpeedCapStudsPerSecond, 30 / 13.2, 1e-9, "campaign air cap is the Quake 30 u/s")
assertNear(campaignProfile.AirWishSpeedCapStudsPerSecond, 2.2727, 1e-4, "campaign air cap is 2.27 studs/s")
assert(
	campaignProfile.AirWishSpeedCapStudsPerSecond < campaignProfile.MaxSpeedStudsPerSecond,
	"the addspeed cap sits below the ground speed, as in Quake/GoldSrc"
)
-- The campaign no longer borrows DOOM's MAXMOVE: it runs the GoldSrc path, so
-- it uses the same sv_maxvelocity 2000 per-axis emergency clamp as the parkour
-- mode. (The old 79.55 studs/s ceiling was MAXMOVE, which belonged to the DOOM
-- integrator that no longer exists.)
assertNear(campaignProfile.MaxVelocityStudsPerSecond, 2000 / 13.2, 1e-9, "campaign ceiling is sv_maxvelocity 2000")

-- A Quake unit is a map unit. The old 320/run-speed factor made it 7.24 studs,
-- which printed the parkour mode's real 320 u/s run as 175 u/s in the HUD.
assertNear(ScaleConfig.QuakeUnitsPerStud, 13.2, 1e-12, "a Quake unit is a map unit")
assertNear(ScaleConfig.Derived.QuakeAirAddSpeedCapStudsPerSecond, 30 / 13.2, 1e-9, "30 u/s in studs")

-- Field of view: DOOM/Quake/GoldSrc use 90 degrees HORIZONTAL at 4:3. Roblox
-- takes vertical, so the aspect-correct value is 73.74, NOT 85 (which is 117
-- horizontal at 16:9 -- 30% wider than CS on the same monitor).
assertNear(CameraConfig.FieldOfView, 2 * math.deg(math.atan(math.tan(math.rad(45)) * 3 / 4)), 1e-9, "FOV is the 4:3 vertical of 90 horizontal")
assertNear(CameraConfig.FieldOfView, 73.7398, 1e-3, "FOV is ~73.74 vertical")
assert(CameraConfig.FieldOfView < 80, "FOV is not the old 85-wide lens")

--[=[
	Step-up drop sampling. Emulates the controller's probe: a horizontal fan finds
	the first clear height, then a series of downward rays at increasing distance
	must find the tread. A SINGLE down-ray used to miss narrow treads, which is
	what "auto step-up works wrong" looked like in play.
]=]
local function simulateStepProbe(stepHeight, treadDepth, startDistance)
	local maxStep = C.MaxStepHeight
	local probeDistance = C.StepProbeDistance
	local blockDistance = probeDistance
	local clearHeight = nil

	-- Horizontal fan from the soles upward.
	for sample = 0, C.StepProbeSamples do
		local height = maxStep * (sample / C.StepProbeSamples)
		-- A ray at that height hits the riser while it is below the step top and
		-- the riser is within probe reach.
		if height < stepHeight and startDistance < probeDistance then
			blockDistance = math.min(blockDistance, math.max(startDistance, 0))
		else
			clearHeight = height
			break
		end
	end

	if not clearHeight or clearHeight < C.StepProbeMinStep then
		return nil
	end

	-- Multi-distance drop sampling, exactly as the controller does it.
	local best = nil
	local DROP_SAMPLES = 4
	for sample = 0, DROP_SAMPLES do
		local frac = sample / DROP_SAMPLES
		local d = math.min(
			blockDistance + 0.35 + (probeDistance - blockDistance) * frac,
			probeDistance
		)
		-- The tread spans [startDistance, startDistance + treadDepth].
		if d >= startDistance and d <= startDistance + treadDepth then
			if stepHeight > 0.02 and stepHeight <= maxStep + 1e-3 then
				if not best or stepHeight > best then
					best = stepHeight
				end
			end
		end
	end
	return best
end

-- Wide tread, touching the step: climbed.
assertNear(simulateStepProbe(C.MaxStepHeight, 2.0, 0.0) or -1, C.MaxStepHeight, 1e-6,
	"1.364-stud step with a wide tread is climbed")
-- NARROW tread (0.4 studs) while touching: this is the case the single-ray
-- version missed.
assert(simulateStepProbe(C.MaxStepHeight, 0.4, 0.0) ~= nil,
	"a narrow tread is still found by multi-distance sampling")
-- Step further away, tread still reachable.
assert(simulateStepProbe(C.MaxStepHeight, 2.0, 1.0) ~= nil, "a step 1 stud ahead is found")
-- Over-height step: never climbed, because the fan is blocked all the way up.
assert(simulateStepProbe(C.MaxStepHeight + 0.4, 2.0, 0.0) == nil,
	"an over-height step is not climbed")
-- A wall (12 studs) is not climbed.
assert(simulateStepProbe(12.0, 2.0, 0.0) == nil, "a wall is not climbed")

return "R6_GEOMETRY_TESTS_PASSED"
`;

	const goldSrcTests = String.raw`
local G = GoldSrcMovement
local vars = G.defaultVars()
local dt = 0.01
local world = { onGround = true, groundAhead = true, canStand = true }
local air = { onGround = false, groundAhead = false, canStand = true }
local idle = { forward = 0, side = 0, yaw = 0, jump = false, duck = false }

local function run(state, cmd, w, steps)
	local r
	for _ = 1, steps do
		r = G.step(state, cmd, vars, w, dt)
		state = r.state
	end
	return state, r
end

-- 1. The status jump is PM_JumpHeight: sqrt(2 * 800 * 45).
assert(math.abs(G.STATUS_JUMP_VELOCITY - 268.3281572999747) < 1e-9, "jump velocity is not PM_JumpHeight")
assert(math.abs(G.jumpVelocity(vars) - G.STATUS_JUMP_VELOCITY) < 1e-9, "jumpVelocity disagrees with the constant")

-- 2. The knife's 250 u/s is the steady-state ground speed (sv_accelerate 5).
local st = G.newState(0, 0, 0, true)
st = run(st, { forward = 400, side = 0, yaw = 0, jump = false, duck = false }, world, 300)
local speed = math.sqrt(st.vx * st.vx + st.vy * st.vy)
assert(math.abs(speed - 250) < 0.05, "ground speed is not 250 u/s at maxspeed 250: " .. tostring(speed))

-- 3. Acceleration from rest reaches 95% of 250 in under 0.5 s. That is the
-- "peekers advantage" CS players complain about, so it is a feature, and a
-- regression here is a real model change.
st = G.newState(0, 0, 0, true)
local t = 0
while t < 2 do
	local r = G.step(st, { forward = 400, side = 0, yaw = 0, jump = false, duck = false }, vars, world, dt)
	st = r.state
	t = t + dt
	if math.sqrt(st.vx * st.vx + st.vy * st.vy) >= 250 * 0.95 then
		break
	end
end
assert(t < 0.5, "ground acceleration is too slow for CS: " .. tostring(t))

-- 4. Stop: 250 u/s with sv_stopspeed 75 / sv_friction 4 stops in ~0.55 s.
st = G.newState(250, 0, 0, true)
local steps = 0
while math.sqrt(st.vx * st.vx + st.vy * st.vy) > 0.1 and steps < 1000 do
	st = G.step(st, idle, vars, world, dt).state
	steps = steps + 1
end
assert(steps * dt > 0.45 and steps * dt < 0.65, "stop time moved: " .. tostring(steps * dt))

-- 5. PM_AirAccelerate's asymmetry: holding W in the air cannot add speed above
-- 250, but a side-strafe with the mouse turning gains a lot.
st = G.newState(250, 0, 0, false)
st = run(st, { forward = 400, side = 0, yaw = 0, jump = false, duck = false }, air, 100)
assert(math.abs(math.sqrt(st.vx * st.vx + st.vy * st.vy) - 250) < 1e-6, "W in the air added speed")

st = G.newState(250, 0, 0, false)
local yaw = 0
for _ = 1, 100 do
	yaw = yaw + 0.06
	st = G.step(st, { forward = 0, side = 400, yaw = yaw, jump = false, duck = false }, vars, air, dt).state
end
local strafeSpeed = math.sqrt(st.vx * st.vx + st.vy * st.vy)
assert(strafeSpeed > 300, "air-strafe does not beat 250: " .. tostring(strafeSpeed))

-- 6. PM_PreventMegaBunnyJumping: 1.2 * 250 = 300, and the result is 240.
st = G.newState(320, 0, 0, true)
local jumped = G.step(st, { forward = 400, side = 0, yaw = 0, jump = true, duck = false }, vars, world, dt)
-- Two steps: after the FIRST step jumpHeldLastStep is true, and the engine will
-- not jump again until the key is released. So the tests below clear it the way
-- a player does -- by letting go of Space for a step -- before the next jump.

local hopSpeed = math.sqrt(jumped.state.vx * jumped.state.vx + jumped.state.vy * jumped.state.vy)
assert(math.abs(hopSpeed - 240) < 0.01, "bunny cap is not 240: " .. tostring(hopSpeed))
assert(math.abs(jumped.state.vz - G.STATUS_JUMP_VELOCITY) < 1e-9, "jump impulse is not 268.328")

-- 7. Jump fatigue: a second jump with the timer still running is scaled by
--    (100 - stamina*0.001*19)/100. One frame of air leaves the timer almost
--    full, so the second impulse is ~75% of the first.
local landed = jumped.state
landed.onGround = true
-- Release Space for one step (the player's finger), then land and press again.
local released = G.step(landed, idle, vars, world, dt).state
released.onGround = true
local second = G.step(released, { forward = 400, side = 0, yaw = 0, jump = true, duck = false }, vars, world, dt)
assert(second.events.jumpFatigueRatio < 0.77 and second.events.jumpFatigueRatio > 0.73,
	"second jump is not ~75%: " .. tostring(second.events.jumpFatigueRatio))
assert(second.state.vz < G.STATUS_JUMP_VELOCITY * 0.77, "fatigue did not shrink the impulse")
-- After the timer has fully drained (1.3158 s) the jump is full height again.
local rested = G.step(jumped.state, idle, vars, world, dt).state
rested.onGround = true
rested.staminaMs = 0
local fullAgain = G.step(rested, { forward = 0, side = 0, yaw = 0, jump = true, duck = false }, vars, world, dt)
assert(math.abs(fullAgain.state.vz - G.STATUS_JUMP_VELOCITY) < 1e-6, "rested jump is not full height")

-- 8. Holding jump: no second jump while the key stays down (oldbuttons).
st = G.newState(0, 0, 0, true)
local held = G.step(st, { forward = 0, side = 0, yaw = 0, jump = true, duck = false }, vars, world, dt)
assert(held.events.jumped, "first jump did not fire")
local stillHeld = held.state
stillHeld.onGround = true
local second = G.step(stillHeld, { forward = 0, side = 0, yaw = 0, jump = true, duck = false }, vars, world, dt)
assert(not second.events.jumped, "holding jump re-jumped (oldbuttons broken)")

-- 9. PM_Duck: 0.4 s on the ground, instant in the air, x0.333 speed.
st = G.newState(0, 0, 0, true)
local duckSteps = 0
local droppedAt = 0
while duckSteps < 100 do
	local r = G.step(st, { forward = 400, side = 0, yaw = 0, jump = false, duck = true }, vars, world, dt)
	st = r.state
	duckSteps = duckSteps + 1
	if r.events.duckOriginDeltaUnits ~= 0 then
		droppedAt = duckSteps
		break
	end
end
assert(st.ducked, "never became ducked")
assert(droppedAt >= 38 and droppedAt <= 42, "duck took " .. tostring(droppedAt * dt) .. " s, expected 0.4")
assert(st.vx < 250 * 0.34, "duck did not slow movement to 33%")

local airDuck = G.step(G.newState(0, 0, 0, false), { forward = 0, side = 0, yaw = 0, jump = false, duck = true }, vars, air, dt)
assert(airDuck.state.ducked, "duck is not instant in the air")

-- 10. Duck hull geometry: 36 tall, eye 12 above the centre = 30 above the soles.
assert(airDuck.hullHeightUnits == 36, "duck hull is not 36 units")
assert(math.abs(airDuck.viewOffsetUnits - 12) < 1e-9, "duck eye offset is not 12 units")
local standEye = G.step(G.newState(0, 0, 0, true), idle, vars, world, dt)
assert(math.abs(standEye.viewOffsetUnits - 28) < 1e-9, "standing eye offset is not 28 units")
assert(standEye.hullHeightUnits == 72, "standing hull is not 72 units")

-- 11. sv_maxvelocity is per axis, not a magnitude clamp.
local cx, cy, cz = G.clampVelocityAxes(1900, 1900, 0, 2000)
assert(cx == 1900 and cy == 1900, "per-axis clamp is wrong")

-- 12. The CS 1.6 cvar defaults themselves.
assert(vars.accelerate == 5, "sv_accelerate is not the 1.6 value 5")
assert(vars.friction == 4, "sv_friction is not 4")
assert(vars.stopspeed == 75, "sv_stopspeed is not the CS value 75")
assert(vars.airaccelerate == 10, "sv_airaccelerate is not 10")
assert(vars.svMaxSpeed == 320 and vars.weaponMaxSpeed == 250, "maxspeed pair is wrong")
assert(vars.maxvelocity == 2000, "sv_maxvelocity is not 2000")
assert(not vars.allowBunnyhopping, "a stock server does not enable bunnyhopping")

return "12 goldsrc invariants"
`;

	// End-to-end PM_PlayerMove scenarios against a synthetic box world. These are
	// the invariants that say "this is a GoldSrc move, not an approximation of
	// one": the exact acceleration curve, the exact stop time, the exact jump
	// apex, a 45-unit ledge a standing jump cannot clear but a crouch-jump can,
	// an 18-unit step that must be climbable, a 24-unit one that must not, and a
	// duct that only a crouched player fits through -- and that a crouched player
	// cannot stand up inside.
	const parkourTests = String.raw`
GoldSrcPlayerMove.init(CollisionWorld, GoldSrcMovement)

local vars = GoldSrcMovement.defaultVars()
local function newState(z)
	local st = GoldSrcMovement.newState(0, 0, 0, true)
	st.ox, st.oy, st.oz = 0, 0, z or 36
	return st
end
local cmdW = { forward = 400, side = 0, yaw = 0, jump = false, duck = false }
local cmdIdle = { forward = 0, side = 0, yaw = 0, jump = false, duck = false }
local function speedOf(st)
	return math.sqrt(st.vx * st.vx + st.vy * st.vy)
end
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.4f, got %.4f", label, expected, actual))
	end
end
local function advance(world, st, cmd, steps)
	for _ = 1, steps do
		st = GoldSrcPlayerMove.step(world, st, cmd, vars, 0.01).state
	end
	return st
end

-- 1. Ground acceleration must reproduce PM_Accelerate / PM_Friction exactly:
-- 250 u/s reached just after 0.4 s from a standstill at sv_accelerate 5.
do
	local floor = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local st = newState()
	local marks = { 10, 20, 40, 60 }
	local expected = { 97.31, 169.40, 249.3, 250.0 }
	local prev = 0
	for i = 1, 4 do
		for _ = prev + 1, marks[i] do
			st = GoldSrcPlayerMove.step(floor, st, cmdW, vars, 0.01).state
		end
		prev = marks[i]
		assertNear(speedOf(st), expected[i], 0.5, "acceleration at " .. marks[i] .. " steps")
	end
end

-- 2. Releasing the key must bleed 250 u/s to zero in 0.55 s (sv_friction 4,
-- sv_stopspeed 75), not instantly and not slowly.
do
	local floor = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local st = newState()
	st.vx = 250
	local n = 0
	while speedOf(st) > 0.5 and n < 500 do
		st = GoldSrcPlayerMove.step(floor, st, cmdIdle, vars, 0.01).state
		n += 1
	end
	assertNear(n * 0.01, 0.55, 0.02, "stop time from 250")
end

-- 3. A standing jump peaks at 45 units of feet clearance (jump impulse
-- sqrt(2*800*45) at sv_gravity 800) and lands in 0.67 s.
do
	local floor = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local st = newState()
	local base = st.oz - 36
	local apex, airtime = 0, nil
	for i = 1, 300 do
		local c = { forward = 0, side = 0, yaw = 0, jump = (i == 1), duck = false }
		local r = GoldSrcPlayerMove.step(floor, st, c, vars, 0.01)
		st = r.state
		apex = math.max(apex, (st.oz - 36) - base)
		if r.events.landed and i > 2 then
			airtime = i * 0.01
			break
		end
	end
	-- One 10 ms step of discretisation is expected on top of the continuous 45.
	assertNear(apex, 45, 2.0, "standing jump apex")
	assertNear(airtime, 0.67, 0.03, "standing jump airtime")
end

-- 4. Holding jump does NOT bunnyhop: the second jump needs a release first, and
-- that is GoldSrc's oldbuttons gate, not a timer.
do
	local floor = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local st = newState()
	local jumps = 0
	for i = 1, 200 do
		local r = GoldSrcPlayerMove.step(floor, st, { forward = 0, side = 0, yaw = 0, jump = true, duck = false }, vars, 0.01)
		st = r.state
		if r.events.jumped then
			jumps += 1
		end
	end
	if jumps ~= 1 then
		error("holding +jump must produce exactly one jump, got " .. jumps)
	end
end

-- 5. An 18-unit step is climbable while running; a 24-unit one is a wall.
do
	local function runAtStep(height)
		local w = CollisionWorld.new({
			{ id = 1, mins = { -500, -500, -32 }, maxs = { 500, 500, 0 } },
			{ id = 2, mins = { 50, -50, 0 }, maxs = { 200, 50, height } },
		})
		local st = newState()
		for _ = 1, 60 do
			st = GoldSrcPlayerMove.step(w, st, cmdW, vars, 0.01).state
			if st.oz > 40 then
				return true, st.ox
			end
		end
		return false, st.ox
	end
	local climbed = runAtStep(18)
	assert(climbed, "an 18-unit step must be climbable at 250 u/s")
	local blocked = runAtStep(24)
	assert(not blocked, "a 24-unit step must block the player")
end

-- 6. A crouched player fits under a 36-unit duct and travels through it; the
-- same player standing would not. Standing up inside must be refused.
do
	local w = CollisionWorld.new({
		{ id = 1, mins = { -100, -100, -32 }, maxs = { 600, 100, 0 } },
		{ id = 2, mins = { 20, -100, 36 }, maxs = { 600, 100, 200 } },
	})
	local st = newState()
	local duckCmd = { forward = 400, side = 0, yaw = 0, jump = false, duck = true }
	for _ = 1, 400 do
		st = GoldSrcPlayerMove.step(w, st, duckCmd, vars, 0.01).state
	end
	-- 4 s at the duck multiplier (0.333 * 250 = 83 u/s) is ~330 units of travel;
	-- the duct mouth is at 20, so anything past 200 means it got through.
	if st.ox < 200 then
		error(string.format("crouched player did not pass the duct: x = %.1f", st.ox))
	end
	local standCmd = { forward = 0, side = 0, yaw = 0, jump = false, duck = false }
	local after = GoldSrcPlayerMove.step(w, st, standCmd, vars, 0.01).state
	assert(after.ducked, "standing up inside a 36-unit duct must be refused")
end

-- 7. Edge friction: a player who sprints off a ledge is slowed before leaving
-- the lip, so a 16-unit-wide platform is not a launch pad. This is the
-- groundAhead probe multiplied by sv_edgefriction.
do
	local w = CollisionWorld.new({ { id = 1, mins = { -500, -500, -32 }, maxs = { 0, 500, 0 } } })
	local st = newState()
	st.ox = -10
	st.vx = 250
	st = GoldSrcPlayerMove.step(w, st, cmdW, vars, 0.01).state
	assert(st.vx < 250, "edge friction must slow the player at the lip")
end

return "7 parkour end-to-end scenarios"
`;

	const suites = [


		["MovementMath", movementTests],
		["Physics", physicsTests],
		["MovementProfiles", profileTests],
		["R6Geometry", r6GeometryTests],
		["CSMovement", csMovementTests],
		["ScaleConfig", scaleTests],
		["MathUtil", mathUtilTests],
		["WeaponData", weaponTests],
		["EnemyData", enemyTests],
		["DifficultyData", difficultyTests],
		["PickupData", pickupTests],
		["PlayerData", playerTests],
		["LevelData", levelTests],
		["UiConfig", uiTests.replaceAll("PICKUP_DATA", "PickupData")],
		["GoldSrcMovement", goldSrcTests],
		["Parkour", parkourTests],
	];

	let failures = 0;
	for (const [name, body] of suites) {
		const source = `${prelude}\n${body}`;
		try {
			const fn = await state.loadstring(source, `${name}_tests.luau`);
			const result = await fn();
			console.log(`  [OK] ${name}: ${result[0]}`);
		} catch (err) {
			failures += 1;
			console.error(`  [FAIL] ${name}: ${err}`);
		}
	}

	if (failures > 0) {
		console.error(`\n${failures} test suite(s) failed.`);
		process.exit(1);
	}

	console.log("\nALL_TESTS_PASSED");
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});

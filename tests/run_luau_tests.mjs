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

	// 2. Unit-test pure Luau modules (MovementConfig, CameraConfig, DoomMovementMath)
	const movementConfigCode = fs.readFileSync(
		path.join(SRC_DIR, "shared/config/MovementConfig.luau"),
		"utf8"
	);
	const cameraConfigCode = fs.readFileSync(
		path.join(SRC_DIR, "shared/config/CameraConfig.luau"),
		"utf8"
	);
	const mathCode = fs.readFileSync(
		path.join(SRC_DIR, "shared/movement/DoomMovementMath.luau"),
		"utf8"
	);

	const testHarness = `
local MovementConfig = (function()
${movementConfigCode}
end)()

local CameraConfig = (function()
${cameraConfigCode}
end)()

local DoomMovementMath = (function()
${mathCode}
end)()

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
		vx, vz = DoomMovementMath.stepHorizontalVelocity({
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
	vx, vz = DoomMovementMath.stepHorizontalVelocity({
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

-- Test 3: ClassicAdditive diagonal speed is faster than pure forward and capped at MaxRunDiagonalSpeed
local _, _, diagSpeed = DoomMovementMath.computeWishVelocity(1, 1, 0, true, MovementConfig)
assert(diagSpeed > MovementConfig.RunForwardSpeed, "ClassicAdditive diagonal should exceed forward speed")
assert(diagSpeed <= MovementConfig.MaxRunDiagonalSpeed + 1e-6, "ClassicAdditive diagonal should respect cap")

-- Test 4: Wall sliding at 45 degrees preserves tangential speed and removes normal component
local invSqrt2 = 1 / math.sqrt(2)
local slideX, slideZ = DoomMovementMath.clipVelocityAgainstWall(0, -30, invSqrt2, invSqrt2)
-- Normal is (+0.707, +0.707), velocity is (0, -30), dot = -21.213
-- Result should be (+15, -15)
assertNear(slideX, 15, 1e-6, "wall slide 45deg X")
assertNear(slideZ, -15, 1e-6, "wall slide 45deg Z")

-- Test 5: Pitch clamping and yaw wrapping
local yaw, pitch = DoomMovementMath.applyMouseLook(
	0,
	0,
	0,
	-100000,
	CameraConfig.SensitivityX,
	CameraConfig.SensitivityY,
	CameraConfig.InvertY,
	CameraConfig.MinPitchDeg,
	CameraConfig.MaxPitchDeg
)
assertNear(pitch, math.rad(CameraConfig.MaxPitchDeg), 1e-9, "pitch upper clamp")
assertNear(yaw, 0, 1e-9, "yaw unchanged on vertical mouse delta")

local _, lowPitch = DoomMovementMath.applyMouseLook(
	0,
	0,
	0,
	100000,
	CameraConfig.SensitivityX,
	CameraConfig.SensitivityY,
	CameraConfig.InvertY,
	CameraConfig.MinPitchDeg,
	CameraConfig.MaxPitchDeg
)
assertNear(lowPitch, math.rad(CameraConfig.MinPitchDeg), 1e-9, "pitch lower clamp")

-- Test 6: Nerfed Quake AirAccelerate curves trajectory and respects MaxAirSpeed cap
local airVx, airVz = 0, -MovementConfig.RunForwardSpeed
for _ = 1, 60 do
	airVx, airVz = DoomMovementMath.stepHorizontalVelocity({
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

return "ALL_TESTS_PASSED"
`;

	console.log("Running DoomMovementMath unit tests...");
	const fn = await state.loadstring(testHarness, "unit_tests.luau");
	const result = await fn();
	console.log("  [OK]", result[0]);
}

main().catch((err) => {
	console.error(err);
	process.exit(1);
});

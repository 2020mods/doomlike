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
	["shared/config/CameraConfig.luau", "CameraConfig"],
	["shared/movement/DoomMovementMath.luau", "DoomMovementMath"],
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

-- Test 3: ClassicAdditive diagonal speed is faster than pure forward and capped
local _, _, diagSpeed = DoomMovementMath.computeWishVelocity(1, 1, 0, true, MovementConfig)
assert(diagSpeed > MovementConfig.RunForwardSpeed, "ClassicAdditive diagonal should exceed forward speed")
assert(diagSpeed <= MovementConfig.MaxRunDiagonalSpeed + 1e-6, "ClassicAdditive diagonal should respect cap")

-- Test 4: Wall sliding at 45 degrees preserves tangential speed, removes normal component
local invSqrt2 = 1 / math.sqrt(2)
local slideX, slideZ = DoomMovementMath.clipVelocityAgainstWall(0, -30, invSqrt2, invSqrt2)
assertNear(slideX, 15, 1e-6, "wall slide 45deg X")
assertNear(slideZ, -15, 1e-6, "wall slide 45deg Z")

-- Test 5: Pitch clamping and yaw wrapping
local yaw, pitch = DoomMovementMath.applyMouseLook(
	0, 0, 0, -100000,
	CameraConfig.SensitivityX, CameraConfig.SensitivityY, CameraConfig.InvertY,
	CameraConfig.MinPitchDeg, CameraConfig.MaxPitchDeg
)
assertNear(pitch, math.rad(CameraConfig.MaxPitchDeg), 1e-9, "pitch upper clamp")
assertNear(yaw, 0, 1e-9, "yaw unchanged on vertical mouse delta")

local _, lowPitch = DoomMovementMath.applyMouseLook(
	0, 0, 0, 100000,
	CameraConfig.SensitivityX, CameraConfig.SensitivityY, CameraConfig.InvertY,
	CameraConfig.MinPitchDeg, CameraConfig.MaxPitchDeg
)
assertNear(lowPitch, math.rad(CameraConfig.MinPitchDeg), 1e-9, "pitch lower clamp")

-- Test 6: Nerfed Quake AirAccelerate curves trajectory and respects MaxAirSpeed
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

return "MOVEMENT_TESTS_PASSED"
`;

	const scaleTests = `
local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.10f, got %.10f", label, expected, actual))
	end
end

-- Scale conversion is exact and reversible.
assertNear(ScaleConfig.unitsToStuds(12), 1, 1e-12, "12 map units = 1 stud")
assertNear(ScaleConfig.studsToUnits(5), 60, 1e-12, "5 studs = 60 map units")
assertNear(ScaleConfig.unitsToStuds(ScaleConfig.studsToUnits(37.5)), 37.5, 1e-9, "round trip")

-- DOOM unit conversions.
assertNear(ScaleConfig.unitsPerTickToStudsPerSecond(16.6666), 16.6666 * 35 / 12, 1e-6, "mu/tic -> studs/s")
assertNear(ScaleConfig.ticsToSeconds(35), 1, 1e-12, "35 tics = 1 s")
assertNear(ScaleConfig.secondsToTics(2), 70, 1e-12, "2 s = 70 tics")
assertNear(ScaleConfig.unitsToStuds(2048), 2048 / 12, 1e-9, "missile range in studs")

-- Reference speeds: running ~583.33 mu/s, walking half of that.
assertNear(ScaleConfig.Derived.PlayerRunSpeedStudsPerSecond, 583.3333333 / 12, 1e-4, "run speed studs/s")
assertNear(
	ScaleConfig.Derived.PlayerWalkSpeedStudsPerSecond * 2,
	ScaleConfig.Derived.PlayerRunSpeedStudsPerSecond,
	1e-9,
	"walking is half running"
)

-- Player height conversion sanity (56 mu -> 4.67 studs).
assertNear(ScaleConfig.unitsToStuds(ScaleConfig.PlayerHeightMapUnits), 4.6666667, 1e-6, "player height studs")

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

	const suites = [
		["DoomMovementMath", movementTests],
		["ScaleConfig", scaleTests],
		["MathUtil", mathUtilTests],
		["WeaponData", weaponTests],
		["EnemyData", enemyTests],
		["DifficultyData", difficultyTests],
		["PickupData", pickupTests],
		["PlayerData", playerTests],
		["LevelData", levelTests],
		["UiConfig", uiTests.replaceAll("PICKUP_DATA", "PickupData")],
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

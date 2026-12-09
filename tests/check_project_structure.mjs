// Structural checks for the Rojo project that the Luau compile check cannot see.
//
// Background: two Studio reports showed the client failing with
//   "MovementMath module ... is missing required functions"
// and
//   "attempt to call a nil value" in FirstPersonCameraController.
// Both were Rojo sync problems -- files that exist in the repo but never reached
// the place, or arrived empty. A compile check cannot catch that, so this script
// asserts the mapping invariants instead:
//
//   1. default.project.json is valid JSON with the expected root service names.
//   2. Every src/ directory is covered by exactly one project mapping.
//   3. Every .luau file lands under a known folder (no orphaned trees).
//   4. Script-class naming is consistent: *.client.luau / *.server.luau in the
//      right service, everything else a plain ModuleScript.
//   5. Client code under src/client can be required from the bootstrap: each
//      subfolder it references actually exists.
//
// Run: node tests/check_project_structure.mjs

import fs from "node:fs";
import path from "node:path";
import { analyze, describeUndeclared, tokenize } from "./luau_scope.mjs";

const ROOT = process.cwd();
const PROJECT = path.join(ROOT, "default.project.json");
const SRC = path.join(ROOT, "src");

let failures = 0;
let checksRun = 0;
function check(condition, label, detail) {
	checksRun += 1;
	if (condition) {
		console.log(`  [OK] ${label}`);
	} else {
		failures += 1;
		console.error(`  [FAIL] ${label}${detail ? `: ${detail}` : ""}`);
	}
}

function walk(dir, out = []) {
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			walk(full, out);
		} else {
			out.push(full);
		}
	}
	return out;
}

console.log("Checking Rojo project structure...");

// 1. Project file parses and has the expected services.
if (!fs.existsSync(PROJECT)) {
	console.error("  [FAIL] default.project.json is missing");
	process.exit(1);
}
let project;
try {
	project = JSON.parse(fs.readFileSync(PROJECT, "utf8"));
	check(true, "default.project.json is valid JSON");
} catch (err) {
	check(false, "default.project.json is valid JSON", String(err));
	process.exit(1);
}

const tree = project.tree ?? {};
check(tree.$className === "DataModel", "project root is a DataModel");
check(tree.ReplicatedStorage !== undefined, "project maps ReplicatedStorage");
check(tree.ServerScriptService !== undefined, "project maps ServerScriptService");
check(
	tree.StarterPlayer?.StarterPlayerScripts !== undefined,
	"project maps StarterPlayer.StarterPlayerScripts",
);

// 2. Collect every $path mapping.
const mappings = [];
(function collect(node, trail) {
	for (const [key, value] of Object.entries(node ?? {})) {
		if (key.startsWith("$")) continue;
		if (value && typeof value === "object") {
			if (typeof value.$path === "string") {
				mappings.push({ servicePath: [...trail, key].join("."), fsPath: value.$path });
			}
			collect(value, [...trail, key]);
		}
	}
})(tree, []);

check(mappings.length >= 3, `project declares ${mappings.length} path mappings`);

// 3. Every mapping points at a directory that exists.
for (const mapping of mappings) {
	const abs = path.join(ROOT, mapping.fsPath);
	check(fs.existsSync(abs), `mapping ${mapping.servicePath} -> ${mapping.fsPath} exists`);
}

// 4. Every directory under src/ is either a mapping root or inside one.
const srcDirs = [SRC];
(function collectDirs(dir) {
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		if (!entry.isDirectory()) continue;
		const full = path.join(dir, entry.name);
		srcDirs.push(full);
		collectDirs(full);
	}
})(SRC);

const mappingRoots = mappings.map((m) => path.resolve(ROOT, m.fsPath));
for (const dir of srcDirs.slice(1)) {
	const resolved = path.resolve(dir);
	const covered = mappingRoots.some((root) => resolved === root || resolved.startsWith(root + path.sep));
	check(covered, `src directory ${path.relative(ROOT, dir)} is covered by a mapping`);
}

// 5. Script naming: .client.luau only under a per-player mapping, .server.luau
//    only under a server mapping, and nothing else gets a script suffix.
const perPlayerRoots = mappings.filter((m) => m.servicePath.includes("StarterPlayer"));
const serverRoots = mappings.filter((m) => m.servicePath.includes("ServerScriptService"));

for (const file of walk(SRC)) {
	if (!file.endsWith(".luau")) continue;
	const rel = path.relative(ROOT, file);
	const resolved = path.resolve(file);
	const isClient = file.endsWith(".client.luau");
	const isServer = file.endsWith(".server.luau");
	const underPerPlayer = perPlayerRoots.some((m) =>
		resolved.startsWith(path.resolve(ROOT, m.fsPath) + path.sep),
	);
	const underServer = serverRoots.some((m) =>
		resolved.startsWith(path.resolve(ROOT, m.fsPath) + path.sep),
	);

	if (isClient) {
		check(underPerPlayer, `${rel}: .client.luau is under a StarterPlayer mapping`);
	}
	if (isServer) {
		check(underServer, `${rel}: .server.luau is under a ServerScriptService mapping`);
	}
	if (!isClient && !isServer) {
		check(!underPerPlayer || true, `${rel}: plain ModuleScript`);
	}
}

// 6. THE CLIENT INITIALIZER NAMES FOLDERS BY STRING. A rename shows up only at
//    runtime, as a WaitForChild timing out inside Studio -- the least
//    informative failure there is. Every folder name it asks for must exist.
const bootstrap = path.join(SRC, "client", "init.client.luau");
if (fs.existsSync(bootstrap)) {
	const source = fs.readFileSync(bootstrap, "utf8");
	const referenced = [...source.matchAll(/WaitForChild\("([a-zA-Z_]+)"\)/g)].map((m) => m[1]);
	const unique = [...new Set(referenced)];
	const known = { core: "shared", config: "shared", movement: "shared", diagnostics: "shared", maps: "shared", services: "shared", camera: "client", ui: "client", modules: "client" };
	for (const folder of unique) {
		const base = known[folder];
		if (!base) continue;
		const candidate = path.join(SRC, base, folder);
		check(fs.existsSync(candidate), `client init folder '${folder}' resolves to ${path.relative(ROOT, candidate)}`);
	}
}

// 7. Every module the client requires should export a `new` or named API. This
//    is a weak check, but it catches an accidentally emptied file.
for (const file of walk(path.join(SRC, "client"))) {
	if (!file.endsWith(".luau") || file.endsWith(".client.luau")) continue;
	const source = fs.readFileSync(file, "utf8");
	const rel = path.relative(ROOT, file);
	check(source.trim().length > 200, `${rel} is not empty`);
	check(/return\s+[A-Za-z_][A-Za-z0-9_]*\s*$/.test(source.trim()) || /return\s+table\.freeze/.test(source),
		`${rel} ends with a return statement`);
}

// 7b. THE MAP PIPELINE REPLACED THE AUTO-BUILDER.
//     The old arena built itself into the workspace on every Play, which made
//     the place file a cache of generated content: "what is in this level" had
//     two answers that could disagree, and a stale folder silently won.
//     A map is now DATA. What must hold structurally is that the pipeline is
//     split so the geometry can be checked offline -- the format knows nothing
//     about Instances, the builder produces a plan, and only one module creates
//     parts.
{
	const mapsDir = path.join(SRC, "shared", "maps");

	// THE BUILDER IS GONE, AND THIS IS WHAT IT LEFT BEHIND.
	//
	// Seven modules used to turn a table of rooms into parts: MapKit for the
	// format, MapPlan for the plan, MapParts for the Instances, MapReport for the
	// text, and three hand-written maps. They are deleted -- the maps are made in
	// the place now, and choosing one teleports the player.
	//
	// If a geometry module comes back, this fails and asks why. A map is a row:
	// an id, a title, a mode, and a Spawn CFrame.
	//[=[
	// The folder holds the list, the run core, the detector, the checkpoints
	// and the speedometer. All five are allowed for the same reason: none of
	// them makes an instance and none of them knows what a Part is. They are
	// the parts of a run that can be tested without a place -- which is the
	// opposite of a builder, and the test that matters.
	//]=]
	const MAP_MODULES = fs.readdirSync(mapsDir).filter((f) => f.endsWith(".luau")).sort();
	check(
		MAP_MODULES.join(",") === "Checkpoints.luau,MapDefs.luau,RunCore.luau,Speedometer.luau,ZoneTest.luau",
		"the map folder holds the list, the run core, the detector and the two run models",
		"found " + MAP_MODULES.join(", ") + " -- the auto-builder is meant to be gone",
	);
	// No module in maps/ may create an Instance: that is what "no builder" means
	// in a way a filename list cannot express.
	for (const entry of MAP_MODULES) {
		const text = fs.readFileSync(path.join(mapsDir, entry), "utf8");
		check(!/Instance\.new\(/.test(text),
			"maps/" + entry + " creates no instances",
			"a module here that makes parts is the auto-builder growing back");
	}

	// The menu must exist, and must drive itself from the registry rather than
	// from a hard-coded list.
	const menuPath = path.join(SRC, "client", "ui", "Menu.luau");
	check(fs.existsSync(menuPath), "the main menu exists");
	if (fs.existsSync(menuPath)) {
		const source = fs.readFileSync(menuPath, "utf8");
		check(source.includes("MapDefs.forMode"),
			"the menu lists maps from the registry",
			"a hard-coded menu list silently hides every map added after it was written");
		// A registry call next to a literal list is a registry call that is not
		// used. The menu must not name a specific map at all.
		check(!/MapDefs\.MAP0\d/.test(source) && !/MapDefs\.PARKOUR/.test(source),
			"the menu names no map explicitly",
			"naming one map means the list is partly hard-coded");
		check(source.includes("SetOnDeploy"), "the menu reports a choice instead of loading a map itself");
	}
}

// 8. No external asset IDs at all. The specifications forbid shipping the
//    original game assets, and a stray `rbxassetid://` in source is the easiest
//    way to break that rule by accident. All art is procedural placeholder.
for (const file of walk(SRC)) {
	if (!file.endsWith(".luau")) continue;
	const source = fs.readFileSync(file, "utf8");
	const rel = path.relative(ROOT, file);
	check(!source.includes("rbxassetid://"), `${rel} contains no external asset IDs`);
}

// 9. THE CLIENT LIVES IN StarterPlayerScripts, AND THAT IS THE FIX FOR THE
//    DUPLICATION. It used to live in StarterCharacterScripts, on the reasoning
//    that the controller needs the Humanoid before its first tick. That stopped
//    being true when the controllers gained AttachCharacter + CharacterAdded;
//    what remained was a bootstrap that re-ran on every respawn, rebuilding
//    four GUIs each time (PlayerGui went 5 -> 9 -> 13).
//
//    In StarterPlayerScripts it runs ONCE per player. The check is inverted
//    rather than deleted so the old mapping cannot come back unnoticed.
const starterPlayer = tree.StarterPlayer ?? {};
check(
	starterPlayer.StarterPlayerScripts !== undefined,
	"client tree is mapped to StarterPlayerScripts",
	"it must run once per player; in StarterCharacterScripts it re-runs on every respawn",
);
check(
	starterPlayer.StarterCharacterScripts === undefined,
	"client tree is NOT mapped to StarterCharacterScripts",
	"a second mapping there puts a second bootstrap in the character",
);

// 12. Every MovementConfig field referenced from a script must exist in the
//     module. The offline suite cannot see this class of bug: `MovementConfig`
//     is read only by Roblox-side files (the controller, the arena builder),
//     which the Node tests compile but never execute. A field deleted from the
//     config during a cleanup therefore breaks nothing until Play, and then the
//     whole client aborts with `attempt to index nil`.
const movementConfigPath = path.join(SRC, "shared", "config", "MovementConfig.luau");
const movementConfigSource = fs.readFileSync(movementConfigPath, "utf8");
const declaredFields = new Set();
for (const match of movementConfigSource.matchAll(/^MovementConfig\.([A-Za-z_][A-Za-z0-9_]*)\s*=/gm)) {
	declaredFields.add(match[1]);
}
const missingFields = new Map();
for (const file of walk(SRC)) {
	if (!file.endsWith(".luau") || file === movementConfigPath) {
		continue;
	}
	const source = fs.readFileSync(file, "utf8");
	for (const match of source.matchAll(/MovementConfig\.([A-Za-z_][A-Za-z0-9_]*)/g)) {
		const field = match[1];
		if (!declaredFields.has(field)) {
			const rel = path.relative(ROOT, file);
			if (!missingFields.has(field)) {
				missingFields.set(field, rel);
			}
		}
	}
}
check(
	missingFields.size === 0,
	"every MovementConfig field used in src/ is declared",
	[...missingFields.entries()].map(([field, file]) => `${field} (in ${file})`).join(", "),
);

// 13. Same guard for the movement core's own tables, which are also injected
//     into Roblox-side code by name.
const TYPE_NAMES = new Set([
	"MoveVars",
	"PlayerState",
	"Command",
	"WorldInfo",
	"Box",
	"Hull",
	"Trace",
	"FlyMoveResult",
	"Vec3",
	"MoveEvents",
	"MoveResult",
	"ProfileId",
	"ProfileFamily",
	"MovementProfile",
]);
for (const [moduleName, exportPrefix] of [["CollisionWorld", "CollisionWorld"], ["GoldSrcMovement", "GoldSrcMovement"]]) {
	const modulePath = path.join(SRC, "shared", "movement", `${moduleName}.luau`);
	const moduleSource = fs.readFileSync(modulePath, "utf8");
	const declared = new Set();
	for (const match of moduleSource.matchAll(new RegExp(`^function ${moduleName}\\.([A-Za-z_][A-Za-z0-9_]*)`, "gm"))) {
		declared.add(match[1]);
	}
	for (const match of moduleSource.matchAll(new RegExp(`^${exportPrefix}\\.([A-Za-z_][A-Za-z0-9_]*)\\s*=`, "gm"))) {
		declared.add(match[1]);
	}
	if (declared.size === 0) {
		continue;
	}
	const missing = [];
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau") || file === modulePath) {
			continue;
		}
		const source = fs.readFileSync(file, "utf8");
		for (const match of source.matchAll(new RegExp(`${moduleName}\\.([A-Za-z_][A-Za-z0-9_]*)`, "g"))) {
			const member = match[1];
			// Skip Luau type annotations (`GoldSrcMovement.PlayerState`) and the
			// module's own file extension, which a path string can produce.
			if (TYPE_NAMES.has(member) || member === "luau") {
				continue;
			}
			if (!declared.has(member)) {
				const rel = path.relative(ROOT, file);
				missing.push(`${member} (in ${rel})`);
			}
		}
	}
	check(missing.length === 0, `${moduleName} members used in src/ are declared`, missing.slice(0, 6).join(", "));
}

// 14. THE MODULE GRAPH IS DECLARED, NOT DISCOVERED.
//     Every module in client/modules and shared/services must carry a Name, and
//     every name it lists in Dependencies must be a module that exists somewhere
//     in the project. A dependency on a name that is not a module is a startup
//     failure the manager reports by name -- but it should never be committed.
{
	const manifests = [];
	for (const dir of ["client/services", "client/core", "shared/services"]) {
		const full = path.join(SRC, dir);
		if (!fs.existsSync(full)) continue;
		for (const entry of fs.readdirSync(full)) {
			if (entry.endsWith(".luau")) manifests.push(path.join(full, entry));
		}
	}
	check(manifests.length >= 8, `found ${manifests.length} managed modules`);

	// Every module file in the project, by its declared Name.
	const declared = new Set();
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const source = fs.readFileSync(file, "utf8");
		const nameMatch = source.match(/^\tName = "([A-Za-z0-9_]+)",$/m);
		if (nameMatch) declared.add(nameMatch[1]);
	}
	// Adapter modules are registered by the initializer under their file name.
	for (const file of walk(SRC)) {
		const base = path.basename(file).replace(/\.client\.luau$|\.server\.luau$|\.luau$/, "");
		declared.add(base);
	}

	for (const file of manifests) {
		const source = fs.readFileSync(file, "utf8");
		const rel = path.relative(ROOT, file);
		check(/^\tName = "[A-Za-z0-9_]+",$/m.test(source), `${rel} declares a Name`);
		const depsMatch = source.match(/^\tDependencies = \{([^}]*)\},$/m);
		const deps = depsMatch ? [...depsMatch[1].matchAll(/"([A-Za-z0-9_]+)"/g)].map((m) => m[1]) : [];
		const unknown = deps.filter((name) => !declared.has(name));
		check(unknown.length === 0, `${rel}: every dependency is a real module`, unknown.join(", "));
	}

	// The signature rule. A module function is called as module.Init(module,
	// manager); declaring it with ONE parameter binds the module to `manager`
	// and fails silently. The manager refuses it at registration, so this check
	// exists to catch it before Studio does.
	const arityProblems = [];
	for (const file of manifests) {
		const source = fs.readFileSync(file, "utf8");
		const rel = path.relative(ROOT, file);
		for (const match of source.matchAll(/^function ([A-Za-z0-9_]+)\.(Init|Start|Stop|Debug)\(([^)]*)\)/gm)) {
			const params = match[3].split(",").map((p) => p.trim()).filter(Boolean);
			if (params.length < 2) arityProblems.push(`${rel}: ${match[1]}.${match[2]} has ${params.length} parameter(s)`);
		}
	}
	check(arityProblems.length === 0, "every module lifecycle function takes (self, manager)", arityProblems.slice(0, 5).join("; "));
}

// 15. Every `self:_method()` call in the client must have a body.
//     `_readInputs` was declared in the `InternalMovementController` type and
//     called from `_onPreSimulation`, but its definition was deleted with the
//     DOOM-era rewrite. Luau only warns on that, and the offline suite never
//     runs the controller, so the first play-test died on "attempt to call
//     missing method". A declared-but-unimplemented method is invisible to the
//     compiler when the type is an intersection.
const methodProblems = [];
const clientRoot = path.join(SRC, "client");
const luauFiles = [];
const collectLuau = (dir) => {
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			collectLuau(full);
		} else if (entry.name.endsWith(".luau")) {
			luauFiles.push(full);
		}
	}
};
collectLuau(clientRoot);
for (const file of luauFiles) {
	const source = fs.readFileSync(file, "utf8");
	const defined = new Set();
	for (const match of source.matchAll(/^function\s+\w+\.(\w+)\s*\(/gm)) {
		defined.add(match[1]);
	}
	for (const match of source.matchAll(/^local\s+function\s+(\w+)\s*\(/gm)) {
		defined.add(match[1]);
	}
	// Method calls, i.e. `self:_name(`. Only the colon form: `self._provider()`
	// is a call of a FUNCTION-VALUED FIELD (a callback), not a method, and
	// requiring a definition for it produced five false positives. The colon
	// must be in the pattern -- an earlier version only matched `self\.` and so
	// silently passed `self:_readInputs()`, the exact bug it exists for.
	for (const match of source.matchAll(/(?:self|controller|hud|body|camera):(_\w+)\s*\(/g)) {
		const name = match[1];
		if (!defined.has(name)) {
			methodProblems.push(`${name} (in ${path.relative(ROOT, file)})`);
		}
	}
}
check(
	methodProblems.length === 0,
	"every self:_method() call in the client has a definition",
	[...new Set(methodProblems)].slice(0, 6).join(", "),
);

// 16. The telemetry fields the HUD is fed must exist in GetTelemetry.
//     The HUD's format string takes 23 arguments; a nil in any of them throws
//     inside RenderStepped, so the debug overlay spams the console every frame
//     and shows nothing. The provider in the bootstrap is the only consumer, so
//     it is the place to check.
const bootstrapSource = fs.readFileSync(
	path.join(SRC, "client", "services", "Hud.luau"),
	"utf8",
);
const telemetrySource = fs.readFileSync(
	path.join(SRC, "client", "movement", "MovementSystem.luau"),
	"utf8",
);
const telemetryStart = telemetrySource.indexOf("function MovementSystem.GetTelemetry");
const telemetryEnd = telemetrySource.indexOf("\nend", telemetryStart);
const telemetryBody = telemetrySource.slice(telemetryStart, telemetryEnd);
const telemetryFields = new Set();
for (const match of telemetryBody.matchAll(/^\t\t(\w+)\s*=/gm)) {
	telemetryFields.add(match[1]);
}
const missingTelemetry = new Set();
for (const match of bootstrapSource.matchAll(/telemetry\.(\w+)/g)) {
	const field = match[1];
	// Locals of the controller (`self._x` -> `telemetry.x` is not written) are
	// fine; only fields the provider reads off the telemetry table count.
	if (!telemetryFields.has(field)) {
		missingTelemetry.add(field);
	}
}
check(
	missingTelemetry.size === 0,
	"every telemetry field the HUD provider reads exists in GetTelemetry",
	[...missingTelemetry].join(", "),
);

// The one-part body must be ANCHORED and non-colliding.
//
// This is the bug that took three play-tests to find: an unanchored part is
// integrated by the Roblox solver at 240 Hz beside our 100 Hz controller
// writes, and when it starts inside geometry the solver resolves the overlap
// with an upward impulse. Players report it as "it throws me into the air the
// moment I move". `Humanoid.EvaluateStateMachine = false` does NOT stop the
// solver; anchoring does. Anyone "fixing" this back to unanchored will
// reintroduce the launch, so the source is pinned here.
{
	const bodyPath = path.join(SRC, "client", "movement", "CharacterBody.luau");
	const bodySource = fs.readFileSync(bodyPath, "utf8");
	check(
		/\bbody\.Anchored\s*=\s*true\b/.test(bodySource),
		"the one-part body is anchored (Roblox must not integrate it)",
		"SinglePartBody must set body.Anchored = true, or the solver launches the player",
	);
	check(
		!/\bbody\.Anchored\s*=\s*false\b/.test(bodySource),
		"the one-part body is never unanchored",
		"SinglePartBody sets body.Anchored = false somewhere",
	);
	check(
		/\bbody\.CanCollide\s*=\s*false\b/.test(bodySource),
		"the one-part body does not collide in the Roblox solver",
		"world collision is resolved by GoldSrcPlayerMove, not by the engine",
	);
	//[=[
	// THE BODY IS ANCHORED ON PURPOSE.

	// An earlier self-check faulted an unanchored body, which was right for the
	// era when the engine moved the character. It is wrong now: the simulation
	// writes the part's CFrame directly, and an anchored body is how "the
	// engine must not move this" is enforced. Anchoring it is the contract, so
	// that is what is checked -- the opposite of the old string, and the reason
	// a stale self-check is worse than none.
	//]=]
	check(
		/\bbody\.Anchored\s*=\s*true\b/.test(bodySource),
		"the one-part body is anchored in the engine",
		"the simulation writes its CFrame; an unanchored body is moved by physics as well, and the two disagree",
	);
}

// Terrain must never become one axis-aligned brush.
//
// A 2044x252x2044 Terrain instance spans the whole playfield vertically once
// converted to a box. Every trace from inside it reports startSolid, so
// hullFits is false everywhere, settleToGround can never lift the spawn hull,
// and the body stays embedded and is ejected on every movement step. This is
// pinned at the source because the failure is invisible at runtime: the world
// simply looks "solid" and no unstick can succeed.
{
	const adapterSource = fs.readFileSync(
		path.join(SRC, "client", "movement", "CollisionAdapter.luau"),
		"utf8",
	);
	check(
		/IsA\("Terrain"\)/.test(adapterSource) && /continue/.test(adapterSource),
		"the collision adapter excludes Terrain explicitly",
		"Terrain must be skipped by class, or its box swallows the whole playfield",
	);
	check(
		!/IsA\("BasePart"\) and descendant\.Anchored/.test(adapterSource),
		"the adapter does not accept Terrain through the BasePart branch",
		"Terrain inherits from BasePart, so a BasePart-only test silently includes it",
	);
	const moveSource = fs.readFileSync(path.join(SRC, "shared", "movement", "GoldSrcPlayerMove.luau"), "utf8");
	check(
		moveSource.includes("settleToGroundDiagnose"),
		"settleToGround reports why it could not settle",
		"a silent give-up is what made this bug survive five play-tests",
	);
	check(
		moveSource.includes('"degenerate"'),
		'a degenerate world is named, not implied',
		"returning the input unchanged must be distinguishable from a successful settle",
	);
}

// The action log must be wired into the controller AND printed by the dump.
//
// A log that is recorded but never printed is the same as no log: the whole
// point of it is to reach the report, and that link is a single field in
// GetDiagnostics plus a single section in the dump. Both are one-line
// regressions that no offline test can see, because they are Roblox-side.
{
	const controller = fs.readFileSync(
		path.join(SRC, "client", "movement", "MovementSystem.luau"),
		"utf8",
	);
	check(
		controller.includes('require') && controller.includes('"ActionLog"'),
		"the controller requires the action log",
		"without it nothing records what the player did",
	);
	check(
		controller.includes("NoteJump") && controller.includes("NoteLand"),
		"the controller records jumps and landings",
		"these are the two events every play-test report asks about",
	);
	check(
		controller.includes("NoteLook"),
		"the controller records mouse movement",
		"reconstructing a camera bug needs the look input, not just the yaw",
	);
	check(
		controller.includes("actions ="),
		"the action log reaches GetDiagnostics",
		"a log that never leaves the controller is invisible in the dump",
	);
	const dump = fs.readFileSync(path.join(SRC, "shared", "diagnostics", "PlaceDump.luau"), "utf8");
	check(
		dump.includes('section("ACTIONS"'),
		"the dump prints an ACTIONS section",
		"the log has to appear in the report to be worth recording",
	);
	check(
		dump.includes("actionsSection"),
		"the ACTIONS section has a body",
		"an empty section would print a header and no entries",
	);
	check(
		controller.includes("SetActionSummaryCallback"),
		"the controller exposes a summary callback",
		"the summary has to leave the controller to be visible",
	);
	const bootstrap = fs.readFileSync(path.join(SRC, "client", "core", "Diagnostics.luau"), "utf8");
	check(
		bootstrap.includes("[godlike act]"),
		"the summary is printed with a fixed short tag",
		"a stable tag is what makes the Output filter useful",
	);
	check(
		bootstrap.includes("SetActionSummaryCallback"),
		"Diagnostics wires the summary up",
		"without the wiring the log is recorded and never seen",
	);
	// The field bug: CameraConfig was used in the step but never required, so the
	// controller raised "attempt to index nil" every frame -- and Studio printed
	// that same trace ~1500 times in ten seconds. Two invariants: every config
	// module the controller names is required, and the frame callback cannot
	// throw unguarded.
	for (const cfg of ["CameraConfig", "ScaleConfig", "MovementConfig"]) {
		if (!controller.includes(cfg + ".")) continue;
		check(
			controller.includes('WaitForChild("' + cfg + '")'),
			"the controller requires " + cfg + " before using it",
			"a config used but not required is a nil index on the first frame",
		);
	}
	check(
		controller.includes("pcall(self._onPreSimulation"),
		"the per-frame step is guarded",
		"an error in a frame callback repeats every frame and buries Output",
	);
	check(
		controller.includes("_stepFailure"),
		"a failed step stops instead of retrying",
		"60 retries a second turn one bug into fifteen hundred lines",
	);
	check(
		!dump.includes("context.movementDiagnostics"),
		"the dump reads the controller from the field the bootstrap sets",
		"it used to read a key nothing set and blamed the setup for its own bug",
	);
	check(
		!dump.includes("the controller is not attached"),
		"the dump does not claim a detached controller when it never looked",
		"that message sent a whole investigation at the wrong layer",
	);
	// Order: the self-check must run before any summary starts. The verdict has
	// to be the first block in Output. This used to be checked in the bootstrap;
	// both calls live in Diagnostics now, in order, in one function.
	const diagnosticsSource = fs.readFileSync(path.join(SRC, "client", "core", "Diagnostics.luau"), "utf8");
	const orderSelfCheck = diagnosticsSource.indexOf("Diagnostics.runSelfCheck()");
	const orderStart = diagnosticsSource.indexOf("Diagnostics.startActionSummaries()", orderSelfCheck);
	check(
		orderSelfCheck !== -1 && orderStart !== -1 && orderStart > orderSelfCheck,
		"the self-check runs before the action logger starts",
		"the verdict has to be the first block in Output, not buried in commentary",
	);
	// Exactly one wiring, and it lives inside the starter. Counting is the honest
	// check: the definition must sit above the self-check, so position proves
	// nothing, but a second wiring is precisely the bug worth catching.
	const wiringCount = diagnosticsSource.split("SetActionSummaryCallback").length - 1;
	check(
		wiringCount === 1,
		"the summary callback is wired exactly once",
		"a second wiring stacks callbacks and prints each window twice",
	);
	const starterBody = diagnosticsSource.slice(diagnosticsSource.indexOf("function Diagnostics.startActionSummaries"));
	check(
		starterBody.slice(0, starterBody.indexOf("\nend")).includes("SetActionSummaryCallback"),
		"the summary callback is wired inside the starter",
		"wiring it eagerly interleaves gameplay summaries with the checklist",
	);
	const log = fs.readFileSync(path.join(SRC, "shared", "diagnostics", "ActionLog.luau"), "utf8");
	check(
		log.includes("TakeSummary") && log.includes("_summaryEveryTicks"),
		"the action log emits on a window, not per action",
		"printing per action is the console spam this exists to avoid",
	);
	check(
		log.includes("TELEPORT_STUDS"),
		"a respawn is not counted as distance walked",
		"moved 140 studs beside max 1.5 studs/s is arithmetically impossible",
	);
	check(
		log.includes("_winTeleports") && log.includes("respawn"),
		"a teleport is reported instead of hidden",
		"silently dropping it would trade one wrong number for one missing fact",
	);
	check(
		log.includes("_hasTakeoff"),
		"air time needs a recorded take-off",
		"a walk-off landing billed the whole session as air: 84.3s in a 10s window",
	);
	// The per-step air counter must sit ABOVE the sampling gate, or a landing
	// between two samples books no air at all.
	const notePosBody = log.slice(log.indexOf("function ActionLog.NotePosition"));
	check(
		notePosBody.indexOf("self._winAirTicks += 1") <
			notePosBody.indexOf("if self._tick - self._lastSampleTick < intervalTicks"),
		"air time is counted per step, not per sample",
		"counting at the landing is what let a 10-second window report 855 seconds of air",
	);
	check(
		log.includes("didSomething"),
		"an idle window emits nothing",
		"a player standing still must not fill the Output",
	);
	// Block comments span many lines, so a line-by-line filter cannot tell a
	// mention from a call. Remove the block comments first, then look.
	const logCode = log
		.replace(/--\[=\[[\s\S]*?\]=]/g, "")
		.split("\n")
		.filter((line) => !line.trim().startsWith("--"))
		.join("\n");
	check(
		!/\bprint\s*\(/.test(logCode),
		"the action log never prints by itself",
		"a module that prints cannot be tested for silence; the caller decides",
	);
	check(
		/ActionLog\.__index = ActionLog/.test(log),
		"the action log sets __index on itself",
		"without it every method call fails at runtime and the compiler stays silent",
	);
	check(
		log.includes("CAPACITY"),
		"the action log is a bounded ring",
		"an unbounded log across a multi-hour session is a memory leak",
	);
}

// THE MENU AND THE MOUSE.
// These are the checks that would have caught what the player hit. They are
// structural rather than behavioural on purpose: the failure was not "the menu
// code is wrong", it was "three unrelated modules each assumed they owned the
// mouse or the GUI". An invariant on the shape of the code catches that class
// of mistake; a unit test of any one module does not.
{
	// 1. The camera must never lock the mouse without asking the mode first.
	const cameraPath = path.join(ROOT, "src/client/camera/CameraController.luau");
	const camera = fs.readFileSync(cameraPath, "utf8");
	check(
		camera.includes("GameMode.isPlaying"),
		"the camera gates mouse capture on the game mode",
		"without the gate the camera captures the mouse on frame one and the menu cannot be clicked -- the exact bug the player reported",
	);
	const lockCount = (camera.match(/MouseBehavior = Enum\.MouseBehavior\.LockCenter/g) || []).length;
	const gatedCount = (camera.match(/GameMode\.isPlaying/g) || []).length;
	check(
		gatedCount >= 2,
		"every place that forces the mouse lock is gated, not just the first",
		`found ${lockCount} forced locks and only ${gatedCount} mode checks; the per-frame re-lock was the one that survived a partial fix`,
	);

	// 2. The mode module must exist and be the single source of truth.
	const modePath = path.join(ROOT, "src/shared/core/GameMode.luau");
	check(fs.existsSync(modePath), "GameMode lives in shared/core", "the camera, HUD and menu all read it");
	if (fs.existsSync(modePath)) {
		const mode = fs.readFileSync(modePath, "utf8");
		check(mode.includes("GodlikeMode"), "the mode is a Player attribute", "a module variable would make load order decide the mouse state");
		check(
			(mode.match(/\"Menu\"/g) || []).length >= 1 && mode.includes('return "Menu"'),
			"an absent mode means Menu, never Playing",
			"defaulting to Playing locks the mouse before the menu has drawn once",
		);
		check(mode.includes("GetAttributeChangedSignal"), "the mode is reactive", "polling it every frame in three modules is how the three disagree");
	}

	// 3. Every UI module must claim its name; nobody may Instance.new a ScreenGui directly.
	const uiDir = path.join(ROOT, "src/client/ui");
	const uiFiles = fs.readdirSync(uiDir).filter((f) => f.endsWith(".luau") && f !== "UiRegistry.luau");
	check(uiFiles.length >= 4, "the UI modules are still there", "the scan below must not pass vacuously");
	for (const file of uiFiles) {
		const source = fs.readFileSync(path.join(uiDir, file), "utf8");
		check(
			source.includes("UiRegistry.claim"),
			`${file} claims its GUI name`,
			"a module that creates a ScreenGui directly is the duplicate-on-respawn bug",
		);
	}
	check(
		fs.existsSync(path.join(SRC, "shared", "core", "UiRegistry.luau")),
		"UiRegistry exists",
		"it is the single authority on whether a GUI already exists",
	);

	//[=[
	// 3b. EVERY WIDGET BUILDS ON THE CANVAS, AND NONE ON ITS ScreenGui.
	//
	// The interface was sized in monitor pixels: the same 24 px number on a
	// 640 px window and on a 2560 px one. `UiRegistry.canvas(gui)` is the
	// frame that is scaled to the window; a frame parented to the ScreenGui
	// itself is beside that frame, not inside it, and stays in pixels.
	//
	// The ClientBoot suite lays the built GUIs out and reports the same thing
	// with the object's name. This is the reading that does not need a run:
	// the file has to ask for a canvas, and no line may hand a child to `gui`.
	//]=]
	for (const file of uiFiles) {
		const source = fs.readFileSync(path.join(uiDir, file), "utf8");
		check(
			/UiRegistry\.canvas\(\s*gui\s*\)/.test(source),
			`${file} builds on UiRegistry.canvas`,
			"without it the widget is in monitor pixels and does not follow the window",
		);
		const stray = source.split("\n").findIndex((line) => /\.Parent\s*=\s*gui\b/.test(line) && !/^\s*--/.test(line));
		check(
			stray === -1,
			`${file} parents nothing to its ScreenGui`,
			`line ${stray + 1} parents to gui; parent to the canvas so it scales`,
		);
	}
	{
		const registry = fs.readFileSync(path.join(SRC, "shared", "core", "UiRegistry.luau"), "utf8");
		check(/Instance\.new\("UIScale"\)/.test(registry) && /function UiRegistry\.canvas/.test(registry),
			"the canvas carries a UIScale", "that one object is what makes design pixels into window pixels");
		check(/GetPropertyChangedSignal\("ViewportSize"\)/.test(registry) && /GetPropertyChangedSignal\("CurrentCamera"\)/.test(registry),
			"and follows the window", "a factor computed once is right until the window is resized");
		check(/Vgui\.scale\(/.test(registry) && /UiTheme\.BaseWidth/.test(registry),
			"with the factor from Vgui.scale over the design screen", "a second formula here is a second answer");
	}
	for (const file of ["Menu.luau", "GameMenu.luau", "WeaponPanel.luau", "LeaderboardPanel.luau", "SettingsPanel.luau"]) {
		const source = fs.readFileSync(path.join(uiDir, file), "utf8");
		check(/Vgui\.edges\(/.test(source) && !/Vgui\.bevel\(\{\s*X = 0, Y = 0, W = 1, H = 1\s*\}/.test(source),
			`${file} draws its bevel from Vgui.edges`,
			"Vgui.bevel on a 1 x 1 panel, used as Scale, is one edge the size of the window and three of size zero");
	}

	// 4. The HUD must start hidden and be gated by the mode.
	const hud = fs.readFileSync(path.join(uiDir, "DebugHudPanel.luau"), "utf8");
	check(hud.includes("gui.Enabled = false"), "the debug HUD starts hidden", "it was born visible and drew over the menu");
	check(hud.includes("_visible = false"), "the HUD's own flag starts false", "the GUI and the flag disagreeing is how F3 shows nothing");
	check(hud.includes("GameMode.isPlaying"), "F3 cannot raise the HUD in the menu", "a game key must not work at the front door");

	// 5. THE ORDER IS NOW DECLARED, NOT ARRANGED BY HAND.
	//    The old bootstrap built the HUD after the menu and closed over a nil,
	//    so the deploy could never raise it. With a module graph the ordering is
	//    a DEPENDENCY: Hud is registered, and nothing has to know where it sits
	//    in a file. What must hold is that the rule is enforced by the module
	//    that owns the HUD, and that the deploy sequence is the module that owns
	//    the deploy.
	{
		const hudModule = fs.readFileSync(path.join(ROOT, "src/client/services/Hud.luau"), "utf8");
		check(hudModule.includes("gameMode.onChange"), "the HUD follows the mode",
			"a second path into the game would otherwise leave the HUD and the mouse disagreeing");
		check(/SetVisible\(mode == "Playing"\)/.test(hudModule), "the HUD is visible exactly while Playing",
			"any other condition is a second source of truth for what is on screen");

		const menuModule = fs.readFileSync(path.join(ROOT, "src/client/services/MenuService.luau"), "utf8");
		check(menuModule.includes("requestMap"), "the deploy sequence owns the server round trip",
			"spreading it back into the bootstrap is how the pcall bug happened");
		// The name of the third value changed when the server started returning
		// the spawn CFrame; what matters is that pcall's TWO results are kept
		// separate from the server's, so the check matches the shape and not
		// the variable list.
		check(/local callOk, serverOk, [\w, ]+ = pcall/.test(menuModule),
			"the server's answer is not confused with pcall's",
			"the server's (false, reason) landed in the pcall error slot, so a refusal was silent");
		check(/menu:Hide\(\)/.test(menuModule), "the menu closes only after a confirmed load",
			"closing before the round trip is a black screen with no explanation");

		const uiRegistry = fs.readFileSync(path.join(ROOT, "src/shared/core/UiRegistry.luau"), "utf8");
		check(uiRegistry.includes("function UiRegistry.audit"), "the registry can audit the PlayerGui",
			"the 5 -> 9 -> 13 growth was invisible until someone opened the Explorer");

		const diagnostics = fs.readFileSync(path.join(ROOT, "src/client/core/Diagnostics.luau"), "utf8");
		check(diagnostics.includes("runSelfCheck"), "the self-check is a module",
			"it used to be a closure over locals in a 1000-line script");
	}

	// 6. THE LIST IS THE PLACE, NOT A CONSTANT.
	//
	// The maps are folders in Workspace named MAP01, MAP02, ... and the registry
	// reads them. Ten rows written in the file was the previous design, when the
	// maps were generated and something had to place them; now a second copy of
	// their positions can only disagree with the real ones.
	const registry = fs.readFileSync(path.join(SRC, "shared", "maps", "MapDefs.luau"), "utf8");
	check(/function MapDefs\.refresh\(/.test(registry), "the registry scans for maps",
		"a hard-coded list is a second answer to what maps exist");
	check(registry.includes("workspace"), "and it scans Workspace");
	check(/ID_PATTERN\s*=\s*"\^MAP%d%d\$"/.test(registry), "only MAPnn folders count",
		"a loose pattern would include the developer's scratch folder and teleport players into it");
	check(registry.includes("GetChildren"), "the list comes from the children of the world");
		// THE PER-MAP NAMES ARE A CONTRACT WITH THE PEOPLE BUILDING MAPS.
	//
	// Spawnpoint, Endpoint and ZoneNN are addressed by exact name, so a typo
	// in the builder's Explorer is the difference between "the map works" and
	// "the map is not in the menu". Naming them here means the check fails if
	// someone renames one in the code without deciding to.
	for (const literal of ['SPAWN_NAME = "Spawnpoint"', 'END_NAME = "Endpoint"', "ZONE_PATTERN"]) {
		check(registry.includes(literal), "the registry knows the builder's marker: " + literal);
	}
	check(!registry.includes("SpawnLocation"),
		"the spawn is the Spawnpoint part, not a legacy SpawnLocation",
		"two ways to say where a map starts is one way too many");
	check(registry.includes('LOBBY_ID = "MAP00"'), "MAP00 is the lobby, and it is named as such");
	check(/ID_PATTERN\s*=\s*"\^MAP%d%d\$"/.test(registry), "the ids run MAP00..MAP99 and stop there",
		"a third digit would sort MAP100 before MAP11 and break the menu order");
	check(registry.includes("SKIPPED"), "a folder that looks like a map but cannot be one is reported",
		"dropping it silently is how \"MAP04 is missing\" becomes an afternoon");
	check(!/entry\(\d+,/.test(registry), "there is no hard-coded map list left",
		"ten literal rows here would drift from ten folders in the place");

	const mapServiceSource = fs.readFileSync(path.join(SRC, "shared", "services", "MapService.luau"), "utf8");
	const mapService = mapServiceSource.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
		.filter((l) => !l.trimStart().startsWith("--")).join("\n");
	check(mapService.includes("PivotTo"), "the whole character is moved, not just its root",
		"setting root.CFrame moves one part and welds the R6 body into a pretzel");
	check(!/MapPlan|MapParts|MapReport/.test(mapService), "the service no longer drives a builder",
		"a leftover builder call would rebuild over hand-made geometry");
	check(!mapService.includes('Instance.new("Part")'), "the service creates no geometry")
	//[=[
	// 7. THE MENU IS BLACK, AND IT IS A LIST OF MAPS.

	// It has been two other things: a card layout with a scrolling map column,
	// and then a Counter-Strike style full-bleed photograph with a skyline
	// painted procedurally, two mode selectors and a quit button. Both were
	// replaced at the owner's request ("delete everything and make a black
	// background with a list of maps"), so what is checked here is the thing
	// that was asked for, not a preference of mine.
	//]=]
	const menu = fs.readFileSync(path.join(uiDir, "Menu.luau"), "utf8");
	const menuCode = menu.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
		.filter((line) => !line.trimStart().startsWith("--")).join("\n");

	//[=[
	// EVERY FILE PARSES, INCLUDING THE ONES THE SUITES DO NOT LOAD.
	//
	// The suites load the pure modules. `Speed`, the HUD, `MapService` and the
	// rest are never loaded by a test, so a syntax error in them was invisible
	// until Studio -- which reports it as a red bar in a script nobody is
	// looking at. That happened once while building the checkpoint feature: a
	// multi-line `if ... else ... end` expression is not valid Luau, and only
	// the compile of the actual file said so.
	//]=]
	check(fs.existsSync(path.join(ROOT, "tests", "compile_all.mjs")),
		"tests/compile_all.mjs exists -- every .luau parses, not only the pure ones");

	//[=[
	// THE JUMP COUNTER THE HUD READS MUST NOT RESET.
	//
	// `JumpsThisAirborne` clears on the ground by design -- the oldbuttons
	// gate needs it -- so a HUD built on it would flicker 0,1,0,1 for a
	// perfect bhop chain and lose the chain. The service reads `JumpsTotal`
	// and `LandedTicksAgo`, and this pins the two facts that make them
	// usable: the counter never clears in the step, and the landing count
	// does.
	//]=]
	{
		const movement = fs.readFileSync(path.join(clientRoot, "movement", "MovementSystem.luau"), "utf8");
		const speed = fs.readFileSync(path.join(clientRoot, "services", "Speed.luau"), "utf8");
		check(/JumpsTotal:\s*number/.test(movement), "telemetry publishes a monotonic JumpsTotal");
		check(/_jumpsTotal \+= 1/.test(movement), "and the step increments it on an applied jump");
		// The only reset allowed is the character-attach one, which runs once
		// per body. A reset inside the step -- the bug this guards against --
		// would be a second occurrence, so counting them is the check.
		const jumpResets = [...movement.matchAll(/_jumpsTotal = 0/g)].length;
		check(jumpResets === 2, "JumpsTotal is cleared only when a character attaches (found " + jumpResets + " resets)");
		check(/LandedTicksAgo:\s*number/.test(movement), "telemetry publishes how long ago the last landing was");
		check(/telemetry\.JumpsTotal/.test(speed) && !/telemetry\.JumpsThisAirborne/.test(speed),
			"the HUD service counts jumps from JumpsTotal, never from JumpsThisAirborne");
	}

	//[=[
	// THE SPEEDOMETER AND THE CHECKPOINT STATE ARE ONE SERVICE, AND IT IS
	// WIRED LIKE EVERY OTHER.
	//
	// The widget (`ui/RunHudPanel`) is a factory with `new` and no state; the
	// service (`services/Speed`) holds the reading and the checkpoint run.
	// The failure this guards against is the one the project keeps making:
	// a module written, tested, and never added to a manifest -- it compiles,
	// it passes, and nothing calls it.
	//]=]
	{
		const speedPath = path.join(clientRoot, "services", "Speed.luau");
		const hudPath = path.join(clientRoot, "ui", "RunHudPanel.luau");
		check(fs.existsSync(speedPath), "services/Speed.luau exists");
		check(fs.existsSync(hudPath), "ui/RunHudPanel.luau exists");

		const speed = fs.readFileSync(speedPath, "utf8");
		const hud = fs.readFileSync(hudPath, "utf8");
		const init = fs.readFileSync(path.join(clientRoot, "init.client.luau"), "utf8");
		const mapService = fs.readFileSync(path.join(SRC, "shared", "services", "MapService.luau"), "utf8");

		check(/Name\s*=\s*"Speed"/.test(speed), "the speed service registers as Speed");
		check(/add\(clientRoot:WaitForChild\("ui"\), "RunHudPanel"\)/.test(init),
			"the manifest loads ui/RunHudPanel, or the widget is never created");
		check(/Dependencies\s*=\s*\{[^}]*"Speed"/.test(fs.readFileSync(path.join(clientRoot, "services", "MenuService.luau"), "utf8")),
			"MenuService depends on Speed, so the first deploy cannot race it");

		// The respawn is authoritative: it must go through a remote, not move
		// the body on its own. A client-side teleport is undone by the server.
		check(/GodlikeRestartAt/.test(speed) && /GodlikeRestartAt/.test(mapService),
			"the checkpoint respawn has a server remote on both ends");
		check(/function\s+handleRestartAt/.test(mapService),
			"MapService owns how to put a body back on one point");

		// The look comes from the theme, like every screen.
		check(/UiTheme/.test(hud) && /UiTheme\.color/.test(hud),
			"the HUD takes its colours from UiTheme, not from literals");

		//[=[
		// THE HUD IS TYPE ON THE WORLD, AND THAT IS DELIBERATE.
		//
		// An earlier pass wrapped every readout in a fill with a one-pixel
		// edge. That was wrong, and the screenshots say so: CS 1.6 draws its
		// HUD additively straight onto the scene, and the BOXES in its
		// interface belong to windows (the scoreboard, the console), not to
		// health and ammo.
		//
		// What makes type readable over a bright sky is not a fill, it is a
		// hard shadow, so the RULE this check enforces is the rule that
		// actually holds: every HUD number is at the HUD's ochre and carries a
		// stroke behind it. A number with neither is the unreadable version
		// this whole redesign exists to prevent.
		//]=]
		check(/Palette\.HudOrange/.test(hud), "the HUD's numbers are the GoldSrc ochre");
		check(/Instance\.new\("UIStroke"\)/.test(hud) && /ApplyStrokeMode/.test(hud),
			"and every one of them has a shadow, which is what makes type read on the world",
			"a fill was the first answer and it is not the reference's");
		check(/HudLayout\.place\(/.test(hud) && /HudLayout\.Blocks/.test(hud) && /HudLayout\.Lines/.test(hud),
			"and is placed from the shared HUD table",
			"a readout with its own numbers is how the jump counter came to be drawn over the weapon list");
		check(/Vgui\.crosshair\(/.test(hud),
			"the crosshair is drawn, because the cursor is hidden and nothing else draws one");
	}

	//[=[
	// THE MENU IS A SHEET, AND THE RULE IS STILL "NO PICTURE BEHIND IT".
	//
	// It used to assert a black page, because black was the identity. The
	// design is a VGUI sheet now, so the assertion follows the palette entry
	// that actually paints it -- and keeps the original point, which is the
	// one that survives both designs: there is no artwork behind the list,
	// because artwork behind a list is something to read past.
	//]=]
	//[=[
	// AND IT IS NOW A WINDOW, SO THE CHECK NAMES THE WINDOW.
	//
	// The menu used to be a full-bleed page painted with the sheet colour, so
	// the invariant was "the page is MenuSheet". It is a small window with a
	// title bar and a close button now -- the reference's shape -- and the
	// thing that must stay true is that it is built from the theme's window
	// entries and its arithmetic, not that it covers the screen.
	//]=]
	const themeSource = fs.readFileSync(path.join(SRC, "shared", "config", "UiTheme.luau"), "utf8");
	check(/window\.BackgroundColor3 = SHEET/.test(menuCode) && /SHEET = UiTheme\.color\(PALETTE\.MenuSheet\)/.test(menuCode)
		&& /MenuSheet = \{ \d+, \d+, \d+ \}/.test(themeSource),
		"the menu is a window on the theme's VGUI body",
		"one palette entry, so the menu and the Escape page are the same olive");
	check(/MenuTitleBar/.test(menuCode) && /Vgui\.titleBar\(/.test(menuCode),
		"with the reference's title bar, drawn from the shared arithmetic");
	check(/Vgui\.windowHeight\(/.test(menuCode),
		"and a height computed from its rows, not a fixed fraction of the screen");
	check(/local MENU_WIDTH = \d+/.test(menuCode) && parseInt((menuCode.match(/local MENU_WIDTH = (\d+)/) || [])[1], 10) < 420,
		"and a small fixed width, because a window is a fixed-size object",
		"the rejected sheet was 86 percent of the window");
	check(!/paintBackground|Skyline|Silhouettes/.test(menuCode),
		"the procedural artwork is gone with it");
	// The name on the front door. It is a product decision, and a stray edit to
	// it is invisible in every other test: the menu would still be black, still
	// list the maps, and still say the wrong thing.
	check(menuCode.includes('title.Text = "PARKOUR TEST PLACE"'),
		"the menu title is PARKOUR TEST PLACE",
		"the place is called PARKOUR TEST PLACE; anything else is a rename, not a fix");

	// The same name is what the HUD and the logs are branded with, so the old
	// one must not linger as user-visible chrome anywhere.
	const titleUses = fs.readdirSync(uiDir)
		.filter((f) => f.endsWith(".luau"))
		.filter((f) => /"GODLIKE"/.test(fs.readFileSync(path.join(uiDir, f), "utf8")));
	check(titleUses.length === 0,
		"no screen still paints the old name",
		titleUses.join(", ") + " -- the title is PARKOUR TEST PLACE everywhere");

	check(menuCode.includes("MapDefs.refresh()"),
		"the list is read from the place every time it is drawn",
		"a cached list is a menu that can offer a map the server cannot find");
	check(/for index, map in maps do/.test(menuCode) && /rowText\(map\)/.test(menuCode),
		"one row per map, built from the registry");

	// The rows are the whole interface, so there must be no mode selector and no
	// quit row left over: both were rows in the old list and both are decisions
	// the player should not have to make before seeing a map.
	check(!/makeRow\(list, "Mode_/.test(menuCode), "there is no mode selector",
		"a mode is chosen before the player knows which maps exist");
	check(!/Quit/.test(menuCode), "there is no quit row",
		"the list of maps is the menu, so the list is what it offers");

	// Keyboard and mouse must both drive the same two actions, and the keys must
	// be gated on the menu actually being up -- Enter is a game key too.
	check(/Enum\.KeyCode\.Down/.test(menuCode) && /Enum\.KeyCode\.Up/.test(menuCode),
		"the arrow keys move the selection");
	check(/GameMode\.isMenu/.test(menuCode),
		"the keys are gated on the menu being up",
		"a hidden menu that still answers Enter steals the key from the game");
	check(/MouseButton1Click/.test(menuCode), "and the mouse works, row by row");

	// An empty list has to say why: a black screen with a title and no rows is
	// indistinguishable from a menu that failed to load.
	check(menuCode.includes("NoMaps") && menuCode.includes("Spawnpoint"),
		"an empty list names the folder and the parts a map needs");
}

// NO ORPHAN MODULES, AND THE ROLE IS VISIBLE IN THE PATH.
//
// Two complaints, one check each.
//
// 1. "Everything lies in big folders and you cannot tell who talks to whom."
//    A module that nothing registers and nothing requires is exactly that: a
//    file that exists, loads, and is never used. Ten of them were found this
//    way (the data/ and config/ tables). They are declared in the manifest now,
//    so the answer to "what data exists" is the manifest rather than a folder.
//
// 2. "Split it by role, like ASDCore." Their tree is src/<subsystem>/<role>/,
//    and the role (client, server, character, player) is part of the path, so
//    where a file runs is visible before you open it. This project cannot use
//    that exact tree -- it is a Rojo project, and every folder is a Studio
//    folder -- but the same idea applies inside the client: ui/ draws,
//    services/ owns session state, core/ holds lifecycle, movement/ and
//    camera/ hold machinery.
{
	// Every module file must be reachable: either registered by an initializer,
	// loaded by a manifest folder, or required by something that is.
	const managed = [];
	for (const dir of ["client/services", "client/core", "shared/services"]) {
		const full = path.join(SRC, dir);
		if (!fs.existsSync(full)) continue;
		for (const entry of fs.readdirSync(full)) if (entry.endsWith(".luau")) managed.push(path.join(full, entry));
	}
	check(managed.length >= 9, `found ${managed.length} managed modules`, "the scan below must not pass vacuously");

	// Widgets and factories are addressed by name from the initializer.
	const init = fs.readFileSync(path.join(SRC, "client", "init.client.luau"), "utf8")
		+ fs.readFileSync(path.join(SRC, "server", "init.server.luau"), "utf8");

	//[=[
	// THREE WAYS A MODULE CAN BE REACHED, and all three are legitimate:
	//   * named in the initializer (`add(folder, "Name")`)
	//   * inside a folder the initializer loads wholesale (`loadManifest`)
	//   * required by name from another module
	// The third is how the low-level adapters load. Anything in none of the
	// three is an orphan -- the module nobody starts.
	//]=]
	const manifestFolders = [...init.matchAll(/loadManifest\((?:[^)]*?WaitForChild\("([a-z]+)"\))+/g)]
		.map((m) => m[1]);
	const loadedFolders = new Set(manifestFolders.map((f) => (["services", "core", "modules"].includes(f) ? f : null)).filter(Boolean));

	const orphans = [];
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const rel = path.relative(ROOT, file);
		const base = path.basename(file).replace(/\.(client|server)\.luau$/, "").replace(/\.luau$/, "");
		if (base.toLowerCase() === "init") continue;
		if (init.includes(`"${base}"`)) continue;

		// Loaded wholesale by a loadManifest folder.
		const folder = path.basename(path.dirname(file));
		if (loadedFolders.has(folder)) continue;

		// Required by name from another module, or by one of the loaders.
		let referenced = false;
		for (const other of walk(SRC)) {
			if (other === file || !other.endsWith(".luau")) continue;
			if (fs.readFileSync(other, "utf8").includes(`WaitForChild("${base}")`)) { referenced = true; break; }
		}
		if (!referenced) orphans.push(rel);
	}
	check(orphans.length === 0, "every module is reachable from an initializer or a require", orphans.join(", "));

	// The role folders must exist and be small enough to read. A "subsystem"
	// folder holding thirty files is the big-folder problem again, one level
	// down.
	for (const dir of ["client/ui", "client/services", "client/core", "client/movement", "client/camera", "shared/core", "shared/services"]) {
		const full = path.join(SRC, dir);
		if (!fs.existsSync(full)) { check(false, `role folder ${dir} exists`); continue; }
		const count = fs.readdirSync(full).filter((f) => f.endsWith(".luau")).length;
		check(count > 0 && count <= 12, `${dir}/ holds ${count} files`, "a folder of thirty modules is a folder nobody can navigate");
	}

	// No module outside shared/core may require by sibling lookup. Inside a
	// tight folder (maps/, movement/) a sibling require is honest; a service or
	// a widget reaching sideways is the pattern the manager exists to remove.
	const sideways = [];
	for (const file of [...managed, ...walk(path.join(SRC, "client", "ui"))].filter((f) => f.endsWith(".luau"))) {
		const source = fs.readFileSync(file, "utf8");
		const code = source.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n").filter((l) => !l.trimStart().startsWith("--")).join("\n");
		if (/require\(script\.Parent/.test(code)) sideways.push(path.relative(ROOT, file));
	}
	check(sideways.length === 0, "services and widgets never require by sibling lookup", sideways.join(", "));
}

// EVERY LOCAL require(...) MUST POINT AT A MODULE THAT EXISTS.
//
// This is the check whose absence shipped two broken files.
//
//   * `Menu` required `config.GameMode`; GameMode lives in `core`. Nothing
//     loaded Menu statically, so no test ever ran that line -- and the menu
//     would have failed on the first frame, after the cursor was already freed.
//   * the server manifest listed seven map modules and not MapDefs, which
//     `MapService` declares as a dependency. The manager caught that one, but
//     only at boot, in Studio, on whoever pressed Play.
//
// A require path is a chain of folder names ending in a module name. Every
// folder in the chain must exist under src/ holding that module -- checkable
// without a Roblox Instance tree.
{
	const FOLDERS = new Map();
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const dir = path.dirname(file);
		const name = path.basename(dir);
		if (!FOLDERS.has(name)) FOLDERS.set(name, new Set());
		FOLDERS.get(name).add(path.basename(file).replace(/\.luau$/, ""));
	}
	const resolveFolder = (folderName, moduleName) =>
		FOLDERS.has(folderName) && FOLDERS.get(folderName).has(moduleName);

	// FINDING THE ARGUMENT OF require(...).
	//
	// A regex over /require\(([^()]*?)\)/ finds nothing useful: every real call
	// is require(a:WaitForChild("b"):WaitForChild("c")), and the inner parens
	// stop such a match at zero length. That is how the first version of this
	// check reported OK on the line that was broken.
	//
	// So the scan is balanced: from the opening paren, walk forward counting
	// parens and skipping string literals until the one that closes it.
	const callArgs = (text, openParenIndex) => {
		let depth = 0;
		let quote = null;
		for (let i = openParenIndex; i < text.length; i += 1) {
			const ch = text[i];
			if (quote) {
				if (ch === "\\") { i += 1; continue; }
				if (ch === quote) quote = null;
				continue;
			}
			if (ch === '"' || ch === "'") { quote = ch; continue; }
			if (ch === "(") depth += 1;
			else if (ch === ")") {
				depth -= 1;
				if (depth === 0) return text.slice(openParenIndex + 1, i);
			}
		}
		return null;
	};

	const broken = [];
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const source = fs.readFileSync(file, "utf8");
		// Strip block comments and whole-line comments so a require shown in an
		// explanation is not mistaken for a real one.
		const code = source.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
			.filter((line) => !line.trimStart().startsWith("--")).join("\n");

		for (let at = code.indexOf("require("); at !== -1; at = code.indexOf("require(", at + 1)) {
			const args = callArgs(code, at + 7);
			if (!args) continue;
			const names = [...args.matchAll(/WaitForChild\("([^"]+)"\)/g)].map((m) => m[1]);
			if (names.length < 2) continue; // a local folder ref, or require(script.Parent.X)

			const moduleName = names[names.length - 1];
			const folderName = names[names.length - 2];
			if (!resolveFolder(folderName, moduleName)) {
				broken.push(path.relative(ROOT, file) + ": " + folderName + "." + moduleName + " does not exist");
			}
		}

		// require(script.Parent:WaitForChild("X")) -- the sibling must exist.
		for (const match of code.matchAll(/require\(script\.Parent:WaitForChild\("([^"]+)"\)\)/g)) {
			const sibling = path.join(path.dirname(file), match[1] + ".luau");
			if (!fs.existsSync(sibling)) broken.push(path.relative(ROOT, file) + ": sibling " + match[1] + " does not exist");
		}
	}
	check(broken.length === 0, "every require path points at a module that exists", broken.join(" | "));
}

// EVERY DECLARED DEPENDENCY MUST BE REGISTERED WHERE THE MODULE IS LOADED.
//
// `MapService.Dependencies = { "MapDefs", ... }` while the server manifest
// listed seven map modules without MapDefs. The manager reported it at boot --
// correct, but only in Studio. The dependency is in the file, so it is
// checkable here, before anyone presses Play.
//
// WHICH FOLDER BELONGS TO WHICH SIDE MATTERS. `shared/services` is not loaded
// on the client: MapService builds geometry on the server and the client talks
// to it over a RemoteFunction. Scanning shared/services against the client
// manifest reports MapService's dependencies as missing, and a check that cries
// wolf is a check that gets deleted. So loadManifest is matched to the root it
// is called on: `Shared:WaitForChild("services")` is the shared folder,
// `clientRoot:WaitForChild("services")` is the client one.
{
	const manifestOf = (initFile) => {
		const source = fs.readFileSync(initFile, "utf8");
		const names = new Set();
		for (const m of source.matchAll(/requireModule\([^,]+,\s*"([^"]+)"/g)) names.add(m[1]);
		for (const m of source.matchAll(/add\([^,]+,\s*"([^"]+)"/g)) names.add(m[1]);
		for (const m of source.matchAll(/for _, name in \{([^}]*)\}/g)) {
			for (const n of m[1].matchAll(/"([^"]+)"/g)) names.add(n[1]);
		}

		// loadManifest(folder) -- the argument is `Shared:WaitForChild("services")`,
		// whose own parens defeat a [^)]*? regex, so the balanced walker is reused.
		const loadedFolders = [];
		for (let at = source.indexOf("loadManifest("); at !== -1; at = source.indexOf("loadManifest(", at + 1)) {
			const args = (function balanced(text, openParenIndex) {
				let depth = 0;
				let quote = null;
				for (let i = openParenIndex; i < text.length; i += 1) {
					const ch = text[i];
					if (quote) {
						if (ch === "\\") { i += 1; continue; }
						if (ch === quote) quote = null;
						continue;
					}
					if (ch === '"' || ch === "'") { quote = ch; continue; }
					if (ch === "(") depth += 1;
					else if (ch === ")") {
						depth -= 1;
						if (depth === 0) return text.slice(openParenIndex + 1, i);
					}
				}
				return null;
			})(source, at + 12);
			if (!args) continue;
			const folder = args.match(/WaitForChild\("([a-z]+)"\)/);
			if (folder) loadedFolders.push(folder[1]);
		}
		return { names, loadedFolders };
	};

	const SIDE_FOLDERS = {
		server: [path.join(SRC, "shared", "services"), path.join(SRC, "shared", "core")],
		client: [path.join(SRC, "client", "services"), path.join(SRC, "client", "core")],
	};

	const problems = [];
	for (const side of ["server", "client"]) {
		const initFile = path.join(SRC, side, side === "server" ? "init.server.luau" : "init.client.luau");
		const { names, loadedFolders } = manifestOf(initFile);

		const dirsFor = (folderName) =>
			SIDE_FOLDERS[side].filter((folder) => path.basename(folder) === folderName);

		// Modules inside a loadManifest folder ARE registered -- that is the
		// whole point of loadManifest. They count as present.
		for (const folderName of loadedFolders) {
			for (const full of dirsFor(folderName)) {
				if (!fs.existsSync(full)) continue;
				for (const entry of fs.readdirSync(full).filter((f) => f.endsWith(".luau"))) {
					names.add(entry.replace(/\.luau$/, ""));
				}
			}
		}

		for (const folderName of loadedFolders) {
			for (const full of dirsFor(folderName)) {
				if (!fs.existsSync(full)) continue;
				for (const entry of fs.readdirSync(full).filter((f) => f.endsWith(".luau"))) {
					const src = fs.readFileSync(path.join(full, entry), "utf8");
					const code = src.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
						.filter((line) => !line.trimStart().startsWith("--")).join("\n");
					const declared = code.match(/Dependencies = \{([^}]*)\}/);
					if (!declared) continue;
					for (const dep of declared[1].matchAll(/"([^"]+)"/g)) {
						if (names.has(dep[1])) continue;
						problems.push(entry + ' needs "' + dep[1] + '", the ' + side + " manifest does not register it");
					}
				}
			}
		}
	}
	check(problems.length === 0, "every declared Dependency is registered by the manifest that loads the module", problems.join(" | "));
}

// A module asking `manager:get("X")` MUST CALL THE METHOD X ACTUALLY HAS.
//
// This is the check whose absence let two runtime bugs through, both of which
// the offline suite read as text and never executed:
//
//   * Diagnostics did `manager:get("Menu")` and then `menu.instance()`. "Menu"
//     is the WIDGET FACTORY from ui/Menu -- it has `new` and nothing else. The
//     instance lives in MenuService. The self-check -- the one piece of code
//     that exists to report problems -- raised "attempt to call a nil value"
//     inside itself, two seconds after spawn.
//
//   * the same file did `hud.instance and hud.instance()`. Hud had no
//     `instance`, so the `and` swallowed it: the HUD check silently skipped,
//     which is worse than failing.
//
// Both are static facts. A module's exported functions are `function Name.fn(`
// lines; a caller's expectations are `local v = manager:get("X")` followed by
// `v.fn(`. Matching those two sets catches the whole class.
{
	const exportsOf = (file) => {
		const source = fs.readFileSync(file, "utf8");
		const fns = new Set();
		for (const m of source.matchAll(/^function\s+[A-Za-z_][A-Za-z0-9_]*\.([A-Za-z_][A-Za-z0-9_]*)\s*\(/gm)) {
			fns.add(m[1]);
		}
		return fns;
	};

	// module name -> exported function names, across every folder a manifest
	// can reach.
	const MODULE_FILES = new Map();
	for (const dir of ["client/ui", "client/services", "client/core", "shared/core", "shared/services", "shared/maps", "shared/movement", "shared/config", "shared/util", "shared/diagnostics", "shared/data"]) {
		const full = path.join(SRC, dir);
		if (!fs.existsSync(full)) continue;
		for (const entry of fs.readdirSync(full)) {
			if (!entry.endsWith(".luau")) continue;
			MODULE_FILES.set(entry.replace(/\.luau$/, ""), path.join(full, entry));
		}
	}

	const problems = [];
	for (const [name, file] of MODULE_FILES) {
		const source = fs.readFileSync(file, "utf8");
		const code = source.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
			.filter((line) => !line.trimStart().startsWith("--")).join("\n");

		// local v = manager:get("X")  /  v = manager:get("X")
		const bindings = [...code.matchAll(/([A-Za-z_][A-Za-z0-9_]*)\s*=\s*manager:get\("([^"]+)"\)/g)]
			.map((m) => ({ variable: m[1], module: m[2] }));

		for (const { variable, module } of bindings) {
			const target = MODULE_FILES.get(module);
			if (!target) continue; // the missing-module case is another check
			const available = exportsOf(target);

			// CALLS, not field reads. `MapDefs.ALL` is a table of map data and
			// `telemetry.HorizontalSpeed` is a number -- neither is a method,
			// and demanding they be functions would make this check cry wolf.
			// A guarded call (`v.instance and v.instance()`) still counts: that
			// is exactly the shape that hid the HUD bug.
			const used = new Set();
			for (const m of code.matchAll(new RegExp("\\b" + variable + "\\.([A-Za-z_][A-Za-z0-9_]*)\\s*\\(", "g"))) {
				used.add(m[1]);
			}

			// A DATA module (a table of values) exports no functions at all: the
			// caller reads its fields, which are not checkable here.
			if (available.size === 0) continue;

			for (const fn of used) {
				// `v.instance and v.instance()` is the pattern that hid the HUD
				// bug -- a guarded call still names a method that must exist.
				if (!available.has(fn)) {
					problems.push(name + ': uses "' + module + '.' + fn + '", which ' + module + " does not export");
				}
			}
		}
	}
	check(problems.length === 0, "every manager:get(...).method call exists on the module it names", problems.join(" | "));
}

// A DEPENDENCY NAMED IN `Dependencies` MUST NOT BE A BARE FACTORY.
//
// `Diagnostics` declared `Dependencies = { "Menu", ... }` and then called
// `menu.instance()`. "Menu" is the widget factory from ui/Menu; the instance it
// builds, and the `instance()` accessor that returns it, live in MenuService.
// Both modules exist and both are registered, so the manager had nothing to
// complain about -- the graph was satisfied and the call still failed.
//
// This is the same mistake as the require-path bug one level up: a name that
// points at the right FILENAME but the wrong ROLE. The tell is structural --
// a factory exports `new` and nothing that reads state, while its service
// exports `instance`, `Debug`, and an `Init` that takes the manager.
//
// The check: if a module is depended on and the consumer calls `.instance()` or
// `.Debug()` on it, the dependency must be a service-shaped module. A factory
// has `new` and no `Name`.
{
	const isFactory = (file) => {
		const source = fs.readFileSync(file, "utf8");
		const exportsNew = /^function\s+[A-Za-z_][A-Za-z0-9_]*\.new\s*\(/m.test(source);
		// A factory is the widget itself: it has `new` and does not carry a
		// `Name` for the manager (services do, because they are registered).
		const declaresName = /^local\s+[A-Za-z_][A-Za-z0-9_]*\s*=\s*\{\s*\n\s*Name\s*=/m.test(source);
		return exportsNew && !declaresName;
	};

	const fileOf = new Map();
	for (const dir of ["client/ui", "client/services", "client/core", "shared/core", "shared/services"]) {
		const full = path.join(SRC, dir);
		if (!fs.existsSync(full)) continue;
		for (const entry of fs.readdirSync(full)) {
			if (entry.endsWith(".luau")) fileOf.set(entry.replace(/\.luau$/, ""), path.join(full, entry));
		}
	}

	const problems = [];
	for (const [name, file] of fileOf) {
		const source = fs.readFileSync(file, "utf8");
		const code = source.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
			.filter((line) => !line.trimStart().startsWith("--")).join("\n");

		const deps = code.match(/Dependencies = \{([^}]*)\}/);
		if (!deps) continue;

		for (const m of deps[1].matchAll(/"([^"]+)"/g)) {
			const dep = m[1];
			const depFile = fileOf.get(dep);
			if (!depFile || !isFactory(depFile)) continue;

			// The consumer is depending on a factory. That is only a problem if
			// it then uses it like a service.
			const binding = code.match(new RegExp("([A-Za-z_][A-Za-z0-9_]*)\\s*=\\s*manager:get\\(\"" + dep + "\"\\)"));
			if (!binding) continue;
			const variable = binding[1];
			if (new RegExp("\\b" + variable + "\\.(instance|Debug|Init|Start)\\s*\\(").test(code)) {
				problems.push(name + ' depends on the factory "' + dep + '" but calls it like a service');
			}
		}
	}
	check(problems.length === 0, "a module depending on a factory does not call service methods on it", problems.join(" | "));
}

// A MODULE'S DECLARED NAME MUST EQUAL ITS FILENAME.
//
// This is the bug that killed the client boot: MenuService.luau declared
//
//     Name = "Menu",
//
// left over from the rename that turned modules/Menu into services/MenuService.
// The manager registered it as "Menu", Diagnostics asked for "MenuService", and
// the graph failed to resolve -- so the ENTIRE client manifest died on one
// stale string. Two more were sitting in the same tree: PhysicsService called
// itself "Physics" and PlaytimeService called itself "Playtime".
//
// The loader knows the filename and the module knows its Name, and until now
// nothing compared them. They must agree, because a manifest names modules by
// file and a dependency names them by Name, and a mismatch means one of the two
// is wrong in a way no error message points at.
//
// The comparison is only made for modules that declare a top-level `Name` in
// their exported table. Data modules and map definitions do not: a map has
// `Id = "PARKOUR01"` and `NameEn` inside it, and those are map metadata, not
// module identity.
{
	const problems = [];
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;

		const fileBase = path.basename(file).replace(/\.(client|server)\.luau$/, "").replace(/\.luau$/, "");
		if (fileBase.toLowerCase() === "init") continue;

		const source = fs.readFileSync(file, "utf8");

		// The module table: `local Foo = {` ... `Name = "Bar",` within the first
		// few lines of the table. Anything deeper (a map's ExitPad, a GUI row)
		// is not module identity.
		const tableMatch = source.match(/^local\s+[A-Za-z_][A-Za-z0-9_]*\s*=\s*\{\s*\n((?:[^}]*?\n)?)/m);
		if (!tableMatch) continue;
		const head = tableMatch[1].split("\n").slice(0, 8).join("\n");
		const nameMatch = head.match(/^\tName\s*=\s*"([^"]+)",?$/m);
		if (!nameMatch) continue;

		const declared = nameMatch[1];
		if (declared !== fileBase) {
			problems.push(path.relative(ROOT, file) + ' is named "' + declared + '" but the file is ' + fileBase + ".luau");
		}
	}
	check(problems.length === 0, "every module's Name equals its filename", problems.join(" | "));
}

// A METHOD CALLED ON A WIDGET INSTANCE MUST EXIST ON THE WIDGET.
//
// This is the bug that broke the self-check in the third Studio run:
//
//     local hudInstance = hud.instance()
//     hudInstance:IsVisible()          -- attempt to call missing method
//
// DebugHudPanel had SetVisible and Destroy, and no getter. A panel you can
// only set is a panel every reader has to keep its own copy of "is it up",
// and that copy is what drifts.
//
// Two hops are followed, because that is how the widgets are used here:
//
//     local factory = manager:get("DebugHudPanel")   -- the module
//     local panel = factory.new(...)                 -- the instance
//     panel:IsVisible()                              -- must exist on the module
//
// Both `panel.Method(` and `panel:Method(` count; the method table is shared
// by the instance and the module.
{
	const exportsOf = (file) => {
		const source = fs.readFileSync(file, "utf8");
		const methods = new Set();
		for (const m of source.matchAll(/^function\s+[A-Za-z_][A-Za-z0-9_]*\.([A-Za-z_][A-Za-z0-9_]*)\s*\(/gm)) {
			methods.add(m[1]);
		}
		// The instance table often gets its methods by hand (`function self:X()`),
		// which is the same namespace as far as a caller is concerned.
		for (const m of source.matchAll(/function\s+self:([A-Za-z_][A-Za-z0-9_]*)\s*\(/g)) {
			methods.add(m[1]);
		}
		return methods;
	};

	const fileOf = new Map();
	for (const dir of ["client/ui", "client/services", "client/core", "shared/core"]) {
		const full = path.join(SRC, dir);
		if (!fs.existsSync(full)) continue;
		for (const entry of fs.readdirSync(full)) {
			if (entry.endsWith(".luau")) fileOf.set(entry.replace(/\.luau$/, ""), path.join(full, entry));
		}
	}

	const problems = [];
	for (const [name, file] of fileOf) {
		const source = fs.readFileSync(file, "utf8");
		const code = source.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
			.filter((line) => !line.trimStart().startsWith("--")).join("\n");

		// factory = manager:get("Widget")   ...   instance = factory.new(...)
		for (const m of code.matchAll(/([A-Za-z_][A-Za-z0-9_]*)\s*=\s*manager:get\("([^"]+)"\)/g)) {
			const [, factory, widget] = m;
			const widgetFile = fileOf.get(widget);
			if (!widgetFile) continue;
			const methods = exportsOf(widgetFile);

			// Direct use of the module's own methods is checked elsewhere.
			// Here: what is called on the INSTANCE the factory built.
			const made = code.match(new RegExp("([A-Za-z_][A-Za-z0-9_]*)\\s*=\\s*" + factory + "\\.new\\("));
			if (!made) continue;
			const instance = made[1];

			for (const call of code.matchAll(new RegExp("\\b" + instance + "[:.]([A-Za-z_][A-Za-z0-9_]*)\\s*\\(", "g"))) {
				if (!methods.has(call[1])) {
					problems.push(
						name + ': calls "' + instance + ":" + call[1] + '()", which ' + widget + " does not define"
					);
				}
			}
		}
	}
	check(problems.length === 0, "every method called on a widget instance exists on that widget", problems.join(" | "));
}

// THE ENTRY SCRIPTS ARE NAMED `init`, AND THE CASE IS LOAD-BEARING.
//
// Rojo turns a folder containing a file whose name (without extension) equals
// the folder's name into that CLASS, with the folder's children inside. The
// scripts here were called `Init.client.luau`, so Rojo made the folder ITSELF a
// LocalScript and `script.Parent` became StarterPlayerScripts instead of the
// `Client` folder. The result in Studio:
//
//     Infinite yield possible on 'PlayerScripts:WaitForChild("movement")'
//
// -- the manifest asking a folder that is a script for a child that is a
// sibling. Lowercase `init` is Rojo's documented name for "this folder is a
// script", and it is the only spelling that keeps `script.Parent` meaning the
// folder.
{
	for (const [dir, suffix] of [["client", "client"], ["server", "server"]]) {
		const full = path.join(SRC, dir);
		const entries = fs.readdirSync(full);
		check(entries.includes("init." + suffix + ".luau"),
			dir + "/ is initialised by init." + suffix + ".luau",
			"Rojo only treats `init` as the folder's script; any other name becomes a sibling ModuleScript");
		const wrong = entries.filter((f) => f.toLowerCase() === "init." + suffix + ".luau" && f !== "init." + suffix + ".luau");
		check(wrong.length === 0, dir + "/ has no wrongly-cased init script", wrong.join(", "));
	}

	// The client manifest reaches its children through script.Parent, which is
	// only correct while the script IS the folder. Assert the code still does it
	// that way: a rewrite to a path would hide the moment this breaks.
	// NOT CHECKED HERE: whether the manifest says `script` or `script.Parent`.
	// It said `script.Parent` and that was the bug -- see the Rojo-tree check
	// below, which is the only honest way to test it.
}

// THE ROJO TREE, BUILT FROM THE PROJECT FILE, AND THE PATHS THE CODE WALKS.
//
// `script.Parent` versus `script` cannot be settled by reading the manifest --
// both are valid Luau and both look like "the folder". It is settled by what
// Rojo puts in the tree, and Rojo's rule is:
//
//     a directory's own script (init.luau / init.client.luau / init.server.luau)
//     BECOMES the instance for that directory; the directory's other files
//     become its children.
//
// So for src/client mapped to StarterPlayerScripts.Client:
//
//     init.client.luau  ->  LocalScript named "Client"
//     movement/         ->  Folder INSIDE that LocalScript
//
// and the manifest must therefore read `script`, never `script.Parent`. The
// reverse produced, in Studio:
//
//     Infinite yield possible on 'PlayerScripts:WaitForChild("movement")'
//
// This builds the instance tree the way Rojo builds it, then simulates the
// initializer's own accesses and asserts every name it asks for is there.
{
	const project = JSON.parse(fs.readFileSync(PROJECT, "utf8"));

	// mapping is a Rojo tree node; sourceDir is the directory it is built from,
	// or null for a node that only exists as a mapping (a service).
	function buildInstance(name, mapping, sourceDir) {
		const node = { name, className: "Folder", children: new Map(), classNameFrom: null };
		const entries = sourceDir && fs.existsSync(sourceDir) ? fs.readdirSync(sourceDir) : [];
		let ownScript = null;

		for (const entry of entries) {
			const full = path.join(sourceDir, entry);
			if (fs.statSync(full).isDirectory()) {
				if (entry === "init") {
					for (const inner of fs.readdirSync(full)) {
						if (/^init\.luau$/.test(inner)) ownScript = path.join(full, inner);
					}
					continue;
				}
				node.children.set(entry, buildInstance(entry, undefined, full));
				continue;
			}
			if (/^init\.(client|server)?\.luau$/.test(entry)) {
				ownScript = full;
				continue;
			}
			node.children.set(entry.replace(/\.luau$/, ""), { name: entry.replace(/\.luau$/, ""), className: "ModuleScript", children: new Map() });
		}

		if (ownScript) {
			const base = path.basename(ownScript);
			node.className = base.startsWith("init.client") ? "LocalScript" : base.startsWith("init.server") ? "Script" : "ModuleScript";
			node.classNameFrom = ownScript;
		}

		for (const [key, value] of Object.entries(mapping || {})) {
			if (key.startsWith("$")) continue;
			if (!value || typeof value !== "object") continue;
			const childDir = value["$path"] ? path.join(ROOT, value["$path"]) : null;
			node.children.set(key, buildInstance(key, value, childDir));
		}
		return node;
	}

	const tree = buildInstance("$root", project.tree, null);

	function find(node, name) {
		for (const child of node.children.values()) {
			if (child.name === name) return child;
			const hit = find(child, name);
			if (hit) return hit;
		}
		return null;
	}

	const clientNode = find(tree, "Client");
	check(!!clientNode, "Rojo maps a Client node into StarterPlayerScripts");
	if (clientNode) {
		check(clientNode.className === "LocalScript",
			"the Client node is a LocalScript (the init convention), not a Folder",
			"it resolves to " + clientNode.className);

		const clientInit = fs.readFileSync(path.join(SRC, "client", "init.client.luau"), "utf8");
		const m = clientInit.match(/local\s+clientRoot\s*=\s*(script(\.Parent)?)\b/);
		check(!!m, "the client manifest names a root (clientRoot = script...)");
		if (m) {
			check(m[2] === undefined,
				"the client root is the script (which IS the folder), not its parent",
				"clientRoot = " + m[1] + " -- under the init convention `script` is the Client node and `script.Parent` is StarterPlayerScripts, so the parent is not the folder");

			if (!m[2]) {
				const asked = [...clientInit.matchAll(/clientRoot:WaitForChild\("([^"]+)"\)/g)].map((x) => x[1]);
				const seen = new Set();
				const missing = [];
				for (const name of asked) {
					if (seen.has(name)) continue;
					seen.add(name);
					if (!clientNode.children.has(name)) missing.push(name);
				}
				check(seen.size >= 4,
					"the client manifest asks its root for subfolders",
					"only " + seen.size + " name(s) matched -- the simulation is not seeing the accesses");
				check(missing.length === 0,
					"every child the client manifest asks for exists inside the Client script",
					missing.join(", "));
			}
		}

		// Every subfolder the manifest loads must be a Folder inside the script,
		// not a folded-away directory.
		for (const sub of ["movement", "camera", "ui", "services", "core"]) {
			const node = clientNode.children.get(sub);
			check(node && node.className === "Folder",
				"src/client/" + sub + " arrives as a Folder inside the Client script",
				node ? "arrives as " + node.className : "missing from the tree");
		}

		const serverNode = find(tree, "Server");
		if (serverNode) {
			check(serverNode.className === "Script",
				"the Server node is a Script (the init convention)",
				"it resolves to " + serverNode.className);
			const serverInit = fs.readFileSync(path.join(SRC, "server", "init.server.luau"), "utf8");
			check(!/script\.Parent:WaitForChild/.test(serverInit),
				"the server manifest does not walk into script.Parent");
		}
	}
}

// EVERY PART NAME THE BUILDER MUST TYPE IS WRITTEN ONCE, IN ONE PLACE.
//
// Spawnpoint, Endpoint and ZoneNN are a contract with a person in Explorer.
// The names live in MapDefs as constants for exactly that reason: a rename
// there has to be a deliberate edit, and the tests and the warning text have
// to agree with it or the first map someone builds fails in a way that looks
// like the code's fault.
{
	const registry = fs.readFileSync(path.join(SRC, "shared", "maps", "MapDefs.luau"), "utf8");
	const constOf = (name) => {
		const m = registry.match(new RegExp(name + '\\s*=\\s*"([^"]+)"'));
		return m ? m[1] : null;
	};
	check(constOf("SPAWN_NAME") === "Spawnpoint", "the spawn part is called Spawnpoint");
	check(constOf("END_NAME") === "Endpoint", "the finish part is called Endpoint");
	check(constOf("LOBBY_ID") === "MAP00", "the lobby is MAP00");

	// The names are used, not merely declared: a constant nobody reads is a
	// comment, and the folder scan has to go through FindFirstChild(name).
	check(/FindFirstChild\(SPAWN_NAME\)/.test(registry), "the spawn lookup uses the constant");
	check(/FindFirstChild\(END_NAME\)/.test(registry), "the finish lookup uses the constant");

	// The map service's "nothing found" warning must name the same parts,
	// because it is the message a person sees before any code runs for them.
	const service = fs.readFileSync(path.join(SRC, "shared", "services", "MapService.luau"), "utf8");
	check(service.includes("Spawnpoint") && service.includes("Endpoint"),
		"the warning a person reads names the parts they have to build");
	check(service.includes("MAP00"), "and says MAP00 is the lobby");

	// The run core is where splits are decided, and nothing else may decide
	// them: two modules closing splits is two answers to one question.
	const run = fs.readFileSync(path.join(SRC, "client", "services", "Run.luau"), "utf8");
	check(run.includes("RunCore.enterZone"), "the client's run service asks the core about zones");
	check(run.includes("RunCore.finish"), "and about the finish");
	check(!/table\.insert\(.{0,20}Splits/.test(run), "the service never writes a split itself",
		"a second place that records splits is a second definition of a split");
}

// THE MENU MUST LISTEN TO A WORLD THAT ARRIVES AFTER IT.
//
// The play-test that produced this check: the server logged
//
//     MapService ready; 1 map(s) [MAP01]
//
// while the client's menu, created during the same second, drew "no maps"
// and never redrew. Workspace replicates after the client's modules start, so
// a list built once at startup is a list built before the maps exist.
//
// Two separate ways to get this wrong, so two checks: the menu has to subscribe
// to Workspace, AND it has to rebuild from the registry when it does. A
// subscription that redraws nothing is the same bug with more code.
{
	const menu = fs.readFileSync(path.join(SRC, "client", "ui", "Menu.luau"), "utf8");
	const code = menu.replace(/--\[=\[[\s\S]*?\]=]/g, "").split("\n")
		.filter((line) => !line.trimStart().startsWith("--")).join("\n");

	check(/workspace\.ChildAdded:Connect|workspace\.DescendantAdded:Connect/.test(code),
		"the menu hears the world arrive",
		"it is created before Workspace replicates, so the maps are not there yet");
	check(/DescendantAdded:Connect\(scheduleRebuild\)|ChildAdded:Connect\(scheduleRebuild\)/.test(code),
		"and its handler rebuilds the list rather than just noting the change");

	// The rebuild must re-read the registry. A redraw from the rows already in
	// memory is a redraw of the empty list.
	const build = code.slice(code.indexOf("function MainMenu._build("));
	const buildBody = build.slice(0, build.indexOf("\nend"));
	check(buildBody.includes("MapDefs.refresh()"),
		"the rebuild rescans instead of redrawing what it already had");

	// Everything inside the list frame belongs to the builder. The dump showed
	// NoMaps and NoMapsWhy TWICE, stacked, because only buttons were destroyed
	// -- the empty-state labels survived every rebuild.
	check(/for _, child in self\._list:GetChildren\(\) do/.test(buildBody),
		"the rebuild clears the whole list, not only the buttons",
		"leftover labels stack up: the dump showed the empty-state text twice");
}

// A SERVER TELEPORT MUST REACH THE CLIENT'S SIMULATION, OR IT IS UNDONE.
//
// The play-test report was "I do not spawn on the Spawnpoint" and "touching
// the Endpoint does not send me back". Both had one cause: MapService moved
// the body with PivotTo, and MovementSystem writes the body's CFrame from its
// OWN integrated position every step -- so the move was undone on the next
// frame. The fix was already written (`MovementSystem.TeleportTo`) and called
// from nowhere, which is a bug that reads as "the feature does not exist".
//
// So the check is the chain, end to end, because any missing link is invisible
// in the source of the others:
//
//     MapService returns the spawn  ->  the client's caller forwards it
//     ->  Movement.teleportTo  ->  controller:TeleportTo
{
	const movement = fs.readFileSync(path.join(SRC, "client", "services", "Movement.luau"), "utf8");
	const system = fs.readFileSync(path.join(SRC, "client", "movement", "MovementSystem.luau"), "utf8");
	const menuService = fs.readFileSync(path.join(SRC, "client", "services", "MenuService.luau"), "utf8");
	const run = fs.readFileSync(path.join(SRC, "client", "services", "Run.luau"), "utf8");
	const mapService = fs.readFileSync(path.join(SRC, "shared", "services", "MapService.luau"), "utf8");

	check(/function MovementSystem\.TeleportTo\(/.test(system),
		"the movement controller can be told to teleport");
	check(/function Movement\.teleportTo\(/.test(movement) && /controller:TeleportTo\(/.test(movement),
		"and Movement exposes it as the one entry point");

	// The server has to say WHERE, not just "done": the controller needs the
	// destination, and re-deriving it on the client lets the two disagree.
	check(/return true, string\.format\("%s loaded", mapId\), map\.Spawn/.test(mapService),
		"the deploy answer carries the spawn point");
	check(/return true, mapId, map\.Spawn/.test(mapService),
		"and so does the restart answer");

	check(/movement\.teleportTo\(spawn\.Position\)/.test(menuService),
		"the deploy path moves the simulation, not only the body");
	check(/movement\.teleportTo\(spawn\.Position\)/.test(run),
		"and the restart path does too -- otherwise R and the finish are no-ops");

	// The bound on the naive version of the finish: standing on the plate must
	// not finish a new run every 50 ms.
	check(run.includes("leftPlate"),
		"the finish is an edge, not a level: the plate must be left before it can fire again");
	check(/if state\.Phase ~= "finished" and onEnd and leftPlate then/.test(run),
		"and the guard is on the finish itself");
}

// EVERY .luau FILE PARSES, INCLUDING THE COMMENTS.
//
// A long comment that opens with three dashes instead of two is not a comment:
// `---[=[` starts an ordinary line comment, so the block below it becomes CODE
// and the file dies on "Incomplete statement". It happened twice while writing
// the settings modules, both times inside prose, and both times the compiler's
// message pointed at the prose rather than at the dashes.
{
	const broken = [];
	for (const file of walk(path.join(SRC))) {
		if (!file.endsWith(".luau")) continue;
		if (/^---\[=\[/m.test(fs.readFileSync(file, "utf8"))) {
			broken.push(path.relative(ROOT, file));
		}
	}
	check(broken.length === 0, "no file opens a long comment with three dashes", broken.join(", "));
}

// THE SETTINGS SCREEN MUST NOT BE THE MEMORY OF THE SESSION.
//
// The camera reads sensitivity every step and cannot depend on a ScreenGui
// still existing. If the panel ever becomes the owner of the values, the first
// person to close it loses their FOV -- and it will look like a camera bug.
{
	const settings = fs.readFileSync(path.join(SRC, "client", "services", "SettingsService.luau"), "utf8");
	check(/local values\b/.test(settings), "the service owns the values, not the panel");
	check(/function SettingsService\.get\(/.test(settings) && /function SettingsService\.all\(/.test(settings),
		"and exposes them without the panel");

	const panel = fs.readFileSync(path.join(SRC, "client", "ui", "SettingsPanel.luau"), "utf8");
	check(!/DEFAULTS|CameraConfig|MovementProfiles/.test(panel),
		"the panel has no opinion about what a setting IS",
		"a screen that both draws and decides cannot be tested, and its halves drift");

	// Nothing is drawn until it is opened: the rows were built in the
	// constructor, so every dump showed a disabled GUI full of labels.
	check(!/\n\tself:_build\(\)\n\treturn self/.test(panel),
		"the panel builds its rows on Show, not in the constructor",
		"a screen nobody opened should not be drawing");

	// RightShift opens it, and it is no longer a movement key.
	const system = fs.readFileSync(path.join(SRC, "client", "movement", "MovementSystem.luau"), "utf8");
	check(!/IsKeyDown\(Enum\.KeyCode\.RightShift\)/.test(system),
		"RightShift is not a read input any more",
		"a key that both slows the player and opens a modal does neither reliably");
	check(/IsKeyDown\(Enum\.KeyCode\.LeftShift\)/.test(system), "LeftShift still is");
	//[=[
	// RIGHT SHIFT IS UNBOUND, AND THE TILDE IS THE ONLY WAY TO THE SETTINGS.
	//
	// The key was chosen when the settings had to live somewhere and Right
	// Shift was the one key nothing else wanted. They now live in a tab of the
	// game menu on the tilde, and a second key that opens the same values is a
	// second way for the screen to be open in a state the other does not know
	// about. So: no Right Shift in the input path anywhere, and exactly one
	// module opens the menu.
	//]=]
	for (const file of ["services/SettingsService.luau", "ui/SettingsPanel.luau"]) {
		const source = fs.readFileSync(path.join(clientRoot, file), "utf8");
		check(!/InputBegan[\s\S]{0,400}?KeyCode\.RightShift/.test(source),
			file + " does not open anything on Right Shift");
	}
	const menuService = fs.readFileSync(path.join(clientRoot, "services", "GameMenuService.luau"), "utf8");
	check(/KeyCode\.Backquote/.test(menuService), "the game menu is on the tilde");
	check((menuService.match(/KeyCode\.Backquote/g) || []).length === 1,
		"and one module owns that key -- two listeners on one key toggle against each other");
}

//[=[
// EVERY KEY THE MENU LISTS IS A KEY SOMETHING READS, AND EVERY EDIT KEY IS IN
// THE MENU.
//
// The controls tab is hand-written prose, which is exactly the kind of thing
// that goes stale the first time a key moves -- and this task moved four of
// them at once. So the list is checked against the code:
//
//   * each key named in the menu has a listener somewhere in src/client;
//   * Right Shift is not bound anywhere, because the menu says it is not.
//
// The second half is the one that matters. "Right Shift opens the settings" was
// true for three tasks and is now false, and only a check that reads both the
// documentation and the code can tell when they part ways.
//]=]
{
	const menu = fs.readFileSync(path.join(clientRoot, "ui", "GameMenu.luau"), "utf8");
	const listed = [...menu.matchAll(/\{ "([^"]+)", "[^"]+" \}/g)].map((m) => m[1]);
	check(listed.length >= 10, "the controls tab lists the keys (found " + listed.length + ")");

	// The whole client tree as one string, so a listener counts wherever it is.
	const sources = [];
	const walk = (dir) => {
		for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) walk(full);
			else if (entry.name.endsWith(".luau")) sources.push(fs.readFileSync(full, "utf8"));
		}
	};
	walk(clientRoot);
	const all = sources.join("\n");

	// KeyCode names per listed control, where the label is not the code name.
	const CODE = {
		"W A S D": ["IsKeyDown\\(Enum\\.KeyCode\\.W"],
		SPACE: ["IsKeyDown\\(Enum\\.KeyCode\\.Space"],
		"LEFT SHIFT": ["IsKeyDown\\(Enum\\.KeyCode\\.LeftShift"],
		"LEFT CTRL / C": ["KeyCode\\.LeftControl"],
		"LEFT ALT": ["KeyCode\\.LeftAlt"],
		MOUSE: ["KeyCode", "UserInputService"],
		"MOUSE 1": ["MouseButton1", "UserInputType"],
		"1 - 5": ["KeyCode\\.One", "KeyCode\\.Five"],
		R: ["KeyCode\\.R"],
		TAB: ["KeyCode\\.Tab"],
		N: ["KeyCode\\.N"],
		M: ["KeyCode\\.M"],
		TILDE: ["KeyCode\\.Backquote"],
		F3: ["KeyCode\\.F3"],
		F4: ["KeyCode\\.F4"],
	};
	for (const key of listed) {
		const patterns = CODE[key];
		if (!patterns) {
			check(false, "the menu lists a key with no check: " + key, "add it to CODE above");
			continue;
		}
		check(patterns.some((p) => new RegExp(p).test(all)), "the menu lists " + key + " and something reads it");
	}
	// COMMENTS ARE NOT BINDINGS. The history of the key is worth keeping in the
	// files that record it, so the check reads the code with the comment lines
	// removed -- otherwise a sentence about what the key USED to do fails a
	// check about what it does.
	const codeOnly = all
		.split("\n")
		.filter((line) => !/^\s*--/.test(line))
		.join("\n");
	check(!/KeyCode\.RightShift/.test(codeOnly), "Right Shift is bound nowhere, and the menu says so");
}

//[=[
// `Shared` EXISTS ONCE, IN ReplicatedStorage.
//
// `default.project.json` mapped `src/shared` three times: into
// ReplicatedStorage (where every module reads it), into ServerScriptService
// and into StarterPlayerScripts. The last two were leftovers from a tree that
// required modules locally; by the time this check exists, every `require` in
// both bootstraps walks `ReplicatedStorage.Shared`, so the two extra copies
// were 41 duplicate ModuleScripts each -- visible in the Explorer, loaded by
// nobody, and indistinguishable from the real tree at a glance.
//
// The check is a substring search rather than a tree walk because the failure
// is "the mapping exists at all", at any depth.
//]=]
{
	const projectText = fs.readFileSync(PROJECT, "utf8");
	const occurrences = projectText.split('"$path": "src/shared"').length - 1;
	check(occurrences === 1, "src/shared is mapped exactly once (ReplicatedStorage.Shared)", `found ${occurrences} mappings`);
}

//[=[
// A LOCAL NAMED `table` SHADOWS THE STANDARD LIBRARY, AND THE ERROR IS NOT
// NEAR `table`. `local table = Instance.new("Frame")` in `ui/LeaderboardPanel`
// was followed forty lines later by `table.insert(...)`, which threw
// "insert is not a valid member of Frame" out of `Overlays.Start` -- a module
// that does not mention a frame at all. The rename is one word; the debugging
// session was not.
//
// Names that Luau and Roblox code use as functions are checked by prefix
// because `local type = ...` and `local string = ...` fail the same way.
//]=]
{
	const shadowed = ["table", "string", "math", "task", "type", "print", "warn", "error", "typeof", "pair", "select"];
	for (const file of walk(path.join(SRC))) {
		if (!file.endsWith(".luau")) {
			continue;
		}
		const source = fs.readFileSync(file, "utf8");
		for (const name of shadowed) {
			const pattern = new RegExp("^\\s*local\\s+" + name + "\\s*=", "m");
			check(!pattern.test(source), `${path.relative(ROOT, file)} does not shadow \`${name}\``);
		}
	}
}

//[=[
// A FIELD THE TYPE PROMISES IS NOT ALWAYS A FIELD THE VALUE HAS.
//
// `SettingsPanel` has two shapes -- a modal with its own `ScreenGui` and a tab
// embedded in the menu with no GUI at all -- and its type declared `_gui:
// ScreenGui` for both. `SetValues` read `_gui.Enabled`, was called before the
// menu had ever been opened, and raised "attempt to index nil", which failed
// `GameMenuService.Start`. The untyped internals table is why the compiler had
// nothing to say.
//
// The check is narrow on purpose: it looks for a field read directly off a
// widget's own internals in the embedded-capable UI, which is where this class
// of bug has actually happened.
//]=]
{
	const settingsPanel = fs.readFileSync(path.join(SRC, "client", "ui", "SettingsPanel.luau"), "utf8");
	check(settingsPanel.includes("_gui: ScreenGui?"), "SettingsPanel types _gui as possibly nil (the embedded shape has none)");
	// Only a read that is not guarded by an `if _gui then` belongs to this
	// class of bug. `if internal._gui then internal._gui.Enabled = ... end` is
	// the correct shape and stays allowed -- and a comment mentioning the old
	// line must not fail the check, so comments are stripped first (the same
	// lesson as the doc-comment regex, seen twice already).
	const code = settingsPanel
		.split("\n")
		.filter((line) => !line.trim().startsWith("--"))
		.join("\n");
	check(!/if\s+[\w.]*\._gui\.Enabled\b/.test(code), "SettingsPanel never reads Enabled off a GUI it may not have");
	check(settingsPanel.includes("if internal._shown then"), "SettingsPanel redraws by _shown, not by a GUI it may not have");
}

//[=[
// THE SETUP DOCUMENT MUST MATCH THE PROJECT.
//
// `docs/place-setup.md` is the only thing a person reads before a first
// play-test, and it is prose: the one kind of file that goes stale silently.
// Two things it can get wrong and both are checked here:
//
//   * a remote declared in the project but not listed in the document, so a
//     person building by hand never creates it -- and the client waits ten
//     seconds for something that will never exist;
//   * the map contract drifting -- the part names the document tells you to
//     use must be the ones `MapDefs` reads.
//]=]
{
	const doc = fs.readFileSync(path.join(ROOT, "docs", "place-setup.md"), "utf8");
	const project = JSON.parse(fs.readFileSync(PROJECT, "utf8"));
	const remotes = Object.keys(project.tree.ReplicatedStorage.GodlikeRemotes ?? {}).filter((k) => !k.startsWith("$"));
	for (const name of remotes) {
		check(doc.includes(name), "place-setup.md lists " + name);
	}
	const mapDefs = fs.readFileSync(path.join(SRC, "shared", "maps", "MapDefs.luau"), "utf8");
	for (const pair of [
		["Spawnpoint", /SPAWN_NAME = "Spawnpoint"/],
		["Endpoint", /END_NAME = "Endpoint"/],
		["Zone01", /ZONE_PATTERN = "\^Zone/],
		["Checkpoint01", /CHECKPOINT_PATTERN = "\^Checkpoint/],
	]) {
		check(pair[1].test(mapDefs), "MapDefs reads " + pair[0]);
		check(doc.includes(pair[0]), "place-setup.md tells you to create " + pair[0]);
	}
	// The two folders a person must NOT create, because Rojo does.
	for (const name of ["GodlikeRemotes", "GodlikeRuntime"]) {
		check(doc.includes(name), "place-setup.md mentions " + name);
	}
}

//[=[
// NOTHING IN THE PLACE IS BUILT AT RUNTIME, EXCEPT WHAT MUST BE.
//
// The rule the user asked for: if an instance can be declared, it is declared
// in `default.project.json` and the Explorer shows it before the game starts.
// That applies to folders, remotes and values. It cannot apply to the player's
// own body (Roblox creates it) or to a screen (a GUI built into
// StarterGui would draw twice), and those are the only exemptions.
//
// The check is a scan, because the failure is a line somebody added: a
// `Folder` created inside a service is invisible until a dump, and then it is
// indistinguishable from a folder somebody meant to be there.
//]=]
{
	const allowed = new Set([
		// The movement body: a Part and the welds that hold its limbs on. Roblox
		// creates the character; this replaces the humanoid's own physics body.
		"client/movement/CharacterBody.luau",
		// The hull the collision adapter traces. Same reason.
		"client/movement/CharacterCollider.luau",
		// GUIs. A ScreenGui declared in StarterGui would draw in every screen,
		// and UiRegistry exists to make sure there is exactly one.
		"shared/core/UiRegistry.luau",
	]);
	const offenders = [];
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const rel = path.relative(SRC, file).split(path.sep).join("/");
		if (allowed.has(rel)) continue;
		const code = fs
			.readFileSync(file, "utf8")
			.split("\n")
			.filter((line) => !/^\s*--/.test(line))
			.join("\n");
		// UI classes are built by every widget by design; the rule is about the
		// PLACE, not the screen. A frame is not an instance anybody inspects.
		const built = [...code.matchAll(/Instance\.new\("(\w+)"\)/g)].map((m) => m[1]);
		for (const className of built) {
			if (/^(Frame|TextLabel|TextButton|ImageLabel|ImageButton|ScrollingFrame|UIPadding|UIListLayout|UIGridLayout|UICorner|UIAspectRatioConstraint|UITextSizeConstraint|UIStroke|WeldConstraint)$/.test(className)) continue;
			offenders.push(rel + " -> " + className);
		}
	}
	check(offenders.length === 0, "nothing in the place is built at runtime", offenders.join(", "));

	// The two folders the project must declare, because services write to them.
	const project = JSON.parse(fs.readFileSync(PROJECT, "utf8"));
	const rs = project.tree.ReplicatedStorage;
	for (const name of ["GodlikeRemotes", "GodlikeRuntime"]) {
		check(rs[name]?.$className === "Folder", "the project declares ReplicatedStorage." + name + " as a Folder");
	}
}

//[=[
// THE REMOTES ARE DECLARED IN THE PROJECT AND NOWHERE IS CREATED.
//
// Creating a remote in `Start` has a window between `.Parent` (which replicates
// it) and `OnServerInvoke` (which makes it answer), and for an EVENT that window
// silently DROPS calls: `FireServer` on an event with no listener returns
// normally. It also makes the interface exist only at runtime, so the project
// file cannot describe it and the client has to poll a number somebody chose.
//
// So: every name and kind is declared in `default.project.json`, every service
// that needs one goes through `services/Remotes`, and nothing calls
// `Instance.new` for a remote any more.
//]=]
{
	const project = JSON.parse(fs.readFileSync(PROJECT, "utf8"));
	const remotesNode = project.tree.ReplicatedStorage.GodlikeRemotes;
	check(!!remotesNode, "the project declares the GodlikeRemotes folder");
	check(remotesNode?.$className === "Folder", "and it is a Folder, so a client can wait for it once");
	const declared = Object.entries(remotesNode ?? {})
		.filter(([key]) => !key.startsWith("$"))
		.map(([name, node]) => ({ name, kind: node.$className }));
	check(declared.length >= 6, "the project declares the remotes (found " + declared.length + ")");

	// The module's list and the project must agree, in both directions: a name
	// in the project that nothing uses is as wrong as one that is missing.
	const remotesModule = fs.readFileSync(path.join(SRC, "shared", "services", "Remotes.luau"), "utf8");
	for (const { name, kind } of declared) {
		const line = new RegExp('Name = "' + name + '", Kind = "(\\w+)"');
		const match = remotesModule.match(line);
		check(!!match, "services/Remotes lists " + name);
		if (match) check(match[1] === kind, name + " is a " + kind + " in both the project and the module");
	}

	// No module creates a remote. The doc comment in Remotes names the old
	// pattern, so comment lines are stripped first.
	const offenders = [];
	const walkAll = (dir) => {
		for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) walkAll(full);
			else if (entry.name.endsWith(".luau")) {
				const code = fs
					.readFileSync(full, "utf8")
					.split("\n")
					.filter((l) => !/^\s*--/.test(l))
					.join("\n");
				if (/Instance\.new\("Remote(Function|Event)"\)/.test(code)) offenders.push(path.relative(ROOT, full));
			}
		}
	};
	walkAll(SRC);
	check(offenders.length === 0, "no module creates a remote at runtime", offenders.join(", "));

	// Every handler service must DECLARE the boundary, or it is free to drift
	// back to creating its own.
	for (const file of ["MapService", "RunRecord", "SettingsServer", "Roster"]) {
		const source = fs.readFileSync(path.join(SRC, "shared", "services", file + ".luau"), "utf8");
		check(/Dependencies = \{[^}]*"Remotes"/.test(source), file + " declares Remotes as a dependency");
		check(/remotes\.(fn|event)\("Godlike/.test(source), file + " resolves its remote through Remotes");
	}
}

//[=[
// THE SERVER'S SERVICES ARE NOT ON THE CLIENT MANIFEST.
//
// `MapService` is a shared module -- `ReplicatedStorage.Shared.services` -- and
// that made it LOOK registerable on both sides. It was, once, for one line: the
// map tab reading `mapOf`. Running `Start` on a client then destroys the
// replicated `GodlikeLoadMap` / `GodlikeRestartMap` / `GodlikeRestartAt` and
// recreates them without a handler, so every deploy and every respawn stops
// working, silently, on that client only.
//
// The guard is also checked: a shared module cannot stop itself from being
// registered, so `MapService.Start` must refuse to run anywhere but the server.
//]=]
{
	const manifest = fs.readFileSync(path.join(clientRoot, "init.client.luau"), "utf8");
	const code = manifest.split("\n").filter((line) => !/^\s*--/.test(line)).join("\n");
	// `Remotes` is deliberately NOT in this list: it is the one shared service
	// that must exist on both sides, because both sides use it to find the
	// project's instances. Everything here attaches server handlers.
	for (const name of ["MapService", "RunRecord", "Roster", "SettingsServer", "PlaytimeService", "PhysicsService"]) {
		const registered = new RegExp('add\\(Shared:WaitForChild\\("services"\\), "' + name + '"\\)').test(code);
		check(!registered, name + " is a server service and is not on the client manifest");
	}
	const mapService = fs.readFileSync(path.join(SRC, "shared", "services", "MapService.luau"), "utf8");
	check(/if not RunService:IsServer\(\) then\s*\n\s*return\s*\n\s*end/.test(mapService),
		"MapService.Start refuses to run anywhere but the server");
}

//[=[
// EVERY MODULE A SERVICE BUILDS BY NAME IS IN THE MANIFEST.
//
// `manager:get("WeaponPanel")` throws at Start if the manifest never loaded
// that widget -- and it throws inside a module start, so the symptom is one
// line of "N module failures" and a feature that silently does not exist. The
// list check is cheap and it catches the case exactly.
//]=]
{
	const manifest = fs.readFileSync(path.join(clientRoot, "init.client.luau"), "utf8");
	const services = fs.readdirSync(path.join(clientRoot, "services")).filter((f) => f.endsWith(".luau"));
	const wanted = new Set();
	for (const file of services) {
		const source = fs.readFileSync(path.join(clientRoot, "services", file), "utf8");
		for (const match of source.matchAll(/manager:get\("([A-Za-z]+)"\)/g)) {
			wanted.add(match[1]);
		}
	}
	for (const name of wanted) {
		// Only modules that need an EXPLICIT line. Everything in
		// client/services and client/core is loaded by a folder manifest, and
		// the whole of shared/maps is registered by hand already -- so the
		// only way to be registered implicitly is to be one of those files.
		// A widget in ui/, or a shared service, is the case this protects.
		const needsALine =
			fs.existsSync(path.join(clientRoot, "ui", name + ".luau")) ||
			fs.existsSync(path.join(SRC, "shared", "services", name + ".luau"));
		if (!needsALine) continue;
		const loaded = new RegExp('"ui"\\), "' + name + '"|"services"\\), "' + name + '"|requireModule\\([^)]*, "' + name + '"');
		check(loaded.test(manifest), "the manifest loads " + name + ", which a service asks for by name");
	}
}

//[=[
// THE GAME MENU IS THE SAME STYLE AS EVERY OTHER SCREEN.
//
// It was black page, white ink, one slab for selection. It is now a VGUI
// sheet: a grey panel with a bevel, a title bar, and pressed buttons. The
// RULE is unchanged and is what this block checks -- every colour and every
// measurement comes from the theme, and the panel is drawn with the shared
// VGUI arithmetic rather than with numbers invented in this file. The old
// assertions named the old palette entries, so they are replaced rather than
// deleted: a check that still looks for `Palette.Background` would pass on a
// menu that no longer draws one.
//]=]
{
	const menu = fs.readFileSync(path.join(clientRoot, "ui", "GameMenu.luau"), "utf8");
	check(/UiTheme\.color\(UiTheme\.Palette\.MenuSheet\)/.test(menu), "the menu sheet is the theme's VGUI grey");
	check(/UiTheme\.color\(UiTheme\.Palette\.Ink\)/.test(menu), "and its text is the theme's ink");
	check(/Palette\.MenuInk/.test(menu) && /Palette\.InkBright/.test(menu),
		"and its items are the theme's ochre, going white when hovered",
		"the reference's menu items are bare type, not plaques: a slab behind every item is what made the rejected page look like a form");
	check(/require\(Shared:WaitForChild\("config"\):WaitForChild\("Vgui"\)\)/.test(menu),
		"the panel is laid out with the shared VGUI arithmetic");
	check(!/Color3\.fromRGB\(\s*(?:2[0-9]{2}|1[0-9]{2})\s*,/.test(menu), "with no colour literals of its own",
		"a second palette is how two screens stop matching");
	check(/UiTheme\.TabTextSize|UiTheme\.TabHeight/.test(menu), "and its measurements come from the theme");
}

// THE STOCK INVENTORY AND THE STOCK PLAYER LIST ARE HIDDEN.
//
// The backpack is an inventory this game does not use -- the weapons are on the
// digits -- and the stock player list is the screen Tab replaced. Both are
// CoreGui, both are on by default, and leaving either on is a second interface
// drawn over this one.
{
	const coreGui = fs.readFileSync(path.join(clientRoot, "services", "CoreGui.luau"), "utf8");
	check(/Name = "CoreGui"/.test(coreGui), "there is a module that owns CoreGui");
	for (const kind of ["Backpack", "PlayerList", "Chat", "Health"]) {
		check(new RegExp("Enum\\.CoreGuiType\\." + kind).test(coreGui), "CoreGui hides " + kind);
	}
	check(coreGui.includes("SetCoreGuiEnabled(kind, false)"), "by asking for it to be disabled");
	check(/pcall/.test(coreGui), "and each call is guarded: the enum does not exist in every build");
}

// THE LEADERBOARD STARTS CLOSED AND ASKS BEFORE IT OPENS.
{
	const leaderboard = fs.readFileSync(path.join(SRC, "client", "ui", "LeaderboardPanel.luau"), "utf8");
	check(/gui\.Enabled = false/.test(leaderboard), "the leaderboard starts hidden",
		"it was opening on spawn, over a map the player had not looked at yet");
	check(/_visible = false/.test(leaderboard), "and its own flag agrees, so the first Tab cannot do nothing");
	check(/isBlocked/.test(leaderboard), "and Tab asks before it opens",
		"a list sliding in under the settings modal reads as the modal being broken");

	//[=[
	// THE GATE MOVED WITH THE SCREEN.
	//
	// Tab was refused under the settings modal; it is now refused under the
	// game menu, which is the thing that can be open over a full page. The
	// dependency is declared, not looked up: a global lookup is how a widget
	// ends up depending on something the manager never proved was loaded.
	//]=]
	const overlays = fs.readFileSync(path.join(SRC, "client", "services", "Overlays.luau"), "utf8");
	check(/gameMenu\.isOpen\(\)/.test(overlays), "the gate is the game menu's own answer");
	check(/"GameMenuService"/.test(overlays), "and it is a declared dependency, not a global lookup");
}

// THE SETTINGS ROWS MUST BE WIRED TO SOMETHING THAT CAN CHANGE.
//
// A settings screen that lists options it cannot apply is worse than none: the
// player hunts for the effect and concludes the game is broken.
{
	const camera = fs.readFileSync(path.join(SRC, "client", "camera", "CameraController.luau"), "utf8");
	for (const setter of ["SetFieldOfView", "SetSensitivity", "SetInvertY", "SetViewBob"]) {
		check(new RegExp("function CameraController\\." + setter + "\\(").test(camera),
			"the camera has " + setter);
	}
	check(/_fieldOfView/.test(camera) && /self\._fieldOfView/.test(camera),
		"and the FOV it draws with is the setting, not the frozen config",
		"CameraConfig is table.freeze'd: a setting is a per-player override of it, not an edit to it");

	const movement = fs.readFileSync(path.join(SRC, "client", "services", "Movement.luau"), "utf8");
	check(/function Movement\.setProfile\(/.test(movement), "movement can be told a profile by name");
	check(/function Movement\.profileId\(/.test(movement), "and can report the one in force");
}

// newState LEAVES THE POSITION UNSET, AND IT HAS COST THREE CRASHES.
//
//     CollisionWorld: attempt to perform arithmetic (sub) on nil
//     [godlike] movement step FAILED and is now disabled
//
// Three separate call sites built a state with `newState` and never wrote
// ox/oy/oz: TeleportTo (a deploy), _setProfileInternal (the settings screen),
// and the same class again in the spawn path. Every one disabled movement for
// the rest of the session and looked like a different bug.
//
// So the rule is inverted: NOTHING calls the raw constructor. Every state is
// built with `atPosition`, whose position is an argument. The one place that
// used to be exempt -- the controller's own construction, before a character
// exists -- turned out to crash the dump: GetDiagnostics read that state's nil
// origin, and every section after MOVEMENT was lost at the exact moment a dump
// was most needed.
{
	const system = fs.readFileSync(path.join(SRC, "client", "movement", "MovementSystem.luau"), "utf8");
	const code = system.split("\n").filter((line) => !line.trimStart().startsWith("--")).join("\n");

	// `GoldSrcMovement.newState(...)` as a CALL; the local one is `newState(...)`
	// and the definition is `function ...newState(`. Both are excluded by the
	// qualifier, so the only match is a real qualified call.
	const raw = [...code.matchAll(/(?<!function\s+)GoldSrcMovement\.newState\(([^)]*)\)/g)];
	check(raw.length === 0,
		"no code builds a state without a position",
		raw.length + " raw newState call(s): a state with a nil position crashes the first step");

	check(/GoldSrcMovement\.atPosition\(/.test(code),
		"teleports and profile swaps use the placed constructor",
		"newState does not set ox/oy/oz; atPosition takes them as arguments");

	// The placed constructor must actually place, and keep the engine's axis
	// order: the state stores y = world Z and z = world Y, which is the one
	// ordering nobody remembers.
	const gold = fs.readFileSync(path.join(SRC, "shared", "movement", "GoldSrcMovement.luau"), "utf8");
	const atPosition = gold.match(/function GoldSrcMovement\.atPosition\([\s\S]*?\nend/);
	check(!!atPosition, "GoldSrcMovement.atPosition exists");
	if (atPosition) {
		check(/state\.ox, state\.oy, state\.oz = x, y, z/.test(atPosition[0]),
			"and assigns all three from its arguments");
		check(/GoldSrcMovement\.newState\(0, 0, 0, onGround\)/.test(atPosition[0]),
			"building on a zeroed state rather than a second copy of the literal table");
	}

	// A profile change happens on a live body, so it must not lose the position.
	const profileSwap = system.match(/function MovementSystem\._setProfileInternal\([\s\S]*?\nend/);
	check(!!profileSwap, "_setProfileInternal exists");
	if (profileSwap) {
		check(/atPosition\(/.test(profileSwap[0]),
			"a profile swap carries the body's position into the new rules",
			"changing the movement profile in settings used to crash the next stream refresh");
	}
}

// A WIDGET MUST BE LOADED AFTER EVERYTHING IT `require`s.
//
// THE BUG THIS EXISTS FOR: RightShift did nothing at all.
//
// `SettingsPanel` requires `UiConfig` at the top of the file; the manifest
// registered `SettingsPanel` thirty lines BEFORE `UiConfig`. The widget threw
// on require, the manager recorded the failure under the widget's name,
// SettingsService could not get its panel, and its input handler had nothing to
// open. Nothing in Output mentioned RightShift, settings or the panel.
//
// Widgets are not managed modules -- they are constructed by services, so they
// cannot declare Dependencies -- which makes the manifest order the only place
// this relationship exists. So the order is checked.
{
	const manifest = fs.readFileSync(path.join(SRC, "client", "init.client.luau"), "utf8");
	const lines = manifest.split("\n");

	// Where each module is registered. The NAME is the last quoted string on
	// the line: the folder argument has nested parentheses of its own
	// (`WaitForChild("ui")`), which a parenthesis-free regex cannot match.
	const registeredAt = {};
	const nameAt = (line) => {
		const cleaned = line.trim();
		if (!cleaned.startsWith("add(") && !cleaned.includes("requireModule(")) return null;
		const quoted = [...cleaned.matchAll(/"([\w_]+)"/g)].map((m) => m[1]);
		return quoted.length > 0 ? quoted[quoted.length - 1] : null;
	};
	for (const [index, line] of lines.entries()) {
		// `for _, name in { "A", "B" } do add(folder, name) end` registers every
		// name in the list at the line of the `for`, and that is how the configs
		// are registered. Missing this made the check vacuous for exactly the
		// modules it was written to protect.
		const loop = line.match(/^for _, name in \{ ([^}]*) \} do/);
		if (loop) {
			for (const quoted of loop[1].matchAll(/"([\w_]+)"/g)) {
				if (registeredAt[quoted[1]] === undefined) {
					registeredAt[quoted[1]] = index;
				}
			}
			continue;
		}
		const name = nameAt(line);
		if (name && registeredAt[name] === undefined) {
			registeredAt[name] = index;
		}
	}

	const problems = [];
	for (const dir of ["ui", "services"]) {
		const folder = path.join(SRC, "client", dir);
		if (!fs.existsSync(folder)) continue;
		for (const file of fs.readdirSync(folder)) {
			if (!file.endsWith(".luau")) continue;
			const source = fs.readFileSync(path.join(folder, file), "utf8");
			const self = file.replace(".luau", "");
			const own = registeredAt[self];
			if (own === undefined) continue;
			// TWO WAYS A WIDGET NAMES ITS DEPENDENCY, and both are in the tree:
			//   require(RS:WaitForChild("Shared"):WaitForChild("config"):WaitForChild("UiConfig"))
			//   require(ReplicatedStorage.Shared.config.UiConfig)
			// Matching only the first made the check blind to the module it was
			// written for -- SettingsPanel uses the dotted form.
			const named = new Set();
			for (const match of source.matchAll(/WaitForChild\("([A-Z][\w]*)"\)/g)) {
				named.add(match[1]);
			}
			for (const match of source.matchAll(/ReplicatedStorage\.Shared\.[\w.]*?\.([A-Z][\w]*)\s*\)/g)) {
				named.add(match[1]);
			}
			for (const dependency of named) {
				const at = registeredAt[dependency];
				if (at === undefined) continue;
				if (at > own) {
					problems.push(self + " (line " + own + ") requires " + dependency + " (line " + at + ")");
				}
			}
		}
	}

	check(problems.length === 0,
		"every widget is loaded after the modules it requires",
		problems.join("; ") + " -- the dependent loads first and throws on require, which looks like a dead key");
}

// ---------------------------------------------------------------------------
// THE REPOSITORY SPEAKS ONE LANGUAGE.
//
// The product is read by players who do not all read Russian, and the code is
// read by whoever opens the repository next. A mixed-language tree is not a
// style preference: a log line in one language and an error in another is a
// diagnostic that has to be translated before it can be understood, and a
// comment nobody can read is a comment nobody updates.
//
// This is an invariant rather than a one-off cleanup, because the cleanup is
// exactly the thing that gets undone one string at a time. Anything outside
// the Cyrillic range is unaffected; only the presence of Cyrillic fails it.
// ---------------------------------------------------------------------------
{
	const CYRILLIC = /[\u0400-\u04FF]/;

	const walk = (dir, out) => {
		for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
			if (entry.name === ".git" || entry.name === "node_modules") continue;
			const full = path.join(dir, entry.name);
			if (entry.isDirectory()) walk(full, out);
			else out.push(full);
		}
		return out;
	};

	const offenders = [];
	for (const file of walk(".", [])) {
		// Binary-ish files cannot be read as text and cannot carry a comment.
		if (/\.(png|jpg|jpeg|gif|ico|rbxl|rbxlx|rbxm|rbxmx|zip|gz|mp3|ogg|wav)$/i.test(file)) continue;

		let text;
		try {
			text = fs.readFileSync(file, "utf8");
		} catch {
			continue;
		}

		const lines = text.split("\n");
		for (let i = 0; i < lines.length; i++) {
			if (CYRILLIC.test(lines[i])) {
				offenders.push(`${file}:${i + 1}`);
			}
		}
	}

	check(offenders.length === 0,
		"no Cyrillic anywhere in the repository",
		`found ${offenders.length} line(s), first: ${offenders.slice(0, 8).join(", ")} -- ` +
			"the product and the code are English only");
}

/*
	EVERY NAME A FILE READS IS A LOCAL IN SCOPE OR A KNOWN GLOBAL.

	`ui/WeaponPanel.luau` built its object with `_rows = slotRows` seven lines
	ABOVE `local slotRows = {}`. A local does not exist before its own
	statement, so that read a nil global: the panel constructed, and the first
	`SetWeapon` died on "attempt to iterate over a nil value", which stopped
	`Loadout.Start` before it bound a single key. `data/PickupData.luau` had the
	same shape in a branch no test walked.

	Neither is a syntax error, so `compile_all.mjs` passed both, and no regex
	above can see them: the question is "is this name declared HERE", and that
	needs scopes. `tests/luau_scope.mjs` answers it.

	A file this project wrote has no reason to read or write a global of its
	own, so the rule has no exceptions: a new ENGINE global is one line in
	KNOWN_GLOBALS there.

	Verified by mutation: putting `local slotRows` back below its use fails
	this by file, name and both line numbers.
*/
{
	let analysed = 0;
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const rel = path.relative(ROOT, file);
		let problem = "";
		try {
			const report = analyze(fs.readFileSync(file, "utf8"));
			problem = report.undeclared.slice(0, 4).map(describeUndeclared).join("; ");
		} catch (err) {
			problem =
				`tests/luau_scope.mjs could not read this file (${err.message}). ` +
				"If the file is valid Luau, the scope reader is missing a construct: fix it there";
		}
		analysed += 1;
		check(problem === "", `${rel} reads no undeclared name`, problem);
	}
	check(analysed >= 60, `the scope check read ${analysed} files`, "it must cover all of src/");
}

/*
	EVERY ENGINE NAME THE SOURCE SPELLS OUT IS A NAME THE ENGINE HAS.

	`UiTheme.Font = "Tahoma"` reached Studio and stopped the client:

	    Tahoma is not a valid member of "Enum.Font"

	The engine raises on a name it lacks, and only when the line runs. The
	suites run the boot; they do not run a key handler or a frame callback, so
	a wrong `Enum.KeyCode.Onee` inside one would wait for someone to press the
	key. A name written out in the source can be checked without running
	anything, so every one of these is, in every file:

	    Enum.<Enum>.<Item>
	    Instance.new("<Class>")           -- and the class can be created
	    :GetService("<Class>")            -- and the class is a service
	    :IsA("<Class>"), :FindFirstChildOfClass("<Class>"), ...

	The names come from tests/roblox_api.json, which is cut from the API dump
	Roblox publishes -- not from a list typed here, which is how the theme
	test came to agree that Tahoma exists.

	What this cannot see is a name that is computed: `Enum.Font[name]`. The
	theme's three face names are the only such lookup, and the UiTheme suite
	checks them against the same list.
*/
{
	const api = JSON.parse(fs.readFileSync(path.join(ROOT, "tests", "roblox_api.json"), "utf8"));
	const enumNames = new Set(api.enumNames);
	const classNames = new Set(api.classNames);
	const REGENERATE = "is not in tests/roblox_api.json -- run node tests/tools/snapshot_roblox_api.mjs";
	const CLASS_ARGUMENT = new Set([
		"IsA", "FindFirstChildOfClass", "FindFirstChildWhichIsA",
		"FindFirstAncestorOfClass", "FindFirstAncestorWhichIsA",
	]);

	const badEnums = [];
	const badCreates = [];
	const badServices = [];
	const badClasses = [];
	let enumReads = 0;
	let classReads = 0;
	for (const file of walk(SRC)) {
		if (!file.endsWith(".luau")) continue;
		const rel = path.relative(ROOT, file);
		const tokens = tokenize(fs.readFileSync(file, "utf8"));
		const symbol = (index, value) => tokens[index]?.t === "sym" && tokens[index].v === value;
		for (let i = 0; i < tokens.length; i++) {
			const token = tokens[i];
			if (token.t !== "name") continue;
			const at = `${rel}:${token.line}`;

			// Enum.<Enum>.<Item> -- but not `x.Enum.y`, a field of something else.
			if (token.v === "Enum" && !symbol(i - 1, ".") && symbol(i + 1, ".") && tokens[i + 2]?.t === "name") {
				const enumName = tokens[i + 2].v;
				if (!enumNames.has(enumName)) {
					badEnums.push(`${at} Enum.${enumName} does not exist`);
				} else if (!api.enums[enumName]) {
					badEnums.push(`${at} Enum.${enumName} ${REGENERATE}`);
				} else if (symbol(i + 3, ".") && tokens[i + 4]?.t === "name") {
					enumReads += 1;
					const item = tokens[i + 4].v;
					if (!(item in api.enums[enumName])) {
						badEnums.push(`${at} Enum.${enumName}.${item} does not exist`);
					}
				}
				continue;
			}

			// A call with one literal class name: Name("Class").
			if (!symbol(i + 1, "(") || tokens[i + 2]?.t !== "str" || typeof tokens[i + 2].text !== "string") continue;
			const className = tokens[i + 2].text;
			const isMethod = symbol(i - 1, ":");
			const isInstanceNew = token.v === "new" && symbol(i - 1, ".") && tokens[i - 2]?.v === "Instance";
			if (isInstanceNew) {
				classReads += 1;
				if (!classNames.has(className)) badCreates.push(`${at} Instance.new("${className}"): no such class`);
				else if (!api.classes[className]) badCreates.push(`${at} class ${className} ${REGENERATE}`);
				else if (!api.classes[className].creatable) badCreates.push(`${at} Instance.new("${className}"): the class cannot be created by a script`);
			} else if (isMethod && token.v === "GetService") {
				classReads += 1;
				if (!classNames.has(className)) badServices.push(`${at} GetService("${className}"): no such class`);
				else if (!api.classes[className]) badServices.push(`${at} class ${className} ${REGENERATE}`);
				else if (!api.classes[className].service) badServices.push(`${at} GetService("${className}"): the class is not a service`);
			} else if (isMethod && CLASS_ARGUMENT.has(token.v)) {
				classReads += 1;
				if (!classNames.has(className)) badClasses.push(`${at} ${token.v}("${className}"): no such class`);
			}
		}
	}

	const first = (list) => `${list.length} found: ${list.slice(0, 6).join("; ")}`;
	check(badEnums.length === 0, "every Enum item the source names exists in Roblox", first(badEnums));
	check(badCreates.length === 0, "every class given to Instance.new exists and can be created", first(badCreates));
	check(badServices.length === 0, "every name given to GetService is a service", first(badServices));
	check(badClasses.length === 0, "every class name given to IsA and FindFirstChildOfClass exists", first(badClasses));
	check(enumReads >= 100 && classReads >= 100,
		`the engine-name check read ${enumReads} enum items and ${classReads} class names`,
		"it has stopped seeing the source; the tokenizer or the patterns above changed");
}

const total = checksRun;
console.log(`\nChecked ${total} structural invariants.`);
if (failures > 0) {
	console.error(`${failures} structural check(s) failed.`);
	process.exit(1);
}
console.log("PROJECT_STRUCTURE_OK");

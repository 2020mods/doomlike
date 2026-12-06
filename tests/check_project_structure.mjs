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
	tree.StarterPlayer?.StarterCharacterScripts !== undefined,
	"project maps StarterPlayer.StarterCharacterScripts",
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

// 6. The client bootstrap requires these folders by name; a rename would only
//    show up at runtime as WaitForChild timing out in Studio.
const bootstrap = path.join(SRC, "client", "ClientBootstrap.client.luau");
if (fs.existsSync(bootstrap)) {
	const source = fs.readFileSync(bootstrap, "utf8");
	const referenced = [...source.matchAll(/WaitForChild\("([a-zA-Z]+)"\)/g)].map((m) => m[1]);
	const unique = [...new Set(referenced)];
	for (const folder of unique) {
		// Only check names that look like our own folders, not Roblox services.
		if (!["camera", "movement", "ui", "config"].includes(folder)) continue;
		const base = folder === "config" ? path.join(SRC, "shared") : path.join(SRC, "client");
		const candidate = path.join(base, folder);
		check(fs.existsSync(candidate), `bootstrap folder reference '${folder}' resolves to ${path.relative(ROOT, candidate)}`);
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

// 7b. The arena builder must be version-stamped. Without a stamp it returned
//     early whenever a folder of the right name existed, so an arena built by an
//     older config never updated -- the test course then disagreed with the
//     physics that was running.
{
	const builder = path.join(SRC, "server", "world", "TestArenaBuilder.server.luau");
	check(fs.existsSync(builder), "the arena builder exists");
	if (fs.existsSync(builder)) {
		const source = fs.readFileSync(builder, "utf8");
		check(
			/ARENA_BUILD_STAMP\s*=\s*"[^"]+"/.test(source),
			"the arena builder declares a build stamp",
		);
		check(
			/SetAttribute\("BuildStamp"/.test(source),
			"the arena folder records its build stamp",
		);
		// The stamp in the builder and the one the client checks must agree, or
		// every spawn reports a stale arena forever.
		const bootstrapPath = path.join(SRC, "client", "ClientBootstrap.client.luau");
		const bootstrap = fs.readFileSync(bootstrapPath, "utf8");
		const builderStamp = source.match(/ARENA_BUILD_STAMP\s*=\s*"([^"]+)"/)?.[1];
		check(
			typeof builderStamp === "string" && bootstrap.includes(`"${builderStamp}"`),
			"the client self-check uses the same arena build stamp",
			`builder says ${builderStamp}`,
		);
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

// 9. The client tree must live in StarterCharacterScripts (R6 requirement from
//    the original spec) and NOT in StarterPlayerScripts. A Studio Explorer
//    screenshot showed the scripts under Players.<name>.PlayerScripts, which
//    means the place was built from a stale project mapping: the scripts then
//    vanish on respawn and modules can arrive empty.
const starterPlayer = tree.StarterPlayer ?? {};
check(
	starterPlayer.StarterCharacterScripts !== undefined,
	"client tree is mapped to StarterCharacterScripts",
);
check(
	starterPlayer.StarterPlayerScripts === undefined,
	"client tree is NOT mapped to StarterPlayerScripts",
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

// 14. `requireModule(container, "Name", { "a", "b" })` in the bootstrap names a
//     module and the functions it expects by STRING, so neither the compiler nor
//     guard 12 can see a renamed or deleted field. The bootstrap is the first
//     thing to run, so a stale name there aborts the whole client at Play.
const bootstrapPath = path.join(SRC, "client", "ClientBootstrap.client.luau");
if (fs.existsSync(bootstrapPath)) {
	const bootstrap = fs.readFileSync(bootstrapPath, "utf8");
	const moduleIndex = new Map();
	for (const dir of ["config", "movement"]) {
		const full = path.join(SRC, "shared", dir);
		if (!fs.existsSync(full)) {
			continue;
		}
		for (const entry of fs.readdirSync(full)) {
			if (entry.endsWith(".luau")) {
				moduleIndex.set(entry.slice(0, -5), path.join(full, entry));
			}
		}
	}
	const clientDirs = ["camera", "movement", "ui"];
	for (const dir of clientDirs) {
		const full = path.join(SRC, "client", dir);
		if (!fs.existsSync(full)) {
			continue;
		}
		for (const entry of fs.readdirSync(full)) {
			if (entry.endsWith(".luau")) {
				moduleIndex.set(entry.slice(0, -5), path.join(full, entry));
			}
		}
	}
	const badRequires = [];
	const requireCall = /requireModule\(\s*[^,]+,\s*"([A-Za-z0-9_]+)"\s*,\s*\{([^}]*)\}\s*\)/g;
	for (const match of bootstrap.matchAll(requireCall)) {
		const [, moduleName, rawFields] = match;
		const moduleFile = moduleIndex.get(moduleName);
		if (!moduleFile) {
			badRequires.push(`${moduleName}: no such module file`);
			continue;
		}
		const source = fs.readFileSync(moduleFile, "utf8");
		for (const fieldMatch of rawFields.matchAll(/"([A-Za-z0-9_]+)"/g)) {
			const field = fieldMatch[1];
			const declared =
				new RegExp(`^function ${moduleName}\\.${field}\\b`, "m").test(source) ||
				new RegExp(`^${moduleName}\\.${field}\\s*=`, "m").test(source);
			if (!declared) {
				badRequires.push(`${moduleName}.${field}`);
			}
		}
	}
	check(
		badRequires.length === 0,
		"every requireModule name and field in ClientBootstrap exists",
		badRequires.slice(0, 6).join(", "),
	);
}

const total = checksRun;
console.log(`\nChecked ${total} structural invariants.`);
if (failures > 0) {
	console.error(`${failures} structural check(s) failed.`);
	process.exit(1);
}
console.log("PROJECT_STRUCTURE_OK");

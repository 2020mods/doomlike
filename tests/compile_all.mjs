// Compile every .luau in src/ (and the project file list) with the same Luau
// the suites use. The suites load pure modules; this loads the rest, which is
// where a syntax error is invisible until Studio -- and Studio reports it as
// a red bar in a script nobody is looking at.
//
//   node tests/compile_all.mjs
import fs from "node:fs";
import path from "node:path";
import { LuauState } from "/home/user/.local/luau-tools/node_modules/luau-web/src/index.js";

const ROOT = path.resolve(import.meta.dirname, "..");

/** @param {string} dir @param {string[]} out */
function collect(dir, out) {
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			collect(full, out);
		} else if (entry.name.endsWith(".luau")) {
			out.push(full);
		}
	}
	return out;
}

const files = collect(path.join(ROOT, "src"), []).sort();
const failures = [];

for (const file of files) {
	const source = fs.readFileSync(file, "utf8");
	const state = await LuauState.createAsync();
	let error = null;
	try {
		const fn = await state.loadstring(source, file);
		// `loadstring` returns the error as a STRING on a syntax error rather
		// than throwing, which the first version of this script did not know:
		// it printed "COMPILES OK" for a file the parser had rejected.
		if (typeof fn !== "function") {
			error = String(fn);
		}
	} catch (e) {
		error = e && e.message ? e.message : String(e);
	}
	if (error) {
		failures.push({ file: path.relative(ROOT, file), error });
	}
}

for (const failure of failures) {
	console.error(`  [FAIL] ${failure.file}\n         ${failure.error.replace(/\n/g, "\n         ")}`);
}

if (failures.length > 0) {
	console.error(`\nCOMPILE_FAILED: ${failures.length} of ${files.length} files do not parse`);
	process.exit(1);
}
console.log(`COMPILE_OK: ${files.length} Luau files parse`);

// Compile one .luau file with the same Luau the tests use.
//   node tests/compile.mjs <file.luau>
import fs from "node:fs";
import { LuauState } from "/home/user/.local/luau-tools/node_modules/luau-web/src/index.js";

const file = process.argv[2];
if (!file) {
	console.error("usage: node tests/compile.mjs <file.luau>");
	process.exit(2);
}
const source = fs.readFileSync(file, "utf8");
const state = await LuauState.createAsync();
try {
	const fn = await state.loadstring(source, file);
	if (typeof fn !== "function") {
		console.error("COMPILE FAILED (no chunk): " + file);
		process.exit(1);
	}
	console.log("COMPILES OK: " + file);
} catch (e) {
	console.error("COMPILE FAILED: " + file + "\n" + (e && e.message ? e.message : String(e)));
	process.exit(1);
}

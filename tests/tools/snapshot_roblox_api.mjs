/*
	WHAT THE ENGINE ACTUALLY HAS, WRITTEN DOWN FROM THE ENGINE'S OWN LIST.

	`UiTheme.Font = "Tahoma"` shipped with a comment saying Tahoma was the
	closest face Roblox has. Roblox has no Tahoma. The test that was meant to
	catch a bad face looked it up in a hand-written `Enum.Font` that listed
	Tahoma too -- the mock had been taught the mistake -- so every gate was
	green and the client died on its first `require` in Studio:

	    Tahoma is not a valid member of "Enum.Font"

	A list of engine names typed from memory can only agree with whoever typed
	it. This script replaces memory with the API dump Roblox publishes with
	every build, and writes the part this project touches to
	tests/roblox_api.json, which the gates read.

	WHAT GOES IN

	  * the NAME of every enum and every class, so that "does not exist" can be
	    told apart from "exists, but is not in the snapshot";
	  * the items of every enum the source names after `Enum.`, with their
	    numbers;
	  * the members of every class the source names (in a type, in
	    `Instance.new("...")`, in `IsA("...")`, in `GetService("...")`), and of
	    every ancestor of those classes.

	Only members a game script may touch are kept: anything behind a security
	context, and anything tagged NotScriptable, is left out, because reading it
	from this project's code is an error too. A property a script may read but
	not write is marked with a trailing "!".

	WHEN TO RUN IT

	When a gate says a class or an enum "is not in the snapshot": the source
	started naming something new. It needs the network, so it is not part of
	the gates.

	    node tests/tools/snapshot_roblox_api.mjs                 # fetches with `gh api`
	    node tests/tools/snapshot_roblox_api.mjs API-Dump.json   # or reads a local dump

	The dump is https://github.com/MaximumADHD/Roblox-Client-Tracker, branch
	`roblox`, file API-Dump.json.
*/

import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { tokenize } from "../luau_scope.mjs";

const ROOT = process.cwd();
const SRC = path.join(ROOT, "src");
const OUT = path.join(ROOT, "tests", "roblox_api.json");
const DUMP_REPO = "MaximumADHD/Roblox-Client-Tracker";
const DUMP_REF = "roblox";

// The stand-in engine in run_luau_tests.mjs hands these out whether or not the
// source spells their names, so they are always described.
const ALWAYS = [
	"Instance", "DataModel", "Workspace", "Folder", "ModuleScript", "LocalScript",
	"ReplicatedStorage", "RemoteEvent", "RemoteFunction",
	"Players", "Player", "PlayerGui", "PlayerScripts", "ScreenGui",
];

function fetchRaw(file) {
	return execFileSync(
		"gh",
		["api", "-H", "Accept: application/vnd.github.raw", `repos/${DUMP_REPO}/contents/${file}?ref=${DUMP_REF}`],
		{ maxBuffer: 1 << 28 },
	).toString();
}

function collectLuauFiles(dir, out = []) {
	for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) collectLuauFiles(full, out);
		else if (entry.name.endsWith(".luau")) out.push(full);
	}
	return out.sort();
}

const localDump = process.argv[2];
const dump = JSON.parse(localDump ? fs.readFileSync(localDump, "utf8") : fetchRaw("API-Dump.json"));
let version = process.argv[3] ?? "";
if (!version) {
	try {
		version = fetchRaw("version.txt").trim();
	} catch {
		version = "unknown";
	}
}

const classByName = new Map(dump.Classes.map((entry) => [entry.Name, entry]));
const enumByName = new Map(dump.Enums.map((entry) => [entry.Name, entry]));

const usedEnums = new Set();
const usedClasses = new Set(ALWAYS);
for (const file of collectLuauFiles(SRC)) {
	const tokens = tokenize(fs.readFileSync(file, "utf8"));
	for (let i = 0; i < tokens.length; i++) {
		const token = tokens[i];
		if (token.t === "name" && token.v === "Enum" && tokens[i + 1]?.v === "." && tokens[i + 2]?.t === "name") {
			if (enumByName.has(tokens[i + 2].v)) usedEnums.add(tokens[i + 2].v);
		}
		if (token.t === "name" && classByName.has(token.v)) usedClasses.add(token.v);
		if (token.t === "str" && token.text && classByName.has(token.text)) usedClasses.add(token.text);
	}
}
for (const name of [...usedClasses]) {
	let parent = classByName.get(name)?.Superclass;
	while (parent && classByName.has(parent)) {
		usedClasses.add(parent);
		parent = classByName.get(parent).Superclass;
	}
}

const open = (security) => security === "None";
function describeClass(entry) {
	const properties = {};
	const functions = [];
	const events = [];
	const callbacks = [];
	for (const member of entry.Members) {
		const tags = (member.Tags ?? []).filter((tag) => typeof tag === "string");
		if (tags.includes("NotScriptable")) continue;
		if (member.MemberType === "Property") {
			if (!open(member.Security.Read)) continue;
			const writable = open(member.Security.Write) && !tags.includes("ReadOnly");
			// "Enum:Font", "Class:Instance", "Primitive:bool", "DataType:UDim2".
			properties[member.Name] = `${member.ValueType.Category}:${member.ValueType.Name}${writable ? "" : "!"}`;
		} else {
			if (!open(member.Security)) continue;
			if (member.MemberType === "Function") functions.push(member.Name);
			else if (member.MemberType === "Event") events.push(member.Name);
			else callbacks.push(member.Name);
		}
	}
	const tags = (entry.Tags ?? []).filter((tag) => typeof tag === "string");
	return {
		super: classByName.has(entry.Superclass) ? entry.Superclass : null,
		creatable: !tags.includes("NotCreatable") && !tags.includes("Service"),
		service: tags.includes("Service"),
		properties,
		functions: functions.sort(),
		events: events.sort(),
		callbacks: callbacks.sort(),
	};
}

// One class and one enum per line: a regenerated snapshot diffs by the class
// that changed, not as one 100 KB line.
const lines = [];
lines.push("{");
lines.push(`\t"source": ${JSON.stringify(`https://github.com/${DUMP_REPO} (branch ${DUMP_REF}, API-Dump.json)`)},`);
lines.push(`\t"version": ${JSON.stringify(version)},`);
lines.push(`\t"enumNames": ${JSON.stringify([...enumByName.keys()].sort())},`);
lines.push(`\t"classNames": ${JSON.stringify([...classByName.keys()].sort())},`);
lines.push(`\t"enums": {`);
// Item name -> its number, as `Enum.RenderPriority.Camera.Value` reads it. A
// name the engine still accepts for an item it renamed is listed too, with
// the same number, because code that uses it still runs.
const describeEnum = (entry) => {
	const items = {};
	for (const item of entry.Items) {
		items[item.Name] = item.Value;
		for (const legacy of item.LegacyNames ?? []) items[legacy] = item.Value;
	}
	return items;
};
const enumLines = [...usedEnums]
	.sort()
	.map((name) => `\t\t${JSON.stringify(name)}: ${JSON.stringify(describeEnum(enumByName.get(name)))}`);
lines.push(enumLines.join(",\n"));
lines.push("\t},");
lines.push(`\t"classes": {`);
const classLines = [...usedClasses]
	.sort()
	.map((name) => `\t\t${JSON.stringify(name)}: ${JSON.stringify(describeClass(classByName.get(name)))}`);
lines.push(classLines.join(",\n"));
lines.push("\t}");
lines.push("}");
fs.writeFileSync(OUT, lines.join("\n") + "\n");

const size = fs.statSync(OUT).size;
console.log(
	`wrote ${path.relative(ROOT, OUT)}: Roblox ${version}, ${usedEnums.size} enums, ` +
		`${usedClasses.size} classes, ${(size / 1024).toFixed(0)} KB`,
);

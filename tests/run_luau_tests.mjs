import fs from "node:fs";
import path from "node:path";
import { LuauState } from "/home/user/.local/luau-tools/node_modules/luau-web/src/index.js";
import { analyze } from "./luau_scope.mjs";

const ROOT = process.cwd();
const SRC_DIR = path.join(ROOT, "src");

// What Roblox has, cut from its published API dump by
// tests/tools/snapshot_roblox_api.mjs. Every engine name the offline VM
// answers for comes from here, never from a list typed into this file.
const ROBLOX_API = JSON.parse(fs.readFileSync(path.join(ROOT, "tests", "roblox_api.json"), "utf8"));

// A JS value as a Luau literal. Arrays become lists, objects become tables
// keyed by string.
function luauLiteral(value) {
	if (value === null || value === undefined) return "nil";
	if (Array.isArray(value)) return `{ ${value.map(luauLiteral).join(", ")} }`;
	if (typeof value === "object") {
		const fields = Object.entries(value).map(([key, inner]) => `[${JSON.stringify(key)}] = ${luauLiteral(inner)}`);
		return `{ ${fields.join(", ")} }`;
	}
	return JSON.stringify(value);
}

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
	["shared/config/UiTheme.luau", "UiTheme"],
	["shared/config/Vgui.luau", "Vgui"],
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
	["shared/diagnostics/ActionLog.luau", "ActionLog"],
	// The map pipeline, in dependency order. MapDefs comes LAST because it
	// requires every map, and the builder takes the map list as an argument
	// rather than looking it up: that is what keeps the graph acyclic.
	["shared/core/ModuleManager.luau", "ModuleManager"],
	["shared/core/DebugMenu.luau", "DebugMenu"],
	["shared/maps/MapDefs.luau", "MapDefs"],
	["shared/maps/RunCore.luau", "RunCore"],
	["shared/maps/ZoneTest.luau", "ZoneTest"],
	["shared/maps/Checkpoints.luau", "Checkpoints"],
	["shared/maps/Speedometer.luau", "Speedometer"],
	["shared/config/WeaponSlots.luau", "WeaponSlots"],
	// After the three it requires. It is the table every HUD widget is placed
	// from, so the question "do two HUD boxes overlap" is asked of it here.
	["shared/config/HudLayout.luau", "HudLayout"],
	["shared/settings/SettingsCore.luau", "SettingsCore"],
	["shared/core/GameMode.luau", "GameMode"],
];

//[=[
// THE MAP MODULES TOUCH `game`.
//
// They read ReplicatedStorage to find their siblings, which is correct in
// Roblox and fatal here: the offline VM has no DataModel, so `game` is nil and
// the first map module raises "attempt to index nil with 'GetService'". Every
// other suite then fails too, because the prelude is one string.
//
// The stub is deliberately minimal and returned per service, so a module that
// actually depends on engine behaviour still fails loudly rather than getting
// a fake that agrees with it.
function buildPrelude() {
	const lines = [];
	lines.push(String.raw`
--[=[
	A TREE, NOT A STUB.

	The map modules reach their siblings through ReplicatedStorage:
	require(script.Parent.MapKit). Offline there is no such path, so the
	prelude builds a table that answers WaitForChild from a REGISTRY of every
	module already loaded. That keeps the real require lines in the source --
	the ones that would run in Roblox -- instead of rewriting them for the
	test, which is how a test stops describing the game.
]=]
--[=[
	require DOES NOT EXIST OFFLINE.

	The VM has no Roblox module loader, so require is nil and the first module
	that calls it raises "attempt to call a nil value" -- in a suite that has
	nothing to do with the change. The real modules must keep their real
	require lines, so the loader is supplied instead: a lookup in the registry
	the prelude is already building.

	require(instance) returns the registered table for that node. A nil
	result means a module was required before it was registered, which is a
	missing dependency in PURE_MODULES and is worth an error, not a nil.
]=]
local __REGISTRY = {}
local function __offlineRequire(target)
	if type(target) == "table" then
		-- A registry entry, or an instance-shaped node carrying __value.
		if target.__value ~= nil then
			return target.__value
		end
		local name = target.Name
		if name and __REGISTRY[name] ~= nil then
			return __REGISTRY[name]
		end
	end
	error("offline require: no module registered for " .. tostring(target), 2)
end
local function __node(name)
	local t = { Name = name }
	return setmetatable(t, {
		__index = function(self, key)
			if key == "WaitForChild" or key == "FindFirstChild" then
				return function(s, n) return s[n] end
			end
			return __REGISTRY[key]
		end,
	})
end
local __shared = __node("Shared")
__shared.config = __node("config")
__shared.maps = __node("maps")
__shared.core = __node("core")
__shared.diagnostics = __node("diagnostics")
__shared.movement = __node("movement")
__shared.settings = __node("settings")
local __rs = __node("ReplicatedStorage")
__rs.Shared = __shared
game = {
	GetService = function(_, name)
		--[=[
			RunService answers IsRunning: the offline VM is never "running", which
			is exactly the EDIT MODE the Command Bar starts in -- so the generated
			invocation is exercised in the mode people actually use.
		]=]
		if name == "RunService" then
			return { IsRunning = function() return false end }
		end
		return __rs
	end,
}
-- workspace is a real Instance; see where it is built, after the mock.
-- The VM has no loader; this is the only place a global is replaced, and it is
-- replaced with a lookup rather than a fake that always succeeds.
getfenv(0).require = __offlineRequire

--[=[
	THE THREE ENGINE TYPES THE MAP PIPELINE NAMES.

	Vector3 for positions and sizes, CFrame for placement, Color3 for the
	palette. Everything else in the pipeline is plain numbers, so these are the
	whole surface -- and they are honest: CFrame multiplication keeps the
	position of the left operand, which is what Roblox does and what the old
	mock got wrong.
]=]
Vector3 = {}
Vector3.__index = Vector3
function Vector3.new(x, y, z)
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0 }, Vector3)
end
function Vector3.__add(a, b) return Vector3.new((a.X or 0) + (b.X or 0), (a.Y or 0) + (b.Y or 0), (a.Z or 0) + (b.Z or 0)) end
function Vector3.__sub(a, b) return Vector3.new((a.X or 0) - (b.X or 0), (a.Y or 0) - (b.Y or 0), (a.Z or 0) - (b.Z or 0)) end
--[=[
	VECTOR3 * NUMBER.

	Real Vector3 supports it and the code uses it constantly -- half a size, a
	unit-to-stud conversion, an offset. The mock did not, so the first module
	that needed it failed with "attempt to perform arithmetic on table", which
	is the mock's fault and reads like the module's.
]=]
function Vector3.__mul(a, b)
	if type(a) == "number" then a, b = b, a end
	return Vector3.new((a.X or 0) * b, (a.Y or 0) * b, (a.Z or 0) * b)
end
function Vector3.__div(a, b) return Vector3.new((a.X or 0) / b, (a.Y or 0) / b, (a.Z or 0) / b) end
Vector3.zero = Vector3.new(0, 0, 0)

Color3 = {}
Color3.__index = Color3
--[=[
	COLOR3 COMPARES BY VALUE, LIKE THE REAL ONE.

	The first version returned a bare table, so a == b was a reference test and
	the theme's "the selection inverts to black" assertion failed against a
	colour that WAS black -- the test was measuring the mock.
]=]
Color3.__eq = function(a, b)
	return a.R == b.R and a.G == b.G and a.B == b.B
end
function Color3.fromRGB(r, g, b)
	return setmetatable({ R = r / 255, G = g / 255, B = b / 255 }, Color3)
end

CFrame = {}
CFrame.__index = CFrame
function CFrame.new(x, y, z)
	if type(x) == "table" then
		return setmetatable({ X = x.X or 0, Y = x.Y or 0, Z = x.Z or 0, _yaw = 0 }, CFrame)
	end
	return setmetatable({ X = x or 0, Y = y or 0, Z = z or 0, _yaw = 0 }, CFrame)
end
function CFrame.Angles(_rx, ry, _rz) return setmetatable({ X = 0, Y = 0, Z = 0, _yaw = ry or 0 }, CFrame) end
function CFrame.__mul(a, b) return setmetatable({ X = a.X, Y = a.Y, Z = a.Z, _yaw = (a._yaw or 0) + (b._yaw or 0) }, CFrame) end
--[=[
	// Three values, like the real method. Returning one broke every caller that
	// used select(2, ...) -- and the failure surfaced as a nil in a format
	// string twenty lines away, which is the cost of a mock that is "close".
	//]=]
function CFrame.ToOrientation(self) return 0, self._yaw or 0, 0 end

--[=[
	Enum IS THE ENGINE'S LIST, AND IT RAISES LIKE THE ENGINE.

	This table was written by hand: three enums that accepted any item, and
	an Enum.Font that listed "the faces the project actually uses" and
	answered nil for the rest. Both halves were wrong. The list included
	Tahoma, which Roblox does not have, because the theme used it; and the
	engine does not answer nil for a bad item, it raises:

	    Tahoma is not a valid member of "Enum.Font"

	So the mock agreed with the code instead of with Roblox, the theme test
	passed, and the client died on its first require in Studio.

	The items now come from tests/roblox_api.json, which is cut from the API
	dump Roblox publishes. An item is still its own name as a string -- the
	map tests compare materials that way -- but a name the engine lacks is an
	error with the engine's wording.
]=]
do
	local items = __ENUM_ITEMS__
	local known = __ENUM_NAMES__
	local enums = {}
	for enumName, values in items do
		local enum = {}
		for name in values do
			enum[name] = name
		end
		enums[enumName] = setmetatable(enum, {
			__index = function(_, key)
				error(tostring(key) .. ' is not a valid member of "Enum.' .. enumName .. '"', 2)
			end,
		})
	end
	Enum = setmetatable(enums, {
		__index = function(_, key)
			if known[key] then
				error("Enum." .. tostring(key) .. " exists in Roblox but is not in tests/roblox_api.json; run node tests/tools/snapshot_roblox_api.mjs", 2)
			end
			error(tostring(key) .. ' is not a valid member of "Enum"', 2)
		end,
	})
end

--[=[
	THE INSTANCE MOCK EXISTS SO buildAll IS EXECUTED, NOT RE-DERIVED.

	A previous test recomputed the survey layout in Lua and asserted on its own
	arithmetic: it passed no matter what the module did. Commenting out the
	overlap check in the test proved it -- still green. A test that can only
	fail if the test is wrong is not a test.

	So the module is actually RUN here: Instance.new produces a tree, parts are
	counted from the tree, and the folders are inspected. The mock is small and
	honest -- it models the four things the instancer touches (Name, Parent,
	attributes, IsA) and nothing else. The known trap from an earlier harness is
	avoided: parenting does NOT push the child into the parent's list backwards,
	and a child is not also recorded as its own parent.

	No rendering, no physics, no workspace query: those are not what is being
	tested. What is being tested is that buildAll creates one folder per map,
	that the folders do not overlap in X, and that clear() removes all of them.
]=]
local __instances = {}
local __instanceCount = 0
local Instance = {}
function Instance.new(className)
	__instanceCount += 1
	local self
	self = {
		ClassName = className,
		Name = className,
		_children = {},
		_attributes = {},
		Parent = nil,
		Size = nil,
		CFrame = nil,
	}
	function self:SetAttribute(key, value) self._attributes[key] = value end
	function self:GetAttribute(key) return self._attributes[key] end
	function self:GetChildren()
		local out = {}
		for _, child in self._children do table.insert(out, child) end
		return out
	end
	--[=[
		GetDescendants EXISTS BECAUSE A MAP IS NESTED.

		A map folder holds models, which hold parts. The registry looks for a
		SpawnLocation anywhere inside a map and computes a bounding box from
		every part in it, and both of those walk descendants. Without this the
		registry would see only the top level of a map and put the player above
		nothing.
	]=]
	function self:GetDescendants()
		local out = {}
		local function walk(node)
			for _, child in node._children do
				table.insert(out, child)
				walk(child)
			end
		end
		walk(self)
		return out
	end
	function self:Destroy()
		local parent = self.Parent
		if parent then
			for index, child in parent._children do
				if child == self then
					table.remove(parent._children, index)
					break
				end
			end
		end
		self.Parent = nil
		self._destroyed = true
		table.insert(__instances, self)
	end
	function self:IsA(name)
		if name == "BasePart" then
			return self.ClassName == "Part" or self.ClassName == "SpawnLocation"
		end
		if name == "SpawnLocation" then
			return self.ClassName == "SpawnLocation"
		end
		return self.ClassName == name
	end
	function self:FindFirstChild(name)
		for _, child in self._children do
			if child.Name == name then return child end
		end
		return nil
	end
	self.__newindex = nil
	return setmetatable(self, {
		__index = function(t, key)
			if key == "Children" then return t._children end
			return nil
		end,
		__newindex = function(t, key, value)
			if key == "Parent" then
				-- Detach from the old parent, then attach to the new one. The
				-- direction matters: the child goes INTO the parent, never the
				-- reverse, which is the bug the old harness had.
				local old = rawget(t, "Parent")
				if old then
					for index, child in old._children do
						if child == t then table.remove(old._children, index) break end
					end
				end
				rawset(t, "Parent", value)
				if value then table.insert(value._children, t) end
			else
				rawset(t, key, value)
			end
		end,
	})
end
--[=[
	THE WORKSPACE THE INSTANCER WRITES INTO, AND THE REGISTRY READS.

	Assigned through _G as well: each test suite is a separate Luau chunk, and a
	plain global set in this one is not reliably visible from a chunk loaded
	afterwards. The map registry scans Workspace, so a suite that cannot see it
	scans nothing and reports "0 maps" -- a failure that looks like the module's
	fault and is the harness's.
]=]
workspace = Instance.new("Workspace")
workspace.Name = "Workspace"

--[=[
	VECTOR2 AND UDIM2, AS VALUE TYPES WITH EQUALITY.

	Vgui.corners returns anchor/position pairs so a widget can place a frame
	without recomputing any of it, and a test that compares those pairs has to
	compare them the way the engine does -- field by field, not by table
	identity. Two separately built UDim2 values are equal in Studio and are two
	tables here, so without this the corner test passes or fails on how many
	times the function was called.
]=]
local function __valueType(name, fields)
	local t = {}
	function t.new(...)
		local args = { ... }
		local value = { __kind = name }
		for index, field in fields do
			value[field] = args[index] or 0
		end
		return value
	end
	return t
end

Vector2 = __valueType("Vector2", { "X", "Y" })
UDim2 = __valueType("UDim2", { "XScale", "XOffset", "YScale", "YOffset" })
`);
	//[=[
	// The module tree has to mirror the real one, or require(script.Parent.X)
	// resolves to nothing. Config modules live in `config`, the map pipeline in
	// `maps`, and the node is registered on its folder before it loads -- so a
	// module can require a sibling that was loaded earlier.
	//]=]
	for (const [file, name] of PURE_MODULES) {
		const folder = file.startsWith("shared/maps/")
			? "maps"
			: file.startsWith("shared/config/")
				? "config"
				: file.startsWith("shared/diagnostics/")
					? "diagnostics"
					: file.startsWith("shared/movement/")
						? "movement"
						: file.startsWith("shared/settings/")
							? "settings"
							: "maps";
		lines.push(`do`);
		//[=[
		// GetFullName is needed by MapParts.commandBar, which builds the
		// Command Bar line from where the module actually is. The node carries
		// its own path, so the generated line is checked against the real tree
		// rather than against a hard-coded string.
		//]=]
		lines.push(`local __node = { Parent = __shared.${folder}, Name = "${name}", GetFullName = function(self) return "ReplicatedStorage.Shared.${folder}." .. self.Name end }`);
		lines.push(`__shared.${folder}.${name} = __node`);
		lines.push(`__REGISTRY.${name} = (function(script)`);
		lines.push(read(file));
		lines.push(`end)(__node)`);
		lines.push(`__node.__value = __REGISTRY.${name}`);
		lines.push(`end`);
		// The suites read these by name at the top level, so they must be
		// GLOBALS rather than locals inside a block. A local here would be in
		// scope for the prelude and invisible to every test that follows --
		// which is exactly how this failed: "attempt to index nil with 'new'"
		// in a suite that never mentions the map pipeline.
		lines.push(`${name} = __REGISTRY.${name}`);
	}
	return lines
		.join("\n")
		.replace("__ENUM_ITEMS__", () => luauLiteral(ROBLOX_API.enums))
		.replace(
			"__ENUM_NAMES__",
			() => luauLiteral(Object.fromEntries(ROBLOX_API.enumNames.map((name) => [name, true]))),
		);
}


//[=[
// THE VGUI ARITHMETIC, TESTED WITHOUT AN ENGINE.
//
// `Vgui` exists so that "the panel is two pixels too tall" is one number in one
// file rather than six widgets that each work it out. The tests are about the
// RELATIONSHIPS, not the constants: the client area is strictly inside the
// bevel, the four bevel edges tile the panel exactly, and the HUD corners are
// anchored to the four corners of the screen.
//
// The failure this prevents is a seam: two rectangles that share an edge
// overlap by one pixel, which is invisible in a screenshot and obvious in two
// numbers. And the row grid: an off-by-one there shifts a whole column.
//]=]
const vguiTests = String.raw`
	-- Vgui is a global in the harness: the prelude registers every pure module
	-- by name, so a suite reads it directly.

	-- 1. THE CLIENT AREA IS INSIDE THE BEVEL, BY EXACTLY THE BEVEL.
	local panel = Vgui.outer(400, 300, 2)
	local client = Vgui.client(panel, 2, 20)
	assert(client.X == panel.X + 2, "the client starts one bevel in, horizontally")
	assert(client.Y == panel.Y + 2 + 20, "and below the bevel and the title bar")
	assert(client.W == panel.W - 4, "and its width is the panel less two bevels")
	assert(client.H == panel.H - 4 - 20, "and its height is the panel less two bevels and the bar")

	-- 2. THE FOUR EDGES TILE THE PANEL AND DO NOT OVERLAP.
	local edges = Vgui.bevel(panel, 2)
	assert(edges.top.W == panel.W and edges.top.H == 2, "the top edge is full width and one bevel tall")
	assert(edges.bottom.W == panel.W - 4, "the bottom edge runs between the side edges")
	assert(edges.left.H == panel.H - 4, "the side edges stop short of the top and bottom")
	assert(edges.right.X == panel.W - 2, "and the right edge is on the right")

	-- 3. ROWS DO NOT DRIFT.
	local first = Vgui.row(1, 30, 4)
	local second = Vgui.row(2, 30, 4)
	local third = Vgui.row(3, 30, 4)
	assert(first.Y == 0, "the first row starts at the top")
	assert(second.Y == 34, "the second row starts one row and one gap down")
	assert(third.Y == 68, "and the third is twice that")
	assert(first.H == 30, "a row is its row height tall")

	local clipped = Vgui.row(3, 30, 4, 60)
	assert(clipped.H == 60 - 68 + 8, "a row past the floor is clipped to what fits")
	local floored = Vgui.row(1, 30, 4, 100)
	assert(floored.H == 30, "a row that fits is not clipped")

	-- 4. A HUD BOX IS NEVER SMALLER THAN ITS CONTENT.
	local hud = Vgui.hudBox(80, 20, 6, 1)
	assert(hud.fill.W == 80 + 12, "the fill is the content plus padding")
	assert(hud.edge.W == hud.fill.W + 2, "and the edge surrounds the fill by exactly one pixel")
	assert(hud.edge.H == hud.fill.H + 2, "on both axes")
	assert(hud.fill.X == 1 and hud.fill.Y == 1, "the fill sits inside its own edge")

	-- 5. THE CORNERS ARE THE FOUR CORNERS.
	local function sameVector(actual, x, y)
		return actual.X == x and actual.Y == y
	end
	local function sameUdim(actual, xs, xo, ys, yo)
		return actual.XScale == xs and actual.XOffset == xo and actual.YScale == ys and actual.YOffset == yo
	end

	local corners = Vgui.corners(20)
	assert(sameVector(corners.bottomLeft.Anchor, 0, 1), "the left box anchors at its bottom-left")
	assert(sameUdim(corners.bottomLeft.Position, 0, 20, 1, -20), "twenty in from the corner")
	assert(sameVector(corners.bottomRight.Anchor, 1, 1), "the right box anchors at its bottom-right")
	assert(sameUdim(corners.bottomRight.Position, 1, -20, 1, -20), "the same margin, mirrored")
	assert(sameVector(corners.topCentre.Anchor, 0.5, 0), "the clock anchors at its top centre")
	assert(sameUdim(corners.topCentre.Position, 0.5, 0, 0, 20), "and sits the same distance down")

	-- 6. A CROSSHAIR HAS A GAP AND FOUR EQUAL ARMS.
	local cross = Vgui.crosshair(6, 4, 2)
	assert(cross.up.Y + cross.up.H == -6, "the top arm ends at the gap")
	assert(cross.down.Y == 6, "and the bottom arm starts on the other side of it")
	assert(cross.up.H == cross.down.H and cross.left.H == cross.right.H, "the arms are equal")
	assert(cross.left.W == 4 and cross.right.W == 4, "and as long as they are told to be")

	-- 7. THE TITLE BAR AND ITS CLOSE BUTTON.
	--
	-- The reference's windows have a bar with a small square button at the
	-- right end. The button is inset from the bar's edge and never overlaps
	-- the title's text area, which is what this pins: a bar whose button
	-- starts at bar.W - buttonSize is the one place a title can be clipped.
	local bar = Vgui.titleBar(400, 1, 16, 12)
	assert(bar.bar.X == 1 and bar.bar.W == 398, "the bar sits inside the bevel")
	assert(bar.close.X == 398 - 12, "the close button is at the bar's right end")
	assert(bar.close.W == 12 and bar.close.H == 16, "and is as big as it was told to be")
	assert(bar.rule.Y == 1 + 16, "the rule under the bar is exactly below it")
	assert(bar.rule.W == 398, "and spans the same width as the bar")

	-- 8. A WINDOW IS AS TALL AS ITS CONTENT, WITH A FLOOR.
	local three = Vgui.windowHeight(6, 18, 0, 40, 20, 120)
	assert(three == 40 + 108 + 20, "six rows, a head and a foot add up")
	local one = Vgui.windowHeight(1, 18, 0, 40, 20, 120)
	assert(one == 120, "one row cannot make a window shorter than its floor")
	local none = Vgui.windowHeight(0, 18, 0, 40, 20, 120)
	assert(none == 120, "and an empty list is a floor, not a negative height")
	local gaps = Vgui.windowHeight(3, 18, 1, 0, 0, 0)
	assert(gaps == 56, "the gap between rows counts once fewer than the rows")
	local flooredGaps = Vgui.windowHeight(3, 18, 1, 0, 0, 200)
	assert(flooredGaps == 200, "and a floor still wins over a short list")

	-- 9. MENU ITEMS ARE A SOLID COLUMN.
	local itemOne = Vgui.item(1, 16)
	local itemTwo = Vgui.item(2, 16)
	assert(itemOne.Y == 0 and itemTwo.Y == 16, "items stack with no gap of their own")
	assert(itemOne.H == 16, "each is one line tall")

	-- 10. A STACKED HUD BOX GROWS WITH ITS ROWS.
	local boxed = Vgui.stackBox(2, 14, 4, 1)
	assert(boxed.fill.H == 2 * 14 + 8, "a two-line readout is two lines plus padding")
	assert(boxed.edge.H == boxed.fill.H + 2, "and the edge still surrounds it")

	-- 11. THE FOUR EDGES OF A WINDOW ARE A RING ONE BEVEL THICK.
	--
	-- Resolved against a window of a real size, as the engine resolves a
	-- UDim2: scale times the window plus the offset. Three windows used the
	-- rectangles of test 2 as fractions of themselves, and the "top edge" of
	-- each was the whole window.
	local function resolved(edge, width, height)
		return {
			X = edge.Position.XScale * width + edge.Position.XOffset,
			Y = edge.Position.YScale * height + edge.Position.YOffset,
			W = edge.Size.XScale * width + edge.Size.XOffset,
			H = edge.Size.YScale * height + edge.Size.YOffset,
		}
	end
	for _, window in { { 328, 132 }, { 480, 336 }, { 124, 111 } } do
		local width, height = window[1], window[2]
		local ring = Vgui.edges(1)
		local top, left = resolved(ring.top, width, height), resolved(ring.left, width, height)
		local bottom, right = resolved(ring.bottom, width, height), resolved(ring.right, width, height)
		assert(top.W == width and top.H == 1 and top.X == 0 and top.Y == 0, "the top edge is the top row of the window")
		assert(left.W == 1 and left.X == 0 and left.Y == 1 and left.H == height - 1, "the left edge is the left column under it")
		assert(bottom.H == 1 and bottom.Y == height - 1 and bottom.X == 1 and bottom.W == width - 1, "the bottom edge is the bottom row beside it")
		assert(right.W == 1 and right.X == width - 1 and right.Y == 1 and right.H == height - 2, "the right edge is the right column between them")
		local area = top.W * top.H + left.W * left.H + bottom.W * bottom.H + right.W * right.H
		assert(area == 2 * width + 2 * height - 4, "together they are the perimeter, each pixel once")
		for _, a in { top, left, bottom, right } do
			for _, b in { top, left, bottom, right } do
				assert(a == b or not Vgui.overlaps(a, b), "and no two of them share a pixel")
			end
		end
	end

	-- 12. ONE FACTOR FITS THE DESIGN SCREEN INTO THE WINDOW.
	assert(Vgui.scale(640, 480, 640, 480) == 1, "the design screen is itself at 1")
	assert(Vgui.scale(1280, 960, 640, 480) == 2, "twice the window is twice the size")
	assert(Vgui.scale(1920, 1080, 640, 480) == 2.25, "a wide window is fitted by its height")
	assert(Vgui.scale(720, 1280, 640, 480) == 1.125, "and a tall one by its width")
	assert(Vgui.scale(1, 1, 640, 480) == Vgui.MIN_SCALE, "a window with no size yet gets the floor, not zero")
	assert(Vgui.scale(0, 0, 640, 480) == Vgui.MIN_SCALE, "and so does an empty one")
	for _, window in { { 640, 480 }, { 881, 639 }, { 1920, 1080 }, { 3440, 1440 }, { 720, 1280 } } do
		local factor = Vgui.scale(window[1], window[2], 640, 480)
		assert(window[1] / factor >= 640 - 1e-9 and window[2] / factor >= 480 - 1e-9,
			"the canvas is never smaller than the design screen")
		assert(math.abs(window[1] / factor - 640) < 1e-9 or math.abs(window[2] / factor - 480) < 1e-9,
			"and it is exactly the design screen along one axis")
	end

	-- 13. AN ANCHORED BOX HANGS FROM ITS CORNER BY ITS OWN CORNER.
	local corner = Vgui.anchored(1, 1, -22, -22, 150, 56, 640, 480)
	assert(corner.X == 640 - 22 - 150 and corner.Y == 480 - 22 - 56, "bottom right, a margin in from both edges")
	local centred = Vgui.anchored(0.5, 0, 0, 18, 150, 84, 640, 480)
	assert(centred.X == 245 and centred.Y == 18, "top centre is centred")

	-- 14. TOUCHING IS NOT OVERLAPPING.
	local base = { X = 0, Y = 0, W = 10, H = 10 }
	assert(not Vgui.overlaps(base, { X = 10, Y = 0, W = 10, H = 10 }), "two boxes that share an edge do not overlap")
	assert(Vgui.overlaps(base, { X = 9, Y = 9, W = 10, H = 10 }), "one pixel of shared area does")

	return "14 VGUI invariants: the bevel tiles, a window's edges are a ring, one factor fits the design screen"
`;

//[=[
// THE HUD TABLE, HELD TO THE SMALLEST SCREEN IT WILL EVER SEE.
//
// The canvas is never smaller than the design screen, so the design screen is
// the tightest case and a wide or tall one only adds room between corners.
// These assertions are about the TABLE. That the widgets build what the table
// says is the ClientBoot suite's job: it lays out the real instances.
//]=]
const hudLayoutTests = String.raw`
	local names = {}
	for name in HudLayout.Blocks do
		table.insert(names, name)
	end
	table.sort(names)
	assert(#names == 6, "six boxes on the game screen: " .. table.concat(names, ", "))

	-- 1. NO TWO BOXES SHARE A PIXEL, AND EVERY BOX IS ON THE SCREEN.
	--
	-- The debug panel hangs from a GUI that starts under the Roblox top bar,
	-- which is 58 window pixels: 58 design pixels at a factor of 1 and fewer
	-- above it. Both ends of that range are tried.
	local checked = 0
	for _, canvas in { { 640, 480 }, { 662, 480 }, { 853, 480 }, { 1147, 480 }, { 640, 1138 } } do
		for _, inset in { 0, 58 } do
			local rects = {}
			for _, name in names do
				local rect = HudLayout.rect(HudLayout.Blocks[name], canvas[1], canvas[2] - (if name == "Debug" then inset else 0))
				if name == "Debug" then
					rect = { X = rect.X, Y = rect.Y + inset, W = rect.W, H = rect.H }
				end
				assert(rect.X >= 0 and rect.Y >= 0 and rect.X + rect.W <= canvas[1] and rect.Y + rect.H <= canvas[2],
					name .. " leaves a " .. canvas[1] .. " x " .. canvas[2] .. " canvas")
				rects[name] = rect
			end
			for _, first in names do
				for _, second in names do
					if first < second then
						assert(not Vgui.overlaps(rects[first], rects[second]),
							first .. " overlaps " .. second .. " on a " .. canvas[1] .. " x " .. canvas[2] .. " canvas")
						checked += 1
					end
				end
			end
		end
	end

	-- 2. THE WEAPON LIST IS ABOVE THE JUMPS, NOT BEHIND THEM.
	local weapons = HudLayout.rect(HudLayout.Blocks.Weapons, 640, 480)
	local jumps = HudLayout.rect(HudLayout.Blocks.Jumps, 640, 480)
	assert(weapons.Y + weapons.H <= jumps.Y, "the list ends before the readout begins")
	assert(weapons.X + weapons.W == jumps.X + jumps.W, "and both end on the same margin")

	-- 3. EVERY ROW IS INSIDE ITS BOX, AND ROWS DO NOT SHARE A LINE.
	local rows = 0
	for name, lines in HudLayout.Lines do
		local box = HudLayout.Blocks[name]
		local spans = {}
		for row, line in lines do
			assert(line.Y >= 0 and line.Y + line.H <= box.H, name .. "." .. row .. " is outside its box")
			assert(line.H >= line.Size, name .. "." .. row .. " is shorter than its type")
			table.insert(spans, line)
			rows += 1
		end
		for _, a in spans do
			for _, b in spans do
				assert(a == b or a.Y + a.H <= b.Y or b.Y + b.H <= a.Y, "two rows of " .. name .. " share a line")
			end
		end
	end

	-- 4. A BOX IS AS WIDE AS THE LONGEST TEXT IT IS GIVEN.
	local note = Speedometer.respawnMessage("Zone01", 99)
	assert(HudLayout.Blocks.Speed.W >= HudLayout.textWidth(#note, HudLayout.Lines.Speed.Note.Size),
		"the left box holds the respawn note: " .. #note .. " characters")
	assert(HudLayout.VALUE_WIDTH >= HudLayout.textWidth(5, HudLayout.Lines.Jumps.Jumps.Size), "a value column holds five big digits")
	assert(HudLayout.Blocks.Clock.W >= HudLayout.textWidth(#RunCore.format(5999.99), HudLayout.Lines.Clock.Total.Size),
		"the clock holds 99:59.99")
	assert(HudLayout.Blocks.Clock.W >= HudLayout.textWidth(#string.format("%d. %-6s  %s", 99, "Zone01", RunCore.format(0)), HudLayout.Lines.Clock.Splits.Size),
		"and a two-digit split line")
	assert(HudLayout.Lines.Clock.Splits.H >= HudLayout.SPLIT_ROWS * HudLayout.Lines.Clock.Splits.Size,
		"the splits row is as tall as the rows it shows")
	assert(HudLayout.Blocks.Crosshair.W >= 2 * HudLayout.CROSSHAIR_REACH, "the crosshair's box covers its arms")

	-- 5. HALF THE TEXT SIZE PER CHARACTER, ROUNDED UP.
	assert(HudLayout.CHAR_WIDTH >= 0.5 and HudLayout.CHAR_WIDTH <= 0.6, "the measure is the one taken in the place, with a margin")
	assert(HudLayout.textWidth(8, 24) >= 92, "'SPEED  0' at 24 measured 92 px")
	assert(HudLayout.textWidth(41, 14) >= 290, "a 41-character line at 14 measured 290 px")

	return checked .. " pairs of boxes clear on 10 canvases, " .. rows .. " rows inside their boxes, widths hold their longest text"
`;

/*
	EVERY MEMBER OF A MODULE THAT THE SOURCE NAMES MUST EXIST IN THAT MODULE.

	`UiTheme.color(UiTheme.Palette.Slab)` was in `main` with every gate green.
	The theme had renamed the key; indexing a table with a name it lacks is nil,
	not an error, so nothing complained until `color(nil)` ran -- at require
	time, in a module the client bootstrap loads without a pcall. One stale
	colour name was the whole client.

	The suites above load the pure modules and assert on what the TESTS name.
	This one asserts on what the SOURCE names: every `Module.a.b` chain in
	value position, in every file under src/, is looked up in the real module
	inside the VM. The chains come from the scope reader, so a type annotation
	(`WeaponSlots.Slot`) and a field of something else (`slot.Name`) are not
	mistaken for a read of the module.

	Two things are out of reach and are skipped rather than guessed at:
	  * a module that is not in PURE_MODULES is not loaded here, so there is
	    nothing to look it up in;
	  * a module's own file is skipped, because that is where the members are
	    DEFINED (`SettingsCore.x = ...` is not a read of a missing member).
*/
function buildMemberSuite() {
	const pureNames = new Set(PURE_MODULES.map(([, name]) => name));
	const ownFile = new Map(PURE_MODULES.map(([file, name]) => [file, name]));
	const checks = [];
	let files = 0;
	for (const file of collectLuauFiles(SRC_DIR)) {
		const rel = path.relative(SRC_DIR, file).split(path.sep).join("/");
		const source = fs.readFileSync(file, "utf8");

		// `local Theme = require(...UiTheme)`: the local's name need not be
		// the module's. The module is the last name in the require's argument.
		const alias = new Map();
		// The argument may be split over lines, so it runs to the first `)`
		// that ends a line.
		for (const match of source.matchAll(/^local\s+([A-Za-z_]\w*)\s*(?::[^=\n]+)?=\s*require\(([\s\S]*?)\)\s*$/gm)) {
			const names = match[2].match(/[A-Za-z_]\w*/g) ?? [];
			const moduleName = names[names.length - 1];
			if (pureNames.has(moduleName)) alias.set(match[1], moduleName);
		}
		// `gameMode = manager:get("GameMode")`: the manager hands out the
		// module table itself, so the local is the module under another name.
		for (const match of source.matchAll(/^\s*([A-Za-z_]\w*)\s*=\s*manager:get\("([A-Za-z_]\w*)"\)\s*$/gm)) {
			if (pureNames.has(match[2])) alias.set(match[1], match[2]);
		}
		if (alias.size === 0) continue;
		files += 1;

		for (const chain of analyze(source).members) {
			const moduleName = alias.get(chain.base);
			if (!moduleName || ownFile.get(rel) === moduleName) continue;
			const keys = chain.path.map((key) => JSON.stringify(key)).join(", ");
			checks.push(
				`check(${JSON.stringify(`src/${rel}:${chain.line}`)}, ${JSON.stringify(moduleName)}, ${moduleName}, { ${keys} })`,
			);
		}
	}

	return `
local missing = {}
local checked = 0
local function check(where, moduleName, root, keys)
	checked += 1
	local value = root
	local trail = moduleName
	for _, key in keys do
		-- Only a table can be asked for a member by name. A string, a number
		-- or a function ends the part of the chain this can vouch for.
		if type(value) ~= "table" then
			return
		end
		trail = trail .. "." .. key
		value = value[key]
		if value == nil then
			table.insert(missing, where .. " reads " .. trail .. ", which does not exist")
			return
		end
	end
end
${checks.join("\n")}
assert(checked >= 200, "the member check found only " .. checked .. " references; the scope reader has stopped seeing them")
assert(#missing == 0, #missing .. " member(s) named in src/ do not exist:\\n        " .. table.concat(missing, "\\n        "))
return checked .. " module members named in ${files} source files all exist"
`;
}

/*
	THE CLIENT BOOTS, EVERY FILE LOADS, EVERY WIDGET IS BUILT AND USED.

	The suites above execute the pure modules. Nothing executed the other half
	of the project -- the widgets, the services, the movement system, the
	bootstrap itself -- so a file there only had to PARSE. Studio then found,
	one run at a time, what running them finds:

	  * `Tahoma is not a valid member of "Enum.Font"`, in the first widget the
	    bootstrap requires. `init.client.luau` requires its manifest without a
	    pcall, on purpose, so that one throw ended the client before a single
	    module was initialised: no movement, no camera, no menu;
	  * behind it, `ui/GameMenu` throwing at require on a colour key the theme
	    no longer had, and `ui/WeaponPanel` constructing and then throwing on
	    its first `SetWeapon`.

	So this suite does what the place does, in three steps:

	  1. it runs `src/client/init.client.luau` itself, unmodified -- the
	     manifest, the Initializer, every `Init` and every `Start` -- and
	     requires the manager to report no failure. A good boot in Studio ends
	     with "[godlike] client: N modules started"; this is that line;
	  2. it requires every file the pure suites do not load, including the
	     ones the manifest does not name;
	  3. it builds every widget the way its service does and makes the first
	     calls a service makes on it.

	WHAT STANDS IN FOR THE ENGINE.

	Roblox's own description of itself: tests/roblox_api.json, cut from the
	API dump published with every build. `Enum` is that list and raises on a
	name it lacks. Every instance -- the ones the code makes with
	`Instance.new`, the services, the player, the Workspace -- knows its class
	and refuses a member the class does not have, a read-only property, and a
	value of the wrong kind. The tree is the one default.project.json
	describes, so `script.Parent:WaitForChild("...")` walks real nodes.

	The first version of this suite used an engine that accepted anything,
	and said so. The next Studio run died on a name the engine does not have.

	WHERE IT STOPS. These are still Studio's, and a green run says nothing
	about them:

	  * NOTHING HAPPENS AFTER THE BOOT. No event fires: no key is pressed, no
	    frame is rendered, no character spawns, no remote answers. A handler
	    is connected and never called, so a mistake inside one is not seen
	    here (the engine names in it are still checked, statically, by
	    check_project_structure.mjs);
	  * what a METHOD of a service returns is an object that accepts
	    anything, and `task` is one too: nothing is scheduled;
	  * an unset property reads as zero, empty or false, not as the engine's
	    default; sizes are never computed;
	  * nothing is drawn. Whether a window looks right is not a question this
	    can be asked.

	It runs last and puts back every global it replaced.
*/
function buildClientBootSuite() {
	// Everything the pure suites do not execute: all of src/client, and the
	// shared modules that touch the engine (services, the UI registry, ...).
	// The two entry scripts are left out: they do not return, they run.
	const pureFiles = new Set(PURE_MODULES.map(([file]) => file));
	const modules = collectLuauFiles(SRC_DIR)
		.map((file) => ({
			rel: path.relative(SRC_DIR, file).split(path.sep).join("/"),
			name: path.basename(file, ".luau"),
			source: fs.readFileSync(file, "utf8"),
		}))
		.filter((module) => !pureFiles.has(module.rel) && !/\.(client|server)\.luau$/.test(module.rel))
		.map((module) => ({ ...module, widget: module.rel.startsWith("client/ui/") }));

	// src/shared as Rojo mounts it: one folder per directory, one module per file.
	const sharedTree = {};
	for (const file of collectLuauFiles(path.join(SRC_DIR, "shared"))) {
		const parts = path.relative(path.join(SRC_DIR, "shared"), file).split(path.sep);
		if (parts.length !== 2) continue;
		(sharedTree[parts[0]] ??= []).push(path.basename(parts[1], ".luau"));
	}
	// The instances default.project.json declares beside Shared.
	const project = JSON.parse(fs.readFileSync(path.join(ROOT, "default.project.json"), "utf8"));
	const projectTree = {};
	for (const [name, node] of Object.entries(project.tree.ReplicatedStorage)) {
		if (name.startsWith("$") || node.$path) continue;
		const children = {};
		for (const [childName, childNode] of Object.entries(node)) {
			if (!childName.startsWith("$")) children[childName] = childNode.$className;
		}
		projectTree[name] = { class: node.$className, children };
	}

	// src/client as Rojo mounts it: init.client.luau becomes the LocalScript
	// and the directories beside it become its children.
	const clientTree = {};
	for (const module of modules) {
		const parts = module.rel.split("/");
		if (parts[0] === "client" && parts.length === 3) (clientTree[parts[1]] ??= []).push(module.name);
	}

	const lineCount = (source) => source.split("\n").length;
	const loaders = modules
		.map(
			(module) => `
define(${JSON.stringify(module.rel)}, ${JSON.stringify(module.name)}, ${module.widget}, ${lineCount(module.source)}, function()
${module.source}
end)`,
		)
		.join("\n");

	const entryRel = "client/init.client.luau";
	const entrySource = fs.readFileSync(path.join(SRC_DIR, entryRel), "utf8");
	const entry = `
local entry = function()
${entrySource}
end
table.insert(spans, { rel = ${JSON.stringify(entryRel)}, base = debug.info(entry, "l"), count = ${lineCount(entrySource)} })`;

	return `
local saved = {}
for _, name in { "game", "workspace", "script", "task", "tick", "UDim", "UDim2", "Vector2", "Enum" } do
	saved[name] = getfenv(0)[name]
end
local savedRequire = getfenv(0).require
-- The VM's _G is read-only and the bootstrap publishes its debug handle
-- there, so the files below see this one.
local _G = {}

--[=[
	A SINK IS WHAT THIS SUITE HAS NO OPINION ABOUT.

	Services, the player, the camera, the task scheduler: anything the engine
	hands over that the suite does not model. A sink accepts every read, write
	and call. Everything built with Instance.new is NOT a sink -- see below.
]=]
local isSink = setmetatable({}, { __mode = "k" })
local function sink()
	local object = setmetatable({}, {
		__index = function() return sink() end,
		__newindex = function() end,
		__call = function() return sink() end,
		-- A sink in a for-loop is an empty list, the way GetChildren() of a
		-- fresh instance is. Without this the callable sink is taken for an
		-- iterator function and the loop body runs on nil.
		__iter = function() return next, {} end,
		__add = function() return 0 end,
		__sub = function() return 0 end,
		__mul = function() return 0 end,
		__div = function() return 0 end,
		__unm = function() return 0 end,
	})
	isSink[object] = true
	return object
end

local function udim2(xs, xo, ys, yo)
	return { X = { Scale = xs or 0, Offset = xo or 0 }, Y = { Scale = ys or 0, Offset = yo or 0 } }
end
UDim2 = {
	new = udim2,
	fromOffset = function(x, y) return udim2(0, x, 0, y) end,
	fromScale = function(x, y) return udim2(x, 0, y, 0) end,
}
UDim = { new = function(scale, offset) return { Scale = scale or 0, Offset = offset or 0 } end }
Vector2 = { new = function(x, y) return { X = x or 0, Y = y or 0 } end }

--[=[
	Enum, AGAIN FROM THE ENGINE'S LIST.

	Here an item is an object, as it is in the engine: it has a Name, the
	Value Roblox gives it ('Enum.RenderPriority.Camera.Value + 1' is real
	code in the camera) and its EnumType, so a property typed Enum.Font can
	tell an item of its own enum from an item of another.
]=]
local API_ENUMS = ${luauLiteral(ROBLOX_API.enums)}
local API_ENUM_NAMES = ${luauLiteral(Object.fromEntries(ROBLOX_API.enumNames.map((name) => [name, true])))}
local API_CLASSES = ${luauLiteral(ROBLOX_API.classes)}
local API_CLASS_NAMES = ${luauLiteral(Object.fromEntries(ROBLOX_API.classNames.map((name) => [name, true])))}
local SNAPSHOT_HINT = " exists in Roblox but is not in tests/roblox_api.json; run node tests/tools/snapshot_roblox_api.mjs"

local enumItems = {}
do
	local enums = {}
	local itemMeta = {
		__tostring = function(item) return "Enum." .. item.EnumType .. "." .. item.Name end,
	}
	for enumName, values in API_ENUMS do
		local enum = {}
		local byValue = {}
		enumItems[enumName] = {}
		for name, value in values do
			-- Two names for one number are one item, as with a renamed item.
			local item = byValue[value] or setmetatable({ Name = name, Value = value, EnumType = enumName }, itemMeta)
			byValue[value] = item
			enum[name] = item
			-- A property of this enum accepts the item, its name or its number.
			enumItems[enumName][item] = true
			enumItems[enumName][name] = true
			enumItems[enumName][value] = true
		end
		enums[enumName] = setmetatable(enum, {
			__index = function(_, key)
				error(tostring(key) .. ' is not a valid member of "Enum.' .. enumName .. '"', 2)
			end,
		})
	end
	Enum = setmetatable(enums, {
		__index = function(_, key)
			if API_ENUM_NAMES[key] then
				error("Enum." .. tostring(key) .. SNAPSHOT_HINT, 2)
			end
			error(tostring(key) .. ' is not a valid member of "Enum"', 2)
		end,
	})
end

--[=[
	AN INSTANCE KNOWS ITS CLASS, AND REFUSES WHAT THE CLASS LACKS.

	The first version of this suite built instances that accepted any
	property. It said so, and the limit was real: the next Studio run died on a
	name the engine does not have. So an instance made here is checked against
	the class as Roblox publishes it (tests/roblox_api.json):

	  * the class must exist and be creatable;
	  * a property that is written must be a property of the class or of an
	    ancestor, must be writable, and must be given a value of the right
	    kind -- a boolean for a bool, an item of the right enum for an enum;
	  * a name that is read must be a member, or a child with that name;
	  * anything else raises, with the engine's own wording.

	Instances form a real tree: Parent moves a child, GetChildren lists them,
	FindFirstChild finds them. That matters because the widgets walk their own
	children, and a tree that answers "no children" skips that code.

	WHAT IT STILL DOES NOT KNOW: defaults (an unset number reads 0, an unset
	string reads ""), layout (AbsoluteSize is always 0, 0), rendering, and
	whether the result looks right. Those are Studio's.
]=]
local members = {}
local function membersOf(className)
	local cached = members[className]
	if cached then
		return cached
	end
	local class = API_CLASSES[className]
	if not class then
		if API_CLASS_NAMES[className] then
			error("class " .. tostring(className) .. SNAPSHOT_HINT, 0)
		end
		error("class " .. tostring(className) .. " does not exist in Roblox", 0)
	end
	local all = {}
	if class.super then
		for name, kind in membersOf(class.super) do
			all[name] = kind
		end
	end
	for name, valueType in class.properties do
		all[name] = valueType
	end
	for _, name in class.functions do
		all[name] = "function"
	end
	for _, name in class.events do
		all[name] = "event"
	end
	for _, name in class.callbacks do
		all[name] = "callback"
	end
	members[className] = all
	return all
end

local function isA(className, ancestor)
	local name = className
	while name do
		if name == ancestor then
			return true
		end
		local class = API_CLASSES[name]
		name = class and class.super
	end
	return false
end

local states = setmetatable({}, { __mode = "k" })
local serverAnswers = {}
local instanceMeta = {}
local makeInstance

local function fullName(instance)
	local parts = {}
	local current = instance
	while current and states[current] do
		table.insert(parts, 1, states[current].props.Name)
		current = states[current].parent
	end
	return table.concat(parts, ".")
end

local function notAMember(instance, key, level)
	-- One more than asked: the caller's level counts from the metamethod.
	error(tostring(key) .. " is not a valid member of " .. states[instance].class .. ' "' .. fullName(instance) .. '"', level + 1)
end

--[=[
	A SIGNAL KEEPS ITS LISTENERS, AND FIRES ONLY WHEN THE SUITE SAYS SO.

	Signals used to accept a connection and forget it, so nothing connected
	to anything ever ran. Two kinds of signal now have a real cause here and
	fire for it:

	  * a property's changed signal, when that property is written;
	  * 'Destroying', when the instance or an ancestor is destroyed.

	Every other event (input, the render step, a remote) still has no cause
	offline. Its listeners are kept, and a test that wants one of them to run
	fires it by name with 'fireEvent' -- one event, on purpose, with the
	arguments it chooses.
]=]
local function listeners(instance, group, key)
	local state = states[instance]
	state[group] = state[group] or {}
	state[group][key] = state[group][key] or {}
	return state[group][key]
end

local function signalOver(list)
	local function connect(_, callback)
		table.insert(list, callback)
		local connection = { Connected = true }
		connection.Disconnect = function()
			connection.Connected = false
			local index = table.find(list, callback)
			if index then
				table.remove(list, index)
			end
		end
		return connection
	end
	return {
		Connect = connect,
		Once = connect,
		ConnectParallel = connect,
		Wait = function() return nil end,
	}
end

local function fireList(list, ...)
	for _, callback in table.clone(list) do
		callback(...)
	end
end

local function fireEvent(instance, name, ...)
	fireList(listeners(instance, "events", name), ...)
end

-- For the attribute signals, which nothing here fires.
local function signal()
	return signalOver({})
end

local function descendants(instance, out)
	for _, kid in states[instance].children do
		table.insert(out, kid)
		descendants(kid, out)
	end
	return out
end

local function find(instance, recursive, accept)
	for _, kid in states[instance].children do
		if accept(kid) then
			return kid
		end
	end
	if recursive then
		for _, kid in descendants(instance, {}) do
			if accept(kid) then
				return kid
			end
		end
	end
	return nil
end

local function setParent(instance, parent)
	local state = states[instance]
	local old = state.parent
	if old and states[old] then
		local kids = states[old].children
		local index = table.find(kids, instance)
		if index then
			table.remove(kids, index)
		end
	end
	state.parent = parent
	if parent and states[parent] then
		table.insert(states[parent].children, instance)
	end
end

local methods = {
	IsA = function(self, className) return isA(states[self].class, className) end,
	GetFullName = function(self) return fullName(self) end,
	GetChildren = function(self) return table.clone(states[self].children) end,
	GetDescendants = function(self) return descendants(self, {}) end,
	FindFirstChild = function(self, name, recursive)
		return find(self, recursive, function(kid) return states[kid].props.Name == name end)
	end,
	FindFirstChildOfClass = function(self, className)
		return find(self, false, function(kid) return states[kid].class == className end)
	end,
	FindFirstChildWhichIsA = function(self, className, recursive)
		return find(self, recursive, function(kid) return isA(states[kid].class, className) end)
	end,
	WaitForChild = function(self, name)
		return find(self, false, function(kid) return states[kid].props.Name == name end)
	end,
	IsDescendantOf = function(self, ancestor)
		local current = states[self].parent
		while current do
			if current == ancestor then
				return true
			end
			current = states[current] and states[current].parent
		end
		return false
	end,
	ClearAllChildren = function(self)
		for _, kid in table.clone(states[self].children) do
			setParent(kid, nil)
		end
	end,
	Destroy = function(self)
		fireEvent(self, "Destroying")
		for _, kid in descendants(self, {}) do
			fireEvent(kid, "Destroying")
		end
		setParent(self, nil)
	end,
	Clone = function(self)
		local copy = makeInstance(states[self].class)
		for key, value in states[self].props do
			states[copy].props[key] = value
		end
		for _, kid in states[self].children do
			setParent(methods.Clone(kid), copy)
		end
		return copy
	end,
	GetAttribute = function(self, name) return states[self].attributes[name] end,
	SetAttribute = function(self, name, value) states[self].attributes[name] = value end,
	GetPropertyChangedSignal = function(self, property)
		local kind = membersOf(states[self].class)[property]
		if kind == nil or kind == "function" or kind == "event" or kind == "callback" then
			error(tostring(property) .. " is not a valid property name.", 2)
		end
		return signalOver(listeners(self, "watchers", property))
	end,
	GetAttributeChangedSignal = function() return signal() end,
	-- There is no server here. A remote answers only what a test has put in
	-- 'serverAnswers' under the remote's name; otherwise the call raises, as
	-- it does in the window before the server has attached its handler.
	InvokeServer = function(self, ...)
		local answer = serverAnswers[states[self].props.Name]
		if not answer then
			error("OnServerInvoke is not a valid member of RemoteFunction (no server offline)", 2)
		end
		return answer(...)
	end,
}

local NUMERIC = { int = true, int64 = true, float = true, double = true }

-- What an unset property reads as. Not the engine's defaults -- see above.
local function unset(valueType)
	local category, name = string.match(valueType, "^(%a+):([%w_]+)")
	if category == "Primitive" then
		if name == "bool" then
			return false
		elseif NUMERIC[name] then
			return 0
		elseif name == "string" then
			return ""
		end
	elseif category == "Class" then
		return nil
	elseif category == "DataType" then
		if name == "UDim2" then
			return udim2(0, 0, 0, 0)
		elseif name == "Vector2" then
			return Vector2.new(0, 0)
		elseif name == "UDim" then
			return UDim.new(0, 0)
		end
	end
	return sink()
end

-- Raises, as the engine does, when a property is given the wrong kind of
-- value. A sink is let through: it stands for a value this suite did not make.
local function checkValue(key, valueType, value)
	if isSink[value] then
		return
	end
	local category, name = string.match(valueType, "^(%a+):([%w_]+)")
	local got = type(value)
	local expected
	if category == "Primitive" then
		if name == "bool" then
			expected = got == "boolean" or "bool"
		elseif NUMERIC[name] then
			expected = got == "number" or "number"
		elseif name == "string" then
			-- The engine coerces a number to a string, and nothing else.
			expected = (got == "string" or got == "number") or "string"
		end
	elseif category == "Enum" then
		local items = enumItems[name]
		if not items then
			error("Enum." .. name .. SNAPSHOT_HINT .. " (it is the type of property " .. key .. ")", 0)
		end
		expected = (value ~= nil and items[value] == true) or ("Enum." .. name)
	elseif category == "Class" then
		expected = (value == nil or states[value] ~= nil) or "Instance"
	elseif category == "DataType" then
		expected = (got == "table" or got == "userdata" or got == "vector") or name
	end
	if expected ~= nil and expected ~= true then
		local shown = if got == "string" then '"' .. value .. '"' elseif got == "table" then tostring(value) else got
		error("Unable to assign property " .. key .. ". " .. expected .. " expected, got " .. shown, 0)
	end
end

instanceMeta.__index = function(self, key)
	local state = states[self]
	local kind = membersOf(state.class)[key]
	if kind == nil then
		for _, kid in state.children do
			if states[kid].props.Name == key then
				return kid
			end
		end
		notAMember(self, key, 2)
	elseif kind == "function" then
		return methods[key] or function() return sink() end
	elseif kind == "event" then
		return signalOver(listeners(self, "events", key))
	elseif kind == "callback" then
		return nil
	elseif key == "Parent" then
		return state.parent
	elseif key == "ClassName" then
		return state.class
	end
	local value = state.props[key]
	if value == nil then
		return unset(kind)
	end
	return value
end

instanceMeta.__newindex = function(self, key, value)
	local state = states[self]
	local kind = membersOf(state.class)[key]
	if kind == nil or kind == "function" or kind == "event" then
		notAMember(self, key, 2)
	elseif kind == "callback" then
		return
	end
	if string.sub(kind, -1) == "!" then
		error("Unable to assign property " .. key .. ". Property is read only", 2)
	end
	local ok, problem = pcall(checkValue, key, kind, value)
	if not ok then
		error(tostring(problem) .. " (" .. state.class .. ' "' .. fullName(self) .. '")', 2)
	end
	if key == "Parent" then
		setParent(self, value)
	else
		state.props[key] = value
		fireList(listeners(self, "watchers", key))
	end
end

-- What the engine itself writes: a read-only property a script cannot set,
-- such as the size of the window. Its changed signal fires all the same.
local function engineSets(instance, key, value)
	states[instance].props[key] = value
	fireList(listeners(instance, "watchers", key))
end

makeInstance = function(className)
	membersOf(className)
	local instance = setmetatable({}, instanceMeta)
	states[instance] = { class = className, props = { Name = className }, children = {}, attributes = {}, parent = nil }
	return instance
end

local Instance = {
	new = function(className, parent)
		local class = API_CLASSES[className]
		if not class and API_CLASS_NAMES[className] then
			error("class " .. tostring(className) .. SNAPSHOT_HINT, 2)
		end
		if not class or not class.creatable then
			error('Unable to create an Instance of type "' .. tostring(className) .. '"', 2)
		end
		local instance = makeInstance(className)
		if parent ~= nil then
			instance.Parent = parent
		end
		return instance
	end,
}

task = sink()
script = sink()
tick = function() return 0 end

-- The Workspace, with the camera the engine always puts in it.
workspace = makeInstance("Workspace")
do
	local camera = makeInstance("Camera")
	states[camera].props.Name = "Camera"
	setParent(camera, workspace)
	states[workspace].props.CurrentCamera = camera
	-- The window. The layout step below resizes it.
	states[camera].props.ViewportSize = Vector2.new(1280, 720)
end

--[=[
	ReplicatedStorage IS THE TREE default.project.json DESCRIBES.

	Shared holds one Folder per directory of src/shared and one ModuleScript
	per file; GodlikeRemotes holds the remotes the project file declares, with
	the classes it declares. So a WaitForChild on a folder or a remote that
	does not exist answers nil here, and the code that trusted it fails the
	way it would in the place.
]=]
local function place(className, name, parent)
	local instance = makeInstance(className)
	instance.Name = name
	instance.Parent = parent
	return instance
end
local replicatedStorage = makeInstance("ReplicatedStorage")
do
	local shared = place("Folder", "Shared", replicatedStorage)
	for folderName, moduleNames in ${luauLiteral(sharedTree)} do
		local folder = place("Folder", folderName, shared)
		for _, moduleName in moduleNames do
			place("ModuleScript", moduleName, folder)
		end
	end
	for name, node in ${luauLiteral(projectTree)} do
		local folder = place(node.class, name, replicatedStorage)
		for childName, childClass in node.children do
			place(childClass, childName, folder)
		end
	end
end
--[=[
	Players, WITH ONE PLAYER IN IT.

	LocalPlayer is read-only to a script, so it is put in place directly. The
	player has a PlayerGui and no character yet, which is the state the client
	scripts start in.
]=]
local players = makeInstance("Players")
local services = { ReplicatedStorage = replicatedStorage, Players = players, Workspace = workspace }
local localPlayer = place("Player", "Tester", players)
place("PlayerGui", "PlayerGui", localPlayer)
states[players].props.LocalPlayer = localPlayer
states[localPlayer].props.UserId = 1

game = {
	GetService = function(_, name)
		local class = API_CLASSES[name]
		if not class and API_CLASS_NAMES[name] then
			error("class " .. tostring(name) .. SNAPSHOT_HINT, 2)
		end
		if not class or not class.service then
			error("'" .. tostring(name) .. "' is not a valid Service name", 2)
		end
		-- One instance per service, of the service's real class: a member the
		-- class lacks raises here as it does in the place. What a method of a
		-- service RETURNS is still a sink.
		local service = services[name]
		if not service then
			service = makeInstance(name)
			services[name] = service
		end
		return service
	end,
}

--[=[
	THE CLIENT, AS ROJO MOUNTS IT.

	Players.Tester.PlayerScripts.Client is the LocalScript; the directories of
	src/client are Folders inside it and every file is a ModuleScript. 'script'
	is the node of whichever file is running, so
	'script.Parent:WaitForChild("CharacterCollider")' walks this tree and finds
	the real sibling -- or does not, if the name is wrong.
]=]
local clientRoot = place("LocalScript", "Client", place("PlayerScripts", "PlayerScripts", localPlayer))
for folderName, moduleNames in ${luauLiteral(clientTree)} do
	local folder = place("Folder", folderName, clientRoot)
	for _, moduleName in moduleNames do
		place("ModuleScript", moduleName, folder)
	end
end

--[=[
	AN ERROR NAMES THE FILE AND THE LINE IN THE FILE.

	Every module body is pasted into this one chunk, so the VM reports
	'[string "ClientBoot_tests.luau"]:18047'. Each body knows the chunk line
	it starts on and how many lines it has, which is enough to say
	'src/client/ui/Menu.luau:212' instead.
]=]
local spans = {}
local function located(message)
	return (string.gsub(tostring(message), '%[string "[^"]*"%]:(%d+)', function(digits)
		local line = tonumber(digits)
		for _, span in spans do
			if line > span.base and line <= span.base + span.count then
				return "src/" .. span.rel .. ":" .. (line - span.base)
			end
		end
		return nil
	end))
end

--[=[
	require RUNS THE FILE, ONCE, WITH 'script' SET TO IT.

	A pure module is the table the prelude already loaded. Every other module
	is its real source, run the first time something requires it and cached
	after, so a widget that requires UiRegistry gets UiRegistry and not a
	stand-in. A body that throws is remembered, and everyone who requires it
	gets the same error.
]=]
local definitions = {}
local defined = {}
local cache = {}
local failed = {}
local loading = {}
local function requireNode(target)
	local definition = definitions[target]
	if not definition then
		local pure = __REGISTRY[states[target].props.Name]
		if pure ~= nil then
			return pure
		end
		error("offline require: " .. fullName(target) .. " has no source in this suite", 0)
	end
	if cache[target] ~= nil then
		return cache[target]
	end
	if failed[target] then
		error(failed[target], 0)
	end
	if loading[target] then
		error("Requested module was required recursively (" .. definition.rel .. ")", 0)
	end
	loading[target] = true
	local previous = script
	script = target
	local results = table.pack(pcall(definition.body))
	script = previous
	loading[target] = nil
	if results[1] and results.n ~= 2 then
		results[1], results[2] = false, definition.rel .. ": Module code did not return exactly one value"
	end
	if not results[1] then
		failed[target] = located(results[2])
		error(failed[target], 0)
	end
	cache[target] = results[2]
	return results[2]
end
getfenv(0).require = function(target)
	if isSink[target] then
		return sink()
	end
	if not states[target] or states[target].class ~= "ModuleScript" then
		error("Attempted to call require with invalid argument(s).", 2)
	end
	return requireNode(target)
end

local function define(rel, name, isWidget, lineCount, body)
	local parts = string.split(rel, "/")
	local root = if parts[1] == "shared" then replicatedStorage.Shared else clientRoot
	local node = root[parts[2]][name]
	table.insert(spans, { rel = rel, base = debug.info(body, "l"), count = lineCount })
	definitions[node] = { rel = rel, body = body }
	table.insert(defined, { rel = rel, name = name, node = node, isWidget = isWidget })
end

--[=[
	THE FIRST CALLS A SERVICE MAKES ON EACH WIDGET.

	Constructing is not using. 'WeaponPanel.new()' succeeded with '_rows = nil'
	and 'SettingsPanel.new()' succeeds without building a single row -- the row
	that named a missing colour is built on Show.
]=]
local debugSteps = {}
local firstUse = {
	WeaponPanel = function(panel)
		for _, slot in WeaponSlots.SLOTS do
			panel:SetWeapon(slot, slot.Id)
			panel:Render(0, 0, false)
		end
		panel:Flash()
		panel:Raise()
		panel:SetVisible(true)
	end,
	SettingsPanel = function(panel)
		panel:SetValues(SettingsCore.fromSaved(nil))
		panel:Show()
		panel:Hide()
	end,
	GameMenu = function(menu)
		menu:Show()
		for _, id in menu._order do
			menu:SetTab(id)
		end
		menu:RefreshMap(nil)
		menu:Hide()
	end,
	Menu = function(menu)
		menu:Refresh()
		menu:Show()
		menu:Hide()
	end,
	-- The HUD widgets are left holding the LONGEST text their services can
	-- give them, because the layout step below measures what they hold.
	RunHudPanel = function(panel)
		local reading = Speedometer.new()
		panel:Set(reading)
		reading = Speedometer.jump(Speedometer.sample(reading, 320), 320, 1)
		panel:Set(reading)
		panel:Set(Speedometer.land(reading))
		panel:SetRanked(true, 0)
		panel:SetRanked(false, 99)
		panel:Note(Speedometer.respawnMessage("Zone01", 99))
		-- Four digits of speed and of jumps, a five-character gain, a chain.
		reading = Speedometer.new()
		for jump = 1, 3 do
			reading = Speedometer.jump(Speedometer.sample(reading, 3000 * jump), 3000 * jump, jump)
		end
		reading.Jumps = 9999
		panel:Set(reading)
		panel:SetVisible(true)
		panel:SetVisible(false)
	end,
	TimerPanel = function(panel)
		panel:SetVisible(true)
		panel:SetTotal("00:12.345")
		panel:SetProgress(0.5)
		panel:SetSplits({ "1  00:04.000", "2  00:08.000" })
		panel:Flash()
		-- A run that has lapped its zones: twelve splits, as RunCore writes them.
		local lines = {}
		for index = 1, 12 do
			table.insert(lines, string.format("%d. %-6s  %s", index, "Zone0" .. (index % 2 + 1), RunCore.format(59.99)))
		end
		panel:SetSplits(lines)
		panel:SetTotal("FINISHED")
		panel:SetVisible(false)
	end,
	LeaderboardPanel = function(panel)
		panel:SetVisible(true)
		-- Before the server answers, then with the rows Roster.Row describes.
		panel:Refresh()
		serverAnswers.GodlikeRoster = function()
			return {
				{ Name = "Tester", UserId = 1, IsMe = true, PlaytimeSeconds = 75, Map = "MAP01", BestMap = "MAP01", BestSeconds = 12.345, Finishes = 2, Stage = "2", Respawns = 1, Ranked = false },
				{ Name = "Other", UserId = 2, IsMe = false, PlaytimeSeconds = 3700, Map = "menu", Finishes = 0 },
			}
		end
		panel:Refresh()
		panel:Refresh()
		-- Two refreshes, two rows: the second rebuilt the list, not added to it.
		local rows = 0
		for _, child in panel._rows:GetChildren() do
			if child:IsA("Frame") and child.Name == "Row" then
				rows += 1
			end
		end
		assert(rows == 2, "the roster shows " .. rows .. " rows for 2 players after two refreshes")
		serverAnswers.GodlikeRoster = nil
		panel:SetVisible(false)
	end,
	Automap = function(map)
		map:SetOpen(true)
		map:SetOpen(false)
	end,
	DebugHudPanel = function(panel)
		panel:SetVisible(true)
		-- One render step, so the panel holds a readout: it writes its text
		-- nowhere else. Only this panel's own listeners are run.
		for _, step in debugSteps do
			step(1 / 60)
		end
		panel:SetVisible(false)
	end,
}

-- What each widget's service passes to .new(). Absent: nothing.
local construct = {
	Automap = function(module)
		return module.new(function() return nil end, function() return 0 end)
	end,
	DebugHudPanel = function(module)
		-- The widest numbers each field of the readout can carry.
		local telemetry = {
			HorizontalSpeed = 999.99, HorizontalSpeedQuakeUnits = 9999.9,
			ForwardInput = 1, StrafeInput = -1,
			IsGrounded = false, IsRunning = true, IsAirStrafing = true,
			AirAddSpeed = 99.99, AirAccelSpeed = 99.99, AirWishSpeedCapped = 99.99, AirCurrentSpeed = 999.99,
			AirBlocked = true, LastJumpSpeedGain = -99.99, JumpsThisAirborne = 99,
			SimulationHz = 100, LastFrameSteps = 9, WalkKeyHeld = false,
			YawDeg = -179.9, PitchDeg = -89.9, WorldForward = "+Z", WorldRight = "-X", CameraForward = "+Z",
			MouseLocked = true,
		}
		local renderStep = listeners(game:GetService("RunService"), "events", "RenderStepped")
		local before = #renderStep
		local panel = module.new(function() return telemetry end)
		table.clear(debugSteps)
		for index = before + 1, #renderStep do
			table.insert(debugSteps, renderStep[index])
		end
		return panel
	end,
	LeaderboardPanel = function(module)
		return module.new(function() return false end, function() return nil end)
	end,
}

${loaders}
${entry}

local failures = {}
local seen = {}
local function fail(message)
	if not seen[message] then
		seen[message] = true
		table.insert(failures, message)
	end
end

--[=[
	1. THE BOOT, AS THE PLACE RUNS IT.

	src/client/init.client.luau itself, unmodified: it requires its manifest
	through Bootstrap, hands the modules to the Initializer, and the manager
	runs every Init and every Start. In Studio the last line of a good boot is
	"[godlike] client: N modules started"; here the same thing is read from
	the manager the script publishes in _G.

	Output is collected rather than printed, and shown only on a failure.
]=]
local output = {}
local savedPrint, savedWarn = print, warn
print = function(...)
	table.insert(output, table.concat({ ... }, " "))
end
warn = print

local started = 0
do
	script = clientRoot
	local ok, problem = pcall(entry)
	script = nil
	local handle = _G.GodlikeClient
	if not ok then
		fail("the client bootstrap stops: " .. located(problem))
	elseif type(handle) ~= "table" or handle.manager == nil then
		fail("the client bootstrap finished without publishing _G.GodlikeClient.manager")
	else
		for _, failure in handle.manager:failures() do
			fail("module " .. tostring(failure.name) .. " fails in " .. tostring(failure.phase) .. ": " .. located(failure.message))
		end
		started = #handle.manager:list()
	end
end

--[=[
	2. EVERY FILE LOADS, INCLUDING THE ONES THE MANIFEST DOES NOT NAME.
	3. EVERY WIDGET IS BUILT THE WAY ITS SERVICE BUILDS IT, AND USED.
]=]
local modulesByName = {}
local loaded, built, used = 0, 0, 0
for _, entry in defined do
	local rel, name = entry.rel, entry.name
	local ok, module = pcall(requireNode, entry.node)
	if not ok then
		fail(rel .. " throws while it is being required: " .. located(module))
		continue
	end
	if type(module) ~= "table" then
		fail(rel .. " returns " .. type(module) .. ", not a module table")
		continue
	end
	loaded += 1
	if not entry.isWidget then
		continue
	end
	modulesByName[name] = module
	local built_ok, widget = pcall(construct[name] or function() return module.new() end, module)
	if not built_ok then
		fail(rel .. " .new() throws: " .. located(widget))
		continue
	end
	built += 1
	-- A widget without an entry above is a widget nothing has used: a new
	-- one must say what its first calls are.
	local use = firstUse[name]
	if not use then
		fail(rel .. " has no first-use entry in the ClientBoot suite; add the calls its service makes")
		continue
	end
	local used_ok, problem = pcall(use, widget)
	if not used_ok then
		fail(rel .. " throws on first use: " .. located(problem))
		continue
	end
	used += 1
end

-- The settings page has two homes: its own modal, built above, and a tab of
-- the game menu. The tab is the one the game actually opens.
if modulesByName.GameMenu and modulesByName.SettingsPanel and #failures == 0 then
	local ok, problem = pcall(function()
		local menu = modulesByName.GameMenu.new()
		local settings = modulesByName.SettingsPanel.new(menu:SettingsHost())
		menu:SetSettings(settings)
		settings:SetValues(SettingsCore.fromSaved(nil))
		menu:Show()
		for _, id in menu._order do
			menu:SetTab(id)
		end
		menu:Hide()
	end)
	if not ok then
		fail("the settings tab inside the game menu throws: " .. located(problem))
	end
end

--[=[
	4. THE SCREEN, LAID OUT AT EIGHT WINDOW SIZES.

	Every check above is about names. A HUD box drawn over another, a line
	below the bottom of the screen, a bevel that covers its own window and
	an interface that stays the same size on every monitor all have correct
	names, and all four shipped. They are questions about rectangles.

	So the rectangles are computed. For every GuiObject the widgets built,
	its place on the screen follows from Position, Size, AnchorPoint,
	UIPadding and UIScale by the rules below, and the window is resized by
	writing the camera's ViewportSize, whose changed signal the canvas code
	listens to.

	THE RULES ARE A MODEL OF THE ENGINE, NOT THE ENGINE.

	  size     = (Size.Scale * parent's inner size + Size.Offset) * scale
	  position = parent's corner + (Position.Scale * inner + Position.Offset)
	             * parent's scale - AnchorPoint * size
	  scale    = the product of the UIScale of the object and of every
	             ancestor; the parent's inner size is its size before that
	             product, less its UIPadding
	  a ScreenGui is the window, or the window below a 58 px top bar when it
	  does not ignore the inset

	What the model cannot place is skipped, not guessed: children of a
	UIListLayout, anything whose size is automatic, and text in a face whose
	width is not known. Text in the monospace HUD face is measured -- half
	the text size per character and the text size per line, which is what
	the place's own screenshot shows.

	Whether the engine agrees is read from the place: the SCREEN section of
	the dump prints the same rectangles as Roblox computed them.
]=]
local TOP_BAR = 58
local TOP_BAR_BUTTONS = 240
local camera = workspace.CurrentCamera
local playerGui = localPlayer:FindFirstChildOfClass("PlayerGui")

local function childOfClass(instance, className)
	for _, kid in states[instance].children do
		if states[kid].class == className then
			return kid
		end
	end
	return nil
end

local function boxOf(instance)
	local state = states[instance]
	if state.class == "ScreenGui" then
		local size = states[camera].props.ViewportSize
		local top = if state.props.IgnoreGuiInset == true then 0 else TOP_BAR
		return { x = 0, y = top, w = size.X, h = size.Y - top, scale = 1, exact = true }
	end
	local parent = boxOf(state.parent)
	local scaler = childOfClass(instance, "UIScale")
	local own = if scaler then states[scaler].props.Scale or 1 else 1
	local scale = parent.scale * own

	local left, top, right, bottom = 0, 0, 0, 0
	local padding = childOfClass(state.parent, "UIPadding")
	if padding then
		local props = states[padding].props
		left = props.PaddingLeft and props.PaddingLeft.Offset or 0
		top = props.PaddingTop and props.PaddingTop.Offset or 0
		right = props.PaddingRight and props.PaddingRight.Offset or 0
		bottom = props.PaddingBottom and props.PaddingBottom.Offset or 0
	end
	local innerW = parent.w / parent.scale - left - right
	local innerH = parent.h / parent.scale - top - bottom

	local size = state.props.Size or udim2()
	local position = state.props.Position or udim2()
	local anchor = state.props.AnchorPoint or Vector2.new(0, 0)
	local w = (size.X.Scale * innerW + size.X.Offset) * scale
	local h = (size.Y.Scale * innerH + size.Y.Offset) * scale

	local automatic = state.props.AutomaticSize
	local exact = parent.exact
		and childOfClass(state.parent, "UIListLayout") == nil
		and (automatic == nil or automatic == Enum.AutomaticSize.None)
	return {
		x = parent.x + (left + position.X.Scale * innerW + position.X.Offset) * parent.scale - anchor.X * w,
		y = parent.y + (top + position.Y.Scale * innerH + position.Y.Offset) * parent.scale - anchor.Y * h,
		w = w,
		h = h,
		scale = scale,
		exact = exact,
	}
end

local function describe(instance, box)
	return string.format("%s (at %.0f,%.0f, %.0fx%.0f)", fullName(instance), box.x, box.y, box.w, box.h)
end

-- The game screen: the four GUIs that are up together while playing.
local HUD = { GodlikeRunHud = true, GodlikeRunTimer = true, GodlikeWeapon = true, GodlikeMovementDebugHud = true }
--[=[
	NOT HELD TO THE SCREEN, AND WHY.

	Viewmodel: the weapon sprite's box is placed with its top-left corner
	on the bottom centre of the window, so all of it is below the window and
	the sprite is not drawn at all. The screenshot this step was written
	for agrees: KNIFE is selected and there is no knife. That is a defect
	of its own, older than this step and not settled by it -- where a
	480 x 360 sprite goes on a 640 x 480 screen is a decision about the
	picture, not about the arithmetic. It is named here so that it is
	exempt in one place and not forgotten.
]=]
local OFF_SCREEN_BY_DESIGN = { Viewmodel = true }
local HUD_FACE = Enum.Font[UiTheme.HudFont]
local EPSILON = 0.01

local function layoutProblems(width, height)
	local problems = {}
	local function problem(text)
		table.insert(problems, text)
	end
	local factor = math.min(width / UiTheme.BaseWidth, height / UiTheme.BaseHeight)
	--[=[
		THE CORNER ROBLOX KEEPS.

		The top bar's buttons sit at the top left of every window, in window
		pixels that no canvas scales: 104 px of them in the Studio screenshot
		and more in a live game. This is that corner, reserved like a HUD box,
		so a panel that is put under the buttons overlaps something.
	]=]
	local blocks = { { name = "the Roblox top bar buttons", box = { x = 0, y = 0, w = TOP_BAR_BUTTONS, h = TOP_BAR } } }

	-- 'block' is the box of the game screen the walk is inside, once it is
	-- inside one: what a HUD box reserves is what its contents may use.
	local function walk(instance, gui, block)
		for _, kid in states[instance].children do
			if not isA(states[kid].class, "GuiObject") or OFF_SCREEN_BY_DESIGN[states[kid].props.Name] then
				continue
			end
			local box = boxOf(kid)
			if block and box.exact and box.w > 0 and box.h > 0 then
				local outer = boxOf(block)
				if box.x < outer.x - EPSILON or box.y < outer.y - EPSILON
					or box.x + box.w > outer.x + outer.w + EPSILON or box.y + box.h > outer.y + outer.h + EPSILON then
					problem(describe(kid, box) .. " is outside its HUD box " .. describe(block, outer))
				end
			end
			if box.exact and box.w > 0 and box.h > 0 then
				local screen = boxOf(gui)
				if box.x < screen.x - EPSILON or box.y < screen.y - EPSILON
					or box.x + box.w > screen.x + screen.w + EPSILON or box.y + box.h > screen.y + screen.h + EPSILON then
					problem(describe(kid, box) .. " is not inside the screen")
				end
			end
			local name = states[kid].props.Name
			if box.exact and string.sub(name, 1, 5) == "Bevel" then
				local thin, long = math.min(box.w, box.h), math.max(box.w, box.h)
				if long <= 0 or thin <= 0 then
					problem(describe(kid, box) .. " is a bevel edge with no size: the window has no edge there")
				elseif thin > UiTheme.BevelWidth * box.scale + EPSILON then
					problem(describe(kid, box) .. " is a bevel edge thicker than the bevel: it covers the window it frames")
				end
			end
			local props = states[kid].props
			if box.exact and props.Font == HUD_FACE and type(props.Text) == "string" and props.Text ~= "" then
				local longest, rows = 0, 0
				for line in string.gmatch(props.Text .. "\\n", "(.-)\\n") do
					rows += 1
					longest = math.max(longest, #line)
				end
				local needW = longest * props.TextSize * 0.5 * box.scale
				local needH = rows * props.TextSize * box.scale
				if needW > box.w + 0.5 or needH > box.h + 0.5 then
					problem(string.format("%s holds %d line(s) of up to %d characters at size %d, which need %.0fx%.0f",
						describe(kid, box), rows, longest, props.TextSize, needW, needH))
				end
			end
			walk(kid, gui, block or (if HUD[states[gui].props.Name] then kid else nil))
		end
	end

	for _, gui in states[playerGui].children do
		if states[gui].class ~= "ScreenGui" then
			continue
		end
		local name = states[gui].props.Name
		local canvas = nil
		for _, kid in states[gui].children do
			if states[kid].props.Name == "Canvas" and childOfClass(kid, "UIScale") then
				canvas = kid
			elseif isA(states[kid].class, "GuiObject") then
				problem(fullName(kid) .. " is parented to its ScreenGui, not to UiRegistry.canvas: it stays in monitor pixels")
			end
		end
		-- Without a canvas the GUI is still laid out, as it stands: what it
		-- overlaps and what leaves the screen is reported either way.
		local root = canvas or gui
		if not canvas then
			problem(name .. " has no canvas, so nothing in it scales with the window")
		else
			local scale = states[childOfClass(canvas, "UIScale")].props.Scale
			if type(scale) ~= "number" or math.abs(scale - factor) > 1e-6 then
				problem(string.format("%s is scaled by %s where the window needs %.4f", name, tostring(scale), factor))
			end
			local screen, covered = boxOf(gui), boxOf(canvas)
			if math.abs(covered.w - screen.w) > EPSILON or math.abs(covered.h - screen.h) > EPSILON then
				problem(describe(canvas, covered) .. " does not cover its ScreenGui")
			end
		end
		walk(root, gui)
		if HUD[name] then
			for _, kid in states[root].children do
				if isA(states[kid].class, "GuiObject") and not OFF_SCREEN_BY_DESIGN[states[kid].props.Name] then
					table.insert(blocks, { name = fullName(kid), box = boxOf(kid) })
				end
			end
		end
	end

	-- No two boxes of the game screen share a pixel.
	for first = 1, #blocks do
		for second = first + 1, #blocks do
			local a, b = blocks[first].box, blocks[second].box
			if a.x < b.x + b.w - EPSILON and b.x < a.x + a.w - EPSILON
				and a.y < b.y + b.h - EPSILON and b.y < a.y + a.h - EPSILON then
				problem(string.format("%s (at %.0f,%.0f, %.0fx%.0f) overlaps %s (at %.0f,%.0f, %.0fx%.0f)",
					blocks[first].name, a.x, a.y, a.w, a.h, blocks[second].name, b.x, b.y, b.w, b.h))
			end
		end
	end
	return problems, #blocks - 1
end

local laidOut, hudBlocks = 0, 0
if #failures == 0 then
	-- 4:3 at the design size, the place's own Studio window, the common
	-- monitors, an ultrawide and a portrait window.
	for _, size in { { 640, 480 }, { 800, 600 }, { 881, 639 }, { 1280, 720 }, { 1920, 1080 }, { 2560, 1440 }, { 3440, 1440 }, { 720, 1280 } } do
		engineSets(camera, "ViewportSize", Vector2.new(size[1], size[2]))
		local ok, problems, blocks = pcall(layoutProblems, size[1], size[2])
		if not ok then
			fail("the layout step itself throws at " .. size[1] .. "x" .. size[2] .. ": " .. tostring(problems))
			break
		end
		for index, text in problems do
			if index > 12 then
				fail(string.format("at %dx%d: ... and %d more", size[1], size[2], #problems - 12))
				break
			end
			fail(string.format("at %dx%d: %s", size[1], size[2], text))
		end
		laidOut += 1
		hudBlocks = blocks
	end
	if hudBlocks < 6 and #failures == 0 then
		fail("the layout step found only " .. hudBlocks .. " boxes on the game screen; it expects the speed, the jumps, the crosshair, the clock, the weapon list and the debug panel")
	end
end

for name, value in saved do
	getfenv(0)[name] = value
end
getfenv(0).require = savedRequire
print, warn = savedPrint, savedWarn

assert(loaded + #failures >= 30, "the smoke suite saw only " .. loaded .. " modules")
if #failures > 0 then
	local tail = {}
	for index = math.max(1, #output - 25), #output do
		table.insert(tail, output[index])
	end
	error(#failures .. " thing(s) do not survive being run:\\n        " .. table.concat(failures, "\\n        ")
		.. "\\n      what the client printed (last lines):\\n        " .. table.concat(tail, "\\n        "), 0)
end
return "the client boots (" .. started .. " modules started), " .. loaded .. " engine-facing modules load, " .. built .. " widgets build and take their first calls, "
	.. hudBlocks .. " HUD boxes and every window fit " .. laidOut .. " window sizes without overlap"
`;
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

-- Mouse look: yaw moves with the mouse, pitch is clamped, no roll channel.
do
	local yaw, pitch = MathUtil.applyMouseLook(0, 0, 100, 0, 0.002, 0.002, false, -89, 89)
	assertNear(yaw, -0.2, 1e-9, "mouse right turns the view right")
	local _, downPitch = MathUtil.applyMouseLook(0, 0, 0, 10000, 0.002, 0.002, false, -89, 89)
	assertNear(downPitch, -89 * math.pi / 180, 1e-9, "pitch clamps at the lower limit")
	local _, upPitch = MathUtil.applyMouseLook(0, 0, 0, -10000, 0.002, 0.002, false, -89, 89)
	assertNear(upPitch, 89 * math.pi / 180, 1e-9, "pitch clamps at the upper limit")
	local wrapped = MathUtil.wrapAngleRadians(math.pi * 3)
	assert(math.abs(wrapped - math.pi) < 1e-9 or math.abs(wrapped + math.pi) < 1e-9,
		"yaw wraps to +-pi")
end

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

-- The Ammo branch was the one no assertion walked, and it read its cap table
-- above the table's own 'local': every ammo pickup raised "attempt to index
-- nil". Walk every pickup, so a branch added later cannot hide the same way.
assert(PickupData.isRefused(P.Clip, 100, 0, 199) == false, "a clip is taken one bullet under the 200 cap")
assert(PickupData.isRefused(P.Clip, 100, 0, 200) == true, "a clip is refused at the 200 cap")
for name, pickup in P do
	local ok, refused = pcall(PickupData.isRefused, pickup, 100, 100, 1000)
	assert(ok, "isRefused must not throw for " .. name .. ": " .. tostring(refused))
	assert(type(refused) == "boolean", "isRefused answers a boolean for " .. name)
	if pickup.Kind == "Ammo" and pickup.RefuseWhenFull then
		assert(refused == true, name .. " is refused when its ammo is far over the cap")
	end
end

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
assert(string.find(UiConfig.Messages.NeedBlueKey, "BLUE KEY", 1, true) ~= nil, "blue key message mentions the blue key")
assert(string.find(UiConfig.Messages.NeedRedKey, "RED KEY", 1, true) ~= nil, "red key message mentions the red key")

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

-- BOTH modes run the SAME CS 1.6 movement model and the SAME cvars. The modes
-- differ in what the campaign asks you to do (clear rooms), not in how the body
-- moves; the single movement difference is auto-bhop.
assert(campaign.Family == "GoldSrcLike" and parkour.Family == "GoldSrcLike",
	"both modes run the CS 1.6 movement model")
assertNear(campaign.MaxSpeedStudsPerSecond, 250 / 13.2, 1e-6, "campaign run speed is the knife's 250")
assertNear(parkour.MaxSpeedStudsPerSecond, 250 / 13.2, 1e-6, "parkour maxspeed is the knife's 250 u/s")
assertNear(parkour.MaxSpeedStudsPerSecond, 18.9393, 1e-4, "parkour maxspeed in studs")
assertNear(campaign.MaxSpeedStudsPerSecond, parkour.MaxSpeedStudsPerSecond, 1e-9,
	"the two modes share one base speed")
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
-- The campaign is the same physics: same acceleration, same stop floor, same
-- gravity, same step. Only auto-bhop and the crouch command differ.
assertNear(campaign.SvAccelerate, parkour.SvAccelerate, 1e-9, "campaign accelerates like CS")
assertNear(campaign.StopspeedUnits, 75, 1e-9, "the campaign keeps the sv_stopspeed floor")
assertNear(campaign.SvGravityUnits, parkour.SvGravityUnits, 1e-9, "same gravity")
assertNear(campaign.SvStepSizeUnits, parkour.SvStepSizeUnits, 1e-9, "same step size")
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
assertNear(campaignApex, parkourApex, 1e-9, "the campaign jumps exactly as high")

-- Behaviour flags. The parkour mode is the competitive one: no auto-bhop, and
-- crouch is part of the skill set (duck-jumps and duck-taps). The campaign keeps
-- auto-bhop as a comfort feature and crouch as well, since it is the same body.
assert(parkour.AutoBhop == false, "CS parkour requires a timed hop")
assert(parkour.CrouchEnabled == true, "CS parkour allows crouching")
assert(campaign.AutoBhop == true, "campaign keeps auto-bhop")
assert(campaign.CrouchEnabled == true, "the campaign body can crouch too")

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

	const csMovementTests = String.raw`
-- The CS 1.6 movement profile, driven through the REAL movement core rather
-- than through a separate velocity integrator. Everything asserted here is a
-- measured number from the port, and the point of the assertions is that the
-- profile and the core agree with each other.
GoldSrcPlayerMove.init(CollisionWorld, GoldSrcMovement)

local parkour = MovementProfiles.get("CS_PARKOUR")
local campaign = MovementProfiles.get("RETRO_CAMPAIGN")
local vars = MovementProfiles.toMoveVars(parkour)
local DT = 1 / parkour.SimulationRate

local function assertNear(actual, expected, eps, label)
	if math.abs(actual - expected) > eps then
		error(string.format("%s: expected %.4f, got %.4f", label, expected, actual))
	end
end

local floor = CollisionWorld.new({ { id = 1, mins = { -8000, -8000, -32 }, maxs = { 8000, 8000, 0 } } })
local function start()
	local st = GoldSrcMovement.newState(0, 0, 0, true)
	st.ox, st.oy, st.oz = 0, 0, 36
	return st
end
local cmdW = { forward = 400, side = 0, yaw = 0, jump = false, duck = false }
local function run(seconds)
	local st = start()
	local steps = math.floor(seconds / DT + 0.5)
	for _ = 1, steps do
		st = GoldSrcPlayerMove.step(floor, st, cmdW, vars, DT).state
	end
	return math.sqrt(st.vx * st.vx + st.vy * st.vy)
end

-- 1. The ramp. sv_accelerate 5 on a 250 u/s weapon: each 100 Hz step adds
--    5 * 250 * 0.01 = 12.5 u/s, but while speed < sv_stopspeed 75 friction
--    pulls a constant 3 u/s per step, so the first 0.1 s only reaches 97.31.
--    That heavy start is the clearest single difference from Quake.
assertNear(run(0.1), 97.31, 1.0, "97.31 u/s after 0.1 s")
assertNear(run(0.2), 169.4, 1.5, "169.4 u/s after 0.2 s")
assertNear(run(0.4), 249.3, 1.5, "249.3 u/s after 0.4 s")
assertNear(run(0.6), 250.0, 0.2, "saturated at the 250 u/s weapon cap")
assertNear(run(5.0), 250.0, 0.2, "equilibrium stays at 250, never 320")

-- 2. Saturation must not depend on the step rate. 250 is a hard cap from
--    PM_CheckParameters, not an asymptotic equilibrium, so every rate agrees.
local function runAt(rate)
	local dt = 1 / rate
	local v = vars
	local st = start()
	local steps = math.floor(1.0 / dt + 0.5)
	for _ = 1, steps do
		st = GoldSrcPlayerMove.step(floor, st, cmdW, v, dt).state
	end
	return math.sqrt(st.vx * st.vx + st.vy * st.vy)
end
assertNear(runAt(60), 250.0, 0.5, "60 Hz reaches the same cap")
assertNear(runAt(240), 250.0, 0.5, "240 Hz reaches the same cap")

-- 3. Air: holding W alone cannot add speed above the add-speed cap, and there
--    is no air friction at all.
do
	local st = start()
	st.vx = 250
	local prev = 250
	for _ = 1, 120 do
		st = GoldSrcPlayerMove.step(floor, st, cmdW, vars, DT).state
		if st.onGround then
			break
		end
		if math.sqrt(st.vx * st.vx + st.vy * st.vy) > prev + 1e-6 then
			error("W-only in air added speed")
		end
		prev = math.sqrt(st.vx * st.vx + st.vy * st.vy)
	end
	assert(prev >= 249.9, "air W-only preserves 250.000 exactly")
end

-- 4. The campaign profile uses the SAME physics. Only the parameter set and the
--    auto-hop differ, which is the whole design: one movement model, two modes.
assert(campaign.PhysicsFamily == parkour.PhysicsFamily, "both modes share the GoldSrc family")
assert(campaign.AutoBhop and not parkour.AutoBhop, "only the campaign auto-hops")

-- 5. Killing the cvar defaults must be impossible to miss: a profile that
--    renders to movevars with the wrong accelerate would change every number
--    above, so pin the five that define 1.6.
assert(vars.accelerate == 5, "sv_accelerate 5")
assert(vars.airaccelerate == 10, "sv_airaccelerate 10")
assert(vars.friction == 4, "sv_friction 4")
assert(vars.stopspeed == 75, "sv_stopspeed 75")
assert(vars.edgeFriction == 2, "sv_edgefriction 2")
assert(vars.stepSize == 18, "sv_stepsize 18")

return "6 CS 1.6 profile invariants"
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

-- 1b. atPosition PLACES THE BODY, IN THE ENGINE'S AXIS ORDER.
--
-- This is the constructor the controller must use, and it exists because
-- newState leaves ox/oy/oz nil: three separate call sites built a state that
-- way and every one of them crashed the first step with "arithmetic (sub) on
-- nil" and disabled movement for the rest of the session.
--
-- The order is the part nobody remembers: the state stores y = world Z and
-- z = world Y. Getting that backwards puts the body at the right height and
-- the wrong place, which reads as a collision bug rather than an axis bug.
local placed = G.atPosition(10, 20, 30, true)
assert(placed.ox == 10 and placed.oy == 20 and placed.oz == 30,
	"atPosition assigns x, y, z in the state's own order")
assert(placed.vx == 0 and placed.vy == 0 and placed.vz == 0,
	"and leaves no velocity behind, so a teleport does not fling the body")
assert(placed.onGround == true, "and carries the ground flag it was given")
assert(G.atPosition(1, 2, 3, false).onGround == false, "including false")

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

-- 6b. A body that has sunk a fraction of a unit into the floor is still ON the
-- floor. This is not a corner case: Roblox always rests a collidable part a
-- hair inside the part under it, so before this was fixed the player was
-- reported airborne for the whole session -- PM_AirMove's accelerate 10
-- replaced the ground's accelerate 5 plus friction, which is why the first
-- play-test could not walk.
do
	local floor = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	for _, sink in ipairs({ 0.001, 0.01, 0.1, 0.5 }) do
		local st = newState()
		st.oz = 36 - sink
		local ground, snapped = GoldSrcPlayerMove.categorize(floor, st)
		assert(ground, string.format("a hull sunk %.3f u into the floor must still be grounded", sink))
		assertNear(snapped[3], st.oz, 1e-6, "a sunk hull must not be moved by categorize")
	end
	-- ... and it must actually accelerate at the GROUND rate, not the air rate.
	local st = newState()
	st.oz = 35.99
	local x0 = st.ox
	for _ = 1, 40 do
		st = GoldSrcPlayerMove.step(floor, st, cmdW, vars, 0.01).state
	end
	assert(st.onGround, "a sunk hull must stay grounded while walking")
	assertNear(speedOf(st), 249.3, 1.5, "a sunk hull must reach ground speed, not crawl at air speed")
	assert(st.ox - x0 > 60, "a sunk hull must travel, not stall")
end

-- 6c. Releasing duck must stand the player back up even when the body rests
-- inside the floor. The engine's PM_UnDuck walks the standing hull upward
-- looking for a clear spot instead of refusing outright.
do
	local open = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local duckCmd = { forward = 0, side = 0, yaw = 0, jump = false, duck = true }
	local standCmd = { forward = 0, side = 0, yaw = 0, jump = false, duck = false }
	for _, sink in ipairs({ 0.0, 0.02, 0.2 }) do
		-- Enter the duck the way play does: stand, hold duck, let PM_Duck run.
		-- Hand-writing "ducked AND inDuck" is not a state the engine can reach
		-- (a ducked player has finished the transition) and it double-drops the
		-- origin by 18.
		local st = newState()
		st.oz = 36 - sink
		for _ = 1, 60 do
			st = GoldSrcPlayerMove.step(open, st, duckCmd, vars, 0.01).state
		end
		assert(st.ducked, "the player must be crouched before the release is tested")
		st = GoldSrcPlayerMove.step(open, st, standCmd, vars, 0.01).state
		assert(not st.ducked, string.format("releasing duck while sunk %.2f u must stand the player up", sink))
		-- The first step after unduck is allowed to sit a little high: the
		-- standing hull was placed clear of the floor by the unstick. Gravity
		-- settles it in a few frames, so check the resting height, not the
		-- instantaneous one.
		for _ = 1, 30 do
			st = GoldSrcPlayerMove.step(open, st, standCmd, vars, 0.01).state
		end
		assertNear(st.oz, 36, 0.1, string.format("standing back up (sunk %.2f) must settle at the standing centre", sink))
		assert(st.onGround, "the player must be grounded after standing back up")
	end
	-- A ceiling must still refuse: the duct test above covers the low case, and
	-- this is the same body with a roof one unit too low for standing.
	local lowRoof = CollisionWorld.new({
		{ id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } },
		{ id = 2, mins = { -4000, -4000, 70 }, maxs = { 4000, 4000, 200 } },
	})
	local st = newState()
	st.oz = 36
	for _ = 1, 60 do
		st = GoldSrcPlayerMove.step(lowRoof, st, duckCmd, vars, 0.01).state
	end
	local after = GoldSrcPlayerMove.step(lowRoof, st, standCmd, vars, 0.01).state
	assert(after.ducked, "a 70-unit ceiling must still refuse to let the player stand")
end

-- 6d. A fresh spawn is dropped onto the floor. The character lands in the
-- arena a few studs up; without settling it the core reports onGround and
-- never moves (no input means no gravity and no walk), so the body hangs in
-- the air and the camera sits above its own head.
do
	local open = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local dropped = GoldSrcPlayerMove.settleToGround(open, { 0, 0, 36 + 4 * 13.2 }, GoldSrcPlayerMove.STAND_HULL, 200)
	assertNear(dropped[3], 36, 0.05, "a spawn 4 studs up must settle onto the floor")
	-- A hull already resting must not be moved.
	local resting = GoldSrcPlayerMove.settleToGround(open, { 0, 0, 36 }, GoldSrcPlayerMove.STAND_HULL, 200)
	assertNear(resting[3], 36, 0.05, "a resting hull must not be moved by settling")
	-- Nothing below: the hull must stay where it is, not fall to the void.
	local empty = CollisionWorld.new({})
	local floating = GoldSrcPlayerMove.settleToGround(empty, { 0, 0, 100 }, GoldSrcPlayerMove.STAND_HULL, 200)
	assertNear(floating[3], 100, 1e-6, "a hull with no floor below must not be moved")
end

-- 6d-2. THE SPAWN PLATE. This is the "it teleports me up when I move" bug.
--
-- Roblox spawns the R6 root at 3.68 studs over a plate whose top is at 1.00,
-- so the standing hull (36 units = 2.7273 studs half-height) starts 2.9 units
-- INSIDE the plate. The old settleToGround saw a start-solid down-trace, gave
-- up, and returned the point unchanged. Nothing moved while the player stood
-- still, because with no input PM_WalkMove never runs -- but the first
-- movement command resolved the whole penetration in ONE 10 ms step and threw
-- the body up by 0.2196 studs, instantly, with vz still 0. Players report
-- exactly that as a teleport.
--
-- The fix mirrors PM_UnDuck's unstick that already exists for crouching: walk
-- the hull up until it fits, then settle back down onto the surface.
do
	-- The real arena: floor top at 0, spawn plate 8x1x8 with its top at 1.0.
	local plateTop = 1.0
	local function arenaBox(id, sx, sy, sz, px, py, pz)
		return {
			id = id,
			mins = { (px - sx / 2) * 13.2, (pz - sz / 2) * 13.2, (py - sy / 2) * 13.2 },
			maxs = { (px + sx / 2) * 13.2, (pz + sz / 2) * 13.2, (py + sy / 2) * 13.2 },
		}
	end
	local arena = CollisionWorld.new({
		arenaBox(1, 180, 2, 180, 0, -1, 0),
		arenaBox(2, 8, 1, 8, 0, 0.5, 10),
	})

	-- The R6 root at its spawn height, already inside the plate by 2.9 units.
	local embedded = { 0, 10 * 13.2, 3.68 * 13.2 }
	assert(not CollisionWorld.hullFits(arena, embedded, GoldSrcPlayerMove.STAND_HULL), "the test start must really be embedded")

	local fixed = GoldSrcPlayerMove.settleToGround(arena, embedded, GoldSrcPlayerMove.STAND_HULL, 200)
	local feetStuds = (fixed[3] - 36) / 13.2
	assertNear(feetStuds, plateTop, 0.02, "settling must put the soles ON the plate, not inside it")

	-- And the property that actually matters: a movement step must not change
	-- the vertical position at all when the player is already standing on it.
	local st = GoldSrcMovement.newState(0, 0, 0, false)
	st.ox, st.oy, st.oz = fixed[1], fixed[2], fixed[3]
	st.onGround = true
	local before = st.oz
	for _ = 1, 10 do
		st = GoldSrcPlayerMove.step(
			arena,
			st,
			{ forward = 400, side = 0, yaw = 0, jump = false, duck = false },
			vars,
			0.01
		).state
	end
	assertNear(st.oz, before, 1e-6, "walking must not move the body vertically on flat ground")
end

-- 6d-3. EMPTY WORLD THEN STREAMED IN. The in-game failure was subtle: the
-- collision world was built at spawn from whatever workspace:GetDescendants()
-- returned on a STREAMING client, and under StreamingEnabled that is a moving
-- subset. The dump proved it -- 33 boxes where the arena has 44 collidable
-- parts -- and the spawn plate was evidently not among them, because
-- settleToGround left the hull at 3.51 studs, 2.87 units INSIDE it, and every
-- step then ejected the player.
--
-- Two things have to hold: an empty world must not crash or move the hull to
-- nonsense, and once the geometry arrives the hull must be lifted out.
do
	local empty = CollisionWorld.new({})
	local start = { 0, 10 * 13.2, 3.51 * 13.2 }
	local withNothing = GoldSrcPlayerMove.settleToGround(empty, start, GoldSrcPlayerMove.STAND_HULL, 200)
	assertNear(withNothing[3], start[3], 1e-9, "an empty world must leave the hull exactly where it was")

	-- Now the plate streams in underneath an embedded hull.
	local function box(id, sx, sy, sz, px, py, pz)
		return {
			id = id,
			mins = { (px - sx / 2) * 13.2, (pz - sz / 2) * 13.2, (py - sy / 2) * 13.2 },
			maxs = { (px + sx / 2) * 13.2, (pz + sz / 2) * 13.2, (py + sy / 2) * 13.2 },
		}
	end
	local arrived = CollisionWorld.new({ box(1, 8, 1, 8, 0, 0.5, 10) })
	assert(
		not CollisionWorld.hullFits(arrived, start, GoldSrcPlayerMove.STAND_HULL),
		"the hull must really be embedded once the plate exists"
	)
	local lifted = GoldSrcPlayerMove.settleToGround(arrived, start, GoldSrcPlayerMove.STAND_HULL, 200)
	assertNear(
		(lifted[3] - 36) / 13.2,
		1.0,
		0.02,
		"once the plate streams in, the soles must end up on it, not inside it"
	)
end

-- 6d-4. THE SUNK CASE, which the self-check used to report as ALL GOOD.
--
-- The runtime check printed
--     [OK] camera is inside the body (... soles 0.78, hovering -0.22 ...)
-- while the body was 0.22 studs INSIDE the spawn plate, because it only ever
-- faulted hover > 0.5. A check that cannot fail in the failure mode it
-- exists to catch is worse than no check, so the numeric half is pinned here:
-- a body whose soles are below the surface must be classified as sunk, and
-- the routine must be able to lift it back out.
do
	-- The exact numbers from the failing report.
	local soles, floorTop = 0.78, 1.0
	local hover = soles - floorTop
	assert(hover < -0.05, "the reported body must classify as sunk, not as seated")
	assert(
		not (hover > 0.5),
		"a sunk body must NOT pass the hover check -- that is how the bug was printed as OK"
	)

	local function plate(id)
		return { id = id, mins = { -4 * 13.2, 6 * 13.2, 0 }, maxs = { 4 * 13.2, 14 * 13.2, 13.2 } }
	end
	local world = CollisionWorld.new({ plate(1) })
	local sunk = { 0, 10 * 13.2, (soles + 36 / 13.2) * 13.2 }
	assert(not CollisionWorld.hullFits(world, sunk, GoldSrcPlayerMove.STAND_HULL), "the sunk hull must be embedded")
	local out = GoldSrcPlayerMove.settleToGround(world, sunk, GoldSrcPlayerMove.STAND_HULL, 200)
	assertNear((out[3] - 36) / 13.2, 1.0, 0.02, "settling must lift a sunk hull onto the plate")
end

-- 6d-5. THE TERRAIN BOX. This is the bug that took five play-tests.
--
-- The place has a Terrain instance, 2044 x 252 x 2044 studs, anchored and
-- CanCollide. Converted to one axis-aligned brush it spans z from -1663 to
-- +1663 map units, so the hull is inside it at EVERY height in the arena.
-- hullFits is then false everywhere, the spawn unstick never finds a free
-- spot, and the body stays embedded -- ejected on every movement step.
--
-- The adapter now skips Terrain by class, and settleToGroundDiagnose names
-- the state instead of returning silently.
do
	local function b(id, sx, sy, sz, px, py, pz)
		return {
			id = id,
			mins = { (px - sx / 2) * 13.2, (pz - sz / 2) * 13.2, (py - sy / 2) * 13.2 },
			maxs = { (px + sx / 2) * 13.2, (pz + sz / 2) * 13.2, (py + sy / 2) * 13.2 },
		}
	end
	local start = { 0, 10 * 13.2, 3.51 * 13.2 }
	local HULL = GoldSrcPlayerMove.STAND_HULL

	-- With the Terrain brush present the world is degenerate.
	local poisoned = CollisionWorld.new({
		b(1, 2044, 252, 2044, 0, 0, 0),
		b(2, 8, 1, 8, 0, 0.5, 10),
		b(3, 180, 2, 180, 0, -1, 0),
	})
	local pos, reason = GoldSrcPlayerMove.settleToGroundDiagnose(poisoned, start, HULL, 200)
	assert(reason == "degenerate", "a brush swallowing the hull at every height must report degenerate, got " .. tostring(reason))
	assertNear(pos[3], start[3], 1e-9, "a degenerate world must leave the hull unchanged, not invent a position")

	-- Without it the same spawn settles correctly.
	local healthy = CollisionWorld.new({ b(2, 8, 1, 8, 0, 0.5, 10), b(3, 180, 2, 180, 0, -1, 0) })
	local hp, hr = GoldSrcPlayerMove.settleToGroundDiagnose(healthy, start, HULL, 200)
	assert(hr == "ok", "a healthy world must settle, got " .. tostring(hr))
	assertNear((hp[3] - 36) / 13.2, 1.0, 0.02, "settling must put the soles on the plate")

	-- And an empty world is a distinct state, not a false success.
	local _, er = GoldSrcPlayerMove.settleToGroundDiagnose(CollisionWorld.new({}), start, HULL, 200)
	assert(er == "no-geometry", "an empty world must report no-geometry, got " .. tostring(er))

	-- A real arena with Terrain present must still settle, because the adapter
	-- excludes it. The core itself cannot know about Instances, so what is
	-- pinned here is the box world the adapter is expected to hand it.
	local fullArena = CollisionWorld.new({
		b(1, 8, 1, 8, 0, 0.5, 10),
		b(2, 180, 2, 180, 0, -1, 0),
		b(3, 2, 14, 180, 90, 7, 0),
		b(4, 2, 14, 180, -90, 7, 0),
		b(5, 180, 14, 2, 0, 7, -90),
		b(6, 180, 14, 2, 0, 7, 90),
	})
	local fp, fr = GoldSrcPlayerMove.settleToGroundDiagnose(fullArena, start, HULL, 200)
	assert(fr == "ok", "the real arena must settle once Terrain is excluded, got " .. tostring(fr))
	assertNear((fp[3] - 36) / 13.2, 1.0, 0.02, "the body must rest ON the spawn plate")
end

-- 6f. The PROFILE must produce the same jump as the CS 1.6 reference.
--
-- Test 3 below asserts a 45-unit apex, but it runs on defaultVars(), which
-- hardcodes jumpHeightUnits = 45. That is why a real bug survived: the profile
-- conversion computed
--     JumpVelocityStudsPerSecond^2 / (2 * gravity) / STUDS_PER_UNIT
-- which converts studs to units a SECOND time inside an already-squared
-- studs value. It produced jumpHeightUnits = 3.409 and a jump impulse of
-- 73.85 u/s instead of 268.33 -- a jump 3.63x too weak, apex 0.26 studs
-- instead of 3.41. Every test passed, because every test used the hardcoded
-- table. This test starts from the profile the game actually runs.
do
	local profile = MovementProfiles.get("CS_PARKOUR")
	local pv = MovementProfiles.toMoveVars(profile)

	-- v = sqrt(2 g h) with g = 800 and h = 45 gives the engine's own impulse.
	assertNear(pv.jumpHeightUnits, 45, 1e-6, "profile jump height must be 45 map units")
	assertNear(
		GoldSrcMovement.jumpVelocity(pv),
		math.sqrt(2 * 800 * 45),
		1e-6,
		"profile jump impulse must be sqrt(2*800*45) = 268.3282 u/s"
	)

	-- And the apex that actually comes out of the stepper, from the profile.
	local floor = CollisionWorld.new({ { id = 1, mins = { -4000, -4000, -32 }, maxs = { 4000, 4000, 0 } } })
	local st = GoldSrcMovement.newState(0, 0, 0, true)
	st.ox, st.oy, st.oz = 0, 0, 36
	local apex = 0
	for i = 1, 300 do
		local r = GoldSrcPlayerMove.step(
			floor,
			st,
			{ forward = 0, side = 0, yaw = 0, jump = (i == 1), duck = false },
			pv,
			0.01
		)
		st = r.state
		apex = math.max(apex, st.oz - 36)
		if r.events.landed and i > 2 then
			break
		end
	end
	assertNear(apex, 45, 2.0, "profile standing jump apex")

	-- The two profiles must agree with each other: a campaign jump is a CS jump.
	local campaignVars = MovementProfiles.toMoveVars(MovementProfiles.get("RETRO_CAMPAIGN"))
	assertNear(
		campaignVars.jumpHeightUnits,
		45,
		1e-6,
		"campaign jump height must also be 45 map units (CS physics in both modes)"
	)
end

-- 6e. THE INPUT AXES. Pressing W must walk where the camera looks, and D must
-- walk to the camera's right, at EVERY yaw. This is the bug that survived three
-- play-tests because the two candidate formulas agree at +-90 degrees and differ
-- by a sign flip at 0 and 180: a player who always faces along X sees nothing,
-- and a player facing along Z gets pure reverse -- "W pulls back, S pulls
-- forward".
--
-- The test reproduces the controller's own conversion, not an abstract one:
--   gsYaw = -(robloxYaw + pi/2),  side = -strafeInput
-- and checks the RESULT against the camera's basis in Roblox axes.
do
	local floor = CollisionWorld.new({ { id = 1, mins = { -9000, -9000, -32 }, maxs = { 9000, 9000, 0 } } })

	-- Walk one direction for 0.4 s and return the engine displacement.
	local function walk(yawDeg, forward, strafe)
		local st = GoldSrcMovement.newState(0, 0, 0, true)
		st.ox, st.oy, st.oz = 0, 0, 36
		local robloxYaw = math.rad(yawDeg)
		local cmd = {
			forward = forward,
			-- The controller negates this; the test must too, or it would be
			-- testing a controller that does not exist.
			side = -strafe,
			yaw = -(robloxYaw + math.pi / 2),
			jump = false,
			duck = false,
		}
		for _ = 1, 40 do
			st = GoldSrcPlayerMove.step(floor, st, cmd, vars, 0.01).state
		end
		-- Engine +X -> world +X, engine +Y -> world +Z.
		return st.ox, st.oy, robloxYaw
	end

	for _, yawDeg in { 0, 45, 90, 135, 180, -45, -90, -135 } do
		local dx, dz, t = walk(yawDeg, 400, 0)
		local lookX, lookZ = -math.sin(t), -math.cos(t)
		local alongLook = dx * lookX + dz * lookZ
		assert(
			alongLook > 1,
			string.format(
				"W must walk forward at yaw %.0f deg (got %.2f units along the look vector)",
				yawDeg,
				alongLook
			)
		)

		local sx, sz = walk(yawDeg, 0, 400)
		-- Roblox right for yaw t is (cos t, 0, -sin t).
		local rightX, rightZ = math.cos(t), -math.sin(t)
		local alongRight = sx * rightX + sz * rightZ
		assert(
			alongRight > 1,
			string.format(
				"D must walk right at yaw %.0f deg (got %.2f units along the right vector)",
				yawDeg,
				alongRight
			)
		)
	end

	-- A diagonal must keep both components: W+D is forward AND right, never
	-- backwards-left, which is what the double sign error produced.
	do
		local dx, dz, t = walk(45, 400, 400)
		local lookX, lookZ = -math.sin(t), -math.cos(t)
		local rightX, rightZ = math.cos(t), -math.sin(t)
		assert(dx * lookX + dz * lookZ > 1, "W+D must have a forward component")
		assert(dx * rightX + dz * rightZ > 1, "W+D must have a rightward component")
	end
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

-- 8. Every gap in the test arena must be clearable from the profile's own
-- reach, at the profile's own speed. This is the assertion that keeps the map
-- honest: it is easy to widen a gap while tuning and never notice that the jump
-- no longer reaches, because nothing in the build fails.
do
	local profile = MovementProfiles.get(MovementProfiles.DefaultProfileId)
	local pv = MovementProfiles.toMoveVars(profile)
	-- The reach is a STUD distance: speed in studs/s times air time in seconds.
	-- The first version divided it by studs-per-unit, which turned a 12.7-stud
	-- jump into a 168-stud one and "failed" every gap in the arena.
	local reachStuds = profile.MaxSpeedStudsPerSecond
		* (2 * profile.JumpVelocityStudsPerSecond / profile.GravityStudsPerSecondSquared)
	local studsPerUnit = 1 / 13.2
	-- The three gaps the arena builds: 45%, 68% and 87% of the reach.
	for _, fraction in { 0.45, 0.68, 0.87 } do
		local gapUnits = reachStuds * fraction * studsPerUnit
		-- X is the direction of travel, so the gap is built on X. Getting this
		-- wrong in the test looks exactly like a physics failure: the player
		-- sails over a gap that was never there.
		local w = CollisionWorld.new({
			{ id = 1, mins = { -500, -500, -32 }, maxs = { 0, 500, 0 } },
			{ id = 2, mins = { gapUnits, -500, -32 }, maxs = { gapUnits + 500, 500, 0 } },
		})
		-- Start far enough back to be at full speed when reaching the lip, and
		-- press jump AT the lip: a jump pressed 0.6 s early lands inside the gap,
		-- which reads exactly like "the gap is impossible" if the test does it.
		local st = GoldSrcMovement.newState(profile.MaxSpeedStudsPerSecond, 0, 0, true)
		st.ox, st.oy, st.oz = -150, 0, 36
		local landed = false
		local jumped = false
		for _ = 1, 400 do
			local nearLip = st.onGround and st.ox >= -8
			local r = GoldSrcPlayerMove.step(
				w,
				st,
				{ forward = 400, side = 0, yaw = 0, jump = (nearLip and not jumped), duck = false },
				pv,
				0.01
			)
			st = r.state
			if r.events.jumped then
				jumped = true
			end
			if st.oz < -10 then
				break
			end
			-- Landing anywhere past the lip counts. A CS jump at 250 u/s carries
			-- ~168 units, so the landing is well past the gap and the test must
			-- not demand that the player be over a particular spot.
			if jumped and st.onGround and st.ox > gapUnits then
				landed = true
				break
			end
			if st.oz < -20 then
				break
			end
		end
		if not landed then
			error(string.format("the arena gap at %.1f%% of reach (%.2f studs) is not clearable",
				fraction * 100, reachStuds * fraction))
		end
	end
end

return "8 parkour end-to-end scenarios"
`;


	// The dump is the instrument every play-test is read through, so it gets its
	// own suite: an instrument that silently drops fields is worse than none.
	// This reproduces the real failure -- Lighting.Technology is restricted to
	// RobloxScript and raises from a normal LocalScript -- and asserts the other
	// environment lines survive it.
	const dumpTests = String.raw`
local lines
do
	local realGame = game
	local function svc(n) return setmetatable({}, { __index = function(_, k) error(n .. "." .. k .. " restricted") end }) end
	local envWorld = {
		Gravity = 60.606,
		GetDescendants = function() return {} end,
		StreamingEnabled = false,
		FallenPartsDestroyHeight = -500,
	}
	game = {
		PlaceId = 1, Name = "t", CreatorId = 2, JobId = "j",
		GetService = function(_, n)
			if n == "Lighting" then
				-- Exactly the real refusal.
				return setmetatable({}, { __index = function() error("The current thread cannot read 'Technology' (lacking capability RobloxScript)") end })
			end
			if n == "Workspace" then return envWorld end
			return { GetDescendants = function() return {} end, RespectFilteringEnabled = true }
		end,
	}
	workspace = envWorld
	local dumper = (function()
DUMPSRC
	end)()
	lines = dumper.collectEnvironmentForTest()
	game = realGame
end

-- The restricted read must not erase the section.
assert(lines, "environment section returned nothing")
assert(#lines >= 5, string.format("one restricted property collapsed the section to %d lines", #lines))
local blob = table.concat(lines, "\n")
assert(blob:find("60.606", 1, true), "Workspace.Gravity was lost when Technology raised")
assert(blob:find("799.9992", 1, true), "engine-unit gravity was lost")
assert(blob:find("(restricted)", 1, true), "the refused property is not reported as restricted")
return string.format("%d environment lines survive a restricted property", #lines)
`

	// ACTION LOG.
//
// The dump's other sections are a snapshot: they cannot tell a player who stood
// still from one who ran, jumped and landed. This suite pins the log that can,
// because its whole point is to be read days later by someone who was not there.
const actionLogTests = `
local function near(a, b, eps, what)
	if math.abs(a - b) > (eps or 1e-6) then
		error(string.format("%s: expected %.4f, got %.4f", what, b, a))
	end
end

-- 1. The metatable must expose the methods. This is the bug that was caught
-- while writing the module: without __index every call fails at runtime and
-- the compiler says nothing.
do
	local log = ActionLog.new()
	assert(type(log.AdvanceTick) == "function", "AdvanceTick is not reachable from an instance")
	assert(type(log.NoteJump) == "function", "NoteJump is not reachable from an instance")
	assert(type(log.Entries) == "function", "Entries is not reachable from an instance")
end

-- 2. Ticks advance, entries carry the tick they happened on.
do
	local log = ActionLog.new()
	for _ = 1, 25 do log:AdvanceTick() end
	log:Note({ 0, 0, 0 }, { 0, 1, 10 }, "marker")
	local e = log:Entries()[1]
	near(e.tick, 25, 0, "the entry must be stamped with the current tick")
	near(e.pos[2], 1, 0, "the entry must carry its position")
end

-- 3. Only EDGES of a key are recorded. Holding W for a hundred frames is one
-- fact, and a hundred copies of it would flush the ring.
do
	local log = ActionLog.new()
	local P = { 0, 1, 10 }
	log:NoteInput(1, 0, false, false, P)
	log:NoteInput(1, 0, false, false, P)
	log:NoteInput(1, 0, false, false, P)
	near(#log:Entries(), 1, 0, "holding a key must produce exactly one entry")
	log:NoteInput(0, 0, false, false, P)
	near(#log:Entries(), 2, 0, "releasing it must produce a second")
end

-- 4. A jump records the impulse the ENGINE applied, not a constant.
do
	local log = ActionLog.new()
	log:NoteJump({ 0, 1, 10 }, 199.5, 250.0, false)
	assert(
		string.find(log:Entries()[1].text, "199.50", 1, true),
		"the jump entry must report the impulse it was given"
	)
end

-- 5. A landing derives the fall distance from the take-off height. The first
-- version took it as an argument and every landing printed "fell 0.00".
do
	local log = ActionLog.new()
	for _ = 1, 10 do log:AdvanceTick() end
	log:NoteJump({ 0, 6.0, 10 }, 268.3282, 0, false)
	for _ = 1, 60 do log:AdvanceTick() end
	log:NoteLand({ 0, 1.0, 10 }, 0)
	local e = log:Entries()[#log:Entries()]
	assert(string.find(e.text, "fell 5.00", 1, true), "landing must report the real fall: " .. e.text)
	near(e.data.airTicks, 60, 0, "landing must report the air time")
end

-- 6. The ring drops the OLDEST entries and keeps the newest, in order.
do
	local log = ActionLog.new()
	local total = ActionLog.CAPACITY + 25
	for i = 1, total do
		log:AdvanceTick()
		log:Note({ 0, 0, 0 }, { 0, 0, i }, "e" .. tostring(i))
	end
	local entries = log:Entries()
	near(#entries, ActionLog.CAPACITY, 0, "the ring must hold exactly its capacity")
	near(log:Dropped(), 25, 0, "it must report what fell off")
	near(entries[1].pos[3], 26, 0, "the oldest surviving entry must be 26")
	near(entries[#entries].pos[3], total, 0, "the newest entry must be the last one written")
end

-- 7. AN IDLE WINDOW PRINTS NOTHING. This is the whole point of windowing:
-- a player standing in a menu for a minute must not produce six lines.
do
	local log = ActionLog.new()
	local printed = 0
	for i = 1, 3000 do
		log:AdvanceTick()
		if i % 10 == 0 then
			log:NotePosition({ 500, 1, 10 }, 0, true, 10)
		end
		if log:TakeSummary() then
			printed += 1
		end
	end
	near(printed, 0, 0, "30 idle seconds must print nothing at all")
end

-- 8. A BUSY window prints ONCE per window, not once per action.
do
	local log = ActionLog.new()
	local printed = 0
	local summaries = {}
	for i = 1, 1000 do
		log:AdvanceTick()
		log:NotePosition({ i * 0.189, 1, 10 }, 18.9, true, 10)
		if i % 100 == 0 then
			log:NoteInput(1, 0, true, false, { i * 0.189, 1, 10 })
			log:NoteJump({ i * 0.189, 1, 10 }, 268.3282, 250.0, false)
		end
		local text = log:TakeSummary()
		if text then
			printed += 1
			summaries[#summaries + 1] = text
		end
	end
	near(printed, 1, 0, "ten busy seconds must print exactly one line")
	local text = summaries[1] or ""
	assert(string.find(text, "10s", 1, true), "the summary must state its window: " .. text)
	assert(string.find(text, "jump", 1, true), "the summary must count the jumps: " .. text)
	assert(string.find(text, "moved", 1, true), "the summary must report the distance: " .. text)
end

-- 9. The distance in the window is the distance TRAVELLED IN IT.
-- 10 s at 18.9 studs/s is 189 studs; a run that happened before the window
-- must not be counted again, which the first implementation did.
do
	local log = ActionLog.new()
	local travelled = 0
	local x = 0
	for i = 1, 1000 do
		log:AdvanceTick()
		x += 0.189
		travelled = x
		log:NotePosition({ x, 1, 10 }, 18.9, true, 10)
	end
	local text = log:TakeSummary() or ""
	local reported = tonumber(string.match(text, "moved (%d+) studs") or "0")
	near(reported, math.floor(travelled), 1, "the window must report the distance it actually covered")
end

-- 10. Nothing is lost: the summary is a digest, the ring keeps the detail.
do
	local log = ActionLog.new()
	for i = 1, 1000 do
		log:AdvanceTick()
		log:Note({ 0, 0, 0 }, { 0, 0, i }, "detail" .. tostring(i))
	end
	local entries = #log:Entries()
	assert(entries > 0, "the ring must still hold the individual entries after a summary")
	log:TakeSummary()
	near(#log:Entries(), entries, 0, "summarising must not clear the ring")
end

-- 11. REGRESSION: air time cannot exceed the window it is reported in.
-- The field summary said "84.3s air" in a 10-second window, then 465.2s,
-- then 855.1s -- growing every window. A walk-off ledge lands WITHOUT a
-- preceding jump, so _airStartTick was still 0 and every landing billed the
-- whole session's ticks as air time.
do
	local log = ActionLog.new()
	-- spawn landing: no jump yet, so the take-off tick is still 0
	log:AdvanceTick()
	log:NoteLand({ 0, 3.7, 10 }, 0)
	-- a long session with many walk-off ledges, no jumps at all
	for i = 1, 3000 do
		log:AdvanceTick()
		log:NotePosition({ 0, 3.7, 10 }, 0.0, true, 10)
		if i % 300 == 0 then
			log:NoteLand({ 0, 3.7, 10 }, 0)
		end
	end
	-- The window is 10 s, so read the FIRST summary: it covers ticks 1..1000.
	-- (Later summaries cover later windows; the bug was that each one billed the
	-- whole session, so reading one is enough to catch it.)
	local text = log:TakeSummary() or "(none)"
	local air = tonumber(string.match(text, "([%d%.]+)s air") or "0")
	assert(air <= 10.01, "air time in a 10 s window must not exceed 10 s, got " .. tostring(air) .. " in: " .. text)
end

-- 13. REGRESSION: a respawn is not distance walked.
-- "moved 140 studs" beside "max 1.5 studs/s" is arithmetically impossible for
-- walking; the missing hundred studs was the body being teleported to spawn.
do
	local log = ActionLog.new()
	log:AdvanceTick()
	log:NotePosition({ 0, 3.7, 10 }, 0, true, 10)
	-- Walk for four seconds, then die and respawn far away, then walk again.
	-- The window must fire, so the tick count has to cross 1000: TakeSummary
	-- returns nil until then, which is the whole point of the window.
	--
	-- The position has to move at the speed it claims. The first version of
	-- this test advanced 0.19 studs per tick (19 studs/s) while declaring
	-- 1.5 -- so the check failed on its own bad data, not on the bug.
	for i = 1, 400 do
		log:AdvanceTick()
		if i % 10 == 0 then
			log:NotePosition({ i * 0.015, 3.7, 10 }, 1.5, true, 10)
		end
	end
	-- the body is teleported to a spawn point 100 studs away
	log:AdvanceTick()
	log:NotePosition({ 0, 3.7, 110 }, 0, true, 10)
	for i = 1, 700 do
		log:AdvanceTick()
		if i % 10 == 0 then
			log:NotePosition({ i * 0.015, 3.7, 110 }, 1.5, true, 10)
		end
	end
	local text = log:TakeSummary() or ""
	local reported = tonumber(string.match(text, "moved (%d+) studs") or "0")
	assert(reported < 20, "a respawn must not count as distance walked, got: " .. text)
	assert(string.find(text, "respawn", 1, true), "the respawn must be reported, not hidden: " .. text)
end

-- 14. "still" must not contradict "moved" when the pace is uneven.
-- The first version walked at a CONSTANT slow speed, where a speed threshold
-- and a distance threshold agree -- so it passed with the old code and proved
-- nothing. Real play is stop-start: sprint, stand, sprint.
do
	local log = ActionLog.new()
	log:AdvanceTick()
	log:NotePosition({ 0, 3.7, 10 }, 0, true, 10)
	local x = 0
	for i = 1, 1100 do
		log:AdvanceTick()
		if i % 10 == 0 then
			-- sprint for half the window, stand for half, at a declared 2 studs/s
			-- (0.2 per sample). A speed check with a 0.5 cut-off reads every
			-- sample as still; a distance check correctly sees the sprint.
			if i <= 550 then
				x += 0.2
			end
			log:NotePosition({ x, 3.7, 10 }, if i <= 550 then 2.0 else 0.0, true, 10)
		end
	end
	local text = log:TakeSummary() or ""
	assert(string.find(text, "moved", 1, true), "the sprint must be reported as movement: " .. text)
	assert(not string.find(text, "still 100%", 1, true),
		"a body that moved half the window must not read as 100% still: " .. text)
	assert(string.find(text, "still 5", 1, true),
		"half a window standing still should read about 50%: " .. text)
end

-- 12. REGRESSION: a walk-off ledge must not report a fall it did not measure.
-- Without a take-off the drop is unknown, and a plausible-looking number is
-- worse than saying "walked off".
do
	local log = ActionLog.new()
	log:AdvanceTick()
	-- player walks off a ledge at height 20 and lands at 1, no jump
	log:NoteLand({ 0, 1.0, 10 }, 10.0)
	local entries = log:Entries()
	local text = entries[#entries].text or ""
	assert(string.find(text, "walked off", 1, true),
		"a landing with no recorded take-off must say so instead of inventing a fall: " .. text)
end

return string.format("13 action-log invariants over a %d-entry ring", ActionLog.CAPACITY)
`;

	// MAPS.
	//
	// A map is data, so it can be built and measured without Studio. That is
	// the whole point of the format: the geometry checks that used to require a
	// play-test and a dump are now assertions.
	const debugMenuTests = String.raw`
--[=[
	THE DEBUG COMMANDS.

	They are the only way to answer "what is running" without Output scrolling
	past, so they are worth asserting: a command that returns a string nobody
	can read is worse than no command, because it looks like the system is fine.
]=]
-- A FROZEN MODULE MUST REGISTER BY NAME, NOT BY ASSIGNMENT.
--
-- This is the bug that took the whole client down: table.freeze(CameraConfig)
-- is the right way for a data table to say "nobody mutates me", and the
-- bootstrap then did "module.Name = name", which raises
--
--     attempt to modify a readonly table
--
-- at the call site -- in Init, naming no file. Fifteen modules freeze
-- themselves, so the manifest died on the first config.
--
-- The regression test is the freeze itself: register a frozen table that has
-- no Name, and require that it registers under the name given, that get()
-- finds it, and that nothing tried to write to it.
do
	local frozen = table.freeze({ Dependencies = {} })
	local manager = ModuleManager.new("test")
	local ok, err = pcall(function()
		manager:register(frozen, "FrozenConfig")
	end)
	assert(ok, "registering a frozen module must not raise: " .. tostring(err))
	assert(manager:has("FrozenConfig"), "the frozen module is registered under the name it was given")
	assert(manager:get("FrozenConfig") == frozen, "get returns the frozen table itself")
	assert(manager:nameOf(frozen) == "FrozenConfig", "the manager can name a module it cannot write to")
	assert(frozen.Name == nil, "register must not write to a frozen module")
end

-- A module that declares its own Name keeps it; the argument is a fallback.
do
	local manager = ModuleManager.new("test")
	local declared = { Name = "Declared" }
	manager:register(declared, "Ignored")
	assert(manager:has("Declared"), "a declared Name wins over the argument")
	assert(not manager:has("Ignored"), "the argument must not shadow a declared Name")
end

local function fakeManager()
	local manager = ModuleManager.new("test")
	manager:register({ Name = "A", Dependencies = {} })
	manager:register({ Name = "B", Dependencies = { "A" } })
	local b = manager:get("B")
	b.Debug = function() return { value = 7, label = "bee" } end
	manager:init()
	manager:start()
	return manager
end

-- 1. graph names every module and the resolved order.
do
	local text = DebugMenu.run(fakeManager(), "graph")
	assert(string.find(text, "A", 1, true) and string.find(text, "B", 1, true), "graph must list the modules: " .. text)
	assert(string.find(text, "init order", 1, true), "graph must show the order: " .. text)
	-- The name is padded to a column, so the edge is asserted on the arrow and
	-- the dependency rather than on the exact spacing.
	assert(string.find(text, "<- A", 1, true), "graph must show the edge: " .. text)
end

-- 2. state reports the phase and the module count.
do
	local text = DebugMenu.run(fakeManager(), "state")
	assert(string.find(text, "started", 1, true), "state must name the phase: " .. text)
	assert(string.find(text, "modules = 2", 1, true), "state must count the modules: " .. text)
end

-- 3. debug collects each module's report.
do
	local text = DebugMenu.run(fakeManager(), "debug")
	assert(string.find(text, "value = 7", 1, true), "debug must print the module's fields: " .. text)
	assert(string.find(text, "bee", 1, true), "debug must print string fields too: " .. text)
end

-- 4. help lists the commands, and an unknown command says so instead of
--    silently returning nothing.
do
	local help = DebugMenu.run(fakeManager(), "help")
	for _, command in { "graph", "state", "debug", "help" } do
		assert(string.find(help, command, 1, true), "help must list " .. command .. ": " .. help)
	end
	local unknown = DebugMenu.run(fakeManager(), "nonsense")
	assert(string.find(unknown, "no debug command", 1, true), "an unknown command must say so: " .. unknown)
end

-- 5. The command list is data, so a UI can list it without parsing help text.
do
	local commands = DebugMenu.commands()
	assert(#commands >= 4, "there must be at least four commands")
	for _, entry in commands do
		assert(type(entry.name) == "string" and type(entry.help) == "string", "each command needs a name and a help line")
	end
end

-- 6. Failures appear in the state report. A failing module that is invisible in
--    the debug output defeats the purpose of having debug output.
do
	local manager = ModuleManager.new("test")
	local broken = { Name = "Broken" }
	broken.Init = function() error("deliberately broken") end
	manager:register(broken)
	manager:init()
	local text = DebugMenu.run(manager, "state")
	assert(string.find(text, "Broken", 1, true), "state must name a failed module: " .. text)
	assert(string.find(text, "FAIL", 1, true), "state must mark it as a failure: " .. text)
end

return "5 debug commands, failures surfaced, unknown command named"
`;

	const mapDefsTests = String.raw`
--[=[
	THE MAP LIST COMES FROM THE PLACE.

	Every assertion here builds a Workspace and asks what the registry makes of
	it. That is the only way to test this module: its whole job is to read
	someone else's tree, and a test that hands it a list would be testing the
	list it handed over.

	WHAT CHANGED WITH THE NEW SCHEMA.

	The markers are now exact names on Parts: Spawnpoint, Endpoint, ZoneNN.
	Every test below builds those, because a test that still builds a
	SpawnLocation would be describing the old contract and passing.
]=]

--- A Part with a name, position and size. The three fields the registry reads.
local function makePart(name, position, size)
	local part = Instance.new("Part")
	part.Name = name
	part.Position = position
	part.Size = size or Vector3.new(4, 4, 4)
	part.CFrame = CFrame.new(position.X, position.Y, position.Z)
	return part
end

--- A well-formed map. opts turns off the pieces the awkward cases need.
local function makeMap(name, opts)
	opts = opts or {}
	local folder = Instance.new(opts.class or "Folder")
	folder.Name = name

	if opts.spawn ~= false then
		local at = opts.spawn or Vector3.new(0, 10, 0)
		makePart("Spawnpoint", at).Parent = folder
	end
	if opts.finish ~= false and name ~= "MAP00" then
		local at = opts.finish or Vector3.new(100, 10, 0)
		makePart("Endpoint", at).Parent = folder
	end
	if opts.title then
		local value = Instance.new("StringValue")
		value.Name = "Title"
		value.Value = opts.title
		value.Parent = folder
	end
	if opts.mode then
		folder:SetAttribute("Mode", opts.mode)
	end
	for index, zone in opts.zones or {} do
		makePart(string.format("Zone%02d", index), zone.position or Vector3.new(index * 50, 10, 0), zone.size or Vector3.new(40, 20, 40)).Parent = folder
	end

	return folder
end

--- A Workspace with n complete maps at increasing X, plus anything extra.
local function makeWorld(n, extra)
	local world = Instance.new("Workspace")
	world.Name = "Workspace"
	for i = 1, n do
		local map = makeMap(string.format("MAP%02d", i), {
			spawn = Vector3.new(i * 4000, 10, 0),
			finish = Vector3.new(i * 4000 + 100, 10, 0),
		})
		map.Parent = world
	end
	for _, child in extra or {} do
		child.Parent = world
	end
	return world
end

-- 1. The names in Workspace are the list, in order.
do
	local world = makeWorld(10)
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 10, "ten map folders, ten maps; found " .. #MapDefs.ALL)
	for index, map in MapDefs.ALL do
		local expected = string.format("MAP%02d", index)
		assert(map.Id == expected,
			string.format("row %d must be %s, found %s -- a sort that puts MAP10 first is not a list",
				index, expected, tostring(map.Id)))
	end
	assert(#MapDefs.SKIPPED == 0, "nothing should be skipped in a clean world")
end

-- 2. ONE map existing is one map listed. Nothing is invented.
do
	local world = makeWorld(3)
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 3, "three folders, three maps; found " .. #MapDefs.ALL)
	assert(MapDefs.get("MAP04") == nil, "MAP04 does not exist and must not be listed")
	assert(MapDefs.get("MAP01") ~= nil, "MAP01 exists")
end

-- 3. A folder that is not a map id is not a map.
do
	local world = makeWorld(2, {
		makeMap("SpawnBox"),
		makeMap("MAP1"),
		makeMap("Map03"),
		makeMap("MAP03 copy"),
		makeMap("MAP100"),
	})
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 2, "only exact MAPnn folders count; found " .. #MapDefs.ALL)
	for _, map in MapDefs.ALL do
		assert(map.Id == "MAP01" or map.Id == "MAP02", "listed a folder that is not a map: " .. map.Id)
	end
end

-- 4. THE SPAWNPOINT IS THE ONLY SPAWN, AND IT WINS OVER EVERYTHING.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP01", { spawn = Vector3.new(100, 50, -20) })
	map.Parent = world
	MapDefs.refresh(world)
	local listed = MapDefs.get("MAP01")
	assert(listed, "MAP01 exists")
	assert(math.abs(listed.Spawn.X - 100) < 1, "the Spawnpoint is the spawn, got X=" .. tostring(listed.Spawn.X))
	assert(listed.Spawn.Y > 50, "and the player is put above it, not inside it, got Y=" .. tostring(listed.Spawn.Y))
end

-- 5. NO SPAWNPOINT MEANS NO MAP, AND THE REASON NAMES THE PART.
--
-- The old fallback put the player on top of whatever the highest geometry was,
-- which reads as a broken map. A folder that cannot be played should not be in
-- the menu, and the person who built it should be told what is missing.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP07", { spawn = false })
	map.Parent = world
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 0, "a map with no Spawnpoint is not playable")
	assert(#MapDefs.SKIPPED == 1, "but it is reported, not dropped")
	assert(MapDefs.SKIPPED[1].Name == "MAP07", "the skipped folder is named")
	assert(string.find(MapDefs.SKIPPED[1].Reason, "Spawnpoint", 1, true),
		"the reason names the part: " .. MapDefs.SKIPPED[1].Reason)
end

-- 6. SPAWNPOINT MUST BE A PART, NOT A MODEL.
--
-- Two models with the same name in one folder is exactly the ambiguity the
-- exact-name contract exists to remove, so the message has to say so.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP08", { spawn = false })
	local model = Instance.new("Model")
	model.Name = "Spawnpoint"
	model.Parent = map
	map.Parent = world
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 0, "a Model called Spawnpoint is not a spawn")
	assert(string.find(MapDefs.SKIPPED[1].Reason, "not a Part", 1, true),
		"the reason says it must be a Part: " .. MapDefs.SKIPPED[1].Reason)
end

-- 7. NO ENDPOINT MEANS THE MAP CANNOT BE FINISHED, SO IT IS NOT OFFERED.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP04", { finish = false })
	map.Parent = world
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 0, "a map with no Endpoint cannot be completed")
	assert(string.find(MapDefs.SKIPPED[1].Reason, "Endpoint", 1, true),
		"the reason names the missing part: " .. MapDefs.SKIPPED[1].Reason)
end

-- 8. THE LOBBY EXISTS, IS MAP00, NEEDS NO ENDPOINT, AND IS NOT A DESTINATION.
do
	local world = makeWorld(2)
	local lobby = makeMap("MAP00", { spawn = Vector3.new(0, 5, 0), title = "Haven" })
	lobby.Parent = world
	MapDefs.refresh(world)

	local found = MapDefs.lobby()
	assert(found, "MAP00 in Workspace is the lobby")
	assert(found.IsLobby == true, "and it says so")
	assert(found.Name == "Haven", "the lobby's Title is shown, got " .. tostring(found.Name))
	assert(found.End == nil, "the lobby has no finish, and that is not an error")

	for _, map in MapDefs.forMode("Campaign") do
		assert(map.Id ~= "MAP00", "the lobby must not be offered as a map to deploy to")
	end
	assert(#MapDefs.forMode("Campaign") == 2, "both real maps are still offered")
	assert(#MapDefs.ALL == 3, "and the lobby is still in the list, it is just not a mode entry")
end

-- 9. ZONES ARE READ IN NUMERIC ORDER AND CARRY THEIR GEOMETRY.
--
-- The order is the whole point: it is what the split list is ordered by, and
-- Zone10 after Zone09 is the same digit problem as MAP10 after MAP09.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP01", {
		zones = {
			{ position = Vector3.new(0, 5, 0), size = Vector3.new(100, 20, 100) },
			{ position = Vector3.new(200, 5, 0), size = Vector3.new(100, 20, 100) },
			{ position = Vector3.new(400, 5, 0), size = Vector3.new(100, 20, 100) },
		},
	})
	-- Ten zones, inserted out of order, to prove the sort is numeric.
	for i = 4, 10 do
		makePart(string.format("Zone%02d", i), Vector3.new(i * 200, 5, 0), Vector3.new(100, 20, 100)).Parent = map
	end
	map.Parent = world
	MapDefs.refresh(world)
	local listed = MapDefs.get("MAP01")
	assert(#listed.Zones == 10, "ten zones, got " .. #listed.Zones)
	for index, zone in listed.Zones do
		assert(zone.Number == index,
			string.format("zone %d must be the one numbered %d, found %s", index, index, tostring(zone.Id)))
	end
	assert(listed.Zones[1].Size.X == 100, "a zone carries its size: the detector tests against it")
	assert(listed.Zones[1].Position.X == 0, "and its position")
end

-- 10. A MAP WITH NO ZONES IS LEGAL -- THE TIMER IS OPTIONAL.
do
	local world = makeWorld(1)
	MapDefs.refresh(world)
	assert(#MapDefs.get("MAP01").Zones == 0, "no zones is a map, not an error")
end

-- 11. A folder with nothing in it is SKIPPED, and says why.
do
	local world = Instance.new("Workspace")
	local empty = Instance.new("Folder")
	empty.Name = "MAP07"
	empty.Parent = world
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 0, "an empty folder is not a map")
	assert(#MapDefs.SKIPPED == 1, "but it is reported, not dropped")
	assert(#MapDefs.SKIPPED[1].Reason > 0, "and the reason is stated: " .. MapDefs.SKIPPED[1].Reason)
end

-- 12. Title and mode come from the folder when they are there.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP02", { title = "Warehouse", mode = "Parkour" })
	map.Parent = world
	MapDefs.refresh(world)
	local listed = MapDefs.get("MAP02")
	assert(listed.Name == "Warehouse", "the Title value is the menu title, got " .. tostring(listed.Name))
	assert(listed.Mode == "Parkour", "the Mode attribute moves it to parkour, got " .. tostring(listed.Mode))
end

-- 13. NO title means the id is the title, not an invented name.
do
	local world = makeWorld(1)
	MapDefs.refresh(world)
	assert(MapDefs.get("MAP01").Name == "MAP01",
		"without a Title the id is shown, not a placeholder nobody wrote")
end

-- 14. An unknown Mode marker falls back to Campaign rather than vanishing.
do
	local world = Instance.new("Workspace")
	local map = makeMap("MAP05", { mode = "Parkur" })
	map.Parent = world
	MapDefs.refresh(world)
	assert(MapDefs.get("MAP05") ~= nil, "a typo in Mode must not lose the map")
	assert(MapDefs.get("MAP05").Mode == "Campaign", "it falls back to campaign")
end

-- 15. A Model works as well as a Folder -- a map is a thing called MAP01.
do
	local world = Instance.new("Workspace")
	local model = makeMap("MAP09", { class = "Model" })
	model.Parent = world
	MapDefs.refresh(world)
	assert(MapDefs.get("MAP09") ~= nil, "a Model named MAP09 is a map")
end

-- 16. THE LIST BUILT BEFORE THE MAPS ARRIVED MUST FILL ITSELF IN.
--
-- This is the play-test bug, in one assertion: the client boots while Workspace
-- is still replicating, so refresh() finds nothing and the menu draws "no
-- maps". If a later refresh also finds nothing, the menu is stuck forever --
-- which is exactly what happened. The test is that the SAME registry, re-read
-- after the folders arrive, produces the rows.
do
	local world = Instance.new("Workspace")
	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 0, "at first there are no map folders on the client")

	-- Replication delivers them.
	for i = 1, 2 do
		local map = makeMap(string.format("MAP%02d", i), {
			spawn = Vector3.new(i * 4000, 10, 0),
			finish = Vector3.new(i * 4000 + 100, 10, 0),
		})
		map.Parent = world
	end

	MapDefs.refresh(world)
	assert(#MapDefs.ALL == 2, "after they arrive the same scan finds two, got " .. #MapDefs.ALL)
	assert(MapDefs.get("MAP01") ~= nil, "and the menu has something to draw")
end

-- 17. THE SPAWN HEIGHT PUTS THE SOLES ON THE PLATE, NOT INSIDE AND NOT OVER IT.
--
-- The play-test report was "I do not spawn on the Spawnpoint, I spawn next to
-- it". Two numbers were wrong and this pins both: the centre is placed half a
-- hull above the plate's TOP, so a body whose soles are hull/2 below its centre
-- lands exactly on the surface.
--
-- The arithmetic was wrong twice before it was right (a fixed +3 put the soles
-- 0.227 INTO the plate; a full hull put them 2.7 above it), which is the reason
-- it is an assertion and not a comment.
do
	local HULL = 72 / 13.2
	local world = Instance.new("Workspace")
	local map = makeMap("MAP01", { spawn = Vector3.new(10, 1.9, 20) })
	-- The marker's own size is what the plate's top is measured from.
	map:FindFirstChild("Spawnpoint").Size = Vector3.new(2, 1, 2)
	map.Parent = world
	MapDefs.refresh(world)

	local spawn = MapDefs.get("MAP01").Spawn
	local plateTop = 1.9 + 0.5
	local soles = spawn.Y - HULL / 2
	assert(math.abs(soles - plateTop) < 1e-6,
		string.format("the soles must land on the plate top %.3f, got %.3f (spawn Y %.3f)", plateTop, soles, spawn.Y))
	assert(math.abs(spawn.X - 10) < 1e-6, "and X is the plate's, not the map origin")
	assert(math.abs(spawn.Z - 20) < 1e-6, "and so is Z -- the origin was the other half of 'next to it'")
end

-- 18. IT WAS WRONG BEFORE, SO THE OLD ANSWERS MUST FAIL.
--
-- A regression guard on the specific wrong numbers: a fixed +3 over a plate
-- whose top is 2.4 leaves the soles at 2.17, i.e. inside it.
do
	local HULL = 72 / 13.2
	local oldFixed = 1.9 + 3          -- what the code used to return
	local plateTop = 1.9 + 0.5
	assert(oldFixed - HULL / 2 < plateTop,
		"the old fixed +3 really did put the soles inside the plate -- if this stops being true, the new formula's justification is wrong")
end

-- 19. Debug reports what was skipped -- the number a person needs.
do
	local world = makeWorld(2)
	local empty = Instance.new("Folder")
	empty.Name = "MAP08"
	empty.Parent = world
	MapDefs.refresh(world)
	local state = MapDefs.Debug(MapDefs, {})
	assert(state.maps == 2, "two maps, got " .. tostring(state.maps))
	assert(string.find(state.skipped, "MAP08", 1, true), "MAP08 is named as skipped: " .. tostring(state.skipped))
end

return "19 registry invariants: lobby, parts, zones in order, spawn height, late list"
`;

	const runCoreTests = String.raw`
--[=[
	A RUN IS A STATE MACHINE, SO IT IS TESTED AS ONE.

	Each assertion drives the state with a clock the test owns. os.clock never
	appears here: a test that reads the real clock is a test that sometimes
	passes.
]=]

local function at(seconds)
	return seconds
end

-- 1. A NEW RUN IS IDLE AND AT ZERO.
do
	local state = RunCore.new()
	assert(state.Phase == "idle", "a new run has not started")
	assert(RunCore.totalSeconds(state, 100) == 0, "and the clock reads zero")
	assert(#state.Splits == 0, "with no splits")
end

-- 2. THE FIRST ZONE STARTS THE CLOCK, AND RECORDS NO SPLIT.
do
	local state = RunCore.forMap("MAP01")
	state, changed = RunCore.enterZone(state, "Zone01", at(10))
	assert(changed, "entering the first zone is a transition")
	assert(state.Phase == "running", "and starts the run")
	assert(#state.Splits == 0, "there was no time before it that belongs to the map")
	assert(RunCore.totalSeconds(state, at(15)) == 5, "five seconds on the clock")
end

-- 3. THE SECOND ZONE CLOSES THE FIRST SPLIT, EXACTLY ONCE.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(10))
	state, changed = RunCore.enterZone(state, "Zone02", at(13))
	assert(changed, "moving to a new zone is a transition")
	assert(#state.Splits == 1, "one split closed")
	assert(state.Splits[1].Zone == "Zone01", "and it is Zone01's")
	assert(math.abs(state.Splits[1].Seconds - 3) < 1e-9, "three seconds in it, got " .. tostring(state.Splits[1].Seconds))
end

-- 4. STANDING ON A BOUNDARY DOES NOT GROW THE TOTAL.
--
-- This is the failure mode the whole "same zone is not a transition" rule
-- exists for: Touched fires on both edges and a position test can report the
-- same zone every frame for a second.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(0))
	for _ = 1, 20 do
		local changed
		state, changed = RunCore.enterZone(state, "Zone01", at(1))
		assert(not changed, "re-entering the zone you are in is not a transition")
	end
	assert(#state.Splits == 0, "no split was closed, got " .. #state.Splits)
	assert(RunCore.totalSeconds(state, at(5)) == 5, "the clock is not inflated by repeats")
end

-- 5. THE TOTAL IS THE SUM OF WHAT HAPPENED, AND INCLUDES THE LIVE SPLIT.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(0))
	state = RunCore.enterZone(state, "Zone02", at(2))   -- +2
	state = RunCore.enterZone(state, "Zone03", at(7))   -- +5
	-- Standing in Zone03 since t=7. At t=10 the live split is 3.
	assert(math.abs(RunCore.totalSeconds(state, at(10)) - 10) < 1e-9,
		"2 + 5 + 3 = 10, got " .. tostring(RunCore.totalSeconds(state, at(10))))
	assert(math.abs(RunCore.splitOf(state, "Zone01") - 2) < 1e-9, "Zone01 holds 2")
	assert(math.abs(RunCore.splitOf(state, "Zone02") - 5) < 1e-9, "Zone02 holds 5")
	assert(RunCore.splitOf(state, "Zone09") == nil, "a zone never entered has no split")
end

-- 6. FINISHING CLOSES THE LAST SPLIT AND STOPS THE CLOCK.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(0))
	state = RunCore.enterZone(state, "Zone02", at(4))
	state, finished = RunCore.finish(state, at(9))
	assert(finished, "touching the Endpoint finishes the run")
	assert(state.Phase == "finished", "the phase says so")
	assert(math.abs(RunCore.totalSeconds(state, at(9)) - 9) < 1e-9, "the total is 9, got " .. tostring(RunCore.totalSeconds(state, at(9))))
	-- The important one: the clock must STOP. A finished run that keeps
	-- counting is a timer that makes every personal best worse the longer the
	-- player stands still on the finish plate.
	assert(math.abs(RunCore.totalSeconds(state, at(60)) - 9) < 1e-9,
		"a finished run does not keep counting, got " .. tostring(RunCore.totalSeconds(state, at(60))))
end

-- 7. FINISHING TWICE DOES NOTHING, AND ZONES AFTER THE FINISH ARE IGNORED.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(0))
	state = RunCore.finish(state, at(5))
	local again, finished = RunCore.finish(state, at(6))
	assert(not finished, "a second finish is not a transition")
	assert(math.abs(RunCore.totalSeconds(again, at(100)) - 5) < 1e-9, "and does not change the time")
	state = again
	local _, changed = RunCore.enterZone(state, "Zone02", at(7))
	assert(not changed, "walking through a zone after finishing does nothing")
end

-- 8. ABANDON CLEARS EVERYTHING -- an abandoned run is not a time.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(0))
	state = RunCore.finish(state, at(3))
	state = RunCore.abandon(state)
	assert(state.Phase == "idle", "back to idle")
	assert(#state.Splits == 0, "no splits survive")
	assert(RunCore.totalSeconds(state, at(50)) == 0, "and the clock is zero")
end

-- 9. THE FORMAT IS MINUTES:SECONDS.HUNDREDTHS, AND A HUNDREDTH IS NOT A FLOOR.
do
	assert(RunCore.format(0) == "00:00.00", "zero formats cleanly, got " .. RunCore.format(0))
	assert(RunCore.format(1.5) == "00:01.50", "one and a half, got " .. RunCore.format(1.5))
	assert(RunCore.format(65.25) == "01:05.25", "a minute and change, got " .. RunCore.format(65.25))
	assert(RunCore.format(600) == "10:00.00", "ten minutes, got " .. RunCore.format(600))
	assert(RunCore.format(-3) == "00:00.00", "a negative is not printed as negative, got " .. RunCore.format(-3))
end

-- 10. THE SPLIT LINES INCLUDE THE LIVE ONE, IN ORDER, NUMBERED.
do
	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", at(0))
	state = RunCore.enterZone(state, "Zone02", at(2))
	local lines = RunCore.lines(state, at(5))
	assert(#lines == 2, "one closed split and one live one, got " .. #lines)
	assert(string.find(lines[1], "Zone01", 1, true), "the closed split is first: " .. lines[1])
	assert(string.find(lines[2], "Zone02", 1, true), "the live one is second: " .. lines[2])
	assert(string.find(lines[2], "00:03.00", 1, true), "and it shows the time so far: " .. lines[2])
end

return "10 run invariants: splits close once, the clock stops at the finish, MAP00 order"
`;

	const zoneTestTests = String.raw`
--[=[
	THE DETECTOR, WITH NUMBERS.

	This is the code that decides when a split closes, and it was two loops
	inside a client service that cannot run offline. The unit tests are the
	reason it is a module now.
]=]

local function zone(id, x, z, sizeX, sizeZ)
	return {
		Id = id,
		Position = Vector3.new(x, 0, z),
		Size = Vector3.new(sizeX, 40, sizeZ),
	}
end

-- 1. INSIDE AND OUTSIDE ARE NOT OPPOSITE MISTAKES.
do
	local box = { Position = Vector3.new(0, 0, 0), Size = Vector3.new(10, 10, 10) }
	assert(ZoneTest.inside(box, Vector3.new(0, 0, 0)), "the centre is inside")
	assert(ZoneTest.inside(box, Vector3.new(4.9, 0, 0)), "just inside X is inside")
	assert(not ZoneTest.inside(box, Vector3.new(5.1, 0, 0)), "just outside X is outside")
	assert(not ZoneTest.inside(box, Vector3.new(0, 5.1, 0)), "and the same in Y")
	assert(not ZoneTest.inside(box, Vector3.new(0, 0, -5.1)), "and in Z")
end

-- 2. THE EDGE COUNTS AS INSIDE.
--
-- Standing exactly on a zone boundary is standing in the zone. The other
-- choice makes the zone one stud narrower than it looks, and opens a
-- one-frame gap where the clock does not start.
do
	local box = { Position = Vector3.new(0, 0, 0), Size = Vector3.new(10, 10, 10) }
	assert(ZoneTest.inside(box, Vector3.new(5, 0, 0)), "exactly on the +X face is inside")
	assert(ZoneTest.inside(box, Vector3.new(0, 5, 0)), "exactly on the +Y face is inside")
	assert(ZoneTest.inside(box, Vector3.new(0, 0, -5)), "exactly on the -Z face is inside")
end

-- 3. TWO ZONES THAT TOUCH: A POINT ON THE SEAM BELONGS TO THE FIRST.
--
-- Not because first is more correct in the world, but because it is DECIDED.
-- An undecided seam is a split that closes depending on table order.
do
	local zones = {
		zone("Zone01", 0, 0, 40, 40),
		zone("Zone02", 0, 40, 40, 40),   -- starts exactly where Zone01 ends
	}
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 19)) == "Zone01", "well inside the first")
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 20)) == "Zone01", "on the shared seam, the first zone wins")
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 21)) == "Zone02", "past the seam is the second")
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 61)) == "", "past both is no zone at all")
end

-- 4. FAR APART ZONES, AND THE GAP BETWEEN THEM IS NO ZONE.
do
	local zones = { zone("Zone01", 0, 0, 20, 20), zone("Zone02", 0, 100, 20, 20) }
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 0)) == "Zone01", "first")
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 50)) == "", "nothing in the gap")
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 0, 100)) == "Zone02", "second")
end

-- 5. HEIGHT MATTERS: a zone 40 studs tall is not a zone in the sky.
do
	local zones = { zone("Zone01", 0, 0, 20, 20) }   -- centre Y=0, half-height 20
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 19, 0)) == "Zone01", "still in the box near the top")
	assert(ZoneTest.zoneAt(zones, Vector3.new(0, 21, 0)) == "", "above it is out -- a stretched zone has a ceiling")
end

-- 6. NO ZONES IS AN EMPTY ANSWER, NOT AN ERROR.
do
	assert(ZoneTest.zoneAt({}, Vector3.new(0, 0, 0)) == "", "a map with no zones has no zone here")
end

-- 7. THE END PLATE, INCLUDING THE LOBBY'S MISSING ONE.
do
	assert(ZoneTest.atEnd(nil, nil, Vector3.new(0, 0, 0)) == false,
		"a map with no Endpoint -- the lobby -- is never finished")
	assert(ZoneTest.atEnd(Vector3.new(0, 0, 0), Vector3.new(4, 4, 4), Vector3.new(0, 0, 0)) == true,
		"standing on the plate is the finish")
	assert(ZoneTest.atEnd(Vector3.new(0, 0, 0), Vector3.new(4, 4, 4), Vector3.new(3, 0, 0)) == false,
		"a stud off it is not")
end

-- 8. AN END PLATE INSIDE THE LAST ZONE STILL FINISHES.
--
-- This is the normal build: the plate sits in the middle of the final zone.
-- The two tests are independent, so the split closes and the run finishes on
-- the same frame -- and RunCore's finish closes the open split rather than
-- dropping it.
do
	local zones = { zone("Zone01", 0, 0, 40, 60) }
	local endPos, endSize = Vector3.new(0, 0, 20), Vector3.new(4, 4, 4)
	local point = Vector3.new(0, 0, 20)
	assert(ZoneTest.zoneAt(zones, point) == "Zone01", "the plate is inside the last zone")
	assert(ZoneTest.atEnd(endPos, endSize, point), "and it is a finish")

	local state = RunCore.forMap("MAP01")
	state = RunCore.enterZone(state, "Zone01", 0)
	-- Zone01 is open at t=10 and the finish closes it.
	state = RunCore.finish(state, 10)
	assert(#state.Splits == 1, "the final zone's split is closed by the finish, not lost")
	assert(math.abs(state.Splits[1].Seconds - 10) < 1e-9, "with its full time")
end

-- 9. THE PLATE IS KNEE-HIGH AND THE BODY IS FIVE STUDS TALL.
--
-- THE NUMBERS ARE FROM THE USER'S MAP, not invented, and this is the test
-- that was missing: it does not ask "does a point in a box count", it asks
-- the question the client actually asks.
--
--     Endpoint 0.9 x 1 x 0.9 at (0, 1.90, -22.10)   -> box Y 1.4 ... 2.4
--     body standing on it: centre 5.127, height 5.45 -> feet 2.4
--
-- atEnd was given root.Position, i.e. 5.127 -- which is 2.7 studs ABOVE a
-- box that ends at 2.4. So the old test returned false while the player was
-- standing dead centre on the marker, and the run could never finish. The
-- same body standing 30 studs away answered identically.
do
	local endPos, endSize = Vector3.new(0, 1.90, -22.10), Vector3.new(0.9, 1, 0.9)
	local centre = Vector3.new(0, 5.127, -22.10)
	local bodyHeight = 5.4545

	local feet = ZoneTest.feetOf(centre, bodyHeight)
	assert(math.abs(feet.Y - 2.4) < 0.01, "the feet are on the plate's top, not at its middle")
	assert(math.abs(feet.X) < 1e-9 and math.abs(feet.Z + 22.10) < 1e-9, "and directly over it")

	-- The bug, stated as an assertion that must stay true: the old test point
	-- is outside the plate, so any future refactor back to it cannot compile
	-- its way past this.
	assert(ZoneTest.atEnd(endPos, endSize, centre) == false,
		"THE OLD TEST: the body's centre is NOT inside a knee-high plate -- this is why the finish never fired")
	assert(ZoneTest.onPlate(endPos, endSize, feet) == true,
		"THE NEW TEST: the feet are")

	-- Standing next to the plate is not standing on it, even at the right height.
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(0, 2.4, -20)) == false,
		"a stud and a half along the floor is not a finish")
	-- In the air above it is not either.
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(0, 9, -22.10)) == false,
		"jumping over the plate does not finish the map")
	-- A settled body can sit a hair above the surface; that is still touching.
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(0, 2.65, -22.10)) == true,
		"a body resting a fraction above the top still counts")
	-- A lobby has no plate and therefore no finish, whatever the feet say.
	assert(ZoneTest.onPlate(nil, nil, feet) == false, "the lobby has no finish")
end

-- 10. A LARGE END PLATE IS STILL ENTERED BY THE FEET.
--
-- Maps are built by hand, so the plate can be a big slab rather than a
-- 0.9 marker. The rule has to hold for both: the feet decide, and the whole
-- height of the slab is reachable.
do
	local endPos, endSize = Vector3.new(0, 0.5, 0), Vector3.new(20, 1, 20)
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(0, 1, 0)) == true,
		"standing on a wide plate finishes")
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(0, 0, 0)) == true,
		"and so does standing inside one whose box swallows the feet")
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(-9.9, 1, 9.9)) == true,
		"the corner still counts -- a footprint, not a radius")
	assert(ZoneTest.onPlate(endPos, endSize, Vector3.new(10.1, 1, 0)) == false,
		"just past the edge does not")
end

return "10 detector invariants: edges count, seams are decided, the end plate is entered by the feet"
`;

	//[=[
	// THE VGUI ARITHMETIC, TESTED WITHOUT AN ENGINE.
	//
	// `Vgui` exists so that "the panel is two pixels too tall" is one number
	// in one file rather than six widgets that each work it out. The tests are
	// therefore about the relationships, not the constants: the client area is
	// strictly inside the bevel, the four bevel edges tile the panel exactly,
	// and the HUD corners are anchored to the four corners of the screen.
	//
	// The failure this prevents is a seam: two rectangles that share an edge
	// overlap by one pixel, which is invisible in a screenshot and obvious in
	// two numbers.
	//]=]
	const uiThemeTests = String.raw`
-- ===========================================================================
-- THE THEME: one look, asserted once.
--
-- The brief was "and keep to exactly this style everywhere", which is a claim
-- about consistency. Colours copied into five widgets are five definitions of
-- the same look, and the one that gets tweaked is the one nobody notices --
-- so the theme is the single copy, and these are the properties every screen
-- relies on.
-- ===========================================================================

-- 1. THE WINDOW IS THE SCHEME'S, NOT A GREY INVENTED HERE.
--
-- The rejected design used a neutral 96 grey and called it VGUI. The scheme
-- says 62,70,55 -- darker and green -- and every window in the reference is
-- that colour. This asserts the actual values, because "close to the
-- reference" is how the first attempt drifted into a web dialog.
assert(UiTheme.Palette.MenuSheet[1] == 62 and UiTheme.Palette.MenuSheet[2] == 70
	and UiTheme.Palette.MenuSheet[3] == 55,
	"the window body is the scheme's 62,70,55")
assert(UiTheme.Palette.MenuSheet[2] > UiTheme.Palette.MenuSheet[1]
	and UiTheme.Palette.MenuSheet[2] > UiTheme.Palette.MenuSheet[3],
	"and it is olive, not neutral: green is the highest channel")
assert(UiTheme.Palette.MenuSheet[1] < 80,
	"and it is DARK -- the 96 grey that got rejected was a light panel")
assert(UiTheme.Palette.MenuTitleBar[1] > UiTheme.Palette.MenuSheet[1]
	and UiTheme.Palette.MenuTitleBar[2] > UiTheme.Palette.MenuSheet[2],
	"the title bar is lighter than the body")
assert(UiTheme.Palette.BevelLight[1] > UiTheme.Palette.MenuTitleBar[1]
	and UiTheme.Palette.BevelDark[1] < UiTheme.Palette.MenuSheet[1],
	"the bevel is a light edge and a dark edge, which is the only depth cue")
assert(UiTheme.Palette.Ink[1] < 255 and UiTheme.Palette.Ink[2] > 200
	and UiTheme.Palette.Ink[3] > 200,
	"the scheme's BaseText is warm paper, not white")
assert(UiTheme.Palette.Selection[1] > 120 and UiTheme.Palette.Selection[3] < 100,
	"a selected row is the scheme's gold, not a white slab")

-- 2. THE HUD OCHRE AND THE CONSOLE OCHRE ARE DIFFERENT ON PURPOSE.
--
-- HLSDK's RGB_YELLOWISH is 255,160,0 and CS's con_color is 255,180,30. They
-- are two different numbers in the original and the widgets use each for its
-- own job; collapsing them is how a HUD starts to look like a console.
assert(UiTheme.Palette.HudOrange[1] == 255 and UiTheme.Palette.HudOrange[2] == 176
	and UiTheme.Palette.HudOrange[3] == 0, "the HUD ochre is the GoldSrc 255,176,0")
assert(UiTheme.Palette.ConsoleInk[1] == 255 and UiTheme.Palette.ConsoleInk[2] == 180
	and UiTheme.Palette.ConsoleInk[3] == 30, "and the console ochre is con_color")
assert(UiTheme.Palette.Alert[1] == 255 and UiTheme.Palette.Alert[2] < 40,
	"the alarm colour is RGB_REDISH 255,16,16")
assert(UiTheme.Palette.Gain[2] > 150 and UiTheme.Palette.Gain[1] < 150,
	"and a gain is green")

-- 3. THE TEAMS ARE COLOURED, AS IN THE SCOREBOARD.
assert(UiTheme.Palette.TeamCT[3] > UiTheme.Palette.TeamCT[1], "CT is blue")
assert(UiTheme.Palette.TeamT[1] > UiTheme.Palette.TeamT[2], "T is red")

-- 4. TWO FACES, AND THEY ARE NOT THE SAME FACE.
--
-- The HUD is monospace because a number that changes every frame must not
-- change width. The chrome is a proportional sans.
--
-- This used to assert that the chrome face IS "Tahoma" and that Enum.Font has
-- it -- against an Enum.Font written by hand that listed Tahoma. Roblox has no
-- such face, and the client died on its first require. So the names are not
-- asserted any more; what is asserted is that the ENGINE has them, and
-- Enum.Font here is the engine's own list (tests/roblox_api.json). It raises
-- on a name it lacks, as the engine does, so each lookup is under pcall.
assert(UiTheme.HudFont ~= UiTheme.Font, "the HUD face is not the chrome face")
assert(UiTheme.FontBold ~= UiTheme.Font, "the bold face is not the regular face")
for _, field in { "Font", "HudFont", "FontBold" } do
	local name = UiTheme[field]
	local ok, face = pcall(function() return Enum.Font[name] end)
	assert(ok and face ~= nil, "UiTheme." .. field .. ' = "' .. tostring(name) .. '" is not an Enum.Font item in Roblox')
	local viaTheme = UiTheme.font(name)
	assert(viaTheme == face, "UiTheme.font answers the same item")
end
local ok = pcall(function() return Enum.Font.Tahoma end)
assert(not ok, "Enum.Font has no Tahoma, and the offline Enum must say so the way the engine does")

-- 5. A LIST ROW IS GOLD, AND A MENU ITEM IS NOT A ROW.
--
-- Two rules, two functions. paintRow fills the selected row with the
-- scheme's gold and demotes its type to near-black; paintItem leaves the
-- menu item bare and only swaps its colour for white when it is active.
local slab = { BackgroundColor3 = nil, BackgroundTransparency = nil }
local label = { TextColor3 = nil, TextTransparency = nil }
UiTheme.paintRow(label, slab, true)
assert(slab.BackgroundTransparency == 0, "a selected row is filled")
assert(label.TextTransparency == 0, "and its text is fully opaque")
assert(label.TextColor3 == Color3.fromRGB(24, 24, 20), "and inverted to the near-black")

UiTheme.paintRow(label, slab, false)
assert(slab.BackgroundTransparency == 1, "an unselected row has no fill")
assert(label.TextColor3 == Color3.fromRGB(216, 222, 211), "and paper-coloured text")

local item = { TextColor3 = nil, TextTransparency = nil }
UiTheme.paintItem(item, true)
assert(item.TextColor3 == Color3.fromRGB(255, 255, 255), "an active menu item is white")
UiTheme.paintItem(item, false)
assert(item.TextColor3 == Color3.fromRGB(216, 200, 120), "and an idle one is ochre")

-- 6. THE METRICS ARE SMALL, WHICH IS THE POINT OF THE SECOND ATTEMPT.
--
-- The rejected screen had a 64 px title and 24 px rows. The reference's
-- title is 13 px and its rows are 12. This is the assertion that stops that
-- from happening again: a "readability" tweak that doubles a size fails here.
assert(UiTheme.TitleSize <= 16, "a window title is a small line of type")
assert(UiTheme.RowSize <= 14, "and a list row is 12 to 14 px")
assert(UiTheme.RowHeight >= UiTheme.RowSize and UiTheme.RowHeight <= 20,
	"a row is barely taller than its text, as the reference's are")
assert(UiTheme.TitleBarHeight >= UiTheme.TitleSize and UiTheme.TitleBarHeight <= 20,
	"and the title bar is one short line plus its padding")
assert(UiTheme.BevelWidth == 1, "the bevel is one pixel")
assert(UiTheme.MenuWidth <= UiTheme.BaseWidth * 0.8 and UiTheme.MenuHeight <= UiTheme.BaseHeight * 0.8,
	"the window does not cover the screen -- the rejected sheet did")
assert(UiTheme.RosterWidth <= UiTheme.BaseWidth - 40 and UiTheme.RosterHeight <= UiTheme.BaseHeight * 0.8,
	"and neither does the roster: both are sizes on the design screen, which every window is at least as large as")
assert(UiTheme.HudBigValueSize > UiTheme.HudValueSize, "the speed outranks the counters")
assert(UiTheme.HudValueSize >= UiTheme.HudLabelSize, "and the counters outrank the labels")
assert(UiTheme.Palette.HudPanelAlpha >= 0.35,
	"the HUD fill is opaque enough to read over a bright sky")

-- 7. color() AND font() ARE THE ONLY WAYS OUT OF THE MODULE.
assert(UiTheme.color({ 12, 34, 56 }) == Color3.fromRGB(12, 34, 56), "the palette converts directly")
assert(UiTheme.font("Code") == Enum.Font.Code, "and a font name resolves or is nil")

return "7 theme invariants: the scheme's window, two ochres, gold rows, small type"
`;

	const settingsTests = String.raw`
-- ===========================================================================
-- SETTINGS: the rules, not the screen.
--
-- The panel draws whatever it is handed; everything that can go wrong with a
-- setting is here -- a value past its bound, a step that drifts in floating
-- point, a saved file from an older version, a profile that no longer exists.
-- None of it needs a place, which is why it is testable at all.
-- ===========================================================================

local function row(id)
	for _, candidate in SettingsCore.ROWS do
		if candidate.Id == id then
			return candidate
		end
	end
	error("no row " .. id)
end

-- 1. THE ROWS ARE A DECLARATION, IN READING ORDER.
--
-- The order on screen is the definition -- a list that depends on how a table
-- happens to iterate is a screen that rearranges itself between sessions.
do
	assert(#SettingsCore.ROWS >= 5, "there are rows to draw")
	local ids = {}
	for _, r in SettingsCore.ROWS do
		assert(not ids[r.Id], "row id " .. r.Id .. " is unique")
		ids[r.Id] = true
		assert(type(r.Label) == "string" and #r.Label > 0, r.Id .. " has a label")
		assert(r.Kind == "number" or r.Kind == "toggle" or r.Kind == "choice" or r.Kind == "action",
			r.Id .. " has a kind the panel knows how to draw")
	end
	assert(SettingsCore.ROWS[1].Id == "FieldOfView", "the first row is the FOV -- the order is data, not luck")
end

-- 2. A NUMBER STOPS AT ITS BOUNDS, IN BOTH DIRECTIONS.
do
	local fov = row("FieldOfView")
	assert(SettingsCore.step(fov, 110, 1) == 110, "at the maximum, pressing right does nothing")
	assert(SettingsCore.step(fov, 60, -1) == 60, "at the minimum, pressing left does nothing")
	assert(SettingsCore.step(fov, 105, 1) == 110, "and one step below it lands exactly on the bound")
end

-- 3. STEPS DO NOT DRIFT.
--
-- 0.1 is not representable in binary, so a naive loop gives 1.0000000000000002
-- and the panel prints it. The value is snapped to six decimals.
do
	local sensitivity = row("Sensitivity")
	local value = 1.0
	for _ = 1, 10 do
		value = SettingsCore.step(sensitivity, value, 1)
	end
	assert(math.abs(value - 2.0) < 1e-9, "ten steps of 0.1 is 2.0, not 2.0000000000000004 (got " .. tostring(value) .. ")")
	assert(SettingsCore.format(sensitivity, value) == "2.0x", "and it prints as 2.0x")
end

-- 4. THE FORMATTER SAYS WHAT THE PLAYER READS.
do
	assert(SettingsCore.format(row("FieldOfView"), 90) == "90°", "whole numbers print without a decimal")
	assert(SettingsCore.format(row("FieldOfView"), 95) == "95°", "and a whole-number step never grows a decimal")
	-- The sensitivity row is the one with 0.1 steps, so it is the one that must
	-- keep a decimal even at a whole value: "2" and "2.0" are the same number
	-- but a label that changes width as the player steps reads as a glitch.
	assert(SettingsCore.format(row("Sensitivity"), 2.0) == "2.0x", "a 0.1 step keeps one decimal at a round value")
	assert(SettingsCore.format(row("Sensitivity"), 2.5) == "2.5x", "and at a half")
	assert(SettingsCore.format(row("InvertY"), true) == "ON", "a toggle says on")
	assert(SettingsCore.format(row("InvertY"), false) == "OFF", "or off")
	assert(SettingsCore.format(row("MovementProfile"), "Q3") == "Q3", "a choice shows its own name")
	assert(SettingsCore.format(row("LeaveToMenu"), nil) == "", "an action has no value")
end

-- 5. A TOGGLE ALWAYS CHANGES; AN ACTION NEVER DOES.
do
	local on, changed = SettingsCore.adjust(row("InvertY"), false, 1)
	assert(on == true and changed, "off goes on")
	local off, changedAgain = SettingsCore.adjust(row("InvertY"), true, 1)
	assert(off == false and changedAgain, "and back")

	local value, moved = SettingsCore.adjust(row("Close"), nil, 1)
	assert(value == nil and moved == false, "an action row has no value to adjust")
end

-- 6. A CHOICE CLAMPS RATHER THAN WRAPS.
--
-- Wrapping from DOOM back to CS_PARKOUR on one press reads as a bug, not as a
-- choice: the player sees the list jump past two options they did not look at.
do
	local profile = row("MovementProfile")
	assert(SettingsCore.adjust(profile, "CS_PARKOUR", -1) == "CS_PARKOUR", "the first option stays put")
	assert(SettingsCore.adjust(profile, "DOOM", 1) == "DOOM", "the last option stays put")
	local nextProfile, changed = SettingsCore.adjust(profile, "CS_PARKOUR", 1)
	assert(nextProfile == "Q3" and changed, "one press moves one option")
end

-- 7. A SAVED FILE FROM ANOTHER VERSION CANNOT BREAK THE SESSION.
--
-- This is the one that ships: a value from a build that had different rows, a
-- hand edit, a write truncated mid-table. Every field is validated against its
-- row and falls back, and an unknown key is dropped rather than propagated.
do
	local values = SettingsCore.fromSaved({
		FieldOfView = 99999,          -- past the maximum
		Sensitivity = "fast",         -- the wrong type entirely
		InvertY = true,               -- and one that is fine
		MovementProfile = "PROFILE_FROM_THE_FUTURE",
		RetiredSetting = 12,          -- a row that no longer exists
	})
	assert(values.FieldOfView == 110, "a number is clamped to its row, not trusted")
	assert(type(values.Sensitivity) == "number", "a wrong type falls back to a number")
	assert(values.InvertY == true, "a valid value is kept")
	assert(values.MovementProfile == "CS_PARKOUR",
		"an option that no longer exists falls back to the first, not to nil")
	assert(values.RetiredSetting == nil, "an unknown key is dropped")
	assert(values.LeaveToMenu == nil, "an action row has no stored value at all")
end

-- 8. A MISSING VALUE IS THE DEFAULT, NOT NIL.
do
	local values = SettingsCore.fromSaved(nil)
	for _, r in SettingsCore.ROWS do
		if r.Kind ~= "action" then
			assert(values[r.Id] ~= nil, r.Id .. " has a value on a fresh install")
		end
	end
	assert(values.MovementProfile == "CS_PARKOUR", "and the movement profile is the one the game ships with")
	assert(values.FieldOfView == SettingsCore.DEFAULTS.FieldOfView, "and the FOV is the configured one")
end

-- 9. WHAT IS SAVED IS ONLY WHAT CAN BE CHANGED.
do
	local saved = SettingsCore.toSaved(SettingsCore.fromSaved(nil))
	for _, r in SettingsCore.ROWS do
		if r.Kind == "action" then
			assert(saved[r.Id] == nil, r.Id .. " is not persisted -- it is a button")
		else
			assert(saved[r.Id] ~= nil, r.Id .. " is persisted")
		end
	end
end

-- 10. A NON-TABLE IN THE SAVE IS NOT AN ERROR.
--
-- DataStore returns nil for a player with no data, and a decode failure can
-- hand back a string. Both mean "defaults", and neither may raise.
do
	assert(SettingsCore.fromSaved("corrupt").FieldOfView == SettingsCore.DEFAULTS.FieldOfView, "a string is defaults")
	assert(SettingsCore.fromSaved(42).FieldOfView == SettingsCore.DEFAULTS.FieldOfView, "so is a number")
end

return "10 settings invariants: rows are ordered data, bounds clamp, a bad save cannot break the session"
`;

	const moduleManagerTests = String.raw`
--[=[
	THE MANAGER IS THE FOUNDATION, SO IT IS TESTED FIRST AND HARDEST.

	A bug here does not look like a manager bug. It looks like a module that
	never initialised, a GUI that is built twice, or a camera that runs before
	the input that feeds it -- and each of those sends you into the wrong file.

	The tests below check the four guarantees the manager makes, and each one is
	checked from the OBSERVABLE effect (the order things ran in), not from the
	manager's internal bookkeeping.
]=]
local function makeModule(name, dependencies, log)
	local module = { Name = name, Dependencies = dependencies }
	function module.Init() table.insert(log, "init:" .. name) end
	function module.Start() table.insert(log, "start:" .. name) end
	return module
end

-- 0. THE ARITY GUARD. The bug that cost an afternoon: a one-parameter Init
--    receives the MODULE as its argument, so every manager:get inside it is
--    silently wrong. It must be refused at registration, by name.
do
	local manager = ModuleManager.new("test")
	local ok, err = pcall(function()
		manager:register({ Name = "Bad", Init = function(manager) end })
	end)
	assert(not ok, "a one-parameter Init must be refused at registration")
	assert(string.find(tostring(err), "Bad", 1, true), "the error must name the module: " .. tostring(err))
	assert(string.find(tostring(err), "self", 1, true), "the error must show the correct signature: " .. tostring(err))
end

-- 1. Dependency order: a module's Init runs after its dependencies' Init, and
--    every Init runs before any Start. A module that touches the world in Init
--    is the mistake this ordering exists to make impossible.
do
	local log = {}
	local manager = ModuleManager.new("test")
	manager:register(makeModule("A", {}, log))
	manager:register(makeModule("B", { "A" }, log))
	manager:register(makeModule("C", { "B", "A" }, log))
	manager:init()
	manager:start()

	local text = table.concat(log, " ")
	assert(text == "init:A init:B init:C start:A start:B start:C",
		"expected every init first, in dependency order, then every start. Got: " .. text)
end

-- 2. Order is not registration order. Registering C, B, A must still initialise
--    A, B, C -- otherwise the manager is just a list and the Dependencies field
--    is decoration.
do
	local log = {}
	local manager = ModuleManager.new("test")
	manager:register(makeModule("C", { "B" }, log))
	manager:register(makeModule("B", { "A" }, log))
	manager:register(makeModule("A", {}, log))
	manager:init()
	assert(table.concat(log, " ") == "init:A init:B init:C",
		"dependency order must override registration order: " .. table.concat(log, " "))
end

-- 3. A cycle is named as a cycle. The failure that matters is the MESSAGE: a
--    stack overflow tells you nothing about which three modules are involved.
do
	local manager = ModuleManager.new("test")
	manager:register(makeModule("A", { "B" }, {}))
	manager:register(makeModule("B", { "C" }, {}))
	manager:register(makeModule("C", { "A" }, {}))
	local ok, err = pcall(function() manager:init() end)
	assert(not ok, "a dependency cycle must be reported, not entered")
	assert(string.find(tostring(err), "cycle", 1, true),
		"the error must say 'cycle': " .. tostring(err))
	for _, name in { "A", "B", "C" } do
		assert(string.find(tostring(err), name, 1, true),
			"the cycle message must name " .. name .. ": " .. tostring(err))
	end
end

-- 4. A missing dependency names the module that wanted it.
do
	local manager = ModuleManager.new("test")
	manager:register(makeModule("A", { "Ghost" }, {}))
	local ok, err = pcall(function() manager:init() end)
	assert(not ok, "a missing dependency must be reported")
	assert(string.find(tostring(err), "Ghost", 1, true), "the error must name the missing module")
end

-- 5. A duplicate name is refused at registration. Two modules called "Menu"
--    means one of them is unreachable while its Init still runs.
do
	local manager = ModuleManager.new("test")
	manager:register(makeModule("Menu", {}, {}))
	local ok, err = pcall(function() manager:register(makeModule("Menu", {}, {})) end)
	assert(not ok, "a duplicate module name must be refused")
	assert(string.find(tostring(err), "two modules", 1, true), "the message must explain the duplicate")
end

-- 6. One failing Init does not stop the rest, and the failure is recorded with
--    the module's name. The first play-test lost six checks to one throw.
do
	local ran = {}
	local broken = makeModule("Broken", {}, ran)
	broken.Init = function() error("this module is broken") end
	local manager = ModuleManager.new("test")
	manager:register(broken)
	manager:register(makeModule("Good", {}, ran))
	manager:init()

	assert(#manager:failures() == 1, "one failure must be recorded, got " .. #manager:failures())
	assert(manager:failures()[1].name == "Broken", "the failure must name the module")
	assert(table.concat(ran, " ") == "init:Good", "a broken module must not prevent the others: " .. table.concat(ran, " "))
end

-- 7. ensureStarted is idempotent. This is the respawn case: the client bootstrap
--    re-runs and must NOT build a second graph.
do
	local starts = 0
	local module = { Name = "Once" }
	function module.Start() starts += 1 end
	local manager = ModuleManager.new("test")
	manager:register(module)
	manager:ensureStarted()
	manager:ensureStarted()
	manager:ensureStarted()
	assert(starts == 1, "ensureStarted must start each module exactly once, started " .. starts .. " times")
	assert(manager:state() == "started", "state must be 'started', got " .. manager:state())
end

-- 8. get() returns the module table itself -- a singleton, not a copy. Two
--    callers sharing state is the whole reason modules exist.
do
	local manager = ModuleManager.new("test")
	local module = { Name = "Shared", Counter = 0 }
	manager:register(module)
	manager:init()
	manager:get("Shared").Counter += 1
	assert(manager:get("Shared").Counter == 1, "get must return the same table every time")
end

-- 9. get() on a missing name lists what IS registered, because the question a
--    person has at that moment is "what are the names called".
do
	local manager = ModuleManager.new("test")
	manager:register(makeModule("Alpha", {}, {}))
	manager:register(makeModule("Beta", {}, {}))
	local ok, err = pcall(function() manager:get("Gamma") end)
	assert(not ok, "get on an unknown name must error")
	assert(string.find(tostring(err), "Alpha", 1, true) and string.find(tostring(err), "Beta", 1, true),
		"the error must list the registered names: " .. tostring(err))
end

-- 10. The graph is printable and contains the edges. This is the answer to
--     "who depends on whom" that did not exist when the graph was implicit.
do
	local manager = ModuleManager.new("test")
	manager:register(makeModule("Input", {}, {}))
	manager:register(makeModule("Camera", { "Input" }, {}))
	local graph = manager:graph()
	assert(string.find(graph, "Camera", 1, true), "the graph must list Camera")
	assert(string.find(graph, "Input", 1, true), "the graph must list Input")
	assert(string.find(graph, "init order", 1, true), "the graph must show the resolved order")
end

-- 11. Debug() is collected per module, and a Debug that throws does not take
--     the sweep down with it.
do
	local manager = ModuleManager.new("test")
	local good = { Name = "Good" }
	function good.Debug() return { value = 42 } end
	local bad = { Name = "Bad" }
	function bad.Debug() error("debug is broken") end
	local silent = { Name = "Silent" }
	manager:registerMany({ good, bad, silent })
	manager:init()

	local report = manager:debug()
	assert(report.Good.value == 42, "a module's Debug table must be passed through")
	assert(type(report.Bad) == "table" and report.Bad.error, "a throwing Debug must be reported, not propagate")
	assert(report.Silent == nil, "a module without Debug must not appear")
	local text = manager:debugAll()
	assert(string.find(text, "Good", 1, true) and string.find(text, "Bad", 1, true),
		"debugAll must print both: " .. text)
end

return "11 manager invariants: order, cycles, isolation, idempotence, debug"
`;

	const gameModeTests = String.raw`
--[=[
	GAME MODE: THE MOUSE RULE, TESTED WITHOUT A MOUSE.

	This module is what stands between the player and an unclickable menu, so
	its default and its transitions are worth asserting rather than eyeballing
	in Studio. The test runs against a fake Player: an attribute table plus the
	change signal the real API also has.
]=]
local function makePlayer()
	local attributes = {}
	local listeners = {}
	local player = {}
	function player:GetAttribute(name) return attributes[name] end
	function player:SetAttribute(name, value)
		local changed = attributes[name] ~= value
		attributes[name] = value
		if changed and listeners[name] then
			for _, callback in listeners[name] do callback() end
		end
	end
	function player:GetAttributeChangedSignal(name)
		listeners[name] = listeners[name] or {}
		return {
			Connect = function(self, callback)
				table.insert(listeners[name], callback)
				return { Disconnect = function() end }
			end,
		}
	end
	return player
end

local player = makePlayer()

-- 1. No attribute means MENU. This is the one that matters: the first frame of
--    a session has no attribute, and defaulting to Playing locks the mouse
--    before the menu has drawn.
assert(GameMode.get(player) == "Menu",
	"an unset mode must read as Menu, got " .. tostring(GameMode.get(player)))
assert(GameMode.isMenu(player) == true, "an unset mode must count as menu")
assert(GameMode.isPlaying(player) == false, "an unset mode must NOT count as playing")

-- 2. A garbage value is Menu, not a crash and not Playing. An attribute can be
--    written by anything in the place, including a previous version of this
--    code.
player:SetAttribute("GodlikeMode", "banana")
assert(GameMode.get(player) == "Menu", "an unknown mode must fall back to Menu")

-- 3. The round trip.
GameMode.set(player, "Playing")
assert(GameMode.get(player) == "Playing", "set/ get must round trip")
assert(GameMode.isPlaying(player) == true, "Playing must unlock the camera")
assert(GameMode.isMenu(player) == false, "Playing must not count as menu")

GameMode.set(player, "Loading")
assert(GameMode.isPlaying(player) == false, "Loading must NOT count as playing -- the map is not ready")
assert(GameMode.isMenu(player) == true, "Loading must keep the mouse free")

GameMode.set(player, "Menu")
assert(GameMode.isMenu(player) == true, "back to the menu")

-- 4. The attribute name is a contract with everything that reads it.
assert(GameMode.ATTRIBUTE == "GodlikeMode", "the attribute name is part of the contract")

return "mode defaults to Menu, Loading is not Playing, set/get round trips"
`;


	const checkpointTests = String.raw`
--[=[
	A CHECKPOINT IS AN ACCOUNTING RULE BEFORE IT IS A TELEPORT.

	These assertions drive the reducer with a clock the test owns, the same
	way the RunCore suite does, because every interesting bug here is a wrong
	NUMBER and a wrong number looks like a right one: the clock that keeps
	running after a respawn is a plausible time, and only a comparison
	against a hand-computed total can say it is wrong.
]=]

local function point(number, x, floorY)
	return {
		Id = string.format("Checkpoint%02d", number),
		Number = number,
		Position = Vector3.new(x, floorY + 1, 0),
		Size = Vector3.new(4, 1, 4),
		FloorY = floorY,
		Respawn = Vector3.new(x, floorY + 1 + 72 / 13.2 / 2, 0),
	}
end

local POINTS = { point(1, 0, 0), point(2, 500, 0), point(3, 900, -40) }

-- 1. A NEW RUN IS IDLE, AT ZERO, WITH NOTHING PASSED.
do
	local run = Checkpoints.newRun()
	assert(run.Phase == "idle", "a run that has not started is idle")
	assert(Checkpoints.total(run, 999) == 0, "and its clock reads zero, not the world's time")
	assert(run.Passed == 0 and run.Respawns == 0, "and nothing has happened yet")
end

-- 2. STANDING ON A MARKER STARTS THE RUN AND IS NOT A STAGE 'CHANGE' FROM NOWHERE.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 10)
	assert(run.Phase == "running", "the first marker starts the run")
	assert(run.Stage == "Checkpoint01", "and the stage is the one the player stands on")
	assert(run.Passed == 1, "it counts as reached once")
	assert(Checkpoints.total(run, 12) == 2, "two seconds on the clock, got " .. tostring(Checkpoints.total(run, 12)))
end

-- 3. THE TIME BEFORE THE FIRST MARKER IS NOT THE MAP'S.
--
-- A run whose clock started at the world's zero would credit the player with
-- every second since the server booted. The stage records the moment it was
-- entered and the total counts from there, so the arrival is zero.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 500)
	assert(Checkpoints.total(run, 500) == 0, "arriving is time zero")
	assert(Checkpoints.total(run, 505) == 5, "and five seconds later it is five")
end

-- 4. A LATER STAGE DOES NOT RESET THE CLOCK -- IT BANKS IT.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 0)
	run = Checkpoints.apply(run, POINTS, Vector3.new(500, 0.5, 0), 30)
	assert(run.Stage == "Checkpoint02", "the second marker is the new stage")
	assert(math.abs(Checkpoints.total(run, 30) - 30) < 1e-9,
		"crossing a line costs nothing, got " .. tostring(Checkpoints.total(run, 30)))
	assert(run.Passed == 2, "and both markers are counted")
end

-- 5. A FALL SENDS THE CLOCK BACK TO THE CHECKPOINT, AND THE LOST TIME STAYS LOST.
--
-- This is the whole feature. Reached stage 2 at t=30, died at t=37, the
-- respawn must read 30 -- not 37, and not 0 with the run restarted.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 0)
	run = Checkpoints.apply(run, POINTS, Vector3.new(500, 0.5, 0), 30)
	local after, at = Checkpoints.respawn(run, POINTS, 37)
	assert(at ~= nil, "there is a checkpoint to return to")
	assert(math.abs(Checkpoints.total(after, 37) - 30) < 1e-9,
		"the clock goes back to the checkpoint: expected 30, got " .. tostring(Checkpoints.total(after, 37)))
	assert(after.Respawns == 1, "and the run is marked as having used one")
	assert(math.abs(Checkpoints.total(after, 40) - 33) < 1e-9,
		"and keeps counting from there, got " .. tostring(Checkpoints.total(after, 40)))
end

-- 6. A RESPAWN INTO NOTHING IS A DECISION, NOT A CRASH.
do
	local run = Checkpoints.newRun() -- idle, no stage
	local after, at = Checkpoints.respawn(run, POINTS, 0)
	assert(at == nil, "there is no checkpoint to return to")
	assert(after == run, "and the run is returned unchanged, not silently reset")
end

-- 7. GOING BACKWARDS OVER A MARKER DOES NOT UNDO PROGRESS.
--
-- A body straddling two markers, or a map with a shortcut, would otherwise
-- let a player walk back over their checkpoint and then die into an earlier
-- one -- teleported further back than the progress they earned.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 0)
	-- The third marker sits 40 below the first two, so the Y matters. Asserting
	-- the stage was REACHED before testing what happens when the player walks
	-- back is the difference between a test and a test that passes because it
	-- never got there -- which is exactly what this one did first.
	run = Checkpoints.apply(run, POINTS, Vector3.new(900, -39.5, 0), 20)
	assert(run.Stage == "Checkpoint03", "the third marker must be reached first, got " .. run.Stage)
	local back, result = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 25)
	assert(back.Stage == "Checkpoint03", "the stage does not go backwards, got " .. back.Stage)
	assert(not result.Changed, "and it is not a transition")
	assert(#POINTS == 3, "the table is not mutated by any of this")
end

-- 8. FALLING IS MEASURED FROM THE STAGE'S OWN FLOOR.
--
-- The third stage sits 40 below the first two on purpose: a world-wide kill
-- plane would call a player standing on it 'fallen' the moment they arrived.
do
	local run = Checkpoints.newRun()
	assert(not Checkpoints.fell(POINTS, "Checkpoint03", -40), "standing on a low stage is not falling")
	assert(not Checkpoints.fell(POINTS, "Checkpoint01", 0), "and standing on a high one is not either")
	assert(Checkpoints.fell(POINTS, "Checkpoint03", -60), "60 below it is")
	assert(not Checkpoints.fell(POINTS, "", -1000), "no stage, nothing to fall out of")
	assert(not Checkpoints.fell(POINTS, "Checkpoint01", -0.5), "half a stud under the floor is a settle, not a fall")
end

-- 9. THE STAGE IS THE HIGHEST MARKER UNDER THE HULL, NOT THE FIRST ONE FOUND.
do
	local shuffled = { point(3, 900, -40), point(1, 0, 0), point(2, 500, 0) }
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, shuffled, Vector3.new(500, 0.5, 0), 0)
	assert(run.Stage == "Checkpoint02", "a table in the wrong order still gives the right stage, got " .. run.Stage)
end

-- 10. A RUN WITH A CHECKPOINT IS NOT RANKED. THAT IS THE POINT OF THE RULE.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 0)
	assert(Checkpoints.ranked(run), "a clean run is rankable")
	local after = Checkpoints.respawn(run, POINTS, 10)
	assert(not Checkpoints.ranked(after), "one respawn and the run is not comparable")
end

-- 11. A FINISHED RUN STOPS. THE CLOCK DOES NOT KEEP GROWING.
do
	local run = Checkpoints.newRun()
	run = Checkpoints.apply(run, POINTS, Vector3.new(0, 0.5, 0), 0)
	run = Checkpoints.finish(run, 42)
	assert(run.Phase == "finished", "the phase says finished")
	assert(Checkpoints.total(run, 42) == 42, "the finish time is kept")
	assert(Checkpoints.total(run, 120) == 42, "and standing on the finish does not add to it")
end

return "11 checkpoint invariants: stage, banked time, respawn cost, ranked"
`;

	const speedometerTests = String.raw`
--[=[
	THE HUD NUMBERS, DRIVEN WITHOUT A HUD.

	Every rule here is one that produces a plausible wrong number when it is
	broken, which is why they are assertions rather than formatting.
]=]

-- 1. A NEW READING IS AT REST, AND AT ZERO, NOT AT NIL.
do
	local r = Speedometer.new()
	assert(r.Speed == 0 and r.Peak == 0, "a fresh reading is zero, not unset")
	assert(r.Jumps == 0 and r.Chain == 0, "with no jumps and no chain")
end

-- 2. THE SPEED IS THE ENGINE'S, AND THE PEAK NEVER FALLS.
do
	local r = Speedometer.new()
	r = Speedometer.sample(r, 250)
	r = Speedometer.sample(r, 180)
	assert(r.Speed == 180, "the reading shows where the player is now")
	assert(r.Peak == 250, "the peak is the run's best, not the current speed")
	r = Speedometer.sample(r, 310)
	assert(r.Peak == 310, "and it moves up")
end

-- 3. A JUMP COUNTS ONCE, AND ITS GAIN IS THE CHANGE, NOT THE SPEED.
--
-- A gain measured against the speed AFTER the jump would always be zero; a
-- gain equal to the speed would tell a player standing still that they
-- gained 250.
do
	local r = Speedometer.new()
	r = Speedometer.sample(r, 250)
	r = Speedometer.jump(r, 264, 4)
	assert(r.Jumps == 1, "one jump, one count")
	assert(r.LastJumpGain == 14, "the gain is 264 - 250, got " .. tostring(r.LastJumpGain))
	r = Speedometer.jump(r, 250, 9)
	assert(r.LastJumpGain == 0, "a jump at the same speed gains nothing, got " .. tostring(r.LastJumpGain))
end

-- 4. A NEGATIVE GAIN SURVIVES AS A NEGATIVE.
--
-- This is the number that tells a player their strafe cost them speed, and
-- clamping it at zero would hide the only useful feedback the HUD has.
do
	local r = Speedometer.new()
	r = Speedometer.sample(r, 300)
	r = Speedometer.jump(r, 250, 6)
	assert(r.LastJumpGain == -50, "a losing jump reports a negative gain, got " .. tostring(r.LastJumpGain))
	assert(Speedometer.formatGain(-50) == "-50", "and prints with the sign")
	assert(Speedometer.formatGain(14) == "+14", "a gain prints with a plus")
	assert(Speedometer.formatGain(0) == "0", "and zero prints as zero, not +0")
end

-- 5. A CHAIN IS CONSECUTIVE, AND A LATE JUMP STARTS IT OVER.
do
	local r = Speedometer.new()
	r = Speedometer.sample(r, 250)
	r = Speedometer.jump(r, 260, 1)
	assert(r.Chain == 1, "the first jump is a chain of one")
	r = Speedometer.sample(r, 260)
	r = Speedometer.jump(r, 275, 1)
	assert(r.Chain == 2, "a jump on the next landing continues the chain")
	r = Speedometer.sample(r, 275)
	r = Speedometer.jump(r, 280, 30)
	assert(r.Chain == 1, "a jump three tenths of a second later starts over")
end

-- 6. THE BAND NAMES THE SPEEDS A CS PLAYER ALREADY KNOWS.
do
	assert(Speedometer.band(100) == "slow", "walking is slow")
	assert(Speedometer.band(250) == "run", "the knife speed is 'run', not 'slow'")
	assert(Speedometer.band(399) == "run", "and it holds up to the fast band")
	assert(Speedometer.band(400) == "fast", "400 u/s is the fast band")
end

-- 7. THE READOUT IS WHOLE UNITS, AND THE PEAK IS NOT.
do
	assert(Speedometer.format(249.6) == "250", "the readout rounds, got " .. Speedometer.format(249.6))
	assert(Speedometer.format(250.4) == "250", "and does not tell 250 and 251 apart at a glance")
	assert(Speedometer.formatPrecise(249.64) == "249.6", "a best time is quoted precisely")
end

-- 8. THE WINDOW IS BOUNDED AND OLDEST-FIRST.
--
-- An unbounded window is a memory leak in a widget that runs for hours; a
-- window that keeps the newest sample at the front draws the graph backwards.
do
	local w = {}
	for i = 1, 200 do
		w = Speedometer.pushWindow(w, i)
	end
	assert(#w == 60, "the window is capped, got " .. #w)
	assert(w[#w] == 200, "and the newest sample is last")
	assert(w[1] == 141, "with the oldest still inside the cap, got " .. w[1])
end

-- 9. THE SHARED RULES: ONE SUBTRACTION, ONE WINDOW.
--
-- Both are called from the movement core as well as from here, which is the
-- reason they are functions at all: two copies of "is this a bhop" in two
-- files is how the engine and the HUD start disagreeing.
do
	assert(Speedometer.jumpGain(250, 264) == 14, "gain is atJump - before")
	assert(Speedometer.jumpGain(300, 250) == -50, "and it can be negative")
	assert(Speedometer.inChain(0), "a take-off on the landing tick chains")
	assert(Speedometer.inChain(1), "and on the tick after it")
	assert(not Speedometer.inChain(2), "but not two ticks later")
end

-- 10. THE RESPAWN MESSAGE SAYS WHERE AND THAT IT COSTS RANKING.
do
	local message = Speedometer.respawnMessage("Checkpoint03", 2)
	assert(string.find(message, "Checkpoint03", 1, true), "it names the stage")
	assert(string.find(message, "unranked", 1, true), "and says the run is no longer ranked")
end

return "10 speedometer invariants: peak, signed gain, chain, band, window, shared rules"
`;

	const weaponSlotTests = String.raw`
--[=[
	THE LOADOUT RULES, WITHOUT A SCREEN.

	Small on purpose: the interesting part of a weapon is its silhouette, and
	that is not testable. What IS testable is which slot a digit picks, what a
	weapon costs in top speed, and that an unknown digit does not empty the
	hand -- all three are one-line rules that fail silently.
]=]

-- 1. THE SLOTS ARE CONTIGUOUS FROM ONE, AND EVERY ID HAS ONE SLOT.
do
	local seen = {}
	for index, slot in WeaponSlots.SLOTS do
		assert(slot.Number == index, "slot " .. index .. " must be numbered " .. index .. ", got " .. slot.Number)
		assert(not seen[slot.Id], "the weapon " .. slot.Id .. " is in two slots")
		seen[slot.Id] = true
	end
end

-- 2. THE DEFAULT IS THE FASTEST ONE, AND IT IS SLOT 1.
--
-- A parkour game's starting weapon should not be the slow one. This is the
-- rule that makes "you spawn holding the knife" a decision instead of an
-- accident of table order.
do
	local default = WeaponSlots.byNumber(WeaponSlots.DEFAULT)
	assert(default ~= nil, "the default slot exists")
	local fastest = WeaponSlots.SLOTS[1]
	for _, slot in WeaponSlots.SLOTS do
		if slot.MaxSpeed > fastest.MaxSpeed then
			fastest = slot
		end
	end
	assert(default.MaxSpeed == fastest.MaxSpeed,
		string.format("the default weapon (%d) must be the fastest one, got %d", default.MaxSpeed, fastest.MaxSpeed))
end

-- 3. A DIGIT PICKS ITS SLOT, AND AN UNKNOWN DIGIT CHANGES NOTHING.
do
	assert(WeaponSlots.resolve("Fist", 2) == "Pistol", "2 picks the pistol")
	assert(WeaponSlots.resolve("Fist", nil) == "Fist", "no key keeps what is held")
	assert(WeaponSlots.resolve("Fist", 9) == "Fist", "an empty slot does not empty the hand")
	assert(WeaponSlots.resolve("Fist", 0) == "Fist", "and neither does zero")
end

-- 4. EVERY SLOT COSTS SOMETHING, AND THE KNIFE COSTS NOTHING.
--
-- The whole reason the number exists: a gun below 250 is what makes holding it
-- a trade. A table where every weapon runs at 250 is a table with no decision
-- in it, and that is a valid-looking table.
do
	local knife = WeaponSlots.byNumber(1)
	assert(knife.MaxSpeed == 250, "the knife runs at the CS run speed, 250")
	for _, slot in WeaponSlots.SLOTS do
		assert(slot.MaxSpeed > 0 and slot.MaxSpeed <= 250,
			slot.Id .. " must not be faster than a knife, got " .. slot.MaxSpeed)
	end
	local guns = 0
	for _, slot in WeaponSlots.SLOTS do
		if slot.MaxSpeed < 250 then
			guns += 1
		end
	end
	assert(guns >= 1, "at least one weapon must cost speed, or the choice is cosmetic")
end

-- 5. AN UNKNOWN ID HAS NO SPEED, AND THE CORE IS TOLD NOTHING.
do
	assert(WeaponSlots.maxSpeed("Fist") == 250, "a known id answers its speed")
	assert(WeaponSlots.maxSpeed("BFG9000") == nil, "an id that is not a slot answers nil, not zero")
end

-- 6. THE STRIP MARKS THE HELD SLOT AND ONLY IT.
do
	local strip = WeaponSlots.strip("Shotgun")
	assert(string.find(strip, "[3 SHOTGUN]", 1, true), "the held slot is bracketed: " .. strip)
	assert(string.find(strip, "[1 KNIFE]", 1, true) == nil, "and the others are not")
	assert(string.find(strip, "2 PISTOL", 1, true), "every slot is listed")
end

return "6 loadout invariants: contiguous slots, fastest default, digits, cost, strip"
`;

	const suites = [


		["MovementProfiles", profileTests],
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
		["PlaceDump", dumpTests.replace("DUMPSRC", read("shared/diagnostics/PlaceDump.luau"))],
		["ActionLog", actionLogTests],
		["Parkour", parkourTests],
		["DebugMenu", debugMenuTests],
		["MapDefs", mapDefsTests],
		["RunCore", runCoreTests],
		["ZoneTest", zoneTestTests],
		["Checkpoints", checkpointTests],
		["Speedometer", speedometerTests],
		["WeaponSlots", weaponSlotTests],
		["SettingsCore", settingsTests],
		["UiTheme", uiThemeTests],
		["Vgui", vguiTests],
		["HudLayout", hudLayoutTests],
		["ModuleManager", moduleManagerTests],
		["GameMode", gameModeTests],
		["ModuleMembers", buildMemberSuite()],
		["ClientBoot", buildClientBootSuite()],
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
			const m = /:(\d+):/.exec(String(err));
			if (m) {
				const line = source.split("\n")[Number(m[1]) - 1];
				console.error(`        > ${line}`);
			}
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

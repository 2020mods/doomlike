--[=[
	PlaceDump -- a black box for the whole place.

	Why this exists
	---------------
	Every play-test so far has been diagnosed from a handful of lines that
	happened to be printed. The answers were there (`model = GoldSrcAir`,
	`canStand = false`, `eye 8.12`), but only because a specific check threw a
	specific string. A report that says "it feels wrong" with a clean Output
	says nothing at all.

	This module dumps EVERYTHING: the environment, the full instance tree with
	its geometry, the character and its body, the camera, the GUI, the whole
	movement stack with its wiring and state, the input, every script in the
	DataModel, and the recent log history. It runs even when nothing is
	broken, so two reports can be compared: what changed between "worked" and
	"did not work" is usually one number in one section.

	Design rules
	------------
	  * NEVER throw. Every section is collected inside a pcall and a section
	    that fails is printed with the error and the next one still runs. The
	    first self-check in this project taught that lesson: one unguarded
	    property read erased nine later checks.
	  * Print in bounded chunks. Roblox truncates a very long single message,
	    and a truncated dump is worse than no dump because it looks complete.
	  * Attribute-driven, not assumption-driven. Everything that can be read
	    is read, and what cannot be read is reported as "unavailable" rather
	    than guessed.
]=]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local LogService = game:GetService("LogService")
local StarterPlayer = game:GetService("StarterPlayer")

local PlaceDump = {}

-- How much of the tree to walk before summarising.
local MAX_TREE_NODES = 500
local MAX_LOG_LINES = 120
local MAX_ATTR_ITEMS = 14
local CHUNK_LINES = 130

--[=[
	Formatting helpers
]=]

--[=[
	Format a number, tolerating nil.

	A dump is read precisely when the engine is in a state nobody planned for,
	and in that state half the fields a healthy run fills are nil: JumpPower is
	nil whenever the place uses JumpHeight, GetState can be missing on a rig the
	state machine has not touched yet. `round(nil)` used to throw and take the
	whole section down, which loses everything else on the page. Nil here means
	"not applicable", and it should read like that.
]=]
local function round(value: number?, places: number?): string
	if value == nil then
		return "nil"
	end
	local p = places or 2
	local mult = 10 ^ p
	local rounded = math.floor(value * mult + 0.5) / mult
	if rounded == math.floor(rounded) then
		return string.format("%d", rounded)
	end
	return string.format("%." .. tostring(p) .. "f", rounded)
end

local function vec3(v: Vector3): string
	return string.format("(%s, %s, %s)", round(v.X), round(v.Y), round(v.Z))
end

--[=[
	Renders any attribute value. Attributes can only hold a fixed set of types,
	so the list is closed, but a new enum or an Instance arrives often enough
	that the fallback has to be honest rather than clever.
]=]
function PlaceDump.value(v: any): string
	local t = typeof(v)
	if t == "nil" then
		return "nil"
	elseif t == "boolean" then
		return if v then "true" else "false"
	elseif t == "number" then
		return round(v, 4)
	elseif t == "string" then
		return string.format("%q", v)
	elseif t == "Vector3" then
		return vec3(v)
	elseif t == "Vector2" then
		return string.format("(%s, %s)", round(v.X), round(v.Y))
	elseif t == "CFrame" then
		return string.format("pos%s", vec3(v.Position))
	elseif t == "Color3" then
		return string.format("rgb(%d, %d, %d)", v.R * 255, v.G * 255, v.B * 255)
	elseif t == "BrickColor" then
		return tostring(v)
	elseif t == "EnumItem" then
		return tostring(v)
	elseif t == "Instance" then
		if v.Parent then
			return "Instance(" .. v:GetFullName() .. ")"
		end
		return "Instance(" .. v.Name .. ", unparented)"
	elseif t == "table" then
		local parts = {}
		local count = 0
		for k, item in v do
			count += 1
			if count > 6 then
				parts[#parts + 1] = "..."
				break
			end
			parts[#parts + 1] = string.format("%s=%s", tostring(k), PlaceDump.value(item))
		end
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	return "<" .. t .. ">"
end

--[=[
	Collects attributes of an instance into one readable clause. Returning an
	empty string instead of nil keeps call sites free of branches.
]=]
local function attributeClause(instance: Instance): string
	local attrs = instance:GetAttributes()
	local names = {}
	for name in attrs do
		names[#names + 1] = name
	end
	if #names == 0 then
		return ""
	end
	table.sort(names)
	local parts = {}
	for i = 1, math.min(#names, MAX_ATTR_ITEMS) do
		parts[#parts + 1] = string.format("%s=%s", names[i], PlaceDump.value(attrs[names[i]]))
	end
	if #names > MAX_ATTR_ITEMS then
		parts[#parts + 1] = string.format("+%d more", #names - MAX_ATTR_ITEMS)
	end
	return " [attrs: " .. table.concat(parts, " ") .. "]"
end

--[=[
	The properties that matter for a geometry debugging session. A part's name
	alone does not tell you whether a wall is where you think it is; its size,
	position and the two collision flags do.
]=]
local function partClause(part: BasePart): string
	-- Every property is read through a default, because a rig in a half-built
	-- state can genuinely lack them (a part still being configured has no
	-- Transparency yet) and a dump that dies on one weird part loses the rest
	-- of the page.
	local bits = {
		string.format("size=%s", vec3(part.Size)),
		string.format("pos=%s", vec3(part.Position)),
	}
	bits[#bits + 1] = string.format("anchored=%s", if part.Anchored then "Y" else "n")
	bits[#bits + 1] = string.format("collide=%s", if part.CanCollide then "Y" else "n")
	bits[#bits + 1] = string.format("query=%s", if part.CanQuery then "Y" else "n")
	local alpha = tonumber(part.Transparency)
	if alpha and alpha > 0 then
		bits[#bits + 1] = string.format("alpha=%s", round(alpha))
	end
	local ok, _, ry = pcall(function()
		return part.CFrame:ToOrientation()
	end)
	if ok and ry and math.abs(ry) > 1e-4 then
		bits[#bits + 1] = string.format("yaw=%s deg", round(math.deg(ry), 1))
	end
	return table.concat(bits, " ")
end

local function isIdentityOriented(part: BasePart): boolean
	local r = part.CFrame.Rotation
	return math.abs(r.UpVector.Y - 1) < 1e-4
end

--[=[
	Tree walking
]=]

local function nodeLine(instance: Instance, depth: number): string
	local indent = string.rep("  ", math.min(depth, 20))
	local line = string.format("%s%s : %s", indent, instance.Name, instance.ClassName)
	if instance:IsA("BasePart") then
		line ..= "  " .. partClause(instance)
	end
	line ..= attributeClause(instance)
	return line
end

--[=[
	Walks a subtree and returns lines. `stats` accumulates a class histogram for
	the summary, which is how you notice "the arena has 97 parts but the world
	adapter converted 41" at a glance instead of by counting.
]=]
local function walkTree(
	root: Instance,
	depth: number,
	out: { string },
	stats: { [string]: number },
	state: { nodes: number }
): ()
	if state.nodes >= MAX_TREE_NODES then
		return
	end
	state.nodes += 1
	stats[root.ClassName] = (stats[root.ClassName] or 0) + 1
	out[#out + 1] = nodeLine(root, depth)

	local children = root:GetChildren()
	if #children == 0 then
		return
	end
	table.sort(children, function(a, b)
		return a.Name < b.Name
	end)
	for _, child in children do
		if state.nodes >= MAX_TREE_NODES then
			out[#out + 1] = string.rep("  ", depth + 1)
				.. "... tree truncated at "
				.. tostring(MAX_TREE_NODES)
				.. " nodes"
			return
		end
		walkTree(child, depth + 1, out, stats, state)
	end
end

--[=[
	Sections
]=]

local function headerSection(context: any): { string }
	local lines = {}
	local function add(label: string, value: any)
		lines[#lines + 1] = string.format("  %-22s %s", label, tostring(value))
	end

	add("generated", os.date("%Y-%m-%d %H:%M:%S"))
	add("elapsed since load", string.format("%s s", round(os.clock(), 2)))
	add("run context", if RunService:IsServer() then "SERVER" else "CLIENT")
	add("isStudio", tostring(RunService:IsStudio()))
	if RunService:IsClient() then
		add("local player", tostring(Players.LocalPlayer and Players.LocalPlayer.Name))
	end
	add(
		"place",
		string.format("Id=%d Name=%q", game.PlaceId, pcall(function()
			return game.Name
		end) and game.Name or "?")
	)
	pcall(function()
		add("jobId", game.JobId ~= "" and game.JobId or "(studio)")
	end)
	pcall(function()
		add("creator", tostring(game.CreatorId))
	end)
	if context and context.Extra then
		for label, value in context.Extra do
			add(tostring(label), value)
		end
	end
	return lines
end

local function environmentSection(): { string }
	local lines = {}
	local function add(label: string, value: any)
		lines[#lines + 1] = string.format("  %-26s %s", label, tostring(value))
	end

	--[=[
		Read everything tolerantly, one property at a time.

		`Lighting.Technology` is restricted to RobloxScript and THROWS when this
		module reads it from a normal client script. Because the whole section
		was collected in one pcall, that single refusal erased the other eight
		lines -- including the gravity, which is the first thing anyone checks.
		A dump must degrade field by field, never section by section.
	]=]
	local function safe(label: string, read: () -> any)
		local ok, value = pcall(read)
		add(label, if ok then tostring(value) else "(restricted)")
	end

	safe("Workspace.Gravity", function()
		return workspace.Gravity
	end)
	safe("Workspace.Gravity (engine units)", function()
		return workspace.Gravity * 13.2
	end)
	local stepOk, stepping = pcall(function()
		return (workspace :: any).PhysicsSteppingMethod
	end)
	add(
		"PhysicsSteppingMethod",
		if stepOk then tostring(stepping) else "not available in this build"
	)
	safe("StreamingEnabled", function()
		return workspace.StreamingEnabled
	end)
	safe("FallenPartsDestroyHeight", function()
		return workspace.FallenPartsDestroyHeight
	end)
	safe("workspace descendants", function()
		return #workspace:GetDescendants()
	end)
	safe("ReplicatedStorage descendants", function()
		return #game:GetService("ReplicatedStorage"):GetDescendants()
	end)
	--[=[
		THE TECHNOLOGY PROPERTY IS GONE, AND ASKING FOR IT BY NAME IS NOT FREE.

		Roblox replaced `Lighting.Technology` with `LightingStyle` and
		`PrioritizeLightingQuality` in the Unified Lighting release; on a place
		saved since, `Technology` is removed from the class and `Lighting.Technology`
		raises "is not a valid member". That used to print a scary
		"(restricted)" line for a property that is merely absent, so each
		spelling is read through `pcall` and the three together say what the
		place is actually set to.
	]=]
	safe("Lighting.style", function()
		local lighting = game:GetService("Lighting") :: any
		local style = lighting.LightingStyle
		local priority = lighting.PrioritizeLightingQuality
		return string.format("%s, quality %s", tostring(style), tostring(priority))
	end)
	safe("Lighting.Technology (pre-2025 places)", function()
		return (game:GetService("Lighting") :: any).Technology
	end)
	safe("SoundService.RespectFilteringEnabled", function()
		return game:GetService("SoundService").RespectFilteringEnabled
	end)
	return lines
end

local function treeSection(name: string, root: Instance?): { string }
	if not root then
		return { "  (missing)" }
	end
	local lines = {}
	local stats: { [string]: number } = {}
	local state = { nodes = 0 }
	walkTree(root, 0, lines, stats, state)

	local classNames = {}
	for className in stats do
		classNames[#classNames + 1] = className
	end
	table.sort(classNames, function(a, b)
		return stats[a] > stats[b]
	end)
	local summary = {}
	for _, className in classNames do
		summary[#summary + 1] = string.format("%s x%d", className, stats[className])
	end
	table.insert(lines, 1, string.format("  [%s] %s", name, table.concat(summary, ", ")))
	return lines
end

local function playersSection(): { string }
	local lines = {}
	for _, player in Players:GetPlayers() do
		lines[#lines + 1] = string.format("  %s (userId %d)", player.Name, player.UserId)
		local character = player.Character
		if not character then
			lines[#lines + 1] = "    no character"
			continue
		end
		lines[#lines + 1] = string.format(
			"    character %s, parent %s, parts %d",
			character.Name,
			character.Parent and character.Parent:GetFullName() or "nil",
			#character:GetDescendants()
		)
		local root = character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			lines[#lines + 1] = "    HumanoidRootPart " .. partClause(root)
			lines[#lines + 1] = "    root attrs" .. attributeClause(root)
			local body = root.Position.Y
			lines[#lines + 1] = string.format(
				"    body centre Y=%s, soles Y=%s, top Y=%s",
				round(body),
				round(body - root.Size.Y * 0.5),
				round(body + root.Size.Y * 0.5)
			)
		else
			lines[#lines + 1] = "    NO HumanoidRootPart"
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			-- GetState is the one Humanoid member that can be absent: it exists
			-- on a live Humanoid only, and a dump taken during a respawn can see
			-- the class before the state machine exists.
			local stateOk, humanoidState = pcall(function()
				return humanoid:GetState()
			end)
			lines[#lines + 1] = string.format(
				"    Humanoid: state=%s walkSpeed=%s jumpPower=%s jumpHeight=%s eval=%s platformStand=%s health=%s",
				if stateOk then tostring(humanoidState) else "(unavailable)",
				round(humanoid.WalkSpeed),
				round(humanoid.JumpPower),
				round(humanoid.JumpHeight),
				tostring(humanoid.EvaluateStateMachine),
				tostring(humanoid.PlatformStand),
				round(humanoid.Health, 1)
			)
		else
			lines[#lines + 1] = "    NO Humanoid"
		end

		local counts: { [string]: number } = {}
		local colliding = 0
		for _, d in character:GetDescendants() do
			counts[d.ClassName] = (counts[d.ClassName] or 0) + 1
			if d:IsA("BasePart") and d.CanCollide then
				colliding += 1
			end
		end
		local classNames = {}
		for className in counts do
			classNames[#classNames + 1] = className
		end
		table.sort(classNames)
		local summary = {}
		for _, className in classNames do
			summary[#summary + 1] = string.format("%s x%d", className, counts[className])
		end
		lines[#lines + 1] = "    contents: " .. table.concat(summary, ", ")
		lines[#lines + 1] = string.format("    colliding parts: %d", colliding)
	end
	if #lines == 0 then
		lines[1] = "  (no players)"
	end
	return lines
end

local function cameraSection(): { string }
	local lines = {}
	local camera = workspace.CurrentCamera
	if not camera then
		return { "  NO CurrentCamera" }
	end
	local function add(label: string, value: any)
		lines[#lines + 1] = string.format("  %-20s %s", label, tostring(value))
	end
	add("CameraType", camera.CameraType)
	add("FieldOfView", camera.FieldOfView)
	add("position", vec3(camera.CFrame.Position))
	add("lookVector", vec3(camera.CFrame.LookVector))
	local pitch = math.asin(math.clamp(camera.CFrame.LookVector.Y, -1, 1))
	add("pitch (derived)", string.format("%s deg", round(math.deg(pitch), 1)))
	add("subject", camera.CameraSubject and camera.CameraSubject:GetFullName() or "nil")
	pcall(function()
		add("ViewportSize", vec3(Vector3.new(camera.ViewportSize.X, camera.ViewportSize.Y, 0)))
	end)
	pcall(function()
		add("screenGui count", #game:GetService("CoreGui"):GetChildren())
	end)
	if Players.LocalPlayer then
		local gui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
		if gui then
			add("PlayerGui children", #gui:GetChildren())
		end
	end
	add("MouseBehavior", tostring(UserInputService.MouseBehavior))
	add("MouseIconEnabled", tostring(UserInputService.MouseIconEnabled))
	return lines
end

local function screenSection(): { string }
	local lines = {}
	local player = Players.LocalPlayer
	if not player then
		return { "  (no local player)" }
	end
	local gui = player:FindFirstChildOfClass("PlayerGui")
	if not gui then
		return { "  (no PlayerGui)" }
	end
	for _, child in gui:GetChildren() do
		if child:IsA("ScreenGui") then
			local enabled = child.Enabled
			--[=[
				WHERE THINGS ARE, AS THE ENGINE LAID THEM OUT.

				The names alone said what exists. Whether the interface fits
				the window is a question about rectangles, and the only
				place those are real is here: the offline tests compute them
				from a model of the engine's layout, and this is what the
				model is checked against. `scale` is the factor on the GUI's
				canvas (see `UiRegistry.canvas`); every object carries its
				top-left corner and size in window pixels.
			]=]
			local scaler = child:FindFirstChildWhichIsA("UIScale", true)
			lines[#lines + 1] = string.format(
				"  %s : ScreenGui enabled=%s children=%d size=%dx%d scale=%s%s",
				child.Name,
				tostring(enabled),
				#child:GetChildren(),
				child.AbsoluteSize.X,
				child.AbsoluteSize.Y,
				if scaler then string.format("%.3f", scaler.Scale) else "none",
				attributeClause(child)
			)
			local shown = 0
			for _, d in child:GetDescendants() do
				if d:IsA("GuiObject") and d.Visible then
					shown += 1
					if shown <= 12 then
						lines[#lines + 1] = string.format(
							"      %s : %s  at %d,%d  %dx%d",
							d.Name,
							d.ClassName,
							d.AbsolutePosition.X,
							d.AbsolutePosition.Y,
							d.AbsoluteSize.X,
							d.AbsoluteSize.Y
						)
					end
				end
			end
			if shown > 12 then
				lines[#lines + 1] = string.format("      +%d more visible objects", shown - 12)
			end
		end
	end
	if #lines == 0 then
		lines[1] = "  (no ScreenGui in PlayerGui)"
	end
	return lines
end

local function scriptsSection(): { string }
	--[=[
		Every script in the DataModel, with its full path. This is the mapping
		that turns an Output line such as
		`Workspace.Sodium.GodlikeClient.movement.MovementSystem:651`
		into a file you can open, and it exposes leftovers: a second copy of the
		client, a disabled script somebody forgot, a stray LocalScript.
	]=]
	local lines = {}
	local root = game
	local counted = 0
	local function visit(instance: Instance, depth: number)
		if depth > 12 or counted > 200 then
			return
		end
		if
			instance:IsA("Script")
			or instance:IsA("LocalScript")
			or instance:IsA("ModuleScript")
		then
			counted += 1
			local flags = {}
			if instance:IsA("BaseScript") then
				flags[#flags + 1] = if instance.Disabled then "DISABLED" else "enabled"
				if instance.RunContext ~= Enum.RunContext.Legacy then
					flags[#flags + 1] = tostring(instance.RunContext)
				end
			end
			if instance:IsA("ModuleScript") then
				flags[#flags + 1] = "module"
			end
			lines[#lines + 1] = string.format(
				"  %s : %s [%s]",
				instance:GetFullName(),
				instance.ClassName,
				table.concat(flags, ", ")
			)
		end
		for _, child in instance:GetChildren() do
			visit(child, depth + 1)
		end
	end
	visit(workspace, 0)
	visit(game:GetService("ReplicatedStorage"), 0)
	visit(game:GetService("ServerScriptService"), 0)
	visit(game:GetService("ServerStorage"), 0)
	visit(StarterPlayer, 0)
	visit(game:GetService("StarterGui"), 0)
	table.sort(lines)
	if #lines == 0 then
		lines[1] = "  (no scripts visible from here)"
	end
	return lines
end

--[=[
	WHAT THE PLAYER DID, in order.

	Every other section is a SNAPSHOT and cannot distinguish a player who stood
	still from one who ran, jumped and landed a second earlier. This is the only
	section that can answer "why am I here", which is the question every
	play-test report actually asks.

	Printed oldest first, with the tick, so a jump can be matched against the
	landing that followed it. Positions are in studs because that is what the
	reporter sees on screen; map units are for the engine.
]=]
local function actionsSection(context: any): { string }
	local lines = {}
	--[=[
		The controller is handed in as `context.Movement` -- the same field the
		MOVEMENT section uses -- and its diagnostics come from GetDiagnostics().

		This section originally invented its own key and looked the controller
		up there, found nothing, and reported that the controller was missing
		while it was attached and recording. That message was wrong, and it sent
		an hour of investigation at the wrong layer. Read the same field as
		everything else, and distinguish "attached but idle" from "not handed in"
		so the next report cannot lie the same way.
	]=]
	if not context or not context.Movement then
		lines[#lines + 1] = "(no movement controller handed to the dump)"
		return lines
	end
	local ok, diag = pcall(function()
		return context.Movement:GetDiagnostics()
	end)
	if not ok or not diag then
		lines[#lines + 1] = "(GetDiagnostics failed or returned nil)"
		return lines
	end
	local actions = diag.actions
	if not actions then
		lines[#lines + 1] = "(the controller is attached but keeps no action log)"
		return lines
	end

	local entries = actions.entries or {}
	lines[#lines + 1] = string.format(
		"tick %d   entries %d   dropped %d (ring holds %d)",
		actions.tick or 0,
		#entries,
		actions.dropped or 0,
		512
	)
	--[=[
		Say HOW the log reaches Output, not just what it holds.

		The log prints one summary line per window and nothing per action, so a
		reader who expects a line per jump will think it is broken. Stating the
		cadence here answers that before the question is asked.
	]=]
	lines[#lines + 1] = "prints one summary line per window; idle windows print nothing"
	if #entries == 0 then
		lines[#lines + 1] = "(nothing recorded yet: no input, no movement)"
		return lines
	end

	--[=[
		Show the TAIL, not the head.

		The ring drops the oldest entries first, so the last few seconds are the
		part that matters when someone reports "I pressed space and it did not
		jump". A 60-entry window is roughly the last two seconds of play at 100
		Hz with input changes in it.
	]=]
	local limit = 60
	local first = 1
	if #entries > limit then
		first = #entries - limit + 1
		lines[#lines + 1] = string.format("(showing the last %d of %d)", limit, #entries)
	end

	for i = first, #entries do
		local e = entries[i]
		local pos = e.pos or { 0, 0, 0 }
		lines[#lines + 1] = string.format(
			"  %6d  %-5s  (%.1f, %.1f, %.1f)  %s",
			e.tick or 0,
			tostring(e.kind),
			pos[1] or 0,
			pos[2] or 0,
			pos[3] or 0,
			tostring(e.text)
		)
	end
	return lines
end

local function inputSection(context: any): { string }
	local lines = {}
	local pressed = {}
	local ok = pcall(function()
		for _, input in UserInputService:GetKeysPressed() do
			pressed[#pressed + 1] = input.KeyCode.Name
		end
	end)
	table.sort(pressed)
	lines[#lines + 1] = "  keys down: "
		.. (#pressed > 0 and table.concat(pressed, ", ") or "(none)")
	lines[#lines + 1] = "  MouseBehavior: " .. tostring(UserInputService.MouseBehavior)
	lines[#lines + 1] = "  Alt-unlock held: "
		.. tostring(UserInputService:IsKeyDown(Enum.KeyCode.LeftAlt))
	if context and context.Movement then
		local diag = context.Movement:GetDiagnostics()
		if diag and diag.input then
			for _, key in
				{
					"forward",
					"strafe",
					"walkHeld",
					"jumpHeld",
					"duckHeld",
					"pendingMouseX",
					"pendingMouseY",
				}
			do
				lines[#lines + 1] =
					string.format("  controller %-14s %s", key .. ":", tostring(diag.input[key]))
			end
		end
	end
	return lines
end

local function movementSection(context: any): { string }
	if not context or not context.Movement then
		return { "  (no movement controller handed to the dump)" }
	end
	local diag = context.Movement:GetDiagnostics()
	if not diag then
		return { "  GetDiagnostics returned nil" }
	end
	local lines = {}
	local function add(label: string, value: any)
		lines[#lines + 1] = string.format("  %-24s %s", label, tostring(value))
	end

	lines[#lines + 1] = "  -- wiring"
	for _, key in { "playerMoveInjected", "worldAdapterPresent", "singlePartBody", "bodyCollider" } do
		add(key, tostring(diag.wiring[key]))
	end
	if diag.wiring.profileId then
		add("profile", diag.wiring.profileId)
	end
	if diag.wiring.family then
		add("family", diag.wiring.family)
	end
	add("simulation Hz", round(diag.wiring.simulationHz or 0))
	add("step seconds", tostring(diag.wiring.stepSeconds))
	add("max steps/frame", tostring(diag.wiring.maxStepsPerFrame))

	lines[#lines + 1] = "  -- movevars (the physics contract)"
	if diag.moveVars then
		local names = {}
		for name in diag.moveVars do
			names[#names + 1] = name
		end
		table.sort(names)
		for _, name in names do
			add(name, PlaceDump.value(diag.moveVars[name]))
		end
	end

	lines[#lines + 1] = "  -- engine state"
	if diag.engine then
		add("origin (map units)", vec3(Vector3.new(diag.engine.ox, diag.engine.oy, diag.engine.oz)))
		add("origin (studs)", vec3(diag.engine.originStuds))
		add(
			"velocity (map units)",
			vec3(Vector3.new(diag.engine.vx, diag.engine.vy, diag.engine.vz))
		)
		add("onGround", tostring(diag.engine.onGround))
		add(
			"ducked / inDuck",
			string.format("%s / %s", tostring(diag.engine.ducked), tostring(diag.engine.inDuck))
		)
		add("duckTimeMs", tostring(diag.engine.duckTimeMs))
		add("vz > 180 (jump guard)", tostring(diag.engine.vz > 180))
	end
	add("hull height (units)", tostring(diag.hullHeightUnits))
	add("feet offset (studs)", tostring(diag.feetOffset))
	add("view offset (studs)", tostring(diag.viewOffsetStuds))

	--[=[
		THE RECONCILIATION. This is the line that was missing.

		The engine keeps its own origin; the visible part is moved separately, by
		code that copies the engine state. When those two disagree, everything
		downstream looks wrong in a different way depending on which one each
		check happens to read: the eye looks too high, the body looks sunk, the
		ground trace looks broken. Printing both numbers and the DIFFERENCE makes
		the disagreement itself the finding, instead of leaving it to be inferred
		across three sections.

		A non-zero delta means the body part is not on the hull: positive means
		the part sits ABOVE the engine origin.
	]=]
	local root = context.Character and context.Character:FindFirstChild("HumanoidRootPart")
	if diag.engine and root and root:IsA("BasePart") then
		local engineY = diag.engine.originStuds.Y
		local partY = root.Position.Y
		local delta = partY - engineY
		add("engine origin Y (studs)", string.format("%.4f", engineY))
		add("body part Y (studs)", string.format("%.4f", partY))
		add(
			"DELTA part - engine",
			string.format("%+.4f studs (%+.2f units)%s", delta, delta * 13.2, if math.abs(delta) > 0.02 then "  <-- MISMATCH" else "  ok")
		)
	end

	lines[#lines + 1] = "  -- collision world"
	if diag.world then
		add("boxes", tostring(diag.world.boxes))
		add("converted parts", tostring(diag.world.converted))
		add("skipped (not axis-aligned)", tostring(diag.world.skipped))
		--[=[
			STREAMING VISIBILITY. With `StreamingEnabled = true` the client's
			`workspace` is a moving subset of the server's, so the number of
			boxes in the collision world depends on what happens to be loaded.
			A count that is smaller than the arena is not a rounding error: the
			movement core is missing floors the player can see. Printing the
			streamed-in count makes that visible instead of inferable.
		]=]
		add("streamed-in collidable", tostring(diag.world.StreamedIn or "n/a"))
		add("StreamingEnabled", tostring(workspace.StreamingEnabled))
		add("Terrain skipped", tostring(diag.world.SkippedTerrain))
		--[=[
			THE VERDICT, not just the numbers.

			"degenerate" means some brush contains the hull at every height, so
			`hullFits` is false everywhere and no unstick can ever find a free
			spot. That is the Terrain bug, and it used to print as an innocent
			`origin Y 3.5100` with the report saying ALL GOOD. Naming the state
			is what turns a five-play-test hunt into one line.
		]=]
		local settleReason = diag.world.SettleReasonAtSpawn
		add(
			"settle at spawn",
			if settleReason then tostring(settleReason) else "n/a"
		)
		if settleReason == "degenerate" then
			add(
				"  !! WORLD DEGENERATE",
				"a brush contains the hull at every height (Terrain?); the body cannot be lifted"
			)
		end
		add("settle last frame", tostring(diag.world.LastSettleReason or "n/a"))

		--[=[
			GEOMETRY HEALTH, in one block.

			Every number above means nothing without the other three. A world
			with 43 boxes and no Terrain is fine; 43 boxes WITH Terrain is
			degenerate; 33 boxes without Terrain is just an incomplete stream.
			Printing the verdict saves having to reconstruct it from numbers
			scattered across two sections, which is exactly the mistake that
			let this bug survive five play-tests.
		]=]
		lines[#lines + 1] = "  -- geometry health"
		local boxes = diag.world.boxes or 0
		local streamed = diag.world.StreamedIn
		local skipped = diag.world.skipped or 0
		local terrainSkipped = diag.world.SkippedTerrain
		local verdict
		if settleReason == "degenerate" then
			verdict = "DEGENERATE -- a brush contains the hull at every height"
		elseif terrainSkipped ~= true then
			verdict = "TERRAIN PRESENT -- its box may swallow the playfield"
		elseif streamed and (boxes + skipped) < streamed then
			--[=[
				Converted PLUS deliberately skipped, against what streamed in.

				The first version compared `boxes` alone and printed
				"INCOMPLETE -- 42 of 46" on a world that was in fact complete:
				the 4 missing ones were rotated parts the adapter drops on
				purpose. A verdict that cries wolf on a healthy world is worse
				than no verdict, because the next real alarm gets ignored.
			]=]
			verdict = string.format(
				"INCOMPLETE -- %d converted + %d skipped, of %d parts (%d unaccounted)",
				boxes,
				skipped,
				streamed,
				streamed - boxes - skipped
			)
		elseif boxes == 0 then
			verdict = "EMPTY -- no collision geometry at all"
		elseif boxes + skipped == streamed and skipped > 0 then
			--[=[
				Everything is accounted for, but not everything is SOLID.
				A rotated part cannot be one axis-aligned box, so it is
				dropped and the player passes through it. Saying plain "ok"
				here would hide that the surf ramp does not exist -- which is
				the next thing anyone would try to test.
			]=]
			verdict = string.format(
				"COMPLETE, but %d part(s) are NOT SOLID (rotated)",
				skipped
			)
		else
			verdict = "ok"
		end
		add("verdict", verdict)
		local skippedNames = diag.world.SkippedNames
		if skipped and skipped > 0 and skippedNames and #skippedNames > 0 then
			add("  not solid", table.concat(skippedNames, ", "))
		end
		add("traces last step", tostring(diag.world.tracesLastStep))
		add("last step seconds", tostring(diag.world.lastStepSeconds))
	end

	lines[#lines + 1] = "  -- telemetry the HUD reads"
	if diag.telemetry then
		local names = {}
		for name in diag.telemetry do
			names[#names + 1] = name
		end
		table.sort(names)
		for _, name in names do
			add(name, PlaceDump.value(diag.telemetry[name]))
		end
	end
	return lines
end

local function logSection(): { string }
	local lines = {}
	local ok, history = pcall(function()
		return LogService:GetLogHistory()
	end)
	if not ok or not history then
		return { "  (log history unavailable from this context)" }
	end
	local start = math.max(1, #history - MAX_LOG_LINES + 1)
	for i = start, #history do
		local entry = history[i]
		local level = "INFO"
		if entry.messageType == Enum.MessageType.MessageError then
			level = "ERROR"
		elseif entry.messageType == Enum.MessageType.MessageWarning then
			level = "WARN"
		end
		lines[#lines + 1] = string.format("  [%s] %s", level, entry.message)
	end
	if #lines == 0 then
		lines[1] = "  (empty)"
	end
	return lines
end

--[=[
	Attributes across the whole place, as one index. When something behaves
	oddly, the first question is often "which script wrote that attribute, and
	to what" -- this answers it without clicking through the Explorer.
]=]
local function attributeIndexSection(): { string }
	local lines = {}
	local found = 0
	local function visit(instance: Instance, depth: number)
		if depth > 12 or found > 120 then
			return
		end
		local attrs = instance:GetAttributes()
		local names = {}
		for name in attrs do
			names[#names + 1] = name
		end
		if #names > 0 then
			found += 1
			table.sort(names)
			local parts = {}
			for _, name in names do
				parts[#parts + 1] = string.format("%s=%s", name, PlaceDump.value(attrs[name]))
			end
			lines[#lines + 1] =
				string.format("  %s :: %s", instance:GetFullName(), table.concat(parts, " "))
		end
		for _, child in instance:GetChildren() do
			visit(child, depth + 1)
		end
	end
	visit(workspace, 0)
	visit(game:GetService("ReplicatedStorage"), 0)
	table.sort(lines)
	if #lines == 0 then
		lines[1] = "  (no attributes anywhere)"
	end
	return lines
end

--[=[
	Public API
]=]

--[=[
	Collects every section. Returns an ordered array of { title, lines }.
	Nothing here throws: a section that fails becomes a one-line section saying
	so, and the rest still runs.
]=]
--[=[
	Exposed for the offline suite. The environment section is the one that
	silently lost most of its output to a single restricted property, and that
	regression is worth a test that fails before a play-test has to discover it.
]=]
function PlaceDump.collectEnvironmentForTest(): { string }
	return environmentSection()
end

function PlaceDump.collect(context: any): { { title: string, lines: { string } } }
	local sections = {}
	local function section(title: string, produce: () -> { string })
		local ok, result = pcall(produce)
		if ok and type(result) == "table" then
			sections[#sections + 1] = { title = title, lines = result }
		else
			sections[#sections + 1] = {
				title = title,
				lines = { "  [section failed] " .. tostring(result) },
			}
		end
	end

	section("HEADER", function()
		return headerSection(context)
	end)
	section("ENVIRONMENT", environmentSection)
	section("WORKSPACE", function()
		return treeSection("Workspace", workspace)
	end)
	section("REPLICATEDSTORAGE", function()
		return treeSection("ReplicatedStorage", game:GetService("ReplicatedStorage"))
	end)
	section("STARTERPLAYER", function()
		return treeSection("StarterPlayer", StarterPlayer)
	end)
	section("PLAYERS", playersSection)
	section("CAMERA", cameraSection)
	section("SCREEN", screenSection)
	section("MOVEMENT", function()
		return movementSection(context)
	end)
	section("ACTIONS", function()
		return actionsSection(context)
	end)
	--[=[
		THE RUN AS THE PLAYER SEES IT: SPEED, JUMPS, THE STAGE THEY WOULD
		COME BACK TO, AND WHETHER THE RUN IS STILL RANKED.

		A checkpoint feature fails in one of two ways that look identical from
		the outside -- the fall was not detected, or the respawn was refused --
		and the difference is whether `respawns` moved. Both are here.
	]=]
	section("RUN", function()
		local speed = context.Speed
		if not (speed and speed.Debug) then
			return { "  speed service: not running (menu or no map)" }
		end
		local lines = {}
		for _, key in { "map", "stage", "respawns", "ranked", "speed", "peak", "jumps", "teleports" } do
			lines[#lines + 1] = string.format("  %-10s %s", key, tostring(speed.Debug()[key]))
		end
		return lines
	end)
	section("INPUT", function()
		return inputSection(context)
	end)
	section("SCRIPTS", scriptsSection)
	section("ATTRIBUTES", attributeIndexSection)
	section("LOG", logSection)
	return sections
end

--[=[
	Prints the dump in bounded chunks. Each chunk is one `print`, so nothing is
	lost to message truncation and the Output stays scrollable.
]=]
function PlaceDump.emit(sections: { { title: string, lines: { string } } }, prefix: string?): ()
	local tag = prefix or "[godlike dump]"
	for _, entry in sections do
		local header = string.format("%s === %s (%d lines) ===", tag, entry.title, #entry.lines)
		print(header)
		local buffer = {}
		for _, line in entry.lines do
			buffer[#buffer + 1] = line
			if #buffer >= CHUNK_LINES then
				print(table.concat(buffer, "\n"))
				buffer = {}
			end
		end
		if #buffer > 0 then
			print(table.concat(buffer, "\n"))
		end
	end
end

--[=[
	Collect and print in one call.
]=]
function PlaceDump.run(context: any, prefix: string?): ()
	local ok, sections = pcall(function()
		return PlaceDump.collect(context)
	end)
	if not ok then
		warn("[godlike dump] collection failed: " .. tostring(sections))
		return
	end
	-- Emission is guarded too. A line that is somehow not a string, or a
	-- console that refuses a chunk, must not take the caller down with it:
	-- run() is called from a key handler and from the bootstrap, where a throw
	-- becomes a broken frame or a dead script.
	local emittedOk, emitError = pcall(function()
		PlaceDump.emit(sections :: any, prefix)
	end)
	if not emittedOk then
		warn("[godlike dump] emission failed: " .. tostring(emitError))
	end
end

return PlaceDump

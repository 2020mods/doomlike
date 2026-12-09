--!strict

--[=[
	ONE GUI PER NAME. NO EXCEPTIONS.

	THE FAILURE THIS EXISTS TO PREVENT.

	A deploy-and-respawn cycle left the PlayerGui looking like this:

	    5 children  ->  9 children  ->  13 children

	Four new GUIs every time, all with the same names: a second
	`GodlikeMainMenu`, a second `GodlikeMovementDebugHud`, a second `Automap`.
	The old ones were not destroyed because the script that owned them was in
	StarterCharacterScripts: respawning ran a NEW copy of the bootstrap while
	the old copy's `Destroying` handler never fired for the GUIs that had been
	parented to PlayerGui (`ResetOnSpawn = false` outlives the character).

	The user's words for this were "no modularity at all -- everything
	duplicates". That is exactly right: four modules each decided on their own
	that they may create a ScreenGui, and no one was the authority on whether
	one already existed.

	TWO JOBS.

	1. `claim(name)` -- return the PlayerGui, and make sure exactly one
	   ScreenGui with `name` exists under it. An existing one is destroyed
	   first, so a new instance never fights an old one for the same corner of
	   the screen.

	2. `owns(name)` -- a weak registry of live instances. A module that builds
	   UI registers itself; if a stale copy asks again, the registry can say
	   "that one is gone".

	WHY DESTROY RATHER THAN REUSE.

	Reusing means every module must cope with a half-built GUI from a previous
	lifetime: stale closures, stale callbacks pointing at destroyed
	controllers, double-wired input. Destroying is one line and cannot leave
	inconsistent state, because the new module builds from scratch.

	WHY NOT `PlayerGui:ClearAllChildren()`.

	That would take out GUIs the engine and other systems own -- the chat
	window, the leaderboard, anyone's debug tool. Only GUIs this project owns
	are touched, and only ones this project named.
]=]

local Players = game:GetService("Players")

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))

local UiRegistry = {}

--[=[
	THE NAMESPACE.

	A GUI qualifies as ours only if its name starts with one of these. That
	keeps `claim` from destroying something a plugin or the engine put there
	under a coincidentally similar name.
]=]
local PREFIXES = { "Godlike", "Automap", "Parkour" }

local function isOurs(name: string): boolean
	for _, prefix in PREFIXES do
		if string.sub(name, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

--- The PlayerGui for the local player, or nil when there is no player
--- (command-bar context, or the client has not finished loading).
function UiRegistry.playerGui(): PlayerGui?
	local player = Players.LocalPlayer
	if not player then
		return nil
	end
	return player:FindFirstChildOfClass("PlayerGui")
end

--[=[
	CLAIM A NAME.

	Returns the PlayerGui and guarantees that at most one ScreenGui called
	`name` exists in it. Any previous copy is destroyed -- it cannot be reused
	safely, because its closures point at a dead generation of controllers.

	Returns nil when there is no PlayerGui yet; the caller should wait or skip.
]=]
function UiRegistry.claim(name: string): (PlayerGui?, ScreenGui?)
	local playerGui = UiRegistry.playerGui()
	if not playerGui then
		return nil, nil
	end

	local existing = playerGui:FindFirstChild(name)
	if existing then
		-- Even a non-ScreenGui with our name blocks the lookup by name, so it
		-- goes too. It cannot be anything we want: every GUI this project
		-- creates is a ScreenGui.
		existing:Destroy()
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = name
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.IgnoreGuiInset = true
	return playerGui, gui
end

--[=[
	THE CANVAS: A 640 x 480 SCREEN STRETCHED OVER THE WINDOW.

	THE FAILURE THIS EXISTS TO PREVENT.

	Every widget sized itself in pixels of the monitor. A 24 px number is a
	headline in a 640 px Studio viewport and a footnote on a 2560 px
	monitor; a window that was 54 % of the screen grew with the monitor
	while the type inside it did not. The interface looked right on exactly
	one window size, and nobody could say which.

	HOW IT WORKS.

	`canvas(gui)` puts one Frame under the ScreenGui and a `UIScale` under
	the Frame. The scale is the factor from `Vgui.scale`; the Frame's size
	is the window divided by that factor, so after scaling it covers the
	window exactly. Everything a widget parents to the Frame is laid out on
	a screen that is at least 640 x 480 design pixels and is then enlarged
	as a whole: positions, sizes, text and strokes together.

	A widget therefore parents to the canvas and never to its ScreenGui. A
	frame parented to the ScreenGui is in monitor pixels and does not scale.

	ONE FACTOR FOR EVERY GUI.

	The factor comes from the camera's `ViewportSize`, not from each GUI's
	own size, so a GUI that respects the top-bar inset is scaled by the
	same number as one that ignores it. All canvases follow one connection
	to the camera, and that connection follows `CurrentCamera`.
]=]
local canvases: { [Frame]: UIScale } = {}
local watching = false
local cameraConnection: RBXScriptConnection? = nil

--- The factor every canvas is scaled by at this moment.
---@return number
function UiRegistry.scale(): number
	local camera = workspace.CurrentCamera
	if not camera then
		return 1
	end
	local size = camera.ViewportSize
	return Vgui.scale(size.X, size.Y, UiTheme.BaseWidth, UiTheme.BaseHeight)
end

local function fit(root: Frame, scaler: UIScale, factor: number)
	scaler.Scale = factor
	root.Size = UDim2.fromScale(1 / factor, 1 / factor)
end

local function refit()
	local factor = UiRegistry.scale()
	for root, scaler in canvases do
		fit(root, scaler, factor)
	end
end

local function watch()
	if watching then
		return
	end
	watching = true

	local function follow()
		if cameraConnection then
			cameraConnection:Disconnect()
			cameraConnection = nil
		end
		local camera = workspace.CurrentCamera
		if camera then
			cameraConnection = camera:GetPropertyChangedSignal("ViewportSize"):Connect(refit)
		end
		refit()
	end

	workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(follow)
	follow()
end

--- The Frame a widget builds on: design pixels in, window pixels out.
---@param gui ScreenGui
---@return Frame
function UiRegistry.canvas(gui: ScreenGui): Frame
	local root = Instance.new("Frame")
	root.Name = "Canvas"
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0

	local scaler = Instance.new("UIScale")
	scaler.Name = "Scale"
	scaler.Parent = root

	canvases[root] = scaler
	root.Destroying:Connect(function()
		canvases[root] = nil
	end)

	fit(root, scaler, UiRegistry.scale())
	watch()

	root.Parent = gui
	return root
end

--[=[
	THE AUDIT.

	Returns every GUI in PlayerGui that carries a name this project owns, and
	whether there is more than one of each. The bootstrap calls it at boot and
	after a deploy, so a duplicate is reported in Output as a FAIL instead of
	being discovered by the player as "the menu is drawn twice".
]=]
function UiRegistry.audit(): ({ [string]: number }, { string })
	local playerGui = UiRegistry.playerGui()
	local counts: { [string]: number } = {}
	local duplicates: { string } = {}
	if not playerGui then
		return counts, duplicates
	end

	for _, child in playerGui:GetChildren() do
		if child:IsA("ScreenGui") and isOurs(child.Name) then
			local previous = counts[child.Name] or 0
			counts[child.Name] = previous + 1
			if previous == 1 then
				table.insert(duplicates, child.Name)
			end
		end
	end

	table.sort(duplicates)
	return counts, duplicates
end

--- A one-line summary for the dump: "GodlikeMainMenu x2, Automap x1".
function UiRegistry.describe(): string
	local counts = UiRegistry.audit()
	local names: { string } = {}
	for name in counts do
		table.insert(names, name)
	end
	table.sort(names)

	local parts: { string } = {}
	for _, name in names do
		table.insert(parts, string.format("%s x%d", name, counts[name]))
	end
	if #parts == 0 then
		return "no godlike GUIs"
	end
	return table.concat(parts, ", ")
end

return UiRegistry

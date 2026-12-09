--!strict

--[=[
	SETTINGS -- the session's copy of what the player chose.

	THREE JOBS, AND ONLY THREE:

	  1. hold the current values (SettingsCore declares what they are);
	  2. persist them, per player, so a restart is not a reset;
	  3. apply them to the things they configure, by calling the services that
	     own those things.

	WHY IT IS A SERVICE AND NOT PART OF THE PANEL.

	The panel draws. It is built by the game menu and destroyed with it, and it must not
	be the memory of the session: the camera reads sensitivity every frame and
	depend on a ScreenGui this module owns. The values live here, the panel is a
	view onto them, and closing the panel changes nothing.

	WHY PER PLAYER.

	`Player:SetAttribute` with a per-player table, rather than a module-level
	variable. The values are already on the client, but the same pattern is what
	the mode uses, and it means a future server-side consumer (a map that
	changes FOV) reads the same place instead of a second copy. Persistence is
	a DataStore, which is a server thing -- see the note on it below.

	INPUT.

	Nothing here opens it any more: the game menu on the tilde owns the
	settings tab, and this service keeps the values and the session decisions.
	The key that used to open it was the RIGHT SHIFT, which USED TO MEAN "walk"
	in the movement core, beside
	LeftShift; that binding is gone, because a key that both slows the player
	and opens a modal is a key that does neither reliably.
]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SettingsCore = require(ReplicatedStorage.Shared.settings.SettingsCore)
local CameraConfig = require(ReplicatedStorage.Shared.config.CameraConfig)

local SettingsService = {
	Name = "SettingsService",
	-- Run and MenuService are here for "leave to menu": the run is stopped and
	-- the menu is raised, and neither is reachable any other way. They do not
	-- depend on this module, so the graph stays acyclic.
	Dependencies = { "GameMode", "Movement", "Camera", "Run", "MenuService", "SettingsPanel" },
}

-- The panel the game menu built and lent here. Nil until it exists, and nil
-- again on Stop: this service never owns a screen any more.
local view: any = nil
local managerRef: any = nil
local gameMode: any = nil
local movement: any = nil
local camera: any = nil

--- The live values. The panel draws from this table directly.
local values: SettingsCore.Values = {}

--- The saved blob as it was read back, so a dump can show "loaded" vs "default".
local loadedFromSave = false

local ATTRIBUTE = "GodlikeSettings"

--[=[
	WHERE THE VALUES GO.

	Every rule is a call into the module that owns the thing, never a write to
	its internals: the camera owns the camera, movement owns the profile, and
	neither is reachable by assignment from here.

	Sensitivity multiplies the config rather than replacing it, so the stored
	number is a human 1.0 rather than 0.0032 -- a settings file that says
	"0.0032" is a settings file nobody can edit by hand.
]=]
local function applyAll()
	local cameraController = camera and camera.controller()
	if cameraController then
		cameraController:SetFieldOfView(values.FieldOfView)
		cameraController:SetSensitivity(CameraConfig.SensitivityX * values.Sensitivity)
		cameraController:SetInvertY(values.InvertY == true)
		cameraController:SetViewBob(values.ViewBob == true)
	end

	if movement and values.MovementProfile then
		movement.setProfile(values.MovementProfile)
	end
end

--- Reconcile the initial values with what the configs actually hold, so a
--- fresh install starts where the game always started and not at a bound.
local function seedDefaults()
	values = SettingsCore.fromSaved(nil)
	values.FieldOfView = CameraConfig.FieldOfView
	values.InvertY = CameraConfig.InvertY
	values.ViewBob = CameraConfig.ViewBobEnabled
	local profileId = "CS_PARKOUR"
	if movement then
		profileId = movement.profileId()
	end
	values.MovementProfile = profileId
end

---@param playerId string
local function save(playerId: string)
	if not loadedFromSave then
		return
	end
	local store = ReplicatedStorage:FindFirstChild("GodlikeRemotes")
		and ReplicatedStorage.GodlikeRemotes:FindFirstChild("GodlikeSaveSettings")
	if not (store and store:IsA("RemoteFunction")) then
		return
	end
	local ok, err = pcall(function()
		return store:InvokeServer(SettingsCore.toSaved(values))
	end)
	if not ok then
		-- A failed save must not take the session with it. The values are still
		-- applied; the next open will save again.
		warn(string.format("[godlike settings] save failed: %s", tostring(err)))
	end
end

local function push()
	if not view then
		return
	end
	view:SetValues(values)
end

--[=[
	ONE PRESS.

	`OnAdjust` reports a row and a direction; the change is computed here, not
	in the panel, because the panel has no authority over values -- it has a
	copy used for drawing. If the value did not change (an action row, a toggle
	already at its bound, a choice at the end of its list) nothing is saved and
	nothing is applied, and the version counter is not touched.

	`OnActivate` fires Enter on an action row. Only two exist, and both are
	session decisions.
]=]
local function onAdjust(rowId: string, direction: number)
	local row
	for _, candidate in SettingsCore.ROWS do
		if candidate.Id == rowId then
			row = candidate
			break
		end
	end
	if not row then
		return
	end
	local nextValue, changed = SettingsCore.adjust(row, values[rowId], direction)
	if not changed then
		push()
		return
	end
	values[rowId] = nextValue
	applyAll()
	push()
	local player = Players.LocalPlayer
	if player then
		save(tostring(player.UserId))
	end
end

--[=[
	CLOSE AND LEAVE GO THROUGH THE MENU NOW, BECAUSE THE MENU OWNS THE FRAME.

	The settings rows live in a tab. Hiding the rows without hiding the page
	leaves a page with a blank column, and hiding the page from here would be
	this module closing a screen it does not own. So `close` asks the menu
	service -- one owner, one call.
]=]

local function close()
	local menu = managerRef and managerRef:get("GameMenuService")
	if menu and menu.hide then
		menu.hide()
	end
end

--[=[
	LEAVE TO MENU.

	Three things, in this order, and the order matters:

	  1. stop the run, so the stopwatch is not still counting behind the menu;
	  2. ask the menu to come up -- the MENU sets the mode, it is not set here,
	     because two writers of one piece of state is how they disagree;
	  3. and only then is the panel closed.

	If there is no map deployed the action is refused rather than performed: the
	player would be sent to a menu they are already looking at, with the body
	still frozen in the lobby.
]=]
local function leaveToMenu()
	local run = managerRef and managerRef:get("Run")
	if not (run and run.runState() and run.runState().Phase ~= "idle") then
		-- Nothing to leave. Say so on the rows rather than doing nothing.
		if view then
			view:SetStatus("NOT IN A RUN RIGHT NOW")
		end
		return
	end
	if run then
		run.leave()
	end
	-- The speedometer and the checkpoint state belong to the run too. Leaving
	-- them behind means the next map opens with the previous map's jumps and
	-- peak on screen, which reads as a bug in the wrong map.
	local speed = managerRef and managerRef:get("Speed")
	if speed then
		speed.leave()
	end
	local menuService = managerRef and managerRef:get("MenuService")
	if menuService and menuService.show then
		menuService.show()
	elseif gameMode then
		gameMode.set(Players.LocalPlayer, "Menu")
	end
	if view then
		view:SetStatus("")
	end
	close()
end

local function onActivate(rowId: string)
	if rowId == "LeaveToMenu" then
		leaveToMenu()
	elseif rowId == "Close" then
		close()
	end
end

function SettingsService.Init(_self: any, manager: any)
	managerRef = manager
	gameMode = manager:get("GameMode")
	movement = manager:get("Movement")
	camera = manager:get("Camera")
	seedDefaults()
end

function SettingsService.Start(_self: any, manager: any)
	local factory = manager:get("SettingsPanel")
	if not factory then
		--[=[
			SAY IT OUT LOUD.

			This module failed silently once: the panel's ModuleScript did not
			load (it required UiConfig before UiConfig existed), the manager
			recorded the failure under the widget's name, and this became a
			nil table whose only symptom was RightShift doing nothing. A
			feature that is absent must be a line in Output, not a key that
			quietly does not work.
		]=]
		warn("[godlike settings] SettingsPanel did not load; the settings tab will be empty. See the module failures above.")
		return
	end
	--[=[
		NO PANEL HERE ANY MORE, ON PURPOSE.

		This service used to build the modal `SettingsPanel` and wire it to these
		handlers. The panel is now built by `GameMenuService` with the menu's
		page as its parent, and the handlers still live here -- `adjust` and
		`activate` are published below and the menu calls them. Building a
		second panel here as well would be a second widget drawing the same
		values in a frame nobody can open.

		The factory lookup above stays: it is the check that the widget loaded,
		and it is the one line that says so in Output when it did not.
	]=]

	applyAll()
	push()


	--[=[
		THE SAVE ARRIVES LATE.

		The remote may not exist yet on the first frame (the server creates it),
		and a DataStore read is not instant. The panel is usable immediately with
		seeded values; when the answer lands the values are replaced and
		re-applied, so a saved FOV appears without a restart.
	]=]
	task.spawn(function()
		--[=[
			ONE WAIT, NOT THIRTY SECONDS OF THEM.

			This was a loop of sixty half-second attempts -- a number somebody
			chose -- because `FindFirstChild` cannot tell "not yet" from "never"
			and the remote used to be created at runtime. It is declared in the
			project now, so the only thing that can be late is the server's
			handler: `WaitForChild` covers that, and a timeout is a project that
			was not synced, which the warning says.
		]=]
		local remotes = ReplicatedStorage:WaitForChild("GodlikeRemotes", 10)
		local store = remotes and remotes:WaitForChild("GodlikeSaveSettings", 10)
		if not (store and store:IsA("RemoteFunction")) then
			warn("[godlike settings] no GodlikeSaveSettings remote; settings will not load. Sync the project.")
			return
		end
		local ok, saved = pcall(function()
			return store:InvokeServer()
		end)
		if not ok or type(saved) ~= "table" then
			return
		end
		values = SettingsCore.fromSaved(saved)
		loadedFromSave = true
		applyAll()
		push()
	end)
end

function SettingsService.Stop(_self: any, _manager: any)
	if view then
		view:Destroy()
		view = nil
	end
end

function SettingsService.Debug(_self: any, _manager: any): { [string]: any }
	return {
		open = view ~= nil and view:IsVisible(),
		saved = loadedFromSave,
		values = SettingsCore.toSaved(values),
	}
end

--[=[
	FOR THE PANEL, AND FOR ANYTHING ELSE THAT NEEDS TO CHANGE A SETTING WITHOUT
	A KEYBOARD -- the command bar, a future options hotkey, a test.
]=]
--[=[
	THE TWO HANDLERS, PUBLISHED BECAUSE THERE ARE NOW TWO SCREENS.

	`SettingsPanel` reports a press to whoever built it. The modal was built by
	this service; the embedded tab is built by `GameMenuService`. Both have to
	end up in `onAdjust`/`onActivate` -- the code that applies a value and the
	code that decides what "leave to menu" means -- so those two are named here
	instead of being reachable only through a closure inside this file.
]=]

--[=[
	THE PANEL ARRIVES FROM OUTSIDE.

	`GameMenuService` constructs `SettingsPanel` with its own page as the
	parent, and the values have to be pushed into that instance -- not into a
	second one built here. This is the wire between the two services, and it is
	one line because that is all the coupling there should be: the menu decides
	where the rows are drawn, this module decides what they mean.
]=]

---@param panel any
function SettingsService.attach(panel: any)
	view = panel
	if view then
		view:SetValues(values)
	end
end

---@param rowId string
---@param direction number
function SettingsService.adjust(rowId: string, direction: number)
	onAdjust(rowId, direction)
end

---@param rowId string
function SettingsService.activate(rowId: string)
	onActivate(rowId)
end

function SettingsService.get(id: string): any
	return values[id]
end

function SettingsService.set(id: string, value: any): ()
	local row
	for _, candidate in SettingsCore.ROWS do
		if candidate.Id == id then
			row = candidate
			break
		end
	end
	if not row then
		return
	end
	-- fromSaved takes a whole table and validates every field, so the combined
	-- set is built by copying rather than by leaning on __index: a metatable
	-- makes `pairs` see only the overlay, and every other setting would quietly
	-- revert to its default.
	local combined = SettingsCore.toSaved(values)
	combined[id] = value
	values = SettingsCore.fromSaved(combined)
	applyAll()
	push()
end

function SettingsService.all(): SettingsCore.Values
	return values
end

--- Whether the panel exists and is up. The leaderboard reads this so Tab
--- cannot open a list underneath a modal.
function SettingsService.isOpen(): boolean
	return view ~= nil and view:IsVisible()
end

-- silence the unused import while keeping the module list honest
local _ = RunService

return SettingsService

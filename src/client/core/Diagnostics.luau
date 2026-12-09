--!strict

--[=[
	DIAGNOSTICS.

	The F4 dump, the periodic action summary, and the self-check. Same code as
	before, but it is now a module with a declared dependency on the controllers
	it describes rather than a closure over locals in the bootstrap -- which is
	what makes it reusable from the Command Bar and testable.

	WHY THE SELF-CHECK REPORTS MODULE FAILURES.

	The bootstrap used to check things about the world. The most common failure
	was not in the world: it was a module that never started. The self-check now
	includes the manager's failure list, so a module whose Init threw appears in
	the verdict instead of in a console warning nobody scrolled to.
]=]

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Diagnostics = {
	Name = "Diagnostics",
	Dependencies = { "Movement", "Camera", "MenuService", "Hud", "PlaceDump", "ActionLog", "GameMode" },
}

local manager: any = nil
local movement: any = nil
local camera: any = nil
local menu: any = nil
local hud: any = nil
local placeDump: any = nil
local gameMode: any = nil
local keyConnection: RBXScriptConnection? = nil
local summariesStarted = false

local function context(): { [string]: any }
	return {
		Movement = movement.controller(),
		Character = Players.LocalPlayer and Players.LocalPlayer.Character,
		-- The checkpoint stage and the speedometer reading. Both are the
		-- answer to "did the feature I am looking at actually run", and a
		-- dump without them cannot tell a broken respawn from an unreached
		-- checkpoint.
		Speed = if manager then manager:get("Speed") else nil,
	}
end

function Diagnostics.runDump(reason: string)
	print(string.format("\n[godlike dump] ---- %s ----", reason))
	placeDump.run(context(), "[godlike dump]")
	print("[godlike dump] ---- end ----\n")
end

function Diagnostics.Init(_self: any, managerRef: any)
	manager = managerRef
	movement = manager:get("Movement")
	camera = manager:get("Camera")
	--[=[
		THE SERVICE THAT OWNS THE SCREEN, NOT THE WIDGET FACTORY.

		`manager:get("Menu")` returns the FACTORY from ui/Menu -- the module
		with `new()` and no state. The instance it builds lives in MenuService.
		Asking the factory for `instance()` raised

		    attempt to call a nil value

		two seconds after spawn, inside the self-check, which is the one piece
		of code that exists to report problems. It reported one about itself.
	]=]
	menu = manager:get("MenuService")
	hud = manager:get("Hud")
	placeDump = manager:get("PlaceDump")
	gameMode = manager:get("GameMode")
end

function Diagnostics.Start(_self: any, _manager: any)
	keyConnection = UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then
			return
		end
		if input.KeyCode == Enum.KeyCode.F4 then
			Diagnostics.runDump("F4, by the player")
		end
	end)

	task.spawn(function()
		task.wait(0.5)
		Diagnostics.runSelfCheck()
		Diagnostics.startActionSummaries()
		task.wait(1.5)
		Diagnostics.runDump("automatic, 2 s after spawn")
	end)
end

--[=[
	THE SELF-CHECK.

	Kept short on purpose. The checks that used to live here -- is the body the
	right height, is the hull right -- moved to the movement controller, which
	is the thing that knows. What is left is the wiring: modules started, one of
	each GUI, the mode agrees with the menu.
]=]
function Diagnostics.runSelfCheck()
	local lines: { string } = {}
	local problems = 0

	local function pass(text: string)
		table.insert(lines, "  [OK]   " .. text)
	end
	local function fail(text: string, fix: string)
		problems += 1
		table.insert(lines, "  [FAIL] " .. text)
		table.insert(lines, "         -> " .. fix)
	end

	local failures = manager:failures()
	if #failures == 0 then
		pass(string.format("%d modules started with no failures", #manager:list()))
	else
		for _, failure in failures do
			fail(
				string.format("%s failed in %s", failure.name, failure.phase),
				failure.message
			)
		end
	end

	--[=[
		THE MENU MUST AGREE WITH THE MODE.

		Either side can be wrong independently, and both are bad in different
		ways: menu up while Playing means the mouse is captured under it; menu
		down while Menu means the player has no way in.
	]=]
	local mode = gameMode.get(Players.LocalPlayer)
	local menuInstance = menu.instance()
	local menuVisible = menuInstance ~= nil and menuInstance:IsVisible()
	if mode == "Playing" and menuVisible then
		fail("the menu is visible while Playing -- the mouse is captured under it", "the deploy path must hide the menu before setting Playing")
	elseif mode ~= "Playing" and not menuVisible then
		fail(string.format("the mode is %s but the menu is closed", mode), "hide the menu only after the map is loaded")
	else
		pass(string.format("mode %s agrees with the menu (visible = %s)", mode, tostring(menuVisible)))
	end

	if hud then
		local hudInstance = hud.instance()
		local visible = hudInstance ~= nil and hudInstance:IsVisible()
		if mode == "Playing" and visible then
			pass("the HUD is up in the game")
		elseif mode ~= "Playing" and visible then
			fail("the HUD is visible in the menu", "the HUD follows GameMode; a second path is setting it")
		else
			pass("the HUD is down, as the mode says")
		end
	end

	local header = if problems == 0
		then "=== godlike self-check: ALL GOOD ==="
		else string.format("=== godlike self-check: %d PROBLEM(S) ===", problems)
	print("\n" .. header .. "\n" .. table.concat(lines, "\n") .. "\n")
end

function Diagnostics.startActionSummaries()
	if summariesStarted then
		return
	end
	summariesStarted = true
	movement.controller():SetActionSummaryCallback(function(summary: string)
		print(string.format("[godlike act] %s", summary))
	end)
end

function Diagnostics.Stop(_self: any, _manager: any)
	if keyConnection then
		keyConnection:Disconnect()
		keyConnection = nil
	end
end

function Diagnostics.Debug(_self: any, _manager: any): { [string]: any }
	return {
		player = Players.LocalPlayer and Players.LocalPlayer.Name or "none",
		failures = #manager:failures(),
	}
end

return Diagnostics

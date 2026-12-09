--!strict

--[=[
	THE MENU.

	Owns the main menu and, more importantly, THE DEPLOY SEQUENCE: ask the
	server for a map, keep the menu up with a status line while it builds, close
	it when the server confirms, and hand control to the game.

	WHY THIS IS A MODULE AND NOT 60 LINES IN THE BOOTSTRAP.

	It was in the bootstrap, and that is where the pcall bug lived: the server's
	`(false, reason)` was landing in pcall's error slot, so a refused map was
	silent. A module that owns one job can be read in one sitting, and its
	failure modes are the size of the job rather than the size of the bootstrap.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Menu = {
	Name = "MenuService",
	Dependencies = { "GameMode", "Menu", "Movement", "Run", "Speed" },
}

local menu: any = nil
local gameMode: any = nil
local run: any = nil
local speed: any = nil
local movement: any = nil
local remote: RemoteFunction? = nil

local function requestMap(mapId: string): (boolean, string?, CFrame?)
	--[=[
		A REAL WAIT, NOT A GUESS.

		The remote is declared in `default.project.json`, so it exists before
		the server has a handler on it. `WaitForChild` therefore means "the
		server has not started yet", which is a state the player can be in --
		and it cannot be confused with "this remote does not exist", which is
		a project that was not synced.
	]=]
	local existing = ReplicatedStorage:WaitForChild("GodlikeRemotes", 10)
		and ReplicatedStorage.GodlikeRemotes:WaitForChild("GodlikeLoadMap", 10)
	if not (existing and existing:IsA("RemoteFunction")) then
		return false, "the server is not accepting maps yet"
	end
	remote = existing

	--[=[
		THE RESULT OF THE SERVER IS NOT THE RESULT OF pcall.

		`local ok, err = pcall(f)` where f returns `(ok, message)` puts the
		SERVER's answer in `err`. That is how a refused map became a silent one:
		the call succeeded, so nothing was logged, and the menu stayed up with
		no explanation. Forwarding the results keeps the two apart.
	]=]
	local callOk, serverOk, message, spawn = pcall(function()
		return remote:InvokeServer(mapId)
	end)

	if not callOk then
		return false, "lost the server: " .. tostring(serverOk)
	end
	if serverOk == false then
		return false, tostring(message)
	end
	return true, nil, spawn
end

function Menu.Init(_self: any, manager: any)
	gameMode = manager:get("GameMode")
	run = manager:get("Run")
	speed = manager:get("Speed")
	movement = manager:get("Movement")
	local factory = manager:get("Menu")

	menu = factory.new()
	menu:SetOnDeploy(function(mapId: string, _mode: string)
		menu:SetStatus(string.format("loading %s ...", mapId))

		task.spawn(function()
			local ok, reason, spawn = requestMap(mapId)
			if ok then
				--[=[
					THE MOVEMENT STATE MOVES TOO.

					The server moved the body; the controller integrates its
					own position and writes the body every step, so without
					this the player is moved and immediately snapped back.
					`movement.teleportTo` sets the simulation's origin to the
					destination the server used, which is why the server
					returns it rather than letting the client re-derive it.
				]=]
				if spawn then
					movement.teleportTo(spawn.Position)
				end

				--[=[
					THE CLOCK STARTS HERE, AND NOT WHEN THE PLAYER PRESSED
					ENTER. The server answered that the body has been moved,
					so this is the first moment a stopwatch would be telling
					the truth. Starting it on the keypress would add the round
					trip -- and the player's ping -- to every personal best.
				]=]
				run.enterMap(mapId)
				-- The speedometer and the checkpoint state start with the run,
				-- from the same confirmation, so a number on screen can never
				-- belong to the map before the one being played.
				if speed then
					speed.enterMap(mapId)
				end
				gameMode.set(Players.LocalPlayer, "Playing")
				menu:Hide()
				menu:SetStatus("")
			else
				menu:SetStatus(reason or "could not load the map")
				warn(string.format("[godlike menu] %s did not load: %s", mapId, tostring(reason)))
			end
		end)
	end)
end

function Menu.Start(_self: any, manager: any)
	--[=[
		THE MENU IS THE FIRST THING, AND IT SETS THE MODE.

		Creating the menu is the moment the game says "we are at the front
		door". Setting the mode here rather than in the bootstrap means the two
		cannot disagree, and the camera unlocks on the next frame because
		GameMode.onChange fires immediately with the current value.
	]=]
	gameMode.set(Players.LocalPlayer, "Menu")
	menu:Show()
end

function Menu.Stop(_self: any, _manager: any)
	if menu then
		menu:Destroy()
		menu = nil
	end
end

function Menu.Debug(_self: any, _manager: any): { [string]: any }
	return {
		visible = menu ~= nil and menu:IsVisible(),
		remote = if remote then "ready" else "not resolved yet",
	}
end

--[=[
	SHOW THE MENU FROM SOMEWHERE ELSE.

	The settings screen offers "leave to menu", and the menu is the thing that
	owns the mode. This is the whole of that path: the menu comes up and sets
	the mode as `Start` does, so there is one writer of "we are at the front
	door" and it is not the settings module.
]=]
function Menu.show()
	if menu then
		menu:Show()
	end
end

function Menu.instance(): any
	return menu
end

return Menu

--!strict

--[=[
	GAME MODE -- who owns the input.

	THE BUG THIS EXISTS TO PREVENT.

	The menu shipped and could not be clicked: the camera locks the mouse to the
	centre of the screen every frame, on purpose, because that is what a
	first-person game does. The menu was built on top of a game that was still
	holding the mouse. There was no concept of "we are in a menu" anywhere in
	the code, so each system -- camera, HUD, movement -- either guessed or
	ignored it.

	So the state is explicit, it lives in ONE place, and everything that cares
	reads it:

	  * "Menu"       -- mouse free, HUD hidden, movement idle
	  * "Loading"    -- transitional; still locked out of the game
	  * "Playing"    -- mouse locked, HUD visible, movement live

	WHERE IT LIVES.

	On the Player as an attribute, not in a module variable. A module in
	ReplicatedStorage is shared by every script on the client, but the menu and
	the movement bootstrap are two different scripts with two different
	lifetimes -- and a plain module variable would make the order they load
	matter. An attribute is reactive: `GetAttributeChangedSignal` fires for the
	camera the same frame the menu changes it, with no polling and no load order.

	WHY "Loading" IS SEPARATE FROM "Menu".

	Deploying a map takes a round trip to the server. If the state flipped
	straight to "Playing", the mouse would lock while the old map was still
	being destroyed and the player would be dropped into a half-built world
	with no control. The transition state keeps the menu up until the server
	confirms.
]=]

local Players = game:GetService("Players")

local GameMode = {}

GameMode.ATTRIBUTE = "GodlikeMode"

export type Mode = "Menu" | "Loading" | "Playing"

--[=[
	THE DEFAULT IS "Menu".

	Absent attribute means menu, because on the very first frame nothing has
	been deployed yet. Defaulting to "Playing" would lock the mouse before the
	menu had drawn once, which is exactly the failure this module documents.
]=]

--- Read the current mode for a player.
---@param player Player?
---@return Mode
function GameMode.get(player: Player?): Mode
	if not player then
		return "Menu"
	end
	local value = player:GetAttribute(GameMode.ATTRIBUTE)
	if value == "Playing" or value == "Loading" or value == "Menu" then
		return value :: Mode
	end
	return "Menu"
end

--- Set the mode. Only the owning script should call this.
---@param player Player
---@param mode Mode
function GameMode.set(player: Player, mode: Mode)
	player:SetAttribute(GameMode.ATTRIBUTE, mode)
end

--- True when the player should be able to look around and move.
---@param player Player?
---@return boolean
function GameMode.isPlaying(player: Player?): boolean
	return GameMode.get(player) == "Playing"
end

--- True when the mouse should be free and the HUD hidden.
---@param player Player?
---@return boolean
function GameMode.isMenu(player: Player?): boolean
	return GameMode.get(player) ~= "Playing"
end

--- The player this client belongs to. One place, so a caller cannot forget the
--- nil check and blow up in a command-bar context where there is no player.
---@return Player?
function GameMode.localPlayer(): Player?
	return Players.LocalPlayer
end

--- Subscribe to mode changes. Returns a disconnect function.
---
--- The callback fires IMMEDIATELY with the current value first, so a listener
--- never has to duplicate the initial state and the change handler.
---@param callback (mode: Mode) -> ()
---@return () -> ()
function GameMode.onChange(callback: (mode: Mode) -> ()): () -> ()
	local player = Players.LocalPlayer
	if not player then
		callback("Menu")
		return function() end
	end

	callback(GameMode.get(player))
	local connection = player:GetAttributeChangedSignal(GameMode.ATTRIBUTE):Connect(function()
		callback(GameMode.get(player))
	end)
	return function()
		connection:Disconnect()
	end
end

return GameMode

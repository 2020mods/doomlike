--!strict

--[=[
	SETTINGS PERSISTENCE -- the half that cannot be on the client.

	A DataStore is a server API. The client holds the live values and applies
	them; this module only remembers them, so that a restart does not reset the
	player's FOV.

	WHY A MODULE AND NOT LINES IN THE SERVER BOOTSTRAP.

	Same reason as everything else here: it has a failure mode of its own (the
	DataStore is not always available, the request can be throttled, Studio can
	refuse the API entirely) and that failure mode must not be able to take the
	boot with it. When storage is down the player gets defaults and can still
	play; every write is best-effort and logged once.

	THE PROTOCOL.

	  InvokeServer()      -> the saved table, or {} if there is none
	  InvokeServer(table) -> true if it was written

	One remote, two shapes, both answered on the same key. The client decides
	what to do with the answer; this module never applies settings to anything.
]=]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local SettingsServer = {
	Name = "SettingsServer",
	Dependencies = { "Remotes" },
}

local STORE_NAME = "GodlikeSettings"
local REMOTE_NAME = "GodlikeSaveSettings"

local store: DataStore? = nil
local warnedUnavailable = false
local remotes: any = nil
local remote: RemoteFunction? = nil

local function keyFor(player: Player): string
	return "player_" .. tostring(player.UserId)
end

--[=[
	NAMES ARE THE CONTRACT.

	SettingsCore owns the ids and the bounds on the client, and the server does
	not have a copy of them -- a server that validated values against its own
	table would be a second definition of every setting, and the two would drift
	the day one of them gained a row. What is enforced here is the SHAPE: a flat
	table with at most a few dozen keys, string keys, and scalar values. That is
	enough to keep a hand-written client from filling a DataStore with a
	megabyte of nested tables, and it cannot disagree with the UI about what a
	setting is.
]=]
---@param payload any
---@return boolean
local function acceptable(payload: any): boolean
	if type(payload) ~= "table" then
		return false
	end
	local count = 0
	for key, value in payload do
		count += 1
		if count > 64 then
			return false
		end
		if type(key) ~= "string" or #key > 64 then
			return false
		end
		local valueType = type(value)
		if valueType ~= "number" and valueType ~= "string" and valueType ~= "boolean" then
			return false
		end
		if valueType == "number" and value ~= value then
			-- NaN survives a DataStore write and then poisons every comparison
			-- that reads it back.
			return false
		end
	end
	return true
end

local function read(player: Player): any
	if not store then
		return {}
	end
	local ok, result = pcall(function()
		return store:GetAsync(keyFor(player))
	end)
	if not ok then
		if not warnedUnavailable then
			warnedUnavailable = true
			warn(string.format("[godlike settings] read failed: %s", tostring(result)))
		end
		return {}
	end
	if not acceptable(result) then
		return {}
	end
	return result
end

local function write(player: Player, payload: any): boolean
	if not store then
		return false
	end
	if not acceptable(payload) then
		warn("[godlike settings] refused a save with the wrong shape")
		return false
	end
	local ok, err = pcall(function()
		store:SetAsync(keyFor(player), payload)
	end)
	if not ok then
		warn(string.format("[godlike settings] write failed for %s: %s", player.Name, tostring(err)))
		return false
	end
	return true
end

function SettingsServer.Init(_self: any, manager: any)
	remotes = manager:get("Remotes")
	--[=[
		YES, EVEN IN STUDIO.

		A place where settings silently do not save is a place where "saving is
		broken" is reported after release. Studio can serve DataStores -- it does
		not always, which is why every call is inside a pcall and a failure is
		one warning rather than a dead boot.
	]=]
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(STORE_NAME)
	end)
	if ok then
		store = result
	else
		warn(string.format("[godlike settings] no DataStore; settings will not persist: %s", tostring(result)))
	end
end

function SettingsServer.Start(_self: any, _manager: any)
	-- The instance is the project's (see `default.project.json` and
	-- `services/Remotes`); this function used to destroy any existing one and
	-- create its own, which is a delete-then-create on a live replication path.
	local created = remotes.fn("GodlikeSaveSettings")
	if not created then
		warn("[godlike settings] no " .. REMOTE_NAME .. " remote; settings will not load or save. Sync the project.")
		return
	end
	remote = created

	created.OnServerInvoke = function(player: Player, payload: any): any
		if payload == nil then
			return read(player)
		end
		return write(player, payload)
	end
end

function SettingsServer.Stop(_self: any, _manager: any)
	if remote then
		-- Cleared, not destroyed: the client may still be holding it.
		remote.OnServerInvoke = nil
		remote = nil
	end
end

function SettingsServer.Debug(_self: any, _manager: any): { [string]: any }
	return {
		store = if store then "available" else "unavailable",
		remote = if remote then "published" else "missing",
	}
end

-- silence the unused import; RunService is kept so a future "save on close"
-- has the hook nearby rather than adding an import to a file already in use.
local _ = RunService

return SettingsServer

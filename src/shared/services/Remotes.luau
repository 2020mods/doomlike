--!strict

--[=[
	THE REMOTE BOUNDARY: EVERY CROSS-SIDE MESSAGE, DECLARED IN ONE PLACE.

	Nine modules used to create their own `RemoteFunction`/`RemoteEvent` in
	`Start`:

	    local remote = a new RemoteFunction
	    remote.Parent = ReplicatedStorage
	    remote.OnServerInvoke = handler

	That works, and it is the wrong shape for a game whose whole failure mode
	has been "something was created in the wrong order". The specific problems,
	in order of how much they cost:

	  1. **The window between `.Parent` and `.OnServerInvoke`.** The instance is
	     replicated the moment it is parented, and a client can find and call it
	     before the handler is attached -- which raises `OnServerInvoke is not a
	     valid member` on the client and looks, from there, like a broken
	     remote rather than a race.
	  2. **Events are worse, and silently.** A client that fires
	     `GodlikeFinishRun` in that window has its event DROPPED -- `FireServer`
	     on an event with no listener succeeds and returns. A finish would
	     vanish with no error anywhere.
	  3. **The client cannot tell "not yet" from "never".** `FindFirstChild`
	     returns nil for both, so both sides end up polling, and a poll is a
	     number chosen by a person: `SettingsService` waited 0.5 s x 60.
	  4. **Destroying the old one is not safe.** Every `Start` began by
	     destroying an existing remote with the same name, which is a
	     delete-then-create on a live replication path -- the one thing that
	     made my own bug last task (`MapService` running on the client) able to
	     break a deploy with no error at all.
	  5. **Two places define the interface.** The instance existed only at
	     runtime, so the project file did not describe it and no check could see
	     whether the client and server agreed on a name.

	WHAT REPLACES IT

	The remotes are declared in `default.project.json`, so Rojo creates them,
	the server's handler lands on an instance that has existed since before the
	first player, and a client `WaitForChild` is a genuine "the server has not
	started yet" -- not a guess. The names live here so a rename is one edit,
	and the structural check compares this list against the project file and
	against every client lookup.

	The server still sets `OnServerInvoke`; that is the handler, not the
	instance. The client still `WaitForChild`s once and caches. Nothing is
	created, nothing is destroyed, nothing is polled.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Remotes = {
	Name = "Remotes",
	Dependencies = {} :: { string },
}

--[=[
	THE NAMES, AND WHAT THEY ARE FOR. `Kind` is checked against the project
	file: a `RemoteFunction` where the client expects an event fails on the
	first call with "attempt to call a Instance value", which is not a sentence
	anyone can act on.
]=]
Remotes.NAMES = {
	{ Name = "GodlikeLoadMap", Kind = "RemoteFunction", Use = "deploy: pick a map, get the spawn" },
	{ Name = "GodlikeRestartMap", Kind = "RemoteFunction", Use = "R: restart the run from the start" },
	{ Name = "GodlikeRestartAt", Kind = "RemoteFunction", Use = "a checkpoint respawn at one point" },
	{ Name = "GodlikeFinishRun", Kind = "RemoteEvent", Use = "report a finish (one-way)" },
	{ Name = "GodlikeSaveSettings", Kind = "RemoteFunction", Use = "load and save one player's settings" },
	{ Name = "GodlikeRoster", Kind = "RemoteFunction", Use = "the Tab page: who is here, what they did" },
}

local folder: Folder? = nil
local cache: { [string]: Instance } = {}

--[=[
	THE FOLDER, FOUND WITHOUT A LOOP.

	`WaitForChild` throws nothing and returns nothing on a timeout, so the
	error has to be written by hand and has to NAME the mistake: a missing
	folder here means the Rojo project was not synced, which is a different
	fix from a module bug.
]=]

---@return Folder?
local function ensureFolder(): Folder?
	if folder and folder.Parent then
		return folder
	end
	local found = ReplicatedStorage:FindFirstChild("GodlikeRemotes")
	if found and found:IsA("Folder") then
		folder = found
		return found
	end
	warn(
		"[godlike remotes] no GodlikeRemotes folder in ReplicatedStorage. "
			.. "It is declared in default.project.json -- sync the project, do not create it by hand"
	)
	return nil
end

--- The remote with this name, or nil and a warning. Cached, because a lookup
--- per finish is a lookup per finish.
---@param name string
---@return Instance?
function Remotes.get(name: string): Instance?
	local hit = cache[name]
	if hit and hit.Parent then
		return hit
	end
	local parent = ensureFolder()
	if not parent then
		return nil
	end
	local found = parent:FindFirstChild(name)
	if not found then
		warn(string.format("[godlike remotes] %s is not in GodlikeRemotes; is the project synced?", name))
		return nil
	end
	cache[name] = found
	return found
end

--- A `RemoteFunction`, or nil. The type check is separate from the presence
--- check so the warning says which of the two is wrong.
---@param name string
---@return RemoteFunction?
function Remotes.fn(name: string): RemoteFunction?
	local found = Remotes.get(name)
	if not found then
		return nil
	end
	if not found:IsA("RemoteFunction") then
		warn(string.format("[godlike remotes] %s is a %s, not a RemoteFunction", name, found.ClassName))
		return nil
	end
	return found
end

--- A `RemoteEvent`, or nil.
---@param name string
---@return RemoteEvent?
function Remotes.event(name: string): RemoteEvent?
	local found = Remotes.get(name)
	if not found then
		return nil
	end
	if not found:IsA("RemoteEvent") then
		warn(string.format("[godlike remotes] %s is a %s, not a RemoteEvent", name, found.ClassName))
		return nil
	end
	return found
end

--[=[
	THE OLD NAMES ARE DELETED, ON THE SERVER ONLY, ONCE.

	Every remote used to be a direct child of `ReplicatedStorage`. A place that
	has been opened since then still has those, outside the folder, and the
	studio copy of this code creates nothing -- so without this, a deploy would
	find the new instance and the old one both answering, and the old one would
	have the handler the OLD module attached. Deleting them is safe because the
	server can recreate nothing from them: the authoritative copy is the one
	the project declares.

	`Remotes.NAMES` is the list, so a name added later is cleaned up by the same
	loop. Client-side this is skipped -- a client cannot destroy a replicated
	instance anyway, and `Remove()` on one is a no-op that costs a round trip.
]=]

local function removeLegacySiblings()
	if not RunService:IsServer() then
		return
	end
	for _, entry in Remotes.NAMES do
		local stray = ReplicatedStorage:FindFirstChild(entry.Name)
		if stray then
			print(string.format("[godlike remotes] removing the old %s outside GodlikeRemotes", entry.Name))
			stray.Parent = nil
		end
	end
end

function Remotes.Start(_self: any, _manager: any)
	-- The folder is declared by the project. If it is not there, every caller
	-- gets one warning from `get` with the fix in it -- a second one here would
	-- be the same sentence twice.
	ensureFolder()
	removeLegacySiblings()
end

function Remotes.Stop(_self: any, _manager: any)
	--[=[
		NONE OF THIS IS OURS TO DESTROY.

		The remotes belong to the project, not to this session: destroying them
		on Stop would be the delete-then-create the module exists to remove,
		and a client that re-syncs would find nothing. Handlers are cleared by
		the services that set them.
	]=]
	table.clear(cache)
	folder = nil
end

function Remotes.Debug(_self: any, _manager: any): { [string]: any }
	local lines = {}
	local parent = ensureFolder()
	for _, entry in Remotes.NAMES do
		local present = parent ~= nil and parent:FindFirstChild(entry.Name) ~= nil
		lines[entry.Name] = if present then entry.Kind else "MISSING"
	end
	return lines
end

return Remotes

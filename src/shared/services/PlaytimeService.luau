--!strict

--[=[
	PLAYTIME.

	Reports how long each player has been in the session, as the
	`PlaytimeSeconds` attribute on the Player. The attribute is the interface:
	nothing else has to know this module exists.

	WHAT CHANGED WHEN IT BECAME A MODULE.

	It used to be a `.server` script that connected to Players at load time and
	started its own loop at the bottom of the file. Two consequences, both bad:

	  * it ran before the rest of the server was ready, so anything that wanted
	    to read playtime had to poll for the attribute to appear;
	  * it could not be stopped, tested, or asked what it was doing -- there was
	    no handle on it at all.

	As a module it declares no dependencies, does its wiring in Init and its
	loop in Start, and reports its own state through Debug(). The manager owns
	the lifetime.
]=]

local Players = game:GetService("Players")

local PlaytimeService = {
	Name = "PlaytimeService",
	Dependencies = {} :: { string },
}

local joinTimes: { [Player]: number } = {}
local connections: { RBXScriptConnection } = {}
local ticking = false

local function add(player: Player)
	joinTimes[player] = os.clock()
	player:SetAttribute("PlaytimeSeconds", 0)
end

local function remove(player: Player)
	joinTimes[player] = nil
end

function PlaytimeService.Init(_self: any, _manager: any)
	for _, player in Players:GetPlayers() do
		add(player)
	end
	table.insert(connections, Players.PlayerAdded:Connect(add))
	table.insert(connections, Players.PlayerRemoving:Connect(remove))
end

function PlaytimeService.Start(_self: any, _manager: any)
	if ticking then
		return
	end
	ticking = true
	task.spawn(function()
		while ticking do
			task.wait(1)
			local now = os.clock()
			for player, joinedAt in joinTimes do
				if player.Parent then
					player:SetAttribute("PlaytimeSeconds", math.max(0, now - joinedAt))
				end
			end
		end
	end)
end

function PlaytimeService.Stop(_self: any, _manager: any)
	ticking = false
	for _, connection in connections do
		connection:Disconnect()
	end
	table.clear(connections)
	table.clear(joinTimes)
end

function PlaytimeService.Debug(_self: any, _manager: any): { [string]: any }
	return {
		tracking = (function()
			local count = 0
			for _ in joinTimes do
				count += 1
			end
			return count
		end)(),
		ticking = ticking,
	}
end

return PlaytimeService

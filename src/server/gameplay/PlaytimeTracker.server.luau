--!strict

--[=[
	Tracks per-player session playtime in seconds on the server and replicates it
	via the "PlaytimeSeconds" attribute on each Player instance.
]=]

local Players = game:GetService("Players")

local joinTimes: { [Player]: number } = {}

local function onPlayerAdded(player: Player)
	joinTimes[player] = os.clock()
	player:SetAttribute("PlaytimeSeconds", 0)
end

local function onPlayerRemoving(player: Player)
	joinTimes[player] = nil
end

Players.PlayerAdded:Connect(onPlayerAdded)
Players.PlayerRemoving:Connect(onPlayerRemoving)

for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end

task.spawn(function()
	while true do
		task.wait(1)
		local now = os.clock()
		for player, joinedAt in joinTimes do
			if player.Parent then
				player:SetAttribute("PlaytimeSeconds", math.max(0, now - joinedAt))
			end
		end
	end
end)

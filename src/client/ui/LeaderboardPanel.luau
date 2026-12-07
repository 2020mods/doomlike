--!strict

--[=[
	Custom leaderboard replacing the default Roblox PlayerList.
	Matches the user's wireframe: dark header ("PLAYER" / "PLAYTIME")
	with white player rows showing username and decimal hours ("X.XX hrs").

	TAB TOGGLES IT, AND IT STARTS CLOSED.

	It used to start open, which is why the first thing a player saw on
	spawning was a list of names over a map they had not looked at yet. A
	leaderboard is something you ASK for; a screen that shows it unasked is a
	screen with a hole in the middle.

	Tab is refused while the settings modal is up -- the panel navigates with
	arrows and Enter, and a list sliding in underneath a modal reads as the
	modal being broken.

	WHY THE CONSTRUCTOR TAKES A PREDICATE RATHER THAN REQUIRING THE SETTINGS
	SERVICE.

	It is a widget: it is constructed by `Overlays` and must not join the
	module graph to ask one question. The predicate is `Settings.isOpen`,
	passed in by the thing that already depends on both.
]=]

local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

export type Leaderboard = {
	SetVisible: (self: Leaderboard, visible: boolean) -> (),
	Destroy: (self: Leaderboard) -> (),
}

type InternalLeaderboard = Leaderboard & {
	_gui: ScreenGui,
	_listFrame: Frame,
	_rows: { [Player]: Frame },
	_visible: boolean,
	_connections: { RBXScriptConnection },
	_playerConnections: { [Player]: RBXScriptConnection },
	_destroyed: boolean,
	_addPlayerRow: (self: InternalLeaderboard, player: Player) -> (),
	_removePlayerRow: (self: InternalLeaderboard, player: Player) -> (),
	_updatePlayerRow: (self: InternalLeaderboard, player: Player) -> (),
}

--[=[
	THE REGISTRY IS THE ONLY WAY TO MAKE A GUI HERE.

	Every screen in this project claims its name first, so a GUI cannot be
	created twice. The failure this prevents: four modules each creating their
	own ScreenGui on every respawn, and the PlayerGui growing 5 -> 9 -> 13.
]=]
--[=[
	UiRegistry IS ADDRESSED BY PATH, NOT BY SIBLING LOOKUP.

	It was `require(script.Parent:WaitForChild("UiRegistry"))`, which is the
	pattern this whole reorganisation removes: the widget does not say "I need
	the UI registry", it says "the registry happens to be my sibling". Move the
	registry -- or hand this widget to a different folder -- and the require
	breaks in a way that looks like a missing file.

	Widgets are factories loaded by the initializer, not managed modules with
	Dependencies, so they cannot ask the manager. The absolute path is the next
	best thing: it is true from anywhere in the tree and it breaks loudly.
]=]
local UiRegistry = require(
	game:GetService("ReplicatedStorage")
		:WaitForChild("Shared")
		:WaitForChild("core")
		:WaitForChild("UiRegistry")
)

local LeaderboardPanel = {}
LeaderboardPanel.__index = LeaderboardPanel

local function formatPlaytimeHours(seconds: number): string
	local hours = math.max(0, seconds) / 3600
	return string.format("%.2f hrs", hours)
end

---@param isBlocked (() -> boolean)? extra gate for Tab, e.g. "a modal is open"
---@return Leaderboard
function LeaderboardPanel.new(isBlocked: (() -> boolean)?): Leaderboard
	-- Disable default Roblox PlayerList (retry briefly in case CoreGui is still initializing).
	task.spawn(function()
		for _ = 1, 10 do
			local ok = pcall(function()
				StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)
			end)
			if ok then
				break
			end
			task.wait(0.25)
		end
	end)

	--[=[
		ONE LEADERBOARD, NOT ONE PER RESPAWN.

		Same contract as every other GUI in the project: the name is claimed, so
		a second construction replaces the first instead of drawing on top of
		it.
	]=]
	local playerGui, gui = UiRegistry.claim("ParkourCustomLeaderboard")
	assert(playerGui and gui, "LeaderboardPanel.new needs a PlayerGui")
	gui.IgnoreGuiInset = false
	gui.DisplayOrder = 50
	-- Closed until asked for. `_visible` is set from the same line below so the
	-- GUI and the flag cannot disagree on the first Tab.
	gui.Enabled = false
	gui.Parent = playerGui

	local container = Instance.new("Frame")
	container.Name = "LeaderboardContainer"
	container.AnchorPoint = Vector2.new(1, 0)
	container.Position = UDim2.new(1, -14, 0, 10)
	container.Size = UDim2.fromOffset(320, 260)
	container.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	container.BackgroundTransparency = 0.2
	container.BorderSizePixel = 0
	container.Parent = gui

	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 12)
	padding.PaddingRight = UDim.new(0, 12)
	padding.PaddingTop = UDim.new(0, 10)
	padding.PaddingBottom = UDim.new(0, 10)
	padding.Parent = container

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 24)
	header.BackgroundTransparency = 1
	header.Parent = container

	local playerHeader = Instance.new("TextLabel")
	playerHeader.Name = "PlayerTitle"
	playerHeader.Size = UDim2.new(0.6, 0, 1, 0)
	playerHeader.BackgroundTransparency = 1
	playerHeader.Font = Enum.Font.GothamBold
	playerHeader.TextSize = 15
	playerHeader.TextColor3 = Color3.fromRGB(255, 255, 255)
	playerHeader.TextXAlignment = Enum.TextXAlignment.Left
	playerHeader.Text = "PLAYER"
	playerHeader.Parent = header

	local playtimeHeader = Instance.new("TextLabel")
	playtimeHeader.Name = "PlaytimeTitle"
	playtimeHeader.Position = UDim2.new(0.6, 0, 0, 0)
	playtimeHeader.Size = UDim2.new(0.4, 0, 1, 0)
	playtimeHeader.BackgroundTransparency = 1
	playtimeHeader.Font = Enum.Font.GothamBold
	playtimeHeader.TextSize = 15
	playtimeHeader.TextColor3 = Color3.fromRGB(255, 255, 255)
	playtimeHeader.TextXAlignment = Enum.TextXAlignment.Right
	playtimeHeader.Text = "PLAYTIME"
	playtimeHeader.Parent = header

	local listFrame = Instance.new("Frame")
	listFrame.Name = "Rows"
	listFrame.Position = UDim2.fromOffset(0, 30)
	listFrame.Size = UDim2.new(1, 0, 1, -30)
	listFrame.BackgroundTransparency = 1
	listFrame.ClipsDescendants = true
	listFrame.Parent = container

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.Name
	layout.Padding = UDim.new(0, 6)
	layout.Parent = listFrame

	local self = (
		setmetatable({
			_gui = gui,
			_listFrame = listFrame,
			_rows = {},
			_visible = false,
			_connections = {},
			_playerConnections = {},
			_destroyed = false,
		}, LeaderboardPanel) :: any
	) :: InternalLeaderboard

	for _, player in Players:GetPlayers() do
		self:_addPlayerRow(player)
	end

	table.insert(
		self._connections,
		Players.PlayerAdded:Connect(function(player: Player)
			self:_addPlayerRow(player)
		end)
	)

	table.insert(
		self._connections,
		Players.PlayerRemoving:Connect(function(player: Player)
			self:_removePlayerRow(player)
		end)
	)

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
				return
			end
			if input.KeyCode ~= Enum.KeyCode.Tab then
				return
			end
			if isBlocked and isBlocked() then
				return
			end
			self:SetVisible(not self._visible)
		end)
	)

	return self
end

function LeaderboardPanel._addPlayerRow(self: InternalLeaderboard, player: Player)
	if self._rows[player] then
		return
	end

	local row = Instance.new("Frame")
	row.Name = player.Name
	row.Size = UDim2.new(1, 0, 0, 28)
	row.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	row.BorderSizePixel = 0
	row.Parent = self._listFrame

	local rowPadding = Instance.new("UIPadding")
	rowPadding.PaddingLeft = UDim.new(0, 8)
	rowPadding.PaddingRight = UDim.new(0, 8)
	rowPadding.Parent = row

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "Username"
	nameLabel.Size = UDim2.new(0.62, 0, 1, 0)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Font = Enum.Font.GothamMedium
	nameLabel.TextSize = 14
	nameLabel.TextColor3 = Color3.fromRGB(0, 0, 0)
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left
	nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
	nameLabel.Text = player.Name
	nameLabel.Parent = row

	local timeLabel = Instance.new("TextLabel")
	timeLabel.Name = "Playtime"
	timeLabel.Position = UDim2.new(0.62, 0, 0, 0)
	timeLabel.Size = UDim2.new(0.38, 0, 1, 0)
	timeLabel.BackgroundTransparency = 1
	timeLabel.Font = Enum.Font.GothamMedium
	timeLabel.TextSize = 14
	timeLabel.TextColor3 = Color3.fromRGB(0, 0, 0)
	timeLabel.TextXAlignment = Enum.TextXAlignment.Right
	timeLabel.Text = "0.00 hrs"
	timeLabel.Parent = row

	self._rows[player] = row
	self:_updatePlayerRow(player)

	self._playerConnections[player] = player
		:GetAttributeChangedSignal("PlaytimeSeconds")
		:Connect(function()
			self:_updatePlayerRow(player)
		end)
end

function LeaderboardPanel._updatePlayerRow(self: InternalLeaderboard, player: Player)
	local row = self._rows[player]
	if not row then
		return
	end

	local timeLabel = row:FindFirstChild("Playtime")
	if timeLabel and timeLabel:IsA("TextLabel") then
		local rawSeconds = player:GetAttribute("PlaytimeSeconds")
		local seconds = if type(rawSeconds) == "number" then rawSeconds else 0
		timeLabel.Text = formatPlaytimeHours(seconds)
	end
end

function LeaderboardPanel._removePlayerRow(self: InternalLeaderboard, player: Player)
	local conn = self._playerConnections[player]
	if conn then
		conn:Disconnect()
		self._playerConnections[player] = nil
	end

	local row = self._rows[player]
	if row then
		row:Destroy()
		self._rows[player] = nil
	end
end

function LeaderboardPanel.SetVisible(self: InternalLeaderboard, visible: boolean)
	self._visible = visible
	self._gui.Enabled = visible
end

function LeaderboardPanel.Destroy(self: InternalLeaderboard)
	if self._destroyed then
		return
	end
	self._destroyed = true

	for _, conn in self._connections do
		conn:Disconnect()
	end
	table.clear(self._connections)

	for player, conn in self._playerConnections do
		conn:Disconnect()
		self._playerConnections[player] = nil
	end
	table.clear(self._rows)

	self._gui:Destroy()
end

return LeaderboardPanel

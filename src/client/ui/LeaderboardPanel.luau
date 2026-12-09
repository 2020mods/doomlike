--!strict

--[=[

	THE ROSTER: EVERY PLAYER, ON A FULL PAGE, ON TAB.

	It used to be a small panel in the top-right corner with a name and a
	playtime. That is a HUD widget, not a list of who is here -- and the brief
	for this screen was the opposite: a full-page table with the facts a server
	browser shows, and with what the player DID written on it.

	FIVE COLUMNS, EACH A QUESTION.

	  PLAYER    who is here. The local player is marked, because a list you
	            are not sure you are on is a list you distrust.
	  TIME      how long they have been in the session, hours and minutes.
	  MAP       where they are now -- "menu" is a fact too, and a lobby of
	            people deciding what to run next should look like one.
	  FINISHES  how many runs they have completed here.
	  BEST      their best time, and the map it was set on. One number is
	            meaningless without the map beside it: 12.40 is excellent on a
	            long map and impossible on a short one.

	THE LOCAL PLAYER'S ROW ALSO SHOWS THE RUN IN PROGRESS.

	Stage, respawns and rank come from the client's own run -- the clock and
	the fall test live there. So the row is merged, not fetched, and the extra
	line under the table says which part of the row is a claim.

	WHY THE WHOLE PAGE, AND WHY THE MOUSE IS RELEASED.

	A full-page table with a released cursor is how a server browser reads, and
	a player pressing Tab mid-run wants to READ, not to aim. The camera keeps
	its yaw and the mouse goes back to the centre on close, so it costs nothing.

	WHY THE LIST IS REDRAWN RATHER THAN PATCHED.

	A roster changes on join, leave, a finish, and a map change, and every one
	of those is an event that arrives anyway. Patching one cell at a time means
	two code paths draw the same table, and the incremental one is the one
	nobody looks at. The list is small; it is rebuilt from one snapshot.

]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))

export type Leaderboard = {
	SetVisible: (self: Leaderboard, visible: boolean) -> (),
	IsVisible: (self: Leaderboard) -> boolean,
	Refresh: (self: Leaderboard) -> (),
	Destroy: (self: Leaderboard) -> (),
}

type InternalLeaderboard = Leaderboard & {
	_gui: ScreenGui,
	_rows: Frame,
	_summary: TextLabel,
	_empty: TextLabel,
	_visible: boolean,
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
	-- Returns the client's own run summary for its row, or nil.
	_ownRun: (() -> { [string]: any }?)?,
}

local LeaderboardPanel = {}
LeaderboardPanel.__index = LeaderboardPanel

--[=[
	THE ROSTER IS THE SAME SHEET AS EVERY OTHER PAGE.

	The previous version was a black wash over the whole screen with big white
	type -- a scoreboard from a walkthrough video, not the reference. CS 1.6's
	scoreboard is a grey panel with a title bar, a header row and ochre numbers,
	and it covers the middle of the screen rather than all of it: the game keeps
	running behind it and the player can still see where they are.

	Two colours, the same two as the HUD: ochre for what is being measured, the
	sheet's grey underneath.
]=]
local FONT = UiTheme.font(UiTheme.Font)
local INK = UiTheme.color(UiTheme.Palette.Ink)
local INK_DIM = UiTheme.color(UiTheme.Palette.InkDim)
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local SHEET = UiTheme.color(UiTheme.Palette.MenuSheet)
local BEVEL_DARK = UiTheme.color(UiTheme.Palette.MenuBevel)
local BEVEL_LIGHT = UiTheme.color(UiTheme.Palette.BevelLight)

-- Column x positions and widths, as fractions of the table. Five columns, and
-- the numbers are the ones that make the longest realistic cell fit: a 20
-- character name, "MAP01", "999", "MAP01 12.40".
local COLUMNS = {
	{ key = "PLAYER", x = 0.0, w = 0.34, align = Enum.TextXAlignment.Left },
	{ key = "TIME", x = 0.34, w = 0.14, align = Enum.TextXAlignment.Right },
	{ key = "MAP", x = 0.48, w = 0.14, align = Enum.TextXAlignment.Right },
	{ key = "FINISHES", x = 0.62, w = 0.14, align = Enum.TextXAlignment.Right },
	{ key = "BEST", x = 0.76, w = 0.24, align = Enum.TextXAlignment.Right },
}

--- "2:14" -- hours and minutes. Seconds in a session list are noise; the
--- difference between 2:14 and 2:15 is not a fact anyone is looking for.
---@param seconds number
---@return string
local function formatSession(seconds: number): string
	local total = math.max(0, math.floor(seconds))
	local hours = math.floor(total / 3600)
	local minutes = math.floor((total % 3600) / 60)
	if hours > 0 then
		return string.format("%d:%02d", hours, minutes)
	end
	return string.format("%dm", minutes)
end

--- "12.40" -- hundredths, the way every timed run in this project prints.
---@param seconds number
---@return string
local function formatSeconds(seconds: number): string
	local minutes = math.floor(seconds / 60)
	local rest = seconds - minutes * 60
	if minutes > 0 then
		return string.format("%d:%05.2f", minutes, rest)
	end
	return string.format("%.2f", rest)
end

---@param parent Instance
---@param x number
---@param w number
---@param align Enum.TextXAlignment
---@param y number
---@param height number
---@param size number
---@param transparency number
---@return TextLabel
local function cell(parent: Instance, x: number, w: number, align: Enum.TextXAlignment, y: number, height: number, size: number, transparency: number): TextLabel
	local label = Instance.new("TextLabel")
	label.Position = UDim2.new(x, 0, 0, y)
	label.Size = UDim2.new(w, 0, 0, height)
	label.BackgroundTransparency = 1
	label.Font = FONT
	label.TextSize = size
	label.TextColor3 = INK
	label.TextTransparency = transparency
	label.TextXAlignment = align
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.TextTruncate = Enum.TextTruncate.AtEnd
	label.Text = ""
	label.Parent = parent
	return label
end

---@param isBlocked (() -> boolean)? extra gate for Tab, e.g. "a modal is open"
---@param ownRun (() -> { [string]: any }?)?
---@return Leaderboard
function LeaderboardPanel.new(isBlocked: (() -> boolean)?, ownRun: (() -> { [string]: any }?)?): Leaderboard
	-- The stock PlayerList is not the roster and it also steals Tab. Off, and
	-- retried because CoreGui is not always ready on the first frame.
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

	local playerGui, gui = UiRegistry.claim("ParkourRoster")
	assert(playerGui and gui, "LeaderboardPanel.new needs a PlayerGui")
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 60
	gui.Enabled = false
	gui.Parent = playerGui

	--[=[
		A PANEL IN THE MIDDLE OF THE SCREEN, NOT A FULL-PAGE WASH.

		The roster is read while the game is paused behind it, and the
		reference keeps the world visible around the panel -- the sheet has a
		margin and a bevel, so it reads as an object laid over the game rather
		than as a second screen. Opaque, because white text on a 12% wash over
		a bright sky is the readability problem this whole redesign exists to
		fix.
	]=]
	local sheet = Instance.new("Frame")
	sheet.Name = "Sheet"
	sheet.AnchorPoint = Vector2.new(0.5, 0.5)
	sheet.Position = UDim2.fromScale(0.5, 0.5)
	sheet.Size = UDim2.fromScale(0.84, 0.82)
	sheet.BackgroundColor3 = SHEET
	sheet.BackgroundTransparency = 0
	sheet.BorderSizePixel = 0
	sheet.Parent = gui

	-- The bevel, drawn inside the sheet's bounds.
	local bevelWidth = UiTheme.BevelWidth
	for _, spec in
		{
			{ name = "BevelTop", pos = UDim2.fromScale(0, 0), size = UDim2.new(1, 0, 0, bevelWidth), colour = BEVEL_LIGHT },
			{ name = "BevelLeft", pos = UDim2.fromScale(0, 0), size = UDim2.new(0, bevelWidth, 1, 0), colour = BEVEL_LIGHT },
			{ name = "BevelBottom", pos = UDim2.fromScale(0, 1), size = UDim2.new(1, 0, 0, bevelWidth), colour = BEVEL_DARK },
			{ name = "BevelRight", pos = UDim2.fromScale(1, 0), size = UDim2.new(0, bevelWidth, 1, 0), colour = BEVEL_DARK },
		}
	do
		local line = Instance.new("Frame")
		line.Name = spec.name
		line.Position = spec.pos
		line.Size = spec.size
		line.BackgroundColor3 = spec.colour
		line.BorderSizePixel = 0
		line.Parent = sheet
	end

	local titleBar = Instance.new("Frame")
	titleBar.Name = "TitleBar"
	titleBar.Position = UDim2.fromOffset(bevelWidth, bevelWidth)
	titleBar.Size = UDim2.new(1, -bevelWidth * 2, 0, UiTheme.TitleBarHeight)
	titleBar.BackgroundColor3 = BEVEL_DARK
	titleBar.BorderSizePixel = 0
	titleBar.Parent = sheet

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Position = UDim2.fromOffset(10, 0)
	title.Size = UDim2.new(1, -20, 1, 0)
	title.BackgroundTransparency = 1
	title.Font = UiTheme.font(UiTheme.FontBold)
	title.TextSize = UiTheme.PageTextSize
	title.TextColor3 = INK
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextYAlignment = Enum.TextYAlignment.Center
	title.Text = "PLAYERS"
	title.Parent = titleBar

	local grid = Instance.new("Frame")
	grid.Name = "Table"
	grid.Position = UDim2.new(0.05, 0, 0, bevelWidth + UiTheme.TitleBarHeight + 26)
	grid.Size = UDim2.new(0.90, 0, 1, -(bevelWidth + UiTheme.TitleBarHeight + 26) - 70)
	grid.BackgroundTransparency = 1
	grid.Parent = sheet

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 30)
	header.BackgroundTransparency = 1
	header.Parent = grid
	for _, column in COLUMNS do
		local label = cell(header, column.x, column.w, column.align, 0, 26, 14, 0.0)
		label.Name = column.key
		label.Text = column.key
		-- Ochre, because the header names what is being measured and every
		-- measured column in the reference is ochre.
		label.TextColor3 = ORANGE
		label.Font = UiTheme.font(UiTheme.HudFont)
	end

	local rule = Instance.new("Frame")
	rule.Name = "Rule"
	rule.Position = UDim2.fromOffset(0, 32)
	rule.Size = UDim2.new(1, 0, 0, 1)
	rule.BackgroundColor3 = ORANGE
	rule.BackgroundTransparency = 0.75
	rule.BorderSizePixel = 0
	rule.Parent = grid

	local rows = Instance.new("Frame")
	rows.Name = "Rows"
	rows.Position = UDim2.fromOffset(0, 44)
	rows.Size = UDim2.new(1, 0, 1, -44)
	rows.BackgroundTransparency = 1
	rows.ClipsDescendants = true
	rows.Parent = grid

	local empty = cell(rows, 0, 1, Enum.TextXAlignment.Left, 40, 28, 18, 0.4)
	empty.Name = "Empty"
	empty.Text = "NOBODY ELSE IS HERE YET"

	local summary = cell(sheet, 0.08, 0.84, Enum.TextXAlignment.Left, 0, 20, 16, 0.45)
	summary.Name = "Summary"
	summary.TextYAlignment = Enum.TextYAlignment.Bottom
	summary.Position = UDim2.new(0.08, 0, 1, -56)

	local hint = cell(sheet, 0.08, 0.84, Enum.TextXAlignment.Left, 0, 16, 14, 0.6)
	hint.Name = "Hint"
	hint.Text = "TAB -- CLOSE"

	local self = (setmetatable({
		_gui = gui,
		_rows = rows,
		_summary = summary,
		_empty = empty,
		_visible = false,
		_connections = {},
		_destroyed = false,
		_ownRun = ownRun,
	}, LeaderboardPanel) :: any) :: InternalLeaderboard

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

	-- Joins and leaves change the table even while it is open, so the cheapest
	-- correct answer is to ask again.
	for _, signal in { Players.PlayerAdded, Players.PlayerRemoving } do
		table.insert(
			self._connections,
			signal:Connect(function()
				if self._visible then
					self:Refresh()
				end
			end)
		)
	end

	return self
end

--- Ask the server for a snapshot and draw it. Rebuilds the rows from scratch.
function LeaderboardPanel.Refresh(self: InternalLeaderboard)
	local remote = ReplicatedStorage:FindFirstChild("GodlikeRemotes")
		and ReplicatedStorage.GodlikeRemotes:FindFirstChild("GodlikeRoster")
	if not (remote and remote:IsA("RemoteFunction")) then
		self._summary.Text = "ROSTER UNAVAILABLE -- THE PROJECT IS NOT SYNCED (NO GODLIKEROSTER)"
		return
	end

	local own = if self._ownRun then self._ownRun() else nil
	local ok, rows = pcall(function()
		return remote:InvokeServer(own)
	end)
	if not ok then
		--[=[
			THE ONE WINDOW THAT IS LEFT, NAMED.

			The instance exists before the server starts, by design; its
			handler does not. A Tab pressed in that window raises
			"OnServerInvoke is not a valid member", which is true and useless.
			So the message says which of the two this is -- and the next Tab
			press retries, because the whole refresh is one call.
		]=]
		self._summary.Text = "THE SERVER IS STILL STARTING -- PRESS TAB AGAIN IN A MOMENT"
		return
	end
	if type(rows) ~= "table" then
		self._summary.Text = "ROSTER FAILED: the server answered with " .. typeof(rows)
		return
	end

	for _, child in self._rows:GetChildren() do
		if child:IsA("Frame") and child.Name == "Row" then
			child:Destroy()
		end
	end

	local height = 34
	for index, row in rows do
		if type(row) ~= "table" then
			continue
		end
		local frame = Instance.new("Frame")
		frame.Name = "Row"
		frame.Position = UDim2.fromOffset(0, (index - 1) * height)
		frame.Size = UDim2.new(1, 0, 0, height)
		frame.BackgroundTransparency = 1
		frame.Parent = self._rows

		-- The local player's row is a white slab with black text, the same
		-- grammar as a selected map in the menu: "this one is you".
		local mine = row.IsMe == true
		if mine then
			local slab = Instance.new("Frame")
			slab.Name = "Slab"
			slab.Size = UDim2.fromScale(1, 1)
			slab.BackgroundColor3 = UiTheme.color(UiTheme.Palette.Slab)
			slab.BorderSizePixel = 0
			slab.Parent = frame
			slab.ZIndex = 1
		end

		local textColor = if mine then UiTheme.color(UiTheme.Palette.SlabInk) else INK
		local values = {
			PLAYER = (if mine then "> " else "") .. tostring(row.Name),
			TIME = formatSession(tonumber(row.PlaytimeSeconds) or 0),
			MAP = tostring(row.Map or "menu"),
			FINISHES = string.format("%d", tonumber(row.Finishes) or 0),
			BEST = if row.BestSeconds then
				string.format("%s %s", tostring(row.BestMap), formatSeconds(row.BestSeconds))
			else
				"--",
		}
		for _, column in COLUMNS do
			local label = cell(frame, column.x, column.w, column.align, 0, height, 19, 0)
			label.TextColor3 = textColor
			label.ZIndex = 2
			label.Text = values[column.key]
		end
	end

	self._empty.Visible = #rows == 0

	-- The summary line says how much of the row is the client's own claim.
	local me = Players.LocalPlayer
	local ownRun = own or {}
	local parts = { string.format("%d PLAYER%s", #rows, if #rows == 1 then "" else "S") }
	if ownRun.Stage then
		table.insert(parts, string.format("STAGE %s", tostring(ownRun.Stage)))
	end
	if type(ownRun.Respawns) == "number" then
		table.insert(parts, string.format("%d RESPAWN%s", ownRun.Respawns, if ownRun.Respawns == 1 then "" else "S"))
	end
	if ownRun.Ranked == true then
		table.insert(parts, "RANKED")
	elseif ownRun.Ranked == false then
		table.insert(parts, "UNRANKED")
	end
	if me then
		table.insert(parts, "YOU ARE " .. me.Name)
	end
	self._summary.Text = table.concat(parts, "   ")
end

function LeaderboardPanel.SetVisible(self: InternalLeaderboard, visible: boolean)
	self._visible = visible
	self._gui.Enabled = visible
	-- Releasing the mouse is what makes a full-page table readable: while
	-- playing, the cursor is locked to the centre and cannot point at a row.
	UserInputService.MouseBehavior = if visible then Enum.MouseBehavior.Default else Enum.MouseBehavior.LockCenter
	UserInputService.MouseIconEnabled = visible
	if visible then
		self:Refresh()
	end
end

function LeaderboardPanel.IsVisible(self: InternalLeaderboard): boolean
	return self._visible
end

function LeaderboardPanel.Destroy(self: InternalLeaderboard)
	if self._destroyed then
		return
	end
	self._destroyed = true
	for _, connection in self._connections do
		connection:Disconnect()
	end
	table.clear(self._connections)
	self._gui:Destroy()
end

return LeaderboardPanel

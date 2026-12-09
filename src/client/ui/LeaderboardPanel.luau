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
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))

export type Leaderboard = {
	SetVisible: (self: Leaderboard, visible: boolean) -> (),
	IsVisible: (self: Leaderboard) -> boolean,
	Refresh: (self: Leaderboard) -> (),
	Destroy: (self: Leaderboard) -> (),
}

type InternalLeaderboard = Leaderboard & {
	_gui: ScreenGui,
	_rows: Frame,
	_team: TextLabel,
	_subtitle: TextLabel,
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
local MONO = UiTheme.font(UiTheme.HudFont)
local INK = UiTheme.color(UiTheme.Palette.Ink)
local INK_BRIGHT = UiTheme.color(UiTheme.Palette.InkBright)
local INK_DIM = UiTheme.color(UiTheme.Palette.InkDim)
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local SHEET = UiTheme.color(UiTheme.Palette.MenuSheet)
local TITLE_BAR = UiTheme.color(UiTheme.Palette.MenuTitleBar)
local BEVEL_DARK = UiTheme.color(UiTheme.Palette.BevelDark)
local BEVEL_LIGHT = UiTheme.color(UiTheme.Palette.BevelLight)
local TEAM_T = UiTheme.color(UiTheme.Palette.TeamT)
local TEAM_CT = UiTheme.color(UiTheme.Palette.TeamCT)
local TEAM_SPEC = UiTheme.color(UiTheme.Palette.TeamSpec)
local SELECTION = UiTheme.color(UiTheme.Palette.Selection)
local SELECTION_INK = UiTheme.color(UiTheme.Palette.SelectionInk)

--[=[
	THE COLUMNS ARE THE REFERENCE'S, IN THE REFERENCE'S ORDER.

	A CS 1.6 scoreboard is `Player   Score   Deaths   Ping`, and in the
	Russian build the numbers sit right-aligned in a block at the right. The
	previous version of this screen was a server browser -- PLAYER, TIME, MAP,
	FINISHES, BEST -- which is a different product. A parkour scoreboard's
	"score" is the run: the best time, and how many falls it cost.

	The last column is wider than the others because it carries the one cell
	that is two facts (`MAP01 12.40`).
]=]
local COLUMNS = {
	{ key = "PLAYER", x = 0.0, w = 0.30, align = Enum.TextXAlignment.Left },
	{ key = "BEST", x = 0.30, w = 0.17, align = Enum.TextXAlignment.Right },
	{ key = "MAP", x = 0.47, w = 0.15, align = Enum.TextXAlignment.Right },
	{ key = "FINISHES", x = 0.62, w = 0.13, align = Enum.TextXAlignment.Right },
	{ key = "TIME", x = 0.75, w = 0.12, align = Enum.TextXAlignment.Right },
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
		A TRANSLUCENT PANEL IN THE MIDDLE OF THE SCREEN.

		The reference's scoreboard is the world seen THROUGH it: 60 percent of
		a dark sheet with a one-pixel light rule, and the map visible behind.
		An opaque 84 percent-of-the-screen box was the same mistake as the
		main menu -- it turned a HUD overlay into a second application.

		The sheet is 30 px of row per player, so its height is computed from
		the roster's size rather than fixed. A fixed 82 percent sheet with two
		players in it was mostly empty dark.
	]=]
	local sheet = Instance.new("Frame")
	sheet.Name = "Sheet"
	sheet.AnchorPoint = Vector2.new(0.5, 0.5)
	sheet.Position = UDim2.fromScale(0.5, 0.5)
	-- A fixed size on the design screen, like every window: the canvas
	-- scales it with its type. As a fraction of the window it grew with the
	-- monitor while its 12 px rows did not.
	sheet.Size = UDim2.fromOffset(UiTheme.RosterWidth, UiTheme.RosterHeight)
	sheet.BackgroundColor3 = SHEET
	sheet.BackgroundTransparency = 0.4
	sheet.BorderSizePixel = 0
	sheet.Parent = UiRegistry.canvas(gui)

	-- The edge: one pixel of light on the top and left and one of dark on the
	-- bottom and right. In the screenshot the frame is a single light line,
	-- which is what the light half of this pair reads as against the world.
	local edges = Vgui.edges(UiTheme.BevelWidth)
	for _, spec in
		{
			{ name = "BevelTop", edge = edges.top, colour = BEVEL_LIGHT },
			{ name = "BevelLeft", edge = edges.left, colour = BEVEL_LIGHT },
			{ name = "BevelBottom", edge = edges.bottom, colour = BEVEL_DARK },
			{ name = "BevelRight", edge = edges.right, colour = BEVEL_DARK },
		}
	do
		local line = Instance.new("Frame")
		line.Name = spec.name
		line.Position = spec.edge.Position
		line.Size = spec.edge.Size
		line.BackgroundColor3 = spec.colour
		line.BorderSizePixel = 0
		line.Parent = sheet
	end

	--[=[
		THE TITLE IS THE SERVER'S NAME, AS IN THE SCREENSHOT.

		"Counter-Strike" in the reference is the name of the thing you are
		looking at, in ochre, on the sheet's own body -- there is no title bar
		on a scoreboard. The map and the player count are on the same line,
		right-aligned, because both are facts about the match rather than part
		of its name.
	]=]
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Position = UDim2.fromOffset(8, 4)
	title.Size = UDim2.new(1, -16, 0, UiTheme.HeaderTextSize + 4)
	title.BackgroundTransparency = 1
	title.Font = MONO
	title.TextSize = UiTheme.HeaderTextSize
	title.TextColor3 = ORANGE
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextYAlignment = Enum.TextYAlignment.Center
	title.Text = "PARKOUR TEST PLACE"
	title.Parent = sheet

	local subtitle = Instance.new("TextLabel")
	subtitle.Name = "Subtitle"
	subtitle.AnchorPoint = Vector2.new(1, 0)
	subtitle.Position = UDim2.new(1, -8, 0, 4)
	subtitle.Size = UDim2.new(0, 220, 0, UiTheme.HeaderTextSize + 4)
	subtitle.BackgroundTransparency = 1
	subtitle.Font = MONO
	subtitle.TextSize = UiTheme.HeaderTextSize
	subtitle.TextColor3 = INK_DIM
	subtitle.TextXAlignment = Enum.TextXAlignment.Right
	subtitle.TextYAlignment = Enum.TextYAlignment.Center
	subtitle.Text = "MAP01"
	subtitle.Parent = sheet

	local top = 4 + UiTheme.HeaderTextSize + 6

	--[=[
		THE TEAM HEADING, AS THE REFERENCE HAS ONE.

		A CS 1.6 scoreboard groups its rows under a team name in the team's
		colour with the team's player count beside it. This game has one team,
		so the heading is the game's own name and the count is the roster's
		size -- the same object, with the one fact this game actually has.

		The colour is the red team's, because it is the one heading a player in
		the reference reads first and because a second gold line would compete
		with the column headers for the eye.
	]=]
	local teamHeading = Instance.new("TextLabel")
	teamHeading.Name = "TeamHeading"
	teamHeading.Position = UDim2.new(0, 8, 0, top)
	teamHeading.Size = UDim2.new(1, -16, 0, UiTheme.PanelRowHeight)
	teamHeading.BackgroundTransparency = 1
	teamHeading.Font = MONO
	teamHeading.TextSize = UiTheme.PanelTextSize
	teamHeading.TextColor3 = TEAM_T
	teamHeading.TextXAlignment = Enum.TextXAlignment.Left
	teamHeading.TextYAlignment = Enum.TextYAlignment.Center
	teamHeading.Text = "Parkour"
	teamHeading.Parent = sheet

	local gridTop = top + UiTheme.PanelRowHeight

	local grid = Instance.new("Frame")
	grid.Name = "Table"
	grid.Position = UDim2.fromOffset(4, gridTop)
	grid.Size = UDim2.new(1, -8, 1, -gridTop - 26)
	grid.BackgroundTransparency = 1
	grid.Parent = sheet

	--[=[
		THE HEADER ROW: THE COLUMN NAMES, IN OCHRE.

		The reference's header is the only ochre text above the fold, and it is
		right where the eye looks for it -- over the numbers, not over the
		names. Sizes here are the theme's, because a scoreboard's type is the
		same 11 to 12 px as everything else.
	]=]
	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, UiTheme.PanelRowHeight)
	header.BackgroundTransparency = 1
	header.Parent = grid
	for _, column in COLUMNS do
		local label = cell(header, column.x, column.w, column.align, 0, UiTheme.PanelRowHeight, UiTheme.HeaderTextSize, 0.0)
		label.Name = column.key
		label.Text = column.key
		label.TextColor3 = ORANGE
		label.Font = MONO
	end

	local rule = Instance.new("Frame")
	rule.Name = "Rule"
	rule.Position = UDim2.fromOffset(0, UiTheme.PanelRowHeight)
	rule.Size = UDim2.new(1, 0, 0, 1)
	rule.BackgroundColor3 = BEVEL_LIGHT
	rule.BackgroundTransparency = 0.45
	rule.BorderSizePixel = 0
	rule.Parent = grid

	local rows = Instance.new("Frame")
	rows.Name = "Rows"
	rows.Position = UDim2.fromOffset(0, UiTheme.PanelRowHeight + 2)
	rows.Size = UDim2.new(1, 0, 1, -(UiTheme.PanelRowHeight + 2))
	rows.BackgroundTransparency = 1
	rows.ClipsDescendants = true
	rows.Parent = grid

	local empty = cell(rows, 0, 1, Enum.TextXAlignment.Left, 4, UiTheme.PanelRowHeight, UiTheme.PanelTextSize, 0.4)
	empty.Name = "Empty"
	empty.Text = "NOBODY ELSE IS HERE YET"

	local summary = cell(sheet, 0, 1, Enum.TextXAlignment.Left, 0, 12, UiTheme.FooterSize, 0.35)
	summary.Name = "Summary"
	summary.TextYAlignment = Enum.TextYAlignment.Bottom
	summary.Position = UDim2.new(0, 8, 1, -16)
	summary.Size = UDim2.new(1, -16, 0, 12)
	summary.Font = MONO

	local hint = cell(sheet, 0, 1, Enum.TextXAlignment.Right, 0, 12, UiTheme.FooterSize, 0.5)
	hint.Name = "Hint"
	hint.Position = UDim2.new(0, 8, 1, -16)
	hint.Size = UDim2.new(1, -16, 0, 12)
	hint.Text = "TAB -- CLOSE"
	hint.Font = MONO

	local self = (setmetatable({
		_gui = gui,
		_rows = rows,
		_team = teamHeading,
		_subtitle = subtitle,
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

	--[=[
		ROWS ARE 13 PX OF TYPE ON A 17 PX STRIDE.

		The reference's rows are tight -- a scoreboard of nine players is nine
		short lines, not nine cards. The previous version used a 34 px stride
		with 19 px type, which is a server browser's list, and it is why the
		panel had to be 82 percent of the screen tall.

		The local player's row is the one filled row, in the scheme's gold, so
		"this one is you" is the same visual fact as "this one is selected" in
		the map list.
	]=]
	local height = UiTheme.PanelRowHeight
	local fontSize = UiTheme.PanelTextSize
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

		local mine = row.IsMe == true
		if mine then
			local slab = Instance.new("Frame")
			slab.Name = "Slab"
			slab.Size = UDim2.fromScale(1, 1)
			slab.BackgroundColor3 = SELECTION
			slab.BorderSizePixel = 0
			slab.Parent = frame
			slab.ZIndex = 1
		end

		local textColor = if mine then SELECTION_INK else INK_BRIGHT
		local values = {
			PLAYER = (if mine then "> " else "  ") .. tostring(row.Name),
			BEST = if row.BestSeconds then formatSeconds(row.BestSeconds) else "--",
			MAP = if row.BestMap then tostring(row.BestMap) else tostring(row.Map or "--"),
			FINISHES = string.format("%d", tonumber(row.Finishes) or 0),
			TIME = formatSession(tonumber(row.PlaytimeSeconds) or 0),
		}
		for _, column in COLUMNS do
			local label = cell(frame, column.x, column.w, column.align, 0, height, fontSize, 0)
			label.Font = MONO
			label.TextColor3 = textColor
			label.ZIndex = 2
			label.Text = values[column.key]
		end
	end

	self._empty.Visible = #rows == 0

	--[=[
		THE HEADING CARRIES THE COUNT, AS THE REFERENCE'S TEAM ROW DOES.

		It is set here rather than at construction because the roster's size is
		only known after the server answers, and a count that is written once at
		boot is a count that is wrong for the rest of the session.
	]=]
	self._team.Text = string.format("Parkour  --  %d player%s", #rows, if #rows == 1 then "" else "s")

	-- The map is whichever map the roster is mostly on; with one map in the
	-- place that is MAP01, and with none loaded it says so.
	local mapId = nil
	for _, row in rows do
		if type(row) == "table" and type(row.Map) == "string" and row.Map ~= "menu" then
			mapId = row.Map
			break
		end
	end
	self._subtitle.Text = tostring(mapId or "MENU")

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

--!strict

--[=[

	THE MAIN MENU -- a small VGUI window, not a page.

	WHAT THE SCREENSHOT THAT WAS REJECTED SHOWED.

	A pale grey sheet covering 86% of the width and 88% of the height, with a
	64 px white heading across the top, one 30 px row under it, a hint line, and
	a blank white square in the corner. It was called "the CS 1.6 menu" and it
	was the opposite of one: the reference window is about a third of the
	screen, its heading is 13 px, its items are 12 px, and it has a title bar
	with a close button on it.

	So this file is now a WINDOW:

	    +---------------------------------------------+
	    | PARKOUR TEST PLACE                    [ X ] |  <- 16 px title bar
	    +---------------------------------------------+
	    | Server:  PARKOUR TEST PLACE                 |  <- 12 px, warm paper
	    |---------------------------------------------|
	    | MAP01  entryway                             |  <- a list, gold when
	    | MAP02  ...                                  |     selected
	    | ...                                         |
	    |---------------------------------------------|
	    | ENTER  START     UP DOWN  SELECT            |
	    +---------------------------------------------+

	A COMPUTED HEIGHT, BECAUSE THE LIST IS THE WINDOW.

	The rejected sheet was a fixed fraction of the screen with one row in it.
	A window has no business being taller than what it contains, and the number
	of maps is not known here -- `MapDefs` decides it. `Vgui.windowHeight` takes
	the row count and returns the height, and the window is re-sized every time
	the list is rebuilt. One map gives a short window; twelve give a tall one.

	WHY THE LIST IS STILL REBUILT RATHER THAN CACHED.

	Workspace is live. A folder added by a teammate while the menu is open is a
	map, and the menu must show it. Rebuilding is one scan and a handful of
	Frames, and it happens when the list can have changed -- on open, and when
	the registry says the world moved.

	WHY THERE IS NO PICTURE.

	The rejected design reserved a white square "for a map preview". A white
	square is an unfinished asset, and a placeholder for a picture that does
	not exist is a placeholder that ships. The window has type, a rule and a
	button, which is everything the reference has.

]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local shared = ReplicatedStorage:WaitForChild("Shared")
local MapDefs = require(shared:WaitForChild("maps"):WaitForChild("MapDefs"))

--[=[
	THE REGISTRY IS ADDRESSED BY PATH, NOT BY SIBLING LOOKUP.

	Widgets are factories loaded by the initializer rather than managed
	modules, so they cannot ask the manager for one another. An absolute path
	is true from anywhere in the tree and breaks loudly if the registry moves;
	`script.Parent` would have said "the registry happens to be my sibling".
]=]
local Core = shared:WaitForChild("core")
local GameMode = require(Core:WaitForChild("GameMode"))
local UiRegistry = require(Core:WaitForChild("UiRegistry"))

--[=[
	THE LOOK IS NOT DECIDED HERE.

	`UiTheme` holds the palette, the faces and the row metrics; `Vgui` holds the
	arithmetic of a window -- its bevel, its title bar, its close button. A
	widget that computes its own bevel is a widget that can be one pixel out in
	a file nobody diffs against its neighbours.
]=]
local UiTheme = require(shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(shared:WaitForChild("config"):WaitForChild("Vgui"))

local FONT = UiTheme.font(UiTheme.Font)
local FONT_BOLD = UiTheme.font(UiTheme.FontBold)
local MONO = UiTheme.font(UiTheme.HudFont)

local PALETTE = UiTheme.Palette
local SHEET = UiTheme.color(PALETTE.MenuSheet)
local TITLE_BAR = UiTheme.color(PALETTE.MenuTitleBar)
local BEVEL_LIGHT = UiTheme.color(PALETTE.BevelLight)
local BEVEL_DARK = UiTheme.color(PALETTE.BevelDark)
local TEXT = UiTheme.color(PALETTE.Ink)
local TEXT_DIM = UiTheme.color(PALETTE.InkDim)
local HOVER = UiTheme.color(PALETTE.InkBright)

-- One item's width, and the window's width. Both are pixels rather than
-- fractions: a menu is a fixed-size object at any resolution, the way the
-- reference's is, and a width that grows with the window is a width that
-- changes the line length of every row.
local MENU_WIDTH = 328
local HEADER_TOP = UiTheme.TitleBarHeight + UiTheme.BevelWidth * 2 + 6
local HEADER_LINE = 14
local RULE_TOP = HEADER_TOP + HEADER_LINE + 3
local LIST_TOP = RULE_TOP + 6
local LIST_BOTTOM = 8
local FOOTER_LINE = 13
local MIN_HEIGHT = 132

--[=[
	A MAP'S ROW TEXT.

	The id is always shown, because it is the thing that has to match a folder
	name. The title is appended only when it is different -- a map with no Title
	value is named MAP03, and printing "MAP03   MAP03" is noise.
]=]
---@param map any
---@return string
local function rowText(map: any): string
	if map.Name == map.Id then
		return map.Id
	end
	return string.format("%s  %s", map.Id, map.Name)
end

export type MainMenu = {
	Show: (self: MainMenu) -> (),
	Hide: (self: MainMenu) -> (),
	IsVisible: (self: MainMenu) -> boolean,
	Refresh: (self: MainMenu) -> (),
	SetOnDeploy: (self: MainMenu, callback: (mapId: string, mode: string) -> ()) -> (),
	SetStatus: (self: MainMenu, text: string) -> (),
	Destroy: (self: MainMenu) -> (),
}

type InternalMainMenu = MainMenu & {
	_gui: ScreenGui,
	_window: Frame,
	_list: Frame,
	_status: TextLabel,
	_hint: TextLabel,
	_rows: { TextLabel },
	_slabs: { Frame },
	_buttons: { TextButton },
	_selected: number,
	_mapIds: { string },
	_onDeploy: ((mapId: string, mode: string) -> ())?,
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
	_build: (self: InternalMainMenu) -> (),
	_select: (self: InternalMainMenu, index: number) -> (),
	_deploy: (self: InternalMainMenu) -> (),
	_resize: (self: InternalMainMenu, rows: number) -> (),
}

local MainMenu = {}
MainMenu.__index = MainMenu

--[=[
	A ONE-PIXEL BEVEL, DRAWN ON THE WINDOW'S OWN EDGE.

	Light on the top and left, dark on the bottom and right -- the only depth
	cue in the interface, and the reason a VGUI window has an edge at all. It
	is one pixel because the reference's is: a two-pixel bevel on a 328 px
	window is a picture frame.
]=]
---@param parent Instance
local function drawBevel(parent: Instance)
	local edges = Vgui.bevel({ X = 0, Y = 0, W = 1, H = 1 }, UiTheme.BevelWidth)
	for _, spec in
		{
			{ name = "BevelTop", rect = edges.top, colour = BEVEL_LIGHT },
			{ name = "BevelLeft", rect = edges.left, colour = BEVEL_LIGHT },
			{ name = "BevelBottom", rect = edges.bottom, colour = BEVEL_DARK },
			{ name = "BevelRight", rect = edges.right, colour = BEVEL_DARK },
		}
	do
		local line = Instance.new("Frame")
		line.Name = spec.name
		line.Position = UDim2.fromScale(spec.rect.X, spec.rect.Y)
		line.Size = UDim2.fromScale(spec.rect.W, spec.rect.H)
		line.BackgroundColor3 = spec.colour
		line.BorderSizePixel = 0
		line.ZIndex = 2
		line.Parent = parent
	end
end

--[=[
	DRAW THE LIST, AND RESIZE THE WINDOW AROUND IT.

	Destroys the previous rows and builds one label per map. Called on create,
	on keyboard navigation and whenever the world might have changed, so there
	is exactly one place that decides what a row looks like.

	AN EMPTY LIST SAYS WHY IT IS EMPTY. A window with a title and nothing under
	it is indistinguishable from a menu that failed to load.
]=]
function MainMenu._build(self: InternalMainMenu)
	MapDefs.refresh()

	-- Everything inside the list frame is this function's to destroy, so it
	-- destroys all of it -- including the "no maps" pair from a previous pass.
	for _, child in self._list:GetChildren() do
		child:Destroy()
	end
	table.clear(self._rows)
	table.clear(self._slabs)
	table.clear(self._buttons)
	table.clear(self._mapIds)

	local maps = MapDefs.forMode("Campaign")
	for _, map in MapDefs.forMode("Parkour") do
		table.insert(maps, map)
	end

	if #maps == 0 then
		local empty = Instance.new("TextLabel")
		empty.Name = "NoMaps"
		empty.Size = UDim2.new(1, 0, 0, 14)
		empty.BackgroundTransparency = 1
		empty.Font = FONT
		empty.TextSize = UiTheme.RowSize
		empty.TextColor3 = TEXT
		empty.TextXAlignment = Enum.TextXAlignment.Left
		empty.Text = "no maps"
		empty.Parent = self._list

		local why = Instance.new("TextLabel")
		why.Name = "NoMapsWhy"
		why.Position = UDim2.fromOffset(0, 15)
		why.Size = UDim2.new(1, 0, 0, 13)
		why.BackgroundTransparency = 1
		why.Font = FONT
		why.TextSize = UiTheme.RowSize - 1
		why.TextColor3 = TEXT_DIM
		why.TextXAlignment = Enum.TextXAlignment.Left
		why.TextWrapped = true
		why.Text = "a map is a folder MAP01 in Workspace, with Spawnpoint, Endpoint and Zone01"
		why.Parent = self._list

		self:_resize(2)
		return
	end

	local rowHeight = UiTheme.RowHeight
	local gap = UiTheme.RowGap
	local perColumn = math.ceil(#maps / math.max(UiTheme.Columns, 1))
	local columnWidth = (MENU_WIDTH - 20) / perColumn

	for index, map in maps do
		local column = math.floor((index - 1) / math.max(perColumn, 1))
		local line = (index - 1) % math.max(perColumn, 1)
		local y = Vgui.item(line + 1, rowHeight + gap).Y

		-- The slab is the selection, drawn UNDER the text so the letters stay
		-- crisp. Gold fill, dark type -- the scheme's selected row.
		local slab = Instance.new("Frame")
		slab.Name = "Slab"
		slab.Position = UDim2.fromOffset(column * columnWidth - 3, y)
		slab.Size = UDim2.new(0, columnWidth - 2, 0, rowHeight)
		slab.BackgroundColor3 = UiTheme.color(PALETTE.Selection)
		slab.BackgroundTransparency = 1
		slab.BorderSizePixel = 0
		slab.ZIndex = 3
		slab.Parent = self._list

		local row = Instance.new("TextLabel")
		row.Name = "Map_" .. map.Id
		row.Position = UDim2.fromOffset(column * columnWidth, y)
		row.Size = UDim2.new(0, columnWidth - 6, 0, rowHeight)
		row.BackgroundTransparency = 1
		row.Font = FONT
		row.TextSize = UiTheme.RowSize
		row.TextColor3 = TEXT
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.TextYAlignment = Enum.TextYAlignment.Center
		row.TextTruncate = Enum.TextTruncate.AtEnd
		row.Text = rowText(map)
		row.ZIndex = 4
		row.Parent = self._list

		-- The click target is the whole row, not the letters: a 12 px line of
		-- text is a hard thing to hit and the reference's items are full-width.
		local button = Instance.new("TextButton")
		button.Name = "Hit_" .. map.Id
		button.Position = UDim2.fromOffset(column * columnWidth - 3, y)
		button.Size = UDim2.new(0, columnWidth, 0, rowHeight)
		button.BackgroundTransparency = 1
		button.BorderSizePixel = 0
		button.Text = ""
		button.AutoButtonColor = false
		button.ZIndex = 5
		button.Parent = self._list

		table.insert(self._rows, row)
		table.insert(self._slabs, slab)
		table.insert(self._buttons, button)
		table.insert(self._mapIds, map.Id)

		--[=[
			CLICK ONCE TO SELECT, TWICE TO DEPLOY. The same rule as the
			keyboard: the first press moves the marker, the second one acts. A
			menu where a click both selects and starts means a mis-click is a
			map load.
		]=]
		button.MouseButton1Click:Connect(function()
			if self._selected == index then
				self:_deploy()
			else
				self:_select(index)
			end
		end)
		button.MouseEnter:Connect(function()
			if self._selected ~= index then
				row.TextColor3 = HOVER
			end
		end)
		button.MouseLeave:Connect(function()
			if self._selected ~= index then
				row.TextColor3 = TEXT
			end
		end)
	end

	self:_resize(#maps)
	self:_select(math.clamp(self._selected, 1, #self._rows))
end

--[=[
	THE WINDOW IS AS TALL AS ITS LIST.

	`head` is everything above the first row -- the title bar, the header line,
	its rule -- and `foot` is the hint line under the last one. `Vgui` does the
	arithmetic so the two windows in this project (this one and the scoreboard)
	cannot disagree about how tall a row is.
]=]
function MainMenu._resize(self: InternalMainMenu, rows: number)
	local head = HEADER_TOP + HEADER_LINE + 3 + 6
	local foot = FOOTER_LINE + 10
	local height = Vgui.windowHeight(
		rows,
		UiTheme.RowHeight + UiTheme.RowGap,
		0,
		head,
		foot,
		MIN_HEIGHT
	)
	self._window.Size = UDim2.fromOffset(MENU_WIDTH, height)
	self._list.Size = UDim2.new(1, -20, 0, 0)
	self._list.AutomaticSize = Enum.AutomaticSize.Y
	self._hint.Position = UDim2.new(0, 10, 1, -(FOOTER_LINE + 6))
end

--[=[
	PAINT THE SELECTION.

	The selected row is a GOLD SLAB with dark text; every other row is bare
	paper-coloured type. That is the scheme's `SelectionBG`, and it is applied
	through `UiTheme.paintRow` so the settings list cannot drift from this one.
]=]
function MainMenu._select(self: InternalMainMenu, index: number)
	if #self._rows == 0 then
		self._selected = 1
		return
	end
	self._selected = math.clamp(index, 1, #self._rows)

	for position, row in self._rows do
		local slab = self._slabs[position]
		if slab then
			UiTheme.paintRow(row, slab, position == self._selected)
		end
	end
end

function MainMenu._deploy(self: InternalMainMenu)
	local mapId = self._mapIds[self._selected]
	if not mapId or not self._onDeploy then
		return
	end
	local map = MapDefs.get(mapId)
	self:SetStatus(string.format("loading %s ...", mapId))
	self._onDeploy(mapId, if map then map.Mode else "Campaign")
end

function MainMenu.SetOnDeploy(self: MainMenu, callback: (mapId: string, mode: string) -> ())
	(self :: any)._onDeploy = callback
end

function MainMenu.SetStatus(self: MainMenu, text: string)
	(self :: any)._status.Text = text
end

--- Re-read the world and redraw. Called when a map is added or renamed.
function MainMenu.Refresh(self: MainMenu)
	self:_build()
end

function MainMenu.new(): MainMenu
	local playerGui, gui = UiRegistry.claim("GodlikeMainMenu")
	assert(playerGui and gui, "MainMenu.new needs a PlayerGui")

	gui.DisplayOrder = 20
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.Enabled = false

	local bevel = UiTheme.BevelWidth
	local titleHeight = UiTheme.TitleBarHeight

	--[=[
		THE WINDOW IS CENTRED, AND IT IS NOT THE SCREEN.

		A VGUI window has a margin of world around it -- that is what makes it
		a window laid over the game rather than a page that has replaced it.
	]=]
	local window = Instance.new("Frame")
	window.Name = "Window"
	window.AnchorPoint = Vector2.new(0.5, 0.5)
	window.Position = UDim2.fromScale(0.5, 0.5)
	window.Size = UDim2.fromOffset(MENU_WIDTH, MIN_HEIGHT)
	window.BackgroundColor3 = SHEET
	window.BackgroundTransparency = 0
	window.BorderSizePixel = 0
	window.ZIndex = 1
	window.Parent = gui

	drawBevel(window)

	-- The title bar: a lighter band with the window's name at the left and a
	-- small square X at the right, exactly as the reference's console has.
	local barRect = Vgui.titleBar(MENU_WIDTH, bevel, titleHeight, titleHeight - 4)
	local bar = Instance.new("Frame")
	bar.Name = "TitleBar"
	bar.Position = UDim2.fromOffset(barRect.bar.X, barRect.bar.Y)
	bar.Size = UDim2.new(1, -bevel * 2, 0, titleHeight)
	bar.BackgroundColor3 = TITLE_BAR
	bar.BorderSizePixel = 0
	bar.ZIndex = 2
	bar.Parent = window

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Position = UDim2.fromOffset(5, 0)
	title.Size = UDim2.new(1, -30, 1, 0)
	title.BackgroundTransparency = 1
	title.Font = FONT_BOLD
	title.TextSize = UiTheme.TitleSize
	title.TextColor3 = TEXT
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextYAlignment = Enum.TextYAlignment.Center
	title.Text = "PARKOUR TEST PLACE"
	title.ZIndex = 3
	title.Parent = bar

	-- The close button is drawn, not wired: this menu IS the front door, so
	-- there is nothing behind it to close to. It is there because a VGUI
	-- window without one is a window that looks broken.
	local close = Instance.new("Frame")
	close.Name = "Close"
	close.Position = UDim2.fromOffset(barRect.close.X, barRect.close.Y + 2)
	close.Size = UDim2.fromOffset(barRect.close.W, titleHeight - 4)
	close.BackgroundColor3 = UiTheme.color(PALETTE.MenuButton)
	close.BorderSizePixel = 0
	close.ZIndex = 3
	close.Parent = bar

	local cross = Instance.new("TextLabel")
	cross.Name = "Cross"
	cross.Size = UDim2.fromScale(1, 1)
	cross.BackgroundTransparency = 1
	cross.Font = FONT_BOLD
	cross.TextSize = UiTheme.TitleSize - 2
	cross.TextColor3 = BEVEL_DARK
	cross.Text = "x"
	cross.ZIndex = 4
	cross.Parent = close

	local rule = Instance.new("Frame")
	rule.Name = "TitleRule"
	rule.Position = UDim2.fromOffset(barRect.rule.X, barRect.rule.Y)
	rule.Size = UDim2.new(1, -bevel * 2, 0, 1)
	rule.BackgroundColor3 = BEVEL_DARK
	rule.BorderSizePixel = 0
	rule.ZIndex = 2
	rule.Parent = window

	--[=[
		THE HEADER LINE: WHAT THE LIST IS A LIST OF.

		"Server:" and the place's name, in the grammar a server browser uses.
		It is one line and it names the thing -- a menu whose list is unnamed
		is a menu that could be listing anything.
	]=]
	local header = Instance.new("TextLabel")
	header.Name = "Header"
	header.Position = UDim2.fromOffset(10, HEADER_TOP)
	header.Size = UDim2.new(1, -20, 0, HEADER_LINE)
	header.BackgroundTransparency = 1
	header.Font = FONT
	header.TextSize = UiTheme.HeaderTextSize
	header.TextColor3 = TEXT_DIM
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.TextYAlignment = Enum.TextYAlignment.Center
	header.Text = "Server:   PARKOUR TEST PLACE"
	header.ZIndex = 3
	header.Parent = window

	local rule2 = Instance.new("Frame")
	rule2.Name = "HeaderRule"
	rule2.Position = UDim2.fromOffset(10, RULE_TOP)
	rule2.Size = UDim2.new(1, -20, 0, 1)
	rule2.BackgroundColor3 = TEXT_DIM
	rule2.BackgroundTransparency = 0.65
	rule2.BorderSizePixel = 0
	rule2.ZIndex = 3
	rule2.Parent = window

	local list = Instance.new("Frame")
	list.Name = "Maps"
	list.Position = UDim2.fromOffset(10, LIST_TOP)
	list.Size = UDim2.new(1, -20, 0, 0)
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.BackgroundTransparency = 1
	list.ZIndex = 3
	list.Parent = window

	--[=[
		THE HINT LINE IS THE WINDOW'S FOOTER, AND THE STATUS LINE SITS IN IT.

		"When the server is still starting" and "loading MAP01" and "what do I
		press" are all one short line at the bottom of the window. The rejected
		design had status at the top of the page and the keys in the middle,
		which is two places to look for one sentence.
	]=]
	local status = Instance.new("TextLabel")
	status.Name = "Status"
	status.AnchorPoint = Vector2.new(0, 1)
	status.Position = UDim2.new(0, 10, 1, -(FOOTER_LINE + 16))
	status.Size = UDim2.new(1, -20, 0, FOOTER_LINE)
	status.BackgroundTransparency = 1
	status.Font = MONO
	status.TextSize = UiTheme.FooterSize
	status.TextColor3 = UiTheme.color(PALETTE.HudOrange)
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.TextYAlignment = Enum.TextYAlignment.Bottom
	status.Text = ""
	status.ZIndex = 3
	status.Parent = window

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.AnchorPoint = Vector2.new(0, 1)
	hint.Position = UDim2.new(0, 10, 1, -6)
	hint.Size = UDim2.new(1, -20, 0, FOOTER_LINE)
	hint.BackgroundTransparency = 1
	hint.Font = MONO
	hint.TextSize = UiTheme.FooterSize
	hint.TextColor3 = TEXT_DIM
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.TextYAlignment = Enum.TextYAlignment.Bottom
	hint.Text = "ENTER start   UP DOWN select   R restart"
	hint.ZIndex = 3
	hint.Parent = window

	local self = (setmetatable({
		_gui = gui,
		_window = window,
		_list = list,
		_status = status,
		_hint = hint,
		_rows = {},
		_slabs = {},
		_buttons = {},
		_selected = 1,
		_mapIds = {},
		_onDeploy = nil,
		_connections = {},
		_destroyed = false,
	}, MainMenu) :: any) :: InternalMainMenu

	self:_build()

	--[=[
		KEYBOARD NAVIGATION, GATED ON THE MENU BEING UP.

		GameMode also uses Escape and the arrow keys are shared with the game's
		own movement, so both conditions are checked: the GUI must be enabled
		AND the mode must be Menu. Checking one of the two is how a hidden menu
		steals the Enter key from the game.
	]=]
	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
			if processed or self._destroyed or not gui.Enabled then
				return
			end
			if not GameMode.isMenu(Players.LocalPlayer) then
				return
			end

			local count = #self._rows
			if input.KeyCode == Enum.KeyCode.Down and count > 0 then
				self:_select((self._selected % count) + 1)
			elseif input.KeyCode == Enum.KeyCode.Up and count > 0 then
				self:_select(((self._selected - 2) % count) + 1)
			elseif input.KeyCode == Enum.KeyCode.Return or input.KeyCode == Enum.KeyCode.KeypadEnter then
				self:_deploy()
			end
		end)
	)

	--[=[
		THE LIST IS REBUILT WHEN THE WORLD ARRIVES, AND THIS IS THE BUG THE
		FIRST PLAY-TEST HIT.

		The menu is created in `Menu.Start`, which runs on the client as soon
		as the module graph is up. Workspace is still replicating at that
		moment: the server had already logged

		    MapService ready; 1 map(s) [MAP01]

		while the client's copy of Workspace held nothing but Camera and
		Terrain, so `MapDefs.refresh()` found no folders and the menu drew
		"no maps" -- once, and then never again. The rows were built before
		the maps existed and nothing rebuilt them.

		DEBOUNCED BY A TASK, not by a timer: a map folder arriving brings its
		parts with it, so one replication step fires DescendantAdded a dozen
		times. The flag coalesces them into one rebuild.
	]=]
	local pendingRebuild = false
	local function scheduleRebuild()
		if self._destroyed or pendingRebuild then
			return
		end
		pendingRebuild = true
		task.defer(function()
			pendingRebuild = false
			if not self._destroyed and gui.Enabled then
				self:_build()
			end
		end)
	end
	table.insert(self._connections, workspace.DescendantAdded:Connect(scheduleRebuild))
	table.insert(self._connections, workspace.DescendantRemoving:Connect(scheduleRebuild))
	table.insert(self._connections, workspace.ChildAdded:Connect(scheduleRebuild))

	gui.Parent = playerGui
	return self
end

function MainMenu.Show(self: MainMenu)
	local internal = self :: any
	internal._gui.Enabled = true
	--[=[
		REBUILD ON OPEN.

		The menu is the only thing on screen before a map is chosen, so "the
		list is stale" and "the game is broken" look identical to the player.
	]=]
	internal:_build()
	GameMode.set(Players.LocalPlayer :: Player, "Menu")
end

function MainMenu.Hide(self: MainMenu)
	(self :: any)._gui.Enabled = false
end

function MainMenu.IsVisible(self: MainMenu): boolean
	return (self :: any)._gui.Enabled
end

function MainMenu.Destroy(self: MainMenu)
	local internal = self :: any
	if internal._destroyed then
		return
	end
	internal._destroyed = true
	for _, connection in internal._connections do
		connection:Disconnect()
	end
	table.clear(internal._connections)
	internal._gui:Destroy()
end

return MainMenu

--!strict

--[=[
	THE MAIN MENU.

	Black. A list of maps. Nothing else.

	That is the whole design, and it is a deliberate replacement rather than a
	simplification: the previous menu painted a procedural skyline, drew a
	logotype, offered two modes and a quit button, and none of it helped anyone
	start a run. The thing a player needs at the front door is the list of
	maps, so the list of maps is the front door.

	WHAT IS ON SCREEN

	    PARKOUR TEST PLACE      <- the name, so you know what you are in
	    MAP01   Hall            <- one row per map in Workspace
	    MAP02   ...
	    ...
	    keys: UP DOWN  ENTER  ESC

	A row is one line of text. The selected row is the only bright thing in the
	window, and the selection bar to its left says where you are. Rows are
	buttons, so the mouse works and the keyboard works, and neither is a
	special case of the other.

	WHERE THE LIST COMES FROM

	`MapDefs`, which reads the folders out of Workspace. The menu does not know
	the name of any map, does not know how many there are, and cannot fall out
	of step with the place: it rebuilds its rows from `MapDefs.forMode` every
	time it is drawn.

	WHY THE LOBBY IS NOT IN THE LIST

	MAP00 is where the menu itself is. Offering it as a destination would let a
	player "deploy" to the room they are standing in, which reads as a broken
	button.

	WHY THERE IS NO MODE SELECTOR ANY MORE

	Campaign and Parkour were two lists of the same folders, chosen before the
	player knew which maps existed. A map already carries its Mode; the menu
	lists every map and the map's own metadata says what it is. One fewer
	question between the player and the game.

	WHY THE ROWS ARE REBUILT AND NOT CACHED

	Workspace is live. A folder added by a teammate while the menu is open is a
	map, and the menu must show it. Rebuilding is one scan and a handful of
	Frames, and it happens when the list can have changed -- on open, and when
	the registry says the world moved.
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

	`UiTheme` holds the palette, the font, the row metrics and the
	selected/unselected rule, because the reference is a statement about the
	whole game rather than about this screen: white on black, a plain sans,
	and a selection that is a filled slab with inverted text. The settings
	screen paints its rows with the same function.
]=]
local UiTheme = require(shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(shared:WaitForChild("config"):WaitForChild("Vgui"))

--[=[
	THE MAIN MENU IS A VGUI SHEET NOW, NOT A BLACK PAGE.

	The reference for the main menu in GoldSrc is the same sheet as the Escape
	menu: a grey panel, a raised title bar, and a column of buttons. The black
	page with white type was a title-screen look -- correct for a film, wrong
	for a game whose other screens are grey.

	The colours still come from one place. What changed is which place:
	`MenuSheet` and the button pair instead of `Background`/`Slab`.
]=]
local COLORS = {
	background = UiTheme.color(UiTheme.Palette.MenuSheet),
	text = UiTheme.color(UiTheme.Palette.Ink),
	textDim = UiTheme.color(UiTheme.Palette.InkDim),
	accent = UiTheme.color(UiTheme.Palette.HudOrange),
}

local FONT = UiTheme.font(UiTheme.Font)

-- Everything is measured from the theme, so a change to the row height moves
-- the list AND the slab that highlights it without a second edit.
local ROW_HEIGHT = UiTheme.RowHeight
local ROW_TOP = UiTheme.ListTop
local COLUMNS = UiTheme.Columns
-- One column's width. 300 at RowSize 34 fits "map06   3 seconds" with room
-- for the slab's 24 px of padding either side.
local CELL_WIDTH = 300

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
	return string.format("%s   %s", map.Id, map.Name)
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
	_list: Frame,
	_status: TextLabel,
	_rows: { TextButton },
	_selected: number,
	_mapIds: { string },
	_onDeploy: ((mapId: string, mode: string) -> ())?,
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
	_build: (self: InternalMainMenu) -> (),
	_select: (self: InternalMainMenu, index: number) -> (),
	_deploy: (self: InternalMainMenu) -> (),
}

local MainMenu = {}
MainMenu.__index = MainMenu

--[=[
	DRAW THE LIST.

	Destroys the previous rows and builds one button per map. Called on create,
	on keyboard navigation and whenever the world might have changed, so there
	is exactly one place that decides what a row looks like.

	AN EMPTY LIST SAYS WHY IT IS EMPTY.

	A black screen with a title and nothing under it is indistinguishable from
	a menu that failed to load. The line below it names the folder, the parts,
	and the fact that a map is a folder -- which is the answer to the question
	the empty screen provokes.
]=]
function MainMenu._build(self: InternalMainMenu)
	MapDefs.refresh()

	--[=[
		CLEAR THE WHOLE LIST, NOT JUST THE ROWS.

		`_rows` only holds map buttons, so the "no maps" labels were left
		behind on every rebuild -- the dump showed NoMaps and NoMapsWhy twice,
		one pair stacked on the other. Everything inside the list frame is
		this function's to destroy, so it destroys all of it.
	]=]
	for _, child in self._list:GetChildren() do
		child:Destroy()
	end
	table.clear(self._rows)
	table.clear(self._mapIds)

	local maps = MapDefs.forMode("Campaign")
	for _, map in MapDefs.forMode("Parkour") do
		table.insert(maps, map)
	end

	if #maps == 0 then
		local empty = Instance.new("TextLabel")
		empty.Name = "NoMaps"
		empty.Size = UDim2.new(0, 520, 0, 30)
		empty.Position = UDim2.new(0.5, -260, 0, 0)
		empty.BackgroundTransparency = 1
		empty.Font = FONT
		empty.TextSize = 24
		empty.TextColor3 = COLORS.text
		empty.TextXAlignment = Enum.TextXAlignment.Center
		empty.Text = "no maps"
		empty.Parent = self._list

		local why = Instance.new("TextLabel")
		why.Name = "NoMapsWhy"
		why.Size = UDim2.new(0, 520, 0, 24)
		why.Position = UDim2.new(0.5, -260, 0, 36)
		why.BackgroundTransparency = 1
		why.Font = FONT
		why.TextSize = 16
		why.TextColor3 = COLORS.text
		why.TextTransparency = 0.5
		why.TextXAlignment = Enum.TextXAlignment.Center
		why.Text = "MAP01 folder expected, with Spawnpoint, Endpoint, Zone01"
		why.Parent = self._list
		return
	end

	for index, map in maps do
		--[=[
			TWO COLUMNS, FILLED DOWN EACH ONE.

			The reference lists map01..map06 as two columns of three, not as
			one column of six. The column is derived from how many maps there
			are, so three maps are one column and twelve are two columns of
			six -- no configuration, and no half-empty second column.
		]=]
		local rowsPerColumn = math.ceil(#maps / COLUMNS)
		local column = math.floor((index - 1) / math.max(rowsPerColumn, 1))
		local rowInColumn = (index - 1) % math.max(rowsPerColumn, 1)

		local cell = Instance.new("Frame")
		cell.Name = "Cell_" .. map.Id
		cell.Size = UDim2.fromOffset(CELL_WIDTH, ROW_HEIGHT)
		cell.Position = UDim2.fromOffset(column * CELL_WIDTH, rowInColumn * ROW_HEIGHT)
		cell.BackgroundTransparency = 1
		cell.ZIndex = 11
		cell.Parent = self._list

		-- The slab is the selection, drawn UNDER the text so the letters stay
		-- crisp. It is what "highlighted" means everywhere in this game.
		local slab = Instance.new("Frame")
		slab.Name = "Slab"
		slab.Size = UDim2.new(1, 24, 0, ROW_HEIGHT - UiTheme.RowGap)
		slab.Position = UDim2.fromOffset(-12, UiTheme.RowGap * 0.5)
		slab.BackgroundColor3 = COLORS.text
		slab.BackgroundTransparency = 1
		slab.BorderSizePixel = 0
		slab.ZIndex = 11
		slab.Parent = cell

		local row = Instance.new("TextButton")
		row.Name = "Map_" .. map.Id
		row.Size = UDim2.fromScale(1, 1)
		row.BackgroundTransparency = 1
		row.BorderSizePixel = 0
		row.Font = FONT
		row.TextSize = UiTheme.RowSize
		row.TextColor3 = COLORS.text
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.Text = rowText(map)
		row.AutoButtonColor = false
		row.ZIndex = 12
		row.Parent = cell

		--[=[
			CLICK ONCE TO SELECT, TWICE TO DEPLOY.

			The same rule as the keyboard: the first press moves the marker,
			the second one acts. A menu where a click both selects and starts
			means a mis-click is a map load.
		]=]
		row.MouseButton1Click:Connect(function()
			if self._selected == index then
				self:_deploy()
			else
				self:_select(index)
			end
		end)
		row.MouseEnter:Connect(function()
			if self._selected ~= index then
				row.TextTransparency = 0.15
			end
		end)
		row.MouseLeave:Connect(function()
			if self._selected ~= index then
				row.TextTransparency = 0.55
			end
		end)

		table.insert(self._rows, row)
		table.insert(self._mapIds, map.Id)
	end

	self:_select(math.clamp(self._selected, 1, #self._rows))
end

--[=[
	PAINT THE SELECTION.

	A selected row is a WHITE SLAB with BLACK TEXT; every other row is white
	text at a lower opacity. That pair is the whole visual grammar of the
	reference, and it is applied through `UiTheme.paintRow` so the settings
	screen cannot drift from the menu.

	There is no moving marker any more. The old design had a translucent bar
	that slid to the selected row, which was a third thing to keep in sync and
	the only coloured element on the screen; the reference inverts the row
	instead, and it reads as one object rather than as a highlight behind one.
]=]
function MainMenu._select(self: InternalMainMenu, index: number)
	if #self._rows == 0 then
		self._selected = 1
		return
	end
	self._selected = math.clamp(index, 1, #self._rows)

	for position, button in self._rows do
		local cell = button.Parent
		local slab = if cell then cell:FindFirstChild("Slab") else nil
		if slab and slab:IsA("Frame") then
			UiTheme.paintRow(button, slab, position == self._selected)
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

	--[=[
		THE PAGE IS THE SHEET, AND IT DOES NOT COVER THE SCREEN.

		GoldSrc leaves the world visible around the panel: the sheet is a
		box with a margin, and the WAD background behind it. Filling the
		screen edge to edge is a different design -- a title screen -- and it
		is what made this menu read as "not part of the game".

		The corner margins are the sheet's own margin; `Size` is what makes it
		a sheet rather than a page.
	]=]
	local background = Instance.new("Frame")
	background.Name = "Background"
	background.AnchorPoint = Vector2.new(0.5, 0.5)
	background.Position = UDim2.fromScale(0.5, 0.5)
	background.Size = UDim2.fromScale(0.86, 0.88)
	background.BackgroundColor3 = COLORS.background
	background.BorderSizePixel = 0
	background.ZIndex = 1
	background.Parent = gui

	-- The bevel: two pixels, light top-left, dark bottom-right. Drawn inside
	-- the sheet so the page keeps its exact size at any window.
	local bevel = UiTheme.BevelWidth
	local bevelEdges = {
		{ rect = Vgui.bevel({ X = 0, Y = 0, W = 1, H = 1 }, bevel).top, colour = UiTheme.color(UiTheme.Palette.BevelLight) },
		{ rect = Vgui.bevel({ X = 0, Y = 0, W = 1, H = 1 }, bevel).left, colour = UiTheme.color(UiTheme.Palette.BevelLight) },
		{ rect = Vgui.bevel({ X = 0, Y = 0, W = 1, H = 1 }, bevel).bottom, colour = UiTheme.color(UiTheme.Palette.MenuBevel) },
		{ rect = Vgui.bevel({ X = 0, Y = 0, W = 1, H = 1 }, bevel).right, colour = UiTheme.color(UiTheme.Palette.MenuBevel) },
	}
	for index, spec in bevelEdges do
		local line = Instance.new("Frame")
		line.Name = "Bevel" .. index
		line.Position = UDim2.fromScale(spec.rect.X, spec.rect.Y)
		line.Size = UDim2.fromScale(spec.rect.W, spec.rect.H)
		line.BackgroundColor3 = spec.colour
		line.BorderSizePixel = 0
		line.ZIndex = 2
		line.Parent = background
	end

	--[=[
		EVERYTHING SITS IN ONE COLUMN, 72 PIXELS FROM THE LEFT.

		The column is what makes the list read as one object. A title, rows and
		a hint line all starting at the same X is the difference between a menu
		and three things that happen to be on screen.
	]=]
	-- The page: everything that is not the title or the corner mark hangs off
	-- the same centred frame, so "centred" is one number rather than four.
	local column = Instance.new("Frame")
	column.Name = "Column"
	column.AnchorPoint = Vector2.new(0.5, 0)
	column.Size = UDim2.new(0, 640, 1, 0)
	column.Position = UDim2.new(0.5, 0, 0, 0)
	column.BackgroundTransparency = 1
	column.ZIndex = 10
	column.Parent = gui

	--[=[
		THE TITLE IS THE ONE THING THAT IS NOT IN THE COLUMN.

		In the reference the name is centred across the page and set much
		larger than anything else; the map list starts below it, in columns of
		its own. A left-aligned title over a left-aligned list reads as a
		header for the list rather than as the name of the game.
	]=]
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Size = UDim2.new(1, 0, 0, 96)
	title.Position = UDim2.fromOffset(0, UiTheme.TitleTop)
	title.BackgroundTransparency = 1
	title.Font = FONT
	title.TextSize = UiTheme.TitleSize
	title.TextColor3 = COLORS.text
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.Text = "PARKOUR TEST PLACE"
	title.ZIndex = 12
	--[=[
		SCALE DOWN, DO NOT CLIP.

		The old name was one word and fitted anywhere. "PARKOUR TEST PLACE" is
		seventeen characters, and at 72 pt it is already close to the width of
		a 1280 px window -- on a narrower one, a fixed-size label clips the end
		of its own name. TextScaled lets the label fit the line to its box, and
		the constraint keeps the ceiling at the theme's size so a wide screen
		still gets the large title from the reference.
	]=]
	title.TextScaled = true
	local limit = Instance.new("UITextSizeConstraint")
	limit.Name = "TitleSizeLimit"
	limit.MaxTextSize = UiTheme.TitleSize
	limit.Parent = title
	title.Parent = gui

	--[=[
		THE LIST IS CENTRED AND AS WIDE AS ITS COLUMNS.

		Cells are CELL_WIDTH wide and laid out by column, so the frame that
		contains them has to be exactly COLUMNS * CELL_WIDTH or the second
		column hangs outside the page. Anchored at 0.5 so it stays centred at
		any resolution -- the reference has equal margins either side.
	]=]
	local list = Instance.new("Frame")
	list.Name = "Maps"
	list.AnchorPoint = Vector2.new(0.5, 0)
	list.Size = UDim2.new(0, COLUMNS * CELL_WIDTH, 0, 0)
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.Position = UDim2.new(0.5, 0, 0, ROW_TOP)
	list.BackgroundTransparency = 1
	list.ZIndex = 11
	list.Parent = gui

	--[=[
		THE CORNER BLOCK, EXACTLY AS IN THE REFERENCE.

		A white square in the bottom-right, and the author mark under it. The
		square is where a map's preview image goes -- it is deliberately empty
		and white rather than a grey placeholder box, because an empty white
		square is a space reserved for something, and a grey one looks like a
		missing asset.
	]=]
	local image = Instance.new("Frame")
	image.Name = "ImageSlot"
	image.AnchorPoint = Vector2.new(1, 1)
	image.Size = UDim2.fromOffset(UiTheme.ImageSize, UiTheme.ImageSize)
	image.Position = UDim2.new(1, -UiTheme.ImageMargin, 1, -(UiTheme.ImageMargin + UiTheme.FooterSize + 12))
	image.BackgroundColor3 = COLORS.text
	image.BackgroundTransparency = 0
	image.BorderSizePixel = 0
	image.ZIndex = 11
	image.Parent = gui

	local footer = Instance.new("TextLabel")
	footer.Name = "Footer"
	footer.AnchorPoint = Vector2.new(1, 1)
	footer.Size = UDim2.new(0, 400, 0, UiTheme.FooterSize + 8)
	footer.Position = UDim2.new(1, -UiTheme.ImageMargin, 1, -UiTheme.ImageMargin)
	footer.BackgroundTransparency = 1
	footer.Font = FONT
	footer.TextSize = UiTheme.FooterSize
	footer.TextColor3 = COLORS.text
	footer.TextXAlignment = Enum.TextXAlignment.Right
	footer.Text = "2020mods"
	footer.ZIndex = 12
	footer.Parent = gui

	--[=[
		THE OLD MARKER IS GONE.

		It was a translucent coloured bar that slid under the selected row. The
		reference inverts the row instead, and a sliding bar is a second thing
		to keep in position for no gain. `_select` paints the slabs now.
	]=]

	--[=[
		STATUS AND HINT SIT UNDER THE LIST, CENTRED.

		They were pinned to the bottom of a left-hand column, which only made
		sense while the whole page was that column. With the list centred they
		belong under it: the status line answers "what happened to my deploy"
		and the hint answers "what do I press", and both are about the list.
	]=]
	local status = Instance.new("TextLabel")
	status.Name = "Status"
	status.AnchorPoint = Vector2.new(0.5, 0)
	status.Size = UDim2.new(0, 640, 0, 28)
	status.Position = UDim2.new(0.5, 0, 0, ROW_TOP + 8)
	status.BackgroundTransparency = 1
	status.Font = FONT
	status.TextSize = UiTheme.FooterSize - 4
	status.TextColor3 = COLORS.text
	status.TextXAlignment = Enum.TextXAlignment.Center
	status.Text = ""
	status.ZIndex = 12
	status.Parent = gui

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.AnchorPoint = Vector2.new(0.5, 0)
	hint.Size = UDim2.new(0, 640, 0, 24)
	hint.Position = UDim2.new(0.5, 0, 0, ROW_TOP + 40)
	hint.BackgroundTransparency = 1
	hint.Font = FONT
	hint.TextSize = 16
	hint.TextColor3 = COLORS.text
	hint.TextTransparency = 0.55
	hint.TextXAlignment = Enum.TextXAlignment.Center
	hint.Text = "ENTER  start      UP DOWN  select"
	hint.ZIndex = 12
	hint.Parent = gui

	local self = (setmetatable({
		_gui = gui,
		_list = list,
		_status = status,
		_rows = {},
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

		So the list listens to Workspace. Any folder or model arriving, or
		leaving, or being renamed, redraws it. The guard is deliberately
		blunt: `MapDefs.refresh` is one GetChildren and a part lookup per
		map, and a rebuild is a handful of Frames, so being wrong about which
		change matters costs microseconds and being wrong the other way costs
		the player their entire menu.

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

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

	    GODLIKE                 <- the name, so you know what you are in
	    MAP01   Холл            <- one row per map in Workspace
	    MAP02   ...
	    ...
	    клавиши: ↑ ↓  ENTER  ESC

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

local COLORS = {
	background = Color3.fromRGB(0, 0, 0),
	text = Color3.fromRGB(240, 240, 240),
	textDim = Color3.fromRGB(120, 120, 120),
	accent = Color3.fromRGB(226, 168, 74),
}

local FONT = Enum.Font.Code

-- Row geometry. One number per thing, so the list cannot drift apart as rows
-- are added: everything is measured from ROW_TOP down.
local ROW_HEIGHT = 28
local ROW_TOP = 96

--[=[
	A MAP'S ROW TEXT.

	The id is always shown, because it is the thing that has to match a folder
	name. The title is appended only when it is different -- a map with no Title
	value is named MAP03, and printing "MAP03   MAP03" is noise.
]=]
---@param map any
---@return string
local function rowText(map: any): string
	if map.NameRu == map.Id then
		return map.Id
	end
	return string.format("%s   %s", map.Id, map.NameRu)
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
	_selection: Frame,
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

		`_rows` only holds map buttons, so the "нет карт" labels were left
		behind on every rebuild -- the dump showed NoMaps and NoMapsWhy twice,
		one pair stacked on the other. Everything inside the list frame is
		this function's to destroy, so it destroys all of it.
	]=]
	for _, child in self._list:GetChildren() do
		if child ~= self._selection then
			child:Destroy()
		end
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
		empty.Size = UDim2.new(0, 520, 0, 22)
		empty.Position = UDim2.new(0, 0, 0, ROW_TOP)
		empty.BackgroundTransparency = 1
		empty.Font = FONT
		empty.TextSize = 17
		empty.TextColor3 = COLORS.textDim
		empty.TextXAlignment = Enum.TextXAlignment.Left
		empty.Text = "нет карт"
		empty.Parent = self._list

		local why = Instance.new("TextLabel")
		why.Name = "NoMapsWhy"
		why.Size = UDim2.new(0, 520, 0, 20)
		why.Position = UDim2.new(0, 0, 0, ROW_TOP + 24)
		why.BackgroundTransparency = 1
		why.Font = FONT
		why.TextSize = 13
		why.TextColor3 = COLORS.textDim
		why.TextXAlignment = Enum.TextXAlignment.Left
		why.Text = "нужна папка MAP01: Spawnpoint, Endpoint, Zone01"
		why.Parent = self._list
		return
	end

	for index, map in maps do
		local row = Instance.new("TextButton")
		row.Name = "Map_" .. map.Id
		row.Size = UDim2.new(0, 460, 0, ROW_HEIGHT)
		row.Position = UDim2.new(0, 0, 0, ROW_TOP + (index - 1) * ROW_HEIGHT)
		row.BackgroundColor3 = COLORS.background
		row.BackgroundTransparency = 1
		row.BorderSizePixel = 0
		row.Font = FONT
		row.TextSize = 20
		row.TextColor3 = COLORS.textDim
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.Text = rowText(map)
		row.AutoButtonColor = false
		row.ZIndex = 12
		row.Parent = self._list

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
			row.TextColor3 = COLORS.text
		end)
		row.MouseLeave:Connect(function()
			if self._selected ~= index then
				row.TextColor3 = COLORS.textDim
			end
		end)

		table.insert(self._rows, row)
		table.insert(self._mapIds, map.Id)
	end

	self:_select(math.clamp(self._selected, 1, #self._rows))
end

--[=[
	MOVE THE MARKER.

	Three things describe the selection -- the bar's position, the bright row,
	and the dim ones -- and all three are derived from the same index, so they
	cannot disagree about where the player is.
]=]
function MainMenu._select(self: InternalMainMenu, index: number)
	local row = self._rows[index]
	if not row then
		self._selection.Visible = false
		return
	end
	self._selected = index

	for position, candidate in self._rows do
		candidate.TextColor3 = if position == index then COLORS.text else COLORS.textDim
	end

	self._selection.Position = UDim2.new(0, -14, 0, row.Position.Y.Offset)
	self._selection.Visible = true
end

function MainMenu._deploy(self: InternalMainMenu)
	local mapId = self._mapIds[self._selected]
	if not mapId or not self._onDeploy then
		return
	end
	local map = MapDefs.get(mapId)
	self:SetStatus(string.format("загрузка %s ...", mapId))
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

	local background = Instance.new("Frame")
	background.Name = "Background"
	background.Size = UDim2.fromScale(1, 1)
	background.BackgroundColor3 = COLORS.background
	background.BorderSizePixel = 0
	background.ZIndex = 1
	background.Parent = gui

	--[=[
		EVERYTHING SITS IN ONE COLUMN, 72 PIXELS FROM THE LEFT.

		The column is what makes the list read as one object. A title, rows and
		a hint line all starting at the same X is the difference between a menu
		and three things that happen to be on screen.
	]=]
	local column = Instance.new("Frame")
	column.Name = "Column"
	column.Size = UDim2.new(0, 560, 1, 0)
	column.Position = UDim2.fromOffset(72, 0)
	column.BackgroundTransparency = 1
	column.ZIndex = 10
	column.Parent = gui

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Size = UDim2.new(0, 560, 0, 40)
	title.Position = UDim2.fromOffset(0, 40)
	title.BackgroundTransparency = 1
	title.Font = FONT
	title.TextSize = 30
	title.TextColor3 = COLORS.text
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Text = "GODLIKE"
	title.ZIndex = 12
	title.Parent = column

	local list = Instance.new("Frame")
	list.Name = "Maps"
	list.Size = UDim2.new(0, 560, 1, -(ROW_TOP + 80))
	list.Position = UDim2.fromOffset(0, ROW_TOP)
	list.BackgroundTransparency = 1
	list.ZIndex = 11
	list.Parent = column

	--[=[
		THE MARKER IS BEHIND THE TEXT.

		A filled bar the height of a row, at ZIndex below the rows, so the
		selection is a highlight rather than a box drawn over the letters.
	]=]
	local selection = Instance.new("Frame")
	selection.Name = "Selection"
	selection.Size = UDim2.new(0, 460, 0, ROW_HEIGHT)
	selection.Position = UDim2.fromOffset(-14, 0)
	selection.BackgroundColor3 = COLORS.accent
	selection.BackgroundTransparency = 0.86
	selection.BorderSizePixel = 0
	selection.ZIndex = 10
	selection.Parent = list

	local status = Instance.new("TextLabel")
	status.Name = "Status"
	status.Size = UDim2.new(0, 560, 0, 20)
	status.Position = UDim2.new(0, 0, 1, -76)
	status.BackgroundTransparency = 1
	status.Font = FONT
	status.TextSize = 14
	status.TextColor3 = COLORS.accent
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.Text = ""
	status.ZIndex = 12
	status.Parent = column

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.Size = UDim2.new(0, 560, 0, 18)
	hint.Position = UDim2.new(0, 0, 1, -46)
	hint.BackgroundTransparency = 1
	hint.Font = FONT
	hint.TextSize = 12
	hint.TextColor3 = COLORS.textDim
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.Text = "ENTER  начать      ↑ ↓  выбрать"
	hint.ZIndex = 12
	hint.Parent = column

	local self = (setmetatable({
		_gui = gui,
		_list = list,
		_status = status,
		_selection = selection,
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
		"нет карт" -- once, and then never again. The rows were built before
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

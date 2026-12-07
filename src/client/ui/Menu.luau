--!strict

--[=[
	MAIN MENU -- THE CSS LAYOUT.

	WHAT THE PLAYER ASKED FOR, AND WHY IT IS THE RIGHT ASK.

	The reference is the Counter-Strike: Source title screen: a photograph of
	the world fills the frame, the title sits over it at the left, and the
	commands run down the left edge as a plain vertical list. No cards, no
	panels, no columns.

	The first version of this menu used a left/right card layout: modes on the
	left, a scrolling map list on the right, an action bar along the bottom.
	That is a perfectly reasonable menu, and it is the wrong one, because it is
	the menu of a website. A game's front door is a photograph with words on it.

	WHY THE CSS LAYOUT WORKS (and this is the part worth understanding):

	  * ONE focal point. The eye lands on the title, then falls down the list.
	    There is no question of where to start looking.
	  * The list is vertical and left-aligned, so the distances from the eye to
	    "CAMPAIGN" and to "QUIT" are short and equal. A bottom bar makes the
	    player travel to the far corner to leave.
	  * The background does the talking. The game shows you what it looks like
	    before it asks you to play it. A menu full of chrome hides the product;
	    a menu made of the product is the product.

	WHAT IS NOT COPIED. The artwork, the fonts, the Valve logo, the exact
	colour values, the animated bomb-site vignette. The background is painted
	here, procedurally, in the project's own palette -- the same concrete and
	rust the maps are built from. It should read as the same game, not as a
	screenshot of someone else's.

	THE BACKGROUND IS DRAWN, NOT LOADED.

	There is no image asset to ship and none to go missing. `GameBackground`
	builds a skyline out of flat rectangles at the same 16-unit grid the maps
	use, which is both cheap and honest: this is what the world behind the menu
	actually is.

	STRUCTURE.

	    +--------------------------------------------------+
	    |  GODLIKE                          bg: skyline     |
	    |  DOOM · QUAKE · CS 1.6                            |
	    |                                                   |
	    |  > КАМПАНИЯ                                       |
	    |    ПАРКУР                                         |
	    |    ----------                                     |
	    |    MAP01  Парадный вход                           |
	    |    MAP02  Подземные ходы                          |
	    |    ----------                                     |
	    |    ВЫХОД                                          |
	    |                                                   |
	    |  [ map blurb, small, bottom-left ]                |
	    +--------------------------------------------------+
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local shared = ReplicatedStorage:WaitForChild("Shared")
local mapsFolder = shared:WaitForChild("maps")
local MapDefs = require(mapsFolder:WaitForChild("MapDefs"))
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
local coreFolder = shared:WaitForChild("core")
local GameMode = require(coreFolder:WaitForChild("GameMode"))
local UiRegistry = require(coreFolder:WaitForChild("UiRegistry"))

--[=[
	THE PALETTE.

	Taken from the maps so the menu and the world agree. Everything is desaturated
	except the selection, because the only thing that should catch the eye is the
	thing the player is about to do.
]=]
local COLORS = {
	sky = Color3.fromRGB(18, 20, 24),
	skyLow = Color3.fromRGB(40, 40, 44),
	silhouette = Color3.fromRGB(26, 28, 33),
	silhouetteFar = Color3.fromRGB(32, 35, 41),
	accent = Color3.fromRGB(205, 178, 106),
	text = Color3.fromRGB(226, 228, 232),
	textDim = Color3.fromRGB(132, 137, 146),
	shadow = Color3.fromRGB(8, 9, 11),
}

local FONT = Enum.Font.Code
export type Mode = "Campaign" | "Parkour"

export type MainMenu = {
	Show: (self: MainMenu) -> (),
	Hide: (self: MainMenu) -> (),
	IsVisible: (self: MainMenu) -> boolean,
	Destroy: (self: MainMenu) -> (),
	SetOnDeploy: (self: MainMenu, callback: (mapId: string, mode: Mode) -> ()) -> (),
	SetStatus: (self: MainMenu, text: string) -> (),
}

type Row = {
	kind: "mode" | "map" | "quit",
	mode: Mode?,
	index: number?,
	button: TextButton,
	baseText: string,
}

type InternalMainMenu = MainMenu & {
	_gui: ScreenGui,
	_mode: Mode,
	_selected: number,
	_rows: { Row },
	_onDeploy: ((mapId: string, mode: Mode) -> ())?,
	_mapButtons: { TextButton },
	_title: TextLabel,
	_blurb: TextLabel,
	_status: TextLabel,
	_connections: { RBXScriptConnection },
	_selection: Frame,
	_destroyed: boolean,
	_buildRows: (self: InternalMainMenu) -> (),
	_select: (self: InternalMainMenu, index: number) -> (),
	_deploy: (self: InternalMainMenu) -> (),
}

local MainMenu = {}
MainMenu.__index = MainMenu

--[=[
	THE BACKGROUND.

	Three bands of silhouette at different heights and distances, plus a sky that
	darkens towards the top. The bands are drawn back-to-front with the far ones
	lighter, which is the cheapest possible way to get depth: atmosphere does the
	same job in a real engine, and here it is just a colour.

	The buildings are placed on a fixed pseudo-random sequence rather than
	`math.random`, so the skyline is identical on every client and every load. A
	menu that reshuffles its face each time is a menu you do not recognise.
]=]
local function paintBackground(parent: Instance)
	local root = Instance.new("Frame")
	root.Name = "Background"
	root.Size = UDim2.fromScale(1, 1)
	root.BackgroundColor3 = COLORS.sky
	root.BorderSizePixel = 0
	root.ZIndex = 1
	root.Parent = parent

	-- A vertical gradient: lighter at the horizon, darker overhead.
	local sky = Instance.new("Frame")
	sky.Name = "Sky"
	sky.Size = UDim2.fromScale(1, 1)
	sky.BackgroundTransparency = 1
	sky.ZIndex = 2
	sky.Parent = root
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 90
	gradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(10, 11, 14)),
		ColorSequenceKeypoint.new(0.55, COLORS.sky),
		ColorSequenceKeypoint.new(1, COLORS.skyLow),
	})
	gradient.Parent = sky

	--[=[
		A DETERMINISTIC PSEUDO-RANDOM SEQUENCE.

		A tiny LCG, seeded once. Same numbers every run, so the skyline never
		moves between sessions, and no `math.randomseed` to fight with the rest
		of the game.
	]=]
	local seed = 20251205
	local function nextRandom(): number
		seed = (seed * 1103515245 + 12345) % 2147483648
		return seed / 2147483648
	end

	local bands = {
		{ count = 26, alpha = 0.55, color = COLORS.silhouetteFar, baseY = 0.98, minH = 0.18, maxH = 0.42 },
		{ count = 18, alpha = 0.85, color = COLORS.silhouette, baseY = 1.02, minH = 0.10, maxH = 0.30 },
	}

	for bandIndex, band in bands do
		local strip = Instance.new("Frame")
		strip.Name = string.format("Silhouettes%d", bandIndex)
		strip.Size = UDim2.fromScale(1, 1)
		strip.BackgroundTransparency = 1
		strip.ZIndex = 3 + bandIndex
		strip.Parent = root

		for index = 1, band.count do
			local width = 0.5 / band.count * (0.45 + nextRandom() * 0.9)
			local height = band.minH + nextRandom() * (band.maxH - band.minH)
			local x = (index - 1) / band.count * 1.0 + nextRandom() * 0.02

			local building = Instance.new("Frame")
			building.Name = string.format("B%d_%d", bandIndex, index)
			building.AnchorPoint = Vector2.new(0, 1)
			building.Size = UDim2.fromScale(width, height)
			building.Position = UDim2.fromScale(x, band.baseY)
			building.BackgroundColor3 = band.color
			building.BackgroundTransparency = band.alpha
			building.BorderSizePixel = 0
			building.ZIndex = 3 + bandIndex
			building.Parent = strip

			-- A lit window here and there. Not the whole facade: a few, so it
			-- reads as a city at night rather than a texture.
			if nextRandom() > 0.45 then
				local lit = Instance.new("Frame")
				lit.Name = "Window"
				lit.Size = UDim2.fromScale(0.25, 0.04)
				lit.Position = UDim2.fromScale(0.3, 0.15 + nextRandom() * 0.5)
				lit.BackgroundColor3 = COLORS.accent
				lit.BackgroundTransparency = 0.65
				lit.BorderSizePixel = 0
				lit.ZIndex = 3 + bandIndex
				lit.Parent = building
			end
		end
	end

	--[=[
		THE FLOOR.

		A dark band along the bottom, so the list of commands never sits on top
		of a building and fights it for contrast. This is a readability device,
		not decoration.
	]=]
	local floor = Instance.new("Frame")
	floor.Name = "Floor"
	floor.Size = UDim2.fromScale(1, 0.22)
	floor.Position = UDim2.fromScale(0, 0.78)
	floor.BackgroundColor3 = COLORS.shadow
	floor.BackgroundTransparency = 0.25
	floor.BorderSizePixel = 0
	floor.ZIndex = 6
	floor.Parent = root

	local floorGradient = Instance.new("UIGradient")
	floorGradient.Rotation = 90
	floorGradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(8, 9, 11)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(18, 20, 24)),
	})
	floorGradient.Parent = floor
end

--[=[
	A MENU ROW.

	Background transparent by default, a thin accent bar on the left when
	selected. That is the whole hover state: CSS's menu barely moves, and the
	stillness is what makes it feel solid. No rounded corners, no drop shadows.
]=]
local function makeRow(parent: Instance, name: string, text: string, y: number): TextButton
	local row = Instance.new("TextButton")
	row.Name = name
	row.Text = text
	row.Size = UDim2.new(0, 420, 0, 34)
	row.Position = UDim2.new(0, 0, 0, y)
	row.BackgroundColor3 = COLORS.shadow
	row.BackgroundTransparency = 1
	row.BorderSizePixel = 0
	row.Font = FONT
	row.TextSize = 19
	row.TextColor3 = COLORS.textDim
	row.TextXAlignment = Enum.TextXAlignment.Left
	row.AutoButtonColor = false
	row.ZIndex = 12
	row.Parent = parent
	return row
end

--[=[
	BUILD THE ROWS.

	Order matters and is fixed: the two modes, a divider, the maps of the
	selected mode, a divider, quit. Rebuilding on a mode change rather than
	showing/hiding keeps the list always contiguous -- a menu with holes in it
	looks broken even when every hole is intentional.
]=]
function MainMenu._buildRows(self: InternalMainMenu)
	--[=[
		RE-READ THE WORLD BEFORE DRAWING IT.

		The list is whatever folders called MAPnn are in Workspace, and that can
		change while the menu is open: a map added by a teammate, a folder
		renamed, a plot moved. Rebuilding the rows from a stale array is how the
		menu ends up offering a map the server cannot find -- the two would be
		reading different snapshots of the same place.

		MapDefs.refresh is cheap (one GetChildren plus a measurement per map) and
		this runs when the list actually changes: on open, and on a mode switch.
	]=]
	MapDefs.refresh()

	for _, row in self._rows do
		row.button:Destroy()
	end
	table.clear(self._rows)
	table.clear(self._mapButtons)

	local list = self._gui:FindFirstChild("Commands")
	if not list or not list:IsA("Frame") then
		return
	end

	local y = 0
	local function gap(amount: number)
		y += amount
	end

	local function divider()
		local line = Instance.new("Frame")
		line.Name = "Divider"
		line.Size = UDim2.new(0, 300, 0, 1)
		line.Position = UDim2.new(0, 0, 0, y + 6)
		line.BackgroundColor3 = COLORS.textDim
		line.BackgroundTransparency = 0.7
		line.BorderSizePixel = 0
		line.ZIndex = 12
		line.Parent = list
		gap(17)
	end

	for _, mode in { "Campaign", "Parkour" } do
		local text = if mode == "Campaign" then "КАМПАНИЯ" else "ПАРКУР"
		local row = makeRow(list, "Mode_" .. mode, text, y)
		row.MouseButton1Click:Connect(function()
			if self._mode ~= mode then
				self._mode = mode :: Mode
				self._selected = 1
				self:_buildRows()
			end
		end)
		table.insert(self._rows, { kind = "mode", mode = mode :: Mode, button = row, baseText = text })
		gap(36)
	end

	divider()

	local maps = MapDefs.forMode(self._mode)
	for index, map in maps do
		local row = makeRow(list, "Map_" .. map.Id, map.Id .. "   " .. map.NameRu, y)
		row.TextSize = 17
		row.MouseButton1Click:Connect(function()
			if self._selected == index then
				self:_deploy()
			else
				self:_select(index)
			end
		end)
		row.MouseEnter:Connect(function()
			if self._selected ~= index then
				row.TextColor3 = COLORS.text
			end
		end)
		row.MouseLeave:Connect(function()
			if self._selected ~= index then
				row.TextColor3 = COLORS.textDim
			end
		end)
		table.insert(self._rows, { kind = "map", index = index, button = row, baseText = row.Text })
		table.insert(self._mapButtons, row)
		gap(36)
	end

	--[=[
		AN EMPTY MODE SAYS SO.

		Parkour has no maps in the list -- the ten plots are the campaign, and a
		course is one row to add when there is one. An empty section with no
		explanation reads as a broken menu, and the player has no way to tell
		"nothing here yet" from "the list failed to load".
	]=]
	if #maps == 0 then
		--[=[
			AN EMPTY LIST NAMES THE REASON THE LIST CAN BE EMPTY.

			"нет карт" was true and useless: a folder in Workspace missing its
			Spawnpoint produces exactly this screen, and so does a place with no
			folders at all. The second line is the one that ends the afternoon.
		]=]
		local none = makeRow(list, "NoMaps", "нет карт", y)
		none.TextColor3 = COLORS.textDim
		none.TextSize = 17
		none.Active = false
		gap(22)
		local why = makeRow(list, "NoMapsWhy", "нужна папка MAP01 со Spawnpoint и Endpoint", y)
		why.TextColor3 = COLORS.textDim
		why.TextSize = 13
		why.Active = false
		gap(36)
	end

	divider()

	local quit = makeRow(list, "Quit", "ВЫХОД", y)
	quit.MouseButton1Click:Connect(function()
		local player = Players.LocalPlayer
		if player then
			player:Kick("Вы вышли из меню.")
		end
	end)
	table.insert(self._rows, { kind = "quit", button = quit, baseText = "ВЫХОД" })

	self:_select(math.clamp(self._selected, 1, math.max(#maps, 1)))
end

--[=[
	SELECT A MAP ROW.

	Sets the three things that describe the choice: the accent bar's position,
	the brightness of each row, and the blurb. All three are derived from the
	same index, so they cannot disagree.
]=]
function MainMenu._select(self: InternalMainMenu, index: number)
	local maps = MapDefs.forMode(self._mode)
	local map = maps[index]
	if not map then
		return
	end
	self._selected = index

	-- Modes dim unless active; maps highlight the selected one only.
	for _, row in self._rows do
		if row.kind == "mode" then
			local active = row.mode == self._mode
			row.button.TextColor3 = if active then COLORS.accent else COLORS.textDim
			row.button.Text = if active then "> " .. row.baseText else row.baseText
		elseif row.kind == "map" then
			row.button.TextColor3 = if row.index == index then COLORS.text else COLORS.textDim
		end
	end

	-- Move the bar to the row's actual screen position.
	local target: TextButton? = nil
	for _, row in self._rows do
		if row.kind == "map" and row.index == index then
			target = row.button
			break
		end
	end
	if target then
		self._selection.Position = UDim2.new(0, -14, 0, target.Position.Y.Offset - 3)
		self._selection.Visible = true
	else
		self._selection.Visible = false
	end

	self._blurb.Text = string.format("%s -- %s", map.NameRu, map.BlurbRu)
end

function MainMenu._deploy(self: InternalMainMenu)
	local maps = MapDefs.forMode(self._mode)
	local map = maps[self._selected]
	if not map or not self._onDeploy then
		return
	end

	--[=[
		STAY VISIBLE UNTIL THE SERVER ANSWERS.

		The menu used to hide immediately and hope. On a slow round trip that
		looked like the game had crashed: the screen went black, the mouse was
		free, and nothing happened for a second. Now the status line says what
		is happening and the menu closes when the load is confirmed.
	]=]
	self:SetStatus(string.format("загрузка %s ...", map.Id))
	self._onDeploy(map.Id, self._mode)
end

--- Report progress without closing the menu.
function MainMenu.SetStatus(self: MainMenu, text: string)
	(self :: any)._status.Text = text
end

--- Create the menu only if it does not already exist. The bootstrap's
--- ownership check: a second call on a respawn returns the live menu instead of
--- building a second one.
--- Re-read the map list and redraw, if the screen exists.
---
--- Called by MenuService when the world changes underneath an open menu. The
--- menu is the only thing on screen before a map is chosen, so "the list is
--- stale" and "the game is broken" look identical to the player.
function MainMenu.Refresh(self: MainMenu)
	local internal = self :: any
	if internal._gui and internal._gui.Parent then
		internal:_buildRows()
	end
end

function MainMenu.new(): MainMenu
	local playerGui, gui = UiRegistry.claim("GodlikeMainMenu")
	assert(playerGui and gui, "MainMenu.new needs a PlayerGui")

	local self = setmetatable({
		_gui = gui,
		_mode = "Campaign",
		_selected = 1,
		_rows = {},
		_onDeploy = nil,
		_mapButtons = {},
		_connections = {},
		_destroyed = false,
	}, MainMenu) :: any

	paintBackground(gui)

	local titleBlock = Instance.new("Frame")
	titleBlock.Name = "TitleBlock"
	titleBlock.Size = UDim2.new(0, 520, 0, 120)
	titleBlock.Position = UDim2.new(0, 56, 0, 44)
	titleBlock.BackgroundTransparency = 1
	titleBlock.ZIndex = 12
	titleBlock.Parent = gui

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Text = "GODLIKE"
	title.Size = UDim2.new(1, 0, 0, 62)
	title.BackgroundTransparency = 1
	title.Font = FONT
	title.TextSize = 56
	title.TextColor3 = COLORS.text
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextYAlignment = Enum.TextYAlignment.Center
	title.ZIndex = 12
	title.Parent = titleBlock
	self._title = title

	local rule = Instance.new("Frame")
	rule.Name = "Rule"
	rule.Size = UDim2.new(0, 120, 0, 3)
	rule.Position = UDim2.new(0, 4, 0, 66)
	rule.BackgroundColor3 = COLORS.accent
	rule.BorderSizePixel = 0
	rule.ZIndex = 12
	rule.Parent = titleBlock

	local subtitle = Instance.new("TextLabel")
	subtitle.Name = "Subtitle"
	subtitle.Text = "DOOM  ·  QUAKE  ·  COUNTER-STRIKE 1.6"
	subtitle.Size = UDim2.new(1, 0, 0, 20)
	subtitle.Position = UDim2.new(0, 0, 0, 78)
	subtitle.BackgroundTransparency = 1
	subtitle.Font = FONT
	subtitle.TextSize = 13
	subtitle.TextColor3 = COLORS.textDim
	subtitle.TextXAlignment = Enum.TextXAlignment.Left
	subtitle.ZIndex = 12
	subtitle.Parent = titleBlock

	local list = Instance.new("Frame")
	list.Name = "Commands"
	list.Size = UDim2.new(0, 460, 1, -200)
	list.Position = UDim2.new(0, 52, 0, 190)
	list.BackgroundTransparency = 1
	list.ZIndex = 12
	list.Parent = gui

	local selection = Instance.new("Frame")
	selection.Name = "Selection"
	selection.Size = UDim2.new(0, 420, 0, 30)
	selection.Position = UDim2.new(0, -14, 0, 0)
	selection.BackgroundColor3 = COLORS.accent
	selection.BackgroundTransparency = 0.86
	selection.BorderSizePixel = 0
	selection.ZIndex = 11
	selection.Parent = list
	self._selection = selection

	local selectionBar = Instance.new("Frame")
	selectionBar.Name = "Bar"
	selectionBar.Size = UDim2.new(0, 3, 1, 0)
	selectionBar.BackgroundColor3 = COLORS.accent
	selectionBar.BorderSizePixel = 0
	selectionBar.ZIndex = 12
	selectionBar.Parent = selection

	self._blurb = Instance.new("TextLabel")
	self._blurb.Name = "Blurb"
	self._blurb.Text = ""
	self._blurb.Size = UDim2.new(0, 460, 0, 64)
	self._blurb.Position = UDim2.new(0, 56, 1, -104)
	self._blurb.BackgroundTransparency = 1
	self._blurb.Font = FONT
	self._blurb.TextSize = 13
	self._blurb.TextColor3 = COLORS.textDim
	self._blurb.TextXAlignment = Enum.TextXAlignment.Left
	self._blurb.TextYAlignment = Enum.TextYAlignment.Top
	self._blurb.TextWrapped = true
	self._blurb.ZIndex = 12
	self._blurb.Parent = gui

	self._status = Instance.new("TextLabel")
	self._status.Name = "Status"
	self._status.Text = ""
	self._status.Size = UDim2.new(0, 460, 0, 20)
	self._status.Position = UDim2.new(0, 56, 1, -36)
	self._status.BackgroundTransparency = 1
	self._status.Font = FONT
	self._status.TextSize = 13
	self._status.TextColor3 = COLORS.accent
	self._status.TextXAlignment = Enum.TextXAlignment.Left
	self._status.ZIndex = 12
	self._status.Parent = gui

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.Text = "↑ ↓  выбрать    ENTER  начать    ESC  меню"
	hint.Size = UDim2.new(0, 420, 0, 20)
	hint.Position = UDim2.new(1, -436, 1, -36)
	hint.BackgroundTransparency = 1
	hint.Font = FONT
	hint.TextSize = 12
	hint.TextColor3 = COLORS.textDim
	hint.TextXAlignment = Enum.TextXAlignment.Right
	hint.ZIndex = 12
	hint.Parent = gui

	self:_buildRows()
	gui.Parent = playerGui

	GameMode.set(Players.LocalPlayer :: Player, "Menu")

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input, processed)
			if processed or self._destroyed or not gui.Enabled then
				return
			end
			if input.KeyCode == Enum.KeyCode.Down then
				local maps = MapDefs.forMode(self._mode)
				if #maps > 0 then
					self:_select((self._selected % #maps) + 1)
				end
			elseif input.KeyCode == Enum.KeyCode.Up then
				local maps = MapDefs.forMode(self._mode)
				if #maps > 0 then
					self:_select(((self._selected - 2) % #maps) + 1)
				end
			elseif input.KeyCode == Enum.KeyCode.Return or input.KeyCode == Enum.KeyCode.KeypadEnter then
				self:_deploy()
			end
		end)
	)

	return self
end

function MainMenu.SetOnDeploy(self: MainMenu, callback: (mapId: string, mode: Mode) -> ())
	(self :: any)._onDeploy = callback
end

function MainMenu.Show(self: MainMenu)
	local internal = self :: any
	internal._gui.Enabled = true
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

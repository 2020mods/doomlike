--!strict

--[=[

	THE GAME MENU, ON THE TILDE.

	One page with five tabs down the left and a wide sheet beside them:

	  SETTINGS  the rows `SettingsCore` declares, drawn by `SettingsPanel`
	            embedded in this page. Nothing here decides what a setting is.
	  MAP       what you are running: the map, its zones, its checkpoints,
	            its kill plane, and your best time on it.
	  CONTROLS  every key the game reads, in one list. This is the answer to
	            "how do I duck" that used to be a question for the output
	            window.
	  ABOUT     what this place is and what it is not -- the scope statement,
	            on screen, where a player asks for it.
	  QUIT      back to the map list, which is the only exit there is.

	WHY A TABBED PAGE RATHER THAN FOUR MODALS.

	The brief was one menu with settings, map information and a control list
	"and more" in it. Four keys, four modals, four sets of rules about which one
	is on top is how a HUD ends up with a screen nobody can close. One key, one
	page, an index.

	WHY THE CURSOR IS RELEASED HERE AND NOWHERE ELSE.

	While playing, the mouse is locked to the centre so the camera can read
	it. A page with clickable tabs needs the cursor, so opening releases it and
	closing locks it again. The camera keeps its yaw either way, so a player
	who parks the menu mid-run loses nothing but time.

	WHY THE PAGE IS DRAWN FROM DATA.

	The map tab reads `MapDefs` -- the same table the server reads -- and the
	controls tab reads a list declared at the bottom of this file. A control
	list written out server-side would be a second copy of the key handling and
	would drift the first time a key moved. It did drift: this task moved four
	keys at once.

	WHY NO CLOSE BUTTON.

	Tilde closes, ESC closes, and the last tab is QUIT. A small X in the corner
	is a fifth way to do the thing the page already offers three of, and the
	reference interface has no X anywhere.

]=]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local MapDefs = require(Shared:WaitForChild("maps"):WaitForChild("MapDefs"))

export type Handlers = {
	-- A tab was picked; the service reacts (quit is a tab like any other).
	OnTab: (id: string) -> (),
	-- ESC was pressed on the page.
	OnClose: () -> (),
	-- The settings panel wants to change a value.
	OnAdjust: (rowId: string, direction: number) -> (),
	OnActivate: (rowId: string) -> (),
}

export type GameMenu = {
	Show: (self: GameMenu) -> (),
	Hide: (self: GameMenu) -> (),
	IsVisible: (self: GameMenu) -> boolean,
	SetHandlers: (self: GameMenu, handlers: Handlers) -> (),
	SetTab: (self: GameMenu, id: string) -> (),
	Tab: (self: GameMenu) -> string,
	-- The embedded settings widget, so the service can push values and status.
	Settings: (self: GameMenu) -> any,
	-- The frame the embedded settings widget should be built into. Read once,
	-- at construction of that widget, which happens after this page exists.
	SettingsHost: (self: GameMenu) -> Frame,
	-- Re-read the map card; called on show, because a deploy can change it.
	RefreshMap: (self: GameMenu, mapId: string?) -> (),
	Destroy: (self: GameMenu) -> (),
}

type Internal = GameMenu & {
	_gui: ScreenGui,
	_tabs: { [string]: TextButton },
	_order: { string },
	_current: string,
	_page: Frame,
	_handlers: Handlers?,
	_settings: any,
	_settingsParent: Frame,
	_mapId: string?,
	_mapLines: { TextLabel },
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
	_shown: boolean,
}

local GameMenu = {}
GameMenu.__index = GameMenu

local FONT = Enum.Font[UiTheme.Font]
local TEXT = UiTheme.color(UiTheme.Palette.Ink)
local SLAB = UiTheme.color(UiTheme.Palette.Slab)
local SLAB_INK = UiTheme.color(UiTheme.Palette.SlabInk)

--[=[
	THE TAB LIST. `Id` is what the service switches on; the label is what a
	player reads. Order is the order on screen, top to bottom.
]=]
local TABS = {
	{ Id = "Settings", Label = "SETTINGS" },
	{ Id = "Map", Label = "MAP" },
	{ Id = "Controls", Label = "CONTROLS" },
	{ Id = "About", Label = "ABOUT" },
	{ Id = "Quit", Label = "LEAVE TO MENU" },
}

--[=[
	EVERY KEY THE GAME READS, IN ONE PLACE.

	This is a LIST, not a handler: the handlers are where they already were
	(`Run` owns R, `Loadout` owns the digits, and so on). Keeping the list here
	means it can be drawn and diffed against reality in one reading -- and the
	structural test checks that each key named here is actually bound
	somewhere, so a key that stops working cannot stay listed as if it worked.
]=]
local CONTROLS = {
	{ "W A S D", "MOVE" },
	{ "SPACE", "JUMP -- HOLD IT TO BUNNY HOP" },
	{ "LEFT SHIFT", "WALK (SLOW)" },
	{ "LEFT CTRL / C", "DUCK" },
	{ "LEFT ALT", "FREE THE CURSOR, OR DUCK WITH IT" },
	{ "MOUSE", "LOOK" },
	{ "MOUSE 1", "FIRE (NO TARGETS YET -- IT KICKS)" },
	{ "1 - 5", "WEAPON SLOT" },
	{ "R", "RESTART THE RUN FROM THE START" },
	{ "TAB", "PLAYER LIST" },
	{ "N", "MAP OVERLAY" },
	{ "M", "MOVEMENT PROFILE" },
	{ "TILDE", "THIS MENU" },
	{ "F3", "DEBUG READOUT" },
	{ "F4", "DUMP THE PLACE TO OUTPUT" },
}

local function label(parent: Instance, name: string, position: UDim2, size: UDim2, textSize: number, transparency: number): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.Position = position
	text.Size = size
	text.BackgroundTransparency = 1
	text.Font = FONT
	text.TextSize = textSize
	text.TextColor3 = TEXT
	text.TextTransparency = transparency
	text.TextXAlignment = Enum.TextXAlignment.Left
	text.TextYAlignment = Enum.TextYAlignment.Top
	text.Text = ""
	text.Parent = parent
	return text
end

--- A heading inside a page: "CHECKPOINTS", with a rule under it.
local function heading(parent: Instance, y: number, text: string): number
	local head = label(parent, "Heading_" .. text, UDim2.fromOffset(0, y), UDim2.new(1, 0, 0, 24), 15, 0.4)
	head.Text = text
	head.Font = Enum.Font[UiTheme.Font]
	local rule = Instance.new("Frame")
	rule.Name = "Rule"
	rule.Position = UDim2.fromOffset(0, y + 26)
	rule.Size = UDim2.new(1, 0, 0, 1)
	rule.BackgroundColor3 = TEXT
	rule.BackgroundTransparency = 0.8
	rule.BorderSizePixel = 0
	rule.Parent = parent
	return y + 40
end

--- Two columns of key/action rows for the controls page.
local function controlsPage(parent: Frame)
	local list = {}
	for _, row in CONTROLS do
		table.insert(list, row)
	end
	local y = 0
	for index, row in list do
		local column = (index - 1) % 2
		local line = math.floor((index - 1) / 2)
		local key = label(parent, "Key_" .. row[1], UDim2.fromOffset(column * 340, line * 30), UDim2.fromOffset(150, 24), 19, 0.05)
		key.Text = row[1]
		local action = label(parent, "Action_" .. row[1], UDim2.fromOffset(column * 340 + 150, line * 30), UDim2.fromOffset(190, 24), 18, 0.5)
		action.Text = row[2]
	end
	y = math.ceil(#list / 2) * 30
	local note = label(parent, "Note", UDim2.fromOffset(0, y + 16), UDim2.new(1, 0, 0, 22), 16, 0.6)
	note.Text = "SPEED IS IN CS 1.6 UNITS: 250 IS RUNNING SPEED, 400 IS A GOOD CHAIN."
end

--- "MAP01", "2 ZONES", "3 CHECKPOINTS", "FLOOR -500" ...
local function mapPage(parent: Frame): { TextLabel }
	local lines: { TextLabel } = {}
	for index = 1, 9 do
		local line = label(parent, "MapLine_" .. index, UDim2.fromOffset(0, (index - 1) * 30), UDim2.new(1, 0, 0, 26), 19, 0.1)
		table.insert(lines, line)
	end
	return lines
end

local function aboutPage(parent: Frame)
	local paragraphs = {
		"PARKOUR TEST PLACE -- A BHOP / KZ RUNNING MAP, IN THE SPIRIT OF A COUNTER-STRIKE 1.6 CUSTOM SERVER.",
		"THE CLOCK, THE SPLITS, THE SPEEDOMETER AND THE CHECKPOINTS ARE THE GAME. FALLING COSTS YOU THE TIME BACK TO YOUR LAST CHECKPOINT, AND A RUN THAT USED ONE IS NOT RANKED.",
		"THE MOVEMENT IS A GOLD-SOURCE PORT: 100 HZ FIXED STEPS, THE SAME ACCELERATION, FRICTION AND AIR CONTROL. HOLDING SPACE BUNNY HOPS.",
		"THIS IS NOT THE MOBILE GAME WITH THE SAME NAME. NO SKINS, NO CASES, NO RANKS TO GRIND, NO EXTRA MODES -- JUST ONE MAP AND A CLOCK.",
		"THE WEAPON IN YOUR HAND IS A VIEWMODEL. IT COSTS YOU TOP SPEED, WHICH IS THE POINT: THE KNIFE IS FASTEST.",
	}
	local y = 0
	for index, text in paragraphs do
		local paragraph = label(parent, "Paragraph_" .. index, UDim2.fromOffset(0, y), UDim2.new(1, 0, 0, 52), 18, 0.3)
		paragraph.TextWrapped = true
		paragraph.Text = text
		y += 62
	end
	local mark = label(parent, "Mark", UDim2.fromOffset(0, y + 10), UDim2.new(1, 0, 0, 24), 16, 0.6)
	mark.Text = "BUILT BY 2020MODS"
end

local function quitPage(parent: Frame)
	local head = label(parent, "Head", UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 34), 26, 0)
	head.Text = "LEAVE TO MENU?"
	head.TextWrapped = true
	local body = label(parent, "Body", UDim2.fromOffset(0, 44), UDim2.new(1, 0, 0, 80), 18, 0.35)
	body.TextWrapped = true
	body.Text = "ENTER OR CLICK THE TAB TO STOP THIS RUN AND GO BACK TO THE MAP LIST. YOUR BEST TIME IS KEPT."
end

--- Paint the map card from the registry, at the moment the page is shown.
---@param self Internal
function GameMenu.RefreshMap(self: Internal, mapId: string?)
	self._mapId = mapId
	local map = if mapId and mapId ~= "" then MapDefs.get(mapId) else nil
	local lines = self._mapLines
	local function put(index: number, text: string, transparency: number)
		local line = lines[index]
		if line then
			line.Text = text
			line.TextTransparency = transparency
		end
	end
	if not map then
		put(1, "NO MAP LOADED -- PICK ONE FROM THE MAIN MENU", 0.4)
		for index = 2, #lines do
			put(index, "", 0.4)
		end
		return
	end
	put(1, string.format("%s   %s", map.Id, map.Name), 0)
	put(2, string.format("%s", map.Blurb or ""), 0.45)
	put(3, string.format("ZONES      %d", #map.Zones), 0.2)
	put(4, string.format("CHECKPOINTS %d", #map.Checkpoints), 0.2)
	put(5, string.format("KILL PLANE %.0f", map.FallY), 0.2)
	local player = Players.LocalPlayer
	local best = if player then player:GetAttribute("GodlikeBest_" .. map.Id) else nil
	put(6, string.format("YOUR BEST  %s", if type(best) == "number" then string.format("%.2f S", best) else "--"), 0.2)
	for index = 7, #lines do
		put(index, "", 0.4)
	end
end

function GameMenu.new(): GameMenu
	local playerGui, gui = UiRegistry.claim("GodlikeGameMenu")
	assert(playerGui and gui, "GameMenu.new needs a PlayerGui")
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 190
	gui.Enabled = false
	gui.Parent = playerGui

	local sheet = Instance.new("Frame")
	sheet.Name = "Sheet"
	sheet.AnchorPoint = Vector2.new(0.5, 0.5)
	sheet.Position = UDim2.fromScale(0.5, 0.5)
	sheet.Size = UDim2.fromScale(UiTheme.MenuWidthFraction, UiTheme.MenuHeightFraction)
	sheet.BackgroundColor3 = UiTheme.color(UiTheme.Palette.Background)
	sheet.BackgroundTransparency = 0.06
	sheet.BorderSizePixel = 0
	sheet.Parent = gui

	local sheetPad = Instance.new("UIPadding")
	sheetPad.PaddingLeft = UDim.new(0, 34)
	sheetPad.PaddingRight = UDim.new(0, 34)
	sheetPad.PaddingTop = UDim.new(0, 28)
	sheetPad.PaddingBottom = UDim.new(0, 24)
	sheetPad.Parent = sheet

	local title = label(sheet, "Title", UDim2.fromOffset(0, 0), UDim2.new(1, 0, 0, 44), 34, 0)
	title.Text = "PARKOUR TEST PLACE"

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.Position = UDim2.fromOffset(0, 60)
	content.Size = UDim2.new(1, 0, 1, -90)
	content.BackgroundTransparency = 1
	content.Parent = sheet

	local tabColumn = Instance.new("Frame")
	tabColumn.Name = "Tabs"
	tabColumn.Size = UDim2.fromOffset(UiTheme.TabColumnWidth, 1)
	tabColumn.BackgroundTransparency = 1
	tabColumn.Parent = content

	local page = Instance.new("Frame")
	page.Name = "Page"
	page.Position = UDim2.fromOffset(UiTheme.TabColumnWidth + 30, 0)
	page.Size = UDim2.new(1, -(UiTheme.TabColumnWidth + 30), 1, 0)
	page.BackgroundTransparency = 1
	page.Parent = content

	local self = (setmetatable({
		_gui = gui,
		_tabs = {},
		_order = {},
		_current = "Settings",
		_page = page,
		_handlers = nil,
		_settings = nil,
		_settingsParent = nil :: any,
		_mapId = nil,
		_mapLines = {},
		_connections = {},
		_destroyed = false,
		_shown = false,
	}, GameMenu) :: any) :: Internal

	--[=[
		TABS ARE BUTTONS, NOT ROWS.

		The map list is keyboard-driven because it is a list you walk down.
		This is a desktop page: a player with a mouse in their hand clicks the
		tab they want. Keys still work -- up and down move the tab -- because
		a page that needs the mouse is a page that can be opened by accident
		and not closed.
	]=]
	local y = 0
	for _, tab in TABS do
		local button = Instance.new("TextButton")
		button.Name = "Tab_" .. tab.Id
		button.Position = UDim2.fromOffset(0, y)
		button.Size = UDim2.new(1, 0, 0, UiTheme.TabHeight)
		button.BackgroundColor3 = SLAB
		button.BackgroundTransparency = 1
		button.BorderSizePixel = 0
		button.Font = FONT
		button.TextSize = UiTheme.TabTextSize
		button.TextColor3 = TEXT
		button.TextXAlignment = Enum.TextXAlignment.Left
		button.Text = "  " .. tab.Label
		button.AutoButtonColor = false
		button.Parent = tabColumn
		button.MouseButton1Click:Connect(function()
			self:SetTab(tab.Id)
			if self._handlers then
				self._handlers.OnTab(tab.Id)
			end
		end)
		self._tabs[tab.Id] = button
		table.insert(self._order, tab.Id)
		y += UiTheme.TabHeight + 6
	end

	-- The pages. Every one of them is built once and shown by visibility: the
	-- settings page owns state (the selected row), and rebuilding it on every
	-- tab press would reset the cursor.
	for _, tab in TABS do
		local frame = Instance.new("Frame")
		frame.Name = "Page_" .. tab.Id
		frame.Size = UDim2.fromScale(1, 1)
		frame.BackgroundTransparency = 1
		frame.Visible = false
		frame.Parent = page

		if tab.Id == "Map" then
			self._mapLines = mapPage(frame)
		elseif tab.Id == "Controls" then
			controlsPage(frame)
		elseif tab.Id == "About" then
			aboutPage(frame)
		elseif tab.Id == "Quit" then
			quitPage(frame)
		end
	end

	--[=[
		THE SETTINGS TAB IS THE REAL WIDGET, NOT A COPY.

		`SettingsPanel` was built for a modal and now accepts a parent; this is
		the parent. So the rows, the arrows, the clamping and the persisted
		values are the same code on the tilde as they were on RightShift, and
		nothing in this file knows what a setting is.
	]=]
	local settingsPage = page:FindFirstChild("Page_Settings") :: Frame
	local settingsParent = Instance.new("Frame")
	settingsParent.Name = "SettingsHost"
	settingsParent.Size = UDim2.new(1, 0, 1, 0)
	settingsParent.BackgroundTransparency = 1
	settingsParent.Parent = settingsPage
	-- `_settings` is filled by the service, which owns the panel.

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
			if processed or not self._shown or self._destroyed then
				return
			end
			if UserInputService:GetFocusedTextBox() ~= nil then
				return
			end
			local key = input.KeyCode
			if key == Enum.KeyCode.Escape or key == Enum.KeyCode.Backquote then
				if self._handlers then
					self._handlers.OnClose()
				end
			elseif key == Enum.KeyCode.Up then
				self:_step(-1)
			elseif key == Enum.KeyCode.Down then
				self:_step(1)
			end
		end)
	)

	self._settingsParent = settingsParent
	self:SetTab("Settings")
	return self
end

--- Attach the embedded settings widget, built by the service with this page as
--- its parent.
function GameMenu.SetSettings(self: Internal, settings: any)
	self._settings = settings
end

function GameMenu.Settings(self: Internal): any
	return self._settings
end

function GameMenu.SettingsHost(self: Internal): Frame
	return self._settingsParent
end

function GameMenu._step(self: Internal, direction: number)
	local index = 1
	for position, id in self._order do
		if id == self._current then
			index = position
			break
		end
	end
	local nextIndex = math.clamp(index + direction, 1, #self._order)
	local id = self._order[nextIndex]
	if id ~= self._current then
		self:SetTab(id)
	end
end

--- Switch the visible tab. Does NOT report to the handler: `SetTab` is what the
--- service calls, `OnTab` is what the click calls, and only the click is a
--- decision by the player.
function GameMenu.SetTab(self: Internal, id: string)
	if not self._tabs[id] then
		return
	end
	self._current = id
	for tabId, button in self._tabs do
		local selected = tabId == id
		local page = self._page:FindFirstChild("Page_" .. tabId) :: Frame?
		if page then
			page.Visible = selected
		end
		if selected then
			button.BackgroundTransparency = 0
			button.TextColor3 = SLAB_INK
		else
			button.BackgroundTransparency = 1
			button.TextColor3 = TEXT
		end
	end
	if id == "Map" then
		self:RefreshMap(self._mapId)
	end
	if id == "Settings" and self._settings then
		self._settings:Show()
	elseif self._settings and id ~= "Settings" then
		self._settings:Hide()
	end
end

function GameMenu.Tab(self: Internal): string
	return self._current
end

function GameMenu.SetHandlers(self: Internal, handlers: Handlers)
	self._handlers = handlers
end

function GameMenu.Show(self: Internal)
	self._shown = true
	self._gui.Enabled = true
	self:SetTab(self._current)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
end

function GameMenu.Hide(self: Internal)
	self._shown = false
	self._gui.Enabled = false
	if self._settings then
		self._settings:Hide()
	end
	UserInputService.MouseBehavior = Enum.MouseBehavior.LockCenter
	UserInputService.MouseIconEnabled = false
end

function GameMenu.IsVisible(self: Internal): boolean
	return self._shown
end

function GameMenu.Destroy(self: Internal)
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

return GameMenu

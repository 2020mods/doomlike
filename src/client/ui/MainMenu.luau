--!strict

--[=[
	MAIN MENU.

	THE LAYOUT IS BORROWED, THE ART IS NOT.

	The structure is the one Counter-Strike 1.6 and CSS both use, because it is
	the structure a player who grew up on those games already knows how to read:

	    +--------------------------------------------------+
	    |  TITLE                      |                    |
	    |                             |   map list         |
	    |  [ CAMPAIGN ]               |   (scrollable)     |
	    |  [ PARKOUR  ]               |                    |
	    |                             |                    |
	    |  stage / map description    |                    |
	    +--------------------------------------------------+
	    |  BUILD / DEPLOY              QUIT                 |
	    +--------------------------------------------------+

	Left column: identity and mode. Right column: the content that mode offers.
	Bottom bar: the two actions that matter, always in the same corners. That is
	the whole idea, and it is a good one -- a player who has never seen this
	menu can find "play" in under a second, and a player who has seen it a
	thousand times does not have to look.

	What is NOT copied: the artwork, the fonts, the exact colours, the animated
	background of a bomb-plant vignette, the Valve logo. This is a dark,
	concrete-and-rust menu in the project's own palette -- the same palette the
	maps use. It should feel like the same product as the game behind it, not
	like a screenshot of someone else's.

	WHY A SCREEN GUI RATHER THAN THE ROQUEASTING.

	The player is a single anchored part with a scriptable camera from the
	moment they spawn. There is no menu scene to return to and no lobby: this
	menu IS the game's front door, and it has to work before any map exists.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local shared = ReplicatedStorage:WaitForChild("GodlikeShared")
local mapsFolder = shared:WaitForChild("maps")
local MapDefs = require(mapsFolder:WaitForChild("MapDefs"))
local MapKit = require(mapsFolder:WaitForChild("MapKit"))

--[=[
	THE MENU'S OWN PALETTE.

	Derived from the map palette on purpose: the menu and the world must not look
	like two different products. Muting everything except the selected row is
	what makes the selection readable in peripheral vision -- the player is
	looking at the map list, not at the button.
]=]
local COLORS = {
	background = Color3.fromRGB(22, 24, 28),
	panel = Color3.fromRGB(32, 35, 41),
	panelLight = Color3.fromRGB(42, 46, 54),
	accent = Color3.fromRGB(200, 176, 104),
	accentDim = Color3.fromRGB(120, 106, 62),
	text = Color3.fromRGB(214, 216, 220),
	textDim = Color3.fromRGB(140, 145, 154),
	hazard = Color3.fromRGB(150, 74, 66),
}

local FONT = Enum.Font.Code
local FONT_BOLD = Enum.Font.Code

export type Mode = "Campaign" | "Parkour"

export type MainMenu = {
	Show: (self: MainMenu) -> (),
	Hide: (self: MainMenu) -> (),
	IsVisible: (self: MainMenu) -> boolean,
	Destroy: (self: MainMenu) -> (),
	-- Called when the player confirms a map. The menu does not load anything
	-- itself: it reports a decision and lets the caller act on it.
	SetOnDeploy: (self: MainMenu, callback: (mapId: string, mode: Mode) -> ()) -> (),
}

type InternalMainMenu = MainMenu & {
	_gui: ScreenGui,
	_mode: Mode,
	_selected: number,
	_onDeploy: ((mapId: string, mode: Mode) -> ())?,
	_root: Frame,
	_modeButtons: { [Mode]: TextButton },
	_mapRows: { TextButton },
	_mapList: ScrollingFrame,
	_description: TextLabel,
	_deployButton: TextButton,
	_destroyed: boolean,
	_refresh: (self: InternalMainMenu) -> (),
	_select: (self: InternalMainMenu, index: number) -> (),
}

local MainMenu = {}
MainMenu.__index = MainMenu

local function label(parent: Instance, name: string, text: string, size: UDim2, position: UDim2): TextLabel
	local textLabel = Instance.new("TextLabel")
	textLabel.Name = name
	textLabel.Text = text
	textLabel.Size = size
	textLabel.Position = position
	textLabel.BackgroundTransparency = 1
	textLabel.Font = FONT
	textLabel.TextColor3 = COLORS.text
	textLabel.TextXAlignment = Enum.TextXAlignment.Left
	textLabel.TextYAlignment = Enum.TextYAlignment.Top
	textLabel.TextSize = 16
	textLabel.Parent = parent
	return textLabel
end

local function frame(parent: Instance, name: string, size: UDim2, position: UDim2, color: Color3): Frame
	local box = Instance.new("Frame")
	box.Name = name
	box.Size = size
	box.Position = position
	box.BackgroundColor3 = color
	box.BorderSizePixel = 0
	box.Parent = parent
	return box
end

local function button(parent: Instance, name: string, text: string, size: UDim2, position: UDim2): TextButton
	local textButton = Instance.new("TextButton")
	textButton.Name = name
	textButton.Text = text
	textButton.Size = size
	textButton.Position = position
	textButton.BackgroundColor3 = COLORS.panelLight
	textButton.BorderSizePixel = 0
	textButton.Font = FONT_BOLD
	textButton.TextColor3 = COLORS.text
	textButton.TextSize = 16
	textButton.AutoButtonColor = false
	textButton.Parent = parent
	return textButton
end

--[=[
	THE MAP LIST FOR A MODE.

	Rebuilt from `MapDefs.forMode` every time the mode changes, rather than
	built once with both lists hidden: a map's existence is data, so the menu
	must not be the place where a hard-coded copy of the map list lives. Adding
	a map to the registry is enough for it to appear here.
]=]
function MainMenu._refresh(self: InternalMainMenu)
	for _, row in self._mapRows do
		row:Destroy()
	end
	table.clear(self._mapRows)

	local maps = MapDefs.forMode(self._mode)
	if #maps == 0 then
		self._description.Text = "No maps for this mode yet."
		self._deployButton.Text = "NO MAPS"
		self._deployButton.TextColor3 = COLORS.textDim
		return
	end

	self._selected = math.clamp(self._selected, 1, #maps)

	for index, map in maps do
		local row = button(
			self._mapList,
			"MapRow_" .. map.Id,
			map.Id,
			UDim2.new(1, -12, 0, 34),
			UDim2.new(0, 6, 0, (index - 1) * 38)
		)
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.TextSize = 15
		--[=[
			HOVER AND SELECT ARE SEPARATE STATES.

			Hover says "you are here"; selection says "this is what will load".
			Conflating them is how a menu ends up loading the wrong map when the
			mouse happens to rest on a row while the keyboard is used.
		]=]
		row.MouseEnter:Connect(function()
			if self._selected ~= index then
				row.BackgroundColor3 = COLORS.panel
			end
		end)
		row.MouseLeave:Connect(function()
			if self._selected ~= index then
				row.BackgroundColor3 = COLORS.panelLight
			end
		end)
		row.Activated:Connect(function()
			if self._selected == index then
				self:_deploy()
			else
				self:_select(index)
			end
		end)
		table.insert(self._mapRows, row)
	end

	self:_select(self._selected)
end

function MainMenu._select(self: InternalMainMenu, index: number)
	local maps = MapDefs.forMode(self._mode)
	local map = maps[index]
	if not map then
		return
	end
	self._selected = index

	for rowIndex, row in self._mapRows do
		if rowIndex == index then
			row.BackgroundColor3 = COLORS.accentDim
			row.TextColor3 = COLORS.background
			row.Text = string.format("%s  %s", map.Id, map.NameRu)
		else
			row.BackgroundColor3 = COLORS.panelLight
			row.TextColor3 = COLORS.text
			local other = maps[rowIndex]
			row.Text = if other then string.format("%s  %s", other.Id, other.NameRu) else ""
		end
	end

	self._description.Text = string.format("%s\n\n%s", map.NameRu, map.BlurbRu)
	self._deployButton.Text = if self._mode == "Campaign" then "НАЧАТЬ" else "ЗАПУСТИТЬ"
	self._deployButton.TextColor3 = COLORS.text
end

function MainMenu._deploy(self: InternalMainMenu)
	local maps = MapDefs.forMode(self._mode)
	local map = maps[self._selected]
	if not map then
		return
	end
	if self._onDeploy then
		self._onDeploy(map.Id, self._mode)
	end
	self:Hide()
end

--- Build the menu and parent it to the player's PlayerGui.
---@return MainMenu
function MainMenu.new(): MainMenu
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui")

	local gui = Instance.new("ScreenGui")
	gui.Name = "GodlikeMainMenu"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 100
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local self = setmetatable({
		_gui = gui,
		_mode = "Campaign",
		_selected = 1,
		_onDeploy = nil,
		_modeButtons = {},
		_mapRows = {},
		_destroyed = false,
	}, MainMenu) :: any

	-- Root: everything, on a dark backdrop.
	local root = frame(gui, "Root", UDim2.fromScale(1, 1), UDim2.fromScale(0, 0), COLORS.background)
	self._root = root

	--[=[
		THE TITLE BAND.

		One band across the top, with the product name at the left and the
		current mode at the right. It exists to anchor the eye: the CS layout
		works because there is exactly one place the eye starts.
	]=]
	local titleBand = frame(root, "TitleBand", UDim2.new(1, 0, 0, 64), UDim2.new(0, 0, 0, 0), COLORS.panel)
	local title = label(titleBand, "Title", "GODLIKE", UDim2.new(0, 400, 1, 0), UDim2.new(0, 32, 0, 0))
	title.TextSize = 34
	title.Font = FONT_BOLD
	title.TextColor3 = COLORS.accent
	title.TextYAlignment = Enum.TextYAlignment.Center

	local sub = label(titleBand, "Subtitle", "DOOM · QUAKE · COUNTER-STRIKE 1.6", UDim2.new(0, 500, 1, 0), UDim2.new(0, 230, 0, 0))
	sub.TextSize = 13
	sub.TextColor3 = COLORS.textDim
	sub.TextYAlignment = Enum.TextYAlignment.Center

	-- Left column: mode selection + description.
	local left = frame(root, "Left", UDim2.new(0, 420, 1, -120), UDim2.new(0, 32, 0, 88), COLORS.panel)

	local modeHeader = label(left, "ModeHeader", "РЕЖИМ", UDim2.new(1, -40, 0, 20), UDim2.new(0, 20, 0, 16))
	modeHeader.TextSize = 12
	modeHeader.TextColor3 = COLORS.textDim

	for index, mode in { "Campaign", "Parkour" } do
		local text = if mode == "Campaign" then "КАМПАНИЯ" else "ПАРКУР"
		local modeButton = button(
			left,
			"Mode_" .. mode,
			text,
			UDim2.new(1, -40, 0, 40),
			UDim2.new(0, 20, 0, 44 + (index - 1) * 46)
		)
		modeButton.TextXAlignment = Enum.TextXAlignment.Left
		modeButton.MouseButton1Click:Connect(function()
			self._mode = mode :: Mode
			for name, otherButton in self._modeButtons do
				local selected = name == mode
				otherButton.BackgroundColor3 = if selected then COLORS.accentDim else COLORS.panelLight
				otherButton.TextColor3 = if selected then COLORS.background else COLORS.text
			end
			self._selected = 1
			self:_refresh()
		end)
		self._modeButtons[mode :: Mode] = modeButton
		if mode == "Campaign" then
			modeButton.BackgroundColor3 = COLORS.accentDim
			modeButton.TextColor3 = COLORS.background
		end
	end

	self._description = label(left, "Description", "", UDim2.new(1, -40, 0, 200), UDim2.new(0, 20, 0, 150))
	self._description.TextSize = 14
	self._description.TextColor3 = COLORS.textDim
	self._description.TextWrapped = true

	-- Right column: the map list.
	local right = frame(root, "Right", UDim2.new(0, 420, 1, -120), UDim2.new(0, 470, 0, 88), COLORS.panel)

	local listHeader = label(right, "ListHeader", "КАРТЫ", UDim2.new(1, -40, 0, 20), UDim2.new(0, 20, 0, 16))
	listHeader.TextSize = 12
	listHeader.TextColor3 = COLORS.textDim

	local list = Instance.new("ScrollingFrame")
	list.Name = "MapList"
	list.Size = UDim2.new(1, -24, 1, -60)
	list.Position = UDim2.new(0, 12, 0, 44)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ScrollBarImageColor3 = COLORS.accentDim
	list.CanvasSize = UDim2.new(0, 0, 0, 0)
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.Parent = right
	self._mapList = list

	-- Bottom bar: the two actions, in the corners they belong in.
	local bottom = frame(root, "BottomBar", UDim2.new(1, 0, 0, 64), UDim2.new(0, 0, 1, -64), COLORS.panel)

	self._deployButton = button(bottom, "Deploy", "НАЧАТЬ", UDim2.new(0, 220, 0, 40), UDim2.new(0, 32, 0, 12))
	self._deployButton.TextColor3 = COLORS.text
	self._deployButton.MouseButton1Click:Connect(function()
		self:_deploy()
	end)

	local quit = button(bottom, "Quit", "ВЫХОД", UDim2.new(0, 160, 0, 40), UDim2.new(1, -192, 0, 12))
	quit.MouseButton1Click:Connect(function()
		-- Leaving is a deliberate, visible action rather than a silent close.
		if player.Parent then
			player:Kick("Menu closed. The game is not finished yet.")
		end
	end)

	-- The hint line, so the keyboard shortcuts are discoverable.
	local hint = label(bottom, "Hint", "↑ ↓  выбрать      Enter  начать      Esc  меню", UDim2.new(0, 500, 1, 0), UDim2.new(0, 280, 0, 0))
	hint.TextSize = 12
	hint.TextColor3 = COLORS.textDim
	hint.TextYAlignment = Enum.TextYAlignment.Center

	gui.Parent = playerGui

	--[=[
		KEYBOARD DRIVING.

		A menu that can only be used with a mouse is a menu that cannot be used
		while the mouse is locked for camera control -- which is the state this
		game spends all of its time in. Arrow keys and Enter are not a nicety
		here, they are the primary path.
	]=]
	local inputConnection = UserInputService.InputBegan:Connect(function(input, processed)
		if processed or not gui.Enabled then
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
		elseif input.KeyCode == Enum.KeyCode.Return then
			self:_deploy()
		elseif input.KeyCode == Enum.KeyCode.Tab then
			local nextMode: Mode = if self._mode == "Campaign" then "Parkour" else "Campaign"
			local modeButton = self._modeButtons[nextMode]
			if modeButton then
				modeButton:ActivateAsButton()
			end
		end
	end)

	gui.Destroying:Connect(function()
		inputConnection:Disconnect()
	end)

	self:_refresh()
	return self
end

function MainMenu.SetOnDeploy(self: MainMenu, callback: (mapId: string, mode: Mode) -> ())
	(self :: any)._onDeploy = callback
end

function MainMenu.Show(self: MainMenu)
	(self :: any)._gui.Enabled = true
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
	internal._gui:Destroy()
end

return MainMenu

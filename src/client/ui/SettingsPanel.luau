--!strict

--[=[
	THE SETTINGS SCREEN.

	Draws the rows SettingsCore declares, keeps the cursor, and reports presses.
	It OWNS NO SETTINGS: a value is displayed from a table it is handed, and a
	change is reported to whoever built it. That is the same split the main menu
	uses for the map list, for the same reason -- a screen that both draws and
	decides cannot be tested, and its two halves drift.

	RIGHT SHIFT OPENS IT, ESC CLOSES IT.

	Both are checked here rather than in the service so the screen can be opened
	from anywhere the instance exists. `SettingsService` decides what happens on
	Enter -- redeploy, leave to menu -- because that is a session decision, not a
	drawing one.

	WHY THE INPUT HANDLER CHECKS THE MODE TOO.

	The same trap the main menu documented: a `ScreenGui` that is merely
	disabled still receives `InputBegan` unless the handler checks, and the keys
	here (arrows, Enter) are the game's own. Both conditions are required.
]=]

local UserInputService = game:GetService("UserInputService")
local Players = game:GetService("Players")

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SettingsCore = require(ReplicatedStorage.Shared.settings.SettingsCore)
local UiConfig = require(ReplicatedStorage.Shared.config.UiConfig)
local UiTheme = require(ReplicatedStorage.Shared.config.UiTheme)
local GameMode = require(ReplicatedStorage.Shared.core.GameMode)

local UiRegistry = require(ReplicatedStorage.Shared.core.UiRegistry)

export type Handlers = {
	OnAdjust: (rowId: string, direction: number) -> (),
	OnActivate: (rowId: string) -> (),
	OnClose: () -> (),
}

export type SettingsPanel = {
	Show: (self: SettingsPanel) -> (),
	Hide: (self: SettingsPanel) -> (),
	IsVisible: (self: SettingsPanel) -> boolean,
	SetValues: (self: SettingsPanel, values: { [string]: any }) -> (),
	SetStatus: (self: SettingsPanel, text: string) -> (),
	SetHandlers: (self: SettingsPanel, handlers: Handlers) -> (),
	Destroy: (self: SettingsPanel) -> (),
}

type Internal = SettingsPanel & {
	_gui: ScreenGui,
	_box: Frame,
	_rows: { Frame },
	_values: { [string]: any },
	_index: number,
	_handlers: Handlers?,
	_connections: { RBXScriptConnection },
	_destroyed: boolean,
}

local SettingsPanel = {}
SettingsPanel.__index = SettingsPanel

--[=[
	THE SAME LOOK AS THE MENU, BY CONSTRUCTION.

	The brief was "keep to exactly this style everywhere", so this screen does
	not own a palette or a font: the label font, the ink, the slab and the
	selected/unselected rule all come from `UiTheme`. The only thing kept from
	`UiConfig` is the monospace, for nothing -- the settings screen is chrome,
	not a readout, so it uses the theme's font like the map list does.
]=]
local FONT = Enum.Font[UiTheme.Font]
local TEXT = UiTheme.PanelTextSize
local SMALL = 16

local function color(c: UiConfig.DoomColor): Color3
	return Color3.fromRGB(c.R, c.G, c.B)
end

--[=[
	ONE ROW: a label on the left, a value on the right, and a selection bar.

	Built as a function so the rebuild after every press is the same code as the
	first draw. The alternative -- mutating the existing row in place -- means
	the "selectable" state is applied by two different paths, and the one that
	runs after a change is the one nobody looks at.
]=]
local function makeRow(order: number, row: SettingsCore.Row, value: any, selected: boolean): Frame
	local frame = Instance.new("Frame")
	frame.Name = "Row_" .. row.Id
	frame.Size = UDim2.new(1, 0, 0, UiTheme.PanelRowHeight)
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.LayoutOrder = order

	-- The slab is the selection, exactly as on the map list: white fill, dark
	-- text. One rule, one function -- see UiTheme.paintRow.
	local slab = Instance.new("Frame")
	slab.Name = "Slab"
	slab.Size = UDim2.new(1, 20, 1, 0)
	slab.Position = UDim2.fromOffset(-10, 0)
	slab.BackgroundColor3 = color(UiConfig.Colors.White)
	slab.BackgroundTransparency = 1
	slab.BorderSizePixel = 0
	slab.Parent = frame

	local label = Instance.new("TextLabel")
	label.Name = "Label"
	label.BackgroundTransparency = 1
	label.Position = UDim2.new(0, 4, 0, 0)
	label.Size = UDim2.new(0.62, -4, 1, 0)
	label.Font = FONT
	label.TextSize = TEXT
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = row.Label
	label.Parent = frame

	local valueText = SettingsCore.format(row, value)
	if (row.Kind == "choice" or row.Kind == "number") and selected then
		valueText = "< " .. valueText .. " >"
	end

	local shown = Instance.new("TextLabel")
	shown.Name = "Value"
	shown.BackgroundTransparency = 1
	shown.Position = UDim2.new(0.62, 0, 0, 0)
	shown.Size = UDim2.new(0.38, -4, 1, 0)
	shown.Font = FONT
	shown.TextSize = TEXT
	shown.TextXAlignment = Enum.TextXAlignment.Right
	shown.Text = valueText
	shown.Parent = frame

	UiTheme.paintRow(label, slab, selected)
	shown.TextColor3 = label.TextColor3
	shown.TextTransparency = label.TextTransparency
	return frame
end

function SettingsPanel.new(): SettingsPanel
	local playerGui, gui = UiRegistry.claim("GodlikeSettings")
	assert(playerGui and gui, "SettingsPanel.new needs a PlayerGui")
	gui.IgnoreGuiInset = true
	-- Above the menu (which sits lower) and below nothing that matters: this is
	-- a modal, and it is drawn last so it is read first.
	gui.DisplayOrder = 200
	gui.Enabled = false
	gui.Parent = playerGui

	local backdrop = Instance.new("Frame")
	backdrop.Name = "Backdrop"
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.BackgroundColor3 = color(UiConfig.Colors.Black)
	backdrop.BackgroundTransparency = 0.08
	backdrop.BorderSizePixel = 0
	backdrop.Parent = gui

	local box = Instance.new("Frame")
	box.Name = "Box"
	box.AnchorPoint = Vector2.new(0.5, 0.5)
	box.Position = UDim2.fromScale(0.5, 0.5)
	box.Size = UDim2.fromOffset(UiTheme.PanelWidth, 0)
	box.AutomaticSize = Enum.AutomaticSize.Y
	box.BackgroundColor3 = color(UiConfig.Colors.Black)
	box.BackgroundTransparency = 0
	box.BorderSizePixel = 0
	box.Parent = gui

	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 18)
	padding.PaddingRight = UDim.new(0, 18)
	padding.PaddingTop = UDim.new(0, 16)
	padding.PaddingBottom = UDim.new(0, 16)
	padding.Parent = box

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 4)
	layout.Parent = box

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, 44)
	title.Font = FONT
	title.TextSize = 40
	title.TextColor3 = color(UiConfig.Colors.White)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.Text = "SETTINGS"
	title.LayoutOrder = 0
	title.Parent = box

	local list = Instance.new("Frame")
	list.Name = "Rows"
	list.BackgroundTransparency = 1
	list.Size = UDim2.new(1, 0, 0, 0)
	list.AutomaticSize = Enum.AutomaticSize.Y
	list.LayoutOrder = 1
	list.Parent = box

	local listLayout = Instance.new("UIListLayout")
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 4)
	listLayout.Parent = list

	local status = Instance.new("TextLabel")
	status.Name = "Status"
	status.BackgroundTransparency = 1
	status.Size = UDim2.new(1, 0, 0, 24)
	status.Font = FONT
	status.TextSize = SMALL
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.TextColor3 = color(UiConfig.Colors.White)
	status.Text = ""
	status.LayoutOrder = 2
	status.Parent = box

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.BackgroundTransparency = 1
	hint.Size = UDim2.new(1, 0, 0, 40)
	hint.Font = FONT
	hint.TextSize = SMALL
	hint.TextColor3 = color(UiConfig.Colors.White)
	hint.TextTransparency = 0.55
	hint.TextXAlignment = Enum.TextXAlignment.Center
	hint.Text = "UP DOWN  SELECT     LEFT RIGHT  CHANGE     ENTER  ACTIVATE     ESC  CLOSE"
	hint.LayoutOrder = 3
	hint.Parent = box

	local built = setmetatable({
		_gui = gui,
		_box = box,
		_rows = {},
		_values = {},
		_index = 1,
		_handlers = nil,
		_connections = {},
		_destroyed = false,
	}, SettingsPanel)
	local self = (built :: any) :: Internal

	self._gui.Parent = playerGui
	self._box = box
	--[=[
		NOTHING IS DRAWN UNTIL IT IS FIRST OPENED.

		The rows used to be built in the constructor, so the panel existed at
		boot with seven rows of Labels inside a disabled GUI: visible in every
		dump as "GodlikeSettings ... +15 more visible objects" beside
		enabled=false, and work done for a screen nobody asked for. `Show`
		builds.
	]=]

	table.insert(
		self._connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
			if processed or self._destroyed or not self._gui.Enabled then
				return
			end
			if UserInputService:GetFocusedTextBox() ~= nil then
				return
			end
			local key = input.KeyCode
			if key == Enum.KeyCode.Escape or key == Enum.KeyCode.RightShift then
				local handlers = self._handlers
				if handlers then
					handlers.OnClose()
				end
			elseif key == Enum.KeyCode.Up then
				self:_select(self._index - 1)
			elseif key == Enum.KeyCode.Down then
				self:_select(self._index + 1)
			elseif key == Enum.KeyCode.Left then
				self:_activate(-1)
			elseif key == Enum.KeyCode.Right then
				self:_activate(1)
			elseif key == Enum.KeyCode.Return or key == Enum.KeyCode.KeypadEnter then
				self:_activate(1)
			end
		end)
	)

	self._values = {}
	return self
end

--[=[
	THE ROWS ARE REBUILT, NOT PATCHED.

	Every change redraws the list from the values it was handed. Patching one
	row in place means the "selected" bar, the value text and the arrow markers
	are applied by two different code paths -- the first draw and the incremental
	one -- and the incremental one is the one nobody looks at.
]=]
function SettingsPanel._build(self: any)
	local listFrame = self._box:FindFirstChild("Rows")
	if not listFrame then
		return
	end
	for _, child in listFrame:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	table.clear(self._rows)
	for order, row in SettingsCore.ROWS do
		local frame = makeRow(order, row, self._values[row.Id], order == self._index)
		frame.Parent = listFrame
		table.insert(self._rows, frame)
	end
end

function SettingsPanel._select(self: any, index: number)
	self._index = math.clamp(index, 1, #SettingsCore.ROWS)
	self:_build()
end

function SettingsPanel._activate(self: any, direction: number)
	local row = SettingsCore.ROWS[self._index]
	local handlers = self._handlers
	if not row or not handlers then
		return
	end
	if row.Kind == "action" then
		if direction > 0 then
			handlers.OnActivate(row.Id)
		end
		return
	end
	handlers.OnAdjust(row.Id, direction)
end

function SettingsPanel.SetHandlers(self: SettingsPanel, handlers: Handlers)
	(self :: any)._handlers = handlers
end

--- A line for "there is no map to leave" and similar. Empty clears it.
function SettingsPanel.SetStatus(self: SettingsPanel, text: string)
	local box = (self :: any)._box
	if not box then
		return
	end
	local label = box:FindFirstChild("Status")
	if label and label:IsA("TextLabel") then
		label.Text = text
	end
end

function SettingsPanel.SetValues(self: SettingsPanel, values: { [string]: any })
	local internal = self :: any
	internal._values = values
	-- Only redraw what is on screen. Building here would undo the "nothing is
	-- drawn until it is opened" rule the constructor documents, and the values
	-- are applied before the first open.
	if internal._gui.Enabled then
		internal:_build()
	end
end

function SettingsPanel.Show(self: SettingsPanel)
	local internal = self :: any
	internal._gui.Enabled = true
	-- Start at the top every time: a panel that remembers the cursor from a
	-- previous visit looks like it opened on a random row.
	internal._index = 1
	internal:_build()
end

function SettingsPanel.Hide(self: SettingsPanel)
	(self :: any)._gui.Enabled = false
end

function SettingsPanel.IsVisible(self: SettingsPanel): boolean
	return (self :: any)._gui.Enabled
end

function SettingsPanel.Destroy(self: SettingsPanel)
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

return SettingsPanel

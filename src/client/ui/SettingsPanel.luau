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
	--- nil when the panel is embedded in the menu: there is no ScreenGui of its
	--- own, only the frame it was handed.
	_gui: ScreenGui?,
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
	not a readout, so it uses the theme's font like the map list does. The
	module is no longer required here at all: the last two things it was asked
	for were a white and a black, and both are in the theme.
]=]
--[=[
	THE SETTINGS TABLE IS A VGUI SHEET TOO.

	It used to be a black box with white type, and its only colours came from
	`UiConfig.Colors.White` and `UiConfig.Colors.Black` -- two entries whose
	names say what they are, which is why this screen was the last one still
	painting a black page after every other screen moved to the sheet.

	The rows keep the map list's grammar (`UiTheme.paintRow`: a white slab with
	black text when selected), because that is the one thing both designs
	agree on and it works in both.
]=]
local FONT = UiTheme.font(UiTheme.Font)
local MONO = UiTheme.font(UiTheme.HudFont)
local TEXT = UiTheme.PanelTextSize
local SMALL = UiTheme.HeaderTextSize

local SHEET = UiTheme.color(UiTheme.Palette.MenuSheet)
local INK = UiTheme.color(UiTheme.Palette.Ink)
local ORANGE = UiTheme.color(UiTheme.Palette.HudOrange)
local WASH = UiTheme.color(UiTheme.Palette.Background)
local BEVEL_DARK = UiTheme.color(UiTheme.Palette.BevelDark)
local BEVEL_LIGHT = UiTheme.color(UiTheme.Palette.BevelLight)
local TITLE_BAR = UiTheme.color(UiTheme.Palette.MenuTitleBar)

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

	-- The slab is the selection, exactly as on the map list: the scheme's gold
	-- fill, dark text. One rule, one function -- see UiTheme.paintRow, which
	-- paints with this same `Palette.Selection`. The line below used to read
	-- `Palette.Slab`, a key the theme dropped when the white slab became gold:
	-- `UiTheme.color(nil)` throws, so the first row built took the panel down.
	local slab = Instance.new("Frame")
	slab.Name = "Slab"
	slab.Size = UDim2.new(1, 20, 1, 0)
	slab.Position = UDim2.fromOffset(-10, 0)
	slab.BackgroundColor3 = UiTheme.color(UiTheme.Palette.Selection)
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

	--[=[
		A CHANGEABLE ROW SHOWS ITS ARROWS ONLY WHEN IT IS SELECTED.

		The reference does this: an option you can change shows `< value >` only
		under the cursor, and the rest of the list is quiet. It is also what
		makes a 7-row dialog readable -- fourteen chevrons at rest is a wall of
		punctuation.
	]=]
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
	--[=[
		THE VALUE IS THE THING THAT CHANGES, SO IT IS THE THING IN OCHRE.

		`paintRow` colours the label; the value keeps the HUD ochre unless the
		row is selected, in which case it inherits the dark ink of the gold
		slab. That split -- a name in paper, a value in ochre -- is the same one
		the HUD uses between `PEAK` and its number.
	]=]
	shown.TextColor3 = if selected then label.TextColor3 else ORANGE
	shown.TextTransparency = label.TextTransparency
	label.Font = FONT
	shown.Font = MONO
	return frame
end

--[=[
	EMBEDDED OR A MODAL, AND WHY BOTH.

	The settings were a modal on RightShift. They are now one TAB of the game
	menu on the tilde, and a tab cannot paint a full-screen backdrop over the
	page it is a tab of. So the same widget draws itself in one of two places:

	  * with a `parent` argument -- inside the menu's content area, no backdrop,
	    no box of its own, no display order of its own;
	  * without one -- the old modal, which is still what the first second of
	    the session uses and what a future "open settings from the roster"
	    would use.

	The alternative was a second settings widget, and two screens drawing the
	same rows is two screens that disagree the first time a row changes.
]=]

---@param parent Frame? draw inside this instead of on a page of its own
function SettingsPanel.new(parent: Frame?): SettingsPanel
	local playerGui, gui
	local backdrop: Frame? = nil
	local box: Frame

	if parent then
		-- Embedded: the page belongs to the menu, and this widget owns nothing
		-- outside the frame it was handed.
		gui = nil :: any
		box = Instance.new("Frame")
		box.Name = "SettingsTab"
		box.Size = UDim2.new(1, 0, 0, 0)
		box.AutomaticSize = Enum.AutomaticSize.Y
		box.BackgroundTransparency = 1
		box.BorderSizePixel = 0
		box.Parent = parent
	else
		playerGui, gui = UiRegistry.claim("GodlikeSettings")
		assert(playerGui and gui, "SettingsPanel.new needs a PlayerGui")
		gui.IgnoreGuiInset = true
		-- Above the menu (which sits lower) and below nothing that matters: this
		-- is a modal, and it is drawn last so it is read first.
		gui.DisplayOrder = 200
		gui.Enabled = false
		gui.Parent = playerGui

		box = Instance.new("Frame")
		box.Name = "Box"
		box.AnchorPoint = Vector2.new(0.5, 0.5)
		box.Position = UDim2.fromScale(0.5, 0.5)
		box.Size = UDim2.fromOffset(UiTheme.PanelWidth, 0)
		box.AutomaticSize = Enum.AutomaticSize.Y
		box.BackgroundColor3 = SHEET
		box.BackgroundTransparency = 0
		box.BorderSizePixel = 0
		box.Parent = gui :: any

		--[=[
			THE MODAL GETS THE SAME BEVEL AND TITLE BAR AS EVERY OTHER WINDOW.

			One pixel: light on the top and left, dark on the bottom and right.
			Without it the settings box is the only panel in the place with no
			edge, and on the sheet colour it disappears into the wash behind it.

			The band across the top is what makes it a WINDOW rather than a
			floating pile of rows -- the same band the main menu and the game
			menu wear, in the same colour.
		]=]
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
			line.Parent = box
		end

		local band = Instance.new("Frame")
		band.Name = "TitleBar"
		band.Position = UDim2.new(0, bevelWidth, 0, bevelWidth)
		band.Size = UDim2.new(1, -bevelWidth * 2, 0, UiTheme.TitleBarHeight)
		band.BackgroundColor3 = TITLE_BAR
		band.BorderSizePixel = 0
		band.Parent = box

		local bandTitle = Instance.new("TextLabel")
		bandTitle.Name = "BandTitle"
		bandTitle.Position = UDim2.fromOffset(5, 0)
		bandTitle.Size = UDim2.new(1, -10, 1, 0)
		bandTitle.BackgroundTransparency = 1
		bandTitle.Font = UiTheme.font(UiTheme.FontBold)
		bandTitle.TextSize = UiTheme.TitleSize
		bandTitle.TextColor3 = INK
		bandTitle.TextXAlignment = Enum.TextXAlignment.Left
		bandTitle.TextYAlignment = Enum.TextYAlignment.Center
		bandTitle.Text = "OPTIONS"
		bandTitle.Parent = band
	end

	-- The modal's dimmed page. Embedded, the menu's own sheet is already there.
	if not parent and gui then
		backdrop = Instance.new("Frame")
		backdrop.Name = "Backdrop"
		backdrop.Size = UDim2.fromScale(1, 1)
		backdrop.BackgroundColor3 = WASH
		backdrop.BackgroundTransparency = 0.08
		backdrop.BorderSizePixel = 0
		backdrop.Parent = gui
	end

	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 9)
	padding.PaddingRight = UDim.new(0, 9)
	-- Below the title band when there is one; the embedded tab has the game
	-- menu's own band above it and needs no second one.
	padding.PaddingTop = UDim.new(0, if parent then 4 else UiTheme.TitleBarHeight + 6)
	padding.PaddingBottom = UDim.new(0, 6)
	padding.Parent = box

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 2)
	layout.Parent = box

	--[=[
		THE TITLE IS A 13 PX WINDOW TITLE, NOT A 40 PX POSTER.

		The rejected settings dialog had a 40 px centred heading -- the same
		mistake as the menu's 64 px one, in the same redesign. A dialog's title
		is one short line in the title bar, which is what the modal draws above
		this box and what the embedded tab already has in the game menu's bar.
	]=]
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Size = UDim2.new(1, 0, 0, UiTheme.TitleSize + 4)
	title.Font = FONT
	title.TextSize = UiTheme.TitleSize
	title.TextColor3 = ORANGE
	title.TextXAlignment = Enum.TextXAlignment.Left
	-- Embedded, the tab already says SETTINGS; the page must not say it twice.
	title.Text = if parent then "" else "OPTIONS"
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
	status.Size = UDim2.new(1, 0, 0, 14)
	status.Font = MONO
	status.TextSize = SMALL
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.TextColor3 = INK
	status.Text = ""
	status.LayoutOrder = 2
	status.Parent = box

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.BackgroundTransparency = 1
	hint.Size = UDim2.new(1, 0, 0, 14)
	hint.Font = MONO
	hint.TextSize = SMALL
	hint.TextColor3 = INK
	hint.TextTransparency = 0.55
	hint.TextXAlignment = Enum.TextXAlignment.Center
	hint.Text = "UP DOWN  SELECT     LEFT RIGHT  CHANGE     ENTER  ACTIVATE     ESC  CLOSE"
	if parent then
		hint.Text = "UP DOWN  SELECT     LEFT RIGHT  CHANGE     ENTER  ACTIVATE"
	end
	hint.LayoutOrder = 3
	hint.Parent = box

	local built = setmetatable({
		_gui = gui,
		_embedded = parent ~= nil,
		_shown = false,
		_box = box,
		_rows = {},
		_values = {},
		_index = 1,
		_handlers = nil,
		_connections = {},
		_destroyed = false,
	}, SettingsPanel)
	local self = (built :: any) :: Internal

	if gui then
		self._gui.Parent = playerGui :: any
	end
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
			if processed or self._destroyed then
				return
			end
			-- The modal is gated by its own GUI being enabled; the embedded tab
			-- is only live while the menu's settings tab is the shown one, and
			-- that is what `IsVisible` answers.
			if not self:IsVisible() then
				return
			end
			if UserInputService:GetFocusedTextBox() ~= nil then
				return
			end
			local key = input.KeyCode
			-- Escape only. Right Shift used to close this too, and it is now
			-- unbound everywhere: a panel closed by a key that opens nothing
			-- is a key the player has to remember for no reason.
			if key == Enum.KeyCode.Escape then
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
	--[=[
		ONLY REDRAW WHAT IS ON SCREEN, AND ASK THE FLAG THAT KNOWS.

		This read `_gui.Enabled` and the embedded tab does not have a `_gui` at
		all -- so the first settings load, which happens BEFORE the menu is ever
		opened, raised "attempt to index nil with 'Enabled'" and took
		`GameMenuService.Start` down with it. `_shown` is the flag both shapes
		own, which is the same reason `IsVisible` reads it. Registered while
		nothing is shown, this function now does nothing at all, which is the
		contract the constructor documents.
	]=]
	if internal._shown then
		internal:_build()
	end
end

--[=[
	SHOWN IS NOT THE SAME AS ENABLED, ONCE THERE ARE TWO HOMES.

	The modal is shown by enabling its GUI. The embedded tab lives inside a
	parent that decides whether it is on screen, so `_shown` is the flag both
	shapes read -- and `IsVisible` answers from it rather than from a GUI the
	embedded one does not have.
]=]

function SettingsPanel.Show(self: SettingsPanel)
	local internal = self :: any
	internal._shown = true
	if internal._gui then
		internal._gui.Enabled = true
	end
	-- Start at the top every time: a panel that remembers the cursor from a
	-- previous visit looks like it opened on a random row.
	internal._index = 1
	internal:_build()
end

function SettingsPanel.Hide(self: SettingsPanel)
	local internal = self :: any
	internal._shown = false
	if internal._gui then
		internal._gui.Enabled = false
	end
end

function SettingsPanel.IsVisible(self: SettingsPanel): boolean
	return (self :: any)._shown == true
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
	if internal._embedded then
		-- The box is ours; the page it sits on is not.
		internal._box:Destroy()
	else
		internal._gui:Destroy()
	end
end

return SettingsPanel

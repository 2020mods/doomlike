--!strict

--[=[

	THE WEAPON IN THE CORNER OF THE VIEW.

	The whole of the visual weapon system for now: a sprite at the bottom of
	the screen drawn out of flat rectangles, bobbing with speed, kicking on a
	fire, flashing at the muzzle. No image assets, no viewport frames, no 3D
	models.

	WHY RECTANGLES AND NOT AN IMAGE.

	An `ImageLabel` needs an asset id that has to be uploaded, reviewed and can
	404 -- and the place already has a habit of relying on something outside the
	repository that then goes missing (a `Sound` in the dump failed with "Asset
	type does not match requested type"). Rectangles are the same drawing in
	code: they cannot fail to load, they scale with the window, and every one of
	them is a line a reader can change.

	The shapes are deliberately crude. A parkour map is grey boxes; a gun drawn
	from three boxes at 45 degrees is in the same visual language, and a
	detailed sprite would be the only detailed object in the place.

	WHY THIS WIDGET KNOWS NOTHING.

	It draws what it is told: a slot to show, an offset from the bob, a flag
	for the flash. The decisions -- which slot, how fast the bob, when a shot
	happened -- are `Loadout`'s, and they are the parts a test can reach. This
	file is the part that cannot be tested without a screen, so it holds as
	little as possible.

]=]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local UiRegistry = require(Shared:WaitForChild("core"):WaitForChild("UiRegistry"))
local UiTheme = require(Shared:WaitForChild("config"):WaitForChild("UiTheme"))
local Vgui = require(Shared:WaitForChild("config"):WaitForChild("Vgui"))
local WeaponSlots = require(Shared:WaitForChild("config"):WaitForChild("WeaponSlots"))

export type WeaponPanel = {
	SetWeapon: (self: WeaponPanel, slot: WeaponSlots.Slot, id: string) -> (),
	Render: (self: WeaponPanel, bobX: number, bobY: number, flashing: boolean) -> (),
	Flash: (self: WeaponPanel) -> (),
	Raise: (self: WeaponPanel) -> (),
	SetVisible: (self: WeaponPanel, visible: boolean) -> (),
	Destroy: (self: WeaponPanel) -> (),
}

type Piece = { X: number, Y: number, W: number, H: number, Tone: string }

type Internal = WeaponPanel & {
	_gui: ScreenGui,
	_frame: Frame,
	_sprite: Frame,
	_pieces: { Frame },
	_ammo: TextLabel,
	_flash: Frame,
	_rows: { [any]: { slab: Frame, text: TextLabel } },
	_slot: any,
	_visible: boolean,
	_raiseAt: number,
}

local WeaponPanel = {}
WeaponPanel.__index = WeaponPanel

--[=[
	THE PIECES. Each weapon is a handful of rectangles in a 160 x 120 box whose
	origin is the bottom-left of the sprite, measured from the bottom-centre of
	the screen. Tones are `Light`, `Body`, `Dark`; the palette below colours
	them.

	Positions are deliberately not symmetric -- a gun that is a perfect
	rectangle looks like a missing texture, and three asymmetric boxes read as
	a grip, a barrel and a stock at any size.
]=]
local SHAPES: { [string]: { Piece } } = {
	KNIFE = {
		{ X = 54, Y = 18, W = 6, H = 26, Tone = "Dark" },
		{ X = 54, Y = 40, W = 40, H = 7, Tone = "Body" },
		{ X = 86, Y = 41, W = 32, H = 4, Tone = "Light" },
		{ X = 118, Y = 39, W = 10, H = 3, Tone = "Light" },
		{ X = 52, Y = 4, W = 10, H = 14, Tone = "Dark" },
	},
	PISTOL = {
		{ X = 62, Y = 34, W = 44, H = 10, Tone = "Body" },
		{ X = 100, Y = 36, W = 18, H = 5, Tone = "Light" },
		{ X = 62, Y = 44, W = 16, H = 5, Tone = "Dark" },
		{ X = 66, Y = 10, W = 12, H = 26, Tone = "Dark" },
		{ X = 78, Y = 14, W = 10, H = 20, Tone = "Body" },
	},
	SHOTGUN = {
		{ X = 30, Y = 36, W = 88, H = 9, Tone = "Body" },
		{ X = 30, Y = 45, W = 60, H = 5, Tone = "Light" },
		{ X = 112, Y = 37, W = 16, H = 6, Tone = "Light" },
		{ X = 46, Y = 12, W = 14, H = 44, Tone = "Dark" },
		{ X = 60, Y = 18, W = 26, H = 18, Tone = "Body" },
		{ X = 92, Y = 28, W = 22, H = 8, Tone = "Dark" },
	},
	RIFLE = {
		{ X = 26, Y = 38, W = 100, H = 8, Tone = "Body" },
		{ X = 34, Y = 46, W = 46, H = 4, Tone = "Light" },
		{ X = 20, Y = 34, W = 20, H = 6, Tone = "Dark" },
		{ X = 52, Y = 16, W = 10, H = 22, Tone = "Dark" },
		{ X = 62, Y = 14, W = 26, H = 26, Tone = "Body" },
		{ X = 112, Y = 40, W = 22, H = 10, Tone = "Dark" },
		{ X = 132, Y = 42, W = 8, H = 6, Tone = "Dark" },
	},
	LAUNCHER = {
		{ X = 22, Y = 30, W = 104, H = 16, Tone = "Body" },
		{ X = 22, Y = 44, W = 104, H = 4, Tone = "Light" },
		{ X = 118, Y = 32, W = 10, H = 12, Tone = "Dark" },
		{ X = 54, Y = 18, W = 12, H = 14, Tone = "Dark" },
		{ X = 66, Y = 10, W = 34, H = 22, Tone = "Body" },
		{ X = 76, Y = 14, W = 14, H = 8, Tone = "Light" },
	},
}

--[=[
	ONE COLOUR, THREE WEIGHTS -- THE SAME RULE AS THE MENU.

	The menu is white text at three opacities and one white slab; a gun in four
	colours would be the only coloured object in the place. So the sprite is a
	single light grey at three tones, and the SILHOUETTE is what tells a knife
	from a launcher. That is also how a pixel-art weapon reads at this size.
]=]
--[=[
	THE TONES ARE GUN METAL, NOT PORCELAIN.

	The previous sprite was three greys between 84 and 235, which is a white
	plastic object at the bottom of a grey screen. A GoldSrc viewmodel is dark:
	the T model's shotgun in the reference reads as almost black with a thin
	highlight along the top of the barrel.

	Keeping one hue and three weights is still the rule -- the SILHOUETTE tells
	the knife from the launcher, and that is what a crude sprite can honestly
	do. What changed is the range: 30 to 120 instead of 84 to 235, so the gun
	sits DARKER than the world behind it and reads as an object in front of it.
]=]
local TONES: { [string]: Color3 } = {
	Light = Color3.fromRGB(122, 126, 132),
	Body = Color3.fromRGB(72, 76, 82),
	Dark = Color3.fromRGB(30, 33, 37),
}

--- The one colour a muzzle flash is allowed to be: the HUD ochre, so the flash
--- and the numbers are the same interface. It is the only warm pixel on
--- screen, which is why a 60 ms flash is enough to read.
local FLASH_COLOR = UiTheme.color(UiTheme.Palette.HudOrange)

-- The sprite's scale: one unit of the shapes above is this many pixels. The
-- sprite is anchored bottom-centre and grows upward, so a small window shrinks
-- it and a large one does not push it over the view.
local UNIT = 3

local function piece(parent: Instance, shape: Piece): Frame
	local frame = Instance.new("Frame")
	frame.Name = "Piece"
	frame.AnchorPoint = Vector2.new(0, 1)
	frame.Position = UDim2.new(0, shape.X * UNIT, 1, -(100 - shape.Y) * UNIT)
	frame.Size = UDim2.fromOffset(shape.W * UNIT, shape.H * UNIT)
	frame.BackgroundColor3 = TONES[shape.Tone] or TONES.Body
	frame.BorderSizePixel = 0
	frame.Parent = parent
	return frame
end

--- The muzzle: where the flash goes, per weapon. It is the far end of the
--- longest horizontal piece, which is where a barrel is.
local function muzzleFor(id: string): UDim2
	local shape = SHAPES[id]
	if not shape then
		return UDim2.new(0.5, 0, 0.5, 0)
	end
	local right, top = 0, 0
	for _, p in shape do
		if p.X + p.W > right then
			right = p.X + p.W
			top = p.Y + p.H
		end
	end
	return UDim2.new(0, right * UNIT, 1, -(100 - top) * UNIT)
end

function WeaponPanel.new(): WeaponPanel
	local playerGui, gui = UiRegistry.claim("GodlikeWeapon")
	assert(playerGui and gui, "WeaponPanel.new needs a PlayerGui")

	gui.DisplayOrder = 40
	gui.ResetOnSpawn = false
	gui.Enabled = false

	--[=[
		THE SPRITE BOX IS 160 x 120 UNITS, ANCHORED BOTTOM-CENTRE, AND A
		`Frame`'s Position IS ITS TOP-LEFT CORNER.

		So the box hangs below the screen by its full height and the sprite
		sits inside it, bottom-aligned. The first version anchored the box at
		its own bottom and positioned it at Y = 1, which is the same thing only
		if Position were the anchor point -- it is not, and the gun was drawn
		some 360 px below the window.
	]=]
	local frame = Instance.new("Frame")
	frame.Name = "Viewmodel"
	frame.Position = UDim2.new(0.5, 0, 1, 0)
	frame.Size = UDim2.fromOffset(160 * UNIT, 120 * UNIT)
	frame.BackgroundTransparency = 1
	frame.Parent = gui

	local inner = Instance.new("Frame")
	inner.Name = "Sprite"
	inner.AnchorPoint = Vector2.new(0.5, 1)
	inner.Position = UDim2.fromOffset(80 * UNIT, 120 * UNIT)
	inner.Size = UDim2.fromOffset(160 * UNIT, 120 * UNIT)
	inner.BackgroundTransparency = 1
	inner.Parent = frame

	-- The flash is created once and moved, rather than created per shot: a
	-- 60 ms effect that allocates is an effect that occasionally misses a frame.
	local flash = Instance.new("Frame")
	flash.Name = "MuzzleFlash"
	flash.AnchorPoint = Vector2.new(0.5, 0.5)
	flash.Size = UDim2.fromOffset(26, 26)
	flash.BackgroundColor3 = FLASH_COLOR
	flash.BackgroundTransparency = 1
	flash.BorderSizePixel = 0
	flash.Parent = inner

	--[=[
		THE WEAPON LIST IS A VGUI WINDOW, BECAUSE THAT IS WHAT IT IS IN CS 1.6.

		Pressing 1..5 in Counter-Strike puts a small dark window in the bottom
		right with one line per carried weapon; the held one is marked. The
		previous version of this widget was a single ochre line of text at the
		very edge of the screen, which is neither a list nor a window -- it was
		a legend, and a legend is something you read once and then ignore.

		The window has the same bevel, title bar and row grammar as the main
		menu and the scoreboard, because it is the same interface. One window,
		filled at construction: the list of weapons never changes length.

		`1  KNIFE` / `2  PISTOL` / ... with the held slot's row filled gold.
	]=]
	local slotWindow = Instance.new("Frame")
	slotWindow.Name = "WeaponWindow"
	slotWindow.AnchorPoint = Vector2.new(1, 1)
	slotWindow.Position = UDim2.new(1, -UiTheme.HudMargin, 1, -(UiTheme.HudMargin + 14))
	slotWindow.Size = UDim2.fromOffset(124, 0)
	slotWindow.AutomaticSize = Enum.AutomaticSize.Y
	slotWindow.BackgroundColor3 = UiTheme.color(UiTheme.Palette.MenuSheet)
	slotWindow.BackgroundTransparency = 0.25
	slotWindow.BorderSizePixel = 0
	slotWindow.ZIndex = 4
	slotWindow.Parent = gui

	local slotBevel = Vgui.bevel({ X = 0, Y = 0, W = 1, H = 1 }, UiTheme.BevelWidth)
	for _, spec in
		{
			{ name = "BevelTop", rect = slotBevel.top, colour = UiTheme.color(UiTheme.Palette.BevelLight) },
			{ name = "BevelLeft", rect = slotBevel.left, colour = UiTheme.color(UiTheme.Palette.BevelLight) },
			{ name = "BevelBottom", rect = slotBevel.bottom, colour = UiTheme.color(UiTheme.Palette.BevelDark) },
			{ name = "BevelRight", rect = slotBevel.right, colour = UiTheme.color(UiTheme.Palette.BevelDark) },
		}
	do
		local line = Instance.new("Frame")
		line.Name = spec.name
		line.Position = UDim2.fromScale(spec.rect.X, spec.rect.Y)
		line.Size = UDim2.fromScale(spec.rect.W, spec.rect.H)
		line.BackgroundColor3 = spec.colour
		line.BorderSizePixel = 0
		line.ZIndex = 5
		line.Parent = slotWindow
	end

	local slotBar = Instance.new("Frame")
	slotBar.Name = "TitleBar"
	slotBar.Position = UDim2.new(0, UiTheme.BevelWidth, 0, UiTheme.BevelWidth)
	slotBar.Size = UDim2.new(1, -UiTheme.BevelWidth * 2, 0, UiTheme.TitleBarHeight)
	slotBar.BackgroundColor3 = UiTheme.color(UiTheme.Palette.MenuTitleBar)
	slotBar.BorderSizePixel = 0
	slotBar.ZIndex = 5
	slotBar.Parent = slotWindow

	local slotTitle = Instance.new("TextLabel")
	slotTitle.Name = "Title"
	slotTitle.Position = UDim2.fromOffset(4, 0)
	slotTitle.Size = UDim2.new(1, -8, 1, 0)
	slotTitle.BackgroundTransparency = 1
	slotTitle.Font = UiTheme.font(UiTheme.Font)
	slotTitle.TextSize = UiTheme.HeaderTextSize
	slotTitle.TextColor3 = UiTheme.color(UiTheme.Palette.Ink)
	slotTitle.TextXAlignment = Enum.TextXAlignment.Left
	slotTitle.TextYAlignment = Enum.TextYAlignment.Center
	slotTitle.Text = "Weapons"
	slotTitle.ZIndex = 6
	slotTitle.Parent = slotBar

	local slotList = Instance.new("Frame")
	slotList.Name = "Items"
	slotList.Position = UDim2.new(0, 0, 0, UiTheme.BevelWidth + UiTheme.TitleBarHeight + 2)
	slotList.Size = UDim2.new(1, 0, 0, 0)
	slotList.AutomaticSize = Enum.AutomaticSize.Y
	slotList.BackgroundTransparency = 1
	slotList.ZIndex = 5
	slotList.Parent = slotWindow

	--[=[
		THE ROW TABLE IS DECLARED BEFORE THE OBJECT THAT HOLDS IT.

		`_rows = slotRows` used to sit above `local slotRows`. A local does not
		exist before its own statement, so the name resolved to a GLOBAL of the
		same spelling -- nil -- and the panel was built with `_rows = nil`. It
		parsed, it constructed, and the first `SetWeapon` died in `_paint` on
		"attempt to iterate over a nil value", which took `Loadout.Start` with
		it: no digits, no click, no viewmodel.

		Keyed by slot NUMBER, because that is what `_paint` compares against.
	]=]
	local slotRows: { [number]: { slab: Frame, text: TextLabel } } = {}

	local self = (setmetatable({
		_gui = gui,
		_frame = frame,
		_sprite = inner,
		_pieces = {},
		_ammo = nil :: any,
		_flash = nil :: any,
		_slot = nil,
		_visible = false,
		_raiseAt = 0,
		_rows = slotRows,
	}, WeaponPanel) :: any) :: Internal
	self._flash = flash

	-- One row per weapon, built once. The gold fill is a slab under the text,
	-- the same pair the map list uses, so "this one is held" means the same
	-- thing on both screens.
	local rowHeight = UiTheme.RowHeight
	for index, slot in WeaponSlots.SLOTS do
		local row = Instance.new("Frame")
		row.Name = "Slot_" .. slot.Number
		row.Position = UDim2.fromOffset(0, (index - 1) * rowHeight)
		row.Size = UDim2.new(1, 0, 0, rowHeight)
		row.BackgroundTransparency = 1
		row.ZIndex = 5
		row.Parent = slotList

		local slab = Instance.new("Frame")
		slab.Name = "Slab"
		slab.Position = UDim2.fromOffset(2, 1)
		slab.Size = UDim2.new(1, -4, 0, rowHeight - 2)
		slab.BackgroundColor3 = UiTheme.color(UiTheme.Palette.Selection)
		slab.BackgroundTransparency = 1
		slab.BorderSizePixel = 0
		slab.ZIndex = 5
		slab.Parent = row

		local text = Instance.new("TextLabel")
		text.Name = "Label"
		text.Position = UDim2.fromOffset(5, 0)
		text.Size = UDim2.new(1, -8, 1, 0)
		text.BackgroundTransparency = 1
		text.Font = UiTheme.font(UiTheme.Font)
		text.TextSize = UiTheme.RowSize
		text.TextColor3 = UiTheme.color(UiTheme.Palette.Ink)
		text.TextXAlignment = Enum.TextXAlignment.Left
		text.TextYAlignment = Enum.TextYAlignment.Center
		text.Text = string.format("%d  %s", slot.Number, slot.Name)
		text.ZIndex = 6
		text.Parent = row

		slotRows[slot.Number] = { slab = slab, text = text }
	end
	slotList.Size = UDim2.new(1, 0, 0, #WeaponSlots.SLOTS * rowHeight + 4)
	slotWindow.Size = UDim2.fromOffset(
		124,
		UiTheme.BevelWidth * 2 + UiTheme.TitleBarHeight + 2 + #WeaponSlots.SLOTS * rowHeight + 6
	)

	gui.Parent = playerGui
	return self
end

--- Draw the shapes for `id`, replacing whatever was there.
function WeaponPanel.SetWeapon(self: Internal, slot: WeaponSlots.Slot, id: string)
	for _, pieceFrame in self._pieces do
		pieceFrame:Destroy()
	end
	self._pieces = {}
	self._slot = slot

	local shape = SHAPES[id] or SHAPES.PISTOL
	for _, item in shape do
		table.insert(self._pieces, piece(self._frame, item))
	end

	if self._flash then
		self._flash.Position = UDim2.new(muzzleFor(id).X.Scale, muzzleFor(id).X.Offset, muzzleFor(id).Y.Scale, muzzleFor(id).Y.Offset)
	end
	self:_paint(slot.Number)
end

--[=[
	PAINT THE HELD ROW, AND ONLY THE HELD ROW.

	The window is filled once and then only the slabs change, because the list
	of five weapons never changes. Painting it through `UiTheme.paintRow` keeps
	"held" and "selected" the same visual fact as everywhere else.
]=]
---@param self Internal
---@param number number the held slot's digit
function WeaponPanel._paint(self: Internal, number: number)
	for key, row in self._rows do
		UiTheme.paintRow(row.text, row.slab, key == number)
	end
end

--- Offset the whole sprite by the bob and the kick. `bobY` is positive downward.
function WeaponPanel.Render(self: Internal, bobX: number, bobY: number, flashing: boolean)
	local sprite = self._sprite
	sprite.Position = UDim2.new(0.5, bobX, 1, bobY)
	if self._flash then
		self._flash.BackgroundTransparency = if flashing then 0.35 else 1
	end
end

--- One flicker of the muzzle. Kept for a future muzzle-flash image; the flash
--- itself is driven by `Render`'s flag, so this only makes sure the frame
--- after the shot shows it even if no Render lands in between.
function WeaponPanel.Flash(self: Internal)
	if self._flash then
		self._flash.BackgroundTransparency = 0.35
	end
end

--- Slide the weapon back in, from below. Called when a slot is picked, which
--- is otherwise an instant swap that reads as the sprite teleporting.
function WeaponPanel.Raise(self: Internal)
	self._raiseAt = os.clock()
end

function WeaponPanel.SetVisible(self: Internal, visible: boolean)
	if self._visible == visible then
		return
	end
	self._visible = visible
	self._gui.Enabled = visible
end

function WeaponPanel.Destroy(self: Internal)
	self._gui:Destroy()
end

return WeaponPanel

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
	_note: TextLabel,
	_flash: Frame,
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

	local self = (setmetatable({
		_gui = gui,
		_frame = frame,
		_sprite = inner,
		_pieces = {},
		_ammo = nil :: any,
		_note = nil :: any,
		_flash = nil :: any,
		_slot = nil,
		_visible = false,
		_raiseAt = 0,
	}, WeaponPanel) :: any) :: Internal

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
	self._flash = flash

	--[=[
		THE SLOT STRIP: THE FIVE WEAPONS, THE HELD ONE AT FULL WEIGHT.

		This is the CS 1.6 weapon list in the bottom right, and it is the one
		place the digits 1..5 exist on screen -- without it the numbers are a
		guess. It replaces a single faint grey label that named the current
		weapon and said nothing about the other four.

		One label with the whole list, not five frames: the list only changes
		when the player switches, so a line of text is the cheapest thing that
		can be redrawn on a keypress. The held slot is bracketed rather than
		coloured differently, because colour is used for "you are losing speed"
		elsewhere on this screen.

		`[1 KNIFE]  2 PISTOL  3 SHOTGUN  4 RIFLE  5 LAUNCHER`
	]=]
	local note = Instance.new("TextLabel")
	note.Name = "WeaponSlots"
	note.AnchorPoint = Vector2.new(1, 1)
	note.Position = UDim2.new(1, -22, 1, -22)
	note.Size = UDim2.fromOffset(620, 20)
	note.BackgroundTransparency = 1
	note.Font = UiTheme.font(UiTheme.HudFont)
	note.TextSize = 15
	note.TextXAlignment = Enum.TextXAlignment.Right
	note.TextYAlignment = Enum.TextYAlignment.Bottom
	note.TextColor3 = UiTheme.color(UiTheme.Palette.HudOrange)
	note.TextTransparency = 0.35
	note.Text = ""
	note.Parent = gui
	self._note = note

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
	self._note.Text = WeaponSlots.strip(id)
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

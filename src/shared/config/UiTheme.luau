--!strict

--[=[
	THE THEME -- the GoldSrc look, in one place.

	This replaces a black-and-white design that was correct for a title screen
	and wrong for a game. A HUD is read in a fraction of a second while the
	player is moving; white-on-nothing type over a bright sky has no edge to
	hold on to, which is what the play-test screenshot showed.

	WHAT THE REFERENCE ACTUALLY IS.

	Counter-Strike 1.6 draws two different things with two different rules:

	  * the IN-GAME HUD -- ammo, health, armour -- is a corner box with a
	    dark translucent background, a thin light border, and OrangeGrey type.
	    There is no outline, no blur, no gradient. Everything is a rectangle.
	  * the VGUI MENUS -- the ones the Escape key opens -- are a grey panel
	    with a bevel, a title bar, and buttons that are grey slabs with black
	    text until you hover them.

	Both rules live here, and both are the same palette. What changed from the
	old theme is not taste, it is contrast: a HUD element is a box with a fill,
	because a box with a fill can be read against any background.

	WHY ORANGE.

	`255, 176, 0` is the GoldSrc HUD ochre. It is the one colour present in
	every CS 1.6 screenshot, at every graphics setting, and it reads against
	both a dark interior and a bright sky. The palette keeps white as well,
	because the menu's secondary type is white in the reference.

	WHY A MODULE AND NOT COLOURS IN EACH WIDGET.

	The brief is "like the GoldSrc VGUI everybody remembers". Five widgets with
	their own copy of the ochre is five slightly different ochres, and the one
	that gets nudged is the one nobody notices. Sizes and colours are declared
	once; the widgets ask.

	NOTHING HERE TOUCHES AN INSTANCE, so every number below can be asserted
	offline -- and `tests/run_luau_tests.mjs` does exactly that.
]=]

export type Palette = {
	Background: { number },
	Ink: { number },
	InkDim: { number },
	InkFaint: { number },
	Slab: { number },
	SlabInk: { number },
	Accent: { number },
	-- The GoldSrc HUD ochre. The HUD's numbers, the timer, the splits.
	HudOrange: { number },
	-- Panels: a fill dark enough to read white on, translucent enough to see
	-- the world behind -- the CS 1.6 HUD box.
	HudPanel: { number },
	HudPanelAlpha: number,
	-- The one-pixel edge around a panel.
	Edge: { number },
	EdgeAlpha: number,
	-- VGUI menu chrome: the grey sheet, its darker bevel, and the button fill.
	MenuSheet: { number },
	MenuBevel: { number },
	MenuButton: { number },
	MenuButtonHot: { number },
	-- The light half of a bevel. The dark half is `MenuBevel`.
	BevelLight: { number },
	-- Damage and the "unranked" warning. Used sparingly: an alarm colour that
	-- appears often stops being an alarm.
	Alert: { number },
}

export type Theme = {
	Palette: Palette,
	-- The chrome font for VGUI panels and menu pages.
	Font: string,
	-- The HUD font: a monospace, because a number that changes every frame
	-- must not change width while it is being read.
	HudFont: string,
	-- A face with a thick, blocky stroke for the one or two numbers that are
	-- the point of the screen (the run timer).
	FontBold: string,

	-- Menu typography.
	TitleSize: number,
	TitleTop: number,
	RowHeight: number,
	RowSize: number,
	RowGap: number,
	Columns: number,
	ListTop: number,
	FooterSize: number,
	FooterMargin: number,
	ImageSize: number,
	ImageMargin: number,
	PanelRowHeight: number,
	PanelTextSize: number,
	PanelWidth: number,
	MenuWidthFraction: number,
	MenuHeightFraction: number,
	TabColumnWidth: number,
	TabHeight: number,
	TabTextSize: number,
	PageTextSize: number,

	-- The VGUI panel's own metrics: a 1 px edge, a title bar, a 2 px bevel.
	BevelWidth: number,
	TitleBarHeight: number,
	HeaderTextSize: number,
	-- The HUD box: padding inside the fill, and the edge.
	HudPadding: number,
	HudEdge: number,
	HudLabelSize: number,
	HudValueSize: number,
	HudBigValueSize: number,
	HudPanelAlphaDefault: number,
}

local Theme: Theme = {
	Palette = {
		Background = { 0, 0, 0 },
		Ink = { 255, 255, 255 },
		--[=[
			SECONDARY TYPE IS NOT GREY-ON-BLACK.

			The reference dims secondary lines by OPACITY, not by hue: the
			words are white, they are just further away. Two entries, two
			weights, and the widgets apply them through `paintRow` or a
			TextTransparency, so the exact greys never get invented ad hoc.
		]=]
		InkDim = { 255, 255, 255 },
		InkFaint = { 255, 255, 255 },
		Slab = { 255, 255, 255 },
		SlabInk = { 0, 0, 0 },
		Accent = { 255, 255, 255 },

		HudOrange = { 255, 176, 0 },
		HudPanel = { 8, 10, 8 },
		HudPanelAlpha = 0.22,
		Edge = { 210, 210, 200 },
		EdgeAlpha = 0.55,
		MenuSheet = { 96, 96, 96 },
		MenuBevel = { 48, 48, 48 },
		MenuButton = { 128, 128, 128 },
		MenuButtonHot = { 172, 172, 172 },
		BevelLight = { 168, 168, 168 },
		Alert = { 200, 64, 48 },
	},

	--[=[
		THE TWO FACES.

		`Code` is the monospace face the engine ships: fixed width, square
		counters, no ligatures. GoldSrc's HUD font is a bitmap monospace and the
		closest honest substitute is this one -- not a geometric sans, which is
		what the previous theme chose for chrome and which reads as a modern app.

		`GothamBold` is kept for the two places the reference uses something
		heavier than a bitmap face: the title of a menu page, and nothing else.
	]=]
	Font = "Gotham",
	HudFont = "Code",
	FontBold = "GothamBold",

	TitleSize = 64,
	TitleTop = 40,
	RowHeight = 30,
	RowSize = 24,
	RowGap = 4,
	Columns = 2,
	ListTop = 200,
	FooterSize = 18,
	FooterMargin = 20,
	ImageSize = 150,
	ImageMargin = 20,
	PanelRowHeight = 28,
	PanelTextSize = 18,
	PanelWidth = 620,
	MenuWidthFraction = 0.82,
	MenuHeightFraction = 0.88,
	TabColumnWidth = 220,
	TabHeight = 34,
	TabTextSize = 18,
	PageTextSize = 17,

	BevelWidth = 2,
	TitleBarHeight = 26,
	HeaderTextSize = 16,
	HudPadding = 6,
	HudEdge = 1,
	HudLabelSize = 12,
	HudValueSize = 18,
	HudBigValueSize = 24,
	HudPanelAlphaDefault = 0.22,
}

---@param rgb { number }
---@return Color3
function Theme.color(rgb: { number }): Color3
	return Color3.fromRGB(rgb[1], rgb[2], rgb[3])
end

---@param fontName string
---@return Enum.Font
function Theme.font(fontName: string): Enum.Font
	return Enum.Font[fontName]
end

--[=[
	HOW A ROW IS DRAWN, IN ONE PLACE.

	A selected row is a filled slab with inverted text; an unselected one is
	bare text. That pair is the whole grammar of the map list, the settings
	rows and the VGUI tab column, so it is defined once:

	  * `selected` -- fill with Slab, tint the text SlabInk;
	  * otherwise -- transparent, text Ink at 0.45 alpha.
]=]
---@param label TextLabel
---@param slab Frame
---@param selected boolean
function Theme.paintRow(label: TextLabel, slab: Frame, selected: boolean)
	local palette = Theme.Palette
	slab.BackgroundColor3 = Theme.color(palette.Slab)
	slab.BackgroundTransparency = if selected then 0 else 1
	label.TextColor3 = Theme.color(if selected then palette.SlabInk else palette.Ink)
	label.TextTransparency = if selected then 0 else 0.45
end

return table.freeze(Theme)

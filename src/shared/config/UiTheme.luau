--!strict

--[=[
	THE THEME -- one place where the look is decided.

	Black. White. One font that is not the code font. A selection is a WHITE
	SLAB with BLACK TEXT on it, not a coloured bar behind grey text.

	WHY A MODULE AND NOT COLORS IN EACH WIDGET.

	The brief was "and keep to exactly this style everywhere", and that is a
	statement about consistency rather than about any one screen. Colours and
	sizes copied into five widgets are five definitions of the same look: the
	first one that gets tweaked is the one nobody notices, and the menu stops
	matching the settings screen for a reason no one can trace.

	The reference: the title is large and centred, maps are plain lowercase-ish
	labels in columns, the selected one is inverted, and the footer carries the
	author mark in the bottom-right corner. Nothing is outlined, nothing is
	boxed, nothing glows. The page is white on black and the selection is the
	only thing that changes colour.

	NOTHING HERE TOUCHES AN INSTANCE, so the numbers can be asserted offline.
]=]

export type Palette = {
	Background: { number },
	Ink: { number },
	InkDim: { number },
	InkFaint: { number },
	Slab: { number },
	SlabInk: { number },
	Accent: { number },
}

export type Theme = {
	Palette: Palette,
	Font: string,
	-- The title is huge and centred; everything else is measured from it.
	TitleSize: number,
	TitleTop: number,
	-- Map list rows.
	RowHeight: number,
	RowSize: number,
	RowGap: number,
	Columns: number,
	ListTop: number,
	-- The footer mark.
	FooterSize: number,
	FooterMargin: number,
	-- The image placeholder in the corner.
	ImageSize: number,
	ImageMargin: number,
	-- Settings and dialogs use the same slab for the selected row.
	PanelRowHeight: number,
	PanelTextSize: number,
	PanelWidth: number,
	-- The tabbed game menu on the tilde.
	MenuWidthFraction: number,
	MenuHeightFraction: number,
	TabColumnWidth: number,
	TabHeight: number,
	TabTextSize: number,
	PageTextSize: number,
}

local Theme: Theme = {
	Palette = {
		Background = { 0, 0, 0 },
		Ink = { 255, 255, 255 },
		-- The unselected labels are not grey-on-black, they are white at a
		-- lower weight: the reference uses one colour and one opacity.
		InkDim = { 255, 255, 255 },
		InkFaint = { 255, 255, 255 },
		Slab = { 255, 255, 255 },
		SlabInk = { 0, 0, 0 },
		Accent = { 255, 255, 255 },
	},

	--[=[
		THE FONT.

		`Code` is the monospace pixel face every other screen was built
		with. The reference is a plain geometric sans, so the menu is set in
		`Gotham`, which ships with the engine and needs no asset. Everything
		in this project that is CHROME follows this; the debug HUD keeps the
		monospace, because a readout of numbers wants a fixed width and is not
		part of the design.
	]=]
	Font = "Gotham",

	TitleSize = 72,
	TitleTop = 44,

	RowHeight = 40,
	RowSize = 34,
	RowGap = 6,
	Columns = 2,
	ListTop = 210,

	FooterSize = 22,
	FooterMargin = 24,

	ImageSize = 190,
	ImageMargin = 26,

	PanelRowHeight = 36,
	PanelTextSize = 22,
	PanelWidth = 620,

	-- The game menu on the tilde: a left column of tabs and a wide content
	-- page. The numbers are the ones a 1280 x 720 window needs for the tab
	-- names to fit on one line, which is the only measurement that matters.
	MenuWidthFraction = 0.82,
	MenuHeightFraction = 0.88,
	TabColumnWidth = 230,
	TabHeight = 44,
	TabTextSize = 24,
	PageTextSize = 19,
}

Theme.Palette.InkDim = { 255, 255, 255 }
Theme.Palette.InkFaint = { 255, 255, 255 }

---@param rgb { number }
---@return Color3
function Theme.color(rgb: { number }): Color3
	return Color3.fromRGB(rgb[1], rgb[2], rgb[3])
end

--[=[
	HOW A ROW IS DRAWN, IN ONE PLACE.

	A selected row is a filled slab with inverted text; an unselected one is
	bare text. That pair is the entire visual grammar of the reference, and it
	is repeated on the map list, in the settings panel and in any future
	dialog, so it is defined once:

	  * `selected` -- fill with Slab, tint the text SlabInk;
	  * otherwise -- transparent, text Ink.
]=]
---@param label TextLabel
---@param slab Frame
---@param selected boolean
function Theme.paintRow(label: TextLabel, slab: Frame, selected: boolean)
	local palette = Theme.Palette
	slab.BackgroundColor3 = Theme.color(palette.Slab)
	slab.BackgroundTransparency = if selected then 0 else 1
	label.TextColor3 = Theme.color(if selected then palette.SlabInk else palette.Ink)
	label.TextTransparency = if selected then 0 else 0.55
end

return table.freeze(Theme)

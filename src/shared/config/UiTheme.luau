--!strict

--[=[

	THE THEME -- the GoldSrc look, in one place.

	This file used to describe "a grey sheet with big white type". That was the
	first attempt at the redesign and it was wrong, visibly, in the one way a
	theme can be wrong: it described a DIFFERENT INTERFACE. Counter-Strike 1.6
	is not a light grey application with 64 px headings. It is a small, dark,
	slightly olive window full of 12 px type, and the type is not white -- it
	is warm paper and ochre.

	WHERE THESE NUMBERS COME FROM.

	Not from memory. Every colour below is a value from the two scheme files
	the game actually ships, as reproduced in the interface reference:

	    ClientScheme.res   WindowBG   62  70  55    the window body
	                       TitleBG    76  88  68    the title bar
	                       ControlDarkBG 90 106 80   buttons and tabs
	                       BaseText  216 222 211    ordinary type
	                       DimBaseText 160 170 149  secondary type
	                       DisabledText 117 128 111 nothing to say here
	                       SelectionBG 149 136 49   a selected list row

	    cstrike HUD        RGB_YELLOWISH 255 160 0   every HUD number
	                       RGB_REDISH    255  16 16   damage, low health
	                       con_color     255 180 30   console and chat

	    menu               #5A5A52   90  90  82    the game menu's warm grey
	                       #D8C878  216 200 120    its ordinary item
	                       #FFFFFF  255 255 255    its hovered item

	Two of those disagree slightly with each other -- the scheme's WindowBG is
	greener than the menu's #5A5A52 -- because CS 1.6 really does draw its
	Escape menu and its dialogs from two different schemes. This project has
	one set of windows, so it takes the scheme values, which are the ones the
	scoreboard and the console in the screenshots are painted with.

	WHY ONE MODULE.

	Five widgets with their own copy of "dark olive" is five slightly different
	olives, and the one that gets nudged is the one nobody notices. Colours,
	faces and measurements are declared here; the widgets ask.

	WHAT "FAITHFUL" MEANS FOR SIZE.

	The reference is a 640x480 interface. Its window title is 12 px and its
	scoreboard rows are 12 px; only the numbers in the HUD are bigger than 16.
	A port is not the place to reinterpret that -- the two screenshots that were
	rejected were rejected because a 64 px heading and 24 px rows read as a
	modern web page wearing a grey coat. So the sizes here are the reference's
	sizes, and the widgets are built to fit inside them.

	NOTHING HERE TOUCHES AN INSTANCE, so every number can be asserted offline
	-- and `tests/run_luau_tests.mjs` does exactly that.

]=]

export type Palette = {
	-- The page behind everything, and the only true black in the interface.
	Background: { number },
	-- The ink of the scheme: BaseText, its brighter cousin, and two dimmers.
	Ink: { number },
	InkBright: { number },
	InkDim: { number },
	InkDisabled: { number },
	-- Window chrome: the body, the title bar, and the two bevel edges.
	MenuSheet: { number },
	MenuTitleBar: { number },
	MenuButton: { number },
	MenuButtonHot: { number },
	BevelLight: { number },
	BevelDark: { number },
	-- A selected row in a list.
	Selection: { number },
	SelectionInk: { number },
	-- The game menu's own type: warm paper, and white when it is hovered.
	MenuInk: { number },
	-- The HUD ochre. Every number on the HUD, and nothing else.
	HudOrange: { number },
	-- The console/chat ochre, a shade cooler than the HUD's.
	ConsoleInk: { number },
	-- Panels: a fill dark enough to read ochre on, translucent enough to keep
	-- the world behind it -- the scoreboard's body.
	HudPanel: { number },
	HudPanelAlpha: number,
	-- The one-pixel edge around a panel.
	Edge: { number },
	EdgeAlpha: number,
	-- Teams, as the scoreboard and the chat colour them.
	TeamCT: { number },
	TeamT: { number },
	TeamSpec: { number },
	-- Damage, low health, a run that will not be ranked.
	Alert: { number },
	-- A gain: money in CS, and a jump that added speed here.
	Gain: { number },
}

export type Theme = {
	Palette: Palette,
	-- The chrome face: an `Enum.Font` item name. Tahoma in the reference, which
	-- Roblox does not ship; see THE TWO FACES below.
	Font: string,
	-- The HUD font: a monospace, because a number that changes every frame
	-- must not change width while it is being read.
	HudFont: string,
	-- The same face at a heavier weight, for the three places something is a
	-- heading rather than a row.
	FontBold: string,

	-- Window chrome, in pixels. These are the reference's numbers, not a
	-- compromise: a window is small, and a title bar is one short line.
	TitleSize: number,
	TitleBarHeight: number,
	BevelWidth: number,
	HeaderTextSize: number,

	-- A list row inside a window.
	RowHeight: number,
	RowSize: number,
	RowGap: number,
	Columns: number,
	ListTop: number,
	PanelRowHeight: number,
	PanelTextSize: number,
	PageTextSize: number,
	TabColumnWidth: number,
	TabHeight: number,
	TabTextSize: number,

	-- A window's own size as a fraction of the screen, and its floor.
	PanelWidth: number,
	BaseWidth: number,
	BaseHeight: number,
	MenuWidth: number,
	MenuHeight: number,
	RosterWidth: number,
	RosterHeight: number,
	FooterSize: number,
	FooterMargin: number,

	-- The HUD: padding inside a box, the edge, and four text sizes.
	HudPadding: number,
	HudEdge: number,
	HudLabelSize: number,
	HudValueSize: number,
	HudBigValueSize: number,
	HudTimerSize: number,
	HudPanelAlphaDefault: number,
	HudMargin: number,
}

local Theme: Theme = {
	Palette = {
		Background = { 0, 0, 0 },

		-- ClientScheme.res, "Colors".
		Ink = { 216, 222, 211 },
		InkBright = { 255, 255, 255 },
		InkDim = { 160, 170, 149 },
		InkDisabled = { 117, 128, 111 },

		--[=[
			THE WINDOW, AND WHY IT IS NOT GREY.

			The rejected design used `96,96,96`, a neutral mid grey, and called
			it VGUI. The scheme's window body is `62,70,55`: darker than that by
			half, and slightly GREEN. On a screenshot the difference is the
			whole effect -- a grey panel reads as a web dialog, an olive one
			reads as 1999.
		]=]
		MenuSheet = { 62, 70, 55 },
		MenuTitleBar = { 76, 88, 68 },
		MenuButton = { 90, 106, 80 },
		MenuButtonHot = { 112, 130, 98 },
		BevelLight = { 140, 140, 132 },
		BevelDark = { 30, 30, 26 },

		-- A selected row: the scheme's gold, which is warm and dark -- not a
		-- white slab. Type on it is the near-black, because gold is a mid tone.
		Selection = { 149, 136, 49 },
		SelectionInk = { 24, 24, 20 },

		-- The game menu's items are #D8C878 and go #FFFFFF under the cursor.
		MenuInk = { 216, 200, 120 },

		HudOrange = { 255, 176, 0 },
		ConsoleInk = { 255, 180, 30 },

		--[=[
			HUD FILL: DARKER AND MORE OPAQUE THAN THE FIRST ATTEMPT.

			`8,10,8` at 0.22 was a wash that disappeared over a bright sky. The
			reference's scoreboard is nearer 55 to 65 percent over the world,
			which is what reads as an "overlay" rather than a tint.
		]=]
		HudPanel = { 4, 6, 4 },
		HudPanelAlpha = 0.45,
		Edge = { 140, 140, 132 },
		EdgeAlpha = 0.35,

		TeamCT = { 153, 204, 255 },
		TeamT = { 255, 90, 90 },
		TeamSpec = { 204, 204, 204 },

		Alert = { 255, 16, 16 },
		Gain = { 100, 200, 100 },
	},

	--[=[
		THE TWO FACES.

		`Code` is the engine's monospace: fixed width, square counters. It is
		the honest substitute for GoldSrc's bitmap HUD digits, which are a
		monospace by construction.

		`Arimo` is the chrome face, and it is a SUBSTITUTE. The reference's
		ClientScheme names Trebuchet MS with Tahoma and Verdana as fallbacks.
		Roblox ships none of the three: this field said "Tahoma" on the belief
		that it did, and the client died on its first `require` with
		`Tahoma is not a valid member of "Enum.Font"`. Arimo is the engine's
		Arial -- the plain Windows dialog sans of the same years, with a real
		bold -- and it is a choice made by description, not by eye: any other
		`Enum.Font` name here changes every window at once.

		All three names are checked against the engine's own list of
		`Enum.Font` items (tests/roblox_api.json), not against a list written
		by hand.
	]=]
	Font = "Arimo",
	HudFont = "Code",
	FontBold = "ArimoBold",

	TitleSize = 13,
	TitleBarHeight = 16,
	BevelWidth = 1,
	HeaderTextSize = 11,

	RowHeight = 17,
	RowSize = 12,
	RowGap = 1,
	Columns = 1,
	ListTop = 38,
	PanelRowHeight = 17,
	PanelTextSize = 12,
	PageTextSize = 12,
	TabColumnWidth = 116,
	TabHeight = 16,
	TabTextSize = 12,

	PanelWidth = 360,

	--[=[
		THE DESIGN SCREEN.

		Every size in this table is in pixels of a 640 x 480 screen, the base
		GoldSrc draws its HUD on. `UiRegistry.canvas` multiplies all of it by
		one factor so that the base screen fills the window; nothing here is
		a pixel of the player's monitor.

		The windows have fixed sizes on that screen for the same reason. They
		were fractions of the window, which kept the frame in proportion and
		left the type inside it at its pixel size: a full window of settings
		on one monitor and a clipped one on another.
	]=]
	BaseWidth = 640,
	BaseHeight = 480,
	MenuWidth = 480,
	MenuHeight = 336,
	RosterWidth = 520,
	RosterHeight = 308,
	FooterSize = 10,
	FooterMargin = 8,

	HudPadding = 4,
	HudEdge = 1,
	HudLabelSize = 11,
	HudValueSize = 13,
	HudBigValueSize = 24,
	HudTimerSize = 22,
	HudPanelAlphaDefault = 0.45,
	HudMargin = 22,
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

	The reference has two kinds of row and they are not the same kind of thing:

	  * a MENU ITEM -- "New Game", "Find Servers" -- is bare type. Ochre at
	    rest, white under the cursor. There is no plaque behind it. That is the
	    screenshot that made the previous design wrong: it had a grey slab
	    behind every item, which is what makes a menu look like a settings form.
	  * a ROW IN A LIST -- a map in a server browser -- is bare type too, but
	    the selected one is filled with the scheme's gold and its type goes
	    near-black.

	`paintRow` draws the second. `paintItem` draws the first. Keeping them
	apart is the point: one function that tried to be both is how "selected"
	and "hovered" end up meaning the same thing.

]=]

--- A row of a list: gold fill and dark type when selected, bare type otherwise.
---@param label TextLabel
---@param slab Frame
---@param selected boolean
function Theme.paintRow(label: TextLabel, slab: Frame, selected: boolean)
	local palette = Theme.Palette
	slab.BackgroundColor3 = Theme.color(palette.Selection)
	slab.BackgroundTransparency = if selected then 0 else 1
	label.TextColor3 = Theme.color(if selected then palette.SelectionInk else palette.Ink)
	label.TextTransparency = if selected then 0 else 0.12
end

--- A menu item: ochre at rest, white when it is the one under the cursor.
---@param label TextLabel
---@param active boolean
function Theme.paintItem(label: TextLabel, active: boolean)
	local palette = Theme.Palette
	label.TextColor3 = Theme.color(if active then palette.InkBright else palette.MenuInk)
	label.TextTransparency = if active then 0 else 0.08
end

return table.freeze(Theme)

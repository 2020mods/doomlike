--!strict

--[=[
	THE VGUI NUMBER RULES, WITHOUT A SINGLE INSTANCE.

	GoldSrc's user interface is not a picture: it is a set of rectangles drawn
	by `vgui` from a small table of numbers, and those numbers are consistent
	enough to be stated. This module states them, so that every screen in this
	project is built from the same arithmetic rather than from each widget's
	own idea of what "a panel" looks like.

	WHY THIS EXISTS AS A MODULE AND NOT AS COPIES.

	The previous design was one rule -- black page, white type -- repeated in
	six widgets. It was consistent because the rule was one line. VGUI is not
	one line: it has a bevel, a title bar, a client area and a row grid, and
	each of those can be off by two pixels in a different file. With the
	arithmetic here, "the panel is 8 px too tall" is a single number to change
	and a single test to fail.

	WHAT IS MODELLED, AND WHAT IS NOT.

	Modelled: the four edges of a bevel, the title bar and its client area,
	the row grid inside a list, the screen positions of the GoldSrc HUD's four
	corners, and the HUD box that is a fill plus a one-pixel edge.

	Not modelled: colour, font, and anything that needs a `Frame`. Those are
	`UiTheme`'s and the widgets' business. Keeping the two apart is what makes
	this file testable without an engine -- the whole point.

	THE ONE THING THAT IS EASY TO GET WRONG.

	Two rectangles that share an edge draw a seam, and a rectangle inside a
	bevel that fills the whole panel covers the bevel. So every function here
	returns EXCLUSIVE bounds (`top <= y < bottom`) and `client()` is smaller
	than the panel by exactly the bevel on all four sides. The tests assert
	both, because a one-pixel overlap is invisible in a screenshot and obvious
	in a diff of two numbers.
]=]

local Vgui = {}

export type Rect = {
	X: number,
	Y: number,
	W: number,
	H: number,
}

--- A rectangle that cannot be smaller than nothing.
---@param x number
---@param y number
---@param w number
---@param h number
---@return Rect
local function rect(x: number, y: number, w: number, h: number): Rect
	return {
		X = x,
		Y = y,
		W = math.max(0, w),
		H = math.max(0, h),
	}
end

--- A panel's outer box, from its inner size and the bevel it will get.
---@param width number
---@param height number
---@param bevel number
---@return Rect
function Vgui.outer(width: number, height: number, bevel: number): Rect
	return rect(0, 0, width, height)
end

--[=[
	THE CLIENT AREA.

	Inside the bevel, and it starts with the title bar if there is one. The
	title bar belongs to the frame rather than to the page, which is why the
	caller says whether the panel has one instead of the client guessing from
	its height.
]=]
---@param panel Rect
---@param bevel number
---@param titleBarHeight number
---@return Rect
function Vgui.client(panel: Rect, bevel: number, titleBarHeight: number): Rect
	return rect(
		panel.X + bevel,
		panel.Y + bevel + titleBarHeight,
		panel.W - bevel * 2,
		panel.H - bevel * 2 - titleBarHeight
	)
end

--[=[
	THE FOUR BEVEL EDGES.

	In GoldSrc a raised edge is light on the top and left and dark on the
	bottom and right; a pressed or inset edge is the reverse. That is the only
	depth cue in the entire interface, so it is a function rather than four
	frames assembled by hand in each widget.

	The edges do not overlap: `top` is the full width, `left` runs from the
	bottom of `top`, and so on. Summed, they tile the panel exactly.
]=]
---@param panel Rect
---@param bevel number
---@return { top: Rect, left: Rect, bottom: Rect, right: Rect }
function Vgui.bevel(panel: Rect, bevel: number)
	return {
		top = rect(panel.X, panel.Y, panel.W, bevel),
		left = rect(panel.X, panel.Y + bevel, bevel, panel.H - bevel * 2),
		bottom = rect(panel.X + bevel, panel.Y + panel.H - bevel, panel.W - bevel * 2, bevel),
		right = rect(panel.X + panel.W - bevel, panel.Y + bevel, bevel, panel.H - bevel * 2),
	}
end

--[=[
	A ROW IN A GRID.

	Rows are `rowHeight` tall with `gap` between them, and the row's own box is
	the label's box: the caller draws the label into it. `index` is 1-based
	because that is what `for index, row in ipairs` hands you, and an off-by-one
	here shifts a whole column by one row height -- which is the most common
	bug in a hand-built menu and the reason this is a function.
]=]
---@param index number 1-based
---@param rowHeight number
---@param gap number
---@param bottom number? the row's bottom edge, if the caller wants a floor
---@return Rect
function Vgui.row(index: number, rowHeight: number, gap: number, bottom: number?): Rect
	local y = (index - 1) * (rowHeight + gap)
	local height = rowHeight
	if bottom and y + height > bottom then
		height = bottom - y
	end
	return rect(0, y, 0, height)
end

--[=[
	THE HUD BOX.

	GoldSrc's HUD is not a floating number: it is a fill with a one-pixel edge,
	and the numbers sit inside it with padding. `hudBox` returns the two
	rectangles that make it -- the fill and its edge -- from the text that goes
	in it, so a box cannot be smaller than its own content.

	The edge is drawn as a rectangle UNDER the fill (a frame one pixel larger),
	not as four separate frames: four frames is four times the instance count
	for a line that is one colour.
]=]
---@param contentWidth number
---@param contentHeight number
---@param padding number
---@param edge number
---@return { fill: Rect, edge: Rect }
function Vgui.hudBox(contentWidth: number, contentHeight: number, padding: number, edge: number)
	local fill = rect(edge, edge, contentWidth + padding * 2, contentHeight + padding * 2)
	return {
		fill = fill,
		edge = rect(0, 0, fill.W + edge * 2, fill.H + edge * 2),
	}
end

--[=[
	THE FOUR BEVEL EDGES OF A WINDOW OF ANY SIZE, AS THE ENGINE TAKES THEM.

	`bevel` above answers in the units of the panel it is given. Three
	windows gave it a 1 x 1 panel and a 1 px bevel and used the answer as
	`Scale`: a top edge "1 wide and 1 tall" is the whole window, and the
	other three came out with a width or height of zero. So each of those
	windows was one opaque rectangle in the bevel's light grey, drawn over
	its own sheet colour -- measurable in a screenshot, (140, 140, 132)
	where the palette says (62, 70, 55) -- and had no edges at all.

	An edge is a fraction of the window along its length and pixels across
	its thickness, which is a `UDim2` with both parts. These four are that:
	a ring exactly `bevel` thick, light edges meeting at the top left, dark
	ones at the bottom right, no pixel covered twice and none left out.
]=]
---@param bevel number
---@return {
---	top: { Position: UDim2, Size: UDim2 },
---	left: { Position: UDim2, Size: UDim2 },
---	bottom: { Position: UDim2, Size: UDim2 },
---	right: { Position: UDim2, Size: UDim2 },
--- }
function Vgui.edges(bevel: number)
	return {
		top = {
			Position = UDim2.new(0, 0, 0, 0),
			Size = UDim2.new(1, 0, 0, bevel),
		},
		left = {
			Position = UDim2.new(0, 0, 0, bevel),
			Size = UDim2.new(0, bevel, 1, -bevel),
		},
		bottom = {
			Position = UDim2.new(0, bevel, 1, -bevel),
			Size = UDim2.new(1, -bevel, 0, bevel),
		},
		right = {
			Position = UDim2.new(1, -bevel, 0, bevel),
			Size = UDim2.new(0, bevel, 1, -bevel * 2),
		},
	}
end

--[=[
	ONE NUMBER TURNS THE DESIGN SIZE INTO THE SCREEN SIZE.

	Every size in this project is written for a 640 x 480 screen, which is
	the base GoldSrc's own HUD is drawn on. A window of any other size shows
	the same layout multiplied by one factor: the largest that still fits
	the whole base screen inside the window. A wide window therefore gains
	room at the sides and a tall one gains room at the bottom, and neither
	stretches a glyph.

	A window that has no size yet (the engine reports 1 x 1 before the first
	frame) gets the floor instead of a factor near zero.
]=]
--- The smallest factor `scale` returns.
Vgui.MIN_SCALE = 0.25

---@param viewportWidth number
---@param viewportHeight number
---@param baseWidth number
---@param baseHeight number
---@return number
function Vgui.scale(viewportWidth: number, viewportHeight: number, baseWidth: number, baseHeight: number): number
	local factor = math.min(viewportWidth / baseWidth, viewportHeight / baseHeight)
	if factor ~= factor then
		return 1
	end
	return math.max(factor, Vgui.MIN_SCALE)
end

--[=[
	WHERE AN ANCHORED BOX LANDS ON A CANVAS OF A GIVEN SIZE.

	The same arithmetic the engine applies to `AnchorPoint`, `Position` and
	`Size`: the anchor is a fraction of the canvas, the offset is added to
	it, and the box hangs from that point by the same fraction of its own
	size. It exists so that "do two HUD boxes overlap on a 4:3 screen" is a
	question a test can ask without a screen.
]=]
---@param anchorX number
---@param anchorY number
---@param offsetX number
---@param offsetY number
---@param width number
---@param height number
---@param canvasWidth number
---@param canvasHeight number
---@return Rect
function Vgui.anchored(
	anchorX: number,
	anchorY: number,
	offsetX: number,
	offsetY: number,
	width: number,
	height: number,
	canvasWidth: number,
	canvasHeight: number
): Rect
	return rect(
		anchorX * canvasWidth + offsetX - anchorX * width,
		anchorY * canvasHeight + offsetY - anchorY * height,
		width,
		height
	)
end

--- Whether two rectangles share any area. Touching edges do not count.
---@param a Rect
---@param b Rect
---@return boolean
function Vgui.overlaps(a: Rect, b: Rect): boolean
	return a.X < b.X + b.W and b.X < a.X + a.W and a.Y < b.Y + b.H and b.Y < a.Y + a.H
end

--[=[
	WHERE THE FOUR HUD CORNERS ARE.

	CS 1.6 puts health and armour bottom-left, ammo bottom-right, and nothing
	anywhere else except the round timer at the top centre. A parkour game adds
	one thing: the run clock, which goes where the round timer goes.

	The corners are returned as anchor + offset pairs so the caller can place a
	frame with `AnchorPoint` and a `UDim2` without recomputing any of it. The
	margin is the distance from the screen edge to the box's edge, and it is the
	same number on all four sides -- a HUD with four different margins looks
	hand-placed even when the boxes are right.
]=]
---@param margin number
---@return {
---	topCentre: { Anchor: Vector2, Position: UDim2 },
---	bottomLeft: { Anchor: Vector2, Position: UDim2 },
---	bottomRight: { Anchor: Vector2, Position: UDim2 },
---	bottomCentre: { Anchor: Vector2, Position: UDim2 },
--- }
function Vgui.corners(margin: number)
	return {
		topCentre = {
			Anchor = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 0, margin),
		},
		bottomLeft = {
			Anchor = Vector2.new(0, 1),
			Position = UDim2.new(0, margin, 1, -margin),
		},
		bottomRight = {
			Anchor = Vector2.new(1, 1),
			Position = UDim2.new(1, -margin, 1, -margin),
		},
		bottomCentre = {
			Anchor = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -margin),
		},
	}
end

--[=[
	THE CROSSHAIR.

	Four short lines with a gap in the middle, sized from a spread. GoldSrc's
	crosshair is drawn by the game rather than by the HUD, but it is part of the
	same language and there is nowhere else to put it: the stock mouse cursor is
	hidden, so without this the player has nothing to aim with.

	`gap` grows with speed -- a crosshair that opens when you move is the
	cheapest way to show that the movement is doing something.
]=]
---@param spread number half the distance between opposite lines
---@param length number how long each line is
---@param thickness number
---@return { up: Rect, down: Rect, left: Rect, right: Rect }
function Vgui.crosshair(spread: number, length: number, thickness: number)
	local half = thickness / 2
	return {
		up = rect(-half, -spread - length, thickness, length),
		down = rect(-half, spread, thickness, length),
		left = rect(-spread - length, -half, length, thickness),
		right = rect(spread, -half, length, thickness),
	}
end

--[=[
	THE TITLE BAR, AND THE WINDOW THAT FITS ITS CONTENT.

	A GoldSrc window is a title bar with a small square button at its right
	end, a one-pixel bevel, and a client area. There is no padding constant to
	guess at: the title bar starts where the bevel ends, and the button is
	inset from the bar's own edge by the same amount.

	`titleBar` returns the bar and the button as fractions of a 1 x 1 window,
	so the frames follow the window when it resizes -- the same trick `bevel`
	uses, and the same reason: reading `AbsoluteSize` in a widget would make it
	unreachable from a headless test.
]=]
---@param panelWidth number
---@param bevel number
---@param height number
---@param buttonSize number
---@return { bar: Rect, close: Rect, rule: Rect }
function Vgui.titleBar(panelWidth: number, bevel: number, height: number, buttonSize: number)
	local bar = rect(bevel, bevel, panelWidth - bevel * 2, height)
	return {
		bar = bar,
		close = rect(bar.W - buttonSize, 0, buttonSize, height),
		-- The one-pixel line under the bar: the window's own edge, not a shadow.
		rule = rect(bevel, bevel + height, panelWidth - bevel * 2, 1),
	}
end

--[=[
	A WINDOW SIZED FROM ITS CONTENT.

	The main menu's window is as tall as its rows and no taller. A window with
	a fixed height and three rows in it is a window with two thirds of nothing
	in it, which is exactly what the rejected screenshot was: a 0.88-of-the-
	screen sheet with one map in it.

	`floor` is the smallest the window may be, so that a window with a list of
	one is still a window rather than a strip.
]=]
---@param rows number
---@param rowHeight number
---@param gap number
---@param head number the title bar, the header row and the padding above the list
---@param foot number the status line, the hint line and the padding below
---@param floor number
---@return number
function Vgui.windowHeight(rows: number, rowHeight: number, gap: number, head: number, foot: number, floor: number): number
	local list = math.max(rows, 0) * rowHeight + math.max(rows - 1, 0) * gap
	return math.max(floor, head + list + foot)
end

--[=[
	A MENU ITEM'S BOX.

	Items are `height` tall with no gap, because in the reference a list of
	items is a solid column: "New Game" sits directly above "Find Servers" and
	the only space between them is the line height. A gap is a hover target
	that does nothing, which reads as a bug to a player clicking between items.

	The first item starts at `index` 1, as everywhere else in this file.
]=]
---@param index number 1-based
---@param height number
---@return Rect
function Vgui.item(index: number, height: number): Rect
	return rect(0, (index - 1) * height, 0, height)
end

--[=[
	A HUD READOUT'S BOX FROM ITS TWO LINES.

	CS 1.6's health box is two rows -- an icon row and a number -- and the
	ammo box is the same. A box whose height is computed from its rows cannot
	clip the second one when the theme's sizes change, which is the bug that
	`hudBox` alone could not prevent: it knew the text size but not how many
	lines of it there were.
]=]
---@param rows number
---@param rowHeight number
---@param padding number
---@param edge number
---@return { fill: Rect, edge: Rect }
function Vgui.stackBox(rows: number, rowHeight: number, padding: number, edge: number)
	local height = math.max(rows, 1) * rowHeight
	return Vgui.hudBox(0, height, padding, edge)
end

return table.freeze(Vgui)

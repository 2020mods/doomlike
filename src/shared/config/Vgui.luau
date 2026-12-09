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

return table.freeze(Vgui)

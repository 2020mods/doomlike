--!strict

--[=[
	IS THE PLAYER IN A ZONE? IS THE PLAYER AT THE END?

	Two point-in-box tests, and nothing else. This file was carved out of the
	client's Run service because that service cannot be unit-tested: it asks
	for Players, Workspace and a timer widget, so the offline harness would
	have to fake all three, and a test that fakes the world agrees with
	whatever the module does.

	What is left here is arithmetic on numbers. The geometry arrives as plain
	{Position, Size} pairs, so the tests can hand it anything -- including the
	awkward arrangements that decide whether a timer works: two zones that
	touch, a zone the player is exactly on the edge of, an end plate that
	overlaps the last zone.

	WHY A POINT AND NOT THE BODY.

	Two adjacent zones meet at a seam. A body-sized test contains the player in
	both of them on the frame they straddle it, and "which split closed" then
	depends on the order the zones happen to be in -- which is a coin flip on a
	question that has an answer. The root's position is one point and can only
	be inside one box.

	WHY `<=` AND NOT `<`.

	Standing exactly on the boundary of a zone is standing in it. The other
	choice makes a zone one stud narrower than the player can see, and produces
	a one-frame gap where no zone is entered and the clock does not start.
]=]

local ZoneTest = {}

export type Box = {
	Position: Vector3,
	Size: Vector3,
}

--- Is `point` inside `box`, inclusive of the boundary?
---@param box Box
---@param point Vector3
---@return boolean
function ZoneTest.inside(box: Box, point: Vector3): boolean
	local half = box.Size * 0.5
	return math.abs(point.X - box.Position.X) <= half.X
		and math.abs(point.Y - box.Position.Y) <= half.Y
		and math.abs(point.Z - box.Position.Z) <= half.Z
end

--- The id of the first zone containing `point`, or "".
---
--- First, not best: overlapping zones are a mistake in the map, and a rule
--- that picks "the deepest one" would make the same mistake produce a
--- different split depending on how the boxes overlap. Zone01 wins because it
--- is Zone01, and the map is wrong.
---@param zones { { Id: string, Position: Vector3, Size: Vector3 } }
---@param point Vector3
---@return string
function ZoneTest.zoneAt(zones: { { Id: string, Position: Vector3, Size: Vector3 } }, point: Vector3): string
	for _, zone in zones do
		if ZoneTest.inside(zone, point) then
			return zone.Id
		end
	end
	return ""
end

--- Is `point` inside the map's Endpoint plate?
---
--- `endPosition` is nil for the lobby, which has no finish.
---@param endPosition Vector3?
---@param endSize Vector3?
---@param point Vector3
---@return boolean
function ZoneTest.atEnd(endPosition: Vector3?, endSize: Vector3?, point: Vector3): boolean
	if not endPosition then
		return false
	end
	local size = endSize or Vector3.new(0, 0, 0)
	return ZoneTest.inside({ Position = endPosition, Size = size }, point)
end

--[=[
	IS THE PLAYER STANDING ON THE PLATE?

	THE BUG THIS EXISTS FOR, AND IT WAS THE WHOLE FINISH.

	An Endpoint plate is a MARKER, not a level: the one in MAP01 is
	0.9 x 1 x 0.9 with its top at Y = 2.4, so its box spans Y 1.4 ... 2.4.
	The body standing on it has its FEET at 2.4 and its ROOT CENTRE at
	5.127 -- 2.7 studs above the box, and 2.2 above it even lying down.

	`atEnd` was handed `root.Position`, so it was asked "is the middle of the
	player's body inside this knee-high slab", and the answer was always no.
	The run could never finish, from any direction, on any plate. Standing
	on the marker and standing ten studs away were indistinguishable.

	So the test moves to the feet, and only in Y: the horizontal test stays
	exactly as it was (the plate's own footprint), and touching is made a
	little generous in Y because a plate is something you stand ON, not
	something you pass through. The tolerance also rescues the case where
	the feet are a fraction of a stud above the surface -- which is the
	normal state of a settled body, not an error.
]=]
---@param endPosition Vector3? plate centre
---@param endSize Vector3? plate size
---@param feetPosition Vector3 feet (not the root centre)
---@param toleranceStuds number? extra reach in Y, default PLATE_TOUCH_TOLERANCE
---@return boolean
function ZoneTest.onPlate(endPosition: Vector3?, endSize: Vector3?, feetPosition: Vector3, toleranceStuds: number?): boolean
	if not endPosition then
		return false
	end
	local size = endSize or Vector3.new(0, 0, 0.0)
	local reach = toleranceStuds or ZoneTest.PLATE_TOUCH_TOLERANCE
	-- Horizontally: the plate's footprint, unchanged.
	local halfX = size.X * 0.5
	local halfZ = size.Z * 0.5
	if math.abs(feetPosition.X - endPosition.X) > halfX then
		return false
	end
	if math.abs(feetPosition.Z - endPosition.Z) > halfZ then
		return false
	end
	-- Vertically: at or below the top of the plate, and not through the floor.
	-- The feet of a standing body sit ON the top, which is the boundary case
	-- that the old centre test could not even approach.
	local top = endPosition.Y + size.Y * 0.5
	local bottom = endPosition.Y - size.Y * 0.5
	return feetPosition.Y <= top + reach and feetPosition.Y >= bottom - reach
end

--[=[
	WHERE THE FEET ARE, GIVEN WHERE THE BODY'S CENTRE IS.

	The body is one part whose height IS the hull, so the feet are half a
	height below its centre -- no table of character dimensions to keep in
	sync, because the part is measured rather than described. In MAP01 that
	is centre 5.127, height 5.45, feet 2.4: the top of the plate.

	Kept here because it is the same fact as the plate test: a zone or a
	plate is entered by the FEET, and every caller that passes a centre is
	two and a half studs out.
]=]
---@param centre Vector3 body centre (HumanoidRootPart.Position)
---@param bodyHeight number body height (the root part's Size.Y)
function ZoneTest.feetOf(centre: Vector3, bodyHeight: number)
	return Vector3.new(centre.X, centre.Y - bodyHeight * 0.5, centre.Z)
end

--- How far above/below a plate's top the feet may be and still count as
--- standing on it. Small: this is for a settled body and a body that has just
--- touched down, not for a player flying past.
ZoneTest.PLATE_TOUCH_TOLERANCE = 0.5

return ZoneTest

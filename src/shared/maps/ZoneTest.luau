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

return ZoneTest

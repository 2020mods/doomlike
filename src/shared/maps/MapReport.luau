--!strict

--[=[
	THE BUILD REPORT.

	A map is data, so it can be READ BACK. This module turns a Plan into the text
	a person actually needs: what was built, why, what connects to what, and what
	is physically impossible.

	Why this exists rather than "look at the Explorer": the Explorer shows parts,
	and parts do not carry meaning. It cannot tell you that `Stair_2` is a
	control experiment that must fail to be climbable, or that `crawl` is only
	reachable through a tunnel 2.7 studs high. That meaning is in the data and
	would otherwise be lost the moment the Description property is not filled
	in.

	Every problem line has three parts: what, where, and WHAT TO DO. A report
	that only says "invalid" is a puzzle, and puzzles are what this project has
	spent its time on instead of shipping maps.
]=]

local MapKit = require(script.Parent.MapKit)
local MapBuilder = require(script.Parent.MapBuilder)

local MapReport = {}

export type Options = {
	-- Print every planned part. Off by default: a 95-part map is a wall of
	-- text, and the room summary answers the usual question.
	Verbose: boolean?,
}

local function pad(s: string, width: number): string
	if #s >= width then
		return s
	end
	return s .. string.rep(" ", width - #s)
end

--- The one-line verdict. Used by the Command Bar to end a build with something
--- a person can read at a glance.
---@param plan MapBuilder.Plan
---@return string
function MapReport.verdict(plan: MapBuilder.Plan): string
	if #plan.Problems == 0 then
		return string.format("%s: %d parts, %d rooms, no problems", plan.MapId, #plan.Parts, #plan.Rooms)
	end
	return string.format("%s: %d parts, %d rooms, %d PROBLEM(S)", plan.MapId, #plan.Parts, #plan.Rooms, #plan.Problems)
end

--- Full report as a list of lines.
---@param plan MapBuilder.Plan
---@param options Options?
---@return { string }
function MapReport.lines(plan: MapBuilder.Plan, options: Options?): { string }
	local lines: { string } = {}
	local opts = options or {}

	table.insert(lines, string.rep("=", 72))
	table.insert(lines, string.format("%s  %s  [%s]", plan.MapId, plan.NameRu, plan.Mode))
	table.insert(lines, string.rep("=", 72))
	table.insert(lines, string.format("profile   %s", plan.ProfileId))
	table.insert(lines, string.format("parts     %d", #plan.Parts))
	table.insert(lines, string.format("rooms     %d", #plan.Rooms))

	--[=[
		MEASUREMENTS, NOT CLAIMS.

		These are the numbers the geometry was actually built against, computed
		from the profile. Printing them means the report answers "is this map
		still fair" without anyone re-deriving the arithmetic by hand -- and a
		profile change that silently made every gap too wide shows up here as a
		number, not as a play-test.
	]=]
	table.insert(lines, "")
	table.insert(lines, "-- physics the map was built against")
	table.insert(lines, string.format("  step limit          %.3f studs", plan.Measurements.stepLimit))
	table.insert(lines, string.format("  standing hull       %.3f studs", plan.Measurements.standingHull))
	table.insert(lines, string.format("  ducked hull         %.3f studs", plan.Measurements.duckedHull))
	table.insert(lines, string.format("  jump reach          %.3f studs", plan.Measurements.jumpReach))
	table.insert(lines, string.format("  cell                %.0f studs", plan.Measurements.cell))
	if plan.Measurements.widestGap and plan.Measurements.widestGap > 0 then
		table.insert(
			lines,
			string.format(
				"  widest gap          %.2f studs  (margin %.2f)",
				plan.Measurements.widestGap,
				plan.Measurements.gapMargin or 0
			)
		)
	end

	table.insert(lines, "")
	table.insert(lines, "-- rooms, in build order")
	for index, room in plan.Rooms do
		local tag = if room.IsPad then "pad " else "room"
		table.insert(lines, string.format("  %d. %s %s", index, tag, room.Id))
		table.insert(lines, string.format("       %s", room.Purpose))
		if #room.Links > 0 then
			table.insert(lines, string.format("       connects to: %s", table.concat(room.Links, ", ")))
		end
	end

	table.insert(lines, "")
	table.insert(lines, string.format("-- reachable from the spawn: %s", table.concat(plan.Reachable, " -> ")))

	--[=[
		PROBLEMS LAST, AND LOUD.

		Deliberately at the end of the report: it is the part that must be
		impossible to miss, and putting it under a header of its own means a
		reader who skims to the bottom sees it first.
	]=]
	if #plan.Problems == 0 then
		table.insert(lines, "")
		table.insert(lines, "-- problems: none. Every step is climbable, every gap is inside")
		table.insert(lines, "   the reach, every room is reachable, and no part is rotated.")
	else
		table.insert(lines, "")
		table.insert(lines, string.rep("-", 72))
		table.insert(lines, string.format("%d PROBLEM(S) -- this map will not play correctly", #plan.Problems))
		table.insert(lines, string.rep("-", 72))
		for _, problem in plan.Problems do
			table.insert(lines, string.format("  [%s] in %s", problem.Code, problem.Where))
			table.insert(lines, string.format("    what: %s", problem.Message))
			table.insert(lines, string.format("    fix:  %s", problem.Fix))
		end
	end

	if opts.Verbose then
		table.insert(lines, "")
		table.insert(lines, "-- every planned part")
		for _, part in plan.Parts do
			local position = part.CFrame
			table.insert(
				lines,
				string.format(
					"  %s%s  %.1f x %.1f x %.1f  at (%.1f, %.1f, %.1f)  [%s]",
					pad(part.Kind, 8),
					part.Name,
					part.Size[1],
					part.Size[2],
					part.Size[3],
					position.X,
					position.Y,
					position.Z,
					part.Style
				)
			)
			table.insert(lines, string.format("           %s", part.Purpose))
		end
	end

	return lines
end

--- The report as one string with newlines.
---@param plan MapBuilder.Plan
---@param options Options?
---@return string
function MapReport.text(plan: MapBuilder.Plan, options: Options?): string
	return table.concat(MapReport.lines(plan, options), "\n")
end

--- Build and report every map, for the Command Bar one-liner.
---@param maps { MapKit.MapDef }
---@return string
function MapReport.all(maps: { MapKit.MapDef }): string
	local blocks: { string } = {}
	for _, map in maps do
		local plan = MapBuilder.build(map)
		table.insert(blocks, MapReport.text(plan))
	end
	return table.concat(blocks, "\n\n")
end

return MapReport

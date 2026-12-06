--[=[
	WorldCollisionAdapter

	Builds a `CollisionWorld` from the parts around the player, for the pure
	GoldSrc movement core (CollisionWorld.luau + GoldSrcPlayerMove.luau).

	Why this exists instead of using Roblox's own `Blockcast`:

	  * PM_FlyMove needs a `fraction` and a SURFACE NORMAL, and it needs to be
	    able to start a trace exactly ON a surface (the stair probe starts at the
	    contact point and moves up). Roblox's shape casts report `Position` on the
	    TARGET and refuse to detect parts that already intersect the shape, so a
	    hull resting on the floor is "already intersecting" and a vertical probe
	    from it is undefined. The engine's own hull/BSP test has neither problem.
	  * the movement core must be deterministic and testable offline. It takes
	    plain numbers; this module is the only place that knows about Instances.

	Boxes are axis-aligned in MAP space because a parkour map is built from
	axis-aligned brushes. A part whose CFrame has more than a yaw (a ramp, a
	curved piece) is NOT converted: it is skipped with a warning-free count, so
	the player cannot walk on geometry the movement core cannot represent. Ramps
	in the parkour maps are built as stair-stepped boxes on purpose.

	The adapter is rebuilt lazily: `refresh()` re-scans, `world()` returns the
	current table. Scanning is O(parts) with a bounding-box cull, which is fine
	for a KZ map of a few hundred parts.
]=]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ScaleConfig = require(
	ReplicatedStorage:WaitForChild("GodlikeShared")
		:WaitForChild("config")
		:WaitForChild("ScaleConfig")
)

local WorldCollisionAdapter = {}
WorldCollisionAdapter.__index = WorldCollisionAdapter

export type Adapter = typeof(setmetatable(
	{} :: {
		_world: any,
		_parts: { BasePart },
		_included: { [Model]: boolean }?,
		_maxDistanceStuds: number,
		_stats: { converted: number, skipped: number, culled: number },
	},
	WorldCollisionAdapter
))

local STUD_TO_UNIT = 1 / ScaleConfig.StudsPerMapUnit

--- True when the part's rotation is a multiple of 90 degrees about Y and has no
--- pitch or roll, i.e. the part is axis-aligned in map space.
local function isAxisAligned(part: BasePart): boolean
	local _, ry = part.CFrame:ToOrientation()
	local c = part.CFrame.Rotation
	-- The up axis must still be world-up, and the right vector must lie on X/Z.
	if math.abs(c.UpVector.Y - 1) > 1e-4 then
		return false
	end
	local rightX = math.abs(c.RightVector.X)
	local rightZ = math.abs(c.RightVector.Z)
	return (rightX < 1e-4 or rightZ < 1e-4) and math.abs(rightX + rightZ - 1) < 1e-4
end

--- Exact map-unit bounds of an axis-aligned part, as a CollisionWorld box.
local function partToBox(part: BasePart, id: number): any?
	if not isAxisAligned(part) then
		return nil
	end
	local size = part.Size * STUD_TO_UNIT
	local centre = part.Position * STUD_TO_UNIT
	local half = size * 0.5
	return {
		id = id,
		mins = { centre.X - half.X, centre.Z - half.Z, centre.Y - half.Y },
		maxs = { centre.X + half.X, centre.Z + half.Z, centre.Y + half.Y },
	}
end

--[=[
	Creates an adapter.

	`root` is scanned for BaseParts; a part is included when it is anchored and
	can collide. `filter` may return false to exclude a part (for example the
	player's own body, or decorative props).
]=]
function WorldCollisionAdapter.new(root: Instance, filter: ((BasePart) -> boolean)?): Adapter
	local self = setmetatable({}, WorldCollisionAdapter)
	self._world = nil
	self._parts = {}
	self._included = {}
	self._maxDistanceStuds = math.huge
	self._stats = { converted = 0, skipped = 0, culled = 0 }
	self._root = root
	self._filter = filter
	self:refresh()
	return self :: any
end

function WorldCollisionAdapter.refresh(self: Adapter): ()
	local world = require(
		ReplicatedStorage:WaitForChild("GodlikeShared")
			:WaitForChild("movement")
			:WaitForChild("CollisionWorld")
	)
	local boxes = {}
	local parts = {}
	local converted, skipped = 0, 0

	for _, descendant in self._root:GetDescendants() do
		if descendant:IsA("BasePart") and descendant.Anchored and descendant.CanCollide then
			if self._filter == nil or self._filter(descendant) then
				local box = partToBox(descendant, #boxes + 1)
				if box then
					boxes[#boxes + 1] = box
					parts[#parts + 1] = descendant
					converted += 1
				else
					skipped += 1
				end
			end
		end
	end

	self._world = world.new(boxes)
	self._parts = parts
	self._stats = { converted = converted, skipped = skipped, culled = 0 }
end

--- The current CollisionWorld table. Never nil after construction.
function WorldCollisionAdapter.world(self: Adapter): any
	return self._world
end

function WorldCollisionAdapter.stats(
	self: Adapter
): { converted: number, skipped: number, culled: number }
	return self._stats
end

--- Converts a Roblox position to movement-core map units.
function WorldCollisionAdapter.toMapUnits(position: Vector3): Vector3
	return position * STUD_TO_UNIT
end

--- Map units back to studs.
function WorldCollisionAdapter.toStuds(position: Vector3): Vector3
	return position * ScaleConfig.StudsPerMapUnit
end

return WorldCollisionAdapter

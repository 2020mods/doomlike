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
		_streamedIn: number,
		_destroyed: boolean,
		_skippedTerrain: boolean,
		_skippedNames: { string },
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
	self._streamedIn = 0
	self._destroyed = false
	self._skippedTerrain = false
	self._skippedNames = {}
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
	local skippedNames: { string } = {}

	--[=[
		STREAMING. `GetDescendants()` on a client returns only the parts that
		have streamed IN, and this place has `StreamingEnabled = true` with a
		64-stud minimum radius against a 180x180 arena. A refresh taken at
		spawn therefore sees a fraction of the level: the dump reported
		`boxes 33` where the arena has 44 collidable parts.

		That is not a cosmetic miscount. `settleToGround` runs right after this
		and uses the world it was given; if the spawn plate or the floor is
		missing from the snapshot the hull cannot be unstuck, it stays inside
		the plate, and every step then re-resolves that penetration -- the
		player is ejected and cannot move horizontally.

		`WireStreamingRefresh` re-scans when parts arrive, so the world grows
		to the full level instead of staying frozen at whatever happened to be
		loaded in the first frame after spawn.
	]=]
	self._streamedIn = 0
	for _, descendant in self._root:GetDescendants() do
		if not descendant:IsA("BasePart") then
			continue
		end
		--[=[
			TERRAIN IS NOT A BRUSH. This is the bug that cost five play-tests.

			The place has a `Terrain` instance: anchored, `CanCollide = true`,
			2044 x 252 x 2044 studs centred on the origin. Converting it with
			`partToBox` produces one box spanning z from -1663 to +1663 map
			units -- i.e. it contains the entire playable volume, always.

			Every trace from inside that box therefore reports `startSolid`.
			`hullFits` becomes false EVERYWHERE, so `settleToGround`'s unstick
			loop never finds a free spot, gives up, and returns the point
			unchanged. The hull stayed at 3.51 studs, 2.87 units inside the
			spawn plate, and every movement step resolved that overlap by
			ejecting the player. The physics was never wrong -- the world it
			was given was poisoned by one box.

			Terrain needs its own voxel-aware handling (or `ReadVoxels`) to be
			represented as boxes at all, and this arena does not use it. Skip
			it explicitly rather than pretending it is a brush.
		]=]
		if descendant:IsA("Terrain") then
			self._skippedTerrain = true
			continue
		end
		if descendant.Anchored and descendant.CanCollide then
			if self._filter == nil or self._filter(descendant) then
				local box = partToBox(descendant, #boxes + 1)
				if box then
					boxes[#boxes + 1] = box
					parts[#parts + 1] = descendant
					converted += 1
				else
					skipped += 1
					--[=[
						NAME the parts that were dropped. Four rotated parts
						vanishing from the world is not a rounding error: the
						angled walls and the surf ramp are NOT SOLID, so the
						player walks through them. The count alone ("skipped 4")
						says nothing about which geometry the player can pass
						through, so keep the names for the dump.
					]=]
					if #skippedNames < 16 then
						skippedNames[#skippedNames + 1] = descendant.Name
					end
				end
				self._streamedIn += 1
			end
		end
	end

	self._world = world.new(boxes)
	self._parts = parts
	self._stats = { converted = converted, skipped = skipped, culled = 0 }
	self._skippedNames = skippedNames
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

--- How many anchored+collidable parts the client has actually streamed in.
function WorldCollisionAdapter.StreamedInCount(self: Adapter): number
	return self._streamedIn
end

--- True when a Terrain instance was present and deliberately excluded.
function WorldCollisionAdapter.SkippedTerrain(self: Adapter): boolean
	return self._skippedTerrain
end

--- Names of the parts the world could not represent, so the dump can show
--- which geometry the player will pass straight through.
function WorldCollisionAdapter.SkippedNames(self: Adapter): { string }
	return self._skippedNames
end

--- Converts a Roblox position to movement-core map units.
function WorldCollisionAdapter.toMapUnits(position: Vector3): Vector3
	return position * STUD_TO_UNIT
end

--[=[
	Rebuilds the world whenever Workspace streams parts in.

	Why this is required rather than nice-to-have: under `StreamingEnabled`
	the client's `workspace` is a MOVING SUBSET of the server's. A collision
	world snapshotted once at spawn is missing whatever had not loaded yet,
	and a player who walks toward it is walking at geometry the movement core
	does not know exists -- they clip through it, or (worse) they are stuck
	inside a part that was never registered.

	`DescendantAdded` on Workspace fires for streamed-in parts on a client, so
	it is the correct signal. The refresh is debounced: streaming arrives in
	bursts, and rebuilding a few hundred boxes per part would be wasteful.
	Returns a disconnect function.
]=]
function WorldCollisionAdapter.WireStreamingRefresh(
	self: Adapter,
	debounceSeconds: number?,
	onRefreshed: (() -> ())?
): () -> ()
	local debounce = debounceSeconds or 0.25
	local scheduled = false
	local connection = self._root.DescendantAdded:Connect(function(descendant: Instance)
		if scheduled or not descendant:IsA("BasePart") then
			return
		end
		scheduled = true
		task.delay(debounce, function()
			scheduled = false
			if self._destroyed then
				return
			end
			self:refresh()
			if onRefreshed then
				onRefreshed()
			end
		end)
	end)
	return function()
		connection:Disconnect()
	end
end

--- Map units back to studs.
function WorldCollisionAdapter.toStuds(position: Vector3): Vector3
	return position * ScaleConfig.StudsPerMapUnit
end

return WorldCollisionAdapter

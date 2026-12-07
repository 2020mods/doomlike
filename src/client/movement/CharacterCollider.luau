--!strict

--[=[
	Seven-part body plan -> one collider.

	Why this exists
	---------------
	Roblox's R6 rig is six separate parts (Head, Torso, HumanoidRootPart, Left/Right
	Arm, Left/Right Leg), each with CanCollide = true, welded together. The movement
	controller is a kinematic character controller: it decides the position and
	writes velocity every fixed step. But the ENGINE also simulates those six
	convex parts and resolves them against the world on its own, between our
	writes. That produces exactly the artefacts a play-test reports as
	"step-up works wrong and the character feels sticky":

	  * the legs catch on the leading edge of a step that the controller already
	    decided to climb, so the snap fights the engine;
	  * walking into a corner, an arm or a leg wedges on the second wall and the
	    character stops dead even though the velocity says it should slide;
	  * two adjacent parts inside the same wall produce a double contact and a
	    visible shove when leaving it.

	GoldSrc avoids this by giving the player ONE AABB hull (32 x 32 x 72) and
	moving it kinematically: collisions are resolved by the movement code, not by
	the rigid-body solver. We do the same: the visual parts stop colliding and one
	anchored-but-root-following hull does the physical work.

	How it is built
	---------------
	  * Every visual BasePart on the character gets CanCollide = false and stays
	    welded, so it still animates and renders.
	  * A hidden `MovementHull` part is created inside the character, sized to the
	    profile's hull (GoldSrc 32x32x72 at 13.2 u/stud = 2.42 x 5.45 studs;
	    the campaign uses the DOOM box). It is anchored and repositioned to the
	    root every fixed step, which makes it a true kinematic hull: the engine
	    never pushes the character around on its own.
	  * Because the hull is anchored, it must be driven, never simulated, so the
	    controller sets its CFrame right before it writes the root's.

	The hull is deliberately EXCLUDED from the movement raycasts (the character is
	already filtered out of them), and everything else in the world still collides
	with it normally.

	Safety
	------
	If a character cannot be converted (a custom rig without the expected parts),
	the module leaves it untouched and reports false, so the caller can fall back
	to the previous behaviour instead of breaking the player.
]=]

local HULL_NAME = "GodlikeMovementHull"

export type HullConfig = {
	Width: number,
	Height: number,
	Depth: number,
}

export type CharacterCollider = {
	-- Applies the conversion. Returns the hull part, or nil if the rig was not
	-- one we can safely convert.
	Apply: (self: CharacterCollider, character: Model, config: HullConfig) -> BasePart?,
	-- Moves the hull to the character's current position. Call this AFTER the
	-- controller has written the root CFrame.
	Sync: (self: CharacterCollider, rootPart: BasePart, feetOffset: number) -> (),
	-- Restores the original parts (used on detach / respawn).
	Restore: (self: CharacterCollider) -> (),
	GetHull: (self: CharacterCollider) -> BasePart?,
}

type InternalR6BodyCollider = CharacterCollider & {
	_character: Model?,
	_hull: BasePart?,
	_savedCollide: { [BasePart]: boolean },
	_rootPart: BasePart?,
	_destroyed: boolean,
}

local CharacterCollider = {}
CharacterCollider.__index = CharacterCollider

function CharacterCollider.new(): CharacterCollider
	local self = (
		setmetatable({
			_character = nil,
			_hull = nil,
			_savedCollide = {},
			_rootPart = nil,
			_destroyed = false,
		}, CharacterCollider) :: any
	) :: InternalR6BodyCollider
	return self :: any
end

--[=[
	Converts the rig. Only limbs are allowed to exist; if the character has no
	HumanoidRootPart we refuse rather than guess.
]=]
function CharacterCollider.Apply(
	self: InternalR6BodyCollider,
	character: Model,
	config: HullConfig
): BasePart?
	if self._destroyed then
		return nil
	end

	self:Restore()

	local rootPart = character:FindFirstChild("HumanoidRootPart")
	if not rootPart or not rootPart:IsA("BasePart") then
		return nil
	end

	-- Every visual part stops colliding. This is the whole point: one collider,
	-- not six.
	local count = 0
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			self._savedCollide[descendant] = descendant.CanCollide
			descendant.CanCollide = false
			count += 1
		end
	end

	if count == 0 then
		return nil
	end

	local hull = Instance.new("Part")
	hull.Name = HULL_NAME
	hull.Size = Vector3.new(config.Width, config.Height, config.Depth)
	hull.Transparency = 1
	hull.CanCollide = true
	hull.CanQuery = true
	hull.CanTouch = false
	hull.Anchored = true
	hull.Massless = true
	hull.CastShadow = false
	hull.Locked = true
	-- Slightly beneath the visual rig so it never fights the camera, and sized
	-- from the soles up.
	hull.CFrame = CFrame.new(rootPart.Position - Vector3.new(0, config.Height * 0.5, 0))
	hull.Parent = character

	self._character = character
	self._rootPart = rootPart
	self._hull = hull

	return hull
end

--[=[
	Drives the anchored hull to the character. The hull's centre sits half its
	height below the top of the body, so it spans from the soles upward exactly
	like the GoldSrc hull does.
]=]
function CharacterCollider.Sync(self: InternalR6BodyCollider, rootPart: BasePart, feetOffset: number)
	local hull = self._hull
	if not hull or not hull.Parent then
		return
	end
	local halfHeight = hull.Size.Y * 0.5
	-- FeetOffset is the root -> soles distance; the hull bottom must be at the
	-- soles, so its centre is half its height above that.
	hull.CFrame = CFrame.new(rootPart.Position - Vector3.new(0, feetOffset - halfHeight, 0))
end

function CharacterCollider.Restore(self: InternalR6BodyCollider)
	for part, value in self._savedCollide do
		if part.Parent then
			pcall(function()
				part.CanCollide = value
			end)
		end
	end
	table.clear(self._savedCollide)

	if self._hull then
		self._hull:Destroy()
		self._hull = nil
	end

	self._character = nil
	self._rootPart = nil
end

function CharacterCollider.GetHull(self: InternalR6BodyCollider): BasePart?
	return self._hull
end

function CharacterCollider.Destroy(self: InternalR6BodyCollider)
	if self._destroyed then
		return
	end
	self._destroyed = true
	self:Restore()
end

return CharacterCollider

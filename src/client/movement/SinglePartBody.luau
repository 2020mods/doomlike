--!strict

--[=[
	One-part body.

	The player character is replaced by a SINGLE rectangular part -- a Quake /
	GoldSrc style player hull -- instead of the six-part R6 rig.

	Why
	---
	Every movement bug reported in play-testing traced back to the rig having six
	welded convex parts:

	  * legs catch on the leading edge of a step the controller already decided to
	    climb, so the snap fights the engine;
	  * an arm or a leg wedges on a second wall in a corner and the character stops
	    even though the velocity says it should slide;
	  * two adjacent parts generate two contacts and a visible shove when leaving
	    one;
	  * the root is an invisible part inside the torso, so any ray/clearance check
	    anchored at it silently measures the wrong height.

	A single box removes all four. It is also exactly how Quake and GoldSrc
	represent a player: one AABB, 32 x 72 x 32 units, moved kinematically.

	How it works
	------------
	  * The visible R6 parts are welded into a compact decoration avatar and made
	    non-colliding, then attached to the body part as a visual. If the owner
	    later wants a real Doomguy sprite or a different rig, this is the seam.
	  * The `Body` part is created with the profile hull size and becomes the
	    character's HumanoidRootPart. The Humanoid is kept (health, camera
	    subject, player wiring) but with `EvaluateStateMachine = false` so it never
	    simulates.
	  * Because the body is the root, `Humanoid.RootPart`, `Player.Character`
	    lookups and the camera all keep working with zero changes elsewhere.

	No Studio configuration is required: this runs in code, on spawn, and is
	idempotent. (A hand-built StarterCharacter cannot be used while the project is
	built from Rojo, because Rojo would not know how to create a character model
	inside StarterPlayer without a mapping -- and a single-part StarterCharacter
	also needs a Humanoid and a part named HumanoidRootPart to keep the default
	camera and player scripts working. Doing it in code keeps one source of truth.)
]=]

export type BodyConfig = {
	Width: number,
	Height: number,
	Depth: number,
	FeetOffset: number,
}

export type SinglePartBody = {
	Apply: (self: SinglePartBody, character: Model, config: BodyConfig) -> BasePart?,
	-- Duck / unduck: the GoldSrc hull is 72 tall standing and 36 crouched, and
	-- the body part IS the collision hull, so it has to change with the state.
	-- Size only: the move core has already written the new origin (its own
	-- PM_Duck), and the caller writes the CFrame immediately after this call.
	-- Moving the centre here as well would apply the duck twice.
	SetHeight: (self: SinglePartBody, height: number) -> (),
	Restore: (self: SinglePartBody) -> (),
	GetBody: (self: SinglePartBody) -> BasePart?,
}

type InternalSinglePartBody = SinglePartBody & {
	_character: Model?,
	_body: BasePart?,
	_originalRoot: BasePart?,
	_createdParts: { BasePart },
	_destroyed: boolean,
}

local BODY_NAME = "Body"

local SinglePartBody = {}
SinglePartBody.__index = SinglePartBody

function SinglePartBody.new(): SinglePartBody
	local self = (
		setmetatable({
			_character = nil,
			_body = nil,
			_originalRoot = nil,
			_createdParts = {},
			_destroyed = false,
		}, SinglePartBody) :: any
	) :: InternalSinglePartBody
	return self :: any
end

--[=[
	Replaces the multi-part rig with one body part.

	Returns the body part, which the caller must treat as the character root.
]=]
function SinglePartBody.Apply(
	self: InternalSinglePartBody,
	character: Model,
	config: BodyConfig
): BasePart?
	if self._destroyed then
		return nil
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return nil
	end

	local existing = character:FindFirstChild(BODY_NAME)
	if existing and existing:IsA("BasePart") and existing:GetAttribute("GodlikeBody") then
		-- Already converted (e.g. a second AttachCharacter call on respawn).
		self._character = character
		self._body = existing
		return existing
	end

	self:Restore()

	-- 1. Demote every original part to decoration: no collision, no query.
	local originals: { BasePart } = {}
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(originals, descendant)
			descendant.CanCollide = false
			descendant.CanQuery = false
			descendant.CanTouch = false
			descendant.Massless = true
		end
	end

	local originalRoot = character:FindFirstChild("HumanoidRootPart")
	local anchor = if originalRoot and originalRoot:IsA("BasePart")
		then originalRoot
		else originals[1] :: BasePart?

	if not anchor then
		return nil
	end
	self._originalRoot = anchor

	-- 2. Build the body part at the anchor's position.
	local body = Instance.new("Part")
	body.Name = BODY_NAME
	body.Size = Vector3.new(config.Width, config.Height, config.Depth)
	body.CFrame = anchor.CFrame
	body.Transparency = 0.75
	body.Color = Color3.fromRGB(90, 120, 170)
	body.Material = Enum.Material.SmoothPlastic
	--[=[
		ANCHORED. This looks wrong and is the single most important line here.

		`Humanoid.EvaluateStateMachine = false` stops the HUMANOID, but it does
		not stop Roblox PHYSICS: an unanchored part is still integrated by the
		solver every substep, still resolves its own contacts against the world,
		and still gets the depenetration impulse when it starts inside geometry.
		Our controller writes `CFrame` and `AssemblyLinearVelocity` once per
		10 ms step; the solver writes them at 240 Hz in between. Two integrators
		driving one body is what threw the player high into the air the moment
		they touched a key: the body overlapped the spawn plate, the solver
		resolved that overlap with an UPWARD impulse, and our next write
		"teleported" the part back -- repeatedly.

		TZ 4.5 already states the contract: "Roblox does not integrate the
		player's movement". Anchoring is how that contract is actually enforced.
		Collision against the world is decided by GoldSrcPlayerMove through
		WorldCollisionAdapter, not by the engine, so CanCollide is no longer
		what makes the player solid -- and the visual body is not the thing
		other players collide with either way (see R6BodyCollider for the
		alternative path).
	]=]
	body.Anchored = true
	body.CanCollide = false
	body.Massless = true
	body.CanQuery = true
	body.CanTouch = false
	body.TopSurface = Enum.SurfaceType.Smooth
	body.BottomSurface = Enum.SurfaceType.Smooth
	body.Parent = character
	body:SetAttribute("GodlikeBody", true)
	table.insert(self._createdParts, body)

	-- 3. Rig everything to the body so the rig still follows it visually. The
	--    original root becomes part of the decoration rather than the root.
	for _, part in originals do
		if part ~= body and part.Parent and part ~= anchor then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = part
			weld.Parent = part
		end
	end

	if anchor ~= body and anchor.Parent then
		-- Keep the anchor as a visual sub-part so nothing loses its parent, and
		-- hide it: it must not act as a second root.
		anchor.Transparency = 1
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = body
		weld.Part1 = anchor
		weld.Parent = anchor
	end

	-- 4. Make the body the root of the assembly and of the model.
	if originalRoot and originalRoot.Parent then
		originalRoot.Name = "OriginalRoot"
	end
	body.Name = "HumanoidRootPart"
	character.PrimaryPart = body
	if humanoid:IsA("Humanoid") then
		pcall(function()
			humanoid.RootPart = body
		end)
	end

	self._character = character
	self._body = body
	return body
end

--[=[
	Resizes the body in place. The caller has already moved the origin so that
	the SOLES are unchanged; this only changes the box around it.

	`centreAboveFeet` is otherwise unused, but it is passed explicitly rather than
	derived from `height * 0.5` so a future asymmetric hull (a GoldSrc crouch hull
	is symmetric, but a prone hull would not be) cannot silently drift.
]=]
function SinglePartBody.SetHeight(self: InternalSinglePartBody, height: number): ()
	local body = self._body
	if not body or self._destroyed then
		return
	end
	local size = body.Size
	if math.abs(size.Y - height) < 1e-4 then
		return
	end
	-- Resizing a part scales it around its CENTRE, so the soles move by half the
	-- difference. The movement core owns the position and has already placed the
	-- centre for the new hull, so the caller re-writes the CFrame right after
	-- this call and the soles end up where the core says they are. This function
	-- therefore only changes the size -- doing the compensation here as well
	-- would move the body twice.
	body.Size = Vector3.new(size.X, height, size.Z)
end

function SinglePartBody.Restore(self: InternalSinglePartBody)
	local character = self._character
	if character then
		local body = character:FindFirstChild("HumanoidRootPart")
		if body and body:IsA("BasePart") and body:GetAttribute("GodlikeBody") then
			local original = character:FindFirstChild("OriginalRoot")
			if original and original:IsA("BasePart") then
				original.Name = "HumanoidRootPart"
				self._body = nil
			end
		end
	end

	for _, part in self._createdParts do
		if part.Parent then
			part:Destroy()
		end
	end
	table.clear(self._createdParts)

	self._character = nil
	self._body = nil
	self._originalRoot = nil
end

function SinglePartBody.GetBody(self: InternalSinglePartBody): BasePart?
	return self._body
end

function SinglePartBody.Destroy(self: InternalSinglePartBody)
	if self._destroyed then
		return
	end
	self._destroyed = true
	self:Restore()
end

return SinglePartBody

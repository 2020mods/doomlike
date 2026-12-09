--!strict

--[=[

	THE LOADOUT: WHICH WEAPON IS IN WHICH SLOT, AND WHAT THE SLOT IS CALLED.

	This file exists because the weapons had data (`WeaponData`, the DOOM
	numbers) and a look (`WeaponConfig`, the view geometry) and NO ANSWER TO
	"WHICH ONE IS SELECTED". The player pressed 3 and nothing happened, because
	nothing owned the question.

	FIVE SLOTS, NOT SEVEN.

	A bhop/KZ server gives you a knife and a couple of guns, not an arsenal:
	the interesting decision in a speedrun is where to move, and a slot list
	long enough to need memory is a slot list that distracts. WeaponData keeps
	its DOOM numbers for everything; this is the subset the game actually puts
	in a hand, in the order a player reaches for them.

	THE KNIFE IS SLOT 1 AND IT IS THE DEFAULT.

	CS 1.6 gives every player a knife and a pistol; 1 is the knife. That order
	is muscle memory for the audience this is for, and it means the first thing
	a new player sees is not a gun they cannot fire.

	NO DAMAGE, NO AMMO, NO PROJECTILES.

	Deliberately. This is a parkour place: the weapon is a viewmodel that moves
	with the player and tells them what they are holding, and it costs the
	speed its own number (the gun below 250 is what makes the movement feel
	like a game with a gun in it). Firing is a muzzle flash and a sound, not a
	hitbox -- there is nothing to shoot. When there is, the slot table is where
	the weapon id already lives.

]=]

export type Slot = {
	-- 1..N. The number key that selects it.
	Number: number,
	-- The weapon id, matching WeaponData's keys so the two cannot drift.
	Id: string,
	-- What the HUD calls it. One word: the slot strip is not a sentence.
	Name: string,
	-- The top speed this weapon allows, in engine units. CS 1.6 gives the
	-- knife 250 and every gun less; that is what makes the choice a trade.
	MaxSpeed: number,
}

local SLOTS: { Slot } = {
	{ Number = 1, Id = "Fist", Name = "KNIFE", MaxSpeed = 250 },
	{ Number = 2, Id = "Pistol", Name = "PISTOL", MaxSpeed = 250 },
	{ Number = 3, Id = "Shotgun", Name = "SHOTGUN", MaxSpeed = 240 },
	{ Number = 4, Id = "Chaingun", Name = "RIFLE", MaxSpeed = 230 },
	{ Number = 5, Id = "RocketLauncher", Name = "LAUNCHER", MaxSpeed = 220 },
}

local WeaponSlots = {}

WeaponSlots.SLOTS = SLOTS

--- The default slot: the knife, because that is the fastest one to run with.
WeaponSlots.DEFAULT = SLOTS[1].Number

--- The slot that owns `id`, or nil.
---@param id string
---@return Slot?
function WeaponSlots.byId(id: string): Slot?
	for _, slot in SLOTS do
		if slot.Id == id then
			return slot
		end
	end
	return nil
end

--- The slot with this number, or nil.
---@param number number
---@return Slot?
function WeaponSlots.byNumber(number: number): Slot?
	for _, slot in SLOTS do
		if slot.Number == number then
			return slot
		end
	end
	return nil
end

--- The id currently held, given a number a key produced. Unknown numbers and
--- nil keep the current weapon rather than emptying the hand.
---@param current string
---@param number number?
---@return string
function WeaponSlots.resolve(current: string, number: number?): string
	if not number then
		return current
	end
	local slot = WeaponSlots.byNumber(number)
	return if slot then slot.Id else current
end

--- The top speed the given weapon id allows, or nil if the id is not a slot.
---@param id string
---@return number?
function WeaponSlots.maxSpeed(id: string): number?
	local slot = WeaponSlots.byId(id)
	return if slot then slot.MaxSpeed else nil
end

--- The strip a HUD draws: "1 KNIFE  2 PISTOL  ...", with the held one marked.
---@param held string
---@return string
function WeaponSlots.strip(held: string): string
	local parts = {}
	for _, slot in SLOTS do
		local mark = if slot.Id == held then "[" else " "
		local close = if slot.Id == held then "]" else " "
		table.insert(parts, string.format("%s%d %s%s", mark, slot.Number, slot.Name, close))
	end
	return table.concat(parts, "  ")
end

return table.freeze(WeaponSlots)

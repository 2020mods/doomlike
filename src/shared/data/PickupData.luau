--!strict

--[=[
	Pickup table — the single source of truth for every collectible.

	All amounts are ORIGINAL DOOM values (hit points, armor points, map units,
	ammo units). Difficulty doubling is applied by the runtime, never stored here.

	Verification sources (linuxdoom-1.10, commit a77dfb96):
	  - `p_inter.c` — P_TouchSpecialThing (per-item grants and refusal rules),
	                  P_GiveAmmo, P_GiveBody, P_GiveArmor.
	  - `p_inter.c` — maxammo[] = {200 bullets, 50 shells, 300 cells, 50 rockets}
	                  and clipammo[] = {10, 4, 20, 1}.
	  - `d_items.h` — MAXHEALTH = 100 for the "don't pick up when full" rule.

	Pickup rules implemented by data, enforced on the server:
	  - Health/Armor bonuses are ALWAYS picked up, even at 200%.
	  - Stimpack/Medikit are refused at health >= 100 (P_GiveBody MAXHEALTH).
	  - Security armor is refused at armor >= 100, megaarmor at >= 200.
	  - Ammo is refused when that ammo type is already at its cap.
	  - Medikit changes its message when health < 25 ("that you REALLY need").
	  - Keys are kept for the level only.
]=]

export type PickupKind = "Health" | "Armor" | "Ammo" | "Weapon" | "Key" | "Powerup" | "Backpack"

export type PickupDef = {
	Id: string,
	Kind: PickupKind,
	NameEn: string,
	NameRu: string,
	-- Health / armor points, or ammo units, granted on pickup.
	Amount: number,
	-- Optional absolute cap this pickup can raise the stat to (100 / 200).
	Cap: number?,
	-- How the amount is applied: "Set" overwrites (armor pickups), "Add" stacks
	-- (health/armor bonuses, ammo, health kits).
	Grant: "Set" | "Add",
	-- Ammo type for Ammo pickups.
	AmmoType: string?,
	-- True when the pickup is refused at full value / full ammo.
	RefuseWhenFull: boolean,
	-- Keys: "Red" or "Blue".
	KeyColor: string?,
	-- True when the pickup is counted as a "bonus" for the evil-grin face.
	CountsAsBonus: boolean,
	MessageId: string,
	ImplementedInMvp: boolean,
}

local Pickups: { [string]: PickupDef } = {
	HealthBonus = {
		Id = "HealthBonus",
		Kind = "Health",
		NameEn = "Health bonus",
		NameRu = "БОНУС К ЗДОРОВЬЮ",
		Amount = 1,
		Cap = 200,
		Grant = "Add",
		RefuseWhenFull = false,
		CountsAsBonus = true,
		MessageId = "GotHealthBonus",
		ImplementedInMvp = true,
	},
	Stimpack = {
		Id = "Stimpack",
		Kind = "Health",
		NameEn = "Stimpack",
		NameRu = "СТИМУЛЯТОР",
		Amount = 10,
		Cap = 100,
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotStimpack",
		ImplementedInMvp = true,
	},
	Medikit = {
		Id = "Medikit",
		Kind = "Health",
		NameEn = "Medikit",
		NameRu = "АПТЕЧКА",
		Amount = 25,
		Cap = 100,
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		-- P_TouchSpecialThing switches to GOTMEDINEED when health < 25.
		MessageId = "GotMedikit",
		ImplementedInMvp = true,
	},
	ArmorBonus = {
		Id = "ArmorBonus",
		Kind = "Armor",
		NameEn = "Armor bonus",
		NameRu = "БОНУС К БРОНЕ",
		Amount = 1,
		Cap = 200,
		Grant = "Add",
		RefuseWhenFull = false,
		CountsAsBonus = true,
		MessageId = "GotArmorBonus",
		ImplementedInMvp = true,
	},
	SecurityArmor = {
		Id = "SecurityArmor",
		Kind = "Armor",
		NameEn = "Security armor",
		NameRu = "ЗЕЛЁНАЯ БРОНЯ",
		Amount = 100,
		Cap = 100,
		Grant = "Set",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotArmor",
		ImplementedInMvp = true,
	},
	MegaArmor = {
		Id = "MegaArmor",
		Kind = "Armor",
		NameEn = "Megaarmor",
		NameRu = "СИНЯЯ МЕГАБРОНЯ",
		Amount = 200,
		Cap = 200,
		Grant = "Set",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotMegaArmor",
		ImplementedInMvp = true,
	},
	Clip = {
		Id = "Clip",
		Kind = "Ammo",
		NameEn = "Clip",
		NameRu = "ОБОЙМА",
		Amount = 10,
		AmmoType = "Bullets",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotClip",
		ImplementedInMvp = true,
	},
	BulletBox = {
		Id = "BulletBox",
		Kind = "Ammo",
		NameEn = "Box of bullets",
		NameRu = "КОРОБКА ПАТРОНОВ",
		Amount = 50,
		AmmoType = "Bullets",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotClipBox",
		ImplementedInMvp = true,
	},
	Shells = {
		Id = "Shells",
		Kind = "Ammo",
		NameEn = "Shotgun shells",
		NameRu = "ДРОБЬ",
		Amount = 4,
		AmmoType = "Shells",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotShells",
		ImplementedInMvp = true,
	},
	ShellBox = {
		Id = "ShellBox",
		Kind = "Ammo",
		NameEn = "Box of shells",
		NameRu = "КОРОБКА ДРОБИ",
		Amount = 20,
		AmmoType = "Shells",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotShellBox",
		ImplementedInMvp = true,
	},
	Rocket = {
		Id = "Rocket",
		Kind = "Ammo",
		NameEn = "Rocket",
		NameRu = "РАКЕТА",
		Amount = 1,
		AmmoType = "Rockets",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotRocket",
		ImplementedInMvp = true,
	},
	RocketBox = {
		Id = "RocketBox",
		Kind = "Ammo",
		NameEn = "Box of rockets",
		NameRu = "КОРОБКА РАКЕТ",
		Amount = 5,
		AmmoType = "Rockets",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotRocketBox",
		ImplementedInMvp = true,
	},
	Cell = {
		Id = "Cell",
		Kind = "Ammo",
		NameEn = "Energy cell",
		NameRu = "ЭНЕРГОЯЧЕЙКА",
		Amount = 20,
		AmmoType = "Cells",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotCell",
		ImplementedInMvp = true,
	},
	CellPack = {
		Id = "CellPack",
		Kind = "Ammo",
		NameEn = "Energy cell pack",
		NameRu = "ПАК ЭНЕРГОЯЧЕЕК",
		Amount = 100,
		AmmoType = "Cells",
		Grant = "Add",
		RefuseWhenFull = true,
		CountsAsBonus = false,
		MessageId = "GotCellPack",
		ImplementedInMvp = true,
	},
	Backpack = {
		Id = "Backpack",
		Kind = "Backpack",
		NameEn = "Backpack",
		NameRu = "РЮКЗАК С БОЕПРИПАСАМИ",
		-- Doubles every ammo cap once, then grants one of each ammo clip.
		Amount = 1,
		RefuseWhenFull = false,
		CountsAsBonus = true,
		MessageId = "GotBackpack",
		ImplementedInMvp = true,
	},
	RedKeycard = {
		Id = "RedKeycard",
		Kind = "Key",
		NameEn = "Red keycard",
		NameRu = "КРАСНАЯ КЛЮЧ-КАРТА",
		Amount = 1,
		KeyColor = "Red",
		RefuseWhenFull = false,
		CountsAsBonus = false,
		MessageId = "GotRedCard",
		ImplementedInMvp = true,
	},
	BlueKeycard = {
		Id = "BlueKeycard",
		Kind = "Key",
		NameEn = "Blue keycard",
		NameRu = "СИНЯЯ КЛЮЧ-КАРТА",
		Amount = 1,
		KeyColor = "Blue",
		RefuseWhenFull = false,
		CountsAsBonus = false,
		MessageId = "GotBlueCard",
		ImplementedInMvp = true,
	},
}

--[=[
	Dropped-clip variant used by P_KillMobj for zombiemen: MF_DROPPED clips grant
	half a clip (clipammo/2 = 5 bullets) instead of 10.
]=]
local DROPPED_CLIP_AMOUNT = 5

local PickupData = {
	Pickups = Pickups,

	-- Backpack contents, exactly what P_TouchSpecialThing grants.
	BackpackContents = {
		Bullets = 10,
		Shells = 4,
		Rockets = 1,
		Cells = 20,
	} :: { [string]: number },

	-- Armor absorption: type 1 (green) saves 1/3, type 2 (blue) saves 1/2.
	ArmorAbsorption = {
		Green = 1 / 3,
		Blue = 1 / 2,
	},

	HealthCaps = {
		Normal = 100,
		Bonus = 200,
	},

	-- Message shown when a medikit is used below this health.
	CriticalHealthThreshold = 25,

	EnemyDropClipAmount = DROPPED_CLIP_AMOUNT,

	-- Keys never persist across levels (cleared on level exit).
	KeysResetOnLevelExit = true,
}

--[=[
	Whether the pickup is refused outright given the current stat values.
	`currentAmmo` is only consulted for Ammo pickups.
]=]
function PickupData.isRefused(
	pickup: PickupDef,
	currentHealth: number,
	currentArmor: number,
	currentAmmo: number
): boolean
	if not pickup.RefuseWhenFull then
		return false
	end

	if pickup.Kind == "Health" then
		return currentHealth >= (pickup.Cap or PickupData.HealthCaps.Normal)
	elseif pickup.Kind == "Armor" then
		return currentArmor >= (pickup.Cap or PickupData.HealthCaps.Normal)
	elseif pickup.Kind == "Ammo" then
		local base = BASE_MAX_AMMO[pickup.AmmoType or ""]
		if not base then
			return false
		end
		return currentAmmo >= base
	end

	return false
end

--[=[
	Applies the pickup to a plain stat table. `stats` must contain Health,
	Armor, ArmorType ("None" | "Green" | "Blue"), Backpack (boolean), and
	Ammo keyed by ammo type. Returns the resulting stats plus a flag telling the
	caller whether anything actually changed.
]=]
export type PlayerStats = {
	Health: number,
	Armor: number,
	ArmorType: "None" | "Green" | "Blue",
	Backpack: boolean,
	-- Keyed by ammo type ("Bullets" / "Shells" / "Rockets" / "Cells").
	Ammo: { [string]: number },
}

export type ApplyResult = {
	Changed: boolean,
	Stats: PlayerStats,
}

local BASE_MAX_AMMO: { [string]: number } = {
	Bullets = 200,
	Shells = 50,
	Rockets = 50,
	Cells = 300,
}

local function maxAmmoFor(stats: PlayerStats, ammoType: string): number
	local base = BASE_MAX_AMMO[ammoType]
	if not base then
		return 0
	end
	if stats.Backpack then
		return base * 2
	end
	return base
end

function PickupData.maxAmmoFor(stats: PlayerStats, ammoType: string): number
	return maxAmmoFor(stats, ammoType)
end

function PickupData.apply(pickup: PickupDef, stats: PlayerStats, doubleAmmo: boolean): ApplyResult
	local nextStats: PlayerStats = {
		Health = stats.Health,
		Armor = stats.Armor,
		ArmorType = stats.ArmorType,
		Backpack = stats.Backpack,
		Ammo = table.clone(stats.Ammo),
	}

	local changed = false

	if pickup.Kind == "Health" then
		local cap = pickup.Cap or 200
		if nextStats.Health >= cap then
			return { Changed = false, Stats = nextStats }
		end
		if pickup.RefuseWhenFull and nextStats.Health >= 100 then
			-- P_GiveBody refuses to heal at MAXHEALTH (100).
			return { Changed = false, Stats = nextStats }
		end
		-- Health bonuses can exceed 100 and stack up to 200; stimpack and
		-- medikit stop at MAXHEALTH.
		local granted = math.min(pickup.Amount, cap - nextStats.Health)
		if granted <= 0 then
			return { Changed = false, Stats = nextStats }
		end
		nextStats.Health = nextStats.Health + granted
		changed = true
	elseif pickup.Kind == "Armor" then
		local cap = pickup.Cap or PickupData.HealthCaps.Normal
		if pickup.Grant == "Set" then
			-- P_GiveArmor overwrites the value and type, and refuses when the
			-- player already has at least that much armor of equal grade.
			if nextStats.Armor >= pickup.Amount then
				return { Changed = false, Stats = nextStats }
			end
			nextStats.Armor = pickup.Amount
			nextStats.ArmorType = if pickup.Amount >= 200 then "Blue" else "Green"
			changed = true
		else
			-- Armor bonuses add 1 point each, up to 200, and give green armor
			-- if the player has none (`if (!player->armortype) armortype = 1`).
			if nextStats.Armor >= cap then
				return { Changed = false, Stats = nextStats }
			end
			nextStats.Armor = math.min(nextStats.Armor + pickup.Amount, cap)
			if nextStats.ArmorType == "None" then
				nextStats.ArmorType = "Green"
			end
			changed = true
		end
	elseif pickup.Kind == "Ammo" then
		local ammoType = pickup.AmmoType
		if not ammoType then
			return { Changed = false, Stats = nextStats }
		end
		local maxAmmo = maxAmmoFor(nextStats, ammoType)
		if nextStats.Ammo[ammoType] >= maxAmmo then
			return { Changed = false, Stats = nextStats }
		end
		local amount = pickup.Amount * (if doubleAmmo then 2 else 1)
		nextStats.Ammo[ammoType] = math.min(nextStats.Ammo[ammoType] + amount, maxAmmo)
		changed = true
	elseif pickup.Kind == "Backpack" then
		-- Only the first backpack doubles the caps; later ones are ammo only.
		nextStats.Backpack = true
		for ammoType, amount in PickupData.BackpackContents do
			local maxAmmo = maxAmmoFor(nextStats, ammoType)
			local grant = amount * (if doubleAmmo then 2 else 1)
			nextStats.Ammo[ammoType] = math.min(nextStats.Ammo[ammoType] + grant, maxAmmo)
		end
		changed = true
	elseif pickup.Kind == "Key" then
		changed = true
	end

	return { Changed = changed, Stats = nextStats }
end

export type PickupDataModule = typeof(PickupData)

return table.freeze(PickupData)

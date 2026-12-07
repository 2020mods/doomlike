--!strict

--[=[
	Shared UI configuration: palette, typography, layout metrics, and every
	on-screen string (translated to Russian, fixed here so wording never drifts
	between HUD, intermission, and menus).

	Pixel-font approach (fixed decision): Roblox ships no bitmap font, so all
	DOOM-style text uses `Enum.Font.Code` (a monospace, blocky-looking font) at
	integer-scaled text sizes, with a hard black drop shadow. Icons, the marine
	face, and weapon sprites use our own placeholder pixel art under
	`src/shared/assets` (added in a later step). If a licensed pixel font becomes
	available it can be swapped in one place via `UiConfig.FontName`.

	This module is intentionally Roblox-API free (the font is stored as a string
	name) so layout and strings can be unit-tested offline.

	All strings labelled "close to the original" are Russian renderings of the
	`d_englsh.h` messages; the English originals are recorded next to them for
	verification.
]=]

export type DoomColor = {
	R: number,
	G: number,
	B: number,
}

export type UiConfigType = {
	-- `Enum.Font` member name; the client maps it with `Enum.Font[FontName]`.
	FontName: string,
	-- Integer text sizes; kept small and crisp to imitate a pixel font.
	TextSizes: {
		Small: number,
		Normal: number,
		Large: number,
		Huge: number,
	},
	-- Classic DOOM II palette (RGB 0-255 so it stays engine-neutral).
	Colors: {
		Red: DoomColor,
		DarkRed: DoomColor,
		Yellow: DoomColor,
		Gold: DoomColor,
		White: DoomColor,
		Gray: DoomColor,
		DarkGray: DoomColor,
		Black: DoomColor,
		Green: DoomColor,
		StatusBarMetal: DoomColor,
		StatusBarInset: DoomColor,
		ArmorGreen: DoomColor,
		ArmorBlue: DoomColor,
		KeyRed: DoomColor,
		KeyBlue: DoomColor,
		KeyYellow: DoomColor,
	},
	-- Layout metrics, expressed as fractions of the viewport.
	Layout: {
		StatusBarHeightFraction: number,
		MessageOriginXPixels: number,
		MessageOriginYPixels: number,
		MessageLineSpacingPixels: number,
		-- DOOM prints the pickup/level messages at the top-left, above the view.
		StatusBarPaddingPixels: number,
		CenterMessageHoldSeconds: number,
	},
	Messages: {
		-- Placeed clip is 10 bullets; the dropped clip grants 5 but reuses this line.
		GotClip: string,
		GotClipBox: string,
		GotShells: string,
		GotShellBox: string,
		GotRocket: string,
		GotRocketBox: string,
		GotCell: string,
		GotCellPack: string,
		GotStimpack: string,
		GotMedikit: string,
		GotMedikitCritical: string,
		GotHealthBonus: string,
		GotArmorBonus: string,
		GotArmor: string,
		GotMegaArmor: string,
		GotBackpack: string,
		GotRedCard: string,
		GotBlueCard: string,
		GotShotgun: string,
		GotSuperShotgun: string,
		GotChainsaw: string,
		GotRocketLauncher: string,
		GotPlasmaRifle: string,
		GotBFG: string,
		GotChaingun: string,

		-- Locked doors, single format.
		NeedBlueKey: string,
		NeedRedKey: string,
		NeedYellowKey: string,

		-- Intermission.
		Kills: string,
		Items: string,
		Secrets: string,
		Time: string,
		Par: string,
		TimeSucks: string,

		-- Level titles.
		LevelMAP01: string,
		LevelMAP02: string,
	},
	-- Original English strings, for verification against d_englsh.h.
	EnglishReference: { [string]: string },
}

local UiConfig: UiConfigType = {
	FontName = "Code",

	TextSizes = {
		Small = 14,
		Normal = 18,
		Large = 28,
		Huge = 44,
	},

	Colors = {
		Red = { R = 220, G = 32, B = 32 },
		DarkRed = { R = 128, G = 16, B = 16 },
		Yellow = { R = 236, G = 220, B = 120 },
		Gold = { R = 214, G = 178, B = 56 },
		White = { R = 236, G = 236, B = 236 },
		Gray = { R = 128, G = 128, B = 128 },
		DarkGray = { R = 72, G = 72, B = 72 },
		Black = { R = 0, G = 0, B = 0 },
		Green = { R = 64, G = 168, B = 64 },
		StatusBarMetal = { R = 88, G = 88, B = 84 },
		StatusBarInset = { R = 40, G = 40, B = 38 },
		ArmorGreen = { R = 48, G = 144, B = 48 },
		ArmorBlue = { R = 48, G = 72, B = 176 },
		KeyRed = { R = 200, G = 32, B = 32 },
		KeyBlue = { R = 48, G = 88, B = 216 },
		KeyYellow = { R = 216, G = 192, B = 48 },
	},

	Layout = {
		-- The classic status bar is 32 px of a 200 px screen.
		StatusBarHeightFraction = 32 / 200,
		MessageOriginXPixels = 16,
		MessageOriginYPixels = 16,
		MessageLineSpacingPixels = 20,
		StatusBarPaddingPixels = 8,
		CenterMessageHoldSeconds = 1.6,
	},

	Messages = {
		GotClip = "PICKED UP A CLIP.",
		GotClipBox = "PICKED UP A BOX OF BULLETS.",
		GotShells = "PICKED UP SHELLS.",
		GotShellBox = "PICKED UP A BOX OF SHELLS.",
		GotRocket = "PICKED UP A ROCKET.",
		GotRocketBox = "PICKED UP A BOX OF ROCKETS.",
		GotCell = "PICKED UP AN ENERGY CELL.",
		GotCellPack = "PICKED UP A PACK OF CELLS.",
		GotStimpack = "PICKED UP A STIMPACK.",
		GotMedikit = "PICKED UP A MEDIKIT.",
		GotMedikitCritical = "PICKED UP A MEDIKIT. THAT WAS CLOSE.",
		GotHealthBonus = "PICKED UP A HEALTH BONUS.",
		GotArmorBonus = "PICKED UP AN ARMOR BONUS.",
		GotArmor = "PICKED UP ARMOR.",
		GotMegaArmor = "PICKED UP MEGA ARMOR!",
		GotBackpack = "PICKED UP A BACKPACK FULL OF AMMO!",
		GotRedCard = "PICKED UP THE RED KEYCARD.",
		GotBlueCard = "PICKED UP THE BLUE KEYCARD.",
		GotShotgun = "GOT THE SHOTGUN!",
		GotSuperShotgun = "GOT THE SUPER SHOTGUN!",
		GotChainsaw = "THE CHAINSAW! GO FIND SOMETHING TO CUT!",
		GotRocketLauncher = "GOT THE ROCKET LAUNCHER!",
		GotPlasmaRifle = "GOT THE PLASMA RIFLE!",
		GotBFG = "GOT THE BFG9000! OH YES!",
		GotChaingun = "GOT THE CHAINGUN!",

		NeedBlueKey = "YOU NEED A BLUE KEY TO OPEN THIS.",
		NeedRedKey = "YOU NEED A RED KEY TO OPEN THIS.",
		NeedYellowKey = "YOU NEED A YELLOW KEY TO OPEN THIS.",

		Kills = "KILLS",
		Items = "ITEMS",
		Secrets = "SECRETS",
		Time = "TIME",
		Par = "PAR",
		TimeSucks = "THAT TIME WAS BAD",

		LevelMAP01 = "ENTRYWAY",
		LevelMAP02 = "UNDERHALLS",
	},

	EnglishReference = {
		GotClip = "Picked up a clip.",
		GotClipBox = "Picked up a box of bullets.",
		GotShells = "Picked up 4 shotgun shells.",
		GotShellBox = "Picked up a box of shotgun shells.",
		GotStimpack = "Picked up a stimpack.",
		GotMedikit = "Picked up a medikit.",
		GotMedikitCritical = "Picked up a medikit that you REALLY need!",
		GotHealthBonus = "Picked up a health bonus.",
		GotArmorBonus = "Picked up an armor bonus.",
		GotArmor = "Picked up the armor.",
		GotMegaArmor = "Picked up the MegaArmor!",
		GotBackpack = "Picked up a backpack full of ammo!",
		GotRedCard = "Picked up a red keycard.",
		GotBlueCard = "Picked up a blue keycard.",
		GotShotgun = "You got the shotgun!",
		GotSuperShotgun = "You got the super shotgun!",
		GotChainsaw = "A chainsaw!  Find some meat!",
		GotRocketLauncher = "You got the rocket launcher!",
		GotPlasmaRifle = "You got the plasma gun!",
		GotBFG = "You got the BFG9000!  Oh, yes.",
		GotChaingun = "You got the chaingun!",
		TimeSucks = "TIME SUCKS",
	},
}

return table.freeze(UiConfig)

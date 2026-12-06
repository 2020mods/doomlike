--!strict

--[=[
	Weapon presentation configuration.

	Contains no original engine numbers: damage, ammo, and timing live in
	`src/shared/data/WeaponData.luau`. This file only holds how the weapon is
	drawn and animated in Roblox (viewmodel bob, recoil, flash), so weapon feel
	can be tuned without touching gameplay values.

	Viewmodel approach (fixed decision for the project): a single `ImageLabel`
	per weapon in a ScreenGui, anchored bottom-center above the status bar.
	`ViewportFrame` models are deliberately not used — they cost more and the
	classic look is 2D sprites anyway.
]=]

export type WeaponViewConfig = {
	-- Resting position of the viewmodel, in pixels from the bottom-center anchor.
	BaseOffsetX: number,
	BaseOffsetY: number,
	-- Scale of the sprite in pixels (source pixel art is drawn 1:1 then scaled).
	SpriteScale: number,

	-- Walking bob: vertical/horizontal amplitude in pixels and cycles per second.
	BobAmplitudeX: number,
	BobAmplitudeY: number,
	BobFrequency: number,
	-- Bob is driven by actual horizontal speed, capped at this fraction of run speed.
	BobSpeedFraction: number,

	-- Recoil: how far the sprite kicks back/up on a shot, and how fast it recovers.
	RecoilKickY: number,
	RecoilKickRot: number,
	RecoilRecoveryPerSecond: number,

	-- Muzzle flash duration in seconds and how bright the screen light gets.
	FlashDuration: number,
	FlashLightBrightness: number,

	-- Weapon raise/lower animation duration in seconds.
	RaiseDuration: number,
	LowerDuration: number,
}

export type WeaponConfigType = {
	View: WeaponViewConfig,
	-- Weapon ids that can be selected with number keys, in slot order.
	SelectableSlots: { number },
	-- Slot 1 toggles between these two when both are owned.
	SlotOnePair: { string },
	-- Slot 3 toggles between these two when both are owned.
	SlotThreePair: { string },
}

local WeaponConfig: WeaponConfigType = {
	View = {
		BaseOffsetX = 0,
		BaseOffsetY = 44,
		SpriteScale = 4,

		BobAmplitudeX = 6,
		BobAmplitudeY = 5,
		BobFrequency = 2.2,
		BobSpeedFraction = 0.65,

		RecoilKickY = 10,
		RecoilKickRot = 1.5,
		RecoilRecoveryPerSecond = 60,

		FlashDuration = 0.06,
		FlashLightBrightness = 0.6,

		RaiseDuration = 0.18,
		LowerDuration = 0.14,
	},

	SelectableSlots = { 1, 2, 3, 4, 5, 6, 7 },
	SlotOnePair = { "Fist", "Chainsaw" },
	SlotThreePair = { "Shotgun", "SuperShotgun" },
}

return table.freeze(WeaponConfig)

--!strict

--[=[
	First-person free-look camera configuration.
	Direct mouse input without forced smoothing, shoulder offsets, or tactical lean.
]=]

export type CameraConfigType = {
	-- Radians per pixel of mouse delta.
	SensitivityX: number,
	SensitivityY: number,
	InvertY: boolean,

	-- Vertical look limits in degrees.
	MinPitchDeg: number,
	MaxPitchDeg: number,

	--[=[
		Field of view: VERTICAL degrees, because Roblox's Camera.FieldOfView is
		vertical.

		DOOM, Quake and GoldSrc all use a 90-degree HORIZONTAL field of view at
		4:3. Converting that to one number for Roblox: keeping the 4:3 vertical
		value (73.74 deg) on a 16:9 screen gives 106.26 deg horizontal, which is
		the aspect-correct behaviour every one of those engines has.

		This used to be 85 vertical, which is 116.9 deg horizontal at 16:9 -- 30%
		wider than Counter-Strike on the same monitor. That is why the parkour
		mode did not read as CS: geometry, corners and jump distances all look
		further away with a wider lens.
	]=]
	FieldOfView: number,

	-- Eye height offset above the body centre (studs).
	--
	-- GoldSrc puts the eye at 64 units above the feet on a 72-unit hull
	-- (VEC_VIEW = (0,0,64), VEC_HULL_MAX.z = 72). The body centre is at
	-- 72/2 = 36 units, so the eye is 64 - 36 = 28 units above the centre:
	--     28 / 13.2 = 2.1212 studs
	-- Keeping the eye inside the hull matters: it must stay BELOW half the body
	-- height (2.7273) or the camera leaves the body and can see over walls.
	EyeHeightOffset: number,

	-- Optional view bobbing (disabled by default so raw movement can be verified clearly).
	ViewBobEnabled: boolean,
	ViewBobFrequency: number,
	ViewBobAmplitudeY: number,
	ViewBobAmplitudeX: number,
}

local CameraConfig: CameraConfigType = {
	SensitivityX = 0.0032,
	SensitivityY = 0.0032,
	InvertY = false,

	MinPitchDeg = -85,
	MaxPitchDeg = 85,

	-- 90 deg horizontal at 4:3 -> vertical for Roblox.
	FieldOfView = 2 * math.deg(math.atan(math.tan(math.rad(45)) * 3 / 4)),

	--[=[
		Eye offset above the ROOT (which is the body centre), for the DEFAULT
		body. The controller recomputes it per profile: the two families have
		different eye positions and different body heights.

		  GoldSrc: eye 64 u above the feet, hull 72 u, centre 36 -> 28 u above
		           centre = 2.1212 studs;
		  DOOM:    viewheight 41 u above the feet, box 56 u, centre 28 -> 13 u
		           above centre = 0.9848 studs.
	]=]
	EyeHeightOffset = 28 / 13.2,

	ViewBobEnabled = false,
	ViewBobFrequency = 10.5,
	ViewBobAmplitudeY = 0.14,
	ViewBobAmplitudeX = 0.06,
}

return table.freeze(CameraConfig)

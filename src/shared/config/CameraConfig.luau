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

	-- Field of view in degrees.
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

	FieldOfView = 85,

	-- 28 GoldSrc units above the body centre = 2.1212 studs (64-unit eye height
	-- on the 72-unit hull). Measured from the ROOT, which is the body centre.
	EyeHeightOffset = 28 / 13.2,

	ViewBobEnabled = false,
	ViewBobFrequency = 10.5,
	ViewBobAmplitudeY = 0.14,
	ViewBobAmplitudeX = 0.06,
}

return table.freeze(CameraConfig)

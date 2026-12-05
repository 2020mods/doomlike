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

	-- Eye height offset above HumanoidRootPart center (studs).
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

	-- R6 eye height: HumanoidRootPart center (3.0) + 1.5 = 4.5 studs above floor.
	EyeHeightOffset = 1.5,

	ViewBobEnabled = false,
	ViewBobFrequency = 10.5,
	ViewBobAmplitudeY = 0.14,
	ViewBobAmplitudeX = 0.06,
}

return table.freeze(CameraConfig)

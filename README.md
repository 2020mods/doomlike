# Parkour Test Place (`doomlike`)

Standalone Roblox R6 test place combining DOOM-style ground movement with a nerfed Quake-style `AirAccelerate` and direct first-person free-look camera.

## Structure

- `default.project.json` — Rojo project mapping.
- `src/shared/config/MovementConfig.luau` — Tunable movement, friction, strafe, diagonal, and collision parameters (in Roblox studs and studs/s).
- `src/shared/config/CameraConfig.luau` — Mouse sensitivity, FOV, pitch limits, and optional view bobbing (disabled by default).
- `src/shared/movement/DoomMovementMath.luau` — Pure Luau movement, wall-sliding, and mouse-look math (frame-rate independent).
- `src/client/camera/FirstPersonCameraController.luau` — Direct first-person free-look camera (zero roll, no smoothing, respawn/focus/UI safe).
- `src/client/movement/DoomMovementController.luau` — Custom horizontal movement controller overriding default `Humanoid` locomotion.
- `src/client/ui/MovementDebugHud.luau` — Toggleable (`F3`) telemetry HUD for tuning feel.
- `src/client/ClientBootstrap.client.luau` — Single client entrypoint managing controller lifecycles.
- `src/server/world/TestArenaBuilder.server.luau` — Procedural minimal test arena (open yard, 6/8/12-stud corridors, 90°/45° walls, strafe pillars, ledge/ramp).
- `tests/run_luau_tests.mjs` — Offline Luau syntax check and unit tests for `DoomMovementMath`.

## Studio Mapping (Manual or Rojo)

- `src/shared` -> `ReplicatedStorage.DoomlikeShared`
- `src/server` -> `ServerScriptService.DoomlikeServer`
- `src/client` -> `StarterPlayer.StarterCharacterScripts.DoomlikeClient`

## Default Controls

- `W A S D` / Arrow keys — Move & strafe
- Mouse — Free look
- `Shift` — Walk (always-run enabled by default; configurable in `MovementConfig.AlwaysRunDefault`)
- `LeftAlt` (hold) — Temporarily unlock cursor
- `F3` — Toggle Debug HUD

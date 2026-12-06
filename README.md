# Parkour Test Place (`doomlike`)

Standalone Roblox R6 place combining DOOM-style ground movement with a nerfed Quake-style `AirAccelerate` and a direct first-person free-look camera. The project is being grown step by step into a DOOM II-style level set (MAP01 "Entryway", MAP02 "Underhalls").

## Current status

- **Step 1 — Movement & camera:** done. DOOM exponential acceleration/friction, diagonal strafe, wall sliding, GZDoom-style auto step-up, plus jumping with coyote time and a jump buffer. Air physics use a nerfed Quake `AirAccelerate` with a hard `MaxAirSpeed` cap.
- **Step 2 — UI & automap:** done. Custom playtime leaderboard and a DOOM II-style vector automap (`Backquote`).
- **Step 0 (data layer, retro-fitted ahead of combat):** done. All weapon, enemy, pickup, difficulty, player, and level tables now exist with values verified against the original `linuxdoom-1.10` source.

## Structure

### Movement, camera, UI

- `default.project.json` — Rojo project mapping.
- `src/shared/config/MovementConfig.luau` — Tunable movement, friction, strafe, diagonal, air, and collision parameters (Roblox studs and studs/s).
- `src/shared/config/CameraConfig.luau` — Mouse sensitivity, FOV, pitch limits, and optional view bobbing (disabled by default).
- `src/shared/movement/DoomMovementMath.luau` — Pure Luau movement, wall-sliding, and mouse-look math (frame-rate independent).
- `src/client/camera/FirstPersonCameraController.luau` — Direct first-person free-look camera (zero roll, no smoothing, respawn/focus/UI safe).
- `src/client/movement/DoomMovementController.luau` — Custom horizontal movement controller overriding default `Humanoid` locomotion.
- `src/client/ui/MovementDebugHud.luau` — Toggleable (`F3`) telemetry HUD for tuning feel.
- `src/client/ui/CustomLeaderboard.luau` — Custom `PLAYER` / `PLAYTIME` leaderboard replacing the Roblox player list.
- `src/client/ui/DoomAutomap.luau` — DOOM II-style vector automap on `Backquote`.
- `src/client/ClientBootstrap.client.luau` — Single client entrypoint managing every controller lifecycle.

### Data layer (single source of truth)

Every table below stores **original DOOM values** in DOOM units (map units, tics, damage rolls). Nothing is pre-converted, so each number stays verifiable against the source.

- `src/shared/config/ScaleConfig.luau` — Map units ↔ studs and tics ↔ seconds conversion (`MapUnitsPerStud = 12`), plus derived reference speeds.
- `src/shared/data/WeaponData.luau` — Weapon table: damage rolls, pellet counts, tic-accurate fire rates, ammo types and caps, pickup ammo, backpack caps, MVP scope flags.
- `src/shared/data/EnemyData.luau` — Monster table (zombieman, shotgun guy, imp, demon): hit points, per-frame speeds, pain chances, attacks, drops, plus imp fireball data.
- `src/shared/data/PickupData.luau` — Pickup table and the rule engine for grants/refusals (health caps, armor absorption, backpack doubling).
- `src/shared/data/DifficultyData.luau` — The five skills and their real effects (spawn sets, double ammo, half damage, fast/respawning monsters).
- `src/shared/data/PlayerData.luau` — Player constants: view height, collision box, movement inputs, view/weapon bob math, face thresholds, message timing.
- `src/shared/data/LevelData_MAP01.luau` / `LevelData_MAP02.luau` — Level metadata, par times, texture sets, secrets, routes (geometry arrives in steps 6–7).
- `src/shared/config/WeaponConfig.luau`, `EnemyConfig.luau`, `UiConfig.luau` — Presentation and AI tuning, plus every on-screen string in Russian with English originals recorded for verification.
- `src/shared/util/MathUtil.luau` — Clamp/lerp/angle helpers, DOOM blast damage (`128 − dist`), and a fixed-timestep accumulator.

### Server & tests

- `src/server/world/TestArenaBuilder.server.luau` — Procedural parkour arena (corridors, 90°/45° walls, strafe pillars, ledge/ramp, step stairs, gap jumps).
- `src/server/gameplay/PlaytimeTracker.server.luau` — Per-player session playtime replicated for the leaderboard.
- `tests/run_luau_tests.mjs` — Offline Luau compile check for all of `src/`, plus 10 unit-test suites covering movement, scale, math utilities, weapons, enemies, pickups, difficulties, player constants, level data, and UI strings.

## Verified vs. needs Studio

**Verified automatically** (`node tests/run_luau_tests.mjs`):

- All Luau files compile.
- Movement math is frame-rate independent and honours the air-speed cap.
- Weapon damage ranges, pellet counts, tic-derived fire rates (`150 / 56.8 / 36.8 / 525 / 700 / 105` rpm), ammo caps, and pickup ammo match the source.
- Enemy hit points, derived per-second speeds (`70 / 93.3 / 93.3 / 175` map units/s), pain chances, attack ranges, and drops match the source.
- Pickup rules (refusal at full health/armor/ammo, backpack doubling to `400/100/100/600`, armor absorption `1/3` and `1/2`).
- Difficulty effects (spawn bits `1/2/4`, double ammo on ITYTD + Nightmare, halved player damage on ITYTD, fast-monster tic halving).
- Blast damage equals `128 − max(|dx|, |dz|) + targetRadius`, clamped at zero.
- Level metadata: par times `30 s` / `90 s`, five MAP01 secrets including the rocket launcher, MAP02 red→blue key route.
- Every pickup has a UI message string.

**Needs manual testing in Roblox Studio** (not yet observable offline):

- Camera feel, mouse sensitivity, and FOV at various resolutions.
- Step-up behaviour on the arena stairs, wall sliding in corners, and bunny-hop feel.
- Automap rendering fidelity and leaderboard layout on different screen sizes.
- Everything that requires the not-yet-built combat, HUD, and level-geometry systems.

## Studio Mapping (Manual or Rojo)

- `src/shared` -> `ReplicatedStorage.DoomlikeShared`
- `src/server` -> `ServerScriptService.DoomlikeServer`
- `src/client` -> `StarterPlayer.StarterCharacterScripts.DoomlikeClient`

## Default Controls

- `W A S D` / Arrow keys — Move & strafe
- Mouse — Free look
- `Space` — Jump
- `Shift` — Walk (always-run enabled by default; configurable in `MovementConfig.AlwaysRunDefault`)
- `LeftAlt` (hold) — Temporarily unlock cursor
- `Tab` — Custom leaderboard
- `` ` `` / `~` — DOOM II-style automap (mouse wheel or `+` / `-` to zoom)
- `F3` — Toggle Debug HUD

## Conventions

- Luau with `--!strict`; code, comments, and documentation in English; player-facing strings in Russian.
- No original id Software assets — placeholders only.
- Original engine numbers live in `src/shared/data` in DOOM units; conversion happens once, in `ScaleConfig`.

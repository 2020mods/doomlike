# Parkour Test Place (`doomlike`)

Standalone Roblox R6 place combining DOOM-style ground movement with a nerfed Quake-style `AirAccelerate` and a direct first-person free-look camera. The project is being grown step by step into a DOOM II-style level set (MAP01 "Entryway", MAP02 "Underhalls").

## Current status

- **Step 1 — Movement & camera:** done. Ground speeds are *derived* from DOOM's own arithmetic (`forwardmove = 50`, `2048/65536`, friction `0.90625` → 583.33 mu/s = 48.61 studs/s), not hand-tuned. Air physics implement Quake's `PM_AirAccelerate` verbatim (30 u/s cap applied only to the addspeed test, uncapped wish speed inside the acceleration), evaluated at a fixed 120 Hz step with an accumulator. Auto-bhop, coyote time and a jump buffer are enabled.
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

- `src/server/world/TestArenaBuilder.server.luau` — Procedural parkour arena (corridors, 90°/45° walls, strafe pillars, ledge/ramp, a six-riser 1-stud staircase, 0.5/1.5/2.0-stud step tests, and a 6/10/14-stud gap series).
- `src/server/gameplay/PlaytimeTracker.server.luau` — Per-player session playtime replicated for the leaderboard.
- `tests/run_luau_tests.mjs` — Offline Luau compile check for all of `src/`, plus 11 unit-test suites covering movement, scale, math utilities, weapons, enemies, pickups, difficulties, player constants, level data, and UI strings.

## Movement model in one page

| Quantity | Derivation | Value |
|---|---|---|
| Run speed | `50 × 2048/65536 / (1 − 0.90625) = 16.6667 mu/tic` | 583.33 mu/s = **48.61 studs/s** |
| Walk speed | `forwardmove[0] = 25` (half thrust) | 291.67 mu/s = **24.31 studs/s** |
| Strafe (run) | `sidemove[1]/forwardmove[1] = 40/50` | **38.89 studs/s** |
| SR40 diagonal | `√(16.667² + 13.333²)` | **62.25 studs/s** (+28.1%) |
| Walk diagonal | `√(8.333² + 8.0²)` | +38.6% (24/25 is closer to 1 than 40/50) |
| Ground friction | `0xE800/0x10000` per tic | **0.90625** |
| STOPSPEED | `0x1000 = 1/16 mu/tic` | 0.1823 studs/s |
| Air addspeed cap | Quake `30 u/s`, with `320 u/s ≡ run speed` | **4.557 studs/s** |
| Air accelerate | Quake dimensionless `10` | 10 |
| Air friction | Quake has none while airborne | **1.0** (neutral) |
| Emergency air limit | `sv_maxvelocity 2000 u/s ≡ 6.25× run` | 303.8 studs/s |
| Jump | *custom adaptation*: `√(2·196.2·4.5)` for a 4.5-stud apex (0.9 character heights) | **42.02 studs/s**, 0.428 s air, ~20.8 stud reach |
| Auto step-up | spec override of DOOM's 24 MU traverse limit (`0.5–1.0` studs) | **1.0 stud** walked, `1.5`/`2.0` need a jump |
| Step-down snap | stairs descent, bounded by the same 1.0 stud | no airborne flicker per tread |

The jump is explicitly a parkour adaptation — classic DOOM has no jump. DOOM's own
vertical launch (8 map units/tic = 23.3 studs/s) clears only 1.4 studs and is unplayable
in Roblox.

## Verified vs. needs Studio

**Verified automatically** (`node tests/run_luau_tests.mjs`):

- All Luau files compile.
- Ground speeds match the DOOM source arithmetic to 1e-3 (48.611 studs/s), walking is exactly half, strafe ratios are 40/50 and 24/25, SR40 is +28.06%.
- Frame-rate independence: 120 Hz and 240 Hz runs agree to 1e-6 at equal total time; the fixed-step accumulator runs 2 steps per 60 FPS frame and loses no time at 240 FPS.
- `PM_AirAccelerate` is checked term by term: the 30 u/s cap applies only to `addSpeed`; `accelSpeed` uses the uncapped wish speed; the `accelSpeed > addSpeed` clamp works; holding W above the cap adds exactly nothing.
- Circle-jumping: 8 jumps grow speed monotonically (48.6 → 99.6 studs/s, **+105%**), matching the spirit of the Quake 250 → ~825 reference.
- Air speed is **not** capped during normal play — only the `sv_maxvelocity` emergency limit far above gameplay speeds.
- Wall slide at 45° keeps exactly `cos(45°)` of speed and never adds speed.
- Jump apex (4.5 studs), air time (0.428 s) and flat reach (~20.8 studs) match `√(2gh)`; all three arena gaps (6/10/14 studs) are clearable, and the hardest still keeps 33% of the reach in reserve.
- Step-up is checked as a height scan, not a sphere sweep: 0.5 and 1.0-stud risers are climbed, 1.5 and 2.0-stud steps and 12-stud walls are not, and flat ground never reports a micro-step. Scan resolution is finer than 0.15 studs.
- Weapon damage ranges, pellet counts, tic-derived fire rates (`150 / 56.8 / 36.8 / 525 / 700 / 105` rpm), ammo caps, and pickup ammo match the source.
- Enemy hit points, derived per-second speeds (`70 / 93.3 / 93.3 / 175` map units/s), pain chances, attack ranges, and drops match the source.
- Pickup rules (refusal at full health/armor/ammo, backpack doubling to `400/100/100/600`, armor absorption `1/3` and `1/2`).
- Difficulty effects (spawn bits `1/2/4`, double ammo on ITYTD + Nightmare, halved player damage on ITYTD, fast-monster tic halving).
- Blast damage equals `128 − max(|dx|, |dz|) + targetRadius`, clamped at zero.
- Level metadata: par times `30 s` / `90 s`, five MAP01 secrets including the rocket launcher, MAP02 red→blue key route.
- Every pickup has a UI message string.

**Needs manual testing in Roblox Studio** (not yet observable offline):

- Camera feel, mouse sensitivity, and FOV at various resolutions.
- Walking up **and down** the 1-stud staircase (six risers) — no stutter, no airborne flicker per tread, no camera pop.
- The 1.5 and 2.0-stud platforms must require a jump; the 0.5-stud lip and every 1-stud riser must be walked without one.
- Wall sliding in corners and bunny-hop feel.
- Whether the derived 48.61 studs/s reads as "DOOM speed" on screen (the number is correct; the *feel* needs a human).
- Auto-bhop timing on an actual landing frame, and whether the 4.5-stud jump clears the 14-stud gap comfortably in practice.
- `MovementDebugHud` readouts (Quake units/s, addspeed, accel, per-jump gain) against real gameplay.
- Automap rendering fidelity and leaderboard layout on different screen sizes.
- Everything that requires the not-yet-built combat, HUD, and level-geometry systems.

## Studio Mapping (Manual or Rojo)

- `src/shared` -> `ReplicatedStorage.DoomlikeShared`
- `src/server` -> `ServerScriptService.DoomlikeServer`
- `src/client` -> `StarterPlayer.StarterCharacterScripts.DoomlikeClient`

## Default Controls

- `W A S D` / Arrow keys — Move & strafe
- Mouse — Free look
- `Space` — Jump (hold for auto-bhop)
- `Shift` — Walk (always-run enabled by default; configurable in `MovementConfig.AlwaysRunDefault`)
- `LeftAlt` (hold) — Temporarily unlock cursor
- `Tab` — Custom leaderboard
- `` ` `` / `~` — DOOM II-style automap (mouse wheel or `+` / `-` to zoom)
- `F3` — Toggle Debug HUD (speed in studs/s and Quake units/s, air diagnostics, jump stats)

## Conventions

- Luau with `--!strict`; code, comments, and documentation in English; player-facing strings in Russian.
- No original id Software assets — placeholders only.
- Original engine numbers live in `src/shared/data` in DOOM units; conversion happens once, in `ScaleConfig`.

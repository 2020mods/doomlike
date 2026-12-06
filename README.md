# Two-mode Movement Place (`doomlike`)

A standalone Roblox **R6** place with **two playable modes** that share one math core, one fixed-step integrator, one camera and one collision layer:

| Mode | Feel | Family |
|---|---|---|
| **Campaign** | DOOM-style ground movement, original retro levels | `DoomLike` |
| **Parkour** | Counter-Strike / GoldSrc: 250 u/s run, 100 Hz model, timed bhop, crouch, edge friction | `GoldSrcLike` |

Everything that differs between the modes lives in a **profile table** (`MovementProfiles`), never in `if mode == ...` branches inside the controller.

### One body part, and a disabled Humanoid

Two engine-level facts explain every movement complaint this project received:

1. **`Humanoid.EvaluateStateMachine` must be `false`.** That single property turns off the Humanoid's own forces, its floor/ladder sensors, its automatic `CanCollide` edits and its state transitions, while keeping health, appearance, camera and input. Without it the Humanoid and the controller fight over the character every frame.
2. **The body must be one part.** Six welded convex parts each collide separately: legs catch on step edges and limbs wedge in corners. Quake and GoldSrc use **one AABB hull**, so this project now does too — `SinglePartBody` replaces the R6 rig at spawn with a single `2.42 × 5.45 × 2.42` stud box (GoldSrc 32×72×32 units), which becomes the `HumanoidRootPart`. The old parts stay as non-colliding decoration.

`R6BodyCollider` remains as the fallback path and is force-disabled whenever the one-part body is active (two colliders on one character fight).

**Start here:** **[docs/FIX_EXISTING_PLACE.md](docs/FIX_EXISTING_PLACE.md)** — the complete guide for fixing the place you already have, in Russian. It covers what to delete (and why Rojo will not delete it for you), the nine property values that matter with the panel to find each in, the self-check block to read in Output, the controls, and an ordered physics checklist. Nothing needs to be built by hand: the body, the arena and the controller all come from code.

The design rationale is in **[docs/PHYSICS_FIX_GUIDE.md](docs/PHYSICS_FIX_GUIDE.md)**.

**[docs/CS16_MOVEMENT.md](docs/CS16_MOVEMENT.md)** is the port: both modes now run `pm_shared.cpp` from Counter-Strike 1.6, function by function, with `sv_accelerate 5`, `sv_friction 4`, `sv_stopspeed 75`, `sv_airaccelerate 10`, a 250 u/s knife speed, the 0.4 s duck, the 1.2*maxspeed bunny cap and the 75% jump penalty. The campaign keeps DOOM's aggression by running the SAME code with `sv_accelerate 50` and no stop-speed floor.

**[docs/SPEC_AUDIT.md](docs/SPEC_AUDIT.md)** checks the specification itself against the Quake/GoldSrc/DOOM sources. Six statements in it were wrong (air-cap ratio, Quake unit scale, `sv_maxvelocity` applied to DOOM, one body size for both families, FOV, diagonal clamp) and each one produced a specific "the physics feels wrong" symptom even though the code was faithful to it.

### Gravity is owned by the project, and set on the client too

The jump impulse is derived from **our** gravity (800 units/s² = 60.6 studs/s²), not Roblox's 196.2. If only the server set `Workspace.Gravity`, a client still running at 196.2 would apply the same impulse against 3.2× the pull and get a **0.33-stud hop** instead of the designed apex — which is exactly the "the jump is tiny" report. The controller therefore sets gravity on attach and re-asserts it every frame.

### Scale: the midpoint of two specifications

The project was specified twice with different unit scales (12 and 14.4 map units per stud). Rather than pick one and distort a whole movement family, the scale is the midpoint:

```
UNITS_PER_STUD = 13.2
```

That is a deliberate, documented compromise: an R6 avatar (5 studs) is then **66 units** tall, sitting exactly between a DOOM marine (56) and a GoldSrc hull (72). Neither family is more than ~9% off its source.

Names for the retro campaign are the **project's own**; this place is not a port or a reconstruction of a commercial game, and no original assets are used.

## Current status

- **Step 0 — Scale, profiles and stability (rewritten):** done. `UNITS_PER_STUD = 13.2`, two movement families, three profiles with a validator, the project's own gravity (800 u/s²), and a Rojo structural check that catches the "module arrived empty in Studio" failure mode.
- **Step 1 — Movement & camera:** done, now profile-driven. The campaign keeps DOOM's derived ground arithmetic (`forwardmove = 50`, `2048/65536`, friction `0.90625` → 583.33 mu/s = **44.19 studs/s** at 13.2). The parkour profile implements GoldSrc `PM_Friction`/`PM_Accelerate` and `PM_AirAccelerate` exactly (250/320 u/s, accel 10, friction 4, stopspeed 100, jump 268.328 u/s). Both run on a fixed step with an accumulator (60 Hz campaign, 100 Hz parkour).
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

- `src/shared/config/ScaleConfig.luau` — Map units ↔ studs and tics ↔ seconds conversion (`MapUnitsPerStud = 13.2`), plus derived reference speeds for both families.
- `src/shared/config/MovementProfiles.luau` — The two modes as data: `RETRO_CAMPAIGN`, `CS_PARKOUR`, `CS_PARKOUR_SURF`, with a validator that rejects NaN, infinity, out-of-range values and illegal identity changes. Any custom override is demoted to unranked.
- `src/server/config/PhysicsRuntime.server.luau` — Sets `Workspace.Gravity` from the same derived constant, so the engine and the model cannot disagree.
- `src/client/movement/R6BodyCollider.luau` — Turns the six-part R6 rig (**7** instances including the invisible root) into **one** kinematic hull, GoldSrc style. The visual parts stop colliding and keep animating; a hidden hull does the physical work. This is what stops the legs catching on step edges and the character wedging in corners.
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

| Quantity | Campaign (`DoomLike`) | Parkour (`GoldSrcLike`) |
|---|---|---|
| Run speed | `50 × 2048/65536 / (1 − 0.90625)` = 583.33 mu/s = **44.19 studs/s** | 320 u/s = **24.24 studs/s** (walk 250 u/s × 0.52) |
| Ground model | DOOM closed form: `v = v·0.90625ⁿ + wish·(1 − 0.90625ⁿ)` | `PM_Friction` (`control = max(speed, stopspeed)`) + `PM_Accelerate` |
| Ground friction | 0.90625 per tic (a decay) | `sv_friction 4` (a rate) |
| Stop speed | 1/16 mu/tic = **0.166 studs/s** | `sv_stopspeed 100` = **7.58 studs/s** |
| Air model | Quake `PM_AirAccelerate`, 30/320 cap = 9.375% of run | GoldSrc air accelerate, wish capped at maxspeed |
| `sv_maxvelocity` equivalent | 6.25× run = **276 studs/s** | 2000 u/s = **151.5 studs/s** |
| Gravity | 800 u/s² = **60.61 studs/s²** | same |
| Jump | 17.41 studs/s → apex **2.5 studs**, 0.574 s air, 25.4-stud reach | 268.328 u/s → apex **3.41 studs**, 0.671 s air |
| Auto-bhop | on | **off** — a CS hop has to be timed |
| Crouch | off | on (duck hull 36 u = 2.73 studs) |
| Step height | 18 u = **1.364 studs** (shared) | 18 u = **1.364 studs** (shared) |
| Edge friction | — | 2, above 100 u/s, grounded only |

Both modes share the sim: the editor's `StepHeight` is GoldSrc's 18 units because it satisfies both specs (DOOM's raw 24 units = 1.82 studs is the value the first spec rejected as too high for Roblox).

The jump is explicitly a parkour adaptation — classic DOOM has no jump. DOOM's own
vertical launch (8 map units/tic = 23.3 studs/s) clears only 1.4 studs and is unplayable
in Roblox.

## Verified vs. needs Studio

**Verified automatically** (`node tests/run_luau_tests.mjs`):

- All Luau files compile.
- Ground speeds match the DOOM source arithmetic to 1e-3 (**44.192 studs/s** at 13.2), walking is exactly half, strafe ratios are 40/50 and 24/25, SR40 is +28.06%.
- The GoldSrc profile is checked against the real engine curve: 0→320 u/s in ~0.15 s, 100 u/s coasts to 60 u/s in 0.1 s, `sv_maxvelocity` clamps magnitude without changing direction, and holding W in the air cannot exceed maxspeed while a rotating strafe does.
- Profile validation rejects NaN, ±infinity, out-of-range values, unknown families and illegal identity changes; any override is demoted to unranked.
- `node tests/check_project_structure.mjs` verifies the Rojo mapping, script naming, absence of external asset IDs, and that the client tree is mapped to **StarterCharacterScripts**.
- The R6 geometry suite pins the body plan: soles 3 studs below the root, standing clearance 4 studs (soles → top of head, **not** to the root), total stature 5, probe reach past the 2-stud torso, and a multi-distance drop sampler that finds narrow treads (the single-ray version missed them).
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
- Whether 44.19 studs/s reads as "DOOM speed" on screen, and whether the CS profile reads as Counter-Strike (the numbers are right; the *feel* needs a human).
- The campaign jump is **2.5 studs** (raised from 1.075 after a play-test) and clears the shared 1.364-stud step. Confirm that is enough for the jump course and not too floaty.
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

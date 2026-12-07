# Parkour Test Place

A Roblox place with two modes on one shared **Counter-Strike 1.6** physics core: parkour (the main one) and a DOOM-style campaign.

The full technical specification is **[docs/TZ.md](docs/TZ.md)**. It is the only living document; the older ones in `docs/` are obsolete and removed.

---

## What is inside

| | **Parkour** | **Campaign** |
|---|---|---|
| Goal | finish the course against the clock | clear the arena |
| Physics | CS 1.6 | the same |
| Bhop | timed | automatic |
| Ranking | yes | no |

Both modes are **one** port of `pm_shared.cpp` from ReGameDLL_CS, line for line. The only difference in movement is the `AutoBhop` flag.

## Physics in numbers

```
scale        13.2 map units per stud
run          250 u/s   = 18.94 studs/s
jump         268.33 u/s, apex 45 u = 3.41 studs, 0.671 s airborne
acceleration 0.1 s -> 97.31 u/s, 0.6 s -> 250 u/s
stop         250 -> 0 in 0.55 s
gravity      800 u/s^2 = 60.61 studs/s^2
step         18 u = 1.364 studs
hull         32x32x72 u standing, 32x32x36 u ducked
```

cvars: `sv_accelerate 5`, `sv_airaccelerate 10`, `sv_friction 4`, `sv_stopspeed 75`, `sv_edgefriction 2`, `sv_maxspeed 320`, `sv_maxvelocity 2000`, `sv_stepsize 18`, `sv_bounce 1`, duck 0.4 s x 0.333.

## Three layers of physics

1. **`CollisionWorld.luau`** -- convex AABB sweep, `PM_ClipVelocity`, `PM_FlyMove` (4 bumps, 5 planes, flags 0/1/2/3/4).
2. **`GoldSrcMovement.luau`** -- the arithmetic in units: `PM_Accelerate`, `PM_AirAccelerate`, `PM_Friction` (+ edge probe), `PM_Jump`, `PM_PreventMegaBunnyJumping`, stamina, duck, view offset.
3. **`GoldSrcPlayerMove.luau`** -- the whole `PM_PlayerMove` order: timers -> categorize -> duck -> half gravity -> jump -> friction/acceleration -> `PM_WalkMove` (steps) / `PM_AirMove` -> landing -> clamp -> eye offset.

The modules are pure: no `Instance`, no `game`, no `require`. Dependencies arrive through `init`, which is why the eight end-to-end scenarios run offline in Node.

## Checking

```bash
node tests/run_luau_tests.mjs        # compile + every suite, including Parkour
node tests/check_project_structure.mjs
stylua src/
```

The eight end-to-end scenarios (`Parkour`) are the core of the physics: acceleration against checkpoints, stopping, jump apex, the `oldbuttons` gate, an 18 u step against a 24 u one, a 36 u tunnel, edge friction, and clearing every gap in the arena.

**Not yet checked in Studio.** The blocking items are section 2.4 of the spec.

## Structure

```
src/shared/
  config/     ScaleConfig, MovementProfiles (cvars), MovementConfig, Camera, Ui, Weapon, Enemy
  data/       weapons, enemies, difficulties, pickups, player, levels
  movement/   CollisionWorld, GoldSrcMovement, GoldSrcPlayerMove
  util/       MathUtil
src/server/
  config/     PhysicsRuntime (gravity, physics step)
  gameplay/   PlaytimeTracker
  world/      TestArenaBuilder (dimensions come from the active profile)
src/client/
  camera/     FirstPersonCameraController
  movement/   GoldSrcController, WorldCollisionAdapter, SinglePartBody, R6BodyCollider
  ui/         MovementDebugHud, Automap, CustomLeaderboard
```

Rojo: `src/shared` -> `ReplicatedStorage.GodlikeShared`, `src/server` -> `ServerScriptService.GodlikeServer`, `src/client` -> `StarterPlayer.StarterCharacterScripts.GodlikeClient`.

## Controls

- `W A S D` -- move
- Mouse -- look
- `Space` -- jump (release it in parkour to jump again)
- `Ctrl` -- duck
- `Tab` -- player list
- `` ` `` -- automap
- `F3` -- debug HUD

## Assets

Ours only. No models, textures, sounds or names from Valve or id. "DOOM-style" in the campaign means the pace and the arena structure, not anyone else's content.

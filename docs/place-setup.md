# Place setup

Everything in this file is done **by hand in Studio**, once, before the first play-test. Nothing here is created by a script: the rule for this project is that an instance exists because it was declared, so the Explorer shows the place before the game runs and a dump taken on frame one is the truth.

Two of these are already in `default.project.json` and appear in Studio when it syncs. The rest of the file is what Rojo cannot create for you: geometry, lighting, and a handful of service switches.

---

## 1. What Rojo creates for you (do not make these by hand)

Sync the project, and these appear. If you also create them, you end up with two copies.

```
ReplicatedStorage
├── Shared                 (ModuleScripts, from src/shared)
├── GodlikeRemotes         Folder   <- remotes
│   ├── GodlikeLoadMap     RemoteFunction
│   ├── GodlikeRestartMap  RemoteFunction
│   ├── GodlikeRestartAt   RemoteFunction
│   ├── GodlikeFinishRun   RemoteEvent
│   ├── GodlikeSaveSettings RemoteFunction
│   └── GodlikeRoster      RemoteFunction
└── GodlikeRuntime         Folder   <- two attributes are written here at boot
```

**Why a folder for the remotes.** A client does one `WaitForChild("GodlikeRemotes")` and then finds every remote inside it. Six lookups in the root of a shared service are six chances to read `nil` at a different moment.

**Why they are declared and not created in a script.** A remote created in code is invisible until after the server starts, and between `.Parent` and `OnServerInvoke` it exists and does not answer — a client that calls it gets an error, and a client that *fires an event* in that window has its call silently dropped. Declared, they exist before the first player, and the client's wait means "the server has not started yet" rather than a guess.

> If your place still has the old `GodlikeLoadMap`, `GodlikeFinishRun`, ... as direct children of `ReplicatedStorage` from an earlier version: **delete them**, once, by hand. The code no longer creates or cleans them up. Two instances with one name would both answer, and the old one holds the old handler.

---

## 2. Workspace — the maps

Maps are folders named `MAP01` … `MAP99`. Each becomes a row in the main menu. `MAP00` is reserved for the lobby and is the only folder allowed to have no `Endpoint`.

Every part below is a **normal anchored `Part`**. There are no triggers, no `ClickDetector`s, no `Touched` hooks: zones and checkpoints are read as *boxes* twenty times a second, which is why the dump shows `colliding parts: 0` and still works.

### Per map folder

| Object | Class | Required | Notes |
|---|---|---|---|
| `Spawnpoint` | `Part` | **yes** | The **top surface** of this part is where the player stands. It does not need to be visible; it is a marker. |
| `Endpoint` | `Part` | **yes** (not for `MAP00`) | The finish. The **foot level must be between the part's bottom and top** (`ZoneTest.onPlate`, +/-0.5 studs). A plate flush with the floor works; a plate *hanging above* the floor or *sunk below* it does not. |
| `Zone01`, `Zone02`, … | `Part` | no | Splits. Invisible, `CanCollide` off, `CanQuery` on. Numbered from `01`. |
| `Checkpoint01`, … | `Part` | no | Respawn points. Invisible or not — it is a box, so make it cover the floor you want to come back to. |
| `Title` | `StringValue` **or attribute** | no | Shown in the menu instead of the folder name. On the **map folder**, not on Workspace. |
| `Blurb` | `StringValue` **or attribute** | no | One line, drawn on the `MAP` tab of the game menu. On the **map folder**. |

### `Title` and `Blurb` are two spellings of the same thing

`MapDefs.textOf` reads a **String attribute first, then a `StringValue` child**,
and an empty string counts as absent:

```
MAP01
├── Title   StringValue   "entryway"      <- works
└── Blurb   StringValue   "the first jump" <- works

MAP01  (Attributes: Title = "entryway", Blurb = "the first jump")  <- also works
```

Both are read from the **map folder**. An attribute set on `Workspace` is a note
to yourself: nothing reads it, and the menu keeps printing `MAP01`.

Prefer the `StringValue` child: it is visible in the Explorer tree, so a map's
name is readable without selecting the folder and opening Properties.

Rules that the code enforces, and what happens when you get them wrong:

- **`Spawnpoint` and `Endpoint` must be `Part`.** A `Model` with that name is reported and the map is skipped, because a model cannot be stood on and the report says exactly that.
- **Zone and checkpoint names are `Zone%02d`, `Checkpoint%02d`.** `Zone1` is not a zone. `Zone10` sorts after `Zone09`; the code sorts by number, not by name.
- **Checkpoints may be lower than the spawn.** The kill plane is the lowest collidable part in the folder, minus one body height. A map that descends is legal.
- **A checkpoint's `FloorY`** comes from the top of the part. If the part is a thin plate *under* a platform, set a numeric attribute `FloorY` on it to the real surface height instead.
- **Zones must not overlap.** The box test returns the *highest-numbered* zone the point is inside, so an overlap makes one split unreachable.
- **The `Endpoint` must cross the foot level, not remember it.** The test is `bottom - 0.5 <= feet <= top + 0.5`. Flush with the floor: works. A 6-stud box standing on the floor: works. A plate 3 studs up in the air, or a plate 3 studs under the floor: the run never finishes.
- **The `Endpoint` should not overlap the `Spawnpoint`.** Standing on the finish at spawn would finish the run before it starts; the code requires leaving the plate first, so it will not misfire, but the map will be unplayable.

### Folder template

```
Workspace
├── MAP00            lobby: Spawnpoint only
│   └── Spawnpoint   Part
├── MAP01
│   ├── Spawnpoint   Part          top surface = feet position
│   ├── Endpoint     Part
│   ├── Zone01       Part          CanCollide = false
│   ├── Zone02       Part          CanCollide = false
│   ├── Checkpoint01 Part          CanCollide = false
│   └── Title        StringValue   ("entryway")
└── MAP02
    └── ...
```

Keep the maps far apart — the menu teleports between them, it does not hide the others, and two maps inside each other's bounding box make the server's bounds check on a checkpoint respawn reject a valid point.

---

## 3. Lighting

### First: empty it

A place made from Roblox's own templates starts with children under `Lighting`
that this project does not want, and two of them **hide properties**:

```
Lighting
├── Atmosphere      <- hides FogColor, FogStart, FogEnd
├── Sky             <- template skybox
├── Bloom           <- a colour grade, see below
├── DepthOfField    <- blur
└── SunRays         <- light shafts
```

**Delete all five.** Then the fog properties reappear; while an `Atmosphere`
exists, Studio removes them from the Properties panel entirely (the engine
still has them, it just stops offering the fog controls because the atmosphere
wins).

`Bloom`, `DepthOfField`, `SunRays` and any `ColorCorrectionEffect` are the one
thing that would make the monochrome interface and the world stop agreeing, so
they go regardless of taste.

### Technology is now LightingStyle

`Lighting.Technology` was deprecated in 2025 and replaced by two properties:
`LightingStyle` and `PrioritizeLightingQuality`. Neither is scriptable, and the
engine maps the old values:

| old `Technology` | new |
|---|---|
| `Voxel` (what this project wants) | `LightingStyle = Soft`, `PrioritizeLightingQuality = Disabled` |
| `ShadowMap` | `Soft` + `Enabled` |
| `Future` | `Realistic` + `Enabled` |

`Voxel` no longer exists in any Studio newer than 2025, which is why it is not
in the list. **The table below says `Voxel` because that is the intent; set the
pair in the right-hand column instead.**

### The values

The game is black screens and white text; the world is grey boxes. Settings that match that look:

| Property | Value | Why |
|---|---|---|
| `Ambient` | `35, 35, 38` | Low enough that unlit faces read as dark. |
| `OutdoorAmbient` | `35, 35, 38` | The same, so there is no bright rim on top faces. |
| `Brightness` | `1.4` | One light source, a sun, not a studio fill. |
| `ClockTime` | `14` | Long shadows read as height, which is what a parkour map is judged by. |
| `EnvironmentDiffuseScale` | `0.2` | |
| `EnvironmentSpecularScale` | `0.2` | |
| `GlobalShadows` | `true` | |
| `FogEnd` | `900` | Far enough to see the next gap, near enough to hide the map's edge. |
| `Technology` / `LightingStyle` | **`Soft` + `PrioritizeLightingQuality = Disabled`** | the old `Voxel`. `Realistic` costs more and buys nothing on untextured boxes. |

**Fog instead of Atmosphere.** The old note here suggested an `Atmosphere`
with `Density 0.25`. Do not: it hides the fog controls, it renders on every
device that can run this game, and `FogEnd` already does the one job that
matters — hiding the edge of the map at 900 studs. `FogStart` can stay at its
default; fog that begins at 0 is a grey wash over everything within reach.

`ColorCorrectionEffect`, `BloomEffect`, `BlurEffect`: **off.** The interface is already monochrome; a colour grade is the one thing that would make the menu and the world stop agreeing.

---

## 4. Services — the switches that are not code

### Workspace

| Property | Value | Why |
|---|---|---|
| `Gravity` | `60.6061` | Set by `PhysicsService` at boot too, but set it here so the place is correct in edit mode. 800 u/s² ÷ 13.2. |
| `StreamingEnabled` | **true** | The collision world rebuilds as geometry streams in; this is what makes a large multi-map place load. |
| `FallenPartsDestroyHeight` | `-500` | Below every map. Bodies are destroyed if they fall past the kill plane; this is the backstop. |
| `PhysicsSteppingMethod` | Fixed | The core steps at 100 Hz; fixed stepping makes the trace results repeatable. |

### StarterPlayer

| Property | Value | Why |
|---|---|---|
| `CharacterUseJumpPower` | `true` | `PhysicsService` sets `JumpPower = 0`; without this the humanoid still jumps. |
| `CharacterJumpPower` | `0` | The core owns the jump impulse. |
| `CharacterWalkSpeed` | `0` **or** `16` | `MapService` holds the body at `WalkSpeed 0` in the menu and restores `16` on teleport. Either value works; 16 is what it restores to. |
| `AutoJumpEnabled` | `false` | The humanoid's own jump would fight the movement core. |
| `EnableMouseLockOption` | `false` | The camera locks the mouse itself; the stock toggle is a second owner of it. |
| `CameraMaxZoomDistance` / `CameraMinZoomDistance` | `0.5` / `0.5` | `CameraController` sets `CameraType = Scriptable`; a zoom range of zero means the stock camera never has a reason to move it. |
| `LoadCharacterAppearance` | `false` | The body is one anchored part that the core draws. A hat welded to it is a second body. |
| `PlayerModule` | default | Keep it, but nothing depends on it: the movement reads `UserInputService` directly and the camera writes `CameraType = Scriptable` every frame. The stock camera yields to `Scriptable`, and the stock control yields to a `Humanoid` that does not simulate, so it is inert rather than disabled. Deleting it is optional and buys nothing. |

### Collision groups — do nothing

There is **no collision group** in this project, and none is needed. Earlier
versions of this file told you to create one called `Player` that collides
with nothing; that was wrong twice over: no code assigns any part to a group,
and the one part that *does* keep `CanCollide = true` is the `MovementHull`,
which is anchored and driven by the controller, so the solver can never move
it.

What actually keeps the engine out of the player is two lines in
`CharacterBody`/`CharacterCollider`: every visual part gets `CanCollide =
false`, and the body itself is anchored. Add a collision group on top of that
and you gain nothing you can measure.

If two players ever shove each other, the hulls are colliding — fix it in code
(`hull.CollisionGroup`), not by hand here, because a hand-made group is one
more thing that exists in the place and not in the project.

### Players

| Property | Value | Why |
|---|---|---|
| `CharacterAutoLoads` | **true** | The client waits for a character; the server teleports it. Turn this off and `CharacterAdded` never fires. |
| `RespawnTime` | `3` | Only matters if something kills the body, which nothing does. |

### SoundService

| Property | Value | Why |
|---|---|---|
| `RespectFilteringEnabled` | `true` | Already true (the dump confirms it). Leave it. |
| `AmbientReverb` | `NoReverb` | An arena is outdoors. |

### TextChatService

The chat was turned off by `CoreGui` along with the backpack, so the service may as well agree:

| Property | Value |
|---|---|
| `ChatVersion` | `TextChatService` (default) |
| `CreateDefaultTextChannels` | **false** |

If you want chat later, re-enable `Enum.CoreGuiType.Chat` in `services/CoreGui` and turn this back on; do not do one without the other, or the client hides a chat the server is still running.

---

## 5. What must NOT be created by hand

| Thing | Why not |
|---|---|
| Anything under `GodlikeRemotes` | Rojo creates it. A second copy with the same name is a coin flip over which one the client finds. |
| `GodlikeRuntime` | Rojo creates it. `PhysicsService` writes two attributes into it. |
| `ScreenGui`s in `StarterGui` | Every screen claims its name through `UiRegistry`, which destroys and rebuilds. One declared in `StarterGui` would be replaced on the first frame — or draw twice. |
| A `SpawnLocation` | The map's `Spawnpoint` part is the spawn. A `SpawnLocation` is the stock one and would fight `MapService`. |
| A weapon `Tool` in `StarterPack` | The weapon is a viewmodel drawn by `WeaponPanel`; a `Tool` would be a second one with its own hotbar. |
| `Humanoid` configuration on the character | The core owns the body. |

---

## 6. Order to do this in

1. Sync `default.project.json`. Confirm `ReplicatedStorage.GodlikeRemotes` and `ReplicatedStorage.GodlikeRuntime` exist.
2. Delete any old remotes directly under `ReplicatedStorage` (from a version before this one).
3. Set the `Workspace`, `StarterPlayer` and `PhysicsService` properties above.
4. Build `MAP00` (a floor and a `Spawnpoint`) and `MAP01` (`Spawnpoint`, `Endpoint`, one `Part` floor, two zones).
5. Play. Output should show `[godlike map] MapService ready; 2 map(s)` with **no** `was skipped` line.
6. Press the tilde: the `MAP` tab must show `MAP01`, its zone count and its kill plane. If it shows `NO MAP LOADED`, the deploy did not reach the server — check for the `GodlikeLoadMap` remote.

The dump, once per session, is the second opinion: `REPLICATEDSTORAGE` must list `GodlikeRemotes` with six children, and `RUN` must show the map you think you are on.

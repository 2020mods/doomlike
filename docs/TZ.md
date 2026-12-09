### 4.6 The main menu

The menu is a **VGUI window**, not a page. It is 328 px wide, its height is computed from
the number of maps (`Vgui.windowHeight`), and it has a 16 px title bar with the place's name
at the left and a small square `x` at the right. Under the bar there is one header line
(`Server:   PARKOUR TEST PLACE`), a hairline, the map rows, and a footer that carries the
status and the key hint. The window body is the scheme's `WindowBG` (`62,70,55`), its title
bar is `TitleBG` (`76,88,68`), and the borders are one pixel of light on the top and left
and one of dark on the bottom and right.

Two earlier designs were thrown out and both are worth naming, because they are the two
easy ways to get this wrong. The first was a website: modes on the left, a scrolling list on
the right, a card of actions below. The second was a "grey VGUI sheet" that filled 86% of the
screen at 88% of its height with a 64 px white title and 24 px rows. CS 1.6 is neither. Its
menus are small, dark, olive, and set in 12 to 13 px type, and its items are **bare text**
that goes white under the cursor -- there is no plaque behind a menu item anywhere in the
reference. Only a *list selection* has a fill, and that fill is the scheme's gold
`SelectionBG (149,136,49)` with near-black type on it.

**One theme, and it is the game's own.** Colours, faces and measurements live in
`src/shared/config/UiTheme.luau`; the arithmetic of a window -- the four bevel edges, the
title bar and its close button, the row grid, the height from a row count -- lives in
`src/shared/config/Vgui.luau` and is asserted without an engine. The colours are taken from
the scheme files the game ships (`ClientScheme.res`), not from memory: the window body, the
title bar, `BaseText (216,222,211)`, `DimBaseText (160,170,149)`, `SelectionBG`, the two
bevel tones, the HUD ochre `RGB_YELLOWISH (255,160,0)`, `RGB_REDISH (255,16,16)` and the
console's `con_color (255,180,30)`.

**Two ways to paint a row, because there are two kinds of row.** `UiTheme.paintRow` fills a
list row with gold and darkens its type -- the map list, the settings list and the held
weapon all use it. `UiTheme.paintItem` leaves a menu item bare and only swaps its colour --
the game menu's tab column uses it.

Keyboard control remains (up/down, `Enter`), but it is a convenience rather than the only
path: the mouse in the menu is free.

# Parkour Test Place -- technical specification

**Version:** 2.1 (rewritten in English)
**Date:** 2026-12-05
**Project:** `Parkour Test Place`, repository `2020mods/doomlike`
**Document status:** the only living one. It replaces and cancels `docs/SPEC_AUDIT.md`, `docs/PHYSICS_FIX_GUIDE.md`, `docs/FIX_EXISTING_PLACE.md` and every earlier revision of the spec.

---

## 0. What this document is and what to do with it

This is the spec for **one** Roblox place with two modes, both running on Counter-Strike 1.6 physics.

The document is written as a contract. Every section answers "what has to be true for this to count as done" and names the file responsible for it. If the text and the code disagree, the code wins and the document is out of date and must be fixed in the same commit.

Section 1 -- what we are building. Section 2 -- how it is checked. Section 3 -- physics (the main thing). Section 4 -- architecture. Section 5 -- modes. Section 6 -- limits and prohibitions. Section 7 -- what the project does **not** have and why.

---

## 1. The product

### 1.1 One sentence

A parkour place in Roblox with **real** Counter-Strike 1.6 physics -- the kind where a KZ player recognises the acceleration, the edge friction, the timed bhop and the duck-jump by feel -- plus a second DOOM-style campaign where the shooting is ours and the movement is the same.

### 1.2 Two modes

| | **Parkour** (main) | **Campaign** (second) |
|---|---|---|
| What you do | run courses against the clock | clear arenas of enemies |
| Physics | CS 1.6 | **the same** CS 1.6 |
| Movement difference | bhop only on timing (release space, then jump) | auto-bhop (hold space, it jumps itself) |
| Competitive | ranked, leaderboards | unranked |
| Assets | ours | ours |

The only deliberate difference in **movement** between the two modes is the `AutoBhop` flag. Everything else (speeds, acceleration, friction, gravity, ducking, steps, the jump) comes from one set of cvars. This is checked by a test: `CSMovement` in `tests/run_luau_tests.mjs`.

### 1.3 Why parkour is the main mode

CS 1.6 physics is not a "setting", it is the product. If acceleration is not 5, if `sv_stopspeed` is not 75, if the jump is not 268.3 u/s, if edge friction does not cut speed at the edge -- a parkour player feels it within two seconds and leaves. That is why the physics is ported from the source line by line instead of "tuned by eye", and why it has offline tests that compute its numbers to the third decimal.

---

## 2. How it is checked

### 2.1 Levels of checking

| Level | With what | What it proves |
|---|---|---|
| Compilation | `tests/run_luau_tests.mjs`, step 1 | every `.luau` under `src/` parses as Luau |
| Unit tests | `tests/run_luau_tests.mjs` | core maths, profile parameters, data |
| End-to-end scenarios | `Parkour` in the same file | all of `PM_PlayerMove` against a synthetic world |
| Structure | `tests/check_project_structure.mjs` | the Rojo tree, absence of forbidden dependencies |
| Names | `tests/luau_scope.mjs`, called by both gates | every name a file reads is a local in scope or a known global; every `Module.member` the source names exists in that module |
| Engine names | `tests/roblox_api.json`, read by both gates | every `Enum` item, every class given to `Instance.new` / `IsA`, every `GetService` name the source spells out exists in Roblox. The list is cut from the API dump Roblox publishes (`node tests/tools/snapshot_roblox_api.mjs`), not typed by hand |
| Client boot | `ClientBoot` in `tests/run_luau_tests.mjs` | `src/client/init.client.luau` runs unmodified against instances that know their Roblox class: every `require`, every `Init` and `Start`, with no module failure; then every widget is built and takes its first calls. A property write reaches the listeners of that property and `Destroy` reaches `Destroying`; no other event fires by itself (no key, no frame, no character, no remote answer) |
| Screen layout | step 4 of `ClientBoot`; suites `HudLayout`, `Vgui` | the built GUIs are laid out by a **model** of Roblox's layout rules (`UDim2`, `AnchorPoint`, `UIScale`, `UIPadding`, the top-bar inset) at eight window sizes from 640x480 to 3440x1440 and 720x1280: every object is inside the window and inside its HUD box, no two boxes of the game screen share a pixel, none is under the top-bar buttons, HUD-face text fits its box, a bevel edge is one bevel thick, every canvas carries the factor the window needs. It is arithmetic, not a renderer: lists (`UIListLayout`), automatic sizes and proportional type are skipped, and nothing is drawn |
| Studio | by hand | what cannot be checked offline (see 2.4) |

**Rule:** every step of work ends with green `node tests/run_luau_tests.mjs` and `node tests/check_project_structure.mjs`, a formatted `stylua src/` and a commit. The report on the step says separately what is **checked offline** and what **requires Studio**.

### 2.2 The eight end-to-end scenarios (`Parkour`)

These are the main tests of the project. They run the real `GoldSrcPlayerMove.step` against a world of boxes, without Roblox.

| # | Scenario | Assertion |
|---|---|---|
| 1 | Acceleration from zero, 100 Hz | 97.31 / 169.4 / 249.3 / 250.0 u/s at 0.1 / 0.2 / 0.4 / 0.6 s |
| 2 | Release the key at 250 | full stop in 0.55 s (not instantly) |
| 3 | Jump in place | apex 45 u (~46 because of the 10 ms step), 0.67 s airborne |
| 4 | Hold jump | exactly **one** jump in 200 steps -- the `oldbuttons` gate |
| 5 | An 18 u step | climbs it while running; 24 u is a wall |
| 6 | Duck inside a 36 u tunnel | passes; standing up inside is refused |
| 7 | Edge friction | at the edge speed drops before the player leaves the platform |
| 8 | Every gap in the arena | each one is cleared from its own profile distance |

### 2.3 What is checked offline (state as of 2026-12-05)

- acceleration to 250 u/s within 1 u/s at every checkpoint;
- a stop in 0.55 s;
- jump apex 46.35 u against a theoretical 45;
- ducking: 64.4 u of available height (enough for a 64 u crate);
- an 18 u step: climbs on step 28, z=54;
- a 24 u step: blocked at x=34;
- a 36 u tunnel: passes to x=276, cannot stand;
- an 80 u gap at 250 u/s is cleared;
- all three arena gaps (45% / 68% / 87% of range) are cleared.

### 2.4 What requires Studio

The first play test happened on 2026-12-05 and found four failures (see 2.5). After fixing them the items below are **not yet re-checked** -- the run was interrupted on the very first frame, so none of them can be counted as done:

1. `GoldSrcController` starts and does not crash; the body becomes one part, `Humanoid.EvaluateStateMachine = false`.
2. `WorldCollisionAdapter` builds the world from the arena and the box count matches the part count.
3. The player stands on the arena floor instead of falling through (the "origin = centre of the hull" convention).
4. Ducking visibly changes body height and the camera (28 -> 12).
5. The arena steps are climbed without jumping.
6. The jump looks like ~3.4 studs.
7. Tilted or rotated decoration is correctly **skipped** by the adapter (no "falling through" spots in the console).
8. **Axis mapping:** W goes where the camera looks. If not, the culprit is the line `gsYaw = yaw + pi/2` in `GoldSrcController`.

Items 1--2 are blocking. Until they are done, the physics is only checked mathematically.

### 2.5 What the first play test found (and what was fixed)

Run on 2026-12-05, four independent failures. All of them in Roblox code that the offline suite never executes, which is why green tests said nothing about them.

| # | Symptom in the console | Cause | Fix |
|---|---|---|---|
| 1 | `attempt to call missing method '_readInputs'` every frame | the implementation was deleted in `96543c8` with the DOOM rewrite; the call and the type declaration stayed; Luau only warns about this | `_readInputs` restored from `ec35fcb` without the `AlwaysRunDefault`/`WalkToggleEnabled` fields, which no longer exist |
| 2 | `PhysicsRuntime:88: attempt to call a nil value` | the chain `(folder):SetAttribute(a, b)(folder):SetAttribute(c, d)` calls the `nil` returned by the first call | two separate statements |
| 3 | `self-check crashed: PhysicsSteppingMethod is not a valid member of Workspace` | the property does not exist in that Studio version and it was read without `pcall`; the exception took checks 3--11 with it | read under `pcall`; the report no longer disappears entirely when one check errors |
| 4 | `MovementDebugHud:122: invalid argument #13 to 'format'` (nil) | the HUD read `telemetry.AirCurrentSpeed`, a field deleted as dead | derived from `HorizontalSpeed` and the result of air acceleration |

Two new structural checks (13 and 14 of 113) catch the classes of 1 and 4; each was proved by reintroducing the defect.

### 2.6 What the second play test found (and what was fixed)

Run on 2026-12-05. Symptoms: **cannot move**, **duck is not cancelled after releasing Ctrl**. The self-check meanwhile reported `model = GoldSrcAir` -- that is, the player was never on the ground for the whole session.

One cause for both: Roblox always leaves a body resting on another a fraction of a unit **inside** it. The engine does not know that state -- its traces always step back by `DIST_EPSILON`, so a resting player hangs slightly **above** the floor and every ray starts free. Ours started inside a solid.

| # | What was wrong | Fix |
|---|---|---|
| 1 | `sweepBox` returned `normal = nil` when starting inside a solid, so `normal[2] < 0.7` in `PM_CategorizePosition` declared the floor "too steep" and `onGround` was always false. Only `PM_AirMove` worked: `accelerate 10` without friction instead of `accelerate 5` with it | the normal is derived from the shallowest axis of penetration -- which is how the engine gets it from the node plane |
| 2 | `flyMove` zeroed velocity on the very first start-solid trace, so a resting body could not start moving at all | push out along the normal by the depth of overlap until sliding -- restores the engine invariant "every trace starts free" |
| 3 | `PM_UnDuck` always refused to stand up, because the raised hull was also inside the floor | walk upwards looking for free space, as in ReGameDLL; still refused under a real ceiling |
| 4 | `categorize` copied `endpos` even on start-solid | as in `PM_CatagorizePosition`: copy only on a clean trace. Otherwise a resting body rose every frame -- that was the "eye 8.12 with a body of 6.40" |
| 5 | the character spawns several studs above the arena and the core did not drop it: standing with no input there is neither gravity nor a step | `settleToGround` on attach |

The camera check in the self-check now reports the body's position relative to the arena floor instead of blaming `CameraConfig`.

### 2.7 What the third play test found

Run on 2026-12-05. The main thing: `model = GoldSrcGround` -- the player is finally **on the ground**, and both symptoms of the previous run are gone. Movement and duck cancellation work.

Two items remained.

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | the camera looks at the floor (`Pitch -80.8 deg`), the screen shows a top-down view | `GoldSrcController` accumulated `GetMouseDelta()` **every** frame while the camera discarded its own `StepLook` in the same frames. While the cursor is not captured, the delta is pointer movement across the window, not aiming; it piled up and came out in one jerk | the accumulator asks the look sink `IsLookActive()` and resets when the look is inactive |
| 2 | `[FAIL] camera is ABOVE the body ... hovering 0.95 above the floor` | the check compared the soles against the **arena floor**, while the player stands on `ArenaSpawn` -- a plate 1 stud high. 0.95 is exactly that plate, so the body is standing correctly | the check traces down and takes the surface **under the feet**, not the floor |

`[FAIL] StarterPlayer contains a StarterCharacter model` is **not a code defect**: there is no `StarterCharacter` in `default.project.json`. It survived in one particular place from older versions of the project and is removed by hand once. It does not affect physics, but the self-check is right that the model should go: it replaces the rig the code builds.

**Sources cross-checked:** `ValveSoftware/halflife` (`pm_shared/pm_shared.c`, the original HLSDK) and `rehlds/ReGameDLL_CS`. The original `PM_UnDuck` does not look upwards for space -- that loop was added in ReGameDLL; the project takes the ReGameDLL variant, because it is the CS 1.6 behaviour.

---

### 2.8 Dumping the whole place (a permanent tool)

Every investigation so far rested on a few lines that **happened** to reach Output. The answers were in them -- `model = GoldSrcAir`, `canStand = false`, `eye 8.12` -- but only because some particular check printed some particular line. A report of "feels wrong" against a clean Output says nothing.

So `src/shared/diagnostics/PlaceDump.luau` was added: it captures **all state of the place** and prints it to Output, including when there are no errors. The point is not finding breakage but comparing two reports: between "worked" and "did not work" there is usually one number in one section.

**When it fires**

| How | When |
|---|---|
| automatically | 1.5 s after the self-check ends (that is ~2 s after spawn), before the player has moved |
| manually | the **F4** key at any moment |

The automatic snapshot matters because it fixes the initial state; the manual one because it can be taken the moment something goes wrong, without moving the body.

**What is inside** -- thirteen sections:

| Section | Contents |
|---|---|
| `HEADER` | date, time since load, context (client/server), Studio, player, place, jobId, creator |
| `ENVIRONMENT` | gravity in studs and in engine units, the physics stepping method, StreamingEnabled, `FallenPartsDestroyHeight`, descendant count, `Lighting.Technology` |
| `WORKSPACE` | the tree up to 500 nodes: class, name, size/position/anchor/collisions/transparency/rotation of every part, node attributes, class histogram |
| `REPLICATEDSTORAGE` | the same tree for the shared container |
| `STARTERPLAYER` | the same for `StarterPlayer` -- that is where a forgotten `StarterCharacter` is caught |
| `PLAYERS` | players, character, parent, part count, `HumanoidRootPart`, centre/soles/top of the body, rig attributes, `Humanoid` (state, walkSpeed, jumpPower, jumpHeight, health), the set and count of colliding parts |
| `CAMERA` | type, FOV, position, lookVector, the pitch derived from it, subject, viewport, ScreenGui count, `MouseBehavior`, `MouseIconEnabled` |
| `SCREEN` | all of `PlayerGui`: every ScreenGui with `Enabled` and its child count -- "what is on screen" |
| `MOVEMENT` | the wiring (`playerMoveInjected`, world adapter, singlePartBody, collider, profile, family, step Hz, step limit), **all movevars**, engine state in units and studs, hull height, sole and eye offsets, the collision world (boxes, converted, skipped, traces per step, step time), HUD telemetry |
| `INPUT` | held keys, `MouseBehavior`, Alt-release hold, forward/strafe/walk/jump/duck, and the accumulated mouse from the controller |
| `SCRIPTS` | **every** `Script`/`LocalScript`/`ModuleScript` in the DataModel by full name, with `Disabled` and `RunContext` |
| `ATTRIBUTES` | a global index: which node has which attribute |
| `LOG` | `LogService:GetLogHistory()` -- the last 120 lines, so the dump is self-sufficient |

**Why it does not crash**

This is the main property, not decoration: the dump is read exactly when the engine is in a state nobody planned, and in such a state half the fields are `nil`. Therefore:

* every section is built inside `pcall`; a failed section prints its error and the next one still comes out;
* `run()` additionally protects the **printing**, not just the collection: it is called from a key handler and from bootstrap, where an exception is a broken frame or a dead script;
* `round(nil)` returns `"nil"` instead of throwing: `JumpPower` is `nil` in any place with `JumpHeight` enabled, and `GetState` is missing on a rig the state machine has not touched yet;
* every part property is read through `tonumber`/`pcall`, because an unfinished part may have no `Transparency`;
* printing goes in chunks of 130 lines: Roblox truncates an over-long message, and a truncated dump is worse than a missing one -- it looks complete.

Checked against three environments: a full fake tree (all thirteen sections, zero errors), an empty tree (all headings present, `run` returns without an exception) and a dead tree where **every** property read throws (all thirteen headings printed, `run` returns without an exception).

---

### 2.9 What the fourth play test found

Run on 2026-12-05. The dump (see 2.8) printed its very first snapshot and gave every answer at once: `Yaw 0` visible, `PlayerScripts.PlayerModule` in full, a camera at 5.80 with a body at 3.68, and an `[FAIL] eye 8.12` that was not on screen. Three numbers that cannot all be true -- that is how to read a dump.

| # | Symptom | Cause | Fix |
|---|---|---|---|
| 1 | W pulls backwards, S forwards | `gsYaw = yaw + pi/2` instead of `-(yaw + pi/2)`. Roblox measures yaw clockwise from -Z, GoldSrc anticlockwise from +X. The two formulas agree at +/-90 deg and differ in sign at 0 and 180, so a player looking along X sees nothing wrong while one looking along Z gets a clean reversal | one function, `GoldSrcController.goldSrcYaw`, used by both the step and the telemetry |
| 2 | on movement the camera is yanked upwards | the stock `PlayerModule` (CameraModule + ControlModule) ran at the same time as our controller and wrote `Camera.CFrame` from the same mouse delta. While the cursor was free the cameras "agreed"; the moment it was captured both integrated the same motion and the view tore | `PlayerScriptsLoader` and `PlayerModule` are deleted at start, with a re-check; a new self-check item |
| 3 | `[FAIL] camera is ABOVE the body (eye 8.12 ...)` | the check read `camera.CFrame` **before** the first render frame, i.e. the position left by the stock camera. The camera was in the right place -- at 5.80 = 3.68 + 2.1212 | the check computes the eye from the same attribute the camera uses to place it |

**About the sign of strafe.** The axis mapping "engine +X -> world +X, engine +Y -> world +Z" is a **reflection** (determinant -1), not a rotation. A reflection keeps "forward" and mirrors "right", so `side` had to be negated as well: otherwise D goes left at every angle. Both signs were checked against the real core: with the fixed pair, the projections of the step onto the camera look vector and its right vector are positive at 0/45/90/135/180/-45/-90/-135 deg; with the old one they are negative at 0/45/135/180.

**How it is pinned.** Test `6e` in `tests/run_luau_tests.mjs` reproduces the controller's conversion and requires W to go along the look vector and D along "right", at eight angles, plus the W+D diagonal. The test was checked against the old code: it fails with `W must walk forward at yaw 0 deg (got -62.80 units along the look vector)`. A HUD line `Dir : W->..., D->..., cam->...` was added -- in words, not numbers, because `Yaw 0` looks identical with a correct and an inverted direction, and that is why the bug survived three runs.

---

### 2.10 Kreedz physics from the primary sources: what exactly we reproduce

This section is written from the KZ-Rush article cycle (Kpoluk, 2023--2024): "Kreedz Physics. Introduction", "Strafe Physics", "LongJump Physics", "Bhop Physics", "Kreedz Basics. Part 1". This is not a retelling -- it is a contract: the numbers from those articles are checked against our core, and wherever they disagree either the code is fixed or the difference is recorded as deliberate.

#### 2.10.1 The main thesis of the articles

The articles open with the fact that the earlier Kreedz tutorial (Xtreme-Jumps) contained errors, and that the right way is to **read the code**: HLSDK, then ReGameDLL and ReHLDS. Which means the project's methodology (section 3.1) matches the source's: not "how it is usually explained" but "what `pm_shared.c` does". It also explains why every function in our core is named as in C.

#### 2.10.2 FPS = the engine tick, and everything depends on it

In CS 1.6 "FPS" is not the frame rate but the **engine tick rate**. The normal value is 100, i.e. `pmove->frametime = 0.01` s. Every tick: buttons are read, `wishdir` is computed, friction is applied, `PM_Accelerate`/`PM_AirAccelerate` is called, gravity is integrated. On a 60 Hz monitor some frames are simply lost, so 100 FPS does not buy "smoothness" but **responsiveness**: the engine accepts input more often.

The consequence for us: the fixed 100 Hz step in `GoldSrcController` is not a convenience but a condition for matching the original. At 60 Hz every number (gain per frame, friction loss, FOG) drifts.

A detail worth remembering: `pmove->frametime` enters as a **multiplier** into all three functions (`PM_Accelerate`, `PM_AirAccelerate`, `PM_Friction`), so jump height barely depends on FPS, but the speed gained per frame does, and at 100 Hz it is a specific number.

#### 2.10.3 PM_Accelerate: why the gain per frame is fixed

The core computes this (section 3.5), but it helps to hold the numbers in mind:

```
currentspeed = velocity . wishdir                 (speed projected on the desired direction)
addspeed     = wishspeed - currentspeed
accelspeed   = accel * wishspeed * dt * friction   (5 * 250 * 0.01 = 12.5)
gain         = min(addspeed, accelspeed)
```

The key is the **second multiplier**: `accelspeed` is proportional to `wishspeed`, not to the remaining headroom. So on the ground the gain is 5% of the desired speed per tick, and that number does not depend on how fast you already are.

#### 2.10.4 PM_AirAccelerate: the 30 u/s cap and why strafe is one key

Air differs in two ways:

* **no friction**;
* `wishspeed` is **clipped to 30 u/s** (`wishspd`), but `accelspeed` is computed from the **full** `wishspeed`: `10 * 250 * 0.01 = 25`.

That is where the whole mechanic comes from. The projection `currentspeed` cannot exceed 30, otherwise `addspeed <= 0` and there is no gain. So to gain speed, the angle `u` between velocity and `wishdir` must satisfy

```
V * cos(u) < 30        =>        u > arccos(30 / V)
```

and the gain is maximal at `u = arccos(5 / V)`, because beyond that `addspeed` exceeds `accelspeed` and hits the cap:

| V, u/s | gain starts, `arccos(30/V)` | optimum, `arccos(5/V)` | speed is lost at |
|---|---|---|---|
| 250 | 83.11 deg | 88.85 deg | 92.87 deg |
| 275 | 83.74 deg | 88.96 deg | 92.61 deg |
| 340 | 84.94 deg | 89.16 deg | 92.11 deg |

The maximum gain per tick at the optimal `u` is `accelspeed = 25`, hence

```
Vnew = sqrt(V^2 * sin^2(u) + 900)  ->  sqrt(V^2 + 875) at the optimum
```

This is why the strafe is **one button only** (A or D) and **no W**: with W, `wishdir` almost coincides with the view, `currentspeed` is immediately above 30, and there is no acceleration at all. Our controller reads W and strafe independently, but the physics is limited by the cap, not by the buttons -- so the "correct" play comes out by itself once the player lets go of W.

**Checked against our core** with a direct call to `GoldSrcPlayerMove.step`: speed 250 along +X, `side = 400`, `yaw = 0` gives `addspeed = 30`, `accelspeed = 25`, result **251.2469 u/s** -- matching the article (251.25) to the fourth digit.

#### 2.10.5 Friction: 4% per tick and the crisp stop

`PM_Friction` removes

```
drop      = friction * max(speed, stopspeed) * dt
newspeed  = max(0, speed - drop)
```

with `sv_friction 4`, 100 Hz and `speed > 75` that is exactly **4% per tick**. Below `sv_stopspeed 75` a constant is subtracted, so the stop is abrupt rather than exponential -- the "crisp" CS stop, not molasses.

Details that are easy to lose:

* friction uses the **full 3D speed**, including vertical, and scales **all three components** -- so landing on a plane eats a little horizontal speed in one tick;
* `edgefriction` multiplies friction when there is no ground ahead (`groundAhead`) -- that is the probe 16 units forward and 34 down. It is why speed drops at the edge of a platform before the player steps off it.

**Checked:** 250 u/s -> **240.0000** per tick.

#### 2.10.6 LongJump: a 3-degree window, and why the "optimal angle" is not about distance

The window where a strafe gains speed is razor thin:

| u (275 u/s) | what happens |
|---|---|
| `u <= 83.74 deg` | speed does not change at all -- neither magnitude nor direction |
| `83.74 < u < 92.61 deg` | speed grows and turns towards `wishdir` |
| `u = 88.96 deg` | maximum gain |
| `u >= 92.61 deg` | speed is **lost**; above 92.61 the more the larger the angle |

The window narrows as speed grows: at 340 u/s it is 84.94...92.11 deg.

The mouse turn rate needed to hold the optimum:

```
tg(x) = sin(u) / (V/25 + cos(u))
```

at `V = 275`, `u = 88.96 deg` -> `x = 5.1851 deg` per tick. That is, **the faster you fly the more smoothly you must move the mouse**.

**A typo in the source.** The article gives `x = 5.035 deg` for `V = 340`, `u = 89.16 deg`. Its own formula does not produce that: substitution gives **4.2004 deg**, and an independent check by direct vector addition gives the same. The value 5.035 deg corresponds to `V ~ 283.4 u/s`, not 340. The error is harmless (the derivation and everything that follows from it does not depend on it), but it is recorded so nobody later "fixes" the code to match a wrong number.

And the main point the articles stress: **the optimal `u` maximises speed, not distance**. Distance is the integral of the velocity projected onto the jump direction, and the maximum of the integral is not where the magnitude's maximum is. In the analysis, 4 strafes at the optimal `u` give 240.88 u, while the real WR on the 257 block is 257.2 u.

Three more practical facts that follow from the maths and that our port must preserve:

1. **The key switch and the mouse turn are not synchronous.** After switching strafe, `wishdir` jumps to the other side of the view, and if `u` was 88.96 before the switch it is `90 + (90 - 88.96) = 91.04` after -- already in the loss zone. The mouse must cross to the other side of the velocity vector within 1--2 ticks.
2. **You cannot hold both keys.** If the old key is not released, `wishdir` is their sum, `currentspeed` is above 30, and there is no gain at all while both are held.
3. **A prestrafe above 275 u/s is not necessarily good:** with too large a `u` before the jump the first ticks in the air pass with no gain ("grey" frames in the analysis).

#### 2.10.7 Bhop: FOG, fuser2, and choosing how many frames to tolerate

**FOG (frames on the ground)** -- how many ticks the player spent on the ground during one bhop.

`PM_Jump` does not fire if `IN_JUMP` was set on the **previous** tick. That is the protection against "just hold space": without it bhop would be free. And it is the point of the scroll -- it sends `+jump` and `-jump` in the same tick, giving 1 FOG.

Then `PM_PreventMegaBunnyJumping` (`factor = 1.2`, `slowdown = 0.8`):

```
maxscaledspeed = 1.2 * maxspeed = 300
if |v| > 300:   v *= (300 / |v|) * 0.8
```

Checked: **310 -> 240**, **297.6 -> 297.6** (unchanged).

A subtlety: `PM_AddCorrectGravity` is called **before** `PM_PreventMegaBunnyJumping`, so vertical speed at that moment is -4, not 0, and the horizontal threshold is `sqrt(300^2 - 4^2) = 299.973`, not exactly 300. The claim "prestrafe must be below 300" is therefore slightly off.

**fuser2.** On a jump `fuser2 = 1315.789429` (looks like `100 * 1000 * 19 / 4`), and every tick `PM_ReduceTimers` subtracts the frame duration in milliseconds (10 at 100 Hz). While `fuser2 > 0`,

```
ratio = (100 - fuser2 * 0.001 * 19) * 0.01
```

multiplies both the jump impulse and the horizontal speed in `PM_WalkMove`. After 1.31 s without a jump `fuser2` is zeroed.

It is because of `fuser2` that **1.6 bhop requires timing**, unlike Half-Life. And it is why 2 FOG is often better than 1 FOG at high speed: at 310 u/s with a held timer, 1 FOG cuts to `299.973 * 0.8 = 239.98`, while 2 FOG gives `310 * 0.96 (friction) * 0.8773 (fuser2) = 261.08`.

Checked against our core: `fatigueRatio(645.789429) = 0.8773`, `297.6 * 0.8773 = 261.0845` -- matching the article (261.08).

**Vertical.** On a jump `vz = sqrt(2 * 800 * 45) = 268.3282`, then two calls to `PM_FixupGravityVelocity` remove 4 u/s each. After that each tick removes 8 u/s (two calls). Hence the air time `2 * 268.33 / 800 = 0.671 s`, i.e. **67 ticks** at 100 Hz (the article says 66 -- it counts without the landing tick; the one-tick difference is arithmetic, not physical).

A second bhop in a row is already lower: with `fuser2 = 635.789429` the impulse is `268.33 * 0.8736 = 235.92`, giving ~58 ticks in the air, an apex of 34.78 u.

#### 2.10.8 Summary: the article numbers against the core numbers

Every check is a direct call into our core, not a retelling.

| What | Article | Our core | |
|---|---|---|---|
| `PM_AirAccelerate`: 250 u/s, `u = 90 deg` | add 30, accel 25, result 251.25 | 30 / 25 / **251.2469** | ok |
| `PM_Accelerate` exp. 1: 240 + W | 250 | **250.0000** | ok |
| `PM_Accelerate` exp. 2: 240 + W&A | 251.24 | **251.2425** | ok |
| friction at 250 u/s per tick | 240 | **240.0000** | ok |
| 310 u/s after `PM_PreventMega` | 240 | **240.0000** | ok |
| 297.6 u/s after `PM_PreventMega` | unchanged | **297.6000** | ok |
| `fuser2 = 645.79` -> ratio | 0.8773 | **0.8773** | ok |
| 297.6 x ratio | 261.08 | **261.0845** | ok |
| jump impulse | 268.3282 | **268.3282** | ok |
| apex `v^2/2g` | 45 | **45.0000** | ok |
| `right` perpendicular to `forward`, PCS left-handed | `AngleVectors` = reflection | determinant **-1** | ok |

#### 2.10.9 What the cross-check found (fixed)

The "article numbers against the code" comparison found **a defect no test had seen**: `MovementProfiles.toMoveVars` computed jump height as

```lua
jumpHeightUnits = JumpVelocityStudsPerSecond^2 / (2 * SvGravityUnits) / STUDS_PER_UNIT
```

Dividing by `STUDS_PER_UNIT` multiplies by 13.2 a quantity that already has studs squared in it. Result: `jumpHeightUnits = 3.409` instead of 45, `jumpVelocity() = 73.85` u/s instead of 268.33 -- **a jump 3.63 times weaker**, an apex of 0.26 studs instead of 3.41.

The tests did not see it because the apex check (test 3) ran on `GoldSrcMovement.defaultVars()`, where `jumpHeightUnits = 45` is written **by hand**, not derived from the profile. So the test compared the core against a constant instead of the profile against the original.

Fixed: the height is derived in units (`(JumpVelocityStudsPerSecond / STUDS_PER_UNIT)^2 / (2g)`), and test **6f** was added, which takes the **profile** and requires `jumpHeightUnits == 45`, the impulse `268.3282`, the real apex from a simulation, and the same for the campaign. The test was checked against the old code: it fails with `profile jump height must be 45 map units: expected 45.0000, got 3.4091`.

The lesson is recorded in section 2.3: **a property derived from a constant must be checked against the source, not against a convenient copy**.

#### 2.10.10 What is still ahead of us from the articles

The articles describe technique our port does not yet reproduce fully, and that is recorded honestly:

| Technique | What is needed | State |
|---|---|---|
| **Strafe switching** (1--2 tick precision) | 100 Hz input already there; the switch timing is a player skill, not code | available |
| **Prefstrafe / prestrafe arc** | `wishdir` at 45 deg is already correct (checked) | available |
| **LongJump 240--259 u** | the `u` window is reproduced exactly; distance follows | available |
| **Bhop with FOG 1--2** | `fuser2`, `PM_PreventMegaBunnyJumping`, the `IN_JUMP` gate -- all present | available |
| **Doubleduck** (scroll down instead of duck) | needs duck bound to the scroll at the input layer; ours is on Ctrl | **not implemented** |
| **Stand-up bhop / duck-jump** | ducking in the air completes instantly (section 3.5) | available |
| **HighJump / slide physics** | the articles are not read yet (next in the cycle) | **not started** |
| **Edgebug / Jumpbug** | the articles are not read yet | **not started** |

The last two rows are a direct list of what must be studied and implemented next. Until then, **range above 257 and slide acceleration are unreachable**, and that is an engine limit, not a player one.

#### 2.11 What the dump must be able to do: lessons from a live run

A live run in Studio (dump at 08:03:29) produced not so much bugs as requirements for the tool itself. It also broke them.

**2.11.1 An empty section is also a bug.** In that dump the `ENVIRONMENT` section printed one line instead of nine, and among the lost ones was `Workspace.Gravity` -- the first thing anyone checks. The cause: `Lighting.Technology` is available only to `RobloxScript` and throws from an ordinary client script, while the whole section was built in one `pcall`. One failure erased eight other readings.

The rule: **a dump section degrades per field, not as a whole**. Every property is read in its own `pcall`; an unavailable one prints as `(restricted)` instead of disappearing. Fixed, closed by a test: the `PlaceDump` suite requires at least five lines and the presence of `(restricted)` for a forbidden property, and fails on the old code.

**2.11.2 The dump must compare, not just enumerate.** It printed `origin (map units) 46.33` = 3.51 studs and separately `body part` at 3.68 studs -- a 0.17 stud (2.2 unit) discrepancy that could not be seen without matching two lines from different sections by eye. An explicit `DELTA part - engine` line with a `MISMATCH` mark above 0.02 studs was added. If the engine and the visible part disagree, that is the finding, and it should not have to be derived from three numbers.

Measurement on the current code: `settleToGround` and `step` hold the centre at exactly 3.68 studs (soles 0.9527 above the 1.0 plate -- that is, 0.047 studs inside it), and there is no offset. The 3.51 value from that run **does not reproduce** on the current code and belongs to an old build.

**2.11.3 State disabled but not reset.** `SetStateEnabled(FallingDown, false)` does not take the humanoid out of a state it is already in. The dump showed `state=FallingDown` next to `onGround=true`. It does not bother the controller (the motors are off), but it is a false signal in every subsequent report. Now, after disabling states, the humanoid is explicitly moved to `Running`.

**2.11.4 An old build in Studio is the main source of false diagnoses.** In the same dump `jumpHeightUnits 3.4091` with 45 fixed in `main`, and a HUD without the `Dir` line. That is the signature of a build before `2176a57`. Until the place is rebuilt from `main`, any conclusion about the jump, the direction or the client is invalid. **Before diagnosing, always check `-- movevars` and the presence of the `Dir` line.**

**2.11.5 What is not our error.** `CoreGui`/`CorePackages` timeouts (`Rodux.makeThunkMiddleware`, `TopBar`) and asset warnings for `rbxassetid://81504106` and `203785492` are Roblox internals and the default avatar's assets. They do not enter the analysis.


#### 2.12 "Teleports up on movement": spawning inside the plate

Symptom from a play test: stand still and everything is fine, press any movement key and the body is instantly thrown upwards.

The cause is in `settleToGround`. Roblox places the R6 root at 3.68 studs while the top of `ArenaSpawn` is at 1.00 stud, so the standing hull (+/-36 units = 2.7273 studs) starts **2.9 units inside the plate**. The old version saw `startSolid` on the downward trace, refused to do anything and returned the point as it was. Then:

* **standing still** the body did not move, because with no input `PM_WalkMove` does not run at all, and `categorize` reports `onGround` from a floor that is "within reach";
* **the first movement command** resolved all 2.9 units of penetration in one 10 ms step -- the body moved up by **0.2196 studs** with `vz = 0`. That is exactly what the player sees.

Reproduced offline on the real arena geometry: `3.5100 -> 3.7296` in one step, `vz` zero.

**Fix.** Before settling, check `hullFits`. If the hull does not fit, raise it to the first free point and drop it from there again, so it **lands on the surface** instead of hanging at the height of the lift. This is exactly the trick already used in `PM_UnDuck` for ducking (section 3.5), and for the same reason: a ducked player on the floor is always slightly inside it. After the fix the soles stand at `1.0024` (plate 1.0000), and any movement step keeps `oz` unchanged.

A rule for the future: **if a position comes from another system (Roblox spawn, teleport, respawn), it cannot be accepted as valid -- it must be checked for overlap and resolved.** `startSolid` is not "leave it as is", it is "this needs pushing out".

Test 6d-2 reproduces the arena with the plate, requires the soles on the plate (`+/-0.02`) and requires ten walking steps not to change `oz`. On the old code it fails: `settling must put the soles ON the plate, not inside it: expected 1.0000, got 0.9527`.

#### 2.13 "Thrown high up on movement": two integrators on one body

Symptom: the player touches a movement key -- and is thrown high into the air, nothing can be interacted with.

**The cause is not the movement physics but the ownership of the body.** `SinglePartBody` created the body with `Anchored = false` and `CanCollide = true`. That means the Roblox solver integrated the part at 240 Hz between our 100 Hz writes, resolved its contacts itself, and produced a push-out impulse from the overlap. Our controller wrote `CFrame` and `AssemblyLinearVelocity` -- and landed in a loop: physics pushes up, the controller teleports back, physics pushes again.

Line 688 of this very spec already says: **"Roblox does not integrate the player's movement"**. The code contradicted it.

`Humanoid.EvaluateStateMachine = false` **does not disable the solver**. It disables the humanoid: its forces, floor/ladder sensors, automatic `CanCollide` switching and state transitions. The part itself stays physical until it is anchored.

**Fix.** The body is `Anchored = true`, `CanCollide = false`, `Massless = true`. Then:

* the position is owned **only** by `GoldSrcController`, writing the result of `GoldSrcPlayerMove.step`;
* collisions with the world are decided by `WorldCollisionAdapter` + `CollisionWorld`, not by the solver;
* the `AssemblyLinearVelocity` write is gone: on an anchored part it is inert and creates the false impression of moving the body.

**The self-check was inverted.** It used to require `unanchored` and `CanCollide = true` -- that is, it **defended the bug**. Now it requires the opposite, and `check_project_structure` pins the source: `body.Anchored = true`, never `false`, `body.CanCollide = false`, and the self-check catches `NOT anchored`. Checked: restoring `Anchored = false` fails two invariants.

**Careful in the future.** If the body ever needs to be physical (ragdoll, a vehicle seat), then `Anchored = false` has to come back **together with** the velocity write and **without** direct ownership of the position. Separately, that is two integrators again.

#### 2.14 StreamingEnabled: the client's `workspace` is a subset, not the map

**Symptom:** the player is thrown upwards on movement, nothing can be hit; no physics fix helps.

**The cause is not physics.** In the place `StreamingEnabled = true`, `StreamingMinRadius = 64` with a 180x180 arena. The Roblox documentation says it plainly:

* "`GetChildren()` and `GetDescendants()` on the client return **only** the loaded subset";
* "parts away from the player may **not exist** on the client".

`WorldCollisionAdapter.refresh()` built the world from `workspace:GetDescendants()` **once** at spawn. The dump printed exactly that: `boxes 33`, while the arena had **44** collidable parts. The snapshot was not only incomplete but, worse, **frozen** -- there was never an update.

The chain follows: `settleToGround` worked on a world that might not contain the spawn plate; the body stayed at 3.51 studs, i.e. **2.87 units inside the plate**; every step resolved that penetration again -- the player was pushed out and could not move horizontally.

**Fix (two levels):**

1. `WorldCollisionAdapter.WireStreamingRefresh(debounce, onRefreshed)` -- rebuilds the world on `workspace.DescendantAdded` with a 0.25 s debounce. Streaming arrives in batches, so the rebuild is not per part.
2. `GoldSrcController._resettleAfterStream()` -- after every world update it repeats `settleToGround`. Guards: not while ducking, not during a duck transition; and, crucially, if `hullFits` is false (the body is **inside** geometry), settle runs **even when `onGround == true`**. Waiting for a "clean" ground state was the mistake: a buried hull reports `onGround` precisely because a floor is within reach.

**Diagnostics.** The dump now prints `streamed-in collidable` and `StreamingEnabled`, so the difference between "the world is incomplete" and "the world is complete" is visible at once instead of derived from `boxes`.

**Test 6d-3.** An empty world must not move anything; and when the plate "streams in", the soles must land on it (`+/-0.02`). On the old code it fails: `settling must put the soles ON the plate, not inside it: expected 1.0000, got 0.9527`.

**A rule for the future.** Any client code that enumerates `workspace` must assume the list is incomplete and changes. If that affects physics, you need either a server-side source, or a subscription to streaming, or `ModelStreamingMode = Persistent` on the critical geometry (spawn, arena floor).

#### 2.15 Why it was "still thrown": an initialisation race, not streaming

After the world learned to update on streaming, the dump still showed `engine origin Y 3.5100` -- the body 2.87 units inside the plate. So `settleToGround` **did not run at all**: had it run, it would have raised the hull (checked: `hullFits` returns `false` on an overlap, the unstick fires).

The only explanation is that at `AttachCharacter` the spawn plate **was not on the client**. The arena is built by the server (`TestArenaBuilder`) and replicates asynchronously, while the client builds its `CollisionWorld` immediately at spawn. The `DescendantAdded` update cures that, but **not in the same frame**: the first step runs against an empty world.

Hence three independent measures, and all three are needed:

**2.15.1 `ModelStreamingMode = Persistent` on the arena.** The arena became a `Model` rather than a `Folder` (`ModelStreamingMode` exists only on `Model`). `Persistent` means: the server sends the whole arena **before the player spawns** and never unloads it. The race disappears in principle instead of being masked. The comment in the code explains why this is a guarantee, not an "optimisation".

**2.15.2 Push-out every frame.** `_resettleAfterStream()` is called not only on a streaming event but every frame in `_onPreSimulation`. It asks one question: does the hull fit? If not, it raises it. It costs one trace per frame in a healthy state (`hullFits` exits on the first box). The point is not to reason about **when** the world becomes correct but to check the result.

**2.15.3 It works with `onGround = true`.** A buried hull reports `onGround` precisely because a floor is within reach. Waiting for a "clean" ground state is the mistake that kept the bug alive for weeks.

**2.15.4 The self-check skipped a sunken body.** The dump printed:

```
[OK]   camera is inside the body (eye 5.63, body centre 3.51, top 6.24, soles 0.78, hovering -0.22 above the floor)
```

The body is **0.22 studs inside the plate**, and that is `[OK]`, and the whole report is `ALL GOOD`. The check could only fail on `hover > 0.5`, i.e. only on "hangs above". A check that cannot fail in the failure mode it exists for is **worse than no check**. Now both directions fail: `hover > 0.5` (the ground trace is not resolving) and `hover < -0.05` (the hull was not pulled out, the body is buried).

Plus a new "the arena is Persistent" check in the self-check: either the geometry guarantee exists or it does not, and that should read in every report in one line.

**Tests.** 6d-3 (an empty world does not move the hull; after the plate streams in the soles land on it) and 6d-4 (a sunken body is classified as sunken rather than `[OK]`, and can climb out). Both fail on the old code.

**Lesson.** Diagnostics that report `ALL GOOD` on a broken state cost more than the bug: they remove suspicion from the place where it is.

#### 2.16 Terrain: one part that poisoned the whole collider

**Symptom:** the body stands inside the spawn plate, every step resolves the penetration, the player is thrown upwards, nothing can be interacted with. Five runs in a row.

**The cause was found from one number in the dump:** `streamed-in collidable 47` while the arena had 46 parts. The forty-seventh was **`Terrain`**: `2044 x 252 x 2044` studs, `anchored=Y`, `CanCollide=Y`. It inherits from `BasePart`, so `WorldCollisionAdapter` accepted it as an ordinary part and turned it into **one** axis-aligned box:

```
Terrain in units: x +/-1663, y +/-1663, z -1663..+1663
```

That is, this box contains **the entire play area vertically, always**. Hence:

* any trace from inside it gives `startSolid = true`;
* `hullFits` returns `false` **at any point in the arena**;
* the unstick loop in `settleToGround` raises the hull by 1, 2, 4 ... 64 units and finds free space **nowhere**;
* the function silently returns the point as it was -> `3.5100`, exactly as in the dump.

The physics was correct all along. **The poison was in the world it was given.**

**Fix.**

1. `WorldCollisionAdapter` skips `Terrain` **by class** and remembers `_skippedTerrain`. An `IsA("BasePart")` test alone is not enough -- Terrain inherits it.
2. `settleToGroundDiagnose` returns `(position, reason)`: `ok`, `no-geometry`, `degenerate`. The silent refusal is what cost five runs: "did nothing" and "did it successfully" printed the same.
3. The self-check requires "Terrain is excluded from the collision world".
4. The dump prints `Terrain skipped`, `settle at spawn`, `settle last frame` and a combined **`verdict`**: `ok` / `DEGENERATE` / `INCOMPLETE` / `EMPTY` / `TERRAIN PRESENT`.

**What must NOT be done.** The first idea was "drop boxes larger than N units". It is wrong in both directions: a legitimate floor in the tests is 16000 units wide, a legitimate stone ceiling is 164 units thick; dropping them breaks real maps. A box is poisonous because of **a hull inside it at any height**, not because of its size. So there is no size heuristic in `CollisionWorld`; the exclusion happens where the instances are known -- in the adapter, **by class**.

**Test 6d-5** reproduces a poisoned world (`degenerate`, the position does not change), a healthy world (`ok`, soles on the plate) and an empty one (`no-geometry`). Plus an invariant in `check_project_structure` that fails if the Terrain exclusion is removed.

**Lesson.** Diagnostics must print a **verdict**, not just numbers. `boxes 43` and `streamed-in 47` each look fine; together they are a sentence.

#### 2.17 A side effect: four parts of the arena have no collision

After the Terrain fix the physics was confirmed by a dump (`hovering 0.00`, `DELTA +0.0000`, `settle ok`). The same dump showed: `boxes 42`, `converted 42`, `skipped 4`, `streamed-in 46`.

**42 + 4 = 46 -- the world is complete.** But four skipped parts are not decoration:

| part | rotation | why it was built |
|---|---|---|
| `AngledWallA` | yaw +45 deg | "wall-sliding and corner checks" |
| `AngledWallB` | yaw -45 deg | the same, on the other side |
| `LedgeRamp` | roll 18.5 deg | a way up to the ledge |
| `SurfRamp` | pitch 45 deg | **surf** |

`CollisionWorld` keeps only axis-aligned boxes, so `partToBox` calls `isAxisAligned`, gets `nil` and **drops the part**. Checked numerically on the rotation matrices:

```
AngledWallA/B  rightX=0.7071 rightZ=0.7071  -> not AABB
LedgeRamp      up.Y=0.9298                  -> not AABB
SurfRamp       up.Y=0.7071                  -> not AABB
Floor          up.Y=1.0000 rightX=1.0000    -> accepted
```

**Consequence:** both slanted walls can be walked through, the ledge has no ramp, the surf slope does not exist. And `CS_PARKOUR_SURF` already exists in `MovementProfiles`, so the mechanic is declared with nothing to test it on.

This is **not a regression** -- it was like that from the start, and item 7 in 2.4 still phrased the skip as desired behaviour. But once the main physics worked, the skip became a limitation: part of the built arena does not exist.

**How to close it (a decision is needed, not done):**

1. **Axis-aligned approximations** for the slanted decoration -- cheap, but geometrically a lie, and surf cannot be built on it.
2. **A convex sweep on planes** -- the right way: `sweepBox` already returns a normal, and `flyMove` can clip velocity against an arbitrary plane, so the surf mechanic would start working by itself. That is a rewrite of the trace core and a separate test cycle.
3. **Until that is done -- an honest dump.** The verdict no longer says `INCOMPLETE` (that was a **false alarm**: 42 boxes + 4 skips = 46, everything accounted for) and instead names the parts: `not solid: AngledWallA, AngledWallB, LedgeRamp, SurfRamp`.

#### 2.18 The action log: the dump now answers "why", not just "where"

Every previous dump section is a **snapshot**. It cannot tell a player who stood still from one who ran, jumped and landed a second ago. So every play-test report had to be reconstructed by guesswork, and that cost five runs.

The new module `src/shared/diagnostics/ActionLog.luau` records **what the player did**, in order:

| event | what is recorded |
|---|---|
| `key` | only a **change** of a key: `W down`, `SPACE down + CTRL down`. Holding is not written -- that is one fact, not a hundred |
| `jump` | the tick, **the impulse the engine applied** (`state.vz` after `PM_Jump`, including `PM_PreventMegaBunnyJumping`), the speed at the run-up, whether it was a bhop |
| `land` | the **fall height** derived from the point of take-off, and the air time in ticks |
| `look` | mouse displacement in pixels and its conversion to degrees, **once per frame**, not per step |
| `pos` | a position sample every 10 ticks (10 Hz) |

**Time is in simulation ticks, not frames.** A frame holds 0--8 steps, so a timestamp in frames is not comparable between a session at 17 FPS and one at 60. The tick is the engine's own clock, 100 per second.

**A 512-entry ring buffer.** A play test runs for hours; an unbounded log is a memory leak. The value is in the last seconds before the report, not the first.

The dump prints the `ACTIONS` section as the **last 60 entries** -- roughly two seconds of play including input changes.

**Two bugs caught while writing it, either of which would have cost a play test:**

1. **A missing `ActionLog.__index = ActionLog`.** `setmetatable({}, ActionLog)` makes the table the metatable, but Lua only looks up missing keys through `__index`. Without that line **every** method call would have failed at runtime on the first frame, and the compiler would have stayed silent: the type annotation claimed the method exists. Caught by a test, pinned by a structural invariant.
2. **`_airStartY = pos[3]`** -- that is Z, while height is `pos[2]`. Every landing printed `fell 0.00 studs`: a plausible number measuring the wrong axis. Caught by the same suite.

Both cases are the same category: **code that looks right and goes quiet when it is wrong**.

#### 2.18.1 Why the log prints once every 10 seconds rather than per action

The official Roblox optimisation guide states it plainly:

> printing text in console is slow... avoid using `print()` and `warn()` for the published versions of your game, reserve them only for Studio... lower end devices will have trouble with `print()` spam.

Plus a bug confirmed by the Roblox team: repeated `print()` leaks memory, the GC is in no hurry -- fixed only in April 2026, so older builds are worse.

Logging practice (OpenTelemetry, rate limiting) adds three rules, which are applied here:

1. **Severity-based sampling.** Errors are never dropped. The action log is `info`, and it can be sampled by aggregation.
2. **Aggregation, not silent suppression.** "Silently losing data is not allowed" -- so a summary is printed, just rarely.
3. **A window matched to human reaction time.** 10--30 s is normal; 10 was chosen.

**How it works.** The controller writes into the ring silently. Once per frame it asks `TakeSummary()`, which returns `nil` until 1000 ticks have passed -- so in the normal case it is a subtraction and a comparison. The line is printed **only if something happened in the window**:

```
[godlike act] 10s  |  moved 187 studs  |  max 18.9 studs/s  |  3 jumps (1 bhop)  |  2 lands  |  0.6s air  |  mouse 408 px
```

Thirty seconds of idling is **zero lines**. That is checked by a test: it fails if the `didSomething` condition is removed.

**Nothing is lost.** The summary is a digest; the details stay in the 512-entry ring and reach the dump as the `ACTIONS` section.

**The tag is fixed and short** (`[godlike act]`) so the Output filter can find or hide everything in one click.

**The module does not print itself.** `ActionLog` contains not a single `print` -- checked by a structural invariant. Printing is done by the `Diagnostics` module through a callback. The reason is simple: a module that prints cannot be tested for silence.

#### 2.18.2 The first run in Studio: numbers that could not be true

The log reached Studio and justified itself immediately -- just not the way it was meant to. The first lines:

```
[godlike act] 10s | moved 47 studs | max 1.5 studs/s | 2 lands | 5.8s air | mouse 1670 px | still 74%
[godlike act] 10s | moved 89 studs | max 1.5 studs/s | 5 lands | 84.3s air | mouse 1755 px
[godlike act] 10s | moved 100 studs | max 1.5 studs/s | 7 lands | 465.2s air | mouse 2900 px
[godlike act] 10s | moved 109 studs | max 1.7 studs/s | 10 lands | 855.1s air | mouse 2780 px
```

**`84.3s air` inside a 10-second window.** That is impossible, and that is exactly why the number is useful: it is visible at once, without a dump. There were four causes, all about measurement, none about physics.

1. **Air was counted at landing** as `tick - _airStartTick`. Walking off a ledge does not start with a jump, so the start stayed at tick 0 -- and every landing added **the whole session tick** to the total. Hence the growth from window to window: 84 -> 465 -> 855. The right way is to count every step where `onGround == false`, **before** the sampling gate. Then the number is bounded by the window by construction: a 10-second window physically cannot show more than 10 seconds of air.

2. **`moved` included the respawn teleport.** Hence pairs that cannot both be true: `moved 140 studs` with `max 1.5 studs/s` -- that is ~40 studs of walking and ~100 of a transfer. Between two samples (10 ticks) the feet cannot cover more than ~15 studs even at 2000 u/s, so anything above 60 is a teleport. Now it is **reported** (`1 respawn`) rather than silently subtracted: a wrong number is a lesser evil than a lost fact.

3. **`still 100%` next to `moved 47 studs`.** "Standing" was measured by instantaneous speed (`speed < 0.5`), and that is sampled once per interval: a slow drift read as immobility. The right way is by the **fact of movement** between samples.

4. **`LAND fell 0.00 studs`** on a ledge: the height of take-off is unknown when there was no jump. Now it prints `LAND walked off` instead of a plausible zero.

**A lesson worth more than the fixes.** Every one of these errors produced a number that *looked* normal: `fell 0.00`, `still 74%`, `moved 47`. They are invisible in the code -- only in comparison with physics. So the check is now phrased as **an invariant, not an expected value**: "air in a window is not more than the window", "a respawn is not distance", "rest does not contradict movement". An invariant catches a bug nobody guessed at.

---

## 3. Physics: the Counter-Strike 1.6 port

### 3.1 Source of truth

`regamedll/pm_shared/pm_shared.cpp` from **ReGameDLL_CS** (github.com/rehlds/ReGameDLL_CS). The port follows the "classic" branch (`PM_FlyMove`, not `PM_FlyMove_New`).

The rule: **every core function is named as in C** and its comment says where it comes from. If behaviour differs, that is written down explicitly (see 3.8).

### 3.2 Scale

**13.2 map units per stud.** That is halfway between "16 u = one Roblox character height" and the KZ 12. It lives in `src/shared/config/ScaleConfig.luau`, is duplicated as a number in `MovementProfiles` and `MovementConfig`, and the tests keep the three copies from drifting apart.

Consequences to know by heart:

| Quantity | In units | In studs |
|---|---|---|
| Run speed (knife) | 250 u/s | 18.94 |
| Jump | 268.33 u/s | 20.33 |
| Gravity | 800 u/s^2 | 60.61 |
| Jump apex | 45 u | 3.41 |
| Air time | 0.671 s | -- |
| Jump distance | 168 u | 12.71 |
| Step | 18 u | 1.364 |
| Hull standing | 32x32x72 u | 2.42x2.42x5.45 |
| Hull ducked | 32x32x36 u | 2.42x2.42x2.73 |
| Eye standing / ducked | 28 / 12 u from the centre | 2.12 / 0.91 |

### 3.3 The set of cvars (parkour)

| cvar | value | from |
|---|---|---|
| `sv_accelerate` | 5 | CS 1.6 |
| `sv_airaccelerate` | 10 | CS 1.6 |
| `sv_friction` | 4 | CS 1.6 |
| `sv_stopspeed` | 75 | CS 1.6 |
| `sv_edgefriction` | 2 | KZ |
| `sv_maxspeed` | 320 | CS 1.6 (the server ceiling) |
| weapon `maxspeed` | 250 | knife |
| `sv_maxvelocity` | 2000 | GoldSrc |
| `sv_gravity` | 800 | GoldSrc |
| `sv_stepsize` | 18 | GoldSrc |
| `sv_bounce` | 1 | GoldSrc |
| `pmove->friction` | 1.0 | a multiplier, not `sv_friction` |
| duck time | 0.4 s | `TIME_TO_DUCK` |
| duck speed multiplier | 0.333 | `PLAYER_DUCKING_MULTIPLIER` |

The campaign uses **the same values**. The only difference is `AutoBhop = true`.

### 3.4 The order of the step (`PM_PlayerMove`)

The order is load-bearing. Every item is named because swapping two neighbours gives a different game.

```
1.  PM_ReduceTimers          stamina, duck timer
2.  PM_CategorizePosition    are we on the ground (trace -2 units)
3.  PM_Duck                  start/end of ducking, a +/-400 multiplier
4.  PM_CheckParameters       clamp +/-400 -> maxspeed
5.  PM_AddCorrectGravity     HALF the gravity if not on the ground
6.  PM_Jump                  if the button and not oldbuttons:
                               PM_PreventMegaBunnyJumping  (BEFORE the impulse!)
                               velocity[2] = 268.328
                               fuser2 = 1315.789
                               PM_FixupGravityVelocity     (the second half)
7.  PM_WalkMove / PM_AirMove
      WalkMove:  PM_Friction (+ edge probe)
                 PM_Accelerate
                 a straight trace -> if it reaches, done
                 otherwise PM_FlyMove (down), lift +18, PM_FlyMove (up),
                       drop -18, compare the distances
      AirMove:   PM_AirAccelerate, PM_FlyMove
8.  PM_CategorizePosition    landing; record the snapped position
9.  PM_FixupGravityVelocity  the second half of gravity
10. PM_CheckVelocity         clamp per axis through maxvelocity
11. if on the ground: velocity[2] = 0
12. view offset              28 / 12 / spline
```

`src/shared/movement/GoldSrcPlayerMove.luau`, the function `step`.

### 3.5 The arithmetic of movement

**PM_Accelerate** (`GoldSrcMovement.accelerate`):

```
currentspeed = dot(velocity, wishdir)
addspeed    = wishspeed - currentspeed
if addspeed <= 0 -> return
accelspeed  = accel * dt * wishspeed * frictionMultiplier
accelspeed  = min(accelspeed, addspeed)
velocity   += accelspeed * wishdir
```

**PM_AirAccelerate** (`GoldSrcMovement.airAccelerate`):

```
wishspd = normalise(wishvel);     if wishspd > 30 -> wishspd = 30
addspeed = wishspd - dot(velocity, wishdir)
if addspeed <= 0 -> return
accelspeed = airaccelerate * wishspeed * dt   <- the FULL wishspeed, not 30
accelspeed = min(accelspeed, addspeed)
velocity  += accelspeed * wishdir
```

Important: 30 is an **absolute** value in units, not a fraction of 320. It is what makes air-strafe possible.

**PM_Friction** (`GoldSrcMovement.friction`):

```
speed = |velocity|; if speed < 0.1 -> return
friction = sv_friction * (the edge probe found no ground ? sv_edgefriction : 1)
control  = max(speed, sv_stopspeed)
drop     = friction * control * dt
newspeed = max(0, speed - drop) / speed
velocity *= newspeed
```

Below a speed of 75 the drop is constant -- that is the "heavy start" of 1.6.

**PM_Jump**:

```
if fuser2 > 0:
    flRatio = (100 - fuser2 * 0.001 * 19) * 0.01
    velocity[2] *= flRatio
fuser2 = 1315.789429
velocity[2] = sqrt(2 * 800 * 45) = 268.3282
```

**PM_PreventMegaBunnyJumping** -- called **before** the impulse is written and sees only horizontal speed:

```
speed = |velocity|; if speed < maxspeed * 0.8 -> return
fraction = 1.2 * maxspeed / speed
velocity *= min(fraction, 1)
```

### 3.6 Classes

`GoldSrcPlayerMove` takes its arguments explicitly (`world` first). That is not cosmetic: the module must not know about `require` or `Instance`, otherwise the offline tests cannot execute it, and the tests here are the product.

`CollisionWorld` receives the world through `init` only so that `GoldSrcPlayerMove` can call it; in production `GoldSrcController` passes the real tables once at load.

### 3.7 Collision (PM_FlyMove / hull sweep)

`src/shared/movement/CollisionWorld.luau`.

**The convention everything falls apart without:** `state.oz` is the **centre** of the hull, like `pmove->origin` in the engine. A standing hull is +/-36, a ducked one +/-18; ducking **lowers** the centre by 18 so the feet stay put and the head comes down.

`sweepBox` is an honest convex AABB sweep:

| Case | Result |
|---|---|
| Touching (tEnter == tExit at the start) | not a collision |
| Overlapping at the start | `startSolid`, fraction 0, movement allowed |
| Overlapping at the start **and** at the end | `allSolid` |
| A parallel axis without overlap | a miss |
| Otherwise | fraction = tEnter, normal = the entry face |

`endPos` is moved by `DIST_EPSILON` (0.03125) **outwards** along the normal, as `SV_Move` does. Without it a player pressed against a wall stands exactly on the plane, the next trace starts "in a solid", and a retry of the step from the contact point cannot move.

`PM_FlyMove` -- 4 bumps, up to 5 planes, return flags `0/1/2/3/4` (free / floor / wall / floor+wall / wedged).

### 3.8 Departures from the original (all deliberate)

1. **`endPos` with EPSILON outwards.** In the engine `SV_Move` does this; here it is inside `trace`, because there is no engine around. Effect: +/-0.03125 u, i.e. 0.0024 studs.
2. **No water, lifts, `PM_CheckWaterJump`.** A parkour place does not have them; the functions are not ported rather than stubbed.
3. **No `basevelocity`** (conveyors, moving platforms). If they appear, that is a separate step.
4. **The world is axis-aligned boxes only.** A slanted part is skipped by the adapter rather than simplified: better no collision than a collision that lies.

### 3.9 What must not be "improved"

- Clamping the diagonal to its length. In CS the diagonal is **not** clamped -- that is part of air-strafe.
- Making the jump "higher so it feels better". 45 u is 45 u.
- Adding coyote time or a jump buffer. CS has neither; a jump only while the button is held and only from the ground.
- Releasing `oldbuttons` automatically. That gate is what makes bhop a skill.

---

## 4. Architecture

### 4.1 The tree

The project is laid out **by role**, not as a flat pile in three containers. The principle is borrowed from ASDCore (`src/<subsystem>/<role>/`) but applied inside the Rojo tree: here every folder is a folder in Studio, so the role is separated at the client level rather than the service level.

```
ReplicatedStorage/Shared                <- src/shared   (one instance for both sides)
  core/         ModuleManager, Initializer, Bootstrap, DebugMenu, GameMode, UiRegistry
  config/       ScaleConfig, MovementProfiles, MovementConfig, CameraConfig,
                UiConfig, WeaponConfig, EnemyConfig, UiTheme
  data/         WeaponData, EnemyData, DifficultyData, PickupData, PlayerData,
                LevelData_MAP01, LevelData_MAP02
  maps/         MapDefs, RunCore
  movement/     CollisionWorld, GoldSrcMovement, GoldSrcPlayerMove
  services/     MapService, RunRecord, PhysicsService, PlaytimeService
  diagnostics/  ActionLog, PlaceDump
  util/         MathUtil

ServerScriptService/Server              <- src/server
  init.server.luau                       <- the ONLY server script
ServerScriptService/Shared              <- src/shared

StarterPlayer/StarterPlayerScripts/Client <- src/client
  init.client.luau                       <- the ONLY client script
  core/         Diagnostics               (session lifecycle)
  services/     Movement, Camera, Hud, MenuService, Overlays, Run
  camera/       CameraController
  movement/     MovementSystem, CollisionAdapter, CharacterBody, CharacterCollider
  ui/           Menu, SettingsPanel, DebugHudPanel, TimerPanel, LeaderboardPanel, Automap
StarterPlayer/StarterPlayerScripts/Shared <- src/shared
```

A folder answers "what kind of thing is this" **before** a file is opened: `ui/` only draws, `services/` owns a piece of the session, `core/` holds the lifecycle, `movement/` and `camera/` are mechanics. Previously only the import list inside a file answered that.

`src/shared` is mapped **three times** -- into `ReplicatedStorage`, `ServerScriptService` and `StarterPlayerScripts`. One definition, three places it is available.

**Why the client is in `StarterPlayerScripts`.** It used to live in `StarterCharacterScripts` with the justification "the controller needs a `Humanoid` before the first tick". That stopped being true once controllers got `AttachCharacter`; a side effect remained -- the bootstrap restarted on every respawn and recreated four GUIs (`PlayerGui` grew `5 -> 9 -> 13`). Now it is one start per player.

**What the project does NOT have.** Modules nobody runs. The check `every module is reachable from an initializer or a require` runs over all of `src` and fails on a file that is in neither a manifest nor anyone's `require`. That is how ten tables in `data/` and `config/` were found (weapons, enemies, UI strings): they were loaded into a service and never used. Now they are in the manifest and visible in `graph()`.

### 4.1.1 The module manager

The project has **two scripts** -- `init.server.luau` and `init.client.luau`. Both are tiny: a module manifest and one initializer call. Everything else is a module.

Every module declares itself:

```lua
local Camera = {
    Name = "Camera",
    Dependencies = { "Movement", "GameMode" },
}

function Camera.Init(self, manager) ... end   -- wire references
function Camera.Start(self, manager) ... end  -- touch the world
function Camera.Debug(self, manager) return { ... } end

return Camera
```

A module **never** requires a neighbour. It asks the manager: `manager:get("Movement")`. The dependency graph lives in the source, one line per module, instead of in 56 `require(script.Parent.X)` scattered across folders.

What the manager guarantees:

| Guarantee | Why it matters |
|---|---|
| `Init` in dependency order | the camera wires the movement look sink **before** the first simulation step |
| all `Init` before any `Start` | `Init` is only wiring; the world may still be empty |
| a cycle is reported as a cycle (`A -> B -> C -> A`) | a stack overflow does not name the participants |
| a missing dependency names who waited for it | instead of `attempt to index nil` 20 frames later |
| one failed `Init` does not stop the others | the report names **all** broken modules, not the first |

**The signature trap that cost half a day.** The manager calls functions as methods: `module.Init(module, manager)`. So it needs **two** parameters. A module declared as `function Camera.Init(manager)` receives **itself** in `manager` -- and that does not crash, it quietly initialises into nothing. So `register` checks arity through `debug.info` and refuses the module **by name** at registration.

**Idempotence.** `Initializer.client(...)` can be called again -- it returns the already running manager. The manager lives in a `ReplicatedStorage` module and survives a character respawn.

### 4.1.2 Debug

Every module may have a `Debug()` returning a flat table. The manager collects all reports, `DebugMenu` prints them. One entry point, in the Command Bar and in game:

```lua
_G.GodlikeClient.graph()   -- all modules, their dependencies and the init order
_G.GodlikeClient.debug()   -- the state of every module that has Debug()
_G.GodlikeClient.state()   -- phase, module count, list of failures
```

On the server the same through `_G.GodlikeServer`. Previously the state had to be extracted with `print`s scattered across files; now it is declared next to the state it describes.

### 4.1.3 Game mode and the mouse

`shared/core/GameMode` is the single source of truth for whether the game is on. The mode is stored in the player attribute `GodlikeMode` (`"Menu" | "Loading" | "Playing"`) rather than a module variable: an attribute is reactive and does not depend on script load order.

| Mode | Mouse | HUD | Movement |
|---|---|---|---|
| `Menu` | free, cursor visible | hidden | stopped |
| `Loading` | free | hidden | stopped |
| `Playing` | captured to the centre | visible | active |

A missing attribute reads as `Menu`, not `Playing`: on the first frame of the session there is no map yet, and capturing the mouse would make the menu unclickable -- that was the "mouse locked in the menu" bug. `FirstPersonCameraController` checks the mode **in both** places where it sets `LockCenter` (the main update and the per-frame re-capture): the second call outlived the first, partial attempt at a fix and kept returning the cursor to the centre over the menu.

### 4.1.4 The map format: what a person does in Studio

A map is a **folder in Workspace** named exactly like its id. The code does not build geometry and does not store coordinates: it reads a folder and teleports the player.

```
Workspace/
  MAP00/                    <- the lobby: before joining and after finishing
    Spawnpoint   (Part)     <- a Part, not a Model. The player is placed here
  MAP01/                    <- a map
    Spawnpoint   (Part)     <- the start
    Endpoint     (Part)     <- touching it = the map is finished
    Zone01       (Part)     <- invisible, CanCollide/CanTouch = false
    Zone02       (Part)     <- the next leg, the timer splits here
    ... Zone99
  MAP02/
  ...
  MAP99/
```

The rules, each already reflected in the checks:

| What | Requirement | What happens if broken |
|---|---|---|
| Folder name | `MAP00`..`MAP99`, exactly two digits | the folder does not reach the list; `MAP100` would sort before `MAP11` |
| `Spawnpoint` | a **Part**, exact name | the map is skipped, the log names the part and the reason |
| `Endpoint` | a **Part**, exact name; not needed for `MAP00` | the map is skipped: it cannot be finished |
| `Zone01..Zone99` | optional, Part | without zones the timer shows only the total time |

`Spawnpoint` and `Endpoint` sit **directly in the map folder**, not inside a Model. That is not pedantry: two models named `Spawnpoint` in one tree are two answers to "where is the start", and the detector is left guessing.

`ZoneNN` is an invisible part stretched over a section of the level. It **must not** have collision or touch: the player passes through it, and the detector checks whether the root point is inside. The order of zones is `Zone01`, `Zone02`, ... and it is also the order of the splits.

### 4.1.5 The run: timer, splits, finish

The timer does **not** start on Enter in the menu. It starts when the server confirms the body transfer (`MenuService` -> `Run.enterMap`): otherwise ping would end up in a personal record.

- entering `Zone01` starts the clock; a zone change closes exactly one split;
- re-entering the same zone does **nothing** -- otherwise standing on a border would inflate the time;
- touching `Endpoint` closes the last split and **stops** the clock: a finished run does not keep growing while the player stands on the finish;
- `R` asks the server to return the body to `Spawnpoint` and starts a new run;
- the time goes to the server once, into `RunRecord`, which checks that the map exists and the player is really in it.

All the arithmetic is in `RunCore`, a pure module without the Roblox API. That is exactly why it can be checked offline: 10 invariants in `tests/run_luau_tests.mjs` (a split closes once, the finish stops the clock, the formatting does not lie).

### 4.2 Layers and the dependency rule

```
data/config (pure) -> movement (pure) -> client/server (touch Roblox)
```

- `src/shared/movement/*` and `src/shared/data/*` are **without** `game`, `Instance`, `require(script.Parent)`. That is checked by the tests that load them.
- If a module needs another core module, it goes through `init(...)`, not `require`. Example: `GoldSrcPlayerMove.init(CollisionWorld, GoldSrcMovement)` in `GoldSrcController` and in every test.

### 4.3 The data flow of one step

```
UserInputService (mouse, keys)
   | once per frame
_accumulator += dt; while accumulator >= 1/100:
   |
cmd = { forward = +/-400, side = +/-400, yaw, jump, duck }
   |
GoldSrcPlayerMove.step(world, state, cmd, vars, 0.01)
   | { state, events, viewOffsetUnits, ... }
rootPart.CFrame / AssemblyLinearVelocity
   |
the camera reads GodlikeEyeOffsetStuds
```

`_accumulator`, `MaxStepsPerFrame = 8`, `MaxAccumulatedSeconds = 0.25` -- `MovementConfig`.

### 4.4 The world

`WorldCollisionAdapter.new(workspace, filter)` collects `BasePart`s that are `Anchored` and `CanCollide` and whose `CFrame` has no tilt or roll, into an array of boxes in units.

- `isAxisAligned`: `UpVector.Y ~ 1` and `|RightVector.X|` or `|RightVector.Z|` ~ 1.
- The player and the service folder are excluded by the filter.
- `refresh()` rebuilds the world (call it when the geometry changes).

### 4.5 The client

`GoldSrcController` is the only thing that:
- reads `GetMouseDelta()`;
- writes `rootPart.CFrame`;
- converts Roblox yaw to engine yaw (`gs = roblox + pi/2`).

`Humanoid.EvaluateStateMachine = false`, `PlatformStand = true`, `WalkSpeed = 0`. The body is one part the size of the hull (`SinglePartBody`), because the 6-part R6 snags on any step. The position and all three velocity components are written from the result of `GoldSrcPlayerMove.step`; Roblox does not integrate the player's movement. `CanCollide = false` on a body that is `Anchored` (section 2.13) -- the world is resolved by the core through `WorldCollisionAdapter`, not by the solver.

### 4.6 The server

- `PhysicsRuntime` sets `Workspace.Gravity = 60.61` and a fixed physics step. The client guards the gravity every frame.
- `TestArenaBuilder` builds the arena; the step and gap sizes are **derived from the active profile**, not written by hand.
- `PlaytimeTracker` -- the `PlaytimeSeconds` attribute.

### 4.7 What the server must own (not yet implemented)

This is written as requirements, not as fact: of the list below only `PlaytimeTracker` exists.

- HP, ammo, damage -- counted by the server, the client only displays.
- Run results (time, checkpoints) -- the server.
- Ranked leaderboards -- `OrderedDataStore`, versioned saves with migrations.
- Changing physics parameters or noclip during a run => the result is marked `UNRANKED`.
- All remote calls rate-limited.

---

## 5. The modes

### 5.1 Parkour

**Goal:** run a course from start to finish in the shortest time.

Required:
- the timer starts on the first step of a run and stops at the finish;
- checkpoints split the course into segments, segment times are shown;
- ducking and duck-jump are available;
- auto-bhop is **off**: to jump a second time you must release space. That is checked by test 4;
- edge friction works: you cannot build speed by sliding off an edge.

The arena (`TestArenaBuilder`) currently contains: a long runway, a series of three gaps, a staircase (18 u), a low tunnel (36 u), a 24 u obstacle (impassable), slalom posts, a ramp.

### 5.2 Campaign

**Goal:** clear the arena.

Required:
- movement is the same CS 1.6 physics (the `CSMovement` test);
- auto-bhop is on -- the only difference;
- weapons, enemies, pickups are from `src/shared/data`, original;
- DOOM-style means **pace and structure** (arenas with waves), not assets.

### 5.3 Switching modes

The profile is data. The controller contains no `if profileId == ...`; it receives a `MovementProfile` and passes its cvars to the core. Switching = changing the profile + rebuilding the arena.

---

## 6. Limits and prohibitions

### 6.1 Assets

**Ours only.** No models, textures, sounds, fonts or logos from Valve, id or anyone else. No CS/DOOM maps recreated from memory. No "Counter-Strike", "DOOM" or "Quake" in the product name.

Physics is **behaviour**, not an asset. The order of operations and the numbers are facts and are not protected by copyright; the code is ported per function rather than copied as text.

### 6.2 The platform

- Official Roblox APIs only.
- `Workspace.Gravity` -- 60.61 (the project owns gravity).
- The client does not trust the server on physics and does not trust the client on results.

### 6.3 Performance

- A player's world is an array of boxes with a linear scan. The arena is ~hundreds of boxes, which is enough. At thousands a broadphase will be needed -- record it as a future task, do not do it now.
- `MaxStepsPerFrame = 8` bounds the catch-up steps.

---

## 7. What the project does not have and why

These were removed deliberately. If someone wants them back, that is a product change, not a bug fix.

| Removed | Why |
|---|---|
| `MovementMath.luau` | it was the DOOM-model integrator. Two functions for the camera lived in it -- moved to `MathUtil` |
| DOOM acceleration (583 u/s, `accelerate 50`, `stopspeed 0`) | rejected: both modes run CS 1.6 |
| Coyote time, jump buffer | CS has neither |
| `sv_maxvelocity 2000` as a DOOM ceiling | it is a GoldSrc constant; now it honestly belongs to GoldSrc |
| the raycast step (`_tryStepUp`, `_tryStepDown`, `_resolveWallSlides`) | replaced by `PM_WalkMove` + `PM_FlyMove` |
| `MovementConfig` with dozens of DOOM fields | 7 live fields remain |
| the `R6Geometry` tests | they tested raycast logic that no longer exists |
| a 32x32x56 body for the campaign | both modes use a 32x32x72 hull |
| `FixedStepHz`, `MaxStepHeight` in `MovementConfig` | removed with the DOOM fields; the step is now `GoldSrcPlayerMove`, the rate is the profile's `SimulationRate` |

---

## 8. Open tasks

In order of priority.

1. **Repeat the Studio check** from 2.4 after the fixes in 2.5. The first run proved that startup breaks: four failures before the first simulation step. Now the point is not "does it start" but the items in 2.4, in order.
2. **The run timer + checkpoints** (parkour). They exist (4.1.5) and are checked offline; they are **not yet checked in Studio**.
3. **The server side**: HP/ammo/damage, run results, leaderboards on `OrderedDataStore`.
4. **The campaign**: enemies, weapons, waves.
5. **Real courses** instead of the test arena.
6. **A broadphase** for the world if parts go past a thousand.
7. **Doubleduck**: duck on scroll down (duck is only on Ctrl now). It needs a separate input binding; the physics is ready.
8. **HighJump and slide physics**: read the next articles in the cycle and implement. Without them slide acceleration is unreachable.
9. **Edgebug / Jumpbug**: read and implement; without them a range above 257 is not reproduced.
10. **PM_Duck**: the article in the cycle about ducking -- check our `duckStep` against the primary source the way the other functions were checked (2.10.8).

---

## Appendix A. The numbers to hold in mind

Keep these in mind (and in the tests):

```
acceleration 0.1 s ->  97.31 u/s
             0.2 s -> 169.40 u/s
             0.4 s -> 249.30 u/s
             0.6 s -> 250.00 u/s
stop         250 -> 0 in 0.55 s
jump         v = 268.3282 u/s, apex 45 u, air 0.671 s
duck         0.4 s, speed x0.333, centre -18 u
edge         at the edge speed drops before the player leaves
step         18 u is climbed, 24 u is not
tunnel       36 u is passable only ducked
flight       an 80 u gap at 250 u/s is cleared
scale        13.2 u/stud, 250 u/s = 18.94 studs/s
```

Numbers from the KZ-Rush articles, checked against the core (details in 2.10.8):

```
tick        100 Hz, frametime 0.01 s; everything depends on it
friction    250 -> 240 u/s per tick (4%)
ground      accelspeed = 5% of wishspeed per tick
air         wishspd caps at 30 u/s, accelspeed = 25 u/s at 250
strafe window at 275 u/s: 83.74 < u < 92.61, optimum 88.96
              at 340 u/s: 84.94 < u < 92.11, optimum 89.16
mouse       5.185 deg per tick at 275 u/s, 4.200 at 340
bhop 1 FOG  speed above 300 is cut to 240
bhop 2 FOG  310 -> 261.08 (friction + fuser2)
fuser2      1315.789429 on a jump, -10 per tick, zeroed in 1.31 s
second jump impulse x0.8792 -> 235.91 u/s, apex 34.78 u
```

## Appendix B. The files to read to understand the physics

In order of immersion:

1. `src/shared/movement/CollisionWorld.luau` -- sweep, clip, `PM_FlyMove`.
2. `src/shared/movement/GoldSrcMovement.luau` -- the movement arithmetic in units.
3. `src/shared/movement/GoldSrcPlayerMove.luau` -- the order of the step.
4. `tests/run_luau_tests.mjs`, the `Parkour` suite -- how it is checked.
5. `src/shared/config/MovementProfiles.luau` -- the cvars.
6. `src/client/movement/GoldSrcController.luau` -- the bridge into Roblox.
7. `src/shared/diagnostics/PlaceDump.luau` -- a snapshot of the whole place on one key; read it when it is unclear **what** is happening and there are no errors.

And the primary sources on physics, in reading order (`done` -- read and checked against the code, `todo` -- not yet):

1. done `kz-rush.ru/ru/page/kreedz-physics` -- "Kreedz Physics. Introduction": FPS as the engine tick, the "read the code, not the tutorials" methodology.
2. done `kz-rush.ru/en/page/strafe-physics` -- `PM_Accelerate`, `PM_AirAccelerate`, the 30 u/s cap, where strafe acceleration comes from. **The most important article of the cycle.**
3. done `kz-rush.ru/en/page/longjump-physics` -- the angle window, why the optimal `u` does not give the maximum distance.
4. done `kz-rush.ru/en/page/bhop-physics` -- FOG, `PM_PreventMegaBunnyJumping`, `fuser2`.
5. done `kz-rush.ru/en/page/kreedz-basics-part1` -- technique for the player: strafe, bhop on scroll, doubleduck, prestrafe into a jump onto a rock.
6. todo `kz-rush.ru/en/page/kreedz-tutorial` -- the old tutorial (Xtreme-Jumps); the articles say plainly that it contains errors, so read it **after** the cycle and with corrections in mind.
7. todo the articles in the cycle about **HighJump**, **slide physics**, **Edgebug/Jumpbug** and **PM_Duck** -- not read, not implemented.


---

## 4. Maps as data

This section used to be about the autobuilder: seven modules that turned a table of rooms into parts, checked the gaps and printed a report. **It is gone**, along with `MapKit`, `MapPlan`, `MapParts`, `MapReport` and three written maps.

There is one reason: you build the map yourself, in Studio, by hand. Code that built geometry could not answer "which room is this wall" better than the Explorer, and it cost a complete parallel format that had to be kept in sync with the real one.

**A map is now a folder in Workspace.** What has to be in it, and why exactly so, is section 4.1.4. What happens after entering it, and how time is counted, is 4.1.5. There is not one line of code that creates parts; that is checked by a test ("a module in maps/ creates no instances").

What replaced the autobuilder, one sentence per module:

| Module | Role |
|---|---|
| `maps/MapDefs` | reads Workspace and returns the list of maps: id, spawn, finish, zones |
| `maps/RunCore` | a pure run machine: splits by zone, finish, formatting |
| `services/MapService` | teleport: the chosen map to everyone, `R` to one player |
| `services/RunRecord` | accepts a finish, checks it is plausible, stores the best time |
| `client/services/Run` | the zone detector, the on-screen clock, the `R` key |
| `client/ui/TimerPanel` | draws what `RunCore` counted |
| `maps/Checkpoints` | a pure checkpoint machine: the stage, the banked clock, the respawn cost |
| `maps/Speedometer` | a pure reading: speed, peak, jumps, signed gain, chain, band |
| `client/services/Speed` | the fall test at 20 Hz, the respawn request, the HUD |
| `client/ui/RunHudPanel` | draws the speedometer and the rank line |

The timer and the splits are the new part, and they are checked offline: 10 invariants in `tests/run_luau_tests.mjs`, including "re-entering the same zone does not move the clock" and "a finished run does not continue". Those are the two bugs that would otherwise have been found only by reading numbers in Studio.

### 4.6 The main menu

The layout is the reference picture: a black page, the name centred at the top, the maps in two columns filled down each column, and `2020mods` with its image placeholder in the bottom-right corner. Nothing is outlined, nothing is boxed; the selection is a white slab with black text on it and everything else is white text at reduced opacity.

**One theme, not five.** Colours, the font, the title and row sizes, the column count and the footer sizes live in `src/shared/config/UiTheme.luau`, and both the menu and the settings panel paint through it. `paintRow` is the whole visual grammar: one white row with black text, the rest white at lower opacity. The brief was to keep exactly this style everywhere, and a style copied into five widgets is five definitions of it.

**The name is longer than the old one.** "PARKOUR TEST PLACE" at 72 pt is close to the width of a 1280 px window, so the label scales to fit and a `UITextSizeConstraint` keeps the ceiling at the theme size: a wide screen gets the large title from the reference, a narrow one gets the whole name.

The first version of the menu was a card layout: modes on the left, a scrolling map list on the right, an action panel below. That is a website layout, not the front door of a game; it was thrown out entirely.

Keyboard control remains (up/down, `Enter`), but it is a convenience rather than the only path: the mouse in the menu is free.

**The order that matters -- and that is now expressed as a dependency.** The deploy callback used to close the menu and raise the HUD, but the HUD was declared **after** the menu, so the closure captured `nil` -- a local slot, not a future value. The HUD could not be raised by deploy: it was visible in the menu and vanished in game, exactly backwards. Now it is not a question of file position: `Hud` is a module, and `Menu` does not know it; both read `GameMode`, and the HUD's visibility is decided by the one module that owns it.

**And the same class of fault, for the settings panel.** `SettingsPanel` was registered before `UiConfig` in `init.client.luau`, so its factory call failed and the panel was never built -- RightShift opened nothing. A missing factory now warns instead of returning silently, and a structural check reads the registration order out of `init.client.luau` and fails when any widget is loaded before a module it requires. Verified by mutation: moving `UiConfig` to the end fails it with the widget and both line numbers.

### 4.65 The HUD, the scoreboard and the rest of the chrome

The in-game HUD has **no boxes**. A CS 1.6 HUD draws its numbers additively straight onto the
world -- health and armour at the bottom left, ammo at the bottom right, the round clock at
the top centre with a thin bar under it -- and it is readable over a bright sky because the
type is 24 px of flat ochre with a hard one-pixel dark shadow, not because there is a panel
behind it. The panels in this interface belong to *windows*: the scoreboard, the console, the
dialogs. An earlier pass put every readout in a filled box with an edge; that was the same
mistake as the grey sheet, one layer down.

Where each element went, by the reference's own layout table (base 640x480):

| element | anchor | content |
| --- | --- | --- |
| speed, peak | bottom-left, 22 px in | `SPEED 497` at 24 px ochre, `PEAK 512` at 13 px |
| jumps, gain, chain | bottom-right, 22 px in | three right-aligned rows, the count in ochre |
| rank line | below the speed, 11 px | `RANKED`, or the fall count in `RGB_REDISH` |
| run clock + bar | top centre | 22 px ochre, a 150 px track and an ochre fill |
| splits | under the bar, 11 px | one line per zone |
| weapon list | bottom-right, a window | five 12 px rows, the held one on the scheme's gold |
| crosshair | centre | four 2 px arms, the gap opening with speed |
| scoreboard | centred, `Tab` | 60% dark sheet, 1 px light rule, a red team heading, right-aligned columns |

**Every size on this page is a design pixel of a 640x480 screen, not a pixel of the monitor.**
`UiRegistry.canvas(gui)` returns a frame with a `UIScale` under it; the factor is
`min(width / 640, height / 480)` of the camera's viewport (`Vgui.scale`, never below 0.25) and
follows the window when it is resized. A widget builds on that frame and parents nothing to
its `ScreenGui`. On a wider or taller window the canvas is larger than 640x480 along one axis,
so the corners move apart and nothing is stretched.

The first play test with a HUD on screen was an 881x639 Studio viewport, and it showed what
sizing in monitor pixels with per-widget numbers does: the jump counter drawn over the last row
of the weapon list, a 330 px debug panel, and three windows whose "top bevel" was the whole
window. So:

* **`HudLayout` is the one table of where the game screen's boxes are** -- speed, jumps,
  weapon list, clock, debug panel, crosshair -- and of the rows inside them. The weapon list
  is stacked above the jump readout; the table is tested for overlap, the built GUIs are
  tested against each other (2.1, "Screen layout").
* **A window's bevel is `Vgui.edges(bevel)`**: four `UDim2` pairs that are a ring one bevel
  thick on a window of any size. `Vgui.bevel` returns pixel rectangles and is not to be used as
  fractions of a window.
* **The menu and the roster have a design size** (`MenuWidth` x `MenuHeight`,
  `RosterWidth` x `RosterHeight`) instead of a fraction of the screen, so their type and their
  frame grow together.
* **The clock shows the last four splits**, which is what its box holds; the controls page is
  one column, because its key names did not fit the second one.

Not checked offline, and to be looked at in Studio: that a `UIStroke` thickens with the
canvas, that the type is sharp at a fractional factor, and the real width of the top-bar
buttons (the model reserves 240x58 window pixels for them). The `SCREEN` section of the place
dump prints each ScreenGui's size and scale and every visible object's rectangle for this.

Known and not settled here: the weapon sprite (`GodlikeWeapon.Canvas.Viewmodel`) is placed
with its top-left corner at the bottom centre of the window, so it is entirely below the
window and is never drawn.

**The scoreboard is a window, and it is translucent.** Its body is `HudPanel` at
`HudPanelAlpha`, so the map stays visible through it, the way the reference's does. Rows are
12 px on a 17 px stride, the numbers are right-aligned in a block, and the local player's row
is the one gold row -- the same fact as "this is the selected map" in the menu.

**The settings and the game menu are the same window.** Both use `Vgui.titleBar`, both wear
the theme's body and one-pixel bevel, and both put their items in a column of bare type. The
active tab is marked with a gold `>` in the gutter and full-brightness text, not with a
pressed plaque, because that is the whole of the reference's vocabulary for it. Option values
are ochre and show `< value >` only on the selected row.

**Everything is small on purpose.** The theme's title is 13 px, a row is 12 px, the bevel is
one pixel and the HUD's biggest number is 24. A test asserts those ceilings, so a later
"readability" pass that doubles a size fails the suite instead of shipping.

### 4.7 Speed, jumps and checkpoints

The gameplay brief was "like Bhop Pro, but not cluttered", and the reference it names is a CS 1.6 KZ/bhop server: a speedometer, a jump count, splits, and a checkpoint that sends a fallen player back to the last stage instead of to the start. Nothing else -- no skins, no cases, no ranks to grind, no extra modes. That is the line the feature is drawn on, and it is why there are exactly four numbers on screen.

**The clock and the checkpoint are different things.** `RunCore` owns the zone splits and the finish; `Checkpoints` owns the stage a fall returns to and the clock that a respawn rewinds. They are both boxes in a map, and merging them would force every map author to put a zone at every checkpoint. They are counted separately, and the HUD shows both.

**Two pure modules, because both fail with a plausible number.** A checkpoint that keeps the clock running after a respawn shows a number that looks like a time; a speedometer whose peak follows the current speed shows a number that looks like a peak. 20 invariants in `tests/run_luau_tests.mjs` pin the rules that matter: progress moves forward only, so walking back over a marker keeps the stage earned; a respawn rewinds the clock to the stage and makes the run unranked; a jump's gain is signed, because a losing jump is the useful reading; a chain is consecutive take-offs, not jumps. Each module was mutated three ways and each mutation failed the suite.

**The fall is a position test, not `Touched`.** The body is one anchored part whose collisions the movement core resolves, and an earlier dump showed `colliding parts: 0` -- anything built on `Touched` would never fire. So `Speed` reads the root position at 20 Hz, takes the feet as the root minus half the hull, and compares against the stage's own `FloorY` and the map's `FallY`. The stage's floor, not the map's: a map that descends is legal, and a world-wide kill plane would call a player standing on a low stage "fallen".

**The respawn is authoritative, and it is committed after the server says yes.** The client asks through `GodlikeRestartAt`; `MapService` refuses a point outside the map's own folder; only an accepted answer rewinds the run and moves the controller. The first version rewound first, so a refused respawn left the player where they fell with their time already lost.

**A run that used a checkpoint is reported, not stored.** `RunRecord` prints the finish and does not write it into the same table as the clean runs. The flag rides as the fifth argument of the finish event, and a missing flag still records, so the two client versions need not ship together.

**A jump counter that resets is not a jump counter.** `JumpsThisAirborne` clears on the ground, which is correct for the oldbuttons gate and useless for a HUD: a perfect bhop chain reads 0, 1, 0, 1. The movement core now publishes `JumpsTotal`, monotonic for the life of a character, and `LandedTicksAgo`, which is what tells a bhop from a jump after a walk. The `LastJumpSpeedGain` field was found never written -- always zero -- and is now a real difference between two telemetry reads, computed by the speedometer's own rule.

**Every file parses, not only the pure ones.** The suites load the pure modules; `Speed`, the HUD and `MapService` were never loaded by anything, so a syntax error in them was invisible until Studio. One such error was written during this task: a multi-line `if ... else ... end` expression is not valid Luau. `tests/compile_all.mjs` now compiles all 61 files, and a structural check requires it to exist.

### 4.8 The game menu, the roster, and the keys

The keys were spread over five modules and had drifted: the settings were on Right Shift (a key nobody looks for), the map overlay was on the tilde, and the stock Roblox backpack and player list were both still on. The brief for this pass was one menu that holds the settings, the map information, the controls and the exit -- and a player list that actually says what people did.

**One page, five tabs, on the tilde.** `ui/GameMenu` draws `SETTINGS`, `MAP`, `CONTROLS`, `ABOUT` and `LEAVE TO MENU`; `services/GameMenuService` owns the key and the session decisions. The settings tab is the *same* `SettingsPanel` the modal on Right Shift used to be -- it now accepts a parent frame instead of always claiming a `ScreenGui`, so the tab is not a second copy of the rows. Nothing in the menu knows what a setting is.

**Right Shift is unbound, everywhere.** It was never chosen for the settings; it was the key that was free. A second key that opens the same values in a second frame is a screen that can be open twice in two states, so there is exactly one module that opens the page, and a structural check verifies it: `KeyCode.Backquote` appears once in the client, and `KeyCode.RightShift` appears in no executable line at all. The check strips comments before searching, because the files still narrate the old key on purpose.

**Tab is the roster, and the roster is a page.** `services/Roster` (server) answers one call with a row per player: name, session time, current map, finishes this session, and best time with the map it was set on. The local player's row also carries the run in progress -- stage, respawns, rank -- because the clock and the fall test live on the client, and the summary line says so. It is drawn as five columns with the local row as a white slab, the same grammar as a selected map. The stock `PlayerList` is off, and `services/CoreGui` turns off the backpack, chat, health bar and emote wheel with a retry loop, because `SetCoreGuiEnabled` throws while CoreGui is initialising.

**The tilde is not the automap's any more; N is.** The automap was on the tilde, and M was the first replacement -- but M already cycles the movement profile, which is in the movement core. Two screens on one key means one of them never opens, so the map overlay is on `N`.

**Weapons exist as a held slot, not as damage.** `config/WeaponSlots` is five slots with the knife first and fastest, `ui/WeaponPanel` draws each one from flat rectangles so there is no asset to 404, and `services/Loadout` binds the digits, bobs the sprite with real speed, and kicks it on a click. The speed cost is the point: the movement core has always read `weaponMaxSpeed` and nothing had ever written it, so holding the shotgun now actually slows you down -- `MovementSystem.SetWeaponMaxSpeed`.

**A key the menu lists must be a key something reads.** The controls tab is prose, and prose goes stale. The structural check reads the `{ "KEY", "ACTION" }` table out of `ui/GameMenu` and requires a matching listener somewhere in `src/client` for every entry -- which is why F3, F4, N, M, Tab and the digits are all still listed, and why a key that moves has to move in two places.

### 4.9 Remotes are declared, not created

Every `RemoteFunction` and `RemoteEvent` used to be built in a service's `Start`. That works and it was the wrong shape, for five reasons that all showed up in this project:

1. **A window between `.Parent` and `OnServerInvoke`.** The instance replicates when it is parented; a client can find and call it before the handler is attached, which raises `OnServerInvoke is not a valid member` *on the client*.
2. **For an event, that window is silent.** `FireServer` on a `RemoteEvent` with no listener succeeds and returns. A finish would be dropped with no error on either side.
3. **`FindFirstChild` cannot tell "not yet" from "never".** Both sides polled, and a poll is a number somebody chose: the settings load was sixty attempts at half a second, thirty seconds of retrying a thing that either works or the project was not synced.
4. **Delete-then-create.** Every `Start` began by destroying an existing remote of the same name, which is exactly the operation I broke a deploy with two commits ago and could not see.
5. **The interface existed only at runtime**, so `default.project.json` did not describe it and no check could compare the client's names with the server's.

The folder and its six instances are now declared in `default.project.json`; `shared/services/Remotes` is the typed accessor and the single list of names and kinds; services attach handlers and clear them on `Stop`, and never destroy the instances. The client `WaitForChild`s the folder once, so a wait means "the server has not started yet" rather than a guess.

Two things follow from it. A place that still has the old direct children of `ReplicatedStorage` is cleaned **once, by hand**: the migration that did it at boot was removed, because a delete path that exists forever to run once is worse than one instruction in `docs/place-setup.md`. And the structural check now fails on `Instance.new("RemoteFunction")` anywhere, on a name present in the project but missing from the module (or the wrong kind), and on a handler service that does not declare `Remotes`. Verified by mutation: putting `Instance.new` back into `Roster` fails both checks by name.

### 4.10 The place is configured by hand, and the document is checked

Section 4.9 ended with "an instance exists because it was declared". The rest of
what a place needs cannot be declared, because it is not an instance: geometry,
Lighting values, a `Workspace.Gravity`, a camera's zoom range. Those live in the
place and not in the repository, and that is a real gap -- a person following a
stale document builds a place the code disagrees with, and the failure appears
as "the menu lists no maps" or "I spawn next to the Spawnpoint, not on it".

So the setup is a file, `docs/place-setup.md`, and two things about it are
enforced by the structural check:

  * it must list every remote declared in `default.project.json`, or a
    hand-built place is missing one the client waits ten seconds for;
  * it must name every part `MapDefs` reads (`Spawnpoint`, `Endpoint`, `ZoneNN`,
    `CheckpointNN`), so the contract and the prose cannot drift apart.

Renaming a remote in the document fails the check by name.

**Corrections found while writing it.** Each one was the document disagreeing
with code that had moved, and the first two would have cost a play-test:

| The document said | What the code does | Resolution |
|---|---|---|
| create a collision group `Player` that collides with nothing | no code assigns any part to a group | instruction deleted. The body is anchored with `CanCollide = false`; the one part with `CanCollide = true` is an anchored hull the solver cannot move |
| keep `PlayerModule`, "it forwards input" | input is read from `UserInputService` directly; the camera writes `CameraType = Scriptable` every frame | keep it, but describe it as inert rather than load-bearing |
| the `Endpoint` must be "tall enough to walk into, not a flat plate" | `ZoneTest.onPlate` accepts the feet anywhere between the part's bottom and top | a plate flush with the floor works; one floating above the floor does not. The rule is "the box must cross the foot level", not "the box must be tall" |

The third is the one that matters: the wrong rule was in the document, the right
one in the test, so a builder following the document would have added a box they
did not need and never learned why.

**Two instances stopped existing at runtime** as part of this, both for the same
reason. `GodlikeRuntime` (a folder holding two physics attributes) is declared in
the project, so the Explorer shows it before any code runs. And
`__GodlikeWorldRoot` was deleted outright: it was an empty `Folder` in
Workspace whose only purpose was for the collision filter to skip its
descendants, and it had none -- a folder that exists to be skipped is a line of
code pretending to be an object.

# godlike

Roblox-плейс с двумя режимами на общей физике **Counter-Strike 1.6**: паркур (главный) и кампания в стиле DOOM.

Полное техническое задание — **[docs/TZ.md](docs/TZ.md)**. Оно единственное действующее; остальные документы в `docs/` устарели и удалены.

---

## Что внутри

| | **Паркур** | **Кампания** |
|---|---|---|
| Цель | пройти трассу на время | зачистить арену |
| Физика | CS 1.6 | та же |
| Bhop | по таймингу | авто |
| Рейтинг | да | нет |

Оба режима — это **один** порт `pm_shared.cpp` из ReGameDLL_CS, построчно. Единственная разница в движении — флаг `AutoBhop`.

## Физика в цифрах

```
масштаб      13.2 map units на студ
бег          250 u/s   = 18.94 студа/с
прыжок       268.33 u/s, апекс 45 u = 3.41 студа, 0.671 с в воздухе
разгон       0.1 с → 97.31 u/s, 0.6 с → 250 u/s
остановка    250 → 0 за 0.55 с
гравитация   800 u/s² = 60.61 студа/с²
ступенька    18 u = 1.364 студа
хулл         32×32×72 u стоя, 32×32×36 u в приседе
```

cvar'ы: `sv_accelerate 5`, `sv_airaccelerate 10`, `sv_friction 4`, `sv_stopspeed 75`, `sv_edgefriction 2`, `sv_maxspeed 320`, `sv_maxvelocity 2000`, `sv_stepsize 18`, `sv_bounce 1`, присед 0.4 с ×0.333.

## Три уровня физики

1. **`CollisionWorld.luau`** — свип выпуклого AABB, `PM_ClipVelocity`, `PM_FlyMove` (4 бампа, 5 плоскостей, флаги 0/1/2/3/4).
2. **`GoldSrcMovement.luau`** — арифметика в юнитах: `PM_Accelerate`, `PM_AirAccelerate`, `PM_Friction` (+ edge probe), `PM_Jump`, `PM_PreventMegaBunnyJumping`, стамина, присед, view offset.
3. **`GoldSrcPlayerMove.luau`** — весь порядок `PM_PlayerMove`: таймеры → categorize → присед → половинная гравитация → прыжок → трение/ускорение → `PM_WalkMove` (ступеньки) / `PM_AirMove` → приземление → кламп → eye offset.

Модули чистые: без `Instance`, без `game`, без `require`. Зависимости передаются через `init`, поэтому восьмишаговые сквозные сценарии гоняются офлайн в Node.

## Проверка

```bash
node tests/run_luau_tests.mjs        # компиляция + все наборы, включая Parkour
node tests/check_project_structure.mjs
stylua src/
```

Восемь сквозных сценариев (`Parkour`) — это ядро доверия к физике: разгон по контрольным точкам, остановка, апекс прыжка, гейт `oldbuttons`, ступенька 18 u против 24 u, тоннель 36 u, edge friction, перелёт всех гэпов арены.

**В Studio ещё не проверялось.** Блокирующие пункты — раздел 2.4 в ТЗ.

## Структура

```
src/shared/
  config/     ScaleConfig, MovementProfiles (cvar'ы), MovementConfig, Camera, Ui, Weapon, Enemy
  data/       оружие, враги, сложности, пикапы, игрок, уровни
  movement/   CollisionWorld, GoldSrcMovement, GoldSrcPlayerMove
  util/       MathUtil
src/server/
  config/     PhysicsRuntime (гравитация, шаг физики)
  gameplay/   PlaytimeTracker
  world/      TestArenaBuilder (размеры выводятся из активного профиля)
src/client/
  camera/     FirstPersonCameraController
  movement/   GoldSrcController, WorldCollisionAdapter, SinglePartBody, R6BodyCollider
  ui/         MovementDebugHud, Automap, CustomLeaderboard
```

Rojo: `src/shared` → `ReplicatedStorage.GodlikeShared`, `src/server` → `ServerScriptService.GodlikeServer`, `src/client` → `StarterPlayer.StarterCharacterScripts.GodlikeClient`.

## Управление

- `W A S D` — движение
- Мышь — обзор
- `Space` — прыжок (в паркуре отпустить, чтобы прыгнуть снова)
- `Ctrl` — присед
- `Tab` — таблица игроков
- `` ` `` — автомапа
- `F3` — отладочный HUD

## Ассеты

Только свои. Никаких моделей, текстур, звуков и названий Valve или id. «DOOM-стиль» в кампании — это темп и структура арен, а не чужие материалы.

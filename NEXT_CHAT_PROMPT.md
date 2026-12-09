# ПРОМПТ ДЛЯ НОВОГО ЧАТА — проект `2020mods/godlike`

> Скопируй всё, что ниже разделителя, как первое сообщение в новый чат.
> Это передача состояния, а не постановка задачи: задача идёт **последним блоком**.

---

## 0. Кто ты и как работать

Ты — инженер в существующем репозитории **`2020mods/godlike`** (публичный: <https://github.com/2020mods/godlike>). Не начинай проект с нуля: в репозитории 70 модулей Luau, ~6.8k строк тестов и 1344 структурных инварианта, и все они зелёные. Твоя работа — продолжать, не ломая.

**Как общаться.** Пользователь пишет по-русски — отвечай **по-русски**. Код, комментарии, документация, коммиты, названия файлов — **только по-английски**. В `src/` нет ни одной кириллической буквы, и это проверяется тестом.

**Как выглядит твой ответ.** Пользователь многократно требовал: объяснение **прямо в чате**, а не только файлом. Пиши таблицы, называй потери и компромиссы, говори, что проверено офлайн, а что требует Studio. Не отделывайся «готово» — объясняй, почему так.

**Чего он не терпит.** Халатности и выдумки. Один раз он отверг целый проход интерфейса словами «это даже не близко интерфейс кс 1.6», и был прав. Если сомневаешься — спроси (`ask_user`), но перед этим посмотри код и документы; половина вопросов снимается чтением `docs/TZ.md`.

---

## 1. Что это за продукт

**PARKOUR TEST PLACE** — место в Roblox с **настоящей** физикой Counter-Strike 1.6: KZ-игрок должен узнать по ощущению ускорение, трение на краю, тайминговый bhop и duck-jump. Плюс второй режим в духе DOOM, где стрельба своя, а движение — то же самое.

| | **Parkour** (главный) | **Campaign** (второй) |
|---|---|---|
| Что делаешь | проходишь трассы на время | зачищаешь арены от врагов |
| Физика | CS 1.6 | **та же** CS 1.6 |
| Разница в движении | bhop только по таймингу (отпусти пробел, потом прыгай) | AutoBhop (держишь пробел — прыгает сам) |
| Соревновательность | ранкед, лидерборды | не ранкед |
| Ассеты | свои | свои |

**Единственное** запланированное различие в движении между режимами — флаг `AutoBhop`. Всё остальное (скорости, ускорение, трение, гравитация, ducking, ступени, прыжок) идёт из одного набора cvar'ов, и это проверяется тестом `CSMovement`.

### Почему физика — это продукт, а не настройка

Если `sv_accelerate` не 5, если `sv_stopspeed` не 75, если прыжок не 268.3 u/s, если трение на краю не срезает скорость — паркурщик чувствует это за две секунды и уходит. Поэтому `pm_shared.cpp` из ReGameDLL_CS портирован **функция за функцией**, а не «настроен на глаз», и числа проверяются офлайн до третьего знака.

---

## 2. Железные правила (нарушение = откат)

Это не пожелания. Каждое выведено из конкретной аварии.

1. **Ноль сторонних ассетов.** Ни моделей, ни текстур, ни звуков, ни шрифтов, ни логотипов Valve, id или кого-либо ещё. Ни одной `rbxassetid://` в исходниках — проверяется тестом. Вся графика — процедурные прямоугольники в коде. Физика — это **поведение**, а не ассет: порядок операций и числа не защищены копирайтом, код портируется по функциям.
2. **Никаких «Counter-Strike», «DOOM», «Quake» в названии продукта.** Место называется `PARKOUR TEST PLACE`. Это имя закреплено тестом (`title.Text = "PARKOUR TEST PLACE"`).
3. **Ремоуты и всё объявляемое — не создавать в рантайме.** `GodlikeRemotes` живёт в `default.project.json`. Remote, созданный скриптом, существует между `.Parent` и `OnServerInvoke` и **молча роняет** вызовы клиента. Это была задача 17, и она закрыта.
4. **Только официальные Roblox API.** Гравитацию держит проект: `Workspace.Gravity = 60.61`, клиент сторожит её каждый кадр.
5. **Никаких оркестров «на глаз».** Числа физики берутся из первоисточника (KZ-Rush / ReGameDLL_CS / HLSDK), а не подбираются.
6. **Модули не `require`-ят соседей.** Зависимости объявляются в поле `Dependencies = { ... }`, менеджер их сортирует. `require(script.Parent.X)` — тот самый паттерн, который здесь выпилен.
7. **Каждый шаг работы заканчивается зелёными гейтами и коммитом.** Не «потом проверю».
8. **Не затенять stdlib.** `local table = Instance.new("Frame")` — запрещено (проверяется).
9. **Никаких backticks внутри `String.raw`-шаблонов в `.mjs`-тестах.** Это роняет парсер Node с невнятной ошибкой `Unexpected identifier`. В Luau-комментариях, которые попадают в шаблон, backticks тоже нельзя.
10. **Регулярки в `.mjs` должны быть литералами.** `new RegExp(...)` с конкатенацией ломается; используй `String.includes` или литерал.

---

## 3. Состояние репозитория (на момент передачи)

```
ветка      arena/11e84f24-doomlike
HEAD       282245f  "Put the interface sections back where the rest of chapter 4 is"
remote     origin/arena/11e84f24-doomlike == HEAD
дерево     чистое
```

Последние коммиты:

```
282245f  Put the interface sections back where the rest of chapter 4 is
8d135ef  Ignore the preview's index page too
1397bdb  Ignore the generated UI preview
3c124df  Redraw the interface as the GoldSrc window it actually is
db49776  Redraw the interface as GoldSrc VGUI          <- ОТВЕРГНУТ пользователем
1b18416  Map src/shared once, not three times
7b71946  Fix two client start failures, and map src/shared once
eb63c3c  Initial commit                                 <- база ветки
```

История PR: **#44, #45, #46 — все MERGED.** Открытых PR нет. Ветка одна, `main` — база.

### Гейты (все зелёные на `282245f`)

```bash
node tests/compile_all.mjs           # COMPILE_OK: 70 Luau files parse
node tests/run_luau_tests.mjs        # 97 [OK], ALL_TESTS_PASSED
node tests/check_project_structure.mjs  # Checked 1344 structural invariants. PROJECT_STRUCTURE_OK
```

**Важно про окружение.** `tests/compile_all.mjs` импортирует `luau-web` по **абсолютному пути** `/home/user/.local/luau-tools/node_modules/luau-web/src/index.js`. Эта папка **не персистится** между пересборками сандбокса. Если `ERR_MODULE_NOT_FOUND`:

```bash
mkdir -p /home/user/.local/luau-tools && cd /home/user/.local/luau-tools \
  && npm init -y >/dev/null && npm install luau-web@1.5.1 --silent
```

`stylua` не установлен, хотя `stylua.toml` в репозитории лежит (`column_width=100`, табы, `AutoPreferDouble`). Форматируй вручную под этот стиль.

**Ещё одна ловушка окружения.** После пересборки сандбокса локальный git иногда оказывается на `eb63c3c` с файлами как *untracked*, хотя remote-ветка содержит все коммиты. Перед работой проверь `git log --oneline -1` и `git status`; если дерево «грязное» — сравни `git diff --cached FETCH_HEAD` (после `git add -A`), убедись, что diff пустой, и сделай `git reset --hard FETCH_HEAD`. **Не начинай коммитить в таком состоянии**: получишь коммит с 79 файлами вместо 13.

---

## 4. Архитектура

### 4.1 Два скрипта на весь проект

`src/server/init.server.luau` и `src/client/init.client.luau` — оба крошечные: манифест модулей + один вызов инициализатора. Всё остальное — модули.

Каждый модуль объявляет себя:

```lua
local Camera = {
    Name = "Camera",
    Dependencies = { "Movement", "GameMode" },
}

function Camera.Init(self, manager) ... end   -- только проводка ссылок
function Camera.Start(self, manager) ... end  -- первое касание мира
function Camera.Debug(self, manager) return { ... } end

return Camera
```

**Ловушка, стоившая полдня:** менеджер вызывает функции как методы — `module.Init(module, manager)`, то есть **два** параметра. Объявленный как `function Camera.Init(manager)` модуль получит **себя** в `manager`, ничего не упадёт и тихо инициализируется в пустоту. Поэтому `register` проверяет арность через `debug.info` и **отказывает по имени**.

Менеджер гарантирует: `Init` в порядке зависимостей; все `Init` до любого `Start`; цикл репортится как цикл (`A -> B -> C -> A`); отсутствующая зависимость называет того, кто её ждал; один упавший `Init` не останавливает остальные; `Initializer.client()` идемпотентен.

Отладка — одна точка входа:

```lua
_G.GodlikeClient.graph()   -- все модули, зависимости, порядок init
_G.GodlikeClient.debug()   -- состояние каждого модуля с Debug()
_G.GodlikeClient.state()   -- фаза, число модулей, список падений
```

На сервере то же через `_G.GodlikeServer`.

### 4.2 Дерево

```
ReplicatedStorage/Shared                 <- src/shared  (один экземпляр на обе стороны)
  core/         ModuleManager, Initializer, Bootstrap, DebugMenu, GameMode, UiRegistry
  config/       ScaleConfig, MovementProfiles, MovementConfig, CameraConfig,
                UiConfig, WeaponConfig, EnemyConfig, UiTheme, Vgui, WeaponSlots
  data/         WeaponData, EnemyData, DifficultyData, PickupData, PlayerData,
                LevelData_MAP01, LevelData_MAP02
  maps/         MapDefs, RunCore, Checkpoints, Speedometer, ZoneTest
  movement/     CollisionWorld, GoldSrcMovement, GoldSrcPlayerMove
  services/     MapService, Remotes, Roster, RunRecord, PhysicsService,
                PlaytimeService, SettingsServer
  settings/     SettingsCore
  diagnostics/  ActionLog, PlaceDump
  util/         MathUtil

ServerScriptService/Server               <- src/server  (init.server.luau — единственный скрипт)

StarterPlayer/StarterPlayerScripts/Client <- src/client  (init.client.luau — единственный скрипт)
  core/         Diagnostics
  services/     Movement, Camera, Hud, MenuService, Overlays, Run, Speed,
                Loadout, GameMenuService, SettingsService, CoreGui
  camera/       CameraController
  movement/     MovementSystem, CollisionAdapter, CharacterBody, CharacterCollider
  ui/           Menu, GameMenu, SettingsPanel, DebugHudPanel, TimerPanel,
                RunHudPanel, LeaderboardPanel, Automap, WeaponPanel
```

**Почему клиент в `StarterPlayerScripts`.** Раньше он жил в `StarterCharacterScripts` — бутстрап перезапускался на каждом респавне и пересоздавал четыре GUI (`PlayerGui` рос `5 -> 9 -> 13`).

**Почему `src/shared` доступен обеим сторонам.** Одна копия модуля, а не серверная и клиентская. Модуль, который не может работать на обеих сторонах (трогает `Players`), есть только в серверном манифесте.

**Нет модулей, которые никто не запускает.** Проверка «каждый модуль достижим из инициализатора или `require`» бежит по всему `src`. Так были найдены десять таблиц в `data/` и `config/`, которые грузились в сервис и никогда не использовались.

### 4.3 Три слоя физики

1. **`CollisionWorld.luau`** — выпуклый AABB-свип, `PM_ClipVelocity`, `PM_FlyMove` (4 bump'а, 5 плоскостей, флаги 0/1/2/3/4).
2. **`GoldSrcMovement.luau`** — арифметика в юнитах: `PM_Accelerate`, `PM_AirAccelerate`, `PM_Friction` (+ edge probe), `PM_Jump`, `PM_PreventMegaBunnyJumping`, stamina, duck, view offset.
3. **`GoldSrcPlayerMove.luau`** — весь порядок `PM_PlayerMove`: таймеры -> categorize -> duck -> half gravity -> jump -> friction/acceleration -> `PM_WalkMove` (ступени) / `PM_AirMove` -> приземление -> clamp -> eye offset.

**Модули чистые:** ни `Instance`, ни `game`, ни `require`. Зависимости приходят через `init`. Поэтому восемь end-to-end сценариев бегут офлайн в Node.

---

## 5. Числа, которые надо помнить

```
scale        13.2 map units на stud
run          250 u/s  = 18.94 studs/s
jump         268.33 u/s, apex 45 u = 3.41 studs, 0.671 s в воздухе
gravity      800 u/s^2 = 60.61 studs/s^2
step         18 u = 1.364 studs
hull         32x32x72 u стоя, 32x32x36 u в приседе
tick         100 Hz, frametime 0.01 s
```

cvars: `sv_accelerate 5`, `sv_airaccelerate 10`, `sv_friction 4`, `sv_stopspeed 75`, `sv_edgefriction 2`, `sv_maxspeed 320`, `sv_maxvelocity 2000`, `sv_stepsize 18`, `sv_bounce 1`, duck 0.4 s x 0.333.

Проверенные точки:

```
acceleration 0.1 s ->  97.31 u/s
             0.2 s -> 169.40 u/s
             0.4 s -> 249.30 u/s
             0.6 s -> 250.00 u/s
stop         250 -> 0 за 0.55 s
friction     250 -> 240 u/s за тик (4%)
air          wishspd упирается в 30 u/s, accelspeed = 25 u/s при 250
strafe окно при 275 u/s: 83.74 < u < 92.61, оптимум 88.96
mouse        5.185 град/тик при 275 u/s, 4.200 при 340
bhop 1 FOG   скорость выше 300 срезается до 240
bhop 2 FOG   310 -> 261.08 (friction + fuser2); fuser2 1315.789429 -> 0 за 1.31 s
2-й прыжок   импульс x0.8792 -> 235.91 u/s, apex 34.78 u
```

---

## 6. Проверки

| Уровень | Чем | Что доказывает |
|---|---|---|
| Компиляция | `run_luau_tests.mjs`, шаг 1 + `compile_all.mjs` | каждый `.luau` под `src/` парсится |
| Юнит-тесты | `run_luau_tests.mjs` (25 наборов, 97 OK) | математика ядра, параметры профилей, данные, тема |
| E2E-сценарии | `Parkour` там же | весь `PM_PlayerMove` против синтетического мира |
| Структура | `check_project_structure.mjs` | дерево Rojo, отсутствие запрещённых зависимостей |
| Studio | руками | то, что офлайн не проверить (§2.4 в `docs/TZ.md`) |

**Восемь end-to-end сценариев `Parkour`** — главные тесты проекта. Они гоняют настоящий `GoldSrcPlayerMove.step` по миру из боксов, без Roblox:

1. разгон с нуля — 97.31 / 169.4 / 249.3 / 250.0 на 0.1 / 0.2 / 0.4 / 0.6 s;
2. отпустил клавишу на 250 — полный стоп за 0.55 s, не мгновенно;
3. прыжок на месте — apex 45 u (~46 из-за шага 10 ms), 0.67 s в воздухе;
4. держишь прыжок — ровно **один** прыжок за 200 шагов (гейт `oldbuttons`);
5. ступень 18 u — залезает на бегу; 24 u — стена;
6. duck в туннеле 36 u — пролезает; встать внутри нельзя;
7. трение на краю — скорость падает до того, как игрок покинул платформу;
8. каждый разрыв арены — перелетается со своей дистанции профиля.

**Полные наборы** (`run_luau_tests.mjs`): `MovementProfiles`, `CSMovement`, `ScaleConfig`, `MathUtil`, `WeaponData`, `EnemyData`, `DifficultyData`, `PickupData`, `PlayerData`, `LevelData`, `GoldSrcMovement`, `ActionLog`, `Parkour`, `DebugMenu`, `MapDefs`, `RunCore`, `ZoneTest`, `Checkpoints`, `Speedometer`, `WeaponSlots`, `SettingsCore`, `UiTheme`, `Vgui`, `ModuleManager`, `GameMode`.

---

## 7. Интерфейс: GoldSrc / CS 1.6 (сделано и принято)

Это самая свежая работа, и она была **переделана дважды**. Знай, что именно отвергли, чтобы не повторить.

### Что было отвергнуто

1. **Чёрно-белый минимализм** («белое на чёрном») — исходный дизайн. Отменён.
2. **«Серый VGUI-лист»**: светло-серая плита `96,96,96` на 86% × 88% экрана, заголовок 64 px `TextScaled`, строки 24 px, белый квадрат-заглушка в углу. Вердикт пользователя: **«это даже не близко интерфейс кс 1.6»**. Отвергнут целиком.

### Что правильно

Интерфейс CS 1.6 — это **маленькое тёмное оливковое окно** с типом 11–13 px. **У HUD вообще нет панелей**: числа рисуются аддитивно прямо по миру. Панели принадлежат *окнам* (scoreboard, консоль, диалоги).

Палитра взята из схем игры, а не из памяти:

| что | значение | откуда |
|---|---|---|
| тело окна | `62,70,55` | `ClientScheme.res` `WindowBG` |
| полоса заголовка | `76,88,68` | `TitleBG` |
| кнопки/табы | `90,106,80` | `ControlDarkBG` |
| основной текст | `216,222,211` | `BaseText` |
| вторичный | `160,170,149` | `DimBaseText` |
| выделение строки | `149,136,49` | `SelectionBG` |
| HUD-охра | `255,176,0` | `RGB_YELLOWISH` |
| урон/опасность | `255,16,16` | `RGB_REDISH` |
| консоль/чат | `255,180,30` | `con_color` |
| пункт меню | `216,200,120` → белый | `#D8C878` |
| рамка-фаска | `140,140,132` / `30,30,26` | светлая / тёмная грань |

Шрифты: `Font = "Tahoma"` (референс называет Trebuchet MS с Tahoma как фолбэком; Roblox не имеет ни Trebuchet, ни Verdana), `HudFont = "Code"` (моноширинный, замена битмап-цифр GoldSrc), `FontBold = "TahomaBold"`.

### Две ФУНКЦИИ раскраски, потому что два разных типа строк

- `UiTheme.paintItem(label, active)` — **пункт меню**: голый текст, охра, белый под курсором. **Никакой плашки.**
- `UiTheme.paintRow(label, slab, selected)` — **строка списка**: выбранная заливается золотом `SelectionBG`, текст становится почти чёрным.

### Метрики (закреплены тестом — удвоение размера роняет suite)

```
TitleSize 13   TitleBarHeight 16   BevelWidth 1   HeaderTextSize 11
RowHeight 17   RowSize 12          PanelRowHeight 17   PanelTextSize 12
TabHeight 16   TabColumnWidth 116  HudBigValueSize 24  HudTimerSize 22
HudMargin 22   MenuWidthFraction 0.54   MenuHeightFraction 0.70
```

### Экраны

- **`Menu`** — окно **328 px** шириной, высота считается из числа карт (`Vgui.windowHeight`, floor 132). Полоса заголовка 16 px с названием и квадратным `x`; строка `Server:   PARKOUR TEST PLACE`; волосяная линия; список карт с золотым выделением; подвал со статусом (охра, моно) и подсказкой клавиш.
- **`RunHudPanel`** — **без боксов**. `SPEED 497` 24 px охрой слева внизу, `PEAK` 13 px под ним; `JUMPS/GAIN/CHAIN` справа внизу; у каждого глифа `UIStroke` 1.5 px (`Contextual`), это и есть читаемость поверх неба.
- **`TimerPanel`** — 22 px охра сверху по центру + полоса 150 × 3 px с заливкой (`SetProgress`), доля считается от лучшего времени игрока на карте.
- **`WeaponPanel`** — окно 124 px справа внизу с пятью строками 12 px, зажатое оружие на золоте.
- **`LeaderboardPanel`** — scoreboard: тело `HudPanel` при `HudPanelAlpha` 0.45 (мир виден сквозь), 1 px светлая рамка, охряный титул с картой, **красный** заголовок команды со счётом игроков, охряные заголовки колонок, числа справа, строки 12 px на шаге 17, своя строка золотая.
- **`GameMenu` / `SettingsPanel`** — табы голым текстом с золотым `>` в желобе, значения охрой, `< value >` только на выбранной строке; заголовок `OPTIONS` 13 px на настоящей полосе.
- **`Automap`** — тёмная панель радара, стены охрой, пол зелёным `107,143,90`.
- **`DebugHudPanel` (F3)** — **не трогать**, пользователь явно сказал «оставить как есть».

### Вспомогательная арифметика (`src/shared/config/Vgui.luau`)

`outer`, `client`, `bevel`, `row`, `hudBox`, `corners`, `crosshair`, `titleBar`, `windowHeight`, `item`, `stackBox`. Всё возвращает эксклюзивные границы (`top <= y < bottom`), потому что два прямоугольника с общей гранью дают шов. Тесты ловят шов, который в скриншоте невидим.

### Превью

`ui-preview.html` + `index.html` — статический макет пяти экранов в реальных размерах, оба в `.gitignore`, **не в коммите**. Полезен, чтобы сверять новые правки глазами. Сервер: `python3 -m http.server 8123 --bind 0.0.0.0` из корня репозитория. Сам по себе он не персистится — если пропал, пересобери по константам из кода (см. §7 выше), а не по памяти.

---

## 8. Управление

```
W A S D      движение
Space        прыжок (в Parkour отпусти, чтобы прыгнуть снова)
Left Shift   walk (медленно)
Left Ctrl    duck  (+ Left Alt как второй вариант)
Mouse        обзор, ЛКМ огонь
1 – 5        слот оружия
R            рестарт рана с начала
TAB          ростер (scoreboard)
N            автомап
M            профиль движения
TILDE (~)    игровое меню
F3           debug-панель (оставить как есть)
F4           дамп места в Output
Left Alt     освободить курсор
```

---

## 9. Карты как данные

Карта — **папка в `Workspace`** с именем ровно `MAP00`…`MAP99`. Код не строит геометрию и не хранит координат: он читает папку и телепортирует игрока.

```
Workspace/
  MAP00/                  лобби: до захода и после финиша (Endpoint не нужен)
    Spawnpoint (Part)
  MAP01/
    Spawnpoint   (Part)   старт; верхняя поверхность — где стоит игрок
    Endpoint     (Part)   финиш; ноги должны быть между низом и верхом (±0.5)
    Zone01       (Part)   сплит; невидимая, CanCollide/CanTouch = false
    Zone02       (Part)
    Title        (StringValue или атрибут)   вместо имени папки
    Blurb        (StringValue или атрибут)   одна строка для вкладки MAP
```

Правила, каждое отражено в проверках: имя папки — ровно две цифры; `Spawnpoint` и `Endpoint` — **Part** и **прямо в папке**, не в Model; `ZoneNN` **не должны** иметь коллизию и touch (детектор смотрит, внутри ли корневая точка).

Сейчас в месте есть `MAP00` (lobby) и `MAP01` (entryway).

---

## 10. Документы

- **`docs/TZ.md`** — единственный живой документ (1386 строк). Разделы: продукт, проверки, физика (порт CS 1.6), архитектура, режимы, запреты, чего нет и почему, открытые задачи, приложения с числами и файлами. **Читай его перед крупной работой.**
- **`docs/place-setup.md`** — что делается руками в Studio: ремоуты (что создаёт Rojo и что нельзя дублировать), карты, освещение, переключатели сервисов.
- **`README.md`** — обзор, но **устарел в разделах Structure и Rojo**: он описывает старую схему (`GodlikeShared`, `GodlikeServer`, `StarterCharacterScripts`, `TestArenaBuilder`, `config/PhysicsRuntime`). Актуальная схема — §4.2 выше. Это известный долг.

---

## 11. Открытые задачи (в порядке приоритета, из `docs/TZ.md` §8)

1. **Повторить проверку в Studio.** Первый плейтест нашёл четыре падения до первого шага симуляции; после починки они **не перепроверены**. Важно не «запустилось ли», а пункты §2.4 по порядку.
2. **Таймер рана + чекпоинты** — существуют и проверены офлайн, но **не проверены в Studio**.
3. **Серверная часть:** HP/ammo/урон, результаты ранов, лидерборды на `OrderedDataStore`.
4. **Campaign:** враги, оружие, волны.
5. **Настоящие трассы** вместо тестовой арены.
6. Broadphase, если партов станет больше тысячи.
7. **Doubleduck** (duck на колесо вниз) — физика готова, нужна отдельная привязка.
8. **HighJump и slide physics** — прочитать следующие статьи цикла и реализовать.
9. **Edgebug / Jumpbug** — без них не воспроизводится диапазон выше 257.
10. **PM_Duck** — сверить наш `duckStep` с первоисточником так же, как сверялись остальные функции.

### Чего в проекте нет намеренно (это продуктовое изменение, а не баг)

`MovementMath.luau` (DOOM-интегратор), DOOM-ускорение (583 u/s), coyote time, jump buffer, `sv_maxvelocity 2000` как DOOM-потолок, raycast-шаг `_tryStepUp/_tryStepDown/_resolveWallSlides`, `MovementConfig` с десятками DOOM-полей (осталось 7 живых), `R6Geometry`-тесты, тело 32x32x56 для campaign (оба режима на hull 32x32x72).

---

## 12. Заметки по коду, которые сэкономят тебе день

- **`GoldSrcPlayerMove` пишет позицию и три компоненты скорости** из результата `step`. Roblox не интегрирует движение игрока. Тело — одна часть (`CharacterBody`), `CanCollide = false`, `Anchored`, потому что 6-частный R6 цепляется за любую ступень, а решатель при пересечении с геометрией выбрасывает вверх.
- **`Humanoid.EvaluateStateMachine = false`, `PlatformStand = true`, `WalkSpeed = 0`** — без этого решатель Roblox дерётся с нашим контроллером на 240 Гц.
- **Ориентация:** `gs = roblox + pi/2`.
- **Клиент не доверяет серверу в физике, сервер не доверяет клиенту в результатах.**
- **`MaxStepsPerFrame = 8`** ограничивает догоняющие шаги.
- **Тестовый харнесс** (`run_luau_tests.mjs`) — самописные моки `Instance`, `Vector3`, `CFrame`, `Color3`, `Enum.Font` (конечный список!), `Vector2`/`UDim2` через `__valueType`. `Enum.Font` замкнут намеренно: опечатка в имени шрифта должна возвращать `nil`, как в движке. Если добавляешь новый шрифт — добавь его в мок.
- **`PURE_MODULES`** в харнессе — список модулей, которые грузятся как глобалы. Новый чистый модуль надо туда добавить, иначе `attempt to index nil`.
- **Модули в suite доступны как глобалы**, не через `require`.
- **Сравнение `Vector2`/`UDim2`** — только по полям (`X`/`Y`, `XScale`/`XOffset`/…), `==` на таблицах даёт false.
- **`applyStrokeMode = Contextual`** — иначе `UIStroke` обводит текстовый бокс, а не глифы.
- **Поля, добавляемые в конструктор, надо объявлять в типе `Internal`**, иначе Luau ругается «unknown global» и порядок инициализации ломается (поле, прочитанное до присвоения, — `nil`).

---

## 13. Твой первый шаг в новом чате

1. Прочитай `docs/TZ.md` §1–§4 и `README.md`.
2. Прогони три гейта. Если `ERR_MODULE_NOT_FOUND` — поставь `luau-web` (см. §3).
3. Проверь `git log --oneline -1` и `git status`. Если git «переустановлен на базу» — выравнивай по remote (см. §3), **не коммить** 79 файлов.
4. Только после этого берись за задачу.

---

## ЗАДАЧА

<!-- Пользователь: вставь сюда, что нужно сделать. Ниже — заготовки, выбери одну или напиши своё. -->

**Вариант A — Studio-проверка физики (приоритет 1).**
Провести §2.4 из `docs/TZ.md` по порядку и починить найденное: запуск `MovementSystem`, сборка мира (`CollisionAdapter`), стойка на полу (конвенция «origin = центр хулла»), видимый присед (28 → 12), залезание на ступени без прыжка, прыжок ~3.4 studs. Отчёт: что проверено офлайн, что в Studio, что осталось.

**Вариант B — серверная часть (приоритет 3).**
HP/ammo/урон на сервере, результаты ранов в `OrderedDataStore` с версионированием, лидерборды, rate-limit на все ремоуты. Клиент только отображает. Ранкед/неранкед считается сервером по данным клиента, но проверяется.

**Вариант C — campaign (приоритет 4).**
Волны врагов на существующих `EnemyData`/`WeaponData`, стрельба через `WeaponPanel`, смерть/респавн. Движение — тот же CS-ядро с `AutoBhop = true`. Никаких сторонних ассетов: враги — процедурные прямоугольники, как оружие.

**Вариант D — довести интерфейс.**
Пользователь принял редизайн, но правки возможны: он держит `ui-preview.html` как эталон. Любая правка — **только** через `UiTheme`/`Vgui`, с тестом на новое правило, без «увеличения для читаемости» (тест на потолки размеров это поймает).

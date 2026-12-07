# Privateer

A modern reimplementation of **Wing Commander: Privateer** (Origin Systems, 1993) built
from the ground up in Zig with SDL3. The goal is a standalone, cross-platform game for
Windows 11 and macOS that reads the original game data files -- no DOSBox, no EA Store,
just the game as it was meant to be played.

The original was one of the first open-world space combat and trading games. You fly
your own ship through the Gemini Sector, trading commodities, taking on mercenary
missions, fighting pirates and Kilrathi, and unraveling a plot that spans dozens of
star systems. This project faithfully recreates that experience with enhanced graphics
(4x upscaled sprites), widescreen support, and a moddable, data-driven architecture.

## Tech Stack

- **Language:** Zig 0.17.1
- **Graphics/Input/Audio:** SDL3
- **Rendering:** 320x200 internal resolution upscaled via xBRZ/HQ4x to 1280x800+
- **Tooling:** Python 3.13 (offline asset analysis and extraction scripts)

## How to Play

1. **Supply the original game data:** Point `PRIVATEER_DATA` (or `privateer.json`) to your legally purchased copy of *Wing Commander: Privateer* (`GAME.bin` containing `PRIV.TRE` + `RF.TRE`, or legacy `GAME.DAT`). On Windows, the engine also auto-checks the default EA App install folder if no local image is found. See [SETUP.md](SETUP.md).
2. **Choose an Edition & Start a New Game:** Run `zig build run`. When both `PRIV.TRE` and `RF.TRE` are present, the launch-time **Edition Selector** lets you pick **Wing Commander: Privateer** (starts on **Achilles / Troy** in a Tarsus) or **Privateer: Righteous Fire** (starts on **Jolson** in a Centurion), playing that edition's opening movie (press `Esc`/click to skip). You can also launch directly with `--edition privateer` or `--edition rf` (`--rf`). On the title screen, click **New Game** (or press `N`) and register your pilot name and callsign on the **Quine 4000** terminal.
3. **Explore the Base:** Move the crosshair over the scene to highlight hotspots and left-click to move between rooms:
   - **Landing Pad:** Click your ship (**Launch**) to take off into space, or enter the **Main Concourse**.
   - **Main Concourse:** Central hub leading to the **Commodity Exchange** (buy low, sell high across different base types), **Mission Computer** (accept patrol, cargo, scout, and bounty contracts for credits), **Bar** (rumors and plot fixers), **Ship Dealer** (repair hull/armor, upgrade gear including the **Tractor Beam**, or buy a new ship), and **Merchants' Guild** (1,000 cr) / **Mercenaries' Guild** (5,000 cr) halls offering premium high-payout guild contracts once you join.
4. **Fly, Trade, Salvage, and Fight in Space:** Once launched, open the **Nav Map** (`N`) to pick a destination (base, nav point, or jump point), engage **Autopilot** (`A`) to travel between nav points, and activate your **Jump Drive** (`J`) inside jump points to reach neighboring systems. Destroyed ships drop 3D salvageable cargo pods you can pull into your hold with an installed **Tractor Beam** (`B`). Combat kills and completed contracts dynamically shift your live **Faction Standings** (viewable in the Quine 4000 PDA `F` Financial tab via Arrow keys), affecting NPC hostility and base docking fees (`LANDFEE.IFF`). Hail bases via **Comms** (`C`) to request landing clearance and dock.
5. **Follow the Story Campaign:** Both the 23-mission **Original Privateer** storyline (`S0`–`S7`: Sandoval → Tayla → Roman Lynch → Masterson → Lynn Murphy & Dr. Monkhouse → Taryn Cross → Sandra Goodin & Admiral Terrell, including the **Steltek Gun** milestone in Delta Prime) and the 26-mission **Righteous Fire** storyline (`S8`–`S14`: Tayla → Lynn Murphy → Sandra Goodin → Masterson → Sociologist Monte → Admiral Terrell → Mordecai Jones in Eden, including the **Boosted Steltek Gun**) are playable end-to-end. Open the **Quine 4000 PDA** (`Q` while landed) and select the **Missions** (`M`) tab at any time to see your next story fixer and base, or track active `[PLOT]` objectives and briefings loaded directly from `MISSIONS/S*.IFF`. Campaign progress persists automatically in `PSVG` save files.

### Controls & Keyboard Bindings

> **Note:** The tables below document the active keyboard and gamepad bindings in this engine (alongside classic *Wing Commander: Privateer* 1993 bindings where applicable).

#### Menus, Audio & System

| Key / Input | Action |
|---|---|
| `Mouse Move` + `Left Click` | Highlight and click base hotspots, terminals, and menus |
| `1` / `2` / `3` / `W` / `S` / `Up` / `Down` | **Edition Selector:** quick-select Privateer (`1`), Righteous Fire (`2`), or Exit (`3`/`Q`/`Esc`); `Enter`/`Space` to confirm |
| `N` / `L` / `O` / `Q` | **Title Screen:** **N**ew Game (`Enter`/`Space`), **L**oad Game (Quine 4000), **O**ptions, **Q**uit (`Esc`) |
| `Tab` / `Up` / `Down` / `Enter` | **Registration Terminal:** switch Name/Callsign fields, `Backspace` to edit, `Enter` to confirm, `Esc` to cancel |
| `Alt + O` | Open **in-game Options screen** (resolution scale, fullscreen, aspect ratio, SFX & Music volume sliders, saved to `privateer.json`) |
| `Alt + X` | **Quit game** (with confirmation dialog: `Y`/`Enter` confirm, `N`/`Esc` cancel) |
| `Q` / `Alt + S` / `F5` | Open **Quine 4000** PDA while landed (**Save**, **Load**, **Missions**, **Fin**, **Man**) |
| `Alt + L` / `F9` | Open **Quine 4000** directly in **Load Game** mode while landed |
| `Shift + S` | Toggle **all sound & music** mute (classic 1993 Toggle Sound) |
| `M` (landed) / `Ctrl + M` (flight) | Toggle **in-game music** mute |
| `Alt + M` | Toggle **sound effects (SFX)** mute (landed or in space flight) |
| `Esc` / `Space` / `Enter` | Skip intro movie, takeoff, or hyperspace jump animation; `Esc` closes current terminal/menu or returns to title |
| `Alt + Enter` | Toggle fullscreen |

#### Base Terminals, Quine 4000 PDA & Conversations

| Screen | Keys | Action |
|---|---|---|
| **Quine 4000 PDA** | `S` / `L` / `M` / `F` / `C` | Switch tabs: **S**ave, **L**oad, **M**issions (Campaign Log), **F**inancial & Faction Standings (Arrows toggle page), **C**argo Manifest |
| **Quine 4000 PDA** | `Up` / `Down` / `0`–`9` / `Enter` / `Del` | Select save slot, quick-pick slot `0`–`9`, confirm (`Enter`/`Space`), delete slot (`Del`/`Backspace`), `Left`/`Right` to browse missions, `Esc` to close |
| **Commodity Exchange** | `Up` / `Down` / `B` / `S` / `Enter` | Select commodity, switch **B**uy (`Right`) / **S**ell (`Left`), execute trade (`Enter`/`Space`), `Esc` to exit |
| **Mission Computer** | `Up` / `Down` / `Left` / `Right` / `A` | Browse mission offers, accept (`A`/`Enter`/`Space`), `Esc` to exit |
| **Ship Dealer Hangar** | `Up`(`W`) / `Down`(`X`) / `B` / `S` / `R` / `Tab`(`T`) | Browse gear, **B**uy, **S**ell, **R**epair, switch Hardware/Software (`Tab`/`T`), confirm (`Enter`/`Space`), `Esc` to exit |
| **Bar & NPC Conversations** | `Space` / `Enter` / `Y`(`1`) / `N`(`2`) | Advance dialogue (`Space`/`Enter`/Click), answer **Y**es (`Y`/`1`/`Enter`) or **N**o (`N`/`2`), `Esc` to exit |

#### Flight, Navigation & Nav Map

| Key | Action |
|---|---|
| `Arrow Keys` | Pitch up/down and yaw left/right |
| `+` / `=` / `Numpad +` | Increase throttle (accelerate) |
| `-` / `Numpad -` | Decrease throttle (decelerate) |
| `\` | Full throttle (maximum cruise speed) |
| `Backspace` | Full stop (zero throttle) |
| `Tab` (hold) | Afterburner (burst speed; drains fuel) |
| `N` | Open / close **Navigation Map** (inside Nav Map: `Q`/`S`/`Tab` toggle Quadrant/System view, `Space`/Arrows cycle targets, `A`/`Enter` engage Autopilot, `Esc`/`N` close) |
| `A` | Engage / disengage **Autopilot** toward the selected Nav point (automatically interrupts if hostiles are nearby) |
| `J` | Activate **Jump Drive** (within range of a Jump Point when Jump Drive is installed) |
| `L` | **Land / Dock** when near a Base nav point, or toggle/acquire **Target Lock** in open space (`Esc` cancels autopilot or docks in range) |

#### Weapons & Targeting

| Key | Action |
|---|---|
| `Spacebar` / `Enter` | Fire installed guns |
| `F` | Fire selected missile / torpedo |
| `G` | Toggle gun fire mode (**Full Volley** vs. **Alternating**) |
| `W` | Cycle loaded missile / torpedo type |
| `T` / `Shift + T` | Cycle targets forward / backward |
| `H` | Target nearest hostile |
| `I` | Toggle **ITTS** predictive lead targeting reticle |
| `B` | Toggle **Tractor Beam** (when installed) to pull floating cargo salvage pods into your hold |

#### Cockpit Views, MFDs & Pause

| Key | Action |
|---|---|
| `F1` / `F2` / `F3` / `F4` | Front / Left / Right / Rear cockpit views (authentic per-ship cockpits & radar/MFD layouts for Tarsus, Orion, Centurion, and Galaxy) |
| `F5` | **Top / Rear Turret** when a turret (`0x2A` Galaxy Top or `0x2C` Orion/Centurion Tail) is installed (arrows slew turret, `Space` fires twin turret guns); press `F5` again (or when no turret is installed) for **Chase** camera |
| `F6` | **Bottom Turret** when installed on a Galaxy (`0x2B`); press `F6` again (or when no bottom turret is installed) for **Tactical** camera |
| `F7` / `F8` | External cameras: **Target** (`F7`) and **Theater** (`F8`) (`F1` returns to front cockpit) |
| `V` | Right MFD: **Target VDU** (rotating 3D target view, shields/hull, speed & weapon bar) |
| `R` / `D` | Right MFD: **Damage Report VDU** (per-facing Front/Rear/Left/Right shield & armor bars) |
| `C` | Right MFD: **Comms VDU** (`1`: Request Landing Clearance, `2`: Taunt target, `3`: Hail patrol) |
| `M` | Right MFD (in flight): **Cargo Manifest & Mission Objectives VDU** |
| `O` | Cycle Right MFD modes (`Target` → `Damage` → `Comms` → `Weapons` → `Manifest` → `Off`) |
| `S` | Adjust **Shield Power Level** (`100%` → `75%` → `50%` → `25%` → `OFF`; lower shields boost weapon energy recharge) |
| `Alt + D` | **Self-Destruct** (press twice within 5 seconds to confirm detonation & rescue ejection) |
| `P` | Pause / resume space flight |

#### Gamepad / Joystick

| Control | Action |
|---|---|
| `Left Stick` | Pitch & Yaw |
| `Right Trigger` | Throttle |
| `Left Shoulder (LB)` | Afterburner |
| `Right Shoulder (RB)` | Fire Guns |
| `Face Buttons` | Fire Missile, Cycle Target, Autopilot, Nav Map |

## Project Status

Phase 0 through Phase 19 complete (only Phase 14.5 full manual playthrough verification remains). Highlights of the playable engine:
- **Full 3D space flight & combat**: authentic per-ship cockpits (`Tarsus`, `Orion`, `Centurion`, `Galaxy`) with per-ship radar/MFD layouts, playable `F5`/`F6` turret stations, 37-angle `BM3D` ship sprites, 16-angle `TARG` VDU wireframes, real 3D base/planet/station sprites (`AGRIC`, `PLEASURE`, `REFINE`, `ROIDBASE`, `DETROIT`, `CONST`, `OXFORD`, `PERRY`, `DERLCT`), animated 9-frame Jump Point wormholes (`APPEARNC/JUMP.IFF`), distant system suns/nebulas, tumbling cargo canisters, and interactive destructible asteroid belts & proximity minefields.
- **Full campaigns & economy**: Original 23-mission campaign + Righteous Fire 26-mission campaign (when `RF.TRE` is present), Merchants' & Mercenaries' Guilds, dynamic 6-faction reputation & docking fees, live Tractor Beam salvage, Ship Dealer upgrades/repairs, Quine 4000 PDA, and Options screen (`Alt + O`).
- **Intro cinematics & CLI tools**: Complete `FORM:MOVI` scene-graph renderer with multi-layer music/voice/SFX audio and paged Kitty-graphics sprite viewer CLI.
See the [Implementation Plan](docs/09-implementation-plan.md) for detailed progress.

## Project Layout

```
privateer/
├── build.zig                      # Zig build configuration (exe, engine module, test suites)
├── build.zig.zon                  # Zig package dependencies (SDL3)
├── privateer.json.example         # Example config file (copy to privateer.json and edit)
├── src/
│   ├── main.zig                   # Game executable entry point
│   ├── root.zig                   # Engine library root (exports all submodules)
│   ├── config.zig                 # Unified config system (paths + settings from privateer.json, env var, CLI args)
│   ├── sdl.zig                    # SDL3 initialization wrapper
│   ├── testing.zig                # Test helpers (fixture loader, binary assertions, BE readers)
│   ├── integration_tests.zig      # Integration tests against real game data
│   │
│   ├── formats/                   # Binary file format parsers (read original game data)
│   │   ├── iso9660.zig            # ISO 9660 CD image parser (reads GAME.DAT)
│   │   ├── tre.zig                # TRE archive reader (832-entry PRIV.TRE)
│   │   ├── iff.zig                # IFF chunk parser (FORM/CAT/LIST containers, leaf chunks)
│   │   ├── sprite.zig             # RLE sprite decoder (Origin's proprietary run-length encoding)
│   │   ├── shp.zig                # SHP shape/font file parser (offset table + RLE sprites)
│   │   ├── pak.zig                # PAK resource unpacker (two-level offset tables + resources)
│   │   ├── pal.zig                # PAL palette file parser (256-color VGA palettes)
│   │   ├── voc.zig                # VOC audio loader (Creative Voice File, 8-bit PCM)
│   │   ├── vpk.zig                # VPK/VPF voice pack decompressor (LZW-compressed VOC clips)
│   │   └── music.zig              # Music format loaders (ADL/GEN XMIDI, Standard MIDI)
│   │
│   ├── render/                    # Rendering pipeline & display
│   │   ├── framebuffer.zig        # Palette-based software renderer (320x200 indexed → RGBA → SDL texture)
│   │   ├── window.zig             # Window creation, game loop, fullscreen toggle (SDL3)
│   │   ├── upscale.zig            # Edge-aware pixel art upscaler (Scale2x/3x, 2x/3x/4x factors)
│   │   ├── viewport.zig           # Widescreen viewport (4:3 fit with pillarbox/letterbox, fill mode)
│   │   ├── text.zig               # Text rendering engine (SHP font loading, string rendering)
│   │   ├── render.zig             # Sprite rendering pipeline (palette-indexed → RGBA → PNG)
│   │   ├── scene_renderer.zig     # Scene renderer (PAK sprite backgrounds, compositing pipeline)
│   │   ├── png.zig                # Minimal PNG encoder (RGBA → PNG, uncompressed deflate)
│   │   └── kitty_graphics.zig     # Kitty graphics protocol encoder (raw RGBA f=32, cell sizing, Ghostty/Kitty/WezTerm/Konsole)
│   │
│   ├── game/                      # World data & game flow
│   │   ├── universe.zig           # Universe data loader (QUADRANT.IFF: quadrants, systems, coordinates, names)
│   │   ├── bases.zig              # Base registry loader (BASES.IFF: base names, types, indices)
│   │   ├── nav_graph.zig          # Navigation graph (TABLE.DAT: 69x69 system distance matrix)
│   │   ├── nav_map.zig            # Nav map display (sector map renderer, hit-testing, autopilot selection)
│   │   ├── scene.zig              # Scene data loader (GAMEFLOW.IFF room/scene navigation graph)
│   │   ├── game_state.zig         # Game state machine (state transitions, action handling, scene tracking)
│   │   ├── click_region.zig       # Click region system (EFCT action parser, hit-testing, scene transitions)
│   │   ├── room_assets.zig        # Room asset mapping (scene ID → OPTSHPS.PAK index, palette selection from OPTPALS.PAK)
│   │   └── midgame.zig            # Midgame animation sequences (landing/launch/jump/death from PAK data)
│   │
│   ├── movie/                     # Intro movie/cinematic system
│   │   ├── movie.zig              # FORM:MOVI movie script parser (intro cinematic IFF sequences)
│   │   ├── opening.zig            # Opening sequence playlist parser (GFMIDGAM.IFF + OPENING.PAK scene list)
│   │   ├── movie_text.zig         # Movie text overlay system (MIDTEXT.PAK string parser, centered text rendering)
│   │   ├── movie_renderer.zig     # Movie sprite renderer (ACTS command executor, PAK sprite compositing, delta framebuffer)
│   │   ├── movie_music.zig        # Movie music system (OPENING.GEN XMIDI loader, PCM rendering for intro cinematic music)
│   │   ├── movie_voice.zig       # Movie voice dialog (SPEECH/MID01 VOC loader, player/pirate voice clips for pirate encounter)
│   │   ├── movie_sfx.zig        # Movie sound effects (SOUNDFX.PAK nested VOC loader, COMBAT.DAT event mapping, SoundMixer playback)
│   │   └── movie_player.zig     # Movie player integration (scene sequencing, SPED timing, fade transitions, game state coordination)
│   │
│   ├── persistence/               # Save/load & serialization
│   │   ├── save_game.zig          # Save game serialization (binary format, round-trip encode/decode)
│   │   ├── save_slots.zig         # Save slot manager (10 slots, file I/O, metadata extraction, slot listing)
│   │   └── auto_save.zig          # Auto-save system (landing hook, dedicated autosave.sav file, load/delete)
│   │
│   ├── modding/                   # Mod support & hot-reload
│   │   ├── mod_loader.zig         # Mod file loader (priority override: mod dir files take precedence over TRE archive)
│   │   ├── config_overrides.zig   # Config override system (JSON balance tweaks: ship stats, trade-in, missile lifetime)
│   │   └── asset_watcher.zig      # Asset hot-reloading (polls mod dir for file changes, dev mode)
│   │
│   ├── settings.zig               # Settings re-export shim (delegates to config.zig)
│   │
│   ├── input/                     # Input handling
│   │   └── joystick.zig           # Joystick/gamepad support (SDL3 gamepad API, deadzone, axis mapping, button edge detection)
│   │
│   ├── ui/                        # UI screens
│   │   ├── options_menu.zig       # Options menu (resolution, fullscreen, viewport, volume controls)
│   │   └── quine_terminal.zig     # Quine 4000 terminal (new-game name/callsign registration, procedural UI)
│   │
│   ├── missions/                  # Mission system
│   │   ├── missions.zig           # Random mission generator (RNDM templates, base-type filtering, reward generation)
│   │   ├── mission_computer.zig   # Mission computer UI (browse/accept missions, active mission tracking, completion/abandonment)
│   │   ├── mission_tracker.zig    # Mission objective tracker (patrol/cargo/bounty/attack/defend/scout objectives, completion & failure detection)
│   │   ├── plot_missions.zig      # Plot mission scripting engine (FORM:MSSN parser: CAST/FLAG/PROG/PART/SCEN chunks, mission list)
│   │   ├── plot_series.zig        # Plot mission series catalog & validation (series S0-S7 grouping, structural verification)
│   │   └── campaign.zig           # Campaign story progression (Original S0-S7 & RF S8-S14 fixer scripts, IFF briefings, Steltek milestones, save sync)
│   │
│   ├── conversations/             # Conversation & dialogue system
│   │   ├── conversations.zig      # Conversation data loader (RUMR/INFO tables, PFC scripts, COMPTEXT, COMMTXT)
│   │   ├── conversation_ui.zig    # Conversation UI (dialogue state machine, text rendering, word wrapping, click-to-advance)
│   │   ├── conversation_audio.zig # Conversation audio (VPK→VOC→PCM pipeline, voice clip playback per dialogue line)
│   │   ├── bar_encounters.zig     # Bar/fixer encounter system (plot state tracking, fixer spawn logic, mission progression)
│   │   └── rumors.zig             # Rumors system (weighted category selection, base-type rumor tables, random conversation picker)
│   │
│   ├── economy/                   # Economy & trading systems
│   │   ├── commodities.zig        # Commodity system (COMODTYP.IFF: commodity types, base prices, price/availability modifiers)
│   │   ├── exchange.zig           # Commodity exchange (buy/sell transactions, credit validation, cargo space checks)
│   │   ├── ship_dealer.zig        # Ship dealer (SHIPSTUF.IFF: ship/equipment catalog, purchase/sell, hardpoint compatibility)
│   │   ├── landing_fees.zig       # Landing fees (LANDFEE.IFF: fee deduction on base landing)
│   │   └── reputation.zig         # Faction reputation (ATTITUDE.IFF: kill matrix, hostility thresholds, player standings)
│   │
│   ├── flight/                    # Real-time flight systems
│   │   ├── flight_physics.zig     # Space flight physics (thrust, rotation, velocity, speed capping, afterburner)
│   │   ├── autopilot.zig          # Autopilot system (nav point steering, arrival detection, hostile interruption)
│   │   └── jump_drive.zig         # Jump drive system (inter-system travel, adjacency validation, cooldown)
│   │
│   ├── cockpit/                   # Cockpit & HUD displays
│   │   ├── cockpit.zig            # Cockpit renderer (IFF/PAK loader, ship-specific cockpit frames, overlay)
│   │   ├── mfd.zig                # MFD system (CMFD/CHUD/DIAL parsers, gauge rendering, display mode cycling)
│   │   ├── radar.zig              # Radar display (top-down contact rendering, IFF faction coloring, yaw rotation)
│   │   ├── damage_display.zig     # Damage display (shield/armor status per facing, color-coded diagram renderer)
│   │   ├── targeting.zig          # Targeting system (nearest hostile selection, target cycling, ITTS lead indicator)
│   │   └── messages.zig           # In-flight message system (categorized message queue, timed expiration, HUD renderer)
│   │
│   ├── combat/                    # Combat systems
│   │   ├── weapons.zig            # Weapon system (gun/missile/torpedo data parsers, projectile creation & physics)
│   │   ├── projectiles.zig        # Projectile physics (pool management, movement, bounding-sphere collision detection)
│   │   ├── damage.zig             # Damage model (shield absorption, armor penetration, hit facing, ship destruction)
│   │   ├── ai.zig                 # AI flight behavior (state machine: patrol/attack/flee/escort, pursuit steering, engagement logic)
│   │   ├── spawning.zig           # NPC spawning system (faction-weighted spawn rules, ship pool, sector-based encounters)
│   │   ├── explosions.zig         # Explosion & debris system (EXPLTYPE/TRSHTYPE parsers, pool management, animated effects, destruction spawning)
│   │   └── tractor_cargo.zig      # Tractor beam & cargo system (floating cargo pools, tractor beam pull physics, cargo hold management)
│   │
│   ├── audio/                     # Audio playback system
│   │   ├── audio.zig              # SDL3 audio engine (device management, PCM stream playback, U8→S16 conversion)
│   │   ├── sound_effects.zig      # Sound effects system (waveform synthesis, sound bank, multi-channel mixer, event dispatch)
│   │   └── music_player.zig       # Music playback system (XMIDI decoder, PCM synthesis, looping player, game-state music machine)
│   │
│   └── cli/                       # Offline tools & asset pipelines
│       ├── extract.zig            # Asset extraction pipeline (GAME.DAT → directory tree)
│       ├── extract_cli.zig        # Asset extraction CLI entry point (privateer-extract)
│       ├── repack.zig             # Asset repacking pipeline (directory tree → GAME.DAT)
│       ├── repack_cli.zig         # Asset repacking CLI entry point (privateer-repack)
│       ├── sprite_viewer.zig      # Sprite viewer core (list, decode, format detection, palette resolution)
│       ├── sprite_cli.zig         # Sprite viewer CLI entry point (privateer-sprite)
│       ├── validate.zig           # Data validation pipeline (all parsers → error report)
│       ├── palette_viewer.zig     # Palette viewer (256-color grid → PNG swatch images)
│       └── macos_bundle.zig       # macOS .app bundle validator (structure checks, Info.plist validation)
│
├── macos/                         # macOS .app bundle support
│   ├── Info.plist                 # Application metadata (CFBundle keys, version, icon)
│   └── bundle.sh                  # Bundle creation script (native or universal binary)
├── tests/
│   ├── gen_fixtures.py            # Python script to generate binary test fixtures
│   └── fixtures/                  # Binary test data (ISO, TRE, IFF samples)
├── tools/                         # Python reverse-engineering scripts (analysis only)
└── docs/                          # Design documents and specs (see below)
```

### Build Commands

- `zig build` -- build the game executable and tools
- `zig build test` -- run all unit and integration tests
- `zig build run` -- build and run the game (starts at title screen)
- `zig build run -- --movie` -- build and run with intro movie (work in progress)
- `zig build extract -- --output <dir>` -- extract all game assets from GAME.DAT
- `zig build repack -- --input <dir> --output <GAME.DAT>` -- repack extracted/modded assets into a new GAME.DAT
- `zig build sprite -- list` -- list all sprite-containing files in GAME.DAT
- `zig build sprite -- view` -- dump ALL sprites from GAME.DAT inline (requires Ghostty, Kitty, WezTerm, or Konsole)
- `zig build sprite -- view --file <tre-path>` -- view sprites from a specific file inline or save as PNG
- `./macos/bundle.sh` -- create a macOS .app bundle (native architecture)
- `./macos/bundle.sh --universal` -- create a universal (x86_64 + aarch64) macOS .app bundle

## Documentation

All project documentation lives in the `docs/` directory:

| Document | Description |
|----------|-------------|
| [Game Overview](docs/01-game-overview.md) | What the game is, world structure, ships, economy, factions, and how the EA release is packaged |
| [Executable Analysis](docs/02-executable-analysis.md) | Reverse engineering of PRIV.EXE (loader) and PRCD.EXE (game binary) -- compiler, source files, game systems, rendering pipeline |
| [Data Formats](docs/03-data-formats.md) | Specifications for every file format: TRE archives, IFF chunks, PAK resources, VPK/VPF voice packs, VOC audio, SHP sprites, PAL palettes, RLE compression, FORM:MOVI cinematics |
| [Data Inventory](docs/04-data-inventory.md) | Complete inventory of all 832 game files across 14 directories with size breakdowns and descriptions |
| [Game Systems](docs/05-game-systems.md) | Architecture of the 11 major game systems: universe, ships, combat, AI, economy, missions, conversations, rendering, saves, movie/cinematics, audio |
| [Existing Work](docs/06-existing-work.md) | Community projects (Gemini Gold, Confederation), modding tools (wctools, Originator, HCl's tools), and key technical references |
| [Recommendations](docs/07-recommendations.md) | Language/framework evaluation and the rationale for choosing Zig + SDL3 |
| [Design Decisions](docs/08-design-decisions.md) | Locked-in decisions: 4x upscaling, original audio, widescreen, moddability, single-player, Righteous Fire deferred |
| [Implementation Plan](docs/09-implementation-plan.md) | 14-phase plan with checkboxes for progress tracking, ordered by priority, using red/green TDD methodology throughout |
| [Scene System Analysis](docs/10-scene-system-gaps.md) | PRCD.EXE reverse engineering results: scene ID → OPTSHPS.PAK mapping, sprite INFO → global PAK index for click regions, palette inheritance |
| [Movie Issues](docs/11-movie-issues.md) | Movie render pipeline (7-stage per-frame flow), known issues, reverse engineering findings, BFOR composition model, text rendering mystery |
| [Palette Mapping](docs/12-palette-mapping.md) | Complete palette-to-resource mapping: OPTPALS.PAK scene indices, embedded PAK palettes, MOVI palette system, standalone PAL files |

## Original Game Data

This project requires a copy of the original Wing Commander: Privateer game files
(specifically the `GAME.DAT` ISO image containing `PRIV.TRE`). The game engine we
are building is original work; the game data is not included in this repository.

Set the `PRIVATEER_DATA` environment variable to the directory containing `GAME.DAT`
to enable integration tests and run the game. See [SETUP.md](SETUP.md) for full
setup instructions.

## Tools

The `tools/` directory contains Python scripts used during the reverse engineering phase:

| Script | Purpose |
|--------|---------|
| `parse_tre.py` | Parse and list file entries from the PRIV.TRE archive |
| `full_analysis.py` | Categorize all game files by directory and extension |
| `tre_deep_parse.py` | Analyze TRE entry metadata format (offsets, sizes) |
| `tre_entries.py` | Extract all 832 TRE entries with spacing analysis |
| `find_file_data.py` | Locate actual file data within the TRE using offset hypothesis testing |
| `iff_analysis.py` | Parse IFF chunk structures and catalog all FORM/chunk types |
| `analyze_iff.py` | Deep recursive IFF chunk analysis with data extraction |
| `analyze_sectors.py` | Analyze SECTORS/ files from PRIV.TRE to understand universe data structures |
| `other_formats.py` | Analyze non-IFF formats (PAK, VPK, VPF, VOC, SHP, PAL, DAT) |
| `pak_diag.py` | Diagnose PAK file offset tables and resource layouts |
| `vpk_analysis.py` | Analyze VPK/VPF voice pack file structures and LZW compression |
| `exe_strings.py` | Extract and categorize meaningful strings from PRCD.EXE |
| `check_rf.py` | Check whether Righteous Fire expansion data is present |
| `analyze_cockpits.py` | Analyze cockpit IFF/PAK file structures from PRIV.TRE |
| `analyze_cockpit_shap.py` | Deep analysis of cockpit SHAP sprite format and TPLT layout data |
| `analyze_mfd.py` | Deep analysis of MFD chunks (CMFD, CHUD, DIAL) from cockpit IFF files |
| `analyze_weapons.py` | Deep analysis of weapon data files (GUNS.IFF, WEAPONS.IFF, BEAMTYPE.IFF, TORPTYPE.IFF) |
| `analyze_commodities.py` | Deep analysis of commodity data files (COMODTYP.IFF, LANDFEE.IFF, LIMITS.IFF) |
| `analyze_missions.py` | Deep analysis of plot mission IFF files (SCRP/PROG/FLAG/CAST/PART/SCEN chunks) |
| `analyze_conversations.py` | Deep analysis of conversation IFF files (RUMR/INFO tables, PFC scripts, COMPTEXT) |
| `analyze_combat_dat.py` | Analyze COMBAT.DAT event mapping and DATA/SOUND/ file catalog |
| `analyze_soundfx.py` | Deep analysis of SOUNDFX.PAK nested PAK structure and VOC sound resources |
| `analyze_soundfx2.py` | Inner PAK structure analysis showing 43 VOC sound clips |
| `analyze_movi.py` | Deep analysis of FORM:MOVI intro cinematic IFF files (FILE/FILD/SPRI/BFOR chunk formats) |
| `dump_movi.py` | Complete MOVI scene graph dump: all FILE slots, FILD records, SPRI records with types/params, BFOR composition commands for all 12 intro scenes |
| `find_quine.py` | Scan OPTSHPS.PAK for Quine 4000 background sprite: RLE decoder, palette rendering, PNG export for candidate fullscreen entries |

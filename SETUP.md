# Setup Guide

This guide explains how to configure the original *Wing Commander: Privateer* (and
*Righteous Fire*) game data for building, testing, and running the Privateer engine.

## Prerequisites

- **Zig 0.17.1** (or later)
- **Original game files**: A legally purchased copy of *Wing Commander: Privateer*
  containing either:
  - **`GAME.bin`** (EA App / GOG CD-ROM image containing both `PRIV.TRE` and `RF.TRE`
    for the *Righteous Fire* expansion — recommended), **or**
  - **`GAME.DAT`** (ISO 9660 image containing `PRIV.TRE`)

> **Copyright Note:** Never commit or distribute original EA game assets (`GAME.DAT`,
> `GAME.bin`, `PRIV.TRE`, `RF.TRE`, or extracted `.IFF`/`.PAK`/`.SHP`/`.VOC`/`.GEN`
> files). Players must supply their own copy of the game.

## 1. Locate Your Game Data

Point the engine to the directory containing `GAME.bin` or `GAME.DAT`. Common locations:

- **Windows (EA App / Origin):** `C:\Program Files\EA Games\Wing Commander Privateer\DATA`
  *(checked automatically on Windows if no local image or explicit path is configured)*
- **Windows / macOS / Linux (local):** copy `GAME.bin` or `GAME.DAT` into the repository
  root or a dedicated folder (e.g. `~/Games/privateer`)

The directory must contain `GAME.bin` or `GAME.DAT` directly (not nested inside a
subdirectory).

## 2. Configuration

The engine uses a single config file `privateer.json` in the working directory.
Copy the example and edit it with your game data path:

```bash
cp privateer.json.example privateer.json
```

The full set of options:

```json
{
  "data_dir": "/path/to/directory/containing/GAME.bin_or_GAME.DAT",
  "mod_dir": "mods",
  "output_dir": "output",
  "graphics": {
    "scale_factor": 4,
    "fullscreen": false,
    "viewport_mode": "fit_4_3"
  },
  "audio": {
    "sfx_volume": 1.0,
    "music_volume": 0.7
  },
  "input": {
    "joystick_deadzone": 0.15
  }
}
```

Only `data_dir` is required — all other fields have sensible defaults and can
be omitted. A minimal config is just:

```json
{
  "data_dir": "/path/to/directory/containing/GAME.bin_or_GAME.DAT"
}
```

### Configuration Precedence

Settings are resolved in this order (highest priority first):

1. **CLI arguments**: `--data-dir`, `--mod-dir`, `--output-dir`, `--edition`, `--rf`, `--movie`, `--no-movie`
2. **`PRIVATEER_DATA` environment variable**: overrides `data_dir` only
3. **`privateer.json`** config file
4. **Built-in defaults** (plus automatic check of the default EA App DATA folder on Windows)

### `PRIVATEER_DATA` Environment Variable

As an alternative to (or override for) `privateer.json`, you can set the
`PRIVATEER_DATA` environment variable. This is especially useful for integration
tests and CI where you don't want a config file checked in.

**bash / zsh (macOS, Linux, Git Bash on Windows):**
```bash
export PRIVATEER_DATA="/path/to/directory/containing/GAME.bin_or_GAME.DAT"
```

**PowerShell (Windows):**
```powershell
$env:PRIVATEER_DATA = "C:\Program Files\EA Games\Wing Commander Privateer\DATA"
```

To persist across sessions, add the export to `~/.bashrc` / `~/.zshrc` or set
it via System Properties > Environment Variables on Windows.

## 3. Build and Test

```bash
# Build the engine and CLI tools (outputs zig-out/bin/privateer)
zig build

# Run unit tests (and real-asset integration tests if GAME.DAT/GAME.bin is found)
zig build test

# Run all tests with an explicit game data directory
PRIVATEER_DATA=/path/to/data zig build test
```

If neither `PRIVATEER_DATA`, `privateer.json`, nor a local `GAME.DAT`/`GAME.bin` is
present, real-asset integration tests skip automatically while all unit tests still run.

## 4. Run the Game

```bash
# Launch with Edition Selector (when both PRIV.TRE and RF.TRE are in GAME.bin)
zig build run

# Launch directly into Original Privateer or Righteous Fire
zig build run -- --edition privateer
zig build run -- --edition rf
zig build run -- --rf

# Skip the opening movie and jump straight to the Title Screen
zig build run -- --no-movie

# Override game data directory on the command line
zig build run -- --data-dir /path/to/data
```

- **Saves & Auto-Save:** The **Quine 4000** PDA (`Q` / `Alt+S` / `F5` while landed, or `L` from the Title Screen) stores manual slots (`slot_0.sav`–`slot_9.sav`) and automatic landing saves (`autosave.sav`) in the `saves/` directory.
- **Audio:** Original XMIDI music (`.GEN`/`.ADL`), `SOUNDFX.PAK` VOC effects, and `VPK`/`VPF` NPC voice acting play automatically via SDL3 (`M` toggles music mute; `Alt+M` toggles SFX mute).
- **Controls:** See the **Controls & Keyboard Bindings** section in [README.md](README.md) for the complete up-to-date hotkey reference.

## 5. Offline Asset Tools (Optional)

### Extract Game Assets

The `privateer-extract` CLI tool extracts all files from `GAME.DAT` into a
directory tree for inspection or modding:

```bash
zig build extract -- --output ./extracted
```

If `data_dir` is not set in `privateer.json` or `PRIVATEER_DATA`, pass it explicitly:

```bash
zig build extract -- --data-dir /path/to/data --output ./extracted
```

This produces a directory tree mirroring the original TRE archive structure (`AIDS/`,
`APPEARNC/`, `COCKPITS/`, `CONV/`, `MIDGAMES/`, `MISSIONS/`, `OPTIONS/`, `SECTORS/`, `SOUND/`, etc.).

### Repack Modded Assets

After modifying extracted assets (sprites, data files, etc.), repack them into a
drop-in replacement `GAME.DAT`:

```bash
zig build repack -- --input ./extracted --output ./GAME_MODDED.DAT
```

### Inspect Sprites

List or preview sprites directly from the game archive (inline via Kitty graphics
protocol or exported as PNG):

```bash
zig build sprite -- list
zig build sprite -- view --file OPTIONS/OPTSHPS.PAK
```

//! Unified configuration system for Privateer.
//! Loads paths and user settings from a single `privateer.json` file.
//! Supports CLI arg overrides and the PRIVATEER_DATA environment variable.
//!
//! Precedence (highest to lowest):
//!   1. CLI arguments (--data-dir, --mod-dir, --output-dir)
//!   2. PRIVATEER_DATA environment variable (overrides data_dir only)
//!   3. privateer.json config file
//!   4. Built-in defaults

const std = @import("std");
const builtin = @import("builtin");
const viewport = @import("render/viewport.zig");
const upscale_mod = @import("render/upscale.zig");
const window_mod = @import("render/window.zig");
const joystick_mod = @import("input/joystick.zig");
const iso9660 = @import("formats/iso9660.zig");

/// Config file name.
pub const CONFIG_FILE = "privateer.json";

/// Default EA App / Origin installation DATA folder on Windows.
pub const EA_DEFAULT_WINDOWS_DATA_DIR = "C:\\Program Files\\EA Games\\Wing Commander Privateer\\DATA";

/// Playable game edition inside the ISO image (`PRIV.TRE` vs `RF.TRE`).
pub const GameEdition = enum {
    privateer,
    righteous_fire,

    pub fn treFilename(self: GameEdition) []const u8 {
        return switch (self) {
            .privateer => "PRIV.TRE",
            .righteous_fire => "RF.TRE",
        };
    }

    pub fn displayName(self: GameEdition) []const u8 {
        return switch (self) {
            .privateer => "Wing Commander: Privateer",
            .righteous_fire => "Privateer: Righteous Fire",
        };
    }

    /// Initial base room ID for a New Game (`INITCFG.PAK` = 0 Achilles, `INITRF.PAK` = 18 Jolson).
    pub fn startingBase(self: GameEdition) u8 {
        return switch (self) {
            .privateer => 0,
            .righteous_fire => 18,
        };
    }

    /// Initial ship ID for a New Game (`0` = Tarsus, `2` = Centurion).
    pub fn startingShipId(self: GameEdition) u16 {
        return switch (self) {
            .privateer => 0,
            .righteous_fire => 2,
        };
    }

    /// Initial credits for a New Game (`10000` in INITRF.PAK; matching engine default).
    pub fn startingCredits(self: GameEdition) i32 {
        return switch (self) {
            .privateer => 10000,
            .righteous_fire => 10000,
        };
    }

    /// Initial cargo capacity for the starter ship.
    pub fn startingCargoCapacity(self: GameEdition) u16 {
        return switch (self) {
            .privateer => 20, // Tarsus
            .righteous_fire => 50, // Centurion
        };
    }

    /// Parse a CLI edition name (`privateer`, `priv`, `rf`, `righteous-fire`, etc.).
    pub fn parseCli(name: []const u8) ?GameEdition {
        if (std.ascii.eqlIgnoreCase(name, "privateer") or
            std.ascii.eqlIgnoreCase(name, "priv") or
            std.ascii.eqlIgnoreCase(name, "original") or
            std.ascii.eqlIgnoreCase(name, "orig"))
        {
            return .privateer;
        }
        if (std.ascii.eqlIgnoreCase(name, "rf") or
            std.ascii.eqlIgnoreCase(name, "righteous-fire") or
            std.ascii.eqlIgnoreCase(name, "righteous_fire") or
            std.ascii.eqlIgnoreCase(name, "righteousfire"))
        {
            return .righteous_fire;
        }
        return null;
    }
};

/// Which game editions are present inside the loaded ISO image.
pub const AvailableEditions = struct {
    has_privateer: bool = false,
    has_righteous_fire: bool = false,

    pub fn hasBoth(self: AvailableEditions) bool {
        return self.has_privateer and self.has_righteous_fire;
    }

    pub fn singleEdition(self: AvailableEditions) ?GameEdition {
        if (self.has_privateer and !self.has_righteous_fire) return .privateer;
        if (self.has_righteous_fire and !self.has_privateer) return .righteous_fire;
        return null;
    }

    pub fn contains(self: AvailableEditions, ed: GameEdition) bool {
        return switch (ed) {
            .privateer => self.has_privateer,
            .righteous_fire => self.has_righteous_fire,
        };
    }
};

/// Probe an ISO 9660 image for `PRIV.TRE` and `RF.TRE`.
pub fn detectEditions(allocator: std.mem.Allocator, iso_data: []const u8, pvd: iso9660.PrimaryVolumeDescriptor) AvailableEditions {
    const has_priv = if (iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE")) |_| true else |_| false;
    const has_rf = if (iso9660.findFile(allocator, iso_data, pvd, "RF.TRE")) |_| true else |_| false;
    return .{
        .has_privateer = has_priv,
        .has_righteous_fire = has_rf,
    };
}

fn fileExists(io: std.Io, path: []const u8) bool {
    if (std.fs.path.isAbsolute(path)) {
        std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
        return true;
    }
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

/// Locate the game ISO image (`GAME.bin` preferred over `GAME.DAT`).
/// Search order:
///   1. `<data_dir>/GAME.bin`, `<data_dir>/GAME.DAT`
///   2. `./GAME.bin`, `./GAME.DAT` (if `data_dir` is not `.`)
///   3. On Windows: EA's default install folder (`C:\Program Files\EA Games\Wing Commander Privateer\DATA`)
/// Caller owns the returned path slice.
pub fn findGameIso(io: std.Io, allocator: std.mem.Allocator, data_dir: []const u8) ![]u8 {
    const filenames = [_][]const u8{ "GAME.bin", "GAME.DAT" };

    // 1. Configured data_dir
    for (filenames) |fname| {
        const candidate = try std.fs.path.join(allocator, &.{ data_dir, fname });
        if (fileExists(io, candidate)) return candidate;
        allocator.free(candidate);
    }

    // 2. Current working directory (if different from data_dir)
    if (!std.mem.eql(u8, data_dir, ".")) {
        for (filenames) |fname| {
            const candidate = try allocator.dupe(u8, fname);
            if (fileExists(io, candidate)) return candidate;
            allocator.free(candidate);
        }
    }

    // 3. Windows EA App default installation fallback
    if (builtin.os.tag == .windows) {
        for (filenames) |fname| {
            const candidate = try std.fs.path.join(allocator, &.{ EA_DEFAULT_WINDOWS_DATA_DIR, fname });
            if (fileExists(io, candidate)) return candidate;
            allocator.free(candidate);
        }
    }

    return error.FileNotFound;
}

/// Read an entire file from either a relative or absolute path.
pub fn readFileAuto(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        const file = try std.Io.Dir.openFileAbsolute(io, path, .{});
        defer file.close(io);
        const stat = try file.stat(io);
        const buf = try allocator.alloc(u8, @intCast(stat.size));
        errdefer allocator.free(buf);
        const n = try file.readPositionalAll(io, buf, 0);
        return buf[0..n];
    }
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
}

/// User-configurable settings (graphics, audio, input).
/// Kept flat for simplicity — the JSON file uses nested sections but the
/// struct is flat so consumers don't need deep field paths.
pub const Settings = struct {
    // Graphics
    scale_factor: upscale_mod.ScaleFactor,
    fullscreen: bool,
    viewport_mode: viewport.Mode,

    // Audio (0.0 = mute, 1.0 = full volume)
    sfx_volume: f32,
    music_volume: f32,

    // Input
    joystick_deadzone: f32,

    pub fn defaults() Settings {
        return .{
            .scale_factor = .x4,
            .fullscreen = false,
            .viewport_mode = .fit_4_3,
            .sfx_volume = 1.0,
            .music_volume = 0.7,
            .joystick_deadzone = joystick_mod.DEFAULT_DEADZONE,
        };
    }

    pub fn windowWidth(self: Settings) u32 {
        return window_mod.BASE_WIDTH * self.scale_factor.multiplier();
    }

    pub fn windowHeight(self: Settings) u32 {
        return window_mod.BASE_HEIGHT * self.scale_factor.multiplier();
    }

    /// Clamp volume and deadzone values to valid range [0.0, 1.0].
    pub fn sanitize(self: *Settings) void {
        self.sfx_volume = std.math.clamp(self.sfx_volume, 0.0, 1.0);
        self.music_volume = std.math.clamp(self.music_volume, 0.0, 1.0);
        self.joystick_deadzone = std.math.clamp(self.joystick_deadzone, 0.0, 1.0);
    }
};

/// Default path values.
const path_defaults = .{
    .data_dir = "data",
    .mod_dir = "mods",
    .output_dir = "output",
};

/// On macOS, detect if running inside a .app bundle and resolve the
/// Resources directory path.  Returns null when not in a bundle.
pub fn detectBundleResourcesDir(io: std.Io, allocator: std.mem.Allocator) ?[]const u8 {
    if (builtin.os.tag != .macos) return null;

    // The executable lives at Privateer.app/Contents/MacOS/privateer.
    // We need Privateer.app/Contents/Resources.
    const self_exe = std.process.executablePathAlloc(io, allocator) catch return null;
    defer allocator.free(self_exe);

    // Walk up: strip "privateer" -> Contents/MacOS, strip "MacOS" -> Contents
    const macos_dir = std.fs.path.dirname(self_exe) orelse return null;
    const contents_dir = std.fs.path.dirname(macos_dir) orelse return null;

    // Verify we're actually inside a bundle by checking the parent is *.app
    const app_dir = std.fs.path.dirname(contents_dir) orelse return null;
    const app_basename = std.fs.path.basename(app_dir);
    if (!std.mem.endsWith(u8, app_basename, ".app")) return null;

    const resources = std.fs.path.join(allocator, &.{ contents_dir, "Resources" }) catch return null;
    return resources;
}

/// Resolve data_dir for macOS bundles: if the default "data" path doesn't
/// exist but the bundle's Resources/data does, use the bundle path instead.
pub fn applyBundleOverride(io: std.Io, config: *Config) void {
    // Only override if data_dir is still the default
    if (!std.mem.eql(u8, config.data_dir, path_defaults.data_dir)) return;

    // Check if default data dir exists
    std.Io.Dir.cwd().access(io, config.data_dir, .{}) catch {
        // Default doesn't exist — try bundle Resources
        const resources_dir = detectBundleResourcesDir(io, config.allocator) orelse return;
        defer config.allocator.free(resources_dir);

        const bundle_data = std.fs.path.join(config.allocator, &.{ resources_dir, "data" }) catch return;

        std.Io.Dir.cwd().access(io, bundle_data, .{}) catch {
            config.allocator.free(bundle_data);
            return;
        };

        config.allocator.free(config.data_dir);
        config.data_dir = bundle_data;
    };
}

/// Full application configuration: paths + user settings.
pub const Config = struct {
    /// Path to the directory containing GAME.bin / GAME.DAT.
    data_dir: []const u8,
    /// Path to the mod directory for file overrides.
    mod_dir: []const u8,
    /// Path to the output directory for saves and extracted assets.
    output_dir: []const u8,
    /// Optional explicit game edition requested via CLI (`--edition` / `--rf`).
    edition: ?GameEdition = null,
    /// User-configurable settings.
    settings: Settings,

    allocator: std.mem.Allocator,

    pub fn deinit(self: *Config) void {
        self.allocator.free(self.data_dir);
        self.allocator.free(self.mod_dir);
        self.allocator.free(self.output_dir);
    }
};

/// Load configuration from a JSON file. Returns defaults if file doesn't exist.
pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Config {
    const content = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(1024 * 1024 + 1)) catch |err| switch (err) {
        error.FileNotFound => return Config{
            .data_dir = try allocator.dupe(u8, path_defaults.data_dir),
            .mod_dir = try allocator.dupe(u8, path_defaults.mod_dir),
            .output_dir = try allocator.dupe(u8, path_defaults.output_dir),
            .settings = Settings.defaults(),
            .allocator = allocator,
        },
        error.StreamTooLong => return error.ConfigTooLarge,
        else => |e| return e,
    };
    defer allocator.free(content);

    return parseJson(allocator, content);
}

/// Parse a JSON string into a Config.
pub fn parseJson(allocator: std.mem.Allocator, json_str: []const u8) !Config {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});
    defer parsed.deinit();

    const root = parsed.value;
    if (root != .object) return error.InvalidConfig;

    // Parse path fields
    const data_dir = if (root.object.get("data_dir")) |v| blk: {
        if (v != .string) return error.InvalidConfig;
        break :blk try allocator.dupe(u8, v.string);
    } else try allocator.dupe(u8, path_defaults.data_dir);

    const mod_dir = if (root.object.get("mod_dir")) |v| blk: {
        if (v != .string) return error.InvalidConfig;
        break :blk try allocator.dupe(u8, v.string);
    } else try allocator.dupe(u8, path_defaults.mod_dir);

    const output_dir = if (root.object.get("output_dir")) |v| blk: {
        if (v != .string) return error.InvalidConfig;
        break :blk try allocator.dupe(u8, v.string);
    } else try allocator.dupe(u8, path_defaults.output_dir);

    // Parse settings from nested sections
    var settings = Settings.defaults();

    if (root.object.get("graphics")) |g| {
        if (g == .object) {
            if (g.object.get("scale_factor")) |v| {
                if (v == .integer) {
                    const val: u8 = @intCast(std.math.clamp(v.integer, 2, 4));
                    settings.scale_factor = switch (val) {
                        2 => .x2,
                        3 => .x3,
                        else => .x4,
                    };
                }
            }
            if (g.object.get("fullscreen")) |v| {
                if (v == .bool) settings.fullscreen = v.bool;
            }
            if (g.object.get("viewport_mode")) |v| {
                if (v == .string) {
                    if (std.mem.eql(u8, v.string, "fill")) {
                        settings.viewport_mode = .fill;
                    } else if (std.mem.eql(u8, v.string, "fit_4_3")) {
                        settings.viewport_mode = .fit_4_3;
                    }
                }
            }
        }
    }

    if (root.object.get("audio")) |a| {
        if (a == .object) {
            if (a.object.get("sfx_volume")) |v| {
                if (v == .float) settings.sfx_volume = @floatCast(v.float);
                if (v == .integer) settings.sfx_volume = @floatFromInt(v.integer);
            }
            if (a.object.get("music_volume")) |v| {
                if (v == .float) settings.music_volume = @floatCast(v.float);
                if (v == .integer) settings.music_volume = @floatFromInt(v.integer);
            }
        }
    }

    if (root.object.get("input")) |i| {
        if (i == .object) {
            if (i.object.get("joystick_deadzone")) |v| {
                if (v == .float) settings.joystick_deadzone = @floatCast(v.float);
                if (v == .integer) settings.joystick_deadzone = @floatFromInt(v.integer);
            }
        }
    }

    settings.sanitize();

    return Config{
        .data_dir = data_dir,
        .mod_dir = mod_dir,
        .output_dir = output_dir,
        .settings = settings,
        .allocator = allocator,
    };
}

/// Serialize a Config to a JSON string.
/// Caller owns the returned slice.
fn writeJsonString(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (c < 0x20) {
                    try w.print("\\u{x:0>4}", .{c});
                } else {
                    try w.writeByte(c);
                }
            },
        }
    }
    try w.writeByte('"');
}

pub fn toJson(allocator: std.mem.Allocator, cfg: Config) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(allocator);
    errdefer aw.deinit();
    const w = &aw.writer;

    try w.writeAll("{\n  \"data_dir\": ");
    try writeJsonString(w, cfg.data_dir);
    try w.writeAll(",\n  \"mod_dir\": ");
    try writeJsonString(w, cfg.mod_dir);
    try w.writeAll(",\n  \"output_dir\": ");
    try writeJsonString(w, cfg.output_dir);
    try w.writeAll(",\n");

    // Graphics section
    try w.writeAll("  \"graphics\": {\n");
    try w.print("    \"scale_factor\": {d},\n", .{cfg.settings.scale_factor.multiplier()});
    try w.print("    \"fullscreen\": {s},\n", .{if (cfg.settings.fullscreen) "true" else "false"});
    try w.print("    \"viewport_mode\": \"{s}\"\n", .{switch (cfg.settings.viewport_mode) {
        .fill => "fill",
        .fit_4_3 => "fit_4_3",
    }});
    try w.writeAll("  },\n");

    // Audio section
    try w.writeAll("  \"audio\": {\n");
    try w.print("    \"sfx_volume\": {d:.2},\n", .{cfg.settings.sfx_volume});
    try w.print("    \"music_volume\": {d:.2}\n", .{cfg.settings.music_volume});
    try w.writeAll("  },\n");

    // Input section
    try w.writeAll("  \"input\": {\n");
    try w.print("    \"joystick_deadzone\": {d:.2}\n", .{cfg.settings.joystick_deadzone});
    try w.writeAll("  }\n");

    try w.writeAll("}");

    return aw.toOwnedSlice();
}

/// Save configuration to a file.
pub fn save(io: std.Io, allocator: std.mem.Allocator, cfg: Config, path: []const u8) !void {
    const json = try toJson(allocator, cfg);
    defer allocator.free(json);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = json });
}

/// Convert the NUL-terminated argv slices produced by `std.process.Args.toSlice`
/// into plain slices suitable for `applyArgs`.
/// The result is allocated with `allocator` (an arena at the call sites).
pub fn argSlices(allocator: std.mem.Allocator, argv: []const [:0]const u8) ![]const []const u8 {
    const out = try allocator.alloc([]const u8, argv.len);
    for (argv, out) |src, *dst| dst.* = src;
    return out;
}

/// Apply command-line overrides to an existing config.
/// Recognized flags: --data-dir, --mod-dir, --output-dir, --edition <privateer|rf>, --rf
pub fn applyArgs(config: *Config, args: []const []const u8) !void {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const flag = args[i];
        if (std.mem.eql(u8, flag, "--rf") or std.mem.eql(u8, flag, "--righteous-fire")) {
            config.edition = .righteous_fire;
            continue;
        }
        if (i + 1 >= args.len) break;
        const value = args[i + 1];

        if (std.mem.eql(u8, flag, "--data-dir")) {
            config.allocator.free(config.data_dir);
            config.data_dir = try config.allocator.dupe(u8, value);
            i += 1;
        } else if (std.mem.eql(u8, flag, "--mod-dir")) {
            config.allocator.free(config.mod_dir);
            config.mod_dir = try config.allocator.dupe(u8, value);
            i += 1;
        } else if (std.mem.eql(u8, flag, "--output-dir")) {
            config.allocator.free(config.output_dir);
            config.output_dir = try config.allocator.dupe(u8, value);
            i += 1;
        } else if (std.mem.eql(u8, flag, "--edition")) {
            if (GameEdition.parseCli(value)) |ed| {
                config.edition = ed;
            }
            i += 1;
        }
    }
}

/// Resolve configuration for CLI tools.
/// Loads config file → applies env var override → applies CLI arg overrides.
/// Caller owns the returned Config and must call deinit().
pub fn resolveForCli(
    io: std.Io,
    environ: std.process.Environ,
    allocator: std.mem.Allocator,
    cli_args: []const []const u8,
) !Config {
    var cfg = try load(io, allocator, CONFIG_FILE);
    errdefer cfg.deinit();
    applyEnvOverride(environ, &cfg) catch {};
    try applyArgs(&cfg, cli_args);
    return cfg;
}

/// Apply PRIVATEER_DATA environment variable override to data_dir.
/// Env var takes precedence over the config file value but not CLI args.
pub fn applyEnvOverride(environ: std.process.Environ, config: *Config) !void {
    const env_val = environ.getAlloc(config.allocator, "PRIVATEER_DATA") catch |err| switch (err) {
        error.EnvironmentVariableMissing => return,
        else => |e| return e,
    };
    config.allocator.free(config.data_dir);
    config.data_dir = env_val;
}

// --- Tests ---

const testing = std.testing;

test "parseJson loads all path fields" {
    const allocator = testing.allocator;
    const json =
        \\{
        \\  "data_dir": "/games/privateer",
        \\  "mod_dir": "/games/privateer/mods",
        \\  "output_dir": "/tmp/privateer-out"
        \\}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectEqualStrings("/games/privateer", cfg.data_dir);
    try testing.expectEqualStrings("/games/privateer/mods", cfg.mod_dir);
    try testing.expectEqualStrings("/tmp/privateer-out", cfg.output_dir);
}

test "parseJson uses defaults for missing fields" {
    const allocator = testing.allocator;
    var cfg = try parseJson(allocator, "{}");
    defer cfg.deinit();

    try testing.expectEqualStrings("data", cfg.data_dir);
    try testing.expectEqualStrings("mods", cfg.mod_dir);
    try testing.expectEqualStrings("output", cfg.output_dir);
}

test "parseJson with partial path fields uses defaults for rest" {
    const allocator = testing.allocator;
    const json =
        \\{"data_dir": "C:\\WC\\PRIV"}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectEqualStrings("C:\\WC\\PRIV", cfg.data_dir);
    try testing.expectEqualStrings("mods", cfg.mod_dir);
    try testing.expectEqualStrings("output", cfg.output_dir);
}

test "parseJson loads nested graphics settings" {
    const allocator = testing.allocator;
    const json =
        \\{
        \\  "graphics": {
        \\    "scale_factor": 3,
        \\    "fullscreen": true,
        \\    "viewport_mode": "fill"
        \\  }
        \\}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectEqual(upscale_mod.ScaleFactor.x3, cfg.settings.scale_factor);
    try testing.expect(cfg.settings.fullscreen);
    try testing.expectEqual(viewport.Mode.fill, cfg.settings.viewport_mode);
}

test "parseJson loads nested audio settings" {
    const allocator = testing.allocator;
    const json =
        \\{
        \\  "audio": {
        \\    "sfx_volume": 0.5,
        \\    "music_volume": 0.3
        \\  }
        \\}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectApproxEqAbs(@as(f32, 0.5), cfg.settings.sfx_volume, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.3), cfg.settings.music_volume, 0.01);
}

test "parseJson loads nested input settings" {
    const allocator = testing.allocator;
    const json =
        \\{
        \\  "input": {
        \\    "joystick_deadzone": 0.25
        \\  }
        \\}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectApproxEqAbs(@as(f32, 0.25), cfg.settings.joystick_deadzone, 0.01);
}

test "parseJson uses default settings when sections missing" {
    const allocator = testing.allocator;
    var cfg = try parseJson(allocator, "{}");
    defer cfg.deinit();

    const d = Settings.defaults();
    try testing.expectEqual(d.scale_factor, cfg.settings.scale_factor);
    try testing.expect(!cfg.settings.fullscreen);
    try testing.expectApproxEqAbs(d.sfx_volume, cfg.settings.sfx_volume, 0.01);
    try testing.expectApproxEqAbs(d.music_volume, cfg.settings.music_volume, 0.01);
    try testing.expectApproxEqAbs(d.joystick_deadzone, cfg.settings.joystick_deadzone, 0.01);
}

test "parseJson clamps out-of-range volume" {
    const allocator = testing.allocator;
    const json =
        \\{"audio": {"sfx_volume": 5.0, "music_volume": -2.0}}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectApproxEqAbs(@as(f32, 1.0), cfg.settings.sfx_volume, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), cfg.settings.music_volume, 0.001);
}

test "parseJson loads full config with all sections" {
    const allocator = testing.allocator;
    const json =
        \\{
        \\  "data_dir": "/opt/privateer",
        \\  "mod_dir": "my_mods",
        \\  "output_dir": "/tmp/out",
        \\  "graphics": {"scale_factor": 2, "fullscreen": true, "viewport_mode": "fill"},
        \\  "audio": {"sfx_volume": 0.8, "music_volume": 0.4},
        \\  "input": {"joystick_deadzone": 0.2}
        \\}
    ;
    var cfg = try parseJson(allocator, json);
    defer cfg.deinit();

    try testing.expectEqualStrings("/opt/privateer", cfg.data_dir);
    try testing.expectEqualStrings("my_mods", cfg.mod_dir);
    try testing.expectEqualStrings("/tmp/out", cfg.output_dir);
    try testing.expectEqual(upscale_mod.ScaleFactor.x2, cfg.settings.scale_factor);
    try testing.expect(cfg.settings.fullscreen);
    try testing.expectEqual(viewport.Mode.fill, cfg.settings.viewport_mode);
    try testing.expectApproxEqAbs(@as(f32, 0.8), cfg.settings.sfx_volume, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.4), cfg.settings.music_volume, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.2), cfg.settings.joystick_deadzone, 0.01);
}

test "parseJson rejects non-object root" {
    const allocator = testing.allocator;
    const result = parseJson(allocator, "\"just a string\"");
    try testing.expectError(error.InvalidConfig, result);
}

test "parseJson rejects non-string path field" {
    const allocator = testing.allocator;
    const json =
        \\{"data_dir": 42}
    ;
    const result = parseJson(allocator, json);
    try testing.expectError(error.InvalidConfig, result);
}

test "toJson produces valid nested JSON" {
    const allocator = testing.allocator;
    var cfg = try parseJson(allocator, "{}");
    defer cfg.deinit();

    const json = try toJson(allocator, cfg);
    defer allocator.free(json);

    // Top-level paths
    try testing.expect(std.mem.indexOf(u8, json, "\"data_dir\": \"data\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"mod_dir\": \"mods\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"output_dir\": \"output\"") != null);
    // Nested sections
    try testing.expect(std.mem.indexOf(u8, json, "\"graphics\":") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"scale_factor\": 4") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"audio\":") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"sfx_volume\": 1.00") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"input\":") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"joystick_deadzone\": 0.15") != null);
}

test "toJson round-trips through parseJson" {
    const allocator = testing.allocator;
    const json_in =
        \\{
        \\  "data_dir": "/my/data",
        \\  "mod_dir": "my_mods",
        \\  "output_dir": "/tmp/out",
        \\  "graphics": {"scale_factor": 3, "fullscreen": true, "viewport_mode": "fill"},
        \\  "audio": {"sfx_volume": 0.5, "music_volume": 0.3},
        \\  "input": {"joystick_deadzone": 0.25}
        \\}
    ;
    var original = try parseJson(allocator, json_in);
    defer original.deinit();

    const json_out = try toJson(allocator, original);
    defer allocator.free(json_out);

    var restored = try parseJson(allocator, json_out);
    defer restored.deinit();

    try testing.expectEqualStrings(original.data_dir, restored.data_dir);
    try testing.expectEqualStrings(original.mod_dir, restored.mod_dir);
    try testing.expectEqualStrings(original.output_dir, restored.output_dir);
    try testing.expectEqual(original.settings.scale_factor, restored.settings.scale_factor);
    try testing.expectEqual(original.settings.fullscreen, restored.settings.fullscreen);
    try testing.expectEqual(original.settings.viewport_mode, restored.settings.viewport_mode);
    try testing.expectApproxEqAbs(original.settings.sfx_volume, restored.settings.sfx_volume, 0.01);
    try testing.expectApproxEqAbs(original.settings.music_volume, restored.settings.music_volume, 0.01);
    try testing.expectApproxEqAbs(original.settings.joystick_deadzone, restored.settings.joystick_deadzone, 0.01);
}

test "load returns defaults when config file missing" {
    const allocator = testing.allocator;
    var cfg = try load(testing.io, allocator, "nonexistent_privateer_config.json");
    defer cfg.deinit();

    try testing.expectEqualStrings("data", cfg.data_dir);
    try testing.expectEqualStrings("mods", cfg.mod_dir);
    try testing.expectEqualStrings("output", cfg.output_dir);
    try testing.expectEqual(Settings.defaults().scale_factor, cfg.settings.scale_factor);
}

test "applyArgs overrides path values" {
    const allocator = testing.allocator;
    var cfg = try parseJson(allocator, "{}");
    defer cfg.deinit();

    const args = [_][]const u8{
        "--data-dir",   "D:\\GAMES\\PRIV",
        "--output-dir", "D:\\SAVES",
    };
    try applyArgs(&cfg, &args);

    try testing.expectEqualStrings("D:\\GAMES\\PRIV", cfg.data_dir);
    try testing.expectEqualStrings("mods", cfg.mod_dir); // unchanged
    try testing.expectEqualStrings("D:\\SAVES", cfg.output_dir);
}

test "Settings defaults returns expected values" {
    const s = Settings.defaults();
    try testing.expectEqual(upscale_mod.ScaleFactor.x4, s.scale_factor);
    try testing.expect(!s.fullscreen);
    try testing.expectEqual(viewport.Mode.fit_4_3, s.viewport_mode);
    try testing.expectApproxEqAbs(@as(f32, 1.0), s.sfx_volume, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.7), s.music_volume, 0.001);
    try testing.expectApproxEqAbs(joystick_mod.DEFAULT_DEADZONE, s.joystick_deadzone, 0.001);
}

test "Settings windowWidth and windowHeight compute correctly" {
    var s = Settings.defaults();

    s.scale_factor = .x2;
    try testing.expectEqual(@as(u32, 640), s.windowWidth());
    try testing.expectEqual(@as(u32, 400), s.windowHeight());

    s.scale_factor = .x3;
    try testing.expectEqual(@as(u32, 960), s.windowWidth());
    try testing.expectEqual(@as(u32, 600), s.windowHeight());

    s.scale_factor = .x4;
    try testing.expectEqual(@as(u32, 1280), s.windowWidth());
    try testing.expectEqual(@as(u32, 800), s.windowHeight());
}

test "detectBundleResourcesDir returns null on non-bundle path" {
    // When not running from a .app bundle, should return null (or on non-macOS).
    const allocator = testing.allocator;
    const result = detectBundleResourcesDir(testing.io, allocator);
    // In test context we're not inside a .app bundle, so expect null
    // (unless actually running tests from within a bundle, which is unlikely)
    if (result) |r| {
        // If we somehow got a result, it should at least end in "Resources"
        try testing.expect(std.mem.endsWith(u8, r, "Resources"));
        allocator.free(r);
    }
}

test "applyBundleOverride does not change non-default data_dir" {
    const allocator = testing.allocator;
    var cfg = Config{
        .data_dir = try allocator.dupe(u8, "/custom/path"),
        .mod_dir = try allocator.dupe(u8, "mods"),
        .output_dir = try allocator.dupe(u8, "output"),
        .settings = Settings.defaults(),
        .allocator = allocator,
    };
    defer cfg.deinit();

    applyBundleOverride(testing.io, &cfg);
    // Should remain unchanged since it's not the default
    try testing.expectEqualStrings("/custom/path", cfg.data_dir);
}

test "Settings sanitize clamps values" {
    var s = Settings.defaults();
    s.sfx_volume = 1.5;
    s.music_volume = -0.3;
    s.joystick_deadzone = 2.0;
    s.sanitize();
    try testing.expectApproxEqAbs(@as(f32, 1.0), s.sfx_volume, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), s.music_volume, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), s.joystick_deadzone, 0.001);
}

test "resolveForCli succeeds with no args" {
    const allocator = testing.allocator;
    var cfg = try resolveForCli(testing.io, .empty, allocator, &.{});
    defer cfg.deinit();

    // Should return a valid config (from file or defaults)
    try testing.expect(cfg.data_dir.len > 0);
    try testing.expect(cfg.mod_dir.len > 0);
    try testing.expect(cfg.output_dir.len > 0);
}

test "resolveForCli applies --data-dir from CLI args" {
    const allocator = testing.allocator;
    const args = [_][]const u8{ "--data-dir", "/custom/data" };
    var cfg = try resolveForCli(testing.io, .empty, allocator, &args);
    defer cfg.deinit();

    // CLI arg overrides config file / env var
    try testing.expectEqualStrings("/custom/data", cfg.data_dir);
}

test "resolveForCli applies multiple CLI overrides" {
    const allocator = testing.allocator;
    const args = [_][]const u8{ "--data-dir", "/my/data", "--output-dir", "/my/out" };
    var cfg = try resolveForCli(testing.io, .empty, allocator, &args);
    defer cfg.deinit();

    try testing.expectEqualStrings("/my/data", cfg.data_dir);
    try testing.expectEqualStrings("/my/out", cfg.output_dir);
    // mod_dir unchanged from config file / default
    try testing.expect(cfg.mod_dir.len > 0);
}

test "GameEdition CLI parsing and defaults" {
    try testing.expectEqual(@as(?GameEdition, .privateer), GameEdition.parseCli("privateer"));
    try testing.expectEqual(@as(?GameEdition, .privateer), GameEdition.parseCli("PRIV"));
    try testing.expectEqual(@as(?GameEdition, .righteous_fire), GameEdition.parseCli("rf"));
    try testing.expectEqual(@as(?GameEdition, .righteous_fire), GameEdition.parseCli("Righteous-Fire"));
    try testing.expectEqual(@as(?GameEdition, null), GameEdition.parseCli("unknown"));

    try testing.expectEqualStrings("PRIV.TRE", GameEdition.privateer.treFilename());
    try testing.expectEqualStrings("RF.TRE", GameEdition.righteous_fire.treFilename());
    try testing.expectEqual(@as(u8, 0), GameEdition.privateer.startingBase());
    try testing.expectEqual(@as(u8, 18), GameEdition.righteous_fire.startingBase());
    try testing.expectEqual(@as(u16, 0), GameEdition.privateer.startingShipId());
    try testing.expectEqual(@as(u16, 2), GameEdition.righteous_fire.startingShipId());
}

test "applyArgs supports --edition and --rf flags" {
    const allocator = testing.allocator;
    var cfg = try parseJson(allocator, "{}");
    defer cfg.deinit();
    try testing.expectEqual(@as(?GameEdition, null), cfg.edition);

    const rf_args = [_][]const u8{"--rf"};
    try applyArgs(&cfg, &rf_args);
    try testing.expectEqual(@as(?GameEdition, .righteous_fire), cfg.edition);

    const priv_args = [_][]const u8{ "--edition", "privateer" };
    try applyArgs(&cfg, &priv_args);
    try testing.expectEqual(@as(?GameEdition, .privateer), cfg.edition);
}

test "toJson properly escapes Windows backslashes and quotes in paths" {
    const allocator = testing.allocator;
    const cfg = Config{
        .data_dir = "C:\\Program Files\\EA Games\\Wing Commander \"Privateer\"\\DATA",
        .mod_dir = "D:\\mods\\my_mod",
        .output_dir = "Z:\\work\\privateer\\output",
        .settings = Settings.defaults(),
        .allocator = allocator,
    };

    const json = try toJson(allocator, cfg);
    defer allocator.free(json);

    var restored = try parseJson(allocator, json);
    defer restored.deinit();

    try testing.expectEqualStrings(cfg.data_dir, restored.data_dir);
    try testing.expectEqualStrings(cfg.mod_dir, restored.mod_dir);
    try testing.expectEqualStrings(cfg.output_dir, restored.output_dir);
}

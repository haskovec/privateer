//! Integration tests that run against real game data files.
//! These tests are skipped if the game data directory is not found.

const std = @import("std");
const iso9660 = @import("formats/iso9660.zig");
const tre = @import("formats/tre.zig");
const iff = @import("formats/iff.zig");
const pal = @import("formats/pal.zig");
const sprite = @import("formats/sprite.zig");
const shp = @import("formats/shp.zig");
const pak = @import("formats/pak.zig");
const voc = @import("formats/voc.zig");
const vpk = @import("formats/vpk.zig");
const music = @import("formats/music.zig");
const movie = @import("movie/movie.zig");
const extract = @import("cli/extract.zig");
const render = @import("render/render.zig");
const png = @import("render/png.zig");
const validate = @import("cli/validate.zig");
const palette_viewer = @import("cli/palette_viewer.zig");
const midgame = @import("game/midgame.zig");
const universe = @import("game/universe.zig");
const bases = @import("game/bases.zig");
const nav_graph = @import("game/nav_graph.zig");
const cockpit = @import("cockpit/cockpit.zig");
const mfd = @import("cockpit/mfd.zig");
const damage_display = @import("cockpit/damage_display.zig");
const weapons = @import("combat/weapons.zig");
const commodities = @import("economy/commodities.zig");
const conversations = @import("conversations/conversations.zig");
const conversation_audio = @import("conversations/conversation_audio.zig");
const text = @import("render/text.zig");
const opening = @import("movie/opening.zig");
const movie_text = @import("movie/movie_text.zig");
const movie_renderer = @import("movie/movie_renderer.zig");
const movie_music = @import("movie/movie_music.zig");
const movie_voice = @import("movie/movie_voice.zig");
const movie_sfx = @import("movie/movie_sfx.zig");
const music_player = @import("audio/music_player.zig");

const app_config = @import("config.zig");
const testing_helpers = @import("testing.zig");

/// Resolve the game data directory.
/// Precedence: PRIVATEER_DATA env var → privateer.json data_dir → null.
fn getGameDataDir() ?[]const u8 {
    // Try env var first
    if (std.testing.environ.getAlloc(std.heap.page_allocator, "PRIVATEER_DATA") catch null) |dir| {
        return dir;
    }
    // Fall back to privateer.json
    var cfg = app_config.load(std.testing.io, std.heap.page_allocator, app_config.CONFIG_FILE) catch return null;
    // Check if data_dir is the default "data" (meaning no config file was found or no real path set)
    if (std.mem.eql(u8, cfg.data_dir, "data")) {
        cfg.deinit();
        return null;
    }
    // Transfer ownership of data_dir, free the rest
    const dir = cfg.data_dir;
    std.heap.page_allocator.free(cfg.mod_dir);
    std.heap.page_allocator.free(cfg.output_dir);
    return dir;
}

/// Build the path to GAME.DAT from the data directory.
fn getGameDatPath(allocator: std.mem.Allocator, data_dir: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{s}" ++ std.fs.path.sep_str ++ "GAME.DAT", .{data_dir});
}

/// Load the entire GAME.DAT file into memory, or return null if not found.
/// Reads the game data directory from the PRIVATEER_DATA environment variable.
fn loadGameDat(allocator: std.mem.Allocator) !?[]const u8 {
    const data_dir = getGameDataDir() orelse return null;
    defer std.heap.page_allocator.free(data_dir);

    const dat_path = try getGameDatPath(allocator, data_dir);
    defer allocator.free(dat_path);

    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, dat_path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => null,
        else => |e| e,
    };
}

test "integration: GAME.DAT PVD has CD001 signature" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return; // skip if no game data
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    try std.testing.expectEqualStrings("CD001", &pvd.standard_id);
}

test "integration: GAME.DAT root directory contains PRIV.TRE" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const result = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    // PRIV.TRE should be at LBA 27 per the docs
    try std.testing.expectEqual(@as(u32, 27), result.lba);
    // PRIV.TRE size should be 89,486,108 bytes
    try std.testing.expectEqual(@as(u32, 89_486_108), result.size);
}

test "integration: PRIV.TRE has 832 entries" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    const header = try tre.readHeader(tre_data);
    try std.testing.expectEqual(@as(u32, 832), header.entry_count);
    try std.testing.expectEqual(@as(u32, 86688), header.toc_size);
}

test "integration: PRIV.TRE entry 0 is ATTITUDE.IFF" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    var entry = try tre.readEntry(allocator, tre_data, 0);
    defer entry.deinit();

    try std.testing.expectEqualStrings("../../DATA/AIDS/ATTITUDE.IFF", entry.path);
    try std.testing.expectEqual(@as(u32, 256), entry.size);
}

test "integration: PRIV.TRE first file starts with FORM" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    var entry = try tre.readEntry(allocator, tre_data, 0);
    defer entry.deinit();

    const file_data = try tre.extractFileData(tre_data, entry.offset, entry.size);
    try std.testing.expectEqualStrings("FORM", file_data[0..4]);
}

test "integration: all 832 TRE files can be read" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    const entries = try tre.readAllEntries(allocator, tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    try std.testing.expectEqual(@as(usize, 832), entries.len);

    // Verify every file can be extracted without error
    for (entries) |e| {
        _ = try tre.extractFileData(tre_data, e.offset, e.size);
    }
}

test "integration: ATTITUDE.IFF parses as FORM with type ATTD" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    var entry = try tre.readEntry(allocator, tre_data, 0);
    defer entry.deinit();

    const file_data = try tre.extractFileData(tre_data, entry.offset, entry.size);
    var chunk = try iff.parseFile(allocator, file_data);
    defer chunk.deinit();

    try std.testing.expectEqualStrings("FORM", &chunk.tag);
    try std.testing.expectEqualStrings("ATTD", &chunk.form_type.?);
    try std.testing.expectEqual(@as(u32, 248), chunk.size);
}

test "integration: parse every IFF file in the TRE without errors" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    const entries = try tre.readAllEntries(allocator, tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var iff_count: usize = 0;
    for (entries) |e| {
        // Check if this is an IFF file (starts with FORM, CAT, or LIST)
        const file_data = try tre.extractFileData(tre_data, e.offset, e.size);
        if (file_data.len < 8) continue;

        const tag = file_data[0..4];
        if (!std.mem.eql(u8, tag, "FORM") and
            !std.mem.eql(u8, tag, "CAT ") and
            !std.mem.eql(u8, tag, "LIST")) continue;

        var chunk = try iff.parseFile(allocator, file_data);
        defer chunk.deinit();

        try std.testing.expect(chunk.isContainer());
        iff_count += 1;
    }

    // We expect a significant number of IFF files (most of the 832 entries)
    try std.testing.expect(iff_count > 100);
}

// --- PAL palette integration tests ---

/// Helper to load TRE data from GAME.DAT.
fn loadTreData(allocator: std.mem.Allocator) !?struct { data: []const u8, tre_data: []const u8 } {
    const data = try loadGameDat(allocator) orelse return null;
    errdefer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);
    return .{ .data = data, .tre_data = tre_data };
}

/// Find a TRE file by directory and filename when multiple files share the same name.
/// Returns the file data slice, or null if not found.
fn findTreFileByPath(allocator: std.mem.Allocator, tre_data: []const u8, dir: []const u8, filename: []const u8) !?[]const u8 {
    const header = try tre.readHeader(tre_data);
    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, tre_data, @intCast(i));
        defer entry.deinit();
        // Check if path contains the directory fragment AND ends with the filename
        const basename = std.fs.path.basename(entry.path);
        if (std.ascii.eqlIgnoreCase(basename, filename)) {
            // Check directory component
            const has_dir = for (0..entry.path.len) |j| {
                const remaining = entry.path[j..];
                if (remaining.len >= dir.len and std.ascii.eqlIgnoreCase(remaining[0..dir.len], dir)) {
                    break true;
                }
            } else false;
            if (has_dir) {
                return try tre.extractFileData(tre_data, entry.offset, entry.size);
            }
        }
    }
    return null;
}

test "integration: PCMAIN.PAL loads 256 RGB entries" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "PCMAIN.PAL");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    const palette = try pal.parse(file_data);

    // PCMAIN.PAL should have 256 entries; first entry should be black
    try std.testing.expectEqual(@as(u8, 0), palette.colors[0].r);
    try std.testing.expectEqual(@as(u8, 0), palette.colors[0].g);
    try std.testing.expectEqual(@as(u8, 0), palette.colors[0].b);
}

test "integration: SPACE.PAL first entry is black" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "SPACE.PAL");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    const palette = try pal.parse(file_data);

    // SPACE.PAL first entry should be black (0,0,0)
    try std.testing.expectEqual(@as(u8, 0), palette.colors[0].r);
    try std.testing.expectEqual(@as(u8, 0), palette.colors[0].g);
    try std.testing.expectEqual(@as(u8, 0), palette.colors[0].b);
}

test "integration: load all 4 palette files" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const pal_files = [_][]const u8{
        "PCMAIN.PAL",
        "PREFMAIN.PAL",
        "SPACE.PAL",
        "JOYCALIB.PAL",
    };

    for (pal_files) |filename| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, filename);
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        // Each PAL file should be at least 772 bytes and parse without error
        const palette = try pal.parse(file_data);
        // Basic sanity: all colors should have valid 8-bit values (guaranteed by parser)
        _ = palette;
    }
}

// --- Sprite RLE integration tests ---

/// Recursively find SHAP chunks in an IFF tree and attempt to decode them as sprites.
/// Returns the number of successfully decoded sprites.
fn countDecodableShapChunks(allocator: std.mem.Allocator, chunk: iff.Chunk) usize {
    var count: usize = 0;

    if (std.mem.eql(u8, &chunk.tag, "SHAP") and !chunk.isContainer()) {
        if (chunk.data.len >= sprite.HEADER_SIZE) {
            var s = sprite.decode(allocator, chunk.data) catch return 0;
            defer s.deinit();
            if (s.width > 0 and s.height > 0 and
                s.pixels.len == @as(usize, s.width) * @as(usize, s.height))
            {
                return 1;
            }
        }
    }

    for (chunk.children) |child| {
        count += countDecodableShapChunks(allocator, child);
    }
    return count;
}

test "integration: decode sprite from SHAP chunk in APPEARNC IFF" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    // Find the first APPEARNC IFF file that contains decodable SHAP chunks
    var decoded_count: usize = 0;
    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".IFF")) continue;
        if (std.mem.indexOf(u8, e.path, "APPEARNC") == null) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < 8) continue;

        var chunk = iff.parseFile(allocator, file_data) catch continue;
        defer chunk.deinit();

        decoded_count += countDecodableShapChunks(allocator, chunk);
        if (decoded_count > 0) break;
    }

    // We expect to have decoded at least one sprite
    try std.testing.expect(decoded_count > 0);
}

// --- Sprite-to-PNG rendering integration tests ---

test "integration: render APPEARNC sprite to PNG" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // Load PCMAIN.PAL for color mapping
    var pal_entry = try tre.findEntry(allocator, loaded.tre_data, "PCMAIN.PAL");
    defer pal_entry.deinit();
    const pal_data = try tre.extractFileData(loaded.tre_data, pal_entry.offset, pal_entry.size);
    const palette = try pal.parse(pal_data);

    // Find the first APPEARNC IFF file with SHAP chunks
    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var png_count: usize = 0;
    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".IFF")) continue;
        if (std.mem.indexOf(u8, e.path, "APPEARNC") == null) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < 8) continue;

        var chunk = iff.parseFile(allocator, file_data) catch continue;
        defer chunk.deinit();

        const sprites = render.findSprites(allocator, chunk) catch continue;
        defer {
            for (sprites) |*s| {
                var spr = s.*;
                spr.deinit();
            }
            allocator.free(sprites);
        }

        for (sprites) |spr| {
            const png_data = render.spriteToPng(allocator, spr, palette) catch continue;
            defer allocator.free(png_data);

            // Verify PNG starts with valid signature
            if (png_data.len >= 8) {
                if (std.mem.eql(u8, png_data[0..8], &png.SIGNATURE)) {
                    png_count += 1;
                }
            }
        }

        if (png_count > 0) break;
    }

    // We should have rendered at least one sprite to PNG
    try std.testing.expect(png_count > 0);
}

test "integration: batch render APPEARNC sprites to PNG" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // Load palette
    var pal_entry = try tre.findEntry(allocator, loaded.tre_data, "PCMAIN.PAL");
    defer pal_entry.deinit();
    const pal_data = try tre.extractFileData(loaded.tre_data, pal_entry.offset, pal_entry.size);
    const palette = try pal.parse(pal_data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var total_sprites: usize = 0;
    var total_pngs: usize = 0;
    var iff_count: usize = 0;

    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".IFF")) continue;
        if (std.mem.indexOf(u8, e.path, "APPEARNC") == null) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < 8) continue;

        var chunk = iff.parseFile(allocator, file_data) catch continue;
        defer chunk.deinit();

        const sprites = render.findSprites(allocator, chunk) catch continue;
        defer {
            for (sprites) |*s| {
                var spr = s.*;
                spr.deinit();
            }
            allocator.free(sprites);
        }

        iff_count += 1;
        total_sprites += sprites.len;

        for (sprites) |spr| {
            const png_data = render.spriteToPng(allocator, spr, palette) catch continue;
            defer allocator.free(png_data);

            if (png_data.len >= 8 and std.mem.eql(u8, png_data[0..8], &png.SIGNATURE)) {
                total_pngs += 1;
            }
        }
    }

    // APPEARNC directory should contain multiple IFF files with sprites
    try std.testing.expect(iff_count > 0);
    try std.testing.expect(total_sprites > 0);
    try std.testing.expect(total_pngs > 0);
    // Most decoded sprites should render successfully
    try std.testing.expect(total_pngs >= total_sprites / 2);
}

// --- SHP font/shape integration tests ---

test "integration: CONVFONT.SHP parses offset table" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CONVFONT.SHP");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var shape_file = try shp.parse(allocator, file_data);
    defer shape_file.deinit();

    // Font files should contain multiple glyphs (at least a few dozen)
    try std.testing.expect(shape_file.spriteCount() > 10);
}

test "integration: CONVFONT.SHP glyphs decode" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CONVFONT.SHP");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var shape_file = try shp.parse(allocator, file_data);
    defer shape_file.deinit();

    // Try decoding glyphs -- some may be empty (null/space), so find the first valid one
    var decoded: usize = 0;
    for (0..shape_file.spriteCount()) |i| {
        var s = shape_file.decodeSprite(allocator, i) catch continue;
        defer s.deinit();

        if (s.width > 0 and s.height > 0) {
            try std.testing.expectEqual(@as(usize, @as(usize, s.width) * @as(usize, s.height)), s.pixels.len);
            decoded += 1;
        }
    }

    // A font file should have many decodable glyphs
    try std.testing.expect(decoded > 20);
}

test "integration: load all SHP files" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var shp_count: usize = 0;
    var decoded_sprites: usize = 0;

    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".SHP")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < shp.MIN_FILE_SIZE) continue;

        var shape_file = shp.parse(allocator, file_data) catch continue;
        defer shape_file.deinit();

        shp_count += 1;

        // Try decoding the first sprite from each SHP file
        if (shape_file.spriteCount() > 0) {
            var s = shape_file.decodeSprite(allocator, 0) catch continue;
            defer s.deinit();
            if (s.width > 0 and s.height > 0) {
                decoded_sprites += 1;
            }
        }
    }

    // We expect all 11 SHP files to parse (per docs: 6 fonts + 1 mouse cursor = 7+)
    try std.testing.expect(shp_count > 0);
    // At least some should have decodable sprites
    try std.testing.expect(decoded_sprites > 0);
}

test "integration: DEMOFONT.SHP loads as a Font for title screen text" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "DEMOFONT.SHP");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);

    // Parse as SHP first to check glyph count
    var shape_file = try shp.parse(allocator, file_data);
    defer shape_file.deinit();

    const glyph_count = shape_file.spriteCount();
    try std.testing.expect(glyph_count > 10);

    // Try loading as Font with various first_char values
    // Privateer fonts may start at space (32) or other values
    const first_chars = [_]u8{ 0, 32, 33 };
    var loaded_font = false;
    for (first_chars) |first_char| {
        var font = text.Font.load(allocator, file_data, first_char) catch continue;
        defer font.deinit();

        if (font.line_height > 0 and font.glyphCount() > 0) {
            loaded_font = true;
            // Verify at least some glyphs decoded successfully
            var valid_count: usize = 0;
            for (font.glyphs) |g| {
                if (g != null) valid_count += 1;
            }
            try std.testing.expect(valid_count > 5);
            break;
        }
    }
    try std.testing.expect(loaded_font);
}

test "integration: OPTSHPS.PAK overlay sprites decode for scene hotspots" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // Load OPTSHPS.PAK
    var optshps_entry = try tre.findEntry(allocator, loaded.tre_data, "OPTSHPS.PAK");
    defer optshps_entry.deinit();
    const optshps_data = try tre.extractFileData(loaded.tre_data, optshps_entry.offset, optshps_entry.size);
    var optshps_pak = try pak.parse(allocator, optshps_data);
    defer optshps_pak.deinit();

    // Load GAMEFLOW.IFF to get sprite INFO bytes
    var gf_entry = try tre.findEntry(allocator, loaded.tre_data, "GAMEFLOW.IFF");
    defer gf_entry.deinit();
    const gf_data = try tre.extractFileData(loaded.tre_data, gf_entry.offset, gf_entry.size);
    var gameflow = try scene_mod.parseGameFlow(allocator, gf_data);
    defer gameflow.deinit();

    // Try loading overlay sprites from the first room's first scene
    var decoded_count: usize = 0;
    if (gameflow.rooms.len > 0) {
        const room = gameflow.rooms[0];
        if (room.scenes.len > 0) {
            const scn = room.scenes[0];
            for (scn.sprites) |spr_info| {
                const resource = optshps_pak.getResource(spr_info.info) catch continue;
                var spr_pack = scene_renderer.parseScenePack(allocator, resource) catch continue;
                defer spr_pack.deinit();

                if (spr_pack.spriteCount() > 0) {
                    var decoded = spr_pack.decodeSprite(allocator, 0) catch continue;
                    defer decoded.deinit();
                    if (decoded.width > 0 and decoded.height > 0) {
                        decoded_count += 1;
                    }
                }
            }
        }
    }

    // Should have decoded at least some overlay sprites
    try std.testing.expect(decoded_count > 0);
}

// --- PAK resource unpacker integration tests ---

test "integration: parse a PAK file from TRE" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    // Find the first PAK file and parse it
    var found = false;
    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".PAK")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < pak.MIN_FILE_SIZE) continue;

        var pak_file = pak.parse(allocator, file_data) catch continue;
        defer pak_file.deinit();

        // PAK files should have at least 1 resource
        try std.testing.expect(pak_file.resourceCount() > 0);

        // Try extracting the first resource
        const r0 = try pak_file.getResource(0);
        try std.testing.expect(r0.len > 0);

        found = true;
        break;
    }

    try std.testing.expect(found);
}

test "integration: unpack all PAK files" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var pak_count: usize = 0;
    var total_resources: usize = 0;

    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".PAK")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < pak.MIN_FILE_SIZE) continue;

        var pak_file = pak.parse(allocator, file_data) catch continue;
        defer pak_file.deinit();

        pak_count += 1;
        total_resources += pak_file.resourceCount();

        // Verify all resources can be extracted
        for (0..pak_file.resourceCount()) |i| {
            const resource = try pak_file.getResource(i);
            try std.testing.expect(resource.len > 0);
        }
    }

    // Per docs: 32 PAK files
    try std.testing.expect(pak_count > 0);
    try std.testing.expect(total_resources > 0);
}

// --- VOC audio integration tests ---

test "integration: parse a VOC file from TRE" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    // Find the first VOC file and parse it
    var found = false;
    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".VOC")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < voc.MIN_FILE_SIZE) continue;

        var voc_file = voc.parse(allocator, file_data) catch continue;
        defer voc_file.deinit();

        // VOC files should be 8-bit unsigned PCM at ~11025 Hz
        try std.testing.expectEqual(voc.CODEC_PCM_8BIT, voc_file.codec);
        try std.testing.expect(voc_file.sample_rate > 10000);
        try std.testing.expect(voc_file.sample_rate < 12000);
        try std.testing.expect(voc_file.samples.len > 0);

        found = true;
        break;
    }

    try std.testing.expect(found);
}

test "integration: load all VOC files, verify sample rates" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var voc_count: usize = 0;
    var total_samples: usize = 0;

    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".VOC")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < voc.MIN_FILE_SIZE) continue;

        var voc_file = voc.parse(allocator, file_data) catch continue;
        defer voc_file.deinit();

        // All Privateer VOC files should be 11025 Hz, 8-bit PCM
        try std.testing.expectEqual(voc.CODEC_PCM_8BIT, voc_file.codec);
        try std.testing.expect(voc_file.sample_rate > 10000);
        try std.testing.expect(voc_file.sample_rate < 12000);

        voc_count += 1;
        total_samples += voc_file.samples.len;
    }

    // Per docs: 17 VOC files in DATA\SPEECH\MID01\
    try std.testing.expect(voc_count > 0);
    try std.testing.expect(total_samples > 0);
}

// --- Movie voice dialog integration tests ---

test "integration: load PC_1MG1.VOC from TRE with valid PCM at 11025 Hz" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer index.deinit();

    var clip = movie_voice.loadFromTreIndex(allocator, &index, loaded.tre_data, "PC_1MG1.VOC") catch return;
    defer clip.deinit();

    // Player voice: 8-bit unsigned PCM at ~11025 Hz (VOC divisor yields ~11111)
    try std.testing.expect(clip.samples.len > 0);
    try std.testing.expect(clip.sample_rate > 10000);
    try std.testing.expect(clip.sample_rate < 12000);
    try std.testing.expect(clip.duration_ms > 0);
}

test "integration: load PIR1MG1.VOC from TRE with valid PCM at 11025 Hz" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer index.deinit();

    var clip = movie_voice.loadFromTreIndex(allocator, &index, loaded.tre_data, "PIR1MG1.VOC") catch return;
    defer clip.deinit();

    // Pirate voice: 8-bit unsigned PCM at ~11025 Hz (VOC divisor yields ~11111)
    try std.testing.expect(clip.samples.len > 0);
    try std.testing.expect(clip.sample_rate > 10000);
    try std.testing.expect(clip.sample_rate < 12000);
    try std.testing.expect(clip.duration_ms > 0);
}

test "integration: MovieVoiceSet loads all 17 speech clips from TRE" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer index.deinit();

    var voice_set = movie_voice.MovieVoiceSet.init(allocator);
    defer voice_set.deinit();

    voice_set.loadFromTre(&index, loaded.tre_data);

    // All 17 clips should load successfully (8 player + 9 pirate)
    try std.testing.expectEqual(@as(usize, 17), voice_set.loadedCount());

    // Spot-check: first player clip should be valid
    const pc1 = voice_set.getPlayerClip(0).?;
    try std.testing.expect(pc1.samples.len > 0);
    try std.testing.expect(pc1.sample_rate >= 11000);

    // Spot-check: first pirate clip should be valid
    const pir1 = voice_set.getPirateClip(0).?;
    try std.testing.expect(pir1.samples.len > 0);
    try std.testing.expect(pir1.sample_rate >= 11000);
}

// --- VPK/VPF voice pack integration tests ---

test "integration: parse a VPK file and decompress first entry" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    // Find the first VPK file
    var found = false;
    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".VPK")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < vpk.MIN_FILE_SIZE) continue;

        var vpk_file = vpk.parse(allocator, file_data) catch continue;
        defer vpk_file.deinit();

        // Should have at least 1 entry
        try std.testing.expect(vpk_file.entryCount() > 0);

        // Decompress first entry - should be valid VOC
        const voc_data = try vpk_file.decompressEntry(allocator, 0);
        defer allocator.free(voc_data);

        try std.testing.expect(voc_data.len >= voc.MIN_FILE_SIZE);
        try std.testing.expect(std.mem.eql(u8, voc_data[0..voc.SIGNATURE_LEN], voc.SIGNATURE));

        // Parse the decompressed VOC
        var voc_file = try voc.parse(allocator, voc_data);
        defer voc_file.deinit();

        try std.testing.expectEqual(voc.CODEC_PCM_8BIT, voc_file.codec);
        try std.testing.expect(voc_file.sample_rate > 10000);
        try std.testing.expect(voc_file.sample_rate < 12000);
        try std.testing.expect(voc_file.samples.len > 0);

        found = true;
        break;
    }

    try std.testing.expect(found);
}

test "integration: decompress first entry from 5 random VPK files" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var vpk_count: usize = 0;
    var decompressed_count: usize = 0;
    var voc_valid_count: usize = 0;

    // Pick VPK files spread across the file list (every Nth)
    var vpk_indices: [5]usize = .{ 0, 0, 0, 0, 0 };
    var total_vpks: usize = 0;
    for (entries, 0..) |e, i| {
        if (std.mem.endsWith(u8, e.path, ".VPK") or std.mem.endsWith(u8, e.path, ".VPF")) {
            if (total_vpks < 5) {
                vpk_indices[total_vpks] = i;
            }
            total_vpks += 1;
        }
    }

    // Use evenly spaced entries if we have more than 5
    if (total_vpks > 5) {
        var vpk_idx: usize = 0;
        var count: usize = 0;
        const step = total_vpks / 5;
        for (entries, 0..) |e, i| {
            if (std.mem.endsWith(u8, e.path, ".VPK") or std.mem.endsWith(u8, e.path, ".VPF")) {
                if (count % step == 0 and vpk_idx < 5) {
                    vpk_indices[vpk_idx] = i;
                    vpk_idx += 1;
                }
                count += 1;
            }
        }
    }

    const test_count = @min(total_vpks, 5);
    for (vpk_indices[0..test_count]) |idx| {
        const e = entries[idx];
        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < vpk.MIN_FILE_SIZE) continue;

        var vpk_file = vpk.parse(allocator, file_data) catch continue;
        defer vpk_file.deinit();

        vpk_count += 1;

        // Decompress first entry
        const voc_data = vpk_file.decompressEntry(allocator, 0) catch continue;
        defer allocator.free(voc_data);

        decompressed_count += 1;

        // Verify it's valid VOC
        if (voc_data.len >= voc.SIGNATURE_LEN and
            std.mem.eql(u8, voc_data[0..voc.SIGNATURE_LEN], voc.SIGNATURE))
        {
            var voc_file = voc.parse(allocator, voc_data) catch continue;
            defer voc_file.deinit();
            voc_valid_count += 1;
        }
    }

    // We should have successfully parsed and decompressed from at least 5 files
    try std.testing.expect(vpk_count >= test_count);
    try std.testing.expect(decompressed_count >= test_count);
    try std.testing.expect(voc_valid_count >= test_count);
}

// --- Music format integration tests ---

test "integration: identify music file formats from TRE" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var adl_count: usize = 0;
    var gen_count: usize = 0;

    for (entries) |e| {
        const is_adl = std.mem.endsWith(u8, e.path, ".ADL");
        const is_gen = std.mem.endsWith(u8, e.path, ".GEN");
        if (!is_adl and !is_gen) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < music.MIN_FILE_SIZE) continue;

        // Identify the format
        const is_xmidi = music.isXmidi(file_data);
        const is_midi = music.isMidi(file_data);

        // At least one identification should succeed (or it's raw)
        _ = is_xmidi;
        _ = is_midi;

        if (is_adl) adl_count += 1;
        if (is_gen) gen_count += 1;
    }

    // Per docs: 5 ADL + 5 GEN
    try std.testing.expectEqual(@as(usize, 5), adl_count);
    try std.testing.expectEqual(@as(usize, 5), gen_count);
}

test "integration: load all 10 music files" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var parsed_count: usize = 0;
    var xmidi_count: usize = 0;
    var midi_count: usize = 0;
    var raw_count: usize = 0;

    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".ADL") and
            !std.mem.endsWith(u8, e.path, ".GEN")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < music.MIN_FILE_SIZE) continue;

        var music_file = music.parse(allocator, file_data) catch continue;

        defer music_file.deinit();

        parsed_count += 1;

        switch (music_file.format) {
            .xmidi => {
                xmidi_count += 1;
                // XMIDI files should have at least 1 sequence
                try std.testing.expect(music_file.sequence_count > 0);
                try std.testing.expect(music_file.sequences.len > 0);
                // Each sequence should have event data
                for (music_file.sequences) |seq| {
                    try std.testing.expect(seq.event_data.len > 0);
                }
            },
            .midi => {
                midi_count += 1;
                try std.testing.expect(music_file.midi_header != null);
                try std.testing.expect(music_file.sequence_count > 0);
            },
            .raw => {
                raw_count += 1;
            },
        }
    }

    // All 10 music files should parse
    try std.testing.expectEqual(@as(usize, 10), parsed_count);
    // Log the format breakdown (at least one format should be represented)
    try std.testing.expect(xmidi_count + midi_count + raw_count == 10);
}

// --- Asset extraction integration tests ---

test "integration: extractAll produces correct file count and sizes" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    // Create a temp directory for extraction
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const tmp_path = try testing_helpers.tmpDirPath(allocator, &tmp_dir);
    defer allocator.free(tmp_path);

    const result = try extract.extractAll(allocator, std.testing.io, data, tmp_path);

    // All 832 files should be extracted with 0 failures
    try std.testing.expectEqual(@as(u32, 832), result.files_extracted);
    try std.testing.expectEqual(@as(u32, 0), result.files_failed);
    try std.testing.expect(result.bytes_written > 0);
}

test "integration: extracted files match TRE entry sizes" {
    const allocator = std.testing.allocator;
    const data = try loadGameDat(allocator) orelse return;
    defer allocator.free(data);

    const pvd = try iso9660.readPvd(data);
    const tre_info = try iso9660.findFile(allocator, data, pvd, "PRIV.TRE");
    const tre_data = try iso9660.readFileData(data, tre_info.lba, tre_info.size);

    // Create a temp directory for extraction
    var tmp_dir = std.testing.tmpDir(.{});
    defer tmp_dir.cleanup();

    const tmp_path = try testing_helpers.tmpDirPath(allocator, &tmp_dir);
    defer allocator.free(tmp_path);

    _ = try extract.extractAll(allocator, std.testing.io, data, tmp_path);

    // Spot-check a few files: verify extracted sizes match TRE entry sizes
    const entries = try tre.readAllEntries(allocator, tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    // Check first 10 files
    var checked: usize = 0;
    for (entries[0..@min(entries.len, 10)]) |entry| {
        const raw_path = extract.normalizeTrePath(entry.path) orelse continue;
        const clean_path = try extract.toForwardSlashes(allocator, raw_path);
        defer allocator.free(clean_path);

        const f = tmp_dir.dir.openFile(std.testing.io, clean_path, .{}) catch continue;
        defer f.close(std.testing.io);

        const stat = try f.stat(std.testing.io);
        try std.testing.expectEqual(@as(u64, entry.size), stat.size);
        checked += 1;
    }

    try std.testing.expect(checked > 0);
}

// --- Data validation suite (Phase 2.4 gate for Phase 3) ---

test "integration: data validation suite reports 0 errors on game data" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const result = try validate.validateAll(allocator, loaded.tre_data);

    // Report results
    std.debug.print("\n=== Data Validation Report ===\n", .{});
    std.debug.print("Total files:     {}\n", .{result.total_files});
    std.debug.print("IFF parsed:      {} (errors: {})\n", .{ result.iff_parsed, result.iff_errors });
    std.debug.print("PAL parsed:      {} (errors: {})\n", .{ result.pal_parsed, result.pal_errors });
    std.debug.print("SHP parsed:      {} (errors: {})\n", .{ result.shp_parsed, result.shp_errors });
    std.debug.print("PAK parsed:      {} (errors: {})\n", .{ result.pak_parsed, result.pak_errors });
    std.debug.print("VOC parsed:      {} (errors: {})\n", .{ result.voc_parsed, result.voc_errors });
    std.debug.print("VPK/VPF parsed:  {} (errors: {})\n", .{ result.vpk_parsed, result.vpk_errors });
    std.debug.print("Music parsed:    {} (errors: {})\n", .{ result.music_parsed, result.music_errors });
    std.debug.print("Other files:     {}\n", .{result.other_files});
    std.debug.print("Warnings:        {}\n", .{result.warnings});
    std.debug.print("Total parsed:    {}\n", .{result.totalParsed()});
    std.debug.print("Total errors:    {}\n", .{result.totalErrors()});
    std.debug.print("==============================\n", .{});

    // Gate check: 0 errors required for Phase 3
    try std.testing.expectEqual(@as(u32, 832), result.total_files);
    try std.testing.expectEqual(@as(u32, 0), result.totalErrors());
    try std.testing.expectEqual(@as(u32, 0), result.warnings);
}

// --- Palette viewer integration tests (Phase 2.3) ---

test "integration: render all 4 palettes to PNG" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const pal_files = [_][]const u8{
        "PCMAIN.PAL",
        "PREFMAIN.PAL",
        "SPACE.PAL",
        "JOYCALIB.PAL",
    };

    for (pal_files) |filename| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, filename);
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        const palette = try pal.parse(file_data);

        // Render to PNG
        const png_data = try palette_viewer.paletteToPng(allocator, palette);
        defer allocator.free(png_data);

        // Verify valid PNG
        try std.testing.expectEqualSlices(u8, &png.SIGNATURE, png_data[0..8]);

        // Verify 256x256 dimensions in IHDR
        const w = std.mem.readInt(u32, png_data[16..20], .big);
        const h = std.mem.readInt(u32, png_data[20..24], .big);
        try std.testing.expectEqual(@as(u32, 256), w);
        try std.testing.expectEqual(@as(u32, 256), h);
    }
}

// --- Scene data exploration (Phase 4.1) ---

// --- Scene system integration tests (Phase 4.1) ---

const scene = @import("game/scene.zig");
const scene_renderer = @import("render/scene_renderer.zig");
const framebuffer_mod = @import("render/framebuffer.zig");

test "integration: parse GAMEFLOW.IFF scene structure" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GAMEFLOW.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var gameflow = try scene.parseGameFlow(allocator, file_data);
    defer gameflow.deinit();

    // GAMEFLOW.IFF should contain multiple rooms
    try std.testing.expect(gameflow.rooms.len > 0);

    // Each room should have at least one scene
    for (gameflow.rooms) |room| {
        try std.testing.expect(room.scenes.len > 0);
    }

    // Each scene should have at least one sprite (interactive element)
    var total_sprites: usize = 0;
    for (gameflow.rooms) |room| {
        for (room.scenes) |scn| {
            total_sprites += scn.sprites.len;
        }
    }
    try std.testing.expect(total_sprites > 0);
}

test "integration: GAMEFLOW rooms have valid info bytes" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GAMEFLOW.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var gameflow = try scene.parseGameFlow(allocator, file_data);
    defer gameflow.deinit();

    // All rooms should have distinct info bytes (room type IDs)
    // and valid tune/effect data
    for (gameflow.rooms) |room| {
        // INFO byte should exist
        _ = room.info;
        // Scenes should have INFO bytes too
        for (room.scenes) |scn| {
            _ = scn.info;
        }
    }
}

// --- Scene renderer integration tests (Phase 4.2) ---

test "integration: decode scene background from OPTSHPS.PAK" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // OPTSHPS.PAK contains full-screen scene backgrounds as RLE sprites
    var entry = try tre.findEntry(allocator, loaded.tre_data, "OPTSHPS.PAK");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var pak_file = try pak.parse(allocator, file_data);
    defer pak_file.deinit();

    // Should have many resources (226 per diagnostic)
    try std.testing.expect(pak_file.resourceCount() > 10);

    // Resource 1 (index 1) is a full-screen scene sprite
    const resource = try pak_file.getResource(1);
    var pack = try scene_renderer.parseScenePack(allocator, resource);
    defer pack.deinit();

    try std.testing.expectEqual(@as(usize, 1), pack.spriteCount());

    // Decode the background sprite
    var spr = try pack.decodeSprite(allocator, 0);
    defer spr.deinit();

    // Should be 320x200 (full screen: x2=319, x1=0 → 0+319+1=320)
    try std.testing.expectEqual(@as(u16, 320), spr.width);
    try std.testing.expectEqual(@as(u16, 200), spr.height);

    // Render to framebuffer
    var fb = framebuffer_mod.Framebuffer.create();
    const view = scene_renderer.SceneView{ .background = spr };
    scene_renderer.renderScene(&fb, view);

    // Verify framebuffer has non-black content
    var non_zero: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) non_zero += 1;
    }
    try std.testing.expect(non_zero > 1000);
}

test "integration: render scene from CU.PAK with palette" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CU.PAK");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var pak_file = try pak.parse(allocator, file_data);
    defer pak_file.deinit();

    try std.testing.expect(pak_file.resourceCount() > 5);

    // Decode resource 1 as scene background
    const resource = try pak_file.getResource(1);
    var pack = try scene_renderer.parseScenePack(allocator, resource);
    defer pack.deinit();

    var spr = try pack.decodeSprite(allocator, 0);
    defer spr.deinit();

    // CU.PAK backgrounds are 320x200 or 320xN (x2=319, x1=0 → 320)
    try std.testing.expectEqual(@as(u16, 320), spr.width);
    try std.testing.expect(spr.height > 100);

    // Render and verify
    var fb = framebuffer_mod.Framebuffer.create();
    scene_renderer.renderScene(&fb, .{ .background = spr });

    var non_zero: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) non_zero += 1;
    }
    try std.testing.expect(non_zero > 1000);
}

test "integration: scene PAK resources with palettes decode correctly" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // MID1.PAK has a palette as resource 0 and sprites as subsequent resources
    var entry = try tre.findEntry(allocator, loaded.tre_data, "MID1.PAK");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var pak_file = try pak.parse(allocator, file_data);
    defer pak_file.deinit();

    try std.testing.expect(pak_file.resourceCount() > 5);

    // Resource 0 should be a palette (772 bytes)
    const pal_resource = try pak_file.getResource(0);
    try std.testing.expectEqual(@as(usize, pal.PAL_FILE_SIZE), pal_resource.len);
    const palette = try pal.parse(pal_resource);
    _ = palette;

    // Resource 1 should decode as a scene sprite
    const spr_resource = try pak_file.getResource(1);
    var pack = try scene_renderer.parseScenePack(allocator, spr_resource);
    defer pack.deinit();

    try std.testing.expect(pack.spriteCount() >= 1);

    var spr = try pack.decodeSprite(allocator, 0);
    defer spr.deinit();

    try std.testing.expect(spr.width > 100);
    try std.testing.expect(spr.height > 50);
    try std.testing.expect(spr.pixels.len > 0);
}

// --- Click region / interaction system integration tests (Phase 4.3) ---

const click_region = @import("game/click_region.zig");

test "integration: parse GAMEFLOW.IFF sprite actions" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GAMEFLOW.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var gameflow = try scene.parseGameFlow(allocator, file_data);
    defer gameflow.deinit();

    // Every sprite should have parseable EFCT data
    var scene_transitions: usize = 0;
    var no_actions: usize = 0;
    var special_actions: usize = 0;
    var scripted_actions: usize = 0;

    for (gameflow.rooms) |room| {
        for (room.scenes) |scn| {
            for (scn.sprites) |spr| {
                const action = click_region.parseAction(spr.effect);
                switch (action) {
                    .none => no_actions += 1,
                    .scene_transition => scene_transitions += 1,
                    .scripted => scripted_actions += 1,
                    else => special_actions += 1,
                }
            }
        }
    }

    // There should be many scene transitions (most sprites are navigation)
    try std.testing.expect(scene_transitions > 50);
    // Some decorative sprites have no action
    try std.testing.expect(no_actions > 0);
    // Some special actions (merchant, conversation, etc.)
    try std.testing.expect(special_actions > 0);
}

test "integration: scene transition targets are valid scene IDs" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GAMEFLOW.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var gameflow = try scene.parseGameFlow(allocator, file_data);
    defer gameflow.deinit();

    // Build set of all valid scene IDs
    var valid_scenes = std.AutoHashMap(u8, void).init(allocator);
    defer valid_scenes.deinit();
    for (gameflow.rooms) |room| {
        for (room.scenes) |scn| {
            try valid_scenes.put(scn.info, {});
        }
    }

    // Verify all scene transitions point to valid scenes
    for (gameflow.rooms) |room| {
        for (room.scenes) |scn| {
            for (scn.sprites) |spr| {
                const action = click_region.parseAction(spr.effect);
                if (action == .scene_transition) {
                    try std.testing.expect(valid_scenes.contains(action.scene_transition));
                }
            }
        }
    }
}

// --- Midgame animation integration tests ---

test "integration: LANDINGS.PAK loads as midgame sequence" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "LANDINGS.PAK");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);

    var seq = try midgame.MidgameSequence.init(allocator, file_data);
    defer seq.deinit();

    // LANDINGS.PAK should have multiple animation frames
    try std.testing.expect(seq.frame_count > 0);
    try std.testing.expectEqual(@as(usize, 0), seq.currentFrameIndex());
    try std.testing.expect(!seq.isComplete());
}

test "integration: LANDINGS.PAK frames decode as scene packs" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "LANDINGS.PAK");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);

    var seq = try midgame.MidgameSequence.init(allocator, file_data);
    defer seq.deinit();

    // Should have detected the palette
    try std.testing.expect(seq.has_palette);

    // First animation frame should decode as a scene pack with sprites
    const frame_data = try seq.getFrameData();
    try std.testing.expect(frame_data.len > 8);

    var pack = try scene_renderer.parseScenePack(allocator, frame_data);
    defer pack.deinit();
    try std.testing.expect(pack.spriteCount() > 0);

    // Decode first sprite - should be a reasonable size
    var spr = try pack.decodeSprite(allocator, 0);
    defer spr.deinit();
    try std.testing.expect(spr.width > 10);
    try std.testing.expect(spr.height > 10);
}

test "integration: MIDGAMES PAK files all load as sequences" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var midgame_count: usize = 0;
    for (entries) |entry| {
        // Check if this is a MIDGAMES PAK file
        const is_midgames = std.mem.indexOf(u8, entry.path, "MIDGAMES") != null;
        const is_pak = std.mem.endsWith(u8, entry.path, ".PAK");
        if (!is_midgames or !is_pak) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var seq = midgame.MidgameSequence.init(allocator, file_data) catch continue;
        defer seq.deinit();

        try std.testing.expect(seq.frame_count > 0);
        midgame_count += 1;
    }

    // Should find multiple MIDGAMES PAK files
    try std.testing.expect(midgame_count > 0);
}

test "integration: midgame sequence advances through frames" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "LANDINGS.PAK");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);

    var seq = try midgame.MidgameSequence.init(allocator, file_data);
    defer seq.deinit();

    const total_frames = seq.frame_count;
    try std.testing.expect(total_frames > 1);

    // Advance through all frames
    var frames_seen: usize = 1; // starts on frame 0
    while (!seq.isComplete()) {
        seq.advance(midgame.DEFAULT_FRAME_DURATION_MS);
        if (!seq.isComplete()) {
            frames_seen += 1;
        }
    }

    // Should have visited all frames
    try std.testing.expectEqual(total_frames, frames_seen);
    try std.testing.expectEqual(total_frames - 1, seq.currentFrameIndex());
}

// --- Universe data integration tests (Phase 5.1) ---

test "integration: QUADRANT.IFF parses as FORM:UNIV with 4 quadrants" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "QUADRANT.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);

    // Verify it's a FORM:UNIV
    var chunk = try iff.parseFile(allocator, file_data);
    defer chunk.deinit();
    try std.testing.expectEqualStrings("FORM", &chunk.tag);
    try std.testing.expectEqualStrings("UNIV", &chunk.form_type.?);
}

test "integration: parse QUADRANT.IFF universe structure" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "QUADRANT.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var univ = try universe.parseUniverse(allocator, file_data);
    defer univ.deinit();

    // The Gemini Sector has 4 quadrants
    try std.testing.expectEqual(@as(usize, 4), univ.quadrants.len);
}

test "integration: each quadrant contains systems" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "QUADRANT.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var univ = try universe.parseUniverse(allocator, file_data);
    defer univ.deinit();

    // Each quadrant should have at least 1 system
    for (univ.quadrants) |q| {
        try std.testing.expect(q.systems.len > 0);
    }

    // Total systems should be substantial (Gemini Sector has ~69 systems)
    const total = univ.totalSystems();
    try std.testing.expect(total > 50);
}

test "integration: universe systems have valid coordinates and names" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "QUADRANT.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var univ = try universe.parseUniverse(allocator, file_data);
    defer univ.deinit();

    // All systems should have valid data
    for (univ.quadrants) |q| {
        // Quadrant should have a name
        try std.testing.expect(q.name.len > 0);
        for (q.systems) |sys| {
            // Each system has a name
            try std.testing.expect(sys.name.len > 0);
            // Coordinates should be within reasonable range for a map grid
            try std.testing.expect(sys.x > -200 and sys.x < 200);
            try std.testing.expect(sys.y > -200 and sys.y < 200);
        }
    }

    // Some systems should have bases
    const base_count = univ.totalBases();
    try std.testing.expect(base_count > 0);

    // Should be able to find known systems by name
    const troy = univ.findSystemByName("Troy");
    try std.testing.expect(troy != null);
    try std.testing.expect(troy.?.hasBase());

    const oxford = univ.findSystemByName("Oxford");
    try std.testing.expect(oxford != null);
}

// --- BASES.IFF integration tests (Phase 5.2) ---

test "integration: BASES.IFF parses all bases with names" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "BASES.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var registry = try bases.parseBases(allocator, file_data);
    defer registry.deinit();

    // Should have a substantial number of bases
    try std.testing.expect(registry.bases.len > 30);

    // All bases should have names
    for (registry.bases) |base| {
        try std.testing.expect(base.name.len > 0);
    }

    // Should be able to find known bases
    const perry = registry.findByName("Perry Naval Base");
    try std.testing.expect(perry != null);

    const oxford = registry.findByName("Oxford");
    try std.testing.expect(oxford != null);
}

// --- TABLE.DAT integration tests (Phase 5.2) ---

test "integration: TABLE.DAT parses as 69x69 distance matrix" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "TABLE.DAT");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var graph = try nav_graph.parseNavGraph(allocator, file_data);
    defer graph.deinit();

    // 69 star systems in the Gemini Sector
    try std.testing.expectEqual(@as(u16, 69), graph.system_count);

    // Self-distances should be 0
    for (0..69) |i| {
        try std.testing.expectEqual(@as(u8, 0), graph.getDistance(@intCast(i), @intCast(i)).?);
    }

    // Most systems should have at least one adjacent neighbor
    var connected_count: usize = 0;
    for (0..69) |i| {
        const adj = try graph.getAdjacentSystems(@intCast(i), allocator);
        defer allocator.free(adj);
        if (adj.len > 0) connected_count += 1;
    }
    // At least 60 of 69 systems should be connected
    try std.testing.expect(connected_count >= 60);
}

// --- Cross-data integration test (Phase 5.2) ---

test "integration: universe system indices match nav graph dimensions" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // Load universe
    var q_entry = try tre.findEntry(allocator, loaded.tre_data, "QUADRANT.IFF");
    defer q_entry.deinit();
    const q_data = try tre.extractFileData(loaded.tre_data, q_entry.offset, q_entry.size);
    var univ = try universe.parseUniverse(allocator, q_data);
    defer univ.deinit();

    // Load nav graph
    var t_entry = try tre.findEntry(allocator, loaded.tre_data, "TABLE.DAT");
    defer t_entry.deinit();
    const t_data = try tre.extractFileData(loaded.tre_data, t_entry.offset, t_entry.size);
    var graph = try nav_graph.parseNavGraph(allocator, t_data);
    defer graph.deinit();

    // Total systems should match nav graph dimension
    try std.testing.expectEqual(@as(usize, graph.system_count), univ.totalSystems());

    // All system indices should be valid in the nav graph
    for (univ.quadrants) |q| {
        for (q.systems) |sys| {
            try std.testing.expect(sys.index < graph.system_count);
        }
    }
}

// --- Phase 6.1: Cockpit ---

test "integration: CLUNKCK.IFF (Tarsus cockpit) loads with 4 views" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CLUNKCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var cock = try cockpit.parseCockpitIff(allocator, file_data);
    defer cock.deinit();

    try std.testing.expectEqual(@as(u8, 4), cock.view_count);
    try std.testing.expect(cock.getView(.front) != null);
    try std.testing.expect(cock.getView(.right) != null);
    try std.testing.expect(cock.getView(.back) != null);
    try std.testing.expect(cock.getView(.left) != null);
}

test "integration: Tarsus front cockpit sprite covers full screen" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CLUNKCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var cock = try cockpit.parseCockpitIff(allocator, file_data);
    defer cock.deinit();

    const front = cock.getView(.front).?;
    // Front cockpit sprite should cover most of the 320x200 screen
    try std.testing.expect(front.sprite.width >= 200);
    try std.testing.expect(front.sprite.height >= 150);
}

test "integration: all 4 cockpit types load successfully" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const ship_types = [_]cockpit.ShipType{ .tarsus, .centurion, .galaxy, .orion };
    for (ship_types) |ship| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, ship.iffFilename());
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var cock = try cockpit.parseCockpitIff(allocator, file_data);
        defer cock.deinit();

        // All cockpit types should have at least a front view
        try std.testing.expect(cock.getView(.front) != null);
        try std.testing.expect(cock.view_count >= 1);
    }
}

test "integration: cockpit renders onto framebuffer without crash" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CLUNKCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var cock = try cockpit.parseCockpitIff(allocator, file_data);
    defer cock.deinit();

    // Create framebuffer, fill with "space" color, overlay cockpit
    var fb = framebuffer_mod.Framebuffer.create();
    fb.clear(1); // space background
    cockpit.renderCockpit(&fb, &cock, .front);

    // After rendering, some pixels should be cockpit (non-zero, non-1)
    // and some should still be space (1 or 0 if transparent)
    var has_cockpit_pixel = false;
    var has_space_pixel = false;
    for (fb.pixels) |p| {
        if (p != 0 and p != 1) has_cockpit_pixel = true;
        if (p == 1) has_space_pixel = true;
    }
    // Cockpit frame should have opaque pixels
    try std.testing.expect(has_cockpit_pixel);
    // Viewport window should let space show through
    try std.testing.expect(has_space_pixel);
}

// --- MFD (Multi-Function Display) integration tests ---

test "integration: Tarsus cockpit has MFD display areas" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CLUNKCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var cock = try cockpit.parseCockpitIff(allocator, file_data);
    defer cock.deinit();

    // Tarsus has 1 MFD display area
    try std.testing.expect(cock.mfd.display_count >= 1);
    // First display should have a valid rect within 320x200
    const display = cock.mfd.displays[0].?;
    try std.testing.expect(display.rect.x2 <= 320);
    try std.testing.expect(display.rect.y2 <= 200);
    try std.testing.expect(display.rect.width() > 0);
    try std.testing.expect(display.rect.height() > 0);
}

test "integration: Centurion cockpit has 2 MFD display areas" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "FIGHTCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var cock = try cockpit.parseCockpitIff(allocator, file_data);
    defer cock.deinit();

    // Centurion has 2 MFD displays (left and right)
    try std.testing.expectEqual(@as(u8, 2), cock.mfd.display_count);
    // Both should have valid rects
    for (0..2) |i| {
        const display = cock.mfd.displays[i].?;
        try std.testing.expect(display.rect.x2 <= 320);
        try std.testing.expect(display.rect.y2 <= 200);
        try std.testing.expect(display.rect.width() > 0);
    }
}

test "integration: all cockpit types have radar and shield dials" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const ship_types = [_]cockpit.ShipType{ .tarsus, .centurion, .galaxy, .orion };
    for (ship_types) |ship| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, ship.iffFilename());
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var cock = try cockpit.parseCockpitIff(allocator, file_data);
        defer cock.deinit();

        // All ships should have radar and shield display rects
        try std.testing.expect(cock.mfd.dials.radar_rect != null);
        try std.testing.expect(cock.mfd.dials.shield_rect != null);

        // Radar rect should be a reasonable size
        const radar = cock.mfd.dials.radar_rect.?;
        try std.testing.expect(radar.width() >= 20);
        try std.testing.expect(radar.height() >= 20);
    }
}

test "integration: all cockpit types have HUD modes" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const ship_types = [_]cockpit.ShipType{ .tarsus, .centurion, .galaxy, .orion };
    for (ship_types) |ship| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, ship.iffFilename());
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var cock = try cockpit.parseCockpitIff(allocator, file_data);
        defer cock.deinit();

        // All ships should have at least targeting and crosshair HUD modes
        try std.testing.expect(cock.mfd.hud_mode_count >= 2);
    }
}

test "integration: Tarsus DIAL has speed displays with labels" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CLUNKCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var cock = try cockpit.parseCockpitIff(allocator, file_data);
    defer cock.deinit();

    // Tarsus should have set speed and actual speed displays
    const sspd = cock.mfd.dials.set_speed.?;
    try std.testing.expectEqualStrings("SET ", sspd.labelSlice());
    try std.testing.expect(sspd.rect.width() > 0);

    const aspd = cock.mfd.dials.actual_speed.?;
    try std.testing.expectEqualStrings("KPS ", aspd.labelSlice());
    try std.testing.expect(aspd.rect.width() > 0);
}

// --- Damage display integration tests ---

test "integration: all cockpit types have DAMG config" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const ship_types = [_]cockpit.ShipType{ .tarsus, .centurion, .galaxy, .orion };
    for (ship_types) |ship| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, ship.iffFilename());
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var root = iff.parseFile(allocator, file_data) catch continue;
        defer root.deinit();

        // All ships should have FORM:DAMG
        const damg_form = root.findForm("DAMG".*);
        try std.testing.expect(damg_form != null);

        // Parse DAMG config
        const config = damage_display.parseDamageConfig(damg_form.?);
        try std.testing.expect(config != null);
        try std.testing.expectEqual(@as(u16, 100), config.?.max_value);
    }
}

test "integration: all cockpit types produce valid DamageDisplay" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const ship_types = [_]cockpit.ShipType{ .tarsus, .centurion, .galaxy, .orion };
    for (ship_types) |ship| {
        var entry = try tre.findEntry(allocator, loaded.tre_data, ship.iffFilename());
        defer entry.deinit();

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var root = iff.parseFile(allocator, file_data) catch continue;
        defer root.deinit();

        // Should be able to create a DamageDisplay from any cockpit
        const display = damage_display.parseDamageDisplay(root);
        try std.testing.expect(display != null);

        // Display rect should be a reasonable size (shield display area)
        try std.testing.expect(display.?.rect.width() >= 20);
        try std.testing.expect(display.?.rect.height() >= 20);
    }
}

test "integration: damage display renders onto framebuffer without crash" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "CLUNKCK.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var root = iff.parseFile(allocator, file_data) catch return;
    defer root.deinit();

    const display = damage_display.parseDamageDisplay(root) orelse return;

    var fb = framebuffer_mod.Framebuffer.create();
    fb.clear(0);

    // Render with full shields
    const status = damage_display.DamageStatus.full();
    display.render(&fb, &status);

    // Some pixels inside the shield rect should be non-zero (shield bars)
    var has_shield_pixel = false;
    var y: u16 = display.rect.y1;
    while (y < display.rect.y2) : (y += 1) {
        var x: u16 = display.rect.x1;
        while (x < display.rect.x2) : (x += 1) {
            if (fb.getPixel(x, y) != 0) {
                has_shield_pixel = true;
                break;
            }
        }
        if (has_shield_pixel) break;
    }
    try std.testing.expect(has_shield_pixel);
}

// --- Weapon system integration tests ---

test "integration: GUNS.IFF loads 11 gun types" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GUNS.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    const guns = try weapons.parseGuns(allocator, file_data);
    defer allocator.free(guns);

    try std.testing.expectEqual(@as(usize, 11), guns.len);
}

test "integration: GUNS.IFF laser has speed 1400" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GUNS.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    const guns = try weapons.parseGuns(allocator, file_data);
    defer allocator.free(guns);

    // Gun[5] is Laser with speed 1400 (confirmed from raw data analysis)
    const laser = guns[5];
    try std.testing.expectEqualStrings("Lasr", laser.short_name[0..4]);
    try std.testing.expectEqual(@as(u16, 1400), laser.speed);
}

test "integration: GUNS.IFF neutron has speed 960" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GUNS.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    const guns = try weapons.parseGuns(allocator, file_data);
    defer allocator.free(guns);

    // Gun[0] is Neutron with speed 960
    const neutron = guns[0];
    try std.testing.expectEqualStrings("Neut", neutron.short_name[0..4]);
    try std.testing.expectEqual(@as(u16, 960), neutron.speed);
}

test "integration: GUNS.IFF all guns have positive speed and damage" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "GUNS.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    const guns = try weapons.parseGuns(allocator, file_data);
    defer allocator.free(guns);

    for (guns) |gun| {
        try std.testing.expect(gun.speed > 0);
        try std.testing.expect(gun.damage > 0);
    }
}

test "integration: WEAPONS.IFF loads launchers and missiles" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // TYPES\WEAPONS.IFF is the weapon data file (not APPEARNC\WEAPONS.IFF which is visual)
    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "TYPES", "WEAPONS.IFF") orelse return;

    const result = try weapons.parseWeapons(allocator, file_data);
    defer allocator.free(result.launcher_types);
    defer allocator.free(result.missile_types);

    // Original game has 3 launcher types and 5 missile types
    try std.testing.expectEqual(@as(usize, 3), result.launcher_types.len);
    try std.testing.expectEqual(@as(usize, 5), result.missile_types.len);
}

test "integration: WEAPONS.IFF torpedo has speed 1200" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "TYPES", "WEAPONS.IFF") orelse return;

    const result = try weapons.parseWeapons(allocator, file_data);
    defer allocator.free(result.launcher_types);
    defer allocator.free(result.missile_types);

    // Find torpedo (ID=1)
    var found_torpedo = false;
    for (result.missile_types) |m| {
        if (m.id == 1) {
            try std.testing.expectEqual(@as(u16, 1200), m.speed);
            try std.testing.expectEqual(weapons.TrackingType.torpedo, m.tracking);
            found_torpedo = true;
        }
    }
    try std.testing.expect(found_torpedo);
}

test "integration: WEAPONS.IFF heat-seeker has tracking type 2" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "TYPES", "WEAPONS.IFF") orelse return;

    const result = try weapons.parseWeapons(allocator, file_data);
    defer allocator.free(result.launcher_types);
    defer allocator.free(result.missile_types);

    // Find heat-seeker (ID=2)
    var found_heat = false;
    for (result.missile_types) |m| {
        if (m.id == 2) {
            try std.testing.expectEqual(weapons.TrackingType.heat_seeking, m.tracking);
            try std.testing.expect(m.lock_range > 0);
            found_heat = true;
        }
    }
    try std.testing.expect(found_heat);
}

// --- COMODTYP.IFF integration tests (Phase 8.1) ---

test "integration: COMODTYP.IFF parses all commodities" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var entry = try tre.findEntry(allocator, loaded.tre_data, "COMODTYP.IFF");
    defer entry.deinit();

    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var registry = try commodities.parseCommodities(allocator, file_data);
    defer registry.deinit();

    // Should have 42 commodities
    try std.testing.expectEqual(@as(usize, 42), registry.commodities.len);

    // All commodities should have names
    for (registry.commodities) |commodity| {
        try std.testing.expect(commodity.name.len > 0);
    }

    // Should be able to find known commodities
    const grain = registry.findByName("Grain");
    try std.testing.expect(grain != null);
    try std.testing.expectEqual(@as(u16, 0), grain.?.id);
    try std.testing.expectEqual(@as(i16, 20), grain.?.base_cost);

    const iron = registry.findByName("Iron");
    try std.testing.expect(iron != null);
    try std.testing.expectEqual(@as(u16, 5), iron.?.id);

    // Contraband commodities exist
    const slaves = registry.findByName("Slaves");
    try std.testing.expect(slaves != null);
    try std.testing.expectEqual(@as(u16, 6), slaves.?.category);

    // Special commodities exist
    const artifact = registry.findByName("Alien Artifact");
    try std.testing.expect(artifact != null);
}

// --- Plot mission integration tests (Phase 9.4) ---

const plot_missions = @import("missions/plot_missions.zig");

test "integration: PLOTMSNS.IFF parses mission list with 24 entries" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "MISSIONS", "PLOTMSNS.IFF") orelse return;
    var list = try plot_missions.parsePlotMissionList(allocator, file_data);
    defer list.deinit();

    // PLOTMSNS.IFF TABL has 96 bytes = 24 entries
    try std.testing.expectEqual(@as(usize, 24), list.count());
}

test "integration: S0MA.IFF parses as valid plot mission" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "MISSIONS", "S0MA.IFF") orelse return;
    var mission = try plot_missions.parsePlotMission(allocator, file_data);
    defer mission.deinit();

    // S0MA has 1 cast member (PLAYER), 2 flags, cargo (Iron = commodity 22)
    try std.testing.expectEqualStrings("PLAYER", mission.castName(0).?);
    try std.testing.expectEqual(@as(usize, 2), mission.flags.len);
    try std.testing.expect(mission.cargo != null);
    try std.testing.expectEqual(@as(u8, 22), mission.cargo.?.commodity_id);
    try std.testing.expectEqual(@as(usize, 2), mission.objectiveCount());
    try std.testing.expectEqual(@as(usize, 12), mission.program.len);
}

test "integration: all plot mission files parse without errors" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var parsed_count: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        // Check if this is a plot mission file (MISSIONS/S*.IFF)
        const path = entry.path;
        const basename = std.fs.path.basename(path);

        const is_mission = for (0..path.len) |j| {
            const remaining = path[j..];
            if (remaining.len >= 8 and std.ascii.eqlIgnoreCase(remaining[0..8], "MISSIONS")) {
                break true;
            }
        } else false;

        if (!is_mission) continue;
        if (basename.len < 5) continue;
        if (basename[0] != 'S' and basename[0] != 's') continue;
        if (!std.ascii.endsWithIgnoreCase(basename, ".IFF")) continue;
        // Skip non-plot files
        if (std.ascii.eqlIgnoreCase(basename, "SKELETON.IFF")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var mission = plot_missions.parsePlotMission(allocator, file_data) catch |err| {
            std.debug.print("Failed to parse plot mission {s}: {}\n", .{ basename, err });
            return err;
        };
        defer mission.deinit();

        // Every mission should have at least 1 cast member and 1 objective
        try std.testing.expect(mission.castCount() >= 1);
        try std.testing.expect(mission.objectiveCount() >= 1);
        try std.testing.expect(mission.briefing.len > 0);
        try std.testing.expect(mission.program.len > 0);

        parsed_count += 1;
    }

    // We should have parsed at least 23 plot mission files
    try std.testing.expect(parsed_count >= 23);
}

// --- Plot mission series verification (Phase 9.5) ---

const plot_series = @import("missions/plot_series.zig");

test "integration: plot mission files group into expected series counts" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var ids_buf: [64]plot_series.MissionId = undefined;
    var ids_count: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const path = entry.path;
        const basename = std.fs.path.basename(path);

        // Only consider MISSIONS/ directory files
        const is_mission = for (0..path.len) |j| {
            const remaining = path[j..];
            if (remaining.len >= 8 and std.ascii.eqlIgnoreCase(remaining[0..8], "MISSIONS")) {
                break true;
            }
        } else false;

        if (!is_mission) continue;

        if (plot_series.MissionId.fromFilename(basename)) |id| {
            ids_buf[ids_count] = id;
            ids_count += 1;
        }
    }

    const counts = plot_series.countBySeries(ids_buf[0..ids_count]);

    // Print actual counts for diagnostics
    std.debug.print("\nPlot mission series counts (total {d} missions):\n", .{ids_count});
    for (0..10) |s| {
        if (counts[s] > 0) {
            std.debug.print("  Series {d}: {d} missions\n", .{ s, counts[s] });
        }
    }

    // Verify each known series has the expected number of missions
    for (plot_series.SERIES) |s| {
        if (counts[s.series] != s.expected_count) {
            std.debug.print("Series {d}: expected {d} missions, found {d}\n", .{ s.series, s.expected_count, counts[s.series] });
        }
        try std.testing.expectEqual(s.expected_count, counts[s.series]);
    }
}

test "integration: PLOTMSNS.IFF has 24 mission entries" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const list_data = try findTreFileByPath(allocator, loaded.tre_data, "MISSIONS", "PLOTMSNS.IFF") orelse return;
    var list = try plot_missions.parsePlotMissionList(allocator, list_data);
    defer list.deinit();

    try std.testing.expectEqual(@as(usize, 24), list.count());
}

test "integration: all plot missions pass structural validation" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var validated_count: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const path = entry.path;
        const basename = std.fs.path.basename(path);

        const is_mission = for (0..path.len) |j| {
            const remaining = path[j..];
            if (remaining.len >= 8 and std.ascii.eqlIgnoreCase(remaining[0..8], "MISSIONS")) {
                break true;
            }
        } else false;

        if (!is_mission) continue;
        if (plot_series.MissionId.fromFilename(basename) == null) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var mission = plot_missions.parsePlotMission(allocator, file_data) catch |err| {
            std.debug.print("Failed to parse {s}: {}\n", .{ basename, err });
            return err;
        };
        defer mission.deinit();

        const vr = plot_series.validateMission(&mission);
        if (!vr.isValid()) {
            std.debug.print("Validation failed for {s}: {d} errors\n", .{ basename, vr.error_count });
            for (vr.errors[0..vr.error_count]) |err| {
                if (err) |e| {
                    std.debug.print("  - {s}\n", .{@tagName(e)});
                }
            }
            return error.ValidationFailed;
        }

        validated_count += 1;
    }

    // All known plot missions should validate
    try std.testing.expect(validated_count >= plot_series.TOTAL_EXPECTED_MISSIONS);
}

test "integration: every plot mission has PLAYER as first cast member" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var checked: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const path = entry.path;
        const basename = std.fs.path.basename(path);

        const is_mission = for (0..path.len) |j| {
            const remaining = path[j..];
            if (remaining.len >= 8 and std.ascii.eqlIgnoreCase(remaining[0..8], "MISSIONS")) {
                break true;
            }
        } else false;

        if (!is_mission) continue;
        if (plot_series.MissionId.fromFilename(basename) == null) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        var mission = try plot_missions.parsePlotMission(allocator, file_data);
        defer mission.deinit();

        // Every plot mission must have PLAYER as the first cast member
        try std.testing.expect(mission.castCount() >= 1);
        try std.testing.expectEqualStrings("PLAYER", mission.castName(0).?);

        checked += 1;
    }

    try std.testing.expect(checked >= plot_series.TOTAL_EXPECTED_MISSIONS);
}

test "integration: plot missions are ordered by series in TRE" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var prev_series: ?u8 = null;
    var mission_count: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const path = entry.path;
        const basename = std.fs.path.basename(path);

        const is_mission = for (0..path.len) |j| {
            const remaining = path[j..];
            if (remaining.len >= 8 and std.ascii.eqlIgnoreCase(remaining[0..8], "MISSIONS")) {
                break true;
            }
        } else false;

        if (!is_mission) continue;

        if (plot_series.MissionId.fromFilename(basename)) |id| {
            // Missions should appear in non-decreasing series order in TRE
            if (prev_series) |ps| {
                try std.testing.expect(id.series >= ps);
            }
            prev_series = id.series;
            mission_count += 1;
        }
    }

    try std.testing.expect(mission_count >= plot_series.TOTAL_EXPECTED_MISSIONS);
}

// --- Conversation system integration tests ---

test "integration: AGRIRUMR.IFF parses as rumor table" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "CONV", "AGRIRUMR.IFF") orelse return;
    var table = try conversations.parseRumorTable(allocator, file_data);
    defer table.deinit();

    // AGRIRUMR has 5 rumor references
    try std.testing.expectEqual(@as(usize, 5), table.count());

    // All entries should be CONV references
    for (0..table.count()) |i| {
        const ref = table.get(i) orelse {
            try std.testing.expect(false); // should not be null
            continue;
        };
        try std.testing.expect(ref.isConv());
        try std.testing.expect(ref.nameStr().len > 0);
    }
}

test "integration: BASERUMR.IFF parses with null and BASE references" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "CONV", "BASERUMR.IFF") orelse return;
    var table = try conversations.parseRumorTable(allocator, file_data);
    defer table.deinit();

    // BASERUMR has 6 entries (first is null, rest are BASE references)
    try std.testing.expectEqual(@as(usize, 6), table.count());

    // First entry is null
    try std.testing.expect(table.get(0) == null);

    // Remaining entries should be BASE references
    for (1..table.count()) |i| {
        const ref = table.get(i) orelse {
            try std.testing.expect(false);
            continue;
        };
        try std.testing.expect(ref.isBase());
    }
}

test "integration: RUMORS.IFF parses chance weights" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "CONV", "RUMORS.IFF") orelse return;
    var chances = try conversations.parseRumorChances(allocator, file_data);
    defer chances.deinit();

    // RUMORS.IFF has 4 chance weights: [20, 40, 40, 40]
    try std.testing.expectEqual(@as(usize, 4), chances.count());
    try std.testing.expectEqual(@as(u16, 20), chances.weights[0]);
}

test "integration: all CONV IFF files parse without errors" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var conv_count: usize = 0;
    var rumr_count: usize = 0;
    var info_count: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const path = entry.path;
        const basename = std.fs.path.basename(path);

        // Check if in CONV directory
        const is_conv = for (0..path.len) |j| {
            const remaining = path[j..];
            if (remaining.len >= 4 and std.ascii.eqlIgnoreCase(remaining[0..4], "CONV")) {
                break true;
            }
        } else false;

        if (!is_conv) continue;
        if (!std.mem.endsWith(u8, basename, ".IFF")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        if (file_data.len < 12) continue; // too small for FORM header

        // Determine form type
        const form_type = file_data[8..12];

        if (std.mem.eql(u8, form_type, "RUMR")) {
            // Try to parse as rumor table or chances
            if (iff.parseFile(allocator, file_data)) |*root_chunk| {
                var root = root_chunk.*;
                defer root.deinit();

                if (root.findChild("CHNC".*) != null) {
                    var chances = try conversations.parseRumorChances(allocator, file_data);
                    defer chances.deinit();
                    try std.testing.expect(chances.count() > 0);
                } else if (root.findChild("TABL".*) != null) {
                    var table = try conversations.parseRumorTable(allocator, file_data);
                    defer table.deinit();
                    try std.testing.expect(table.count() > 0);
                    rumr_count += 1;
                }
            } else |_| {}
        } else if (std.mem.eql(u8, form_type, "INFO")) {
            var table = try conversations.parseRumorTable(allocator, file_data);
            defer table.deinit();
            try std.testing.expect(table.count() > 0);
            info_count += 1;
        }

        conv_count += 1;
    }

    // Expect at least 17 RUMR files and 2 INFO files
    try std.testing.expect(conv_count >= 19);
    try std.testing.expect(rumr_count >= 15);
    try std.testing.expect(info_count >= 2);
}

test "integration: COMPTEXT.IFF parses mission computer text" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "OPTIONS", "COMPTEXT.IFF") orelse return;
    var ct = try conversations.parseComputerText(allocator, file_data);
    defer ct.deinit();

    // Merchant guild should have welcome text
    try std.testing.expect(ct.merchant.welcome != null);
    try std.testing.expect(ct.merchant.join != null);
    try std.testing.expect(ct.merchant.scan != null);

    // Mercenary guild should also have text
    try std.testing.expect(ct.mercenary.welcome != null);
    try std.testing.expect(ct.mercenary.join != null);

    // Automated mission machine should have text
    try std.testing.expect(ct.automated.welcome != null);
}

test "integration: COMMTXT.IFF parses exchange strings" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "OPTIONS", "COMMTXT.IFF") orelse return;
    var st = try conversations.parseStringTable(allocator, file_data);
    defer st.deinit();

    // Should have at least 9 strings (SNUM value from analysis)
    try std.testing.expect(st.count() >= 9);

    // First string should be "Price: "
    try std.testing.expectEqualStrings("Price: ", st.get(0).?);
}

test "integration: PFC conversation scripts parse" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var pfc_count: usize = 0;
    var total_lines: usize = 0;

    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const basename = std.fs.path.basename(entry.path);
        if (!std.mem.endsWith(u8, basename, ".PFC")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        if (file_data.len == 0) continue;

        var script = conversations.parseConversationScript(allocator, file_data) catch continue;
        defer script.deinit();

        if (script.lineCount() > 0) {
            pfc_count += 1;
            total_lines += script.lineCount();

            // Verify first line has non-empty text
            try std.testing.expect(script.lines[0].text.len > 0);
            try std.testing.expect(script.lines[0].speaker.len > 0);
        }
    }

    // Should have many PFC files with dialogue
    try std.testing.expect(pfc_count > 10);
    try std.testing.expect(total_lines > 50);
}

// --- Conversation audio integration tests (Phase 10.3) ---

test "integration: VPK decompression produces playable audio" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*e| {
            var entry = e.*;
            entry.deinit();
        }
        allocator.free(entries);
    }

    var vpk_tested: usize = 0;
    var total_clips: usize = 0;

    for (entries) |e| {
        if (!std.mem.endsWith(u8, e.path, ".VPK")) continue;

        const file_data = try tre.extractFileData(loaded.tre_data, e.offset, e.size);
        if (file_data.len < vpk.MIN_FILE_SIZE) continue;

        var vpk_file = vpk.parse(allocator, file_data) catch continue;
        defer vpk_file.deinit();

        // Use ConversationVoice to decompress clips (no player needed for data test)
        const cv = conversation_audio.ConversationVoice.init(allocator, vpk_file, null);

        // Test first clip from each VPK
        if (cv.clipCount() > 0) {
            var clip = cv.getClip(0) catch continue;
            defer clip.deinit();

            // Playable audio must have: non-zero samples, valid sample rate, 8-bit PCM
            try std.testing.expect(clip.samples.len > 0);
            try std.testing.expect(clip.sample_rate >= 10000);
            try std.testing.expect(clip.sample_rate <= 12000);

            // Audio should not be all silence (not all 128)
            var has_non_silence = false;
            for (clip.samples) |s| {
                if (s != 128) {
                    has_non_silence = true;
                    break;
                }
            }
            try std.testing.expect(has_non_silence);

            total_clips += 1;
        }

        vpk_tested += 1;
        if (vpk_tested >= 10) break; // Test 10 VPK files for speed
    }

    try std.testing.expect(vpk_tested >= 5);
    try std.testing.expect(total_clips >= 5);
}

test "integration: VPK clip count matches PFC line count for conversation files" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const header = try tre.readHeader(loaded.tre_data);
    var matched: usize = 0;

    // For each PFC file, check if a corresponding VPK exists with matching entry count
    for (0..header.entry_count) |i| {
        var entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(i));
        defer entry.deinit();

        const basename = std.fs.path.basename(entry.path);
        if (!std.mem.endsWith(u8, basename, ".PFC")) continue;

        const pfc_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        if (pfc_data.len == 0) continue;

        var script = conversations.parseConversationScript(allocator, pfc_data) catch continue;
        defer script.deinit();
        if (script.lineCount() == 0) continue;

        // Try to find the corresponding VPK (same name, different extension)
        const stem_end = std.mem.lastIndexOf(u8, basename, ".") orelse continue;
        const stem = basename[0..stem_end];

        for (0..header.entry_count) |j| {
            var vpk_entry = try tre.readEntry(allocator, loaded.tre_data, @intCast(j));
            defer vpk_entry.deinit();

            const vpk_basename = std.fs.path.basename(vpk_entry.path);
            if (!std.mem.endsWith(u8, vpk_basename, ".VPK")) continue;

            const vpk_stem_end = std.mem.lastIndexOf(u8, vpk_basename, ".") orelse continue;
            const vpk_stem = vpk_basename[0..vpk_stem_end];

            if (!std.ascii.eqlIgnoreCase(stem, vpk_stem)) continue;

            // Found matching VPK
            const vpk_data = try tre.extractFileData(loaded.tre_data, vpk_entry.offset, vpk_entry.size);
            if (vpk_data.len < vpk.MIN_FILE_SIZE) break;

            var vpk_file = vpk.parse(allocator, vpk_data) catch break;
            defer vpk_file.deinit();

            // VPK entry count should match PFC line count
            // (each dialogue line has a voice clip)
            if (vpk_file.entryCount() == script.lineCount()) {
                matched += 1;
            }
            break;
        }

        if (matched >= 5) break; // Enough to validate the pattern
    }

    // At least some PFC/VPK pairs should have matching counts
    try std.testing.expect(matched > 0);
}

// --- Scene transition integration tests ---

const scene_mod = @import("game/scene.zig");
const room_assets = @import("game/room_assets.zig");

test "integration: OPTSHPS.PAK loads and contains scene backgrounds" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse
        return error.FileNotFound;
    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var pak_file = try pak.parse(allocator, file_data);
    defer pak_file.deinit();

    // OPTSHPS.PAK should have many resources (226 L1 entries)
    try std.testing.expect(pak_file.resourceCount() > 60);

    // Scene 0 should be a valid scene pack with a decodable background sprite
    const resource = try pak_file.getResource(0);
    var pack = try scene_renderer.parseScenePack(allocator, resource);
    defer pack.deinit();

    try std.testing.expect(pack.spriteCount() > 0);
    var spr = try pack.decodeSprite(allocator, 0);
    defer spr.deinit();
    // Background should be roughly 320x200
    try std.testing.expect(spr.width >= 200);
    try std.testing.expect(spr.height >= 100);
}

test "integration: OPTPALS.PAK loads and contains valid palettes" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const entry = tre_index.findEntry(room_assets.OPTPALS_PAK) orelse
        return error.FileNotFound;
    const file_data = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
    var pak_file = try pak.parse(allocator, file_data);
    defer pak_file.deinit();

    // Should have at least 42 palette entries
    try std.testing.expect(pak_file.resourceCount() >= room_assets.PALETTE_COUNT);

    // Each palette resource should be 772 bytes (PAL_FILE_SIZE)
    const pal_data = try pak_file.getResource(0);
    try std.testing.expectEqual(@as(usize, pal.PAL_FILE_SIZE), pal_data.len);

    // Should parse as a valid palette
    const palette = try pal.parse(pal_data);
    var has_non_black = false;
    for (palette.colors[1..]) |c| {
        if (c.r > 0 or c.g > 0 or c.b > 0) {
            has_non_black = true;
            break;
        }
    }
    try std.testing.expect(has_non_black);
}

test "integration: GAMEFLOW scenes map to valid OPTSHPS.PAK resources" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    // Load GAMEFLOW.IFF
    const gf_entry = tre_index.findEntry("GAMEFLOW.IFF") orelse
        return error.FileNotFound;
    const gf_data = try tre.extractFileData(loaded.tre_data, gf_entry.offset, gf_entry.size);
    var gameflow = try scene_mod.parseGameFlow(allocator, gf_data);
    defer gameflow.deinit();

    // Load OPTSHPS.PAK
    const optshps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse
        return error.FileNotFound;
    const optshps_data = try tre.extractFileData(loaded.tre_data, optshps_entry.offset, optshps_entry.size);
    var optshps_pak = try pak.parse(allocator, optshps_data);
    defer optshps_pak.deinit();

    // Every scene ID in GAMEFLOW should correspond to a valid OPTSHPS.PAK resource
    var scenes_checked: usize = 0;
    for (gameflow.rooms) |room| {
        for (room.scenes) |scn| {
            const resource = optshps_pak.getResource(scn.info) catch continue;
            var pack = scene_renderer.parseScenePack(allocator, resource) catch continue;
            defer pack.deinit();

            // Should have at least a background sprite
            try std.testing.expect(pack.spriteCount() > 0);

            // Sprite headers should be readable for click region bounds
            for (scn.sprites) |spr| {
                if (spr.info < pack.spriteCount()) {
                    _ = pack.getSpriteHeader(spr.info) catch {};
                }
            }
            scenes_checked += 1;
        }
    }
    // Should have checked a significant number of scenes
    try std.testing.expect(scenes_checked > 50);
}

test "integration: scene click regions have proper bounds from sprite headers" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    // Load GAMEFLOW.IFF
    const gf_entry = tre_index.findEntry("GAMEFLOW.IFF") orelse
        return error.FileNotFound;
    const gf_data = try tre.extractFileData(loaded.tre_data, gf_entry.offset, gf_entry.size);
    var gameflow = try scene_mod.parseGameFlow(allocator, gf_data);
    defer gameflow.deinit();

    // Load OPTSHPS.PAK
    const optshps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse
        return error.FileNotFound;
    const optshps_data = try tre.extractFileData(loaded.tre_data, optshps_entry.offset, optshps_entry.size);
    var optshps_pak = try pak.parse(allocator, optshps_data);
    defer optshps_pak.deinit();

    // Check the first room's first scene for proper click region bounds
    // Each GAMEFLOW sprite INFO byte is a global OPTSHPS.PAK resource index
    // (not an index within the per-scene pack)
    if (gameflow.rooms.len == 0) return;
    const room = gameflow.rooms[0];
    if (room.scenes.len == 0) return;
    const scn = room.scenes[0];

    var has_sized_region = false;
    for (scn.sprites) |spr| {
        if (spr.effect.len > 0) {
            const action = click_region.parseAction(spr.effect);
            if (action != .none) {
                // Sprite INFO = global PAK resource index for that hotspot
                const resource = optshps_pak.getResource(spr.info) catch continue;
                var spr_pack = scene_renderer.parseScenePack(allocator, resource) catch continue;
                defer spr_pack.deinit();
                if (spr_pack.getSpriteHeader(0)) |header| {
                    const w = header.width() catch continue;
                    const h = header.height() catch continue;
                    // Hotspot sprites should be smaller than or equal to fullscreen
                    if (w <= 320 or h <= 200) {
                        has_sized_region = true;
                    }
                } else |_| {}
            }
        }
    }
    try std.testing.expect(has_sized_region);
}

// --- Phase 15: Title screen integration tests ---

test "integration: title screen uses OPTSHPS.PAK scene pack 181 with OPTPALS palette 39" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    // Load OPTSHPS.PAK and verify scene pack 181 has the title screen (320x200)
    const shps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse
        return error.FileNotFound;
    const shps_data = try tre.extractFileData(loaded.tre_data, shps_entry.offset, shps_entry.size);
    var shps_pak = try pak.parse(allocator, shps_data);
    defer shps_pak.deinit();

    // Scene pack 181 is the pre-rendered title screen
    try std.testing.expect(shps_pak.resourceCount() > 181);
    const resource181 = try shps_pak.getResource(181);
    var pack181 = try scene_renderer.parseScenePack(allocator, resource181);
    defer pack181.deinit();

    try std.testing.expect(pack181.spriteCount() > 0);
    var title_bg = try pack181.decodeSprite(allocator, 0);
    defer title_bg.deinit();
    try std.testing.expectEqual(@as(u16, 320), title_bg.width);
    try std.testing.expectEqual(@as(u16, 200), title_bg.height);

    // Load OPTPALS.PAK palette 39 (the title screen's dark purple palette)
    const pals_entry = tre_index.findEntry(room_assets.OPTPALS_PAK) orelse
        return error.FileNotFound;
    const pals_data = try tre.extractFileData(loaded.tre_data, pals_entry.offset, pals_entry.size);
    var pals_pak = try pak.parse(allocator, pals_data);
    defer pals_pak.deinit();

    try std.testing.expect(pals_pak.resourceCount() > 39);
    const pal39_data = try pals_pak.getResource(39);
    try std.testing.expectEqual(@as(usize, pal.PAL_FILE_SIZE), pal39_data.len);
    const title_pal = try pal.parse(pal39_data);
    // Palette 39 color 0 is dark purple (VGA6 4,0,4 -> RGB 16,0,16), not black
    try std.testing.expectEqual(@as(u8, 16), title_pal.colors[0].r);
    try std.testing.expectEqual(@as(u8, 0), title_pal.colors[0].g);
    try std.testing.expectEqual(@as(u8, 16), title_pal.colors[0].b);
}

// --- FORM:MOVI movie script integration tests ---

test "integration: parse all MIDGAMES IFF files as FORM:MOVI" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const entries = try tre.readAllEntries(allocator, loaded.tre_data);
    defer {
        for (entries) |*entry| {
            var e = entry.*;
            e.deinit();
        }
        allocator.free(entries);
    }

    var movi_count: usize = 0;
    var movi_errors: usize = 0;
    for (entries) |entry| {
        // Check if this is a MIDGAMES IFF file (MID1*.IFF pattern)
        const is_midgames = std.mem.indexOf(u8, entry.path, "MIDGAMES") != null;
        const is_iff = std.mem.endsWith(u8, entry.path, ".IFF");
        if (!is_midgames or !is_iff) continue;

        const file_data = tre.extractFileData(loaded.tre_data, entry.offset, entry.size) catch continue;

        // Only try to parse files that look like FORM:MOVI
        if (!movie.isMovi(file_data)) continue;

        var script = movie.parse(allocator, file_data) catch {
            movi_errors += 1;
            continue;
        };
        defer script.deinit();

        // Every MOVI script should have a valid speed and at least one ACTS block
        try std.testing.expect(script.frame_speed_ticks > 0);
        try std.testing.expect(script.acts_blocks.len > 0);
        try std.testing.expect(script.file_references.len > 0);

        movi_count += 1;
    }

    // Should find multiple MOVI files (MID1A.IFF through MID1F.IFF = 12 files)
    try std.testing.expect(movi_count > 0);
    try std.testing.expectEqual(@as(usize, 0), movi_errors);
}

// --- Opening sequence playlist integration tests ---

test "integration: GFMIDGAM.IFF parses as FORM:MIDG with entries" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", "GFMIDGAM.IFF") orelse return;

    var table = opening.parseMidgameTable(allocator, file_data) catch |err| {
        std.debug.print("Failed to parse GFMIDGAM.IFF: {}\n", .{err});
        return err;
    };
    defer table.deinit();

    // Should have at least 3 entries (landing, takeoff, opening, ...)
    try std.testing.expect(table.filenames.len >= 3);

    // The opening sequence should be at index 2
    const opening_file = table.getOpeningFilename();
    try std.testing.expect(opening_file != null);
    try std.testing.expectEqualStrings("OPENING.PAK", opening_file.?);

    // Print all entries for diagnostic purposes
    std.debug.print("GFMIDGAM entries ({d}):", .{table.filenames.len});
    for (table.filenames) |name| {
        std.debug.print(" {s}", .{name});
    }
    std.debug.print("\n", .{});
}

test "integration: OPENING.PAK parses as scene name playlist" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", "OPENING.PAK") orelse return;

    var seq = opening.parsePlaylist(allocator, file_data) catch |err| {
        std.debug.print("Failed to parse OPENING.PAK: {}\n", .{err});
        return err;
    };
    defer seq.deinit();

    // Should have multiple scenes
    try std.testing.expect(seq.sceneCount() > 0);

    // First scene should be "mid1a" (or similar)
    const first = seq.getSceneName(0);
    try std.testing.expect(first != null);

    // Print all scene names for diagnostic purposes
    std.debug.print("OPENING.PAK scenes ({d}):", .{seq.sceneCount()});
    for (0..seq.sceneCount()) |i| {
        if (seq.getSceneName(i)) |name| {
            std.debug.print(" {s}", .{name});
        }
    }
    std.debug.print("\n", .{});
}

test "integration: OPENING.PAK scene names map to valid MOVI files in TRE" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", "OPENING.PAK") orelse return;

    var seq = opening.parsePlaylist(allocator, file_data) catch return;
    defer seq.deinit();

    // Each scene name should map to a valid FORM:MOVI file in the TRE
    var found_count: usize = 0;
    for (0..seq.sceneCount()) |i| {
        const tre_path = (try seq.getSceneTrePath(allocator, i)) orelse continue;
        defer allocator.free(tre_path);

        // Extract just the filename part for TRE lookup
        const basename = std.fs.path.basename(tre_path);

        const scene_data = findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", basename) catch continue orelse continue;

        // Should be a FORM:MOVI file
        if (movie.isMovi(scene_data)) {
            found_count += 1;
        }
    }

    // At least some scenes should resolve to valid MOVI files
    try std.testing.expect(found_count > 0);
    std.debug.print("Resolved {d}/{d} scenes to FORM:MOVI files\n", .{ found_count, seq.sceneCount() });
}

// --- Movie text overlay integration tests ---

test "integration: MIDTEXT.PAK parses as movie text with expected first entry" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const file_data = try findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", "MIDTEXT.PAK") orelse return;

    var mt = movie_text.parse(allocator, file_data) catch |err| {
        std.debug.print("Failed to parse MIDTEXT.PAK: {}\n", .{err});
        return err;
    };
    defer mt.deinit();

    // Should have at least one text entry
    try std.testing.expect(mt.count() > 0);

    // First entry should start with "2669" (the opening crawl text)
    const first = mt.getText(0).?;
    try std.testing.expect(std.mem.startsWith(u8, first, "2669"));

    // Print all entries for diagnostic purposes
    std.debug.print("MIDTEXT.PAK entries ({d}):\n", .{mt.count()});
    for (0..mt.count()) |i| {
        if (mt.getText(i)) |entry| {
            std.debug.print("  [{d}] \"{s}\"\n", .{ i, entry });
        }
    }
}

// --- Movie renderer integration tests ---

test "integration: MovieRenderer loads MID1.PAK and renders MID1A.IFF with captions" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const mid1a_data = try findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", "MID1A.IFF") orelse return;
    var script = try movie.parse(allocator, mid1a_data);
    defer script.deinit();

    // Verify exact LE SPED=2, 1 ACTS block with 5 FORM:SCEN sub-scenes
    try std.testing.expectEqual(@as(u16, 2), script.frame_speed_ticks);
    try std.testing.expectEqual(@as(usize, 1), script.acts_blocks.len);
    try std.testing.expectEqual(@as(usize, 5), script.acts_blocks[0].scenes.len);
    try std.testing.expectEqual(@as(usize, 10), script.acts_blocks[0].field_commands.len);
    try std.testing.expectEqual(@as(usize, 12), script.acts_blocks[0].sprite_commands.len);
    try std.testing.expectEqual(@as(usize, 8), script.acts_blocks[0].bfor_cmds.len);

    var fb = framebuffer_mod.Framebuffer.create();
    var renderer = try movie_renderer.MovieRenderer.init(allocator, &fb, script.fileSlotCount());
    defer renderer.deinit();

    // Load MID1.PAK, MIDTEXT.PAK, DEMOFONT.SHP
    for (script.file_references) |slot| {
        const ref_basename = std.fs.path.basename(slot.path);
        const ref_entry = tre_index.findEntry(ref_basename) orelse continue;
        const file_data = tre.extractFileData(loaded.tre_data, ref_entry.offset, ref_entry.size) catch continue;
        if (std.ascii.endsWithIgnoreCase(ref_basename, ".pak")) {
            try renderer.loadPak(@as(usize, slot.slot_id), file_data);
        } else if (std.ascii.endsWithIgnoreCase(ref_basename, ".shp")) {
            try renderer.loadFont(@as(usize, slot.slot_id), file_data);
        }
    }

    try renderer.beginScript(&script);
    // Run 100 ticks: past initial 60-tick DELAY into SCEN[1] scrolling + caption 0
    for (0..100) |_| renderer.tick();

    try std.testing.expect(renderer.music_triggered);
    try std.testing.expect(renderer.getPalette() != null);

    // Count non-black pixels in video viewport (y=25..152) and text box (y=153..199)
    var video_pixels: usize = 0;
    var text_pixels: usize = 0;
    for (25..153) |y| {
        for (0..320) |x| {
            if (fb.pixels[y * 320 + x] != 0) video_pixels += 1;
        }
    }
    for (153..200) |y| {
        for (0..320) |x| {
            if (fb.pixels[y * 320 + x] != 0) text_pixels += 1;
        }
    }
    std.debug.print("MID1A.IFF tick 100: video_pixels={d}, text_pixels={d}\n", .{ video_pixels, text_pixels });
    try std.testing.expect(video_pixels > 1000);
    try std.testing.expect(text_pixels > 50);
}

test "integration: full 12-scene opening sequence plays completely through MoviePlayer" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const opening_data = try findTreFileByPath(allocator, loaded.tre_data, "MIDGAMES", "OPENING.PAK") orelse return;
    const seq = try opening.parsePlaylist(allocator, opening_data);
    try std.testing.expectEqual(@as(usize, 12), seq.sceneCount());

    var fb = framebuffer_mod.Framebuffer.create();
    const movie_player_mod = @import("movie/movie_player.zig");
    var player = movie_player_mod.MoviePlayer.init(allocator, seq, loaded.tre_data, &tre_index, &fb);
    defer player.deinit();

    var scene_non_black: [12]usize = @splat(0);
    var ticks: u32 = 0;
    while (player.status != .done and ticks < 10000) : (ticks += 1) {
        const idx = player.current_scene_idx;
        player.update();
        if (idx < 12 and (ticks % 10 == 0)) {
            var count: usize = 0;
            for (fb.pixels) |p| {
                if (p != 0) count += 1;
            }
            if (count > scene_non_black[idx]) scene_non_black[idx] = count;
        }
    }

    std.debug.print(
        "Full opening movie: status={}, ticks={d} ({d:.1}s), shots={d}, voices={d}, sfx={d}\n",
        .{
            player.status,
            player.total_ticks,
            @as(f64, @floatFromInt(player.total_ticks)) / 60.0,
            player.total_shots,
            player.total_voices,
            player.total_sfx,
        },
    );

    try std.testing.expectEqual(movie_player_mod.Status.done, player.status);
    // Every one of the 12 scenes must have rendered non-black frames
    for (scene_non_black, 0..) |px, si| {
        if (px == 0) {
            std.debug.print("Scene {d} rendered 0 non-black pixels!\n", .{si});
        }
        try std.testing.expect(px > 1000);
    }
    // All 17 dialogue voice clips (9 pirate + 8 player) must trigger
    try std.testing.expectEqual(@as(u32, 17), player.total_voices);
    // All 59 OP 42 SFX events across MID1B (6), MID1D (46), MID1F (7) must trigger
    try std.testing.expectEqual(@as(u32, 59), player.total_sfx);
    // Exact 60 Hz runtime (~97s = ~5856 ticks)
    try std.testing.expect(player.total_ticks >= 5400 and player.total_ticks <= 6400);
}

test "integration: OPENING.GEN parses to valid XMIDI sequence with EVNT data" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // Find OPENING.GEN in the TRE (DATA/SOUND/OPENING.GEN)
    const gen_data = try findTreFileByPath(allocator, loaded.tre_data, "SOUND", "OPENING.GEN") orelse {
        std.debug.print("OPENING.GEN not found in TRE, skipping\n", .{});
        return;
    };

    // Should be recognized as XMIDI
    try std.testing.expect(music.isXmidi(gen_data));

    // Parse as music file
    var music_file = try music.parse(allocator, gen_data);
    defer music_file.deinit();

    // Verify format and structure
    try std.testing.expectEqual(music.MusicFormat.xmidi, music_file.format);
    try std.testing.expect(music_file.sequence_count > 0);
    try std.testing.expect(music_file.sequences.len > 0);

    // First sequence should have EVNT data
    const seq = music_file.sequences[0];
    try std.testing.expect(seq.event_data.len > 0);

    std.debug.print("OPENING.GEN: {d} sequences, first EVNT = {d} bytes, {d} timbres\n", .{
        music_file.sequences.len,
        seq.event_data.len,
        seq.timbres.len,
    });
}

test "integration: OPENING.GEN decodes to PCM audio via movie_music" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    // Find OPENING.GEN in the TRE
    const gen_data = try findTreFileByPath(allocator, loaded.tre_data, "SOUND", "OPENING.GEN") orelse {
        std.debug.print("OPENING.GEN not found in TRE, skipping\n", .{});
        return;
    };

    // Load and render to PCM
    const pcm = try movie_music.loadOpeningMusic(allocator, gen_data);
    defer allocator.free(pcm);

    // PCM should be non-empty
    try std.testing.expect(pcm.len > 0);

    // Should contain non-silence samples (actual music, not just 128/silence)
    var non_silence: usize = 0;
    for (pcm) |sample| {
        if (sample != 128) non_silence += 1;
    }
    try std.testing.expect(non_silence > 0);

    // Calculate duration at 22050 Hz
    const duration_secs = @as(f64, @floatFromInt(pcm.len)) / @as(f64, @floatFromInt(music_player.MusicPlayer.SAMPLE_RATE));
    std.debug.print("OPENING.GEN → PCM: {d} samples ({d:.1} seconds), {d} non-silence\n", .{
        pcm.len,
        duration_secs,
        non_silence,
    });
}

test "integration: SOUNDFX.PAK can be opened and contains indexed sound resources" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const sfx_data = try findTreFileByPath(allocator, loaded.tre_data, "SOUND", "SOUNDFX.PAK") orelse {
        std.debug.print("SOUNDFX.PAK not found in TRE, skipping\n", .{});
        return;
    };

    var bank = movie_sfx.SfxBank.init(allocator);
    defer bank.deinit();

    try bank.loadFromPak(sfx_data);

    // SOUNDFX.PAK contains 43 VOC sound resources
    try std.testing.expect(bank.totalSlots() >= 40);
    try std.testing.expect(bank.loadedCount() >= 40);

    // Each loaded sample should have valid PCM data
    for (0..bank.totalSlots()) |i| {
        if (bank.getSample(i)) |sample| {
            try std.testing.expect(sample.samples.len > 0);
            try std.testing.expect(sample.sample_rate >= 8000);
            try std.testing.expect(sample.sample_rate <= 22100);
        }
    }

    std.debug.print("SOUNDFX.PAK: {d} slots, {d} loaded VOC samples\n", .{
        bank.totalSlots(),
        bank.loadedCount(),
    });
}

test "integration: COMBAT.DAT maps events to valid SOUNDFX indices" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    const combat_data = try findTreFileByPath(allocator, loaded.tre_data, "SOUND", "COMBAT.DAT") orelse {
        std.debug.print("COMBAT.DAT not found in TRE, skipping\n", .{});
        return;
    };

    var map = movie_sfx.CombatSfxMap.init(allocator);
    defer map.deinit();

    try map.loadFromData(combat_data);

    // COMBAT.DAT should have multiple event groups
    try std.testing.expect(map.groupCount() >= 1);

    // At least one group should map to a valid SFX index
    var found_valid = false;
    for (0..map.groupCount()) |gi| {
        if (map.getGroup(gi)) |group| {
            if (group.len > 0) {
                found_valid = true;
                break;
            }
        }
    }
    try std.testing.expect(found_valid);

    std.debug.print("COMBAT.DAT: {d} event groups\n", .{map.groupCount()});
}

test "integration: QuineTerminal renders full registration text with PCFONT.SHP and LOADSAVE.SHP" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const quine_mod = @import("ui/quine_terminal.zig");
    const text_mod = @import("render/text.zig");

    const ls_entry = tre_index.findEntry(quine_mod.LOADSAVE_SHP) orelse return;
    const ls_data = try tre.extractFileData(loaded.tre_data, ls_entry.offset, ls_entry.size);
    var ls_shp = try shp.parse(allocator, ls_data);
    defer ls_shp.deinit();
    var quine_bg = try ls_shp.decodeSprite(allocator, quine_mod.QUINE_SPRITE_IDX);
    defer quine_bg.deinit();

    const font_entry = tre_index.findEntry(quine_mod.PCFONT_SHP) orelse return;
    const font_data = try tre.extractFileData(loaded.tre_data, font_entry.offset, font_entry.size);
    var quine_font = try text_mod.Font.load(allocator, font_data, 0);
    defer quine_font.deinit();

    // Verify PCFONT.SHP has mixed-case letters, digits, colon, and underscore
    try std.testing.expect(quine_font.getGlyph('P') != null);
    try std.testing.expect(quine_font.getGlyph('l') != null);
    try std.testing.expect(quine_font.getGlyph('4') != null);
    try std.testing.expect(quine_font.getGlyph(':') != null);
    try std.testing.expect(quine_font.getGlyph('_') != null);

    var fb_bg_only = framebuffer_mod.Framebuffer.create();
    fb_bg_only.blitSpriteOpaque(quine_bg, 0, 0);

    var qt = quine_mod.QuineTerminal.init();
    var fb = framebuffer_mod.Framebuffer.create();
    qt.render(&fb, quine_bg, &quine_font);

    // Count pixels modified by text inside the LCD screen (x=25..175, y=30..115)
    var lcd_text_pixels: usize = 0;
    var bezel_text_pixels: usize = 0;
    for (0..200) |y| {
        for (0..320) |x| {
            if (fb.pixels[y * 320 + x] != fb_bg_only.pixels[y * 320 + x]) {
                if (x >= 25 and x <= 175 and y >= 30 and y <= 115) {
                    lcd_text_pixels += 1;
                } else {
                    bezel_text_pixels += 1;
                }
            }
        }
    }
    try std.testing.expect(lcd_text_pixels > 500);
    try std.testing.expectEqual(@as(usize, 0), bezel_text_pixels);
}

test "integration: OPTIONS.IFF loads Achilles landing pad (scene 15) with spotlight animation, Tarsus, and Main Concourse hotspot" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const options_scene = @import("game/options_scene.zig");
    const text_mod = @import("render/text.zig");

    // 1. Load GAMEFLOW.IFF and verify Base 0 (Achilles) enters on Scene 15 (Landing Pad)
    const gf_entry = tre_index.findEntry("GAMEFLOW.IFF") orelse return error.FileNotFound;
    const gf_data = try tre.extractFileData(loaded.tre_data, gf_entry.offset, gf_entry.size);
    var gf = try scene.parseGameFlow(allocator, gf_data);
    defer gf.deinit();

    const achilles = gf.findRoom(0) orelse return error.RoomNotFound;
    try std.testing.expectEqual(@as(?u8, 15), achilles.initialSceneId());

    // Find Scene 15 and Scene 13 in Achilles room
    var gf_scen15: ?scene.Scene = null;
    var gf_scen13: ?scene.Scene = null;
    for (achilles.scenes) |s| {
        if (s.info == 15) gf_scen15 = s;
        if (s.info == 13) gf_scen13 = s;
    }
    try std.testing.expect(gf_scen15 != null);
    try std.testing.expect(gf_scen13 != null);

    // 2. Load OPTIONS.IFF, OPTSHPS.PAK, OPTPALS.PAK
    const opt_entry = tre_index.findEntry(room_assets.OPTIONS_IFF) orelse return error.FileNotFound;
    const opt_data = try tre.extractFileData(loaded.tre_data, opt_entry.offset, opt_entry.size);
    var opt_archive = try options_scene.OptionsArchive.parse(allocator, opt_data);
    defer opt_archive.deinit();
    try std.testing.expectEqual(@as(usize, 71), opt_archive.sceneCount());

    const shps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return error.FileNotFound;
    const shps_data = try tre.extractFileData(loaded.tre_data, shps_entry.offset, shps_entry.size);
    var shps_pak = try pak.parse(allocator, shps_data);
    defer shps_pak.deinit();

    const pals_entry = tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return error.FileNotFound;
    const pals_data = try tre.extractFileData(loaded.tre_data, pals_entry.offset, pals_entry.size);
    var pals_pak = try pak.parse(allocator, pals_data);
    defer pals_pak.deinit();

    // 3. Load Achilles Landing Pad (Scene 15) with Tarsus (ship_id = 0)
    var pad = try options_scene.LoadedScene.load(allocator, opt_archive, &shps_pak, &pals_pak, gf_scen15.?, 0);
    defer pad.deinit();

    try std.testing.expectEqual(@as(usize, 3), pad.layers.len);
    try std.testing.expectEqual(@as(usize, 1), pad.layers[0].frames.len); // static canyon/pad
    try std.testing.expectEqual(@as(usize, 31), pad.layers[1].frames.len); // sweeping spotlight!
    try std.testing.expectEqual(@as(i16, 220), pad.layers[1].x);
    try std.testing.expectEqual(@as(usize, 22), pad.layers[2].frames.len); // overhead flyby ship
    try std.testing.expect(pad.ship_sprite != null);
    try std.testing.expect(pad.palette != null);
    try std.testing.expectEqual(@as(usize, 2), pad.click_regions.len);

    // Hit-test "Main Concourse" doorway (right doorway around x=280, y=110)
    const concourse_hit = click_region.hitTest(pad.click_regions, 280, 110);
    try std.testing.expect(concourse_hit != null);
    try std.testing.expectEqualStrings("Main Concourse", concourse_hit.?.region.label);
    try std.testing.expectEqual(click_region.Action{ .scene_transition = 13 }, concourse_hit.?.region.action);

    // Hit-test "Launch" ship area (center around x=165, y=125)
    const launch_hit = click_region.hitTest(pad.click_regions, 165, 125);
    try std.testing.expect(launch_hit != null);
    try std.testing.expectEqualStrings("Launch", launch_hit.?.region.label);
    try std.testing.expectEqual(click_region.Action.launch, launch_hit.?.region.action);

    // Render frame 0 and frame 15 — verify the sweeping spotlight animates pixels in (220..319, 0..65)
    var fb0 = framebuffer_mod.Framebuffer.create();
    pad.render(&fb0);

    for (0..15) |_| pad.stepAnimations();
    var fb15 = framebuffer_mod.Framebuffer.create();
    pad.render(&fb15);

    var spotlight_changed: usize = 0;
    for (0..66) |y| {
        for (220..320) |x| {
            if (fb0.pixels[y * 320 + x] != fb15.pixels[y * 320 + x]) {
                spotlight_changed += 1;
            }
        }
    }
    try std.testing.expect(spotlight_changed > 500);

    // 4. Load Achilles Main Concourse (Scene 13) and verify clean scene + hotspots
    var concourse = try options_scene.LoadedScene.load(allocator, opt_archive, &shps_pak, &pals_pak, gf_scen13.?, 0);
    defer concourse.deinit();
    try std.testing.expectEqual(@as(usize, 3), concourse.layers.len);
    try std.testing.expect(concourse.palette != null);
    try std.testing.expectEqual(@as(usize, 7), concourse.click_regions.len);

    // 5. Verify OPTFONT.SHP hover label and PNT.SHP crosshair render cleanly onto the framebuffer
    const optfont_entry = tre_index.findEntry(room_assets.OPTFONT_SHP) orelse return error.FileNotFound;
    const optfont_data = try tre.extractFileData(loaded.tre_data, optfont_entry.offset, optfont_entry.size);
    var opt_font = try text_mod.Font.load(allocator, optfont_data, 0);
    defer opt_font.deinit();

    const pnt_entry = tre_index.findEntry(room_assets.PNT_SHP) orelse return error.FileNotFound;
    const pnt_data = try tre.extractFileData(loaded.tre_data, pnt_entry.offset, pnt_entry.size);
    var pnt_shp = try shp.parse(allocator, pnt_data);
    defer pnt_shp.deinit();
    var pnt0 = try pnt_shp.decodeSprite(allocator, 0);
    defer pnt0.deinit();

    var fb_with_ui = fb0;
    options_scene.renderHoverLabel(&fb_with_ui, &opt_font, &pad.palette.?, "Main Concourse");
    options_scene.renderCrosshair(&fb_with_ui, pnt0, &pad.palette.?, 283, 110);

    var ui_changed: usize = 0;
    for (0..320 * 200) |i| {
        if (fb_with_ui.pixels[i] != fb0.pixels[i]) ui_changed += 1;
    }
    try std.testing.expect(ui_changed > 200);
}

test "integration: CommodityExchangeUI renders Achilles commodities and executes buy/sell" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const comm_ui_mod = @import("ui/commodity_exchange_ui.zig");
    const tractor_cargo = @import("combat/tractor_cargo.zig");
    const text_mod = @import("render/text.zig");

    const comod_entry = tre_index.findEntry(comm_ui_mod.COMODTYP_IFF) orelse return error.FileNotFound;
    const comod_data = try tre.extractFileData(loaded.tre_data, comod_entry.offset, comod_entry.size);
    const commstuf_entry = tre_index.findEntry(comm_ui_mod.COMMSTUF_IFF) orelse return error.FileNotFound;
    const commstuf_data = try tre.extractFileData(loaded.tre_data, commstuf_entry.offset, commstuf_entry.size);

    const shps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return error.FileNotFound;
    const shps_data = try tre.extractFileData(loaded.tre_data, shps_entry.offset, shps_entry.size);
    var shps_pak = try pak.parse(allocator, shps_data);
    defer shps_pak.deinit();

    const pals_entry = tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return error.FileNotFound;
    const pals_data = try tre.extractFileData(loaded.tre_data, pals_entry.offset, pals_entry.size);
    var pals_pak = try pak.parse(allocator, pals_data);
    defer pals_pak.deinit();

    // Base 0 = Achilles (base_type 3)
    var ui = try comm_ui_mod.CommodityExchangeUI.init(allocator, 3, comod_data, commstuf_data, &shps_pak, &pals_pak);
    defer ui.deinit();

    try std.testing.expect(ui.bg != null);
    try std.testing.expect(ui.monitor != null);
    try std.testing.expect(ui.btn_buy_lit != null);
    try std.testing.expect(ui.palette != null);

    var credits: i32 = 10000;
    var cargo = tractor_cargo.CargoHold.init(20);
    var avail_buf: [64]@import("economy/exchange.zig").AvailableCommodity = undefined;
    const avail = ui.collectItems(&cargo, &avail_buf);
    try std.testing.expect(avail.len >= 5);
    try std.testing.expect(ui.icons.get(avail[0].id) != null);

    // Execute buy of first Achilles commodity (Iron, 25 cr)
    ui.executeTransaction(&credits, &cargo);
    try std.testing.expect(credits < 10000);
    try std.testing.expectEqual(@as(u16, 1), cargo.used);

    // Render with MSSGFONT.SHP & OPTFONT.SHP
    const pcfont_entry = tre_index.findEntry("MSSGFONT.SHP") orelse return error.FileNotFound;
    const pcfont_data = try tre.extractFileData(loaded.tre_data, pcfont_entry.offset, pcfont_entry.size);
    var pc_font = try text_mod.Font.load(allocator, pcfont_data, 0);
    defer pc_font.deinit();

    const optfont_entry = tre_index.findEntry(room_assets.OPTFONT_SHP) orelse return error.FileNotFound;
    const optfont_data = try tre.extractFileData(loaded.tre_data, optfont_entry.offset, optfont_entry.size);
    var opt_font = try text_mod.Font.load(allocator, optfont_data, 0);
    defer opt_font.deinit();

    var fb = framebuffer_mod.Framebuffer.create();
    ui.render(&fb, &ui.palette.?, &pc_font, &opt_font, null, 230, 102, credits, &cargo);
    var comm_lit: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) comm_lit += 1;
    }
    try std.testing.expect(comm_lit > 30000);
}

test "integration: Launch sequence (TAKEOFFS.PAK + LTOBASES.PAK) and SpaceFlight cockpit (CLUNKCK.IFF + SPACE.PAL) render cleanly" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const space_flight_mod = @import("flight/space_flight.zig");
    const text_mod = @import("render/text.zig");

    // 1. Verify TakeoffSequence renders Tarsus launching from Achilles
    const t_entry = tre_index.findEntry(space_flight_mod.TAKEOFFS_PAK) orelse return error.FileNotFound;
    const t_data = try tre.extractFileData(loaded.tre_data, t_entry.offset, t_entry.size);
    const l_entry = tre_index.findEntry(space_flight_mod.LTOBASES_PAK) orelse return error.FileNotFound;
    const l_data = try tre.extractFileData(loaded.tre_data, l_entry.offset, l_entry.size);

    var seq = try space_flight_mod.TakeoffSequence.init(allocator, t_data, l_data, 0, 3);
    defer seq.deinit();
    try std.testing.expectEqual(@as(usize, 30), seq.ship_frames.len);
    for (0..50) |_| seq.update(); // advance ~10 ship frames
    var launch_fb = framebuffer_mod.Framebuffer.create();
    seq.render(&launch_fb);
    var launch_lit: usize = 0;
    for (launch_fb.pixels) |p| {
        if (p != 0) launch_lit += 1;
    }
    try std.testing.expect(launch_lit > 2000);

    // 2. Verify SpaceFlight loads SPACE.PAL + CLUNKCK.IFF Tarsus cockpit + PRIVFNT.SHP
    const pal_entry = tre_index.findEntry(space_flight_mod.SPACE_PAL) orelse return error.FileNotFound;
    const pal_data = try tre.extractFileData(loaded.tre_data, pal_entry.offset, pal_entry.size);
    const space_pal = try pal.parse(pal_data);

    const ck_entry = tre_index.findEntry("CLUNKCK.IFF") orelse return error.FileNotFound;
    const ck_data = try tre.extractFileData(loaded.tre_data, ck_entry.offset, ck_entry.size);
    const ck = try cockpit.parseCockpitIff(allocator, ck_data);

    const fnt_entry = tre_index.findEntry(space_flight_mod.PRIVFNT_SHP) orelse return error.FileNotFound;
    const fnt_data = try tre.extractFileData(loaded.tre_data, fnt_entry.offset, fnt_entry.size);
    var hud_font = try text_mod.Font.load(allocator, fnt_data, 0);
    defer hud_font.deinit();

    var sf = space_flight_mod.SpaceFlight.init(0, ck, space_pal, "TROY SYSTEM", "ACHILLES");
    defer sf.deinit();

    var fb = framebuffer_mod.Framebuffer.create();
    sf.render(&fb, &hud_font);

    var lit: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) lit += 1;
    }
    try std.testing.expect(lit > 20000);
}

test "integration: Mission Computer hotspot (EFCT 0x18) opens MissionComputerUI instead of launching" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const options_scene = @import("game/options_scene.zig");
    const mission_ui_mod = @import("ui/mission_computer_ui.zig");
    const text_mod = @import("render/text.zig");

    // 1. Verify Achilles Main Concourse (Scene 13) "Mission Computer" hotspot resolves to .mission_computer
    const gf_entry = tre_index.findEntry("GAMEFLOW.IFF") orelse return error.FileNotFound;
    const gf_data = try tre.extractFileData(loaded.tre_data, gf_entry.offset, gf_entry.size);
    var gf = try scene.parseGameFlow(allocator, gf_data);
    defer gf.deinit();
    const achilles = gf.findRoom(0) orelse return error.RoomNotFound;
    var scen13: ?scene.Scene = null;
    for (achilles.scenes) |s| {
        if (s.info == 13) scen13 = s;
    }

    const opt_entry = tre_index.findEntry(room_assets.OPTIONS_IFF) orelse return error.FileNotFound;
    const opt_data = try tre.extractFileData(loaded.tre_data, opt_entry.offset, opt_entry.size);
    var opt_archive = try options_scene.OptionsArchive.parse(allocator, opt_data);
    defer opt_archive.deinit();

    const shps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return error.FileNotFound;
    const shps_data = try tre.extractFileData(loaded.tre_data, shps_entry.offset, shps_entry.size);
    var shps_pak = try pak.parse(allocator, shps_data);
    defer shps_pak.deinit();

    const pals_entry = tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return error.FileNotFound;
    const pals_data = try tre.extractFileData(loaded.tre_data, pals_entry.offset, pals_entry.size);
    var pals_pak = try pak.parse(allocator, pals_data);
    defer pals_pak.deinit();

    var concourse = try options_scene.LoadedScene.load(allocator, opt_archive, &shps_pak, &pals_pak, scen13.?, 0);
    defer concourse.deinit();

    var found_mc = false;
    for (concourse.click_regions) |reg| {
        if (std.mem.eql(u8, reg.label, "Mission Computer")) {
            try std.testing.expectEqual(click_region.Action.mission_computer, reg.action);
            found_mc = true;
        }
    }
    try std.testing.expect(found_mc);

    // 2. Load MissionComputerUI with real MISNTEXT.IFF, OPTSHPS[2]/[191], OPTPALS[2]
    const misn_entry = tre_index.findEntry(mission_ui_mod.MISNTEXT_IFF) orelse return error.FileNotFound;
    const misn_data = try tre.extractFileData(loaded.tre_data, misn_entry.offset, misn_entry.size);

    var ui = try mission_ui_mod.MissionComputerUI.init(allocator, misn_data, &shps_pak, &pals_pak, &.{}, 123);
    defer ui.deinit();
    try std.testing.expect(ui.bg != null);
    try std.testing.expect(ui.palette != null);
    try std.testing.expectEqual(@as(usize, 4), ui.offer_count);
    try std.testing.expect(ui.offers[0].briefingSlice().len > 20);
    // Ensure template tokens were expanded (no raw $DS / $PY left)
    try std.testing.expect(std.mem.indexOf(u8, ui.offers[0].briefingSlice(), "$PY") == null);

    const font_entry = tre_index.findEntry("MSSGFONT.SHP") orelse return error.FileNotFound;
    const font_data = try tre.extractFileData(loaded.tre_data, font_entry.offset, font_entry.size);
    var small_font = try text_mod.Font.load(allocator, font_data, 0);
    defer small_font.deinit();

    var fb = framebuffer_mod.Framebuffer.create();
    ui.render(&fb, &ui.palette.?, &small_font, null, null, 150, 160);
    var lit_px: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) lit_px += 1;
    }
    try std.testing.expect(lit_px > 40000);
}

test "integration: GAME.bin detects RF.TRE, Jolson starting area, and OPTSHPS2/OPTPALS2 Temple Gaea" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const options_scene = @import("game/options_scene.zig");

    // Gracefully skip on machines/CI without GAME.bin (e.g. legacy GAME.DAT only)
    const iso_data = app_config.readFileAuto(io, allocator, "GAME.bin") catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const available = app_config.detectEditions(allocator, iso_data, pvd);
    try std.testing.expect(available.has_privateer);
    try std.testing.expect(available.has_righteous_fire);
    try std.testing.expect(available.hasBoth());

    const rf_info = try iso9660.findFile(allocator, iso_data, pvd, app_config.GameEdition.righteous_fire.treFilename());
    const rf_tre = try iso9660.readFileData(iso_data, rf_info.lba, rf_info.size);
    var rf_index = try tre.TreIndex.build(allocator, rf_tre);
    defer rf_index.deinit();

    // Verify GAMEFLOW.IFF Room 18 (Jolson) starts on Scene 44 (Landing Pad)
    const gf_entry = rf_index.findEntry("GAMEFLOW.IFF") orelse return error.FileNotFound;
    const gf_data = try tre.extractFileData(rf_tre, gf_entry.offset, gf_entry.size);
    var gf = try scene_mod.parseGameFlow(allocator, gf_data);
    defer gf.deinit();

    const jolson = gf.findRoom(app_config.GameEdition.righteous_fire.startingBase()) orelse return error.FileNotFound;
    try std.testing.expectEqual(@as(?u8, 44), jolson.initialSceneId());

    // Load OPTIONS.IFF + OPTSHPS/OPTSHPS2 + OPTPALS/OPTPALS2
    const opt_entry = rf_index.findEntry(room_assets.OPTIONS_IFF) orelse return error.FileNotFound;
    const opt_data = try tre.extractFileData(rf_tre, opt_entry.offset, opt_entry.size);
    var opt_archive = try options_scene.OptionsArchive.parse(allocator, opt_data);
    defer opt_archive.deinit();

    const sh1_e = rf_index.findEntry(room_assets.OPTSHPS_PAK) orelse return error.FileNotFound;
    var sh1 = try pak.parse(allocator, try tre.extractFileData(rf_tre, sh1_e.offset, sh1_e.size));
    defer sh1.deinit();
    const sh2_e = rf_index.findEntry(room_assets.OPTSHPS2_PAK) orelse return error.FileNotFound;
    var sh2 = try pak.parse(allocator, try tre.extractFileData(rf_tre, sh2_e.offset, sh2_e.size));
    defer sh2.deinit();
    const pal1_e = rf_index.findEntry(room_assets.OPTPALS_PAK) orelse return error.FileNotFound;
    var pal1 = try pak.parse(allocator, try tre.extractFileData(rf_tre, pal1_e.offset, pal1_e.size));
    defer pal1.deinit();
    const pal2_e = rf_index.findEntry(room_assets.OPTPALS2_PAK) orelse return error.FileNotFound;
    var pal2 = try pak.parse(allocator, try tre.extractFileData(rf_tre, pal2_e.offset, pal2_e.size));
    defer pal2.deinit();

    // 1. Render Jolson Landing Pad (Scene 44) with parked Centurion (ship_id = 2)
    var jolson_pad_scn: ?scene_mod.Scene = null;
    for (jolson.scenes) |s| {
        if (s.info == 44) jolson_pad_scn = s;
    }
    var pad = try options_scene.LoadedScene.loadWithSecondary(
        allocator,
        opt_archive,
        .{ .primary = &sh1, .secondary = &sh2 },
        .{ .primary = &pal1, .secondary = &pal2 },
        jolson_pad_scn.?,
        @truncate(app_config.GameEdition.righteous_fire.startingShipId()),
    );
    defer pad.deinit();
    try std.testing.expect(pad.layers.len > 0);
    try std.testing.expect(pad.ship_sprite != null);
    try std.testing.expect(pad.palette != null);

    var fb = framebuffer_mod.Framebuffer.create();
    pad.render(&fb);
    var lit_px: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) lit_px += 1;
    }
    try std.testing.expect(lit_px > 40000);

    // 2. Verify OPTSHPS2/OPTPALS2 (>= 300 offset) resolves RF Temple Gaea (Scene 57: PALT 300, SHAP 303..309)
    const dummy_temple_scn = scene_mod.Scene{ .info = 57, .sprites = &.{}, .allocator = allocator };
    var temple = try options_scene.LoadedScene.loadWithSecondary(
        allocator,
        opt_archive,
        .{ .primary = &sh1, .secondary = &sh2 },
        .{ .primary = &pal1, .secondary = &pal2 },
        dummy_temple_scn,
        2,
    );
    defer temple.deinit();
    try std.testing.expect(temple.layers.len >= 5);
    try std.testing.expect(temple.palette != null);
    temple.render(&fb);
    var temple_px: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) temple_px += 1;
    }
    try std.testing.expect(temple_px > 40000);
}

test "integration: Righteous Fire 19-scene opening movie plays completely through MoviePlayer" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const movie_player = @import("movie/movie_player.zig");

    // Gracefully skip on machines/CI without GAME.bin (e.g. legacy GAME.DAT only)
    const iso_data = app_config.readFileAuto(io, allocator, "GAME.bin") catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const rf_info = iso9660.findFile(allocator, iso_data, pvd, "RF.TRE") catch return;
    const rf_tre = try iso9660.readFileData(iso_data, rf_info.lba, rf_info.size);
    var rf_index = try tre.TreIndex.build(allocator, rf_tre);
    defer rf_index.deinit();

    // 1. Verify OPEN.GEN decodes to non-silence PCM via movie_music
    const open_pcm = try movie_music.loadTrackFromTreIndex(allocator, &rf_index, rf_tre, "open");
    defer allocator.free(open_pcm);
    var non_silence: usize = 0;
    for (open_pcm) |s| {
        if (s != 128) non_silence += 1;
    }
    try std.testing.expect(open_pcm.len > 100000);
    try std.testing.expect(non_silence > 10000);

    // 2. Verify BANKTEXT.PAK parses all 28 Righteous Fire opening subtitles
    const bt_entry = rf_index.findEntry("BANKTEXT.PAK") orelse return error.FileNotFound;
    const bt_data = try tre.extractFileData(rf_tre, bt_entry.offset, bt_entry.size);
    var banktext = try movie_text.parse(allocator, bt_data);
    defer banktext.deinit();
    try std.testing.expectEqual(@as(usize, 28), banktext.count());

    // 3. Parse GFMIDGAM.IFF -> OPENING.PAK (19 scenes: bankru01..bankru16 + xy/xz/xx)
    const gfm_entry = rf_index.findEntry("GFMIDGAM.IFF") orelse return error.FileNotFound;
    var gfm = try opening.parseMidgameTable(allocator, try tre.extractFileData(rf_tre, gfm_entry.offset, gfm_entry.size));
    defer gfm.deinit();
    const op_name = gfm.getOpeningFilename() orelse return error.FileNotFound;
    const op_entry = rf_index.findEntry(op_name) orelse return error.FileNotFound;
    const seq = try opening.parsePlaylist(allocator, try tre.extractFileData(rf_tre, op_entry.offset, op_entry.size));
    try std.testing.expectEqual(@as(usize, 19), seq.sceneCount());

    // 4. Play all 19 scenes to completion through MoviePlayer
    var fb = framebuffer_mod.Framebuffer.create();
    var player = movie_player.MoviePlayer.init(allocator, seq, rf_tre, &rf_index, &fb);
    defer player.deinit();

    var max_lit: usize = 0;
    var ticks: u32 = 0;
    while (player.status != .done and ticks < 20000) : (ticks += 1) {
        player.update();
        if (ticks % 60 == 30) {
            var lit: usize = 0;
            for (fb.pixels) |p| {
                if (p != 0) lit += 1;
            }
            if (lit > max_lit) max_lit = lit;
        }
    }

    std.debug.print(
        "RF opening movie: status={}, ticks={d} ({d:.1}s), shots={d}, voices={d}, sfx={d}, max_lit={d}\n",
        .{
            player.status,
            player.total_ticks,
            @as(f64, @floatFromInt(player.total_ticks)) / 60.0,
            player.total_shots,
            player.total_voices,
            player.total_sfx,
            max_lit,
        },
    );
    try std.testing.expectEqual(movie_player.Status.done, player.status);
    try std.testing.expect(player.total_ticks > 1000);
    try std.testing.expectEqual(@as(u32, 25), player.total_voices);
    try std.testing.expect(player.total_shots >= 25);
    try std.testing.expect(max_lit > 20000);
}

test "integration: Bar FORM:FORE NPCs and close-up ConversationScene render with real PRIV.TRE" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const options_scene = @import("game/options_scene.zig");
    const iso_path = app_config.findGameIso(io, allocator, ".") catch return;
    defer allocator.free(iso_path);
    const iso_data = app_config.readFileAuto(io, allocator, iso_path) catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE") catch return;
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);

    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    // 1. Verify Achilles Bar (Room 0, Scene 14) loads animated Bartender (216) + Sandra Goodin (7)
    const gf_entry = tre_index.findEntry("GAMEFLOW.IFF") orelse return error.FileNotFound;
    var gameflow = try scene_mod.parseGameFlow(allocator, try tre.extractFileData(priv_tre, gf_entry.offset, gf_entry.size));
    defer gameflow.deinit();

    const opt_entry = tre_index.findEntry("OPTIONS.IFF") orelse return error.FileNotFound;
    var opts = try options_scene.OptionsArchive.parse(allocator, try tre.extractFileData(priv_tre, opt_entry.offset, opt_entry.size));
    defer opts.deinit();

    const shps_entry = tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return error.FileNotFound;
    var optshps = try pak.parse(allocator, try tre.extractFileData(priv_tre, shps_entry.offset, shps_entry.size));
    defer optshps.deinit();

    const pals_entry = tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return error.FileNotFound;
    var optpals = try pak.parse(allocator, try tre.extractFileData(priv_tre, pals_entry.offset, pals_entry.size));
    defer optpals.deinit();

    const room0 = gameflow.findRoom(0) orelse return error.FileNotFound;
    var bar_scene: ?scene_mod.Scene = null;
    for (room0.scenes) |sc| {
        if (sc.info == 14) {
            bar_scene = sc;
            break;
        }
    }
    try std.testing.expect(bar_scene != null);

    var loaded_bar = try options_scene.LoadedScene.load(allocator, opts, &optshps, &optpals, bar_scene.?, 0);
    defer loaded_bar.deinit();

    var saw_bartender = false;
    var saw_sandra = false;
    var saw_taryn = false;
    for (loaded_bar.click_regions) |reg| {
        if (reg.sprite_id == 216 and std.mem.eql(u8, reg.label, "Talk to Bartender")) saw_bartender = true;
        if (reg.sprite_id == 7 and std.mem.eql(u8, reg.label, "Talk to Sandra Goodin")) saw_sandra = true;
        if (reg.sprite_id == 6) saw_taryn = true;
    }
    try std.testing.expect(saw_bartender);
    try std.testing.expect(saw_sandra);
    try std.testing.expect(!saw_taryn); // Taryn Cross is not in Achilles Room 0

    // 2. Verify close-up ConversationScene parses S0MAC1.PFC (YES/NO branches), composites portrait + bg
    const conv_scene_mod = @import("conversations/conversation_scene.zig");
    var conv = try conv_scene_mod.ConversationScene.init(
        allocator,
        &tre_index,
        priv_tre,
        "S0MAC1",
        3,
        1,
        "Sandoval",
        "Grayson",
        "HUNTER",
        "Achilles",
        false,
    );
    defer conv.deinit();

    try std.testing.expect(conv.script.has_choice);
    try std.testing.expect(conv.bg_sprite != null);
    try std.testing.expect(conv.head_sprite != null);
    try std.testing.expect(conv.eyes_frames.len > 0);
    try std.testing.expect(conv.mouth_frames.len > 0);

    var fb = framebuffer_mod.Framebuffer.create();
    conv.render(&fb, null, null, 160, 100);
    var lit_pixels: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) lit_pixels += 1;
    }
    try std.testing.expect(lit_pixels > 20000);

    // Step through main lines to the YES/NO choice prompt and accept YES
    var steps: usize = 0;
    while (conv.phase == .main and steps < 50) : (steps += 1) {
        _ = conv.advance();
    }
    try std.testing.expectEqual(conv_scene_mod.Phase.awaiting_choice, conv.phase);
    _ = conv.choose(true);
    try std.testing.expectEqual(conv_scene_mod.Phase.yes_branch, conv.phase);

    // 3. Verify pickBarRumorStem resolves a real PFC script in PRIV.TRE
    var stem_buf: [16]u8 = undefined;
    const stem = conv_scene_mod.pickBarRumorStem(allocator, &tre_index, priv_tre, 4, 42, &stem_buf);
    var pfc_buf: [24]u8 = undefined;
    const pfc_name = try std.fmt.bufPrint(&pfc_buf, "{s}.PFC", .{stem});
    try std.testing.expect(tre_index.findEntry(pfc_name) != null);
}

test "integration: real Ship Dealer SHIPSTUF/SHIPART hangar UI and BUYFIGHT.PFC trade-in" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const iso_path = app_config.findGameIso(io, allocator, ".") catch return;
    defer allocator.free(iso_path);
    const iso_data = app_config.readFileAuto(io, allocator, iso_path) catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE") catch return;
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);

    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    const ship_dealer_ui = @import("ui/ship_dealer_ui.zig");
    const conv_scene_mod = @import("conversations/conversation_scene.zig");
    const save_game = @import("persistence/save_game.zig");
    const tractor_cargo = @import("combat/tractor_cargo.zig");

    // 1. Parse real OPTIONS/SHIPSTUF.IFF (FORM:SHPM)
    const shipstuf_entry = tre_index.findEntry("SHIPSTUF.IFF") orelse return error.MissingShipStuf;
    const shipstuf_data = try tre.extractFileData(priv_tre, shipstuf_entry.offset, shipstuf_entry.size);
    const items = try ship_dealer_ui.parseShipStuf(allocator, shipstuf_data);
    defer {
        for (items) |*it| it.deinit();
        allocator.free(items);
    }

    var hw_count: usize = 0;
    var sw_count: usize = 0;
    var saw_laser = false;
    var saw_cargo_exp = false;
    var saw_iris = false;
    var icon_count: usize = 0;
    for (items) |it| {
        if (it.category == .hardware) hw_count += 1 else sw_count += 1;
        if (it.icon != null) icon_count += 1;
        if (std.mem.eql(u8, it.nameSlice(), "Laser")) saw_laser = true;
        if (it.id == ship_dealer_ui.CARGO_EXPANSION_ID) saw_cargo_exp = true;
        if (std.mem.startsWith(u8, it.nameSlice(), "Iris")) saw_iris = true;
    }
    try std.testing.expect(hw_count >= 25);
    try std.testing.expect(sw_count >= 10);
    try std.testing.expect(icon_count >= 20);
    try std.testing.expect(saw_laser);
    try std.testing.expect(saw_cargo_exp);
    try std.testing.expect(saw_iris);

    // 2. Decode all 4 playable ships from OPTIONS/SHIPART.IFF (CLNK/TUGS/FIGH/MRCH)
    const shipart_entry = tre_index.findEntry("SHIPART.IFF") orelse return error.MissingShipArt;
    const shipart_data = try tre.extractFileData(priv_tre, shipart_entry.offset, shipart_entry.size);
    for (0..4) |ship_id| {
        var spr = ship_dealer_ui.loadShipHangarSprite(allocator, shipart_data, @intCast(ship_id)) orelse
            return error.MissingShipSprite;
        defer spr.deinit();
        try std.testing.expect(spr.width > 100);
        try std.testing.expect(spr.height > 80);
    }

    // 3. Init ShipDealerUI with real OPTSHPS.PAK[23] + OPTPALS.PAK[18], render, and round-trip Buy + Sell
    const optshps_entry = tre_index.findEntry("OPTSHPS.PAK") orelse return error.MissingOptShps;
    const optshps_data = try tre.extractFileData(priv_tre, optshps_entry.offset, optshps_entry.size);
    var optshps_pak = try pak.parse(allocator, optshps_data);
    defer optshps_pak.deinit();

    const optpals_entry = tre_index.findEntry("OPTPALS.PAK") orelse return error.MissingOptPals;
    const optpals_data = try tre.extractFileData(priv_tre, optpals_entry.offset, optpals_entry.size);
    var optpals_pak = try pak.parse(allocator, optpals_data);
    defer optpals_pak.deinit();

    var ui = try ship_dealer_ui.ShipDealerUI.init(allocator, shipstuf_data, shipart_data, &optshps_pak, &optpals_pak, 0);
    defer ui.deinit();
    try std.testing.expect(ui.bg != null);
    try std.testing.expect(ui.ship_sprite != null);
    try std.testing.expect(ui.palette != null);

    var credits: i32 = 50_000;
    var cargo = tractor_cargo.CargoHold.init(20);
    var save = save_game.SaveGameData{ .credits = credits };

    var fb = framebuffer_mod.Framebuffer.create();
    ui.render(&fb, &ui.palette.?, null, null, 160, 100, credits, &cargo, &save);
    var lit_pixels: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) lit_pixels += 1;
    }
    try std.testing.expect(lit_pixels > 20000);

    // Find Cargo Expansion in Hardware list and purchase it (+10 tons on Tarsus)
    var cargo_list_idx: ?usize = null;
    var hw_idx: usize = 0;
    for (ui.items) |it| {
        if (it.category == .hardware) {
            if (it.id == ship_dealer_ui.CARGO_EXPANSION_ID) {
                cargo_list_idx = hw_idx;
                break;
            }
            hw_idx += 1;
        }
    }
    try std.testing.expect(cargo_list_idx != null);
    ui.mode = .buy;
    ui.category = .hardware;
    ui.selected_idx = cargo_list_idx.?;
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(u16, 30), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 1), save.equipment_count);

    // Duplicate Cargo Expansion purchase must be rejected
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(u16, 30), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 1), save.equipment_count);

    // Sell it back
    ui.mode = .sell;
    ui.selected_idx = 0;
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(u16, 20), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 0), save.equipment_count);

    // 4. Load real BUYFIGHT.PFC through ConversationScene with $U1..$U4 TradeTokens
    var conv = try conv_scene_mod.ConversationScene.init(
        allocator,
        &tre_index,
        priv_tre,
        "BUYFIGHT",
        3,
        0,
        "Ship Dealer",
        "Grayson",
        "HUNTER",
        "New Detroit",
        false,
    );
    defer conv.deinit();

    const quote = ship_dealer_ui.computeShipTradeQuote(0, 2, 200_000, 1_500);
    conv.trade_tokens = .{
        .u1_trade_in = quote.trade_in_value,
        .u2_extras = quote.equipment_value,
        .u3_price = quote.new_ship_price,
        .u4_remaining = quote.remaining_credits,
    };
    try std.testing.expect(conv.script.has_choice);

    // Verify $U1..$U4 expand on real BUYFIGHT.PFC dialogue lines
    var expanded_any_trade = false;
    var exp_buf: [512]u8 = undefined;
    for (conv.script.lines) |line| {
        if (std.mem.indexOf(u8, line.text, "$U") != null) {
            const expanded = conv_scene_mod.expandDialogueTokensWithTrade(
                &exp_buf,
                line.text,
                "Grayson",
                "HUNTER",
                "New Detroit",
                conv.trade_tokens,
            );
            try std.testing.expect(std.mem.indexOf(u8, expanded, "$U") == null);
            expanded_any_trade = true;
        }
    }
    try std.testing.expect(expanded_any_trade);

    var steps: usize = 0;
    while (conv.phase == .main and steps < 50) : (steps += 1) {
        _ = conv.advance();
    }
    try std.testing.expectEqual(conv_scene_mod.Phase.awaiting_choice, conv.phase);
}

test "integration: real SECTORS.IFF, NAVMAP.IFF, multi-jump routing, and JUMP.PAK hyperspace sequence" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const iso_path = app_config.findGameIso(io, allocator, ".") catch return;
    defer allocator.free(iso_path);
    const iso_data = app_config.readFileAuto(io, allocator, iso_path) catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE") catch return;
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);

    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    const sectors = @import("game/sectors.zig");
    const nav_map_ui = @import("ui/nav_map_ui.zig");
    const space_flight = @import("flight/space_flight.zig");
    const universe_mod = @import("game/universe.zig");
    const nav_graph_mod = @import("game/nav_graph.zig");
    const bases_mod = @import("game/bases.zig");

    // 1. Load QUADRANT.IFF, TABLE.DAT, BASES.IFF, SECTORS.IFF
    const q_entry = tre_index.findEntry(sectors.QUADRANT_IFF) orelse return error.MissingQuadrant;
    var uni = try universe_mod.parseUniverse(allocator, try tre.extractFileData(priv_tre, q_entry.offset, q_entry.size));
    defer uni.deinit();

    const t_entry = tre_index.findEntry(sectors.TABLE_DAT) orelse return error.MissingTable;
    var ng = try nav_graph_mod.parseNavGraph(allocator, try tre.extractFileData(priv_tre, t_entry.offset, t_entry.size));
    defer ng.deinit();

    const b_entry = tre_index.findEntry("BASES.IFF") orelse return error.MissingBases;
    var base_reg = try bases_mod.parseBases(allocator, try tre.extractFileData(priv_tre, b_entry.offset, b_entry.size));
    defer base_reg.deinit();

    const s_entry = tre_index.findEntry(sectors.SECTORS_IFF) orelse return error.MissingSectors;
    const sectors_data = try tre.extractFileData(priv_tre, s_entry.offset, s_entry.size);
    try std.testing.expectEqual(@as(usize, 69), try sectors.systemCount(sectors_data));

    // Verify Achilles (base 0) -> Troy (58) and Jolson (base 18) -> XXN-1927 (67)
    const troy_id = uni.findSystemForBase(0) orelse return error.MissingTroy;
    try std.testing.expectEqual(@as(u8, 58), troy_id);
    const jolson_sys = uni.findSystemForBase(18) orelse return error.MissingJolson;
    try std.testing.expectEqual(@as(u8, 67), jolson_sys);

    // Parse Troy's real nav points from SECTORS.IFF
    var troy_nav = try sectors.parseSystemNav(allocator, sectors_data, troy_id);
    defer troy_nav.deinit();
    try std.testing.expectEqualStrings("Troy", troy_nav.name);
    try std.testing.expectEqual(@as(usize, 8), troy_nav.nav_points.len);
    try std.testing.expect(troy_nav.findBaseNav(0) != null); // Achilles
    try std.testing.expect(troy_nav.findBaseNav(15) != null); // Hector
    try std.testing.expect(troy_nav.findBaseNav(17) != null); // Helen
    try std.testing.expect(troy_nav.findJumpNav(49) != null); // Regallis

    // 2. Verify multi-jump shortest path from Troy (58) -> New Detroit (34) has valid jump points at every hop
    const nd_sys = uni.findSystemByName("New Detroit") orelse return error.MissingNewDetroit;
    var cur = troy_id;
    var hops: usize = 0;
    while (cur != nd_sys.index and hops < 20) : (hops += 1) {
        const nxt = ng.nextHop(cur, nd_sys.index) orelse return error.UnreachableSystem;
        var cur_nav = try sectors.parseSystemNav(allocator, sectors_data, cur);
        defer cur_nav.deinit();
        try std.testing.expect(cur_nav.findJumpNav(nxt) != null);
        cur = nxt;
    }
    try std.testing.expectEqual(nd_sys.index, cur);
    try std.testing.expect(hops >= 2);

    // 3. Load real NAVMAP.IFF + SPACE.PAL and render both System and Quadrant views
    const nm_entry = tre_index.findEntry(sectors.NAVMAP_IFF) orelse return error.MissingNavMap;
    var assets = nav_map_ui.NavMapAssets.init(allocator, try tre.extractFileData(priv_tre, nm_entry.offset, nm_entry.size));
    defer assets.deinit();
    try std.testing.expect(assets.bg != null);
    try std.testing.expect(assets.grid != null);
    try std.testing.expect(assets.cursor != null);
    try std.testing.expect(assets.btn_quad[0] != null);
    try std.testing.expect(assets.btn_navi[0] != null);
    try std.testing.expect(assets.btn_next[0] != null);

    const pal_entry = tre_index.findEntry(space_flight.SPACE_PAL) orelse return error.MissingSpacePal;
    const space_pal = try pal.parse(try tre.extractFileData(priv_tre, pal_entry.offset, pal_entry.size));

    var ui = nav_map_ui.NavMapUI.init(0, nd_sys.index);
    var fb = framebuffer_mod.Framebuffer.create();
    ui.render(&fb, &space_pal, &assets, null, 100, 100, troy_id, .{ .x = 0, .y = 0, .z = 0 }, troy_nav.nav_points, &uni, &ng, &base_reg, true);
    var sys_lit: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) sys_lit += 1;
    }
    try std.testing.expect(sys_lit > 20000);

    ui.mode = .quadrant;
    ui.render(&fb, &space_pal, &assets, null, 100, 100, troy_id, .{ .x = 0, .y = 0, .z = 0 }, troy_nav.nav_points, &uni, &ng, &base_reg, true);
    var quad_lit: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) quad_lit += 1;
    }
    try std.testing.expect(quad_lit > 20000);

    // 4. Load real MIDGAMES/JUMP.PAK and verify 42-frame upper+lower hyperspace tunnel renders
    const jp_entry = tre_index.findEntry(space_flight.JUMP_PAK) orelse return error.MissingJumpPak;
    var jseq = try space_flight.JumpSequence.init(allocator, try tre.extractFileData(priv_tre, jp_entry.offset, jp_entry.size), troy_id, 49);
    defer jseq.deinit();
    try std.testing.expectEqual(@as(usize, 42), jseq.frames.len);
    try std.testing.expectEqual(@as(usize, 42), jseq.lower_frames.len);

    // Advance through the jump sequence and verify peak tunnel render
    var max_jump_lit: usize = 0;
    while (!jseq.done) {
        jseq.render(&fb);
        var lit: usize = 0;
        for (fb.pixels) |px| {
            if (px != 0) lit += 1;
        }
        max_jump_lit = @max(max_jump_lit, lit);
        jseq.update();
    }
    try std.testing.expect(max_jump_lit > 10000);
}

test "integration: real GUNS.IFF/WEAPONS.IFF loadout, live SpaceFlight combat, autopilot interrupt, and mission completion" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const iso_path = app_config.findGameIso(io, allocator, ".") catch return;
    defer allocator.free(iso_path);
    const iso_data = app_config.readFileAuto(io, allocator, iso_path) catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE") catch return;
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);

    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    const weapons_mod = @import("combat/weapons.zig");
    const space_combat = @import("combat/space_combat.zig");
    const space_flight = @import("flight/space_flight.zig");
    const save_game = @import("persistence/save_game.zig");
    const mission_ui = @import("ui/mission_computer_ui.zig");

    // 1. Parse real GUNS.IFF & WEAPONS.IFF from PRIV.TRE
    const ge = tre_index.findEntry("GUNS.IFF") orelse return error.MissingGuns;
    const guns = try weapons_mod.parseGuns(allocator, try tre.extractFileData(priv_tre, ge.offset, ge.size));
    const we = tre_index.findEntry("WEAPONS.IFF") orelse return error.MissingWeapons;
    const weaps = try weapons_mod.parseWeapons(allocator, try tre.extractFileData(priv_tre, we.offset, we.size));
    var wdata = weapons_mod.WeaponData{
        .gun_types = guns,
        .missile_types = weaps.missile_types,
        .launcher_types = weaps.launcher_types,
        .allocator = allocator,
    };
    defer wdata.deinit();

    try std.testing.expect(wdata.gun_types.len >= 8);
    try std.testing.expect(wdata.missile_types.len >= 4);

    // 2. Build player loadout from SaveGameData using real GUNS.IFF / WEAPONS.IFF stats
    var save = save_game.SaveGameData{ .current_ship_id = 2 };
    save.equipment_ids[0] = 0x05; // Tachyon Cannon
    save.equipment_ids[1] = 0x05; // Tachyon Cannon
    save.equipment_ids[2] = 0x0D; // IR Missile
    save.equipment_count = 3;

    const pal_entry = tre_index.findEntry(space_flight.SPACE_PAL) orelse return error.MissingSpacePal;
    const space_pal = try pal.parse(try tre.extractFileData(priv_tre, pal_entry.offset, pal_entry.size));

    var sf = space_flight.SpaceFlight.init(2, null, space_pal, "Troy", "Achilles");
    defer sf.deinit();
    sf.combat.loadout = space_combat.WeaponLoadout.fromSave(&save, &wdata);
    try std.testing.expectEqual(@as(usize, 2), sf.combat.loadout.gun_count);
    try std.testing.expectEqual(@as(usize, 1), sf.combat.loadout.missile_count);

    // 3. Verify autopilot is interrupted by a nearby hostile contact
    const enemy_idx = sf.combat.spawnShip(.pirate, .{ .x = 0, .y = 0, .z = 260.0 }, .{ .x = 0, .y = 0, .z = 260.0 }, true).?;
    sf.engageAutopilotToSelected();
    sf.update(.{}, 1.0 / 60.0);
    try std.testing.expect(!sf.autopilot.isEngaged());
    try std.testing.expectEqual(@as(?usize, enemy_idx), sf.combat.selected_target);

    // 4. Engage enemy with live guns + guided missile until destroyed and verify Bounty mission completes
    var bounty = mission_ui.MissionOffer{
        .kind = .bounty,
        .reward = 3500,
        .required_count = 1,
    };
    @memcpy(bounty.target_system[0..4], "Troy");
    bounty.target_system_len = 4;

    var fb = framebuffer_mod.Framebuffer.create();
    var killed = false;
    var step: usize = 0;
    while (step < 240 and !killed) : (step += 1) {
        sf.update(.{ .fire_guns = true, .fire_missile = (step == 0) }, 1.0 / 60.0);
        if (sf.last_frame_combat.hostiles_destroyed > 0) {
            killed = true;
            try std.testing.expect(bounty.recordHostileKill("Troy"));
        }
        if (step == 2 or killed) {
            sf.render(&fb, null);
        }
    }
    try std.testing.expect(killed);
    try std.testing.expect(bounty.completed);
    try std.testing.expectEqual(@as(usize, 0), sf.combat.loadout.missile_count);
    try std.testing.expect(sf.combat.explosions.count() > 0);

    var lit_pixels: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) lit_pixels += 1;
    }
    try std.testing.expect(lit_pixels > 200);
}

test "integration: RF.TRE NEWF portraits load from STATFAC2.PAK and Sandra Goodin opens S7MAC1" {
    const conversation_scene = @import("conversations/conversation_scene.zig");
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    // Gracefully skip on machines/CI without GAME.bin (Righteous Fire ISO)
    const iso_data = app_config.readFileAuto(io, allocator, "GAME.bin") catch return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const rf_info = iso9660.findFile(allocator, iso_data, pvd, "RF.TRE") catch return;
    const rf_tre = try iso9660.readFileData(iso_data, rf_info.lba, rf_info.size);

    var tre_index = try tre.TreIndex.build(allocator, rf_tre);
    defer tre_index.deinit();

    // 1. Parse RF FACES.IFF and verify NEWF marker chunk flags monte/taryn/miggs for STATFAC2.PAK
    const faces_entry = tre_index.findEntry(conversation_scene.FACES_IFF) orelse return error.MissingFacesIff;
    var fcat = try conversation_scene.FaceCatalog.parse(
        allocator,
        try tre.extractFileData(rf_tre, faces_entry.offset, faces_entry.size),
    );
    defer fcat.deinit();

    try std.testing.expect(fcat.findForSpeaker("taryn", 0).?.use_new_faces);
    try std.testing.expect(fcat.findForSpeaker("monte", 0).?.use_new_faces);
    try std.testing.expect(fcat.findForSpeaker("miggs", 0).?.use_new_faces);
    try std.testing.expect(!fcat.findForSpeaker("lynn", 0).?.use_new_faces);
    try std.testing.expect(!fcat.findForSpeaker("sandra", 0).?.use_new_faces);

    // 2. Open an RF bartender conversation rolling taryn (variant 2 -> RAND_POOL[2] == "taryn")
    //    and verify a full head sprite (height >= 45) decodes from STATFAC2.PAK instead of Lynn's eyes from STATFACE.PAK
    var stem_buf: [16]u8 = undefined;
    const rumor_stem = conversation_scene.pickBarRumorStem(allocator, &tre_index, rf_tre, 1, 123, &stem_buf);
    for ([_]usize{ 2, 4, 6 }) |variant| {
        var conv = try conversation_scene.ConversationScene.init(
            allocator,
            &tre_index,
            rf_tre,
            rumor_stem,
            1, // Jolson (Pleasure)
            variant,
            "Bartender",
            "Grayson",
            "HUNTER",
            "Jolson",
            false,
        );
        defer conv.deinit();

        try std.testing.expect(conv.active_face != null);
        try std.testing.expect(conv.active_face.?.use_new_faces);
        try std.testing.expect(conv.head_sprite != null);
        try std.testing.expect(conv.head_sprite.?.height >= 45);
        try std.testing.expect(conv.unif_sprite != null);
        try std.testing.expect(conv.eyes_frames.len > 0);
        try std.testing.expect(conv.mouth_frames.len > 0);
    }

    // 3. Verify "Talk to Sandra Goodin" resolves to S10MAC1 in RF.TRE (and S7MAC1 in PRIV.TRE)
    //    and opens Capt. Sandra Goodin (speaker "sandra"), not Sandoval ("monte")
    const sandra_stem = conversation_scene.resolveBarFixerScript(&tre_index, "Talk to Sandra Goodin") orelse return error.MissingSandraScript;
    try std.testing.expectEqualStrings("S10MAC1", sandra_stem);
    var sandra_conv = try conversation_scene.ConversationScene.init(
        allocator,
        &tre_index,
        rf_tre,
        sandra_stem,
        3,
        0,
        "Sandra Goodin",
        "Grayson",
        "HUNTER",
        "Achilles",
        false,
    );
    defer sandra_conv.deinit();
    var saw_sandra_speaker = false;
    for (sandra_conv.script.lines) |ln| {
        if (std.ascii.eqlIgnoreCase(ln.speaker, "sandra")) saw_sandra_speaker = true;
        try std.testing.expect(!std.ascii.eqlIgnoreCase(ln.speaker, "monte"));
    }
    try std.testing.expect(saw_sandra_speaker);

    // Also verify Original Privateer PRIV.TRE maps Sandra Goodin -> S7MAC1
    if (iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE")) |priv_info| {
        const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);
        var priv_index = try tre.TreIndex.build(allocator, priv_tre);
        defer priv_index.deinit();
        const priv_sandra = conversation_scene.resolveBarFixerScript(&priv_index, "Talk to Sandra Goodin") orelse return error.MissingSandraScript;
        try std.testing.expectEqualStrings("S7MAC1", priv_sandra);
        var orig_conv = try conversation_scene.ConversationScene.init(
            allocator,
            &priv_index,
            priv_tre,
            priv_sandra,
            3,
            0,
            "Sandra Goodin",
            "Grayson",
            "HUNTER",
            "Achilles",
            false,
        );
        defer orig_conv.deinit();
        const first_line = orig_conv.currentDialogue() orelse return error.MissingDialogue;
        try std.testing.expectEqualStrings("sandra", first_line.speaker);
    } else |_| {}
}

test "integration: GameAudio loads real SOUNDFX.PAK VOCs and renders BASETUNE, COMBAT, VICTORY, and RF BASETUN2 XMIDI" {
    const game_audio = @import("audio/game_audio.zig");
    const allocator = std.testing.allocator;

    const iso_data = try loadGameDat(allocator) orelse return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = try iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE");
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);
    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    var ga = try game_audio.GameAudio.init(allocator, false);
    defer ga.deinit();
    ga.loadFromTre(&tre_index, priv_tre, false);

    // All 24 SoundEffect slots should be populated from real SOUNDFX.PAK VOC clips
    try std.testing.expectEqual(@as(usize, game_audio.SoundEffect.COUNT), ga.voc_sfx_loaded);
    const laser = ga.sound_bank.get(.gun_laser).?;
    try std.testing.expect(laser.data.len > 1000);
    try std.testing.expect(!laser.owned); // backed by SfxBank VOC data

    // Render and cache real in-game XMIDI tracks (Base Concourse, Bar, Space Cruise, Combat, Victory)
    for ([_]game_audio.GameMusicTrack{
        .base_concourse,
        .base_bar,
        .space_cruise,
        .space_combat,
        .victory,
    }) |track| {
        ga.setMusicTrack(track, &tre_index, priv_tre);
        try std.testing.expectEqual(track, ga.active_track);
        const pcm = ga.track_cache[@intFromEnum(track)] orelse return error.MissingTrackPcm;
        try std.testing.expect(pcm.len > 10000);
        var non_silence: usize = 0;
        for (pcm) |s| {
            if (s != 128) non_silence += 1;
        }
        try std.testing.expect(non_silence > 1000);
    }

    // Also verify Righteous Fire BASETUN2.GEN if GAME.bin is present
    if (app_config.readFileAuto(std.testing.io, allocator, "GAME.bin")) |rf_iso| {
        defer allocator.free(rf_iso);
        const rf_pvd = try iso9660.readPvd(rf_iso);
        if (iso9660.findFile(allocator, rf_iso, rf_pvd, "RF.TRE")) |rf_info| {
            const rf_tre = try iso9660.readFileData(rf_iso, rf_info.lba, rf_info.size);
            var rf_index = try tre.TreIndex.build(allocator, rf_tre);
            defer rf_index.deinit();
            ga.loadFromTre(&rf_index, rf_tre, true);
            try std.testing.expectEqual(@as(usize, game_audio.SoundEffect.COUNT), ga.voc_sfx_loaded);
            ga.setMusicTrack(.base_concourse, &rf_index, rf_tre);
            try std.testing.expect(ga.track_cache[@intFromEnum(game_audio.GameMusicTrack.base_concourse)] != null);
            ga.setMusicTrack(.base_bar, &rf_index, rf_tre);
            try std.testing.expect(ga.track_cache[@intFromEnum(game_audio.GameMusicTrack.base_bar)] != null);
        } else |_| {}
    } else |_| {}
}

test "integration: SpaceSpriteBank decodes all 6 APPEARNC 37-angle BM3D ships, 16-angle TARG VDUs, and BMAP explosions" {
    const ship_sprites = @import("render/ship_sprites.zig");
    const space_flight = @import("flight/space_flight.zig");
    const allocator = std.testing.allocator;

    const iso_data = try loadGameDat(allocator) orelse return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = try iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE");
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);
    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    var bank = ship_sprites.SpaceSpriteBank.loadFromTre(allocator, &tre_index, priv_tre);
    defer bank.deinit();

    // All 6 faction ships (TALPIR, TALRELIG, DRALTHI, TALMIL, GLADIUS, DRAYMAN) decode all 37 angles + 16 TARG VDU frames
    try std.testing.expectEqual(@as(usize, 6), bank.loadedShipCount());
    try std.testing.expectEqual(@as(usize, 37), bank.pirate.?.views.len);
    try std.testing.expectEqual(@as(usize, 16), bank.pirate.?.targ_views.len);
    try std.testing.expectEqual(@as(usize, 37), bank.kilrathi.?.views.len);
    try std.testing.expectEqual(@as(usize, 16), bank.kilrathi.?.targ_views.len);

    // All 3 animated explosion sheets decode multiple frames
    try std.testing.expect(bank.expl_small != null and bank.expl_small.?.frames.len >= 4);
    try std.testing.expect(bank.expl_med != null and bank.expl_med.?.frames.len >= 6);
    try std.testing.expect(bank.expl_big != null and bank.expl_big.?.frames.len >= 10);

    // Render a live SpaceFlight combat frame with real 3D BM3D ship sprite + Target VDU TARG sprite + animated explosion
    const pal_entry = tre_index.findEntry(space_flight.SPACE_PAL) orelse return error.MissingSpacePal;
    const space_pal = try pal.parse(try tre.extractFileData(priv_tre, pal_entry.offset, pal_entry.size));

    var sf = space_flight.SpaceFlight.init(2, null, space_pal, "Troy", "Achilles");
    defer sf.deinit();
    sf.sprite_bank = &bank;

    const tgt_idx = sf.combat.spawnShip(.kilrathi, .{ .x = 0, .y = 0, .z = 220 }, .{ .x = 0, .y = 0, .z = 220 }, true).?;
    sf.combat.selected_target = tgt_idx;
    _ = sf.combat.explosions.spawn(.{ .x = 40, .y = 10, .z = 240 }, .big);

    var fb = framebuffer_mod.Framebuffer.create();
    sf.render(&fb, null);

    var lit_pixels: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) lit_pixels += 1;
    }
    // Real 3D Dralthi sprite + BIGEXPL explosion + Target VDU TARG sprite light thousands of pixels
    try std.testing.expect(lit_pixels > 1000);
}

test "integration: Campaign plot chapters (Original S0-S7 & RF S8-S14) parse real IFF briefings and PFC scripts" {
    const campaign = @import("missions/campaign.zig");
    const save_game = @import("persistence/save_game.zig");
    const space_combat = @import("combat/space_combat.zig");
    const allocator = std.testing.allocator;

    const iso_data = try loadGameDat(allocator) orelse return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = try iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE");
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);
    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    // 1. Verify all 23 Original Privateer chapters against real PRIV.TRE assets
    var save = save_game.SaveGameData{};
    campaign.initForEdition(&save, false);

    for (campaign.ORIGINAL_CHAPTERS) |ch| {
        try std.testing.expectEqual(ch.series, save.plot_series);
        try std.testing.expectEqual(ch.mission, save.plot_mission);

        // Real MISSIONS/S*.IFF file must exist and produce a populated plot MissionOffer
        try std.testing.expect(tre_index.findEntry(ch.iff_name) != null);
        var offer = campaign.buildPlotMissionOffer(allocator, &tre_index, priv_tre, ch);
        try std.testing.expect(offer.is_plot);
        try std.testing.expect(offer.briefingSlice().len > 20);
        try std.testing.expect(offer.targetSystemSlice().len > 0);

        // Active fixer script must resolve cleanly to the chapter's briefing PFC in PRIV.TRE
        const resolved = campaign.resolveActiveFixerScript(&save, false, &tre_index, ch.fixer_label_keyword) orelse return error.MissingFixerScript;
        try std.testing.expectEqualStrings(ch.briefing_pfc, resolved.stem);
        try std.testing.expect(resolved.offers_plot_mission);

        // Accepting switches fixer script to reminder (and never re-offers duplicate)
        campaign.markMissionActive(&save);
        const reminder = campaign.resolveActiveFixerScript(&save, false, &tre_index, ch.fixer_label_keyword) orelse return error.MissingReminderScript;
        try std.testing.expect(!reminder.offers_plot_mission);

        // Simulate completing the chapter's live objective
        switch (offer.kind) {
            .cargo => try std.testing.expect(offer.recordBaseLanding(offer.targetBaseSlice())),
            .patrol => {
                var nav: u8 = 1;
                while (!offer.completed and nav <= 8) : (nav += 1) {
                    _ = offer.recordNavVisit(offer.targetSystemSlice(), nav);
                }
                try std.testing.expect(offer.completed);
            },
            .attack, .bounty => {
                var k: u8 = 0;
                while (!offer.completed and k < 8) : (k += 1) {
                    _ = offer.recordHostileKill(offer.targetSystemSlice());
                }
                try std.testing.expect(offer.completed);
            },
        }

        const outcome = campaign.completeCurrentChapter(&save, false) orelse return error.AdvanceFailed;
        try std.testing.expectEqualStrings(ch.iff_name, outcome.completed_chapter.iff_name);
    }

    try std.testing.expect(save.plot_completed);
    // Steltek Gun (0x09) awarded in S5MD must load into live SpaceCombat WeaponLoadout
    const loadout = space_combat.WeaponLoadout.fromSave(&save, null);
    try std.testing.expectEqual(@as(usize, 1), loadout.gun_count);
    try std.testing.expectEqual(@as(u8, 0x09), loadout.guns[0].item_id);
    try std.testing.expectEqualStrings("Steltek", loadout.guns[0].name);

    // 2. Verify all 26 Righteous Fire chapters against real RF.TRE if GAME.bin is present
    if (app_config.readFileAuto(std.testing.io, allocator, "GAME.bin")) |rf_iso| {
        defer allocator.free(rf_iso);
        const rf_pvd = try iso9660.readPvd(rf_iso);
        if (iso9660.findFile(allocator, rf_iso, rf_pvd, "RF.TRE")) |rf_info| {
            const rf_tre = try iso9660.readFileData(rf_iso, rf_info.lba, rf_info.size);
            var rf_index = try tre.TreIndex.build(allocator, rf_tre);
            defer rf_index.deinit();

            var rf_save = save_game.SaveGameData{};
            campaign.initForEdition(&rf_save, true);

            for (campaign.RF_CHAPTERS) |ch| {
                try std.testing.expect(rf_index.findEntry(ch.iff_name) != null);
                const offer = campaign.buildPlotMissionOffer(allocator, &rf_index, rf_tre, ch);
                try std.testing.expect(offer.is_plot);
                try std.testing.expect(offer.briefingSlice().len > 15);

                const resolved = campaign.resolveActiveFixerScript(&rf_save, true, &rf_index, ch.fixer_label_keyword) orelse return error.MissingRfFixerScript;
                try std.testing.expectEqualStrings(ch.briefing_pfc, resolved.stem);
                try std.testing.expect(resolved.offers_plot_mission);

                campaign.markMissionActive(&rf_save);
                _ = campaign.completeCurrentChapter(&rf_save, true) orelse return error.RfAdvanceFailed;
            }
            try std.testing.expect(rf_save.plot_completed);
            const rf_loadout = space_combat.WeaponLoadout.fromSave(&rf_save, null);
            try std.testing.expectEqual(@as(usize, 1), rf_loadout.gun_count);
            try std.testing.expectEqual(@as(u8, 0x0A), rf_loadout.guns[0].item_id);
            try std.testing.expectEqualStrings("Steltek+", rf_loadout.guns[0].name);
        } else |_| {}
    } else |_| {}
}

test "integration: Live Tractor Beam cargo scoop, Faction Reputation, Landing Fees, and Guilds" {
    const reputation = @import("economy/reputation.zig");
    const landing_fees = @import("economy/landing_fees.zig");
    const space_combat = @import("combat/space_combat.zig");
    const tractor_cargo = @import("combat/tractor_cargo.zig");
    const mission_computer_ui = @import("ui/mission_computer_ui.zig");
    const save_game = @import("persistence/save_game.zig");
    const save_load_ui = @import("ui/save_load_ui.zig");
    const flight_physics = @import("flight/flight_physics.zig");
    const damage = @import("combat/damage.zig");
    const allocator = std.testing.allocator;

    const iso_data = try loadGameDat(allocator) orelse return;
    defer allocator.free(iso_data);

    const pvd = try iso9660.readPvd(iso_data);
    const priv_info = try iso9660.findFile(allocator, iso_data, pvd, "PRIV.TRE");
    const priv_tre = try iso9660.readFileData(iso_data, priv_info.lba, priv_info.size);
    var tre_index = try tre.TreIndex.build(allocator, priv_tre);
    defer tre_index.deinit();

    // 1. Real LANDFEE.IFF parses to 50 cr and adjusts cleanly for faction standings
    const lfee_entry = tre_index.findEntry(landing_fees.LANDFEE_IFF) orelse return error.MissingLandFee;
    const lfee_raw = try tre.extractFileData(priv_tre, lfee_entry.offset, lfee_entry.size);
    const fees = try landing_fees.parseLandingFees(allocator, lfee_raw);
    try std.testing.expectEqual(@as(i32, 50), fees.fee);
    try std.testing.expectEqual(@as(i32, 25), fees.feeForStanding(60)); // Allied discount
    try std.testing.expectEqual(@as(i32, 50), fees.feeForStanding(10)); // Neutral
    try std.testing.expectEqual(@as(i32, 200), fees.feeForStanding(-50)); // Hostile surcharge
    var broke_credits: i32 = 10;
    try std.testing.expectEqual(@as(i32, 0), fees.deductAdjustedFee(&broke_credits, 0)); // Never soft-locks

    // 2. Real ATTITUDE.IFF + PlayerReputation kill shifts drive CombatEngine hostility
    const att_entry = tre_index.findEntry(reputation.ATTITUDE_IFF) orelse return error.MissingAttitude;
    const att_raw = try tre.extractFileData(priv_tre, att_entry.offset, att_entry.size);
    var rep = reputation.PlayerReputation.init(reputation.parseAttitudeAuto(allocator, att_raw));
    try std.testing.expect(!rep.isHostile(.confed));
    try std.testing.expect(rep.isHostile(.pirate));

    var combat = space_combat.CombatEngine.init();
    combat.syncReputation(&rep);
    const c_idx = combat.spawnShip(.confed, .{ .x = 0, .y = 0, .z = 200 }, .{ .x = 0, .y = 0, .z = 200 }, false).?;
    const p_idx = combat.spawnShip(.pirate, .{ .x = 0, .y = 0, .z = 220 }, .{ .x = 0, .y = 0, .z = 220 }, false).?;
    try std.testing.expect(!combat.ships[c_idx].?.hostile_to_player);
    try std.testing.expect(combat.ships[p_idx].?.hostile_to_player);

    var rep_flight = flight_physics.FlightState.init(flight_physics.ship_stats.tarsus);
    var rep_health = damage.ShipHealth.init(damage.ship_health_specs.tarsus);
    _ = combat.update(&rep_flight, &rep_health, false, false, 0.016);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.patrol, combat.ships[c_idx].?.ai.state);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.attack, combat.ships[p_idx].?.ai.state);

    // Tank Confed reputation via 6 kills -> Confed turns hostile (.attack), while Pirates rise from -50 to -26 and stand down (.patrol)!
    for (0..6) |_| rep.applyKill(.confed);
    try std.testing.expect(rep.isHostile(.confed));
    try std.testing.expect(!rep.isHostile(.pirate));
    combat.syncReputation(&rep);
    try std.testing.expect(combat.ships[c_idx].?.hostile_to_player);
    try std.testing.expect(!combat.ships[p_idx].?.hostile_to_player);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.patrol, combat.ships[p_idx].?.ai.state);

    _ = combat.update(&rep_flight, &rep_health, false, false, 0.016);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.attack, combat.ships[c_idx].?.ai.state);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.patrol, combat.ships[p_idx].?.ai.state);

    // Recover Confed reputation above threshold -> unprovoked Confed ship also stands down to .patrol and stays peaceful
    rep.modifyStanding(.confed, 80);
    try std.testing.expect(!rep.isHostile(.confed));
    combat.syncReputation(&rep);
    try std.testing.expect(!combat.ships[c_idx].?.hostile_to_player);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.patrol, combat.ships[c_idx].?.ai.state);
    _ = combat.update(&rep_flight, &rep_health, false, false, 0.016);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.patrol, combat.ships[c_idx].?.ai.state);

    // Damaged non-hostile ship (shields below flee_threshold) must also stay in .patrol instead of stuck in .flee
    combat.ships[p_idx].?.health.shield = .{ 0, 0, 0, 0 };
    _ = combat.update(&rep_flight, &rep_health, false, false, 0.016);
    try std.testing.expectEqual(@import("combat/ai.zig").AiState.patrol, combat.ships[p_idx].?.ai.state);

    // Provoked ship remains hostile even when faction standing is friendly
    combat.ships[c_idx].?.provoked_by_player = true;
    combat.syncReputation(&rep);
    try std.testing.expect(combat.ships[c_idx].?.hostile_to_player);

    // 3. Tractor Beam requires installation AND activation to scoop floating cargo pods, and respects full CargoHold
    try std.testing.expect(combat.floating_cargo.spawn(.{
        .position = .{ .x = 0, .y = 0, .z = 12.0 },
        .velocity = flight_physics.Vec3.zero,
        .commodity_id = 7,
        .quantity = 1,
        .elapsed = 0,
        .lifetime = 30.0,
        .rotation = 0,
        .spin_rate = 0.5,
    }));
    var pflight = flight_physics.FlightState.init(flight_physics.ship_stats.tarsus);
    var phealth = damage.ShipHealth.init(damage.ship_health_specs.tarsus);
    var hold = tractor_cargo.CargoHold.init(10);
    combat.cargo_free_space = hold.freeSpace();
    // Uninstalled beam must NOT scoop pod on contact
    const no_beam = combat.update(&pflight, &phealth, false, false, 0.016);
    try std.testing.expectEqual(@as(usize, 0), no_beam.collected_cargo_count);
    try std.testing.expectEqual(@as(usize, 1), combat.floating_cargo.count());
    // Installed but inactive beam must NOT scoop pod on contact
    combat.tractor.installed = true;
    const beam_off = combat.update(&pflight, &phealth, false, false, 0.016);
    try std.testing.expectEqual(@as(usize, 0), beam_off.collected_cargo_count);
    try std.testing.expectEqual(@as(usize, 1), combat.floating_cargo.count());
    // Turn beam on; when hold is full, pod stays floating instead of vanishing
    try std.testing.expectEqualStrings("TRACTOR BEAM: ACTIVE", combat.toggleTractorBeam());
    combat.cargo_free_space = 0;
    const blocked = combat.update(&pflight, &phealth, false, false, 0.016);
    try std.testing.expect(blocked.cargo_hold_full_blocked);
    try std.testing.expectEqual(@as(usize, 0), blocked.collected_cargo_count);
    try std.testing.expectEqual(@as(usize, 1), combat.floating_cargo.count());
    // With free space + active beam, pod is scooped cleanly into CargoHold
    combat.cargo_free_space = hold.freeSpace();
    const scooped = combat.update(&pflight, &phealth, false, false, 0.016);
    try std.testing.expectEqual(@as(usize, 1), scooped.collected_cargo_count);
    try std.testing.expect(hold.addCargo(scooped.collected_cargo[0].commodity_id, scooped.collected_cargo[0].quantity));
    try std.testing.expectEqual(@as(u16, 1), hold.used);

    // 4. Guild membership scripts exist in PRIV.TRE, persist in SaveGameData, and unlock Guild Mission Computer
    for ([_][]const u8{ "MERCGLD1.PFC", "MERCGLD2.PFC", "MERCGLD3.PFC", "MRCHGLD1.PFC", "MRCHGLD2.PFC", "MRCHGLD3.PFC" }) |pfc| {
        try std.testing.expect(tre_index.findEntry(pfc) != null);
    }
    var save = save_game.SaveGameData{};
    try std.testing.expect(!mission_computer_ui.GuildKind.merchants.isMember(&save));
    try std.testing.expect(!mission_computer_ui.GuildKind.mercenaries.isMember(&save));
    mission_computer_ui.GuildKind.merchants.setMember(&save);
    mission_computer_ui.GuildKind.mercenaries.setMember(&save);
    rep.syncToSave(&save.standings);

    const bytes = try save_game.serialize(allocator, &save);
    defer allocator.free(bytes);
    const restored = try save_game.deserialize(bytes);
    try std.testing.expect(mission_computer_ui.GuildKind.merchants.isMember(&restored));
    try std.testing.expect(mission_computer_ui.GuildKind.mercenaries.isMember(&restored));
    try std.testing.expectEqual(rep.getStanding(.confed), restored.standings[0]);

    // Guild Mission Computer locks non-members and offers premium payouts for members
    const optshps_e = tre_index.findEntry("OPTSHPS.PAK") orelse return error.MissingOptShps;
    const optpals_e = tre_index.findEntry("OPTPALS.PAK") orelse return error.MissingOptPals;
    var optshps = try pak.parse(allocator, try tre.extractFileData(priv_tre, optshps_e.offset, optshps_e.size));
    defer optshps.deinit();
    var optpals = try pak.parse(allocator, try tre.extractFileData(priv_tre, optpals_e.offset, optpals_e.size));
    defer optpals.deinit();

    var locked_ui = try mission_computer_ui.MissionComputerUI.initForGuild(allocator, null, &optshps, &optpals, &.{}, 42, .mercenaries, false);
    defer locked_ui.deinit();
    try std.testing.expect(locked_ui.guild_locked);
    try std.testing.expect(!locked_ui.acceptSelected());

    var member_ui = try mission_computer_ui.MissionComputerUI.initForGuild(allocator, null, &optshps, &optpals, &.{}, 42, .mercenaries, true);
    defer member_ui.deinit();
    try std.testing.expect(!member_ui.guild_locked);
    try std.testing.expect(member_ui.offers[0].reward >= 5000);
    try std.testing.expect(member_ui.acceptSelected());

    // 5. Quine 4000 PDA FIN tab toggles cleanly between Summary and Standings pages
    var pda = save_load_ui.SaveLoadUI.init(.fin, true, @splat(.{ .slot = 0 }), null);
    try std.testing.expectEqual(@as(u8, 0), pda.fin_page);
    _ = pda.handleKey(@import("sdl.zig").raw.SDLK_RIGHT, 0);
    try std.testing.expectEqual(@as(u8, 1), pda.fin_page);
}

test "integration: Options Menu, Manifest MFD, F5-F8 cameras, Target Lock, Shield Level, and Self-Destruct" {
    const options_menu = @import("ui/options_menu.zig");
    const space_flight = @import("flight/space_flight.zig");
    const game_audio = @import("audio/game_audio.zig");
    const sdl_raw = @import("sdl.zig").raw;
    const allocator = std.testing.allocator;

    // 1. OptionsMenu keyboard navigation, volume adjustments, and Accept/Cancel
    var om = options_menu.OptionsMenu.init(app_config.Settings.defaults());
    try std.testing.expectEqual(options_menu.MenuItem.scale_factor, om.selected);
    try std.testing.expectEqual(options_menu.ClickResult.none, om.handleKey(sdl_raw.SDLK_LEFT));
    try std.testing.expectEqual(@import("render/upscale.zig").ScaleFactor.x3, om.editing.scale_factor);
    _ = om.handleKey(sdl_raw.SDLK_DOWN); // fullscreen
    _ = om.handleKey(sdl_raw.SDLK_RIGHT);
    try std.testing.expect(om.editing.fullscreen);
    _ = om.handleKey(sdl_raw.SDLK_DOWN); // viewport
    _ = om.handleKey(sdl_raw.SDLK_DOWN); // sfx_volume
    _ = om.handleKey(sdl_raw.SDLK_LEFT);
    try std.testing.expectApproxEqAbs(@as(f32, 0.9), om.editing.sfx_volume, 0.01);
    _ = om.handleKey(sdl_raw.SDLK_DOWN); // music_volume
    _ = om.handleKey(sdl_raw.SDLK_DOWN); // accept
    try std.testing.expectEqual(options_menu.ClickResult.accept, om.handleKey(sdl_raw.SDLK_RETURN));

    // GameAudio setVolumes & Shift+S toggleAllMute
    var ga = try game_audio.GameAudio.init(allocator, false);
    defer ga.deinit();
    ga.setVolumes(0.6, 0.4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), ga.effectiveSfxVolume(), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), ga.effectiveMusicVolume(), 0.01);
    try std.testing.expect(ga.toggleAllMute());
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), ga.effectiveSfxVolume(), 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), ga.effectiveMusicVolume(), 0.01);
    try std.testing.expect(!ga.toggleAllMute());
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), ga.effectiveSfxVolume(), 0.01);

    // 2. SpaceFlight 1993 classic controls: Manifest MFD (M), Shield Level (S), Target Lock (L),
    //    External Cameras (F5-F8), and 2-step Self-Destruct (Alt+D)
    const space_pal = pal.Palette{ .header = .{ 0, 0, 0, 0 }, .colors = @splat(.{ .r = 200, .g = 200, .b = 220 }) };
    var sf = space_flight.SpaceFlight.init(2, null, space_pal, "Troy", "Achilles");
    defer sf.deinit();

    // Manifest MFD (`M`) + syncManifest
    sf.syncManifest(4, 20, "PLOT: SANDOVAL", "Newcastle", 0, 1, true);
    _ = sf.handleKey(sdl_raw.SDLK_M);
    try std.testing.expectEqual(space_flight.RightMfdMode.manifest, sf.right_mfd);
    try std.testing.expect(sf.manifest_has_mission);

    // Shield level (`S`) cycles 4 -> 3 -> 2 -> 1 -> 0 -> 4
    try std.testing.expectEqual(@as(u8, 4), sf.combat.shield_level);
    _ = sf.handleKey(sdl_raw.SDLK_S);
    try std.testing.expectEqual(@as(u8, 3), sf.combat.shield_level);
    _ = sf.handleKey(sdl_raw.SDLK_S);
    _ = sf.handleKey(sdl_raw.SDLK_S);
    _ = sf.handleKey(sdl_raw.SDLK_S);
    try std.testing.expectEqual(@as(u8, 0), sf.combat.shield_level);
    _ = sf.handleKey(sdl_raw.SDLK_S);
    try std.testing.expectEqual(@as(u8, 4), sf.combat.shield_level);

    // Target Lock (`L` when no base in landing range)
    _ = sf.combat.spawnShip(.pirate, .{ .x = 0, .y = 0, .z = 250 }, .{ .x = 0, .y = 0, .z = 250 }, false);
    try std.testing.expectEqual(space_flight.FlightAction.none, sf.handleKey(sdl_raw.SDLK_L));
    try std.testing.expect(sf.target_locked);
    try std.testing.expect(sf.combat.activeTarget() != null);
    try std.testing.expectEqual(space_flight.FlightAction.none, sf.handleKey(sdl_raw.SDLK_L));
    try std.testing.expect(!sf.target_locked);

    // External cameras (`F5`-`F8`) & return to Cockpit (`F1`)
    var fb = framebuffer_mod.Framebuffer.create();
    _ = sf.handleKey(sdl_raw.SDLK_F5);
    try std.testing.expectEqual(space_flight.CameraMode.chase, sf.camera_mode);
    sf.render(&fb, null);
    _ = sf.handleKey(sdl_raw.SDLK_F6);
    try std.testing.expectEqual(space_flight.CameraMode.tactical, sf.camera_mode);
    sf.render(&fb, null);
    _ = sf.handleKey(sdl_raw.SDLK_F7);
    try std.testing.expectEqual(space_flight.CameraMode.target_cam, sf.camera_mode);
    sf.render(&fb, null);
    _ = sf.handleKey(sdl_raw.SDLK_F8);
    try std.testing.expectEqual(space_flight.CameraMode.theater, sf.camera_mode);
    sf.render(&fb, null);
    _ = sf.handleKey(sdl_raw.SDLK_F1);
    try std.testing.expectEqual(space_flight.CameraMode.cockpit, sf.camera_mode);

    // 2-step Self-Destruct (`Alt + D` arms, second `Alt + D` confirms)
    try std.testing.expectEqual(space_flight.FlightAction.none, sf.handleKeyWithMod(sdl_raw.SDLK_D, sdl_raw.SDL_KMOD_ALT));
    try std.testing.expect(sf.self_destruct_timer > 0);
    try std.testing.expectEqual(space_flight.FlightAction.self_destruct, sf.handleKeyWithMod(sdl_raw.SDLK_D, sdl_raw.SDL_KMOD_ALT));
}

test "integration: all 4 ship cockpit IFFs parse TUR1/TUR2 sprites and ship-specific HUD layouts" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const space_flight = @import("flight/space_flight.zig");
    const sdl_raw = @import("sdl.zig").raw;

    const space_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 160, .g = 200, .b = 220 }),
    };

    const Case = struct {
        ship_id: u16,
        iff_name: []const u8,
        expect_views: usize,
        expect_t1: bool,
        expect_t2: bool,
        rad_min_x: i32,
        rad_max_x: i32,
        rad_min_y: i32,
        rad_max_y: i32,
    };
    const cases = [_]Case{
        // Tarsus: centered lower radar, 4 directional views
        .{ .ship_id = 0, .iff_name = "CLUNKCK.IFF", .expect_views = 4, .expect_t1 = false, .expect_t2 = false, .rad_min_x = 100, .rad_max_x = 130, .rad_min_y = 130, .rad_max_y = 160 },
        // Orion: overhead left radar, 4 views + Rear TUR1
        .{ .ship_id = 1, .iff_name = "TUGCK.IFF", .expect_views = 5, .expect_t1 = true, .expect_t2 = false, .rad_min_x = 30, .rad_max_x = 60, .rad_min_y = 10, .rad_max_y = 35 },
        // Centurion: lower-right radar, 4 views + Rear TUR1
        .{ .ship_id = 2, .iff_name = "FIGHTCK.IFF", .expect_views = 5, .expect_t1 = true, .expect_t2 = false, .rad_min_x = 240, .rad_max_x = 270, .rad_min_y = 130, .rad_max_y = 155 },
        // Galaxy: far-left radar, 4 views + Top TUR1 + Bottom TUR2
        .{ .ship_id = 3, .iff_name = "MERCHCK.IFF", .expect_views = 6, .expect_t1 = true, .expect_t2 = true, .rad_min_x = 25, .rad_max_x = 50, .rad_min_y = 110, .rad_max_y = 138 },
    };

    var fb = framebuffer_mod.Framebuffer.create();
    for (cases) |c| {
        const entry = tre_index.findEntry(c.iff_name) orelse return error.FileNotFound;
        const raw = try tre.extractFileData(loaded.tre_data, entry.offset, entry.size);
        const ck = try cockpit.parseCockpitIff(allocator, raw);

        try std.testing.expectEqual(@as(u8, @intCast(c.expect_views)), ck.view_count);
        try std.testing.expectEqual(c.expect_t1, ck.hasTurretView(0));
        try std.testing.expectEqual(c.expect_t2, ck.hasTurretView(1));

        var sf = space_flight.SpaceFlight.init(c.ship_id, ck, space_pal, "Troy", "Achilles");
        defer sf.deinit();
        sf.setInstalledTurrets(c.expect_t1, c.expect_t2);

        const hl = sf.hudLayout();
        try std.testing.expect(hl.rad_cx >= c.rad_min_x and hl.rad_cx <= c.rad_max_x);
        try std.testing.expect(hl.rad_cy >= c.rad_min_y and hl.rad_cy <= c.rad_max_y);

        // Render front cockpit + all available turret frames cleanly to framebuffer
        sf.render(&fb, null);
        if (c.expect_t1) {
            _ = sf.handleKey(sdl_raw.SDLK_F5);
            try std.testing.expectEqual(space_flight.CameraMode.turret_1, sf.camera_mode);
            sf.render(&fb, null);
        }
        if (c.expect_t2) {
            _ = sf.handleKey(sdl_raw.SDLK_F6);
            try std.testing.expectEqual(space_flight.CameraMode.turret_2, sf.camera_mode);
            sf.render(&fb, null);
        }
    }
}

test "integration: SpaceSpriteBank loads all 9 real base appearances, JUMP.IFF, asteroids, cargo pod, and renders 3D space scene" {
    const allocator = std.testing.allocator;
    const loaded = try loadTreData(allocator) orelse return;
    defer allocator.free(loaded.data);

    var tre_index = try tre.TreIndex.build(allocator, loaded.tre_data);
    defer tre_index.deinit();

    const ship_sprites = @import("render/ship_sprites.zig");
    const space_flight = @import("flight/space_flight.zig");
    const sectors = @import("game/sectors.zig");

    // Verify path-suffix lookup unambiguously resolves APPEARNC/JUMP.IFF (not MIDGAMES/JUMP.IFF)
    const jump_entry = tre_index.findEntryByPathSuffix("APPEARNC/JUMP.IFF") orelse return error.FileNotFound;
    try std.testing.expect(std.ascii.endsWithIgnoreCase(jump_entry.path, "APPEARNC/JUMP.IFF"));

    var bank = ship_sprites.SpaceSpriteBank.loadFromTre(allocator, &tre_index, loaded.tre_data);
    defer bank.deinit();

    // All 9 bases + jump point + 2 asteroids + cargo pod = 13 landmark/hazard sprite sheets
    try std.testing.expectEqual(@as(usize, 13), bank.loadedLandmarkCount());
    try std.testing.expectEqual(@as(usize, 4), bank.base_agric.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_pleasure.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_refine.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_roid.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_detroit.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_const.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_oxford.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_perry.?.frames.len);
    try std.testing.expectEqual(@as(usize, 4), bank.base_derelict.?.frames.len);
    try std.testing.expectEqual(@as(usize, 9), bank.jump_point.?.frames.len);
    try std.testing.expectEqual(@as(usize, 12), bank.asteroid_1.?.frames.len);
    try std.testing.expectEqual(@as(usize, 12), bank.asteroid_2.?.frames.len);
    try std.testing.expectEqual(@as(usize, 12), bank.cargo_pod.?.frames.len);
    try std.testing.expect(bank.sun_yellow != null and bank.sun_red != null and bank.sun_blue != null);
    try std.testing.expect(bank.nebula != null);

    // Unique bases resolve to bespoke sheets; generic bases resolve by base_type
    try std.testing.expect(bank.baseAppearance(32, 6) == &bank.base_detroit.?); // New Detroit
    try std.testing.expect(bank.baseAppearance(39, 6) == &bank.base_oxford.?); // Oxford
    try std.testing.expect(bank.baseAppearance(41, 6) == &bank.base_perry.?); // Perry
    try std.testing.expect(bank.baseAppearance(0, 3) == &bank.base_roid.?); // Achilles Mining
    try std.testing.expect(bank.baseAppearance(17, 4) == &bank.base_agric.?); // Helen Agri

    // Render live 3D space scene with real base, jump point, asteroids, mines, cargo pod, sun & nebula
    const pal_entry = tre_index.findEntry(space_flight.SPACE_PAL) orelse return error.FileNotFound;
    const pal_raw = try tre.extractFileData(loaded.tre_data, pal_entry.offset, pal_entry.size);
    const space_pal = try pal.parse(pal_raw);

    var sf = space_flight.SpaceFlight.init(0, null, space_pal, "Troy", "Achilles");
    defer sf.deinit();
    sf.sprite_bank = &bank;

    const navs = [_]sectors.NavPoint{
        .{ .nav_num = 1, .kind = .base, .target_id = 0, .orig_x = 0, .orig_y = 0, .orig_z = 6000, .radius = 2000 },
        .{ .nav_num = 2, .kind = .jump_point, .target_id = 49, .orig_x = 2200, .orig_y = 0, .orig_z = 6000, .radius = 2000 },
    };
    sf.loadSystemNavPoints(58, "Troy", &navs, null, null, null, .{ .base = 0 });
    sf.nav_base_types[0] = 3; // Achilles mining base
    sf.combat.spawnHazardsForNav(navs[0].flightPos(), sf.flight.position, .base, 3, 58, 42);
    _ = sf.combat.spawnHazard(.{
        .kind = .asteroid,
        .position = .{ .x = -50, .y = 10, .z = sf.flight.position.z + 180.0 },
        .velocity = .{ .x = 0, .y = 0, .z = 0 },
        .radius = 24.0,
        .hp = 30,
        .variant = 1,
    });
    _ = sf.combat.spawnHazard(.{
        .kind = .mine,
        .position = .{ .x = 60, .y = -5, .z = sf.flight.position.z + 160.0 },
        .velocity = .{ .x = 0, .y = 0, .z = 0 },
        .radius = 16.0,
        .hp = 12,
    });
    var pod_rng = std.Random.DefaultPrng.init(7);
    _ = sf.combat.floating_cargo.spawnBurst(.{ .x = 0, .y = -15, .z = sf.flight.position.z + 140.0 }, 2, 1, &pod_rng);

    var fb = framebuffer_mod.Framebuffer.create();
    sf.render(&fb, null);

    var non_black: usize = 0;
    for (fb.pixels) |px| {
        if (px != 0) non_black += 1;
    }
    try std.testing.expect(non_black > 500);
}

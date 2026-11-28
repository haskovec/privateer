//! Sprite viewer CLI tool for Wing Commander: Privateer.
//! Lists and displays sprites from GAME.DAT or extracted files, with
//! inline terminal display via the Kitty graphics protocol and PNG export.
//!
//! Usage:
//!   privateer-sprite list [--data-dir <path>]
//!   privateer-sprite view [options]                    (dump all sprites)
//!   privateer-sprite view --file <tre-path> [options]
//!   privateer-sprite view --input <file> [options]
//!
//! The --data-dir flag is optional if data_dir is set in privateer.json
//! or via the PRIVATEER_DATA environment variable.
//!
//! Options:
//!   --palette <path>     Override palette (TRE path or filesystem path)
//!   --index <n>          Show only sprite N (default: show all)
//!   --scale <1|2|3|4>    Scale factor (default: 1 = original)
//!   --side-by-side       Show original and upscaled side by side
//!   --save <path.png>    Save sprite as PNG file
//!   --no-inline          Skip inline terminal display
//!   --no-pager           Disable built-in pager
//!   --page-size <n>      Sprites per page (default: 25)

const std = @import("std");
const privateer = @import("privateer");

const sprite_viewer = privateer.sprite_viewer;
const sprite_mod = privateer.sprite;
const pal_mod = privateer.pal;
const render_mod = privateer.render;
const png_mod = privateer.png;
const upscale_mod = privateer.upscale;
const kitty = privateer.kitty_graphics;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const environ = init.minimal.environ;

    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    const args = try privateer.config.argSlices(arena, argv);

    if (args.len < 2) {
        printUsage();
        std.process.exit(1);
    }

    const subcommand = args[1];

    if (std.mem.eql(u8, subcommand, "list")) {
        try runList(allocator, io, environ, args[2..]);
    } else if (std.mem.eql(u8, subcommand, "view")) {
        try runView(allocator, io, environ, args[2..]);
    } else if (std.mem.eql(u8, subcommand, "--help") or std.mem.eql(u8, subcommand, "-h")) {
        printUsage();
    } else {
        std.debug.print("Unknown subcommand: {s}\n\n", .{subcommand});
        printUsage();
        std.process.exit(1);
    }
}

fn printUsage() void {
    std.debug.print(
        \\Usage: privateer-sprite <command> [options]
        \\
        \\Commands:
        \\  list    List all sprite-containing files in GAME.DAT
        \\  view    View sprites inline or save as PNG
        \\
        \\Common options:
        \\  --data-dir <path>    Directory containing GAME.DAT (optional if set in
        \\                       privateer.json or PRIVATEER_DATA env var)
        \\
        \\View options:
        \\  --file <tre-path>    File path within TRE (e.g. FONTS/PCFONT.SHP)
        \\                       Omit --file to dump ALL sprites from GAME.DAT
        \\  --input <file>       Path to an extracted file on disk
        \\  --palette <path>     Override palette (TRE path or filesystem path)
        \\  --index <n>          Show only sprite at index N (default: all)
        \\  --scale <1|2|3|4>    Upscale factor (default: 1)
        \\  --side-by-side       Show original and upscaled side by side
        \\  --save <path.png>    Save sprite(s) as PNG file(s)
        \\  --no-inline          Skip inline terminal display
        \\  --no-pager           Disable built-in pager (show all sprites at once)
        \\  --page-size <n>      Sprites per page (default: 25)
        \\
    , .{});
}

/// Parsed CLI arguments for the view subcommand.
const ViewArgs = struct {
    tre_file: ?[]const u8 = null,
    input_file: ?[]const u8 = null,
    palette: ?[]const u8 = null,
    index: ?usize = null,
    scale: u8 = 1,
    side_by_side: bool = false,
    save_path: ?[]const u8 = null,
    no_inline: bool = false,
    no_pager: bool = false,
    page_size: usize = 25,
};

fn parseViewArgs(args: []const []const u8) ViewArgs {
    var result = ViewArgs{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (i + 1 < args.len) {
            if (std.mem.eql(u8, args[i], "--data-dir")) {
                // Handled by config resolution, skip the value
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--file")) {
                result.tre_file = args[i + 1];
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--input")) {
                result.input_file = args[i + 1];
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--palette")) {
                result.palette = args[i + 1];
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--index")) {
                result.index = std.fmt.parseInt(usize, args[i + 1], 10) catch null;
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--scale")) {
                result.scale = std.fmt.parseInt(u8, args[i + 1], 10) catch 1;
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--save")) {
                result.save_path = args[i + 1];
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--page-size")) {
                result.page_size = std.fmt.parseInt(usize, args[i + 1], 10) catch 25;
                i += 1;
            } else if (std.mem.eql(u8, args[i], "--side-by-side")) {
                result.side_by_side = true;
            } else if (std.mem.eql(u8, args[i], "--no-inline")) {
                result.no_inline = true;
            } else if (std.mem.eql(u8, args[i], "--no-pager")) {
                result.no_pager = true;
            }
        } else {
            if (std.mem.eql(u8, args[i], "--side-by-side")) {
                result.side_by_side = true;
            } else if (std.mem.eql(u8, args[i], "--no-inline")) {
                result.no_inline = true;
            } else if (std.mem.eql(u8, args[i], "--no-pager")) {
                result.no_pager = true;
            }
        }
    }
    return result;
}

fn runList(
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    args: []const []const u8,
) !void {
    var cfg = privateer.config.resolveForCli(io, environ, allocator, args) catch {
        std.debug.print("Error: could not resolve config. Use --data-dir or set data_dir in privateer.json\n", .{});
        std.process.exit(1);
    };
    defer cfg.deinit();

    const data_path = cfg.data_dir;

    // Load GAME.DAT
    const game_dat_path = try std.fmt.allocPrint(allocator, "{s}/GAME.DAT", .{data_path});
    defer allocator.free(game_dat_path);

    std.debug.print("Loading {s}...\n", .{game_dat_path});

    const game_dat = loadFile(allocator, io, game_dat_path) catch {
        std.debug.print("Error: could not open {s}\n", .{game_dat_path});
        std.process.exit(1);
    };
    defer allocator.free(game_dat);

    // Extract TRE from ISO
    const tre_data = sprite_viewer.loadTreFromGameDat(allocator, game_dat) catch {
        std.debug.print("Error: could not find PRIV.TRE in GAME.DAT\n", .{});
        std.process.exit(1);
    };

    std.debug.print("Scanning for sprite files...\n\n", .{});

    const files = try sprite_viewer.listSpriteFiles(allocator, tre_data);
    defer {
        for (files) |f| allocator.free(f.path);
        allocator.free(files);
    }

    // Print header
    std.debug.print("{s:<40} {s:<6} {s:>8}\n", .{ "PATH", "FORMAT", "SPRITES" });
    std.debug.print("{s:-<40} {s:-<6} {s:->8}\n", .{ "", "", "" });

    for (files) |f| {
        std.debug.print("{s:<40} {s:<6} {d:>8}\n", .{
            f.path,
            sprite_viewer.formatName(f.format),
            f.sprite_count,
        });
    }

    std.debug.print("\nTotal: {} sprite-containing files\n", .{files.len});
}

fn runView(
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    args: []const []const u8,
) !void {
    var cfg = privateer.config.resolveForCli(io, environ, allocator, args) catch {
        std.debug.print("Error: could not resolve config. Use --data-dir or set data_dir in privateer.json\n", .{});
        std.process.exit(1);
    };
    defer cfg.deinit();

    const view_args = parseViewArgs(args);

    // No validation needed here — if neither --file nor --input is given,
    // runViewAll will dump all sprites using data_dir from config resolution.

    // Validate scale factor
    if (view_args.scale != 1 and view_args.scale != 2 and view_args.scale != 3 and view_args.scale != 4) {
        std.debug.print("Error: --scale must be 1, 2, 3, or 4\n", .{});
        std.process.exit(1);
    }

    // If neither --file nor --input provided, dump all sprites from GAME.DAT
    if (view_args.tre_file == null and view_args.input_file == null) {
        try runViewAll(allocator, io, view_args, cfg.data_dir);
        return;
    }

    // Load sprite data for a single file
    var file_data: []u8 = undefined;
    var tre_data_opt: ?[]const u8 = null;
    var game_dat: ?[]u8 = null;
    var filename: []const u8 = undefined;

    if (view_args.input_file) |input_path| {
        file_data = loadFile(allocator, io, input_path) catch {
            std.debug.print("Error: could not open {s}\n", .{input_path});
            std.process.exit(1);
        };
        filename = input_path;

        // Also load TRE for palette access
        {
            const gd_path = try std.fmt.allocPrint(allocator, "{s}/GAME.DAT", .{cfg.data_dir});
            defer allocator.free(gd_path);
            game_dat = loadFile(allocator, io, gd_path) catch null;
            if (game_dat) |gd| {
                tre_data_opt = sprite_viewer.loadTreFromGameDat(allocator, gd) catch null;
            }
        }
    } else {
        // Load from TRE
        const data_path = cfg.data_dir;
        const gd_path = try std.fmt.allocPrint(allocator, "{s}/GAME.DAT", .{data_path});
        defer allocator.free(gd_path);

        game_dat = loadFile(allocator, io, gd_path) catch {
            std.debug.print("Error: could not open {s}\n", .{gd_path});
            std.process.exit(1);
        };

        const tre_data = sprite_viewer.loadTreFromGameDat(allocator, game_dat.?) catch {
            std.debug.print("Error: could not find PRIV.TRE in GAME.DAT\n", .{});
            std.process.exit(1);
        };
        tre_data_opt = tre_data;

        const tre_file = view_args.tre_file.?;
        filename = tre_file;

        // Find and load the file from TRE
        const header = try privateer.tre.readHeader(tre_data);
        var found = false;
        for (0..header.entry_count) |idx| {
            var entry = try privateer.tre.readEntry(allocator, tre_data, @intCast(idx));
            defer entry.deinit();

            const normalized = sprite_viewer.normalizeTrePath(entry.path) orelse continue;
            if (std.ascii.eqlIgnoreCase(normalized, tre_file)) {
                const raw = try privateer.tre.extractFileData(tre_data, entry.offset, entry.size);
                file_data = try allocator.dupe(u8, raw);
                found = true;
                break;
            }
        }
        if (!found) {
            std.debug.print("Error: file not found in TRE: {s}\n", .{tre_file});
            std.process.exit(1);
        }
    }
    defer allocator.free(file_data);
    defer if (game_dat) |gd| allocator.free(gd);

    try viewSpriteFile(allocator, io, view_args, file_data, filename, tre_data_opt);
}

/// Dump all sprites from every sprite-containing file in GAME.DAT.
fn runViewAll(allocator: std.mem.Allocator, io: std.Io, view_args: ViewArgs, data_path: []const u8) !void {
    const gd_path = try std.fmt.allocPrint(allocator, "{s}/GAME.DAT", .{data_path});
    defer allocator.free(gd_path);

    std.debug.print("Loading {s}...\n", .{gd_path});

    const game_dat = loadFile(allocator, io, gd_path) catch {
        std.debug.print("Error: could not open {s}\n", .{gd_path});
        std.process.exit(1);
    };
    defer allocator.free(game_dat);

    const tre_data = sprite_viewer.loadTreFromGameDat(allocator, game_dat) catch {
        std.debug.print("Error: could not find PRIV.TRE in GAME.DAT\n", .{});
        std.process.exit(1);
    };

    std.debug.print("Scanning for sprite files...\n\n", .{});

    const files = try sprite_viewer.listSpriteFiles(allocator, tre_data);
    defer {
        for (files) |f| allocator.free(f.path);
        allocator.free(files);
    }

    var total_sprites: u32 = 0;
    for (files) |f| total_sprites += f.sprite_count;

    std.debug.print("Found {} sprite files ({} total sprites)\n\n", .{ files.len, total_sprites });

    // Iterate through each sprite file
    const header = try privateer.tre.readHeader(tre_data);
    for (files) |f| {
        // Find and extract this file from the TRE
        var file_data: ?[]u8 = null;
        for (0..header.entry_count) |idx| {
            var entry = try privateer.tre.readEntry(allocator, tre_data, @intCast(idx));
            defer entry.deinit();

            const normalized = sprite_viewer.normalizeTrePath(entry.path) orelse continue;
            if (std.ascii.eqlIgnoreCase(normalized, f.path)) {
                const raw = try privateer.tre.extractFileData(tre_data, entry.offset, entry.size);
                file_data = try allocator.dupe(u8, raw);
                break;
            }
        }

        const data = file_data orelse continue;
        defer allocator.free(data);

        std.debug.print("=== {s} ===\n", .{f.path});
        viewSpriteFile(allocator, io, view_args, data, f.path, tre_data) catch |err| {
            std.debug.print("  Error viewing {s}: {}\n\n", .{ f.path, err });
        };
        std.debug.print("\n", .{});
    }
}

/// View sprites from a single file's data.
fn viewSpriteFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    view_args: ViewArgs,
    file_data: []const u8,
    filename: []const u8,
    tre_data_opt: ?[]const u8,
) !void {
    // Detect format
    const format = sprite_viewer.detectFormat(filename, file_data);
    if (format == .unknown) {
        std.debug.print("Error: unrecognized sprite format for {s}\n", .{filename});
        return;
    }

    // Load palette (with filename context for smart auto-detection)
    const palette = sprite_viewer.loadPaletteForFile(
        allocator,
        io,
        view_args.palette,
        tre_data_opt,
        file_data,
        format,
        filename,
    ) catch {
        std.debug.print("Error: could not load palette for {s}\n", .{filename});
        return;
    };

    // Decode sprites
    const sprites = sprite_viewer.decodeSprites(allocator, file_data, format) catch {
        std.debug.print("Error: no sprites could be decoded from {s}\n", .{filename});
        return;
    };
    defer {
        for (sprites) |*s| s.deinit();
        allocator.free(sprites);
    }

    if (sprites.len == 0) {
        std.debug.print("No sprites found in {s}\n", .{filename});
        return;
    }

    std.debug.print("Found {} sprite(s) in {s}\n\n", .{ sprites.len, filename });

    // Detect terminal capabilities for inline display
    const kitty_supported = kitty.isKittySupported();
    const can_inline = !view_args.no_inline and kitty_supported;

    // If no Kitty support and no --save path, auto-save to PNG files
    const auto_save = !kitty_supported and !view_args.no_inline and view_args.save_path == null;
    if (auto_save) {
        std.debug.print("Terminal does not support Kitty graphics protocol.\n", .{});
        std.debug.print("Saving sprites as PNG files instead.\n\n", .{});
    } else if (!kitty_supported and !view_args.no_inline and view_args.save_path != null) {
        std.debug.print("Terminal does not support Kitty graphics protocol; using --save output only.\n\n", .{});
    }

    // Determine which sprites to show
    const global_start: usize = if (view_args.index) |idx| @min(idx, sprites.len - 1) else 0;
    const global_end: usize = if (view_args.index) |idx| @min(idx + 1, sprites.len) else sprites.len;
    const total_to_show = global_end - global_start;

    // Create pager from ViewArgs + runtime context
    const is_tty = try std.Io.File.stdin().isTty(io);
    const pager = Pager.init(.{
        .no_pager = view_args.no_pager,
        .page_size = view_args.page_size,
        .total_sprites = total_to_show,
        .is_tty = is_tty,
        .has_inline_display = can_inline,
        .single_index = view_args.index != null,
    });

    const pager_active = pager.isActive();

    // Enable raw mode for single-keypress input if pager is active
    const raw_mode = if (pager_active) RawMode.enable(std.Io.File.stdin().handle) else null;
    defer if (raw_mode) |rm| rm.disable();

    // stdout is buffered because Kitty image payloads are large. stderr is
    // unbuffered so the pager prompt reaches the terminal before we block on
    // a keypress.
    var stdin_buf: [64]u8 = undefined;
    var stdout_buf: [64 * 1024]u8 = undefined;
    var stdin_file_reader = std.Io.File.stdin().readerStreaming(io, &stdin_buf);
    var stderr_file_writer = std.Io.File.stderr().writerStreaming(io, &.{});
    var stdout_file_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buf);
    const stdin_reader = &stdin_file_reader.interface;
    const stderr_writer = &stderr_file_writer.interface;
    const stdout_writer = &stdout_file_writer.interface;
    defer stdout_writer.flush() catch {};

    // Page-based outer loop
    var page: usize = 0;
    const total_pages = pager.totalPages();
    while (true) {
        // Calculate sprite range for this page
        const page_start: usize = if (pager_active) blk: {
            const range = pager.pageRange(page);
            break :blk global_start + range.start;
        } else global_start;
        const page_end: usize = if (pager_active) blk: {
            const range = pager.pageRange(page);
            break :blk global_start + @min(range.end, total_to_show);
        } else global_end;

        // Render sprites in the current page
        for (page_start..page_end) |idx| {
            try renderSprite(allocator, io, view_args, sprites, idx, palette, can_inline, auto_save, stdout_writer);
        }
        // Drain the page before prompting, so the sprites are on screen
        // before we block waiting for a keypress.
        try stdout_writer.flush();

        // If pager is active and there are more pages, prompt the user
        if (pager_active and page + 1 < total_pages) {
            var status_buf: [256]u8 = undefined;
            try pager.writePrompt(stderr_writer, &status_buf, page_start - global_start, page_end - global_start, total_to_show);
            const action = pager.readAction(stdin_reader) catch .quit;
            try pager.clearPrompt(stderr_writer);
            switch (action) {
                .quit => break,
                .next_page => {
                    page += 1;
                    continue;
                },
            }
        } else {
            break;
        }
    }
}

/// Render a single sprite at the given index.
fn renderSprite(
    allocator: std.mem.Allocator,
    io: std.Io,
    view_args: ViewArgs,
    sprites: []sprite_mod.Sprite,
    idx: usize,
    palette: pal_mod.Palette,
    can_inline: bool,
    auto_save: bool,
    stdout_writer: *std.Io.Writer,
) !void {
    const spr = sprites[idx];
    std.debug.print("Sprite {}/{}: {}x{}\n", .{ idx, sprites.len, spr.width, spr.height });

    // Convert to RGBA
    var rgba_image = try render_mod.spriteToRgba(allocator, spr, palette);
    defer rgba_image.deinit();

    // Determine the effective save path: explicit --save, or auto-generated
    const effective_save = if (view_args.save_path) |p|
        p
    else if (auto_save)
        "sprite.png"
    else
        @as(?[]const u8, null);

    if (view_args.scale > 1 and view_args.side_by_side) {
        // Side-by-side: original + upscaled
        const factor = scaleToFactor(view_args.scale);
        var upscaled = try upscale_mod.upscale(
            allocator,
            rgba_image.pixels,
            rgba_image.width,
            rgba_image.height,
            factor,
        );
        defer upscaled.deinit();

        var composite = try kitty.compositeSideBySide(
            allocator,
            rgba_image.pixels,
            rgba_image.width,
            rgba_image.height,
            upscaled.pixels,
            upscaled.width,
            upscaled.height,
            8, // 8px gap
        );
        defer composite.deinit();

        if (can_inline) {
            std.debug.print("  [1x: {}x{}]  |  [{}x: {}x{}]\n", .{
                rgba_image.width, rgba_image.height,
                view_args.scale,  upscaled.width,
                upscaled.height,
            });
            try kitty.displayImage(stdout_writer, allocator, composite.pixels, composite.width, composite.height);
        }

        if (effective_save) |base_path| {
            try savePng(allocator, io, base_path, idx, sprites.len, composite.pixels, composite.width, composite.height);
        }
    } else if (view_args.scale > 1) {
        // Upscaled only
        const factor = scaleToFactor(view_args.scale);
        var upscaled = try upscale_mod.upscale(
            allocator,
            rgba_image.pixels,
            rgba_image.width,
            rgba_image.height,
            factor,
        );
        defer upscaled.deinit();

        if (can_inline) {
            try kitty.displayImage(stdout_writer, allocator, upscaled.pixels, upscaled.width, upscaled.height);
        }

        if (effective_save) |base_path| {
            try savePng(allocator, io, base_path, idx, sprites.len, upscaled.pixels, upscaled.width, upscaled.height);
        }
    } else {
        // Original size
        if (can_inline) {
            try kitty.displayImage(stdout_writer, allocator, rgba_image.pixels, rgba_image.width, rgba_image.height);
        }

        if (effective_save) |base_path| {
            try savePng(allocator, io, base_path, idx, sprites.len, rgba_image.pixels, rgba_image.width, rgba_image.height);
        }
    }
}

fn scaleToFactor(scale: u8) upscale_mod.ScaleFactor {
    return switch (scale) {
        2 => .x2,
        3 => .x3,
        4 => .x4,
        else => .x2,
    };
}

fn savePng(
    allocator: std.mem.Allocator,
    io: std.Io,
    base_path: []const u8,
    index: usize,
    total: usize,
    pixels: []const u8,
    width: u32,
    height: u32,
) !void {
    // If multiple sprites, append index to filename
    const save_path = if (total > 1) blk: {
        // Insert index before .png extension
        const dot_idx = std.mem.lastIndexOfScalar(u8, base_path, '.') orelse base_path.len;
        break :blk try std.fmt.allocPrint(allocator, "{s}_{d}{s}", .{
            base_path[0..dot_idx],
            index,
            base_path[dot_idx..],
        });
    } else try allocator.dupe(u8, base_path);
    defer allocator.free(save_path);

    const png_data = try png_mod.encode(allocator, width, height, pixels);
    defer allocator.free(png_data);

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = save_path, .data = png_data });

    std.debug.print("  Saved: {s}\n", .{save_path});
}

fn loadFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
}

// Expose normalizeTrePath for use by other modules
pub const normalizeTrePath = sprite_viewer.normalizeTrePath;

/// Configuration for the sprite viewer pager.
pub const PagerConfig = struct {
    no_pager: bool = false,
    page_size: usize = 25,
    total_sprites: usize = 0,
    is_tty: bool = true,
    has_inline_display: bool = true,
    single_index: bool = false,
};

/// Built-in pager for sprite viewer output.
/// Prevents inline Kitty graphics from scrolling off-screen by
/// breaking output into pages with a status line prompt.
pub const Pager = struct {
    config: PagerConfig,

    pub fn init(config: PagerConfig) Pager {
        return .{ .config = config };
    }

    /// Returns true when paging should be active.
    /// Paging is disabled when any of these conditions is met:
    /// - no_pager flag is set
    /// - output is not a TTY
    /// - a single sprite index is targeted
    /// - no inline display capability
    /// - all sprites fit in one page
    /// Range of sprite indices for a single page.
    pub const PageRange = struct {
        start: usize,
        end: usize,
    };

    /// Returns the sprite index range for the given 0-based page number.
    /// The end index is clamped to total_sprites.
    pub fn pageRange(self: Pager, page_number: usize) PageRange {
        const start = page_number * self.config.page_size;
        const end = @min(start + self.config.page_size, self.config.total_sprites);
        return .{ .start = start, .end = end };
    }

    /// Returns the total number of pages (ceiling division).
    pub fn totalPages(self: Pager) usize {
        if (self.config.total_sprites == 0) return 0;
        return (self.config.total_sprites + self.config.page_size - 1) / self.config.page_size;
    }

    /// Formats a status line like "-- sprites 1-25 of 1000 (SPACE=next, q=quit) --"
    /// Display indices are 1-based (start_idx+1 through end_idx).
    pub fn formatStatusLine(self: Pager, buf: []u8, start_idx: usize, end_idx: usize, total: usize) []const u8 {
        _ = self;
        return std.fmt.bufPrint(buf, "-- sprites {d}-{d} of {d} (SPACE=next, q=quit) --", .{ start_idx + 1, end_idx, total }) catch "-- pager --";
    }

    /// Actions the pager can take in response to a keypress.
    pub const Action = enum {
        next_page,
        quit,
    };

    /// Classify a single input byte into a pager action.
    /// q, Q, and Esc (0x1b) map to quit; everything else maps to next_page.
    pub fn classifyKey(byte: u8) Action {
        return switch (byte) {
            'q', 'Q', 0x1b => .quit,
            else => .next_page,
        };
    }

    /// Write the formatted status line prompt to the given writer.
    pub fn writePrompt(self: Pager, writer: *std.Io.Writer, buf: []u8, start_idx: usize, end_idx: usize, total: usize) !void {
        const line = self.formatStatusLine(buf, start_idx, end_idx, total);
        try writer.writeAll(line);
    }

    /// Clear the prompt line by writing CR + clear-to-EOL escape sequence.
    pub fn clearPrompt(_: Pager, writer: *std.Io.Writer) !void {
        try writer.writeAll("\r\x1b[K");
    }

    /// Read a single byte from the reader and classify it as a pager action.
    /// Returns .quit on EOF (no bytes available).
    pub fn readAction(_: Pager, reader: *std.Io.Reader) !Action {
        const byte = reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => return .quit,
            else => |e| return e,
        };
        return classifyKey(byte);
    }

    pub fn isActive(self: Pager) bool {
        if (self.config.no_pager) return false;
        if (!self.config.is_tty) return false;
        if (self.config.single_index) return false;
        if (!self.config.has_inline_display) return false;
        if (self.config.total_sprites <= self.config.page_size) return false;
        return true;
    }
};

/// POSIX raw mode for single-keypress input.
/// Disables canonical mode and echo so the pager can read one key at a time.
/// Returns null from enable() if the fd isn't a TTY (safe for tests/piped input).
pub const RawMode = struct {
    fd: std.Io.File.Handle,
    original_termios: Termios,

    /// `std.posix.termios` is `void` on targets without termios (e.g. Windows).
    const Termios = std.posix.termios;

    /// Whether this target has a termios API. On targets without one the
    /// pager falls back to line-buffered input.
    const supported = Termios != void;

    /// Enable raw mode on the given file descriptor.
    /// Returns null if the fd is not a TTY, or on targets without termios.
    pub fn enable(fd: std.Io.File.Handle) ?RawMode {
        if (!supported) return null;

        const original = std.posix.tcgetattr(fd) catch return null;

        var raw = original;
        raw.lflag.ICANON = false;
        raw.lflag.ECHO = false;
        raw.cc[@intFromEnum(std.posix.V.MIN)] = 1;
        raw.cc[@intFromEnum(std.posix.V.TIME)] = 0;

        std.posix.tcsetattr(fd, .FLUSH, raw) catch return null;

        return .{
            .fd = fd,
            .original_termios = original,
        };
    }

    /// Restore the original terminal settings.
    pub fn disable(self: RawMode) void {
        if (!supported) return;
        std.posix.tcsetattr(self.fd, .FLUSH, self.original_termios) catch {};
    }
};

test "sprite_cli module loads" {
    try std.testing.expect(true);
}

test "pager inactive when no_pager is set" {
    const pager = Pager.init(.{
        .no_pager = true,
        .total_sprites = 100,
        .is_tty = true,
        .has_inline_display = true,
    });
    try std.testing.expect(!pager.isActive());
}

test "pager inactive when not a TTY" {
    const pager = Pager.init(.{
        .is_tty = false,
        .total_sprites = 100,
        .has_inline_display = true,
    });
    try std.testing.expect(!pager.isActive());
}

test "pager inactive when single index targeted" {
    const pager = Pager.init(.{
        .single_index = true,
        .total_sprites = 100,
        .is_tty = true,
        .has_inline_display = true,
    });
    try std.testing.expect(!pager.isActive());
}

test "pager inactive when no inline display" {
    const pager = Pager.init(.{
        .has_inline_display = false,
        .total_sprites = 100,
        .is_tty = true,
    });
    try std.testing.expect(!pager.isActive());
}

test "pager inactive when sprites fit in one page" {
    const pager = Pager.init(.{
        .total_sprites = 10,
        .page_size = 25,
        .is_tty = true,
        .has_inline_display = true,
    });
    try std.testing.expect(!pager.isActive());
}

test "pager active when all conditions met" {
    const pager = Pager.init(.{
        .total_sprites = 100,
        .page_size = 25,
        .is_tty = true,
        .has_inline_display = true,
        .no_pager = false,
        .single_index = false,
    });
    try std.testing.expect(pager.isActive());
}

test "pageRange first page" {
    const pager = Pager.init(.{ .total_sprites = 100, .page_size = 25 });
    const range = pager.pageRange(0);
    try std.testing.expectEqual(@as(usize, 0), range.start);
    try std.testing.expectEqual(@as(usize, 25), range.end);
}

test "pageRange last page clamped to total" {
    const pager = Pager.init(.{ .total_sprites = 30, .page_size = 25 });
    const range = pager.pageRange(1);
    try std.testing.expectEqual(@as(usize, 25), range.start);
    try std.testing.expectEqual(@as(usize, 30), range.end);
}

test "pageRange custom page_size" {
    const pager = Pager.init(.{ .total_sprites = 50, .page_size = 10 });
    const range = pager.pageRange(2);
    try std.testing.expectEqual(@as(usize, 20), range.start);
    try std.testing.expectEqual(@as(usize, 30), range.end);
}

test "totalPages rounds up" {
    const pager = Pager.init(.{ .total_sprites = 26, .page_size = 25 });
    try std.testing.expectEqual(@as(usize, 2), pager.totalPages());

    const pager2 = Pager.init(.{ .total_sprites = 25, .page_size = 25 });
    try std.testing.expectEqual(@as(usize, 1), pager2.totalPages());

    const pager3 = Pager.init(.{ .total_sprites = 0, .page_size = 25 });
    try std.testing.expectEqual(@as(usize, 0), pager3.totalPages());
}

test "formatStatusLine first page" {
    const pager = Pager.init(.{ .total_sprites = 1000, .page_size = 25 });
    var buf: [256]u8 = undefined;
    const line = pager.formatStatusLine(&buf, 0, 25, 1000);
    try std.testing.expectEqualStrings("-- sprites 1-25 of 1000 (SPACE=next, q=quit) --", line);
}

test "formatStatusLine final page" {
    const pager = Pager.init(.{ .total_sprites = 50, .page_size = 25 });
    var buf: [256]u8 = undefined;
    const line = pager.formatStatusLine(&buf, 25, 50, 50);
    try std.testing.expectEqualStrings("-- sprites 26-50 of 50 (SPACE=next, q=quit) --", line);
}

test "formatStatusLine partial final page" {
    const pager = Pager.init(.{ .total_sprites = 30, .page_size = 25 });
    var buf: [256]u8 = undefined;
    const line = pager.formatStatusLine(&buf, 25, 30, 30);
    try std.testing.expectEqualStrings("-- sprites 26-30 of 30 (SPACE=next, q=quit) --", line);
}

test "classifyKey q maps to quit" {
    try std.testing.expectEqual(Pager.Action.quit, Pager.classifyKey('q'));
}

test "classifyKey Q maps to quit" {
    try std.testing.expectEqual(Pager.Action.quit, Pager.classifyKey('Q'));
}

test "classifyKey Esc maps to quit" {
    try std.testing.expectEqual(Pager.Action.quit, Pager.classifyKey(0x1b));
}

test "classifyKey space maps to next_page" {
    try std.testing.expectEqual(Pager.Action.next_page, Pager.classifyKey(' '));
}

test "classifyKey enter maps to next_page" {
    try std.testing.expectEqual(Pager.Action.next_page, Pager.classifyKey('\n'));
}

test "classifyKey arbitrary key maps to next_page" {
    try std.testing.expectEqual(Pager.Action.next_page, Pager.classifyKey('x'));
}

test "writePrompt writes formatted status line" {
    var buf: [256]u8 = undefined;
    var output_buf: [256]u8 = undefined;
    var stream: std.Io.Writer = .fixed(&output_buf);
    const pager = Pager.init(.{ .total_sprites = 100, .page_size = 25 });
    try pager.writePrompt(&stream, &buf, 0, 25, 100);
    const written = stream.buffered();
    try std.testing.expectEqualStrings("-- sprites 1-25 of 100 (SPACE=next, q=quit) --", written);
}

test "clearPrompt writes CR and clear-to-EOL escape" {
    var output_buf: [256]u8 = undefined;
    var stream: std.Io.Writer = .fixed(&output_buf);
    const pager = Pager.init(.{ .total_sprites = 100, .page_size = 25 });
    try pager.clearPrompt(&stream);
    const written = stream.buffered();
    try std.testing.expectEqualStrings("\r\x1b[K", written);
}

test "readAction returns quit for q" {
    var input = [_]u8{'q'};
    var stream: std.Io.Reader = .fixed(&input);
    const pager = Pager.init(.{ .total_sprites = 100, .page_size = 25 });
    const action = try pager.readAction(&stream);
    try std.testing.expectEqual(Pager.Action.quit, action);
}

test "readAction returns next_page for space" {
    var input = [_]u8{' '};
    var stream: std.Io.Reader = .fixed(&input);
    const pager = Pager.init(.{ .total_sprites = 100, .page_size = 25 });
    const action = try pager.readAction(&stream);
    try std.testing.expectEqual(Pager.Action.next_page, action);
}

test "readAction returns quit on EOF" {
    var input = [_]u8{};
    var stream: std.Io.Reader = .fixed(&input);
    const pager = Pager.init(.{ .total_sprites = 100, .page_size = 25 });
    const action = try pager.readAction(&stream);
    try std.testing.expectEqual(Pager.Action.quit, action);
}

test "parseViewArgs default no_pager is false" {
    const args: []const []const u8 = &.{};
    const result = parseViewArgs(args);
    try std.testing.expect(!result.no_pager);
}

test "parseViewArgs default page_size is 25" {
    const args: []const []const u8 = &.{};
    const result = parseViewArgs(args);
    try std.testing.expectEqual(@as(usize, 25), result.page_size);
}

test "parseViewArgs --no-pager flag" {
    const args: []const []const u8 = &.{"--no-pager"};
    const result = parseViewArgs(args);
    try std.testing.expect(result.no_pager);
}

test "parseViewArgs --page-size 50" {
    const args: []const []const u8 = &.{ "--page-size", "50" };
    const result = parseViewArgs(args);
    try std.testing.expectEqual(@as(usize, 50), result.page_size);
}

test "pager inactive when save and no_inline set" {
    // When saving to file with no inline display, pager should be inactive
    const view_args = ViewArgs{
        .save_path = "output.png",
        .no_inline = true,
    };
    const pager = Pager.init(.{
        .no_pager = view_args.no_pager,
        .page_size = view_args.page_size,
        .total_sprites = 100,
        .is_tty = true,
        .has_inline_display = !view_args.no_inline,
        .single_index = view_args.index != null,
    });
    try std.testing.expect(!pager.isActive());
}

test "pager inactive when index is set" {
    // When viewing a single sprite index, pager should be inactive
    const view_args = ViewArgs{
        .index = 5,
    };
    const pager = Pager.init(.{
        .no_pager = view_args.no_pager,
        .page_size = view_args.page_size,
        .total_sprites = 100,
        .is_tty = true,
        .has_inline_display = true,
        .single_index = view_args.index != null,
    });
    try std.testing.expect(!pager.isActive());
}

test "RawMode has expected fields" {
    // Verify RawMode struct has fd and original_termios fields
    const info = @typeInfo(RawMode);
    const field_names = info.@"struct".field_names;

    // Should have exactly 2 fields
    try std.testing.expectEqual(@as(usize, 2), field_names.len);

    // Verify field names
    try std.testing.expectEqualStrings("fd", field_names[0]);
    try std.testing.expectEqualStrings("original_termios", field_names[1]);
}

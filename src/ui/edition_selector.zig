//! Launch-time Edition Selector UI for Wing Commander: Privateer.
//!
//! Shown automatically on startup when the loaded ISO image (e.g. EA's `GAME.bin`)
//! contains both `PRIV.TRE` (original 1993 campaign) and `RF.TRE` (Righteous Fire
//! expansion). Selecting an edition launches that edition's opening movie
//! (skippable via Escape/click) and proceeds into its title screen.

const std = @import("std");
const config = @import("../config.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const options_scene = @import("../game/options_scene.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const SelectionResult = enum {
    none,
    privateer,
    righteous_fire,
    exit,
};

pub const OptionRow = struct {
    title: []const u8,
    subtitle: []const u8,
    result: SelectionResult,
};

pub const OPTIONS = [_]OptionRow{
    .{
        .title = "1. WING COMMANDER: PRIVATEER",
        .subtitle = "Original 1993 Campaign - Achilles / Troy",
        .result = .privateer,
    },
    .{
        .title = "2. PRIVATEER: RIGHTEOUS FIRE",
        .subtitle = "Expansion Campaign - Jolson / New Constantinople",
        .result = .righteous_fire,
    },
    .{
        .title = "3. EXIT",
        .subtitle = "Quit to desktop",
        .result = .exit,
    },
};

/// Launcher panel layout in 320x200 framebuffer coordinates.
pub const PANEL_X: u16 = 22;
pub const PANEL_Y: u16 = 46;
pub const PANEL_W: u16 = 276;
pub const PANEL_H: u16 = 126;

pub const ROW_X: i16 = 32;
pub const ROW_Y_START: i16 = 74;
pub const ROW_W: i16 = 256;
pub const ROW_H: i16 = 28;
pub const ROW_GAP: i16 = 4;

pub const EditionSelector = struct {
    selected_idx: usize = 0,

    pub fn init() EditionSelector {
        return .{ .selected_idx = 0 };
    }

    pub fn handleKey(self: *EditionSelector, key: u32) SelectionResult {
        if (key == sdl_raw.SDLK_UP or key == sdl_raw.SDLK_W) {
            self.selected_idx = if (self.selected_idx == 0) OPTIONS.len - 1 else self.selected_idx - 1;
            return .none;
        } else if (key == sdl_raw.SDLK_DOWN or key == sdl_raw.SDLK_S) {
            self.selected_idx = (self.selected_idx + 1) % OPTIONS.len;
            return .none;
        } else if (key == sdl_raw.SDLK_1 or key == sdl_raw.SDLK_KP_1) {
            self.selected_idx = 0;
            return .privateer;
        } else if (key == sdl_raw.SDLK_2 or key == sdl_raw.SDLK_KP_2) {
            self.selected_idx = 1;
            return .righteous_fire;
        } else if (key == sdl_raw.SDLK_3 or key == sdl_raw.SDLK_KP_3 or key == sdl_raw.SDLK_ESCAPE or key == sdl_raw.SDLK_Q) {
            self.selected_idx = 2;
            return .exit;
        } else if (key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER or key == sdl_raw.SDLK_SPACE) {
            return OPTIONS[self.selected_idx].result;
        }
        return .none;
    }

    /// Return which option row index (0..2) is under `(mx, my)`, or null if none.
    pub fn hitTestRow(mx: i16, my: i16) ?usize {
        if (mx < ROW_X or mx >= ROW_X + ROW_W) return null;
        for (0..OPTIONS.len) |i| {
            const ry: i16 = ROW_Y_START + @as(i16, @intCast(i)) * (ROW_H + ROW_GAP);
            if (my >= ry and my < ry + ROW_H) return i;
        }
        return null;
    }

    pub fn updateHover(self: *EditionSelector, mx: i16, my: i16) void {
        if (hitTestRow(mx, my)) |idx| {
            self.selected_idx = idx;
        }
    }

    pub fn handleClick(self: *EditionSelector, mx: i16, my: i16) SelectionResult {
        if (hitTestRow(mx, my)) |idx| {
            self.selected_idx = idx;
            return OPTIONS[idx].result;
        }
        return .none;
    }

    pub fn toEdition(res: SelectionResult) ?config.GameEdition {
        return switch (res) {
            .privateer => .privateer,
            .righteous_fire => .righteous_fire,
            else => null,
        };
    }

    /// Render the edition launcher screen onto the 320x200 framebuffer.
    pub fn render(
        self: *const EditionSelector,
        fb: *framebuffer_mod.Framebuffer,
        palette: *const pal.Palette,
        bg: ?sprite_mod.Sprite,
        title_font: ?*const text_mod.Font,
        body_font: ?*const text_mod.Font,
        sub_font: ?*const text_mod.Font,
        cursor: ?sprite_mod.Sprite,
        mx: i16,
        my: i16,
    ) void {
        fb.clear(0);
        if (bg) |b| {
            fb.blitSprite(b, 0, 0);
        }

        const dark_idx = options_scene.findDarkestColor(palette);
        const bright_idx = options_scene.findBrightestColor(palette);
        const border_idx = findColorNear(palette, 150, 165, 200);
        const gold_idx = findColorNear(palette, 235, 200, 70);
        const sel_bg_idx = findColorNear(palette, 65, 35, 115);
        const row_bg_idx = findColorNear(palette, 20, 12, 36);
        const muted_idx = findColorNear(palette, 155, 150, 180);

        // Cover the original bottom menu bar with dark border so only launcher controls show
        fb.fillRect(0, 180, framebuffer_mod.WIDTH, 20, dark_idx);

        // Centered launcher frame (leaves the top "PRIVATEER" emblem visible!)
        fb.fillRect(PANEL_X, PANEL_Y, PANEL_W, PANEL_H, dark_idx);
        drawBorder(fb, PANEL_X, PANEL_Y, PANEL_W, PANEL_H, border_idx);
        drawBorder(fb, PANEL_X + 2, PANEL_Y + 2, PANEL_W - 4, PANEL_H - 4, sel_bg_idx);

        const panel_clip = framebuffer_mod.ClipRect{
            .x1 = @as(i32, PANEL_X) + 4,
            .y1 = @as(i32, PANEL_Y) + 4,
            .x2 = @as(i32, PANEL_X) + @as(i32, PANEL_W) - 5,
            .y2 = @as(i32, PANEL_Y) + @as(i32, PANEL_H) - 5,
        };

        // Header
        const header_text = "SELECT EDITION";
        if (title_font orelse body_font) |hf| {
            var f = hf.*;
            const tw = f.measureText(header_text);
            const hx: i32 = @as(i32, PANEL_X) + @divTrunc(@as(i32, PANEL_W) - @as(i32, @intCast(tw)), 2);
            _ = f.drawTextColoredClipped(fb, hx, @as(i32, PANEL_Y) + 9, header_text, gold_idx, panel_clip);
        }
        fb.fillRect(PANEL_X + 12, PANEL_Y + 23, PANEL_W - 24, 1, border_idx);

        // Edition rows
        for (OPTIONS, 0..) |opt, i| {
            const ry: u16 = @intCast(ROW_Y_START + @as(i16, @intCast(i)) * (ROW_H + ROW_GAP));
            const is_sel = (i == self.selected_idx);

            fb.fillRect(@intCast(ROW_X), ry, @intCast(ROW_W), @intCast(ROW_H), if (is_sel) sel_bg_idx else row_bg_idx);
            drawBorder(fb, @intCast(ROW_X), ry, @intCast(ROW_W), @intCast(ROW_H), if (is_sel) gold_idx else border_idx);

            const row_clip = framebuffer_mod.ClipRect{
                .x1 = @as(i32, ROW_X) + 4,
                .y1 = @as(i32, ry) + 2,
                .x2 = @as(i32, ROW_X) + @as(i32, ROW_W) - 5,
                .y2 = @as(i32, ry) + @as(i32, ROW_H) - 3,
            };

            if (body_font orelse sub_font) |bf| {
                var f = bf.*;
                if (f.measureText(opt.title) > @as(u16, @intCast(ROW_W - 14))) f.spacing = 0;
                _ = f.drawTextColoredClipped(
                    fb,
                    @as(i32, ROW_X) + 8,
                    @as(i32, ry) + 5,
                    opt.title,
                    if (is_sel) bright_idx else gold_idx,
                    row_clip,
                );
            }
            if (sub_font orelse body_font) |sf| {
                var f = sf.*;
                if (f.measureText(opt.subtitle) > @as(u16, @intCast(ROW_W - 14))) f.spacing = 0;
                _ = f.drawTextColoredClipped(
                    fb,
                    @as(i32, ROW_X) + 8,
                    @as(i32, ry) + 17,
                    opt.subtitle,
                    if (is_sel) bright_idx else muted_idx,
                    row_clip,
                );
            }
        }

        // Bottom hint bar
        const hint = "Click or press 1-3 / Enter   (ESC to skip intro movie)";
        if (sub_font orelse body_font) |sf| {
            var f = sf.*;
            const tw = f.measureText(hint);
            const hx: i32 = @divTrunc(@as(i32, framebuffer_mod.WIDTH) - @as(i32, @intCast(tw)), 2);
            _ = f.drawTextColoredClipped(fb, hx, 187, hint, muted_idx, framebuffer_mod.ClipRect.FULL);
        }

        // Crosshair cursor
        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (cursor) |c| {
                options_scene.renderCrosshair(fb, c, palette, mx, my);
            }
        }
    }
};

fn drawBorder(fb: *framebuffer_mod.Framebuffer, x: u16, y: u16, w: u16, h: u16, color: u8) void {
    if (w < 2 or h < 2) return;
    fb.fillRect(x, y, w, 1, color);
    fb.fillRect(x, y + h - 1, w, 1, color);
    fb.fillRect(x, y, 1, h, color);
    fb.fillRect(x + w - 1, y, 1, h, color);
}

fn findColorNear(palette: *const pal.Palette, tr: i32, tg: i32, tb: i32) u8 {
    var best_idx: u8 = 15;
    var best_dist: i32 = std.math.maxInt(i32);
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const dr = @as(i32, c.r) - tr;
        const dg = @as(i32, c.g) - tg;
        const db = @as(i32, c.b) - tb;
        const dist = dr * dr + dg * dg + db * db;
        if (dist < best_dist) {
            best_dist = dist;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

// --- Tests ---

test "EditionSelector keyboard navigation and number hotkeys" {
    var sel = EditionSelector.init();
    try std.testing.expectEqual(@as(usize, 0), sel.selected_idx);

    try std.testing.expectEqual(SelectionResult.none, sel.handleKey(sdl_raw.SDLK_DOWN));
    try std.testing.expectEqual(@as(usize, 1), sel.selected_idx);
    try std.testing.expectEqual(SelectionResult.righteous_fire, sel.handleKey(sdl_raw.SDLK_RETURN));

    try std.testing.expectEqual(SelectionResult.none, sel.handleKey(sdl_raw.SDLK_UP));
    try std.testing.expectEqual(@as(usize, 0), sel.selected_idx);
    try std.testing.expectEqual(SelectionResult.privateer, sel.handleKey(sdl_raw.SDLK_1));
    try std.testing.expectEqual(SelectionResult.righteous_fire, sel.handleKey(sdl_raw.SDLK_2));
    try std.testing.expectEqual(SelectionResult.exit, sel.handleKey(sdl_raw.SDLK_ESCAPE));
}

test "EditionSelector mouse hover and click hit-testing" {
    var sel = EditionSelector.init();

    // Row 1 (Righteous Fire): y = 74 + 32 = 106..134
    sel.updateHover(160, 115);
    try std.testing.expectEqual(@as(usize, 1), sel.selected_idx);
    try std.testing.expectEqual(SelectionResult.righteous_fire, sel.handleClick(160, 115));

    // Row 0 (Original Privateer): y = 74..102
    try std.testing.expectEqual(SelectionResult.privateer, sel.handleClick(160, 85));

    // Row 2 (Exit): y = 74 + 64 = 138..166
    try std.testing.expectEqual(SelectionResult.exit, sel.handleClick(160, 150));

    // Outside rows returns .none
    try std.testing.expectEqual(SelectionResult.none, sel.handleClick(10, 10));
}

test "EditionSelector renders non-empty launcher frame" {
    var sel = EditionSelector.init();
    var fb = framebuffer_mod.Framebuffer.create();
    var test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    test_pal.colors[1] = .{ .r = 150, .g = 165, .b = 200 };
    test_pal.colors[2] = .{ .r = 235, .g = 200, .b = 70 };
    test_pal.colors[3] = .{ .r = 65, .g = 35, .b = 115 };
    test_pal.colors[15] = .{ .r = 255, .g = 255, .b = 255 };

    sel.render(&fb, &test_pal, null, null, null, null, null, 160, 85);

    var lit: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) lit += 1;
    }
    try std.testing.expect(lit > 5000);
}

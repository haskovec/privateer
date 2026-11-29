//! Interactive Nav Map UI for Wing Commander: Privateer.
//!
//! Renders over the authentic 1993 Nav Map console (`DATA/TYPES/NAVMAP.IFF`,
//! `FORM:NMAP`: `SHAP` frame, `GRID` tactical grid, `MOUS` cursor, `FORM:BTTN`
//! `QUAD`/`NAVI`/`NEXT` button sprites, `FORM:WNDW` viewport rects, and `COLR`
//! palette indices for `SPACE.PAL`).
//!
//! Supports two modes toggled by `QUAD`/`NAVI` buttons or `Q`/`S`:
//!   - System View (`.system`): displays all `SECTORS.IFF` nav points (bases,
//!     jump points, nav beacons) in the current system plus the player's ship
//!     position and active course line.
//!   - Quadrant/Sector View (`.quadrant`): displays the Gemini Sector systems
//!     from `QUADRANT.IFF`, jump lanes from `TABLE.DAT`, and shortest-path
//!     multi-jump route plotting (`NavGraph.nextHop`), automatically locking
//!     the current system's corresponding jump point for autopilot.

const std = @import("std");
const iff = @import("../formats/iff.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const options_scene = @import("../game/options_scene.zig");
const universe_mod = @import("../game/universe.zig");
const nav_graph_mod = @import("../game/nav_graph.zig");
const bases_mod = @import("../game/bases.zig");
const sectors_mod = @import("../game/sectors.zig");
const flight_physics = @import("../flight/flight_physics.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const ViewMode = enum {
    system,
    quadrant,
};

pub const Action = enum {
    none,
    close,
    engage_autopilot,
};

pub const Rect = struct {
    x1: i16,
    y1: i16,
    x2: i16,
    y2: i16,

    pub fn contains(self: Rect, px: i16, py: i16) bool {
        return px >= self.x1 and px <= self.x2 and py >= self.y1 and py <= self.y2;
    }

    pub fn width(self: Rect) u16 {
        return if (self.x2 >= self.x1) @intCast(self.x2 - self.x1 + 1) else 0;
    }

    pub fn height(self: Rect) u16 {
        return if (self.y2 >= self.y1) @intCast(self.y2 - self.y1 + 1) else 0;
    }
};

/// Parsed sprites and layout rects from `DATA/TYPES/NAVMAP.IFF` (`FORM:NMAP`).
pub const NavMapAssets = struct {
    allocator: std.mem.Allocator,
    bg: ?sprite_mod.Sprite = null,
    grid: ?sprite_mod.Sprite = null,
    cursor: ?sprite_mod.Sprite = null,
    btn_quad: [2]?sprite_mod.Sprite = .{ null, null },
    btn_navi: [2]?sprite_mod.Sprite = .{ null, null },
    btn_next: [2]?sprite_mod.Sprite = .{ null, null },

    main_rect: Rect = .{ .x1 = 21, .y1 = 19, .x2 = 168, .y2 = 169 },
    info_rect: Rect = .{ .x1 = 187, .y1 = 19, .x2 = 299, .y2 = 96 },
    quad_rect: Rect = .{ .x1 = 203, .y1 = 146, .x2 = 260, .y2 = 169 },
    navi_rect: Rect = .{ .x1 = 203, .y1 = 171, .x2 = 260, .y2 = 193 },
    next_rect: Rect = .{ .x1 = 266, .y1 = 146, .x2 = 294, .y2 = 192 },

    /// Authentic `COLR` indices in `SPACE.PAL`:
    /// [0]=dark green, [1]=bright green, [2]=yellow, [3]=blue,
    /// [4]=light blue, [5]=red, [6]=dark red, [7]=white.
    colors: [8]u8 = .{ 107, 103, 34, 9, 6, 40, 43, 64 },

    pub fn init(allocator: std.mem.Allocator, navmap_data: ?[]const u8) NavMapAssets {
        var assets = NavMapAssets{ .allocator = allocator };
        const data = navmap_data orelse return assets;

        var root = iff.parseFile(allocator, data) catch return assets;
        defer root.deinit();
        if (!root.isContainer() or !std.mem.eql(u8, &root.form_type.?, "NMAP")) return assets;

        if (root.findChild("SHAP".*)) |c| assets.bg = decodePackFrame(allocator, c.data, 0);
        if (root.findChild("GRID".*)) |c| assets.grid = decodePackFrame(allocator, c.data, 0);
        if (root.findChild("MOUS".*)) |c| assets.cursor = decodePackFrame(allocator, c.data, 0);

        if (root.findForm("BTTN".*)) |bttn| {
            if (bttn.findChild("QUAD".*)) |c| {
                assets.btn_quad[0] = decodePackFrame(allocator, c.data, 0);
                assets.btn_quad[1] = decodePackFrame(allocator, c.data, 1);
            }
            if (bttn.findChild("NAVI".*)) |c| {
                assets.btn_navi[0] = decodePackFrame(allocator, c.data, 0);
                assets.btn_navi[1] = decodePackFrame(allocator, c.data, 1);
            }
            if (bttn.findChild("NEXT".*)) |c| {
                assets.btn_next[0] = decodePackFrame(allocator, c.data, 0);
                assets.btn_next[1] = decodePackFrame(allocator, c.data, 1);
            }
        }

        if (root.findForm("WNDW".*)) |wndw| {
            if (wndw.findChild("MAIN".*)) |c| {
                if (c.data.len >= 8) assets.main_rect = readRectLE(c.data[0..8]);
            }
            if (wndw.findChild("INFO".*)) |c| {
                if (c.data.len >= 8) assets.info_rect = readRectLE(c.data[0..8]);
            }
            if (wndw.findChild("BTTN".*)) |c| {
                if (c.data.len >= 24) {
                    assets.quad_rect = readRectLE(c.data[0..8]);
                    assets.navi_rect = readRectLE(c.data[8..16]);
                    assets.next_rect = readRectLE(c.data[16..24]);
                }
            }
        }

        if (root.findChild("COLR".*)) |c| {
            if (c.data.len >= 8) {
                @memcpy(&assets.colors, c.data[0..8]);
            }
        }

        return assets;
    }

    pub fn deinit(self: *NavMapAssets) void {
        if (self.bg) |*s| s.deinit();
        if (self.grid) |*s| s.deinit();
        if (self.cursor) |*s| s.deinit();
        for (&self.btn_quad) |*b| {
            if (b.*) |*s| s.deinit();
        }
        for (&self.btn_navi) |*b| {
            if (b.*) |*s| s.deinit();
        }
        for (&self.btn_next) |*b| {
            if (b.*) |*s| s.deinit();
        }
        self.* = .{ .allocator = self.allocator };
    }
};

fn decodePackFrame(allocator: std.mem.Allocator, data: []const u8, frame_idx: usize) ?sprite_mod.Sprite {
    var pack = scene_renderer.parseScenePack(allocator, data) catch return null;
    defer pack.deinit();
    if (frame_idx >= pack.spriteCount()) return null;
    return pack.decodeSprite(allocator, frame_idx) catch null;
}

fn readRectLE(data: []const u8) Rect {
    return .{
        .x1 = @bitCast(std.mem.readInt(u16, data[0..2], .little)),
        .y1 = @bitCast(std.mem.readInt(u16, data[2..4], .little)),
        .x2 = @bitCast(std.mem.readInt(u16, data[4..6], .little)),
        .y2 = @bitCast(std.mem.readInt(u16, data[6..8], .little)),
    };
}

/// Interactive Nav Map overlay controller (opened with `N` during space flight).
pub const NavMapUI = struct {
    mode: ViewMode = .system,
    /// Selected nav-point index (`0..nav_points.len-1`) in the current system.
    selected_nav: usize = 0,
    /// Optional star-system destination chosen on the Quadrant/Sector map.
    route_dest_system: ?u8 = null,
    /// Active quadrant filter in `.quadrant` mode: `null` = All Gemini Sector, `0..3` = single quadrant.
    quadrant_filter: ?usize = null,
    frame_counter: u32 = 0,
    next_flash_timer: u8 = 0,

    pub fn init(selected_nav: usize, route_dest_system: ?u8) NavMapUI {
        return .{
            .mode = .system,
            .selected_nav = selected_nav,
            .route_dest_system = route_dest_system,
        };
    }

    pub fn tick(self: *NavMapUI) void {
        self.frame_counter +%= 1;
        if (self.next_flash_timer > 0) self.next_flash_timer -= 1;
    }

    /// Cycle to the next nav point (in System view) or quadrant filter (in Quadrant view).
    pub fn cycleNext(
        self: *NavMapUI,
        nav_count: usize,
        uni: ?*const universe_mod.Universe,
    ) void {
        self.next_flash_timer = 8;
        switch (self.mode) {
            .system => {
                if (nav_count > 0) {
                    self.selected_nav = (self.selected_nav + 1) % nav_count;
                }
            },
            .quadrant => {
                const q_count = if (uni) |u| u.quadrants.len else 0;
                if (q_count == 0) {
                    self.quadrant_filter = null;
                } else if (self.quadrant_filter) |qf| {
                    if (qf + 1 < q_count) {
                        self.quadrant_filter = qf + 1;
                    } else {
                        self.quadrant_filter = null;
                    }
                } else {
                    self.quadrant_filter = 0;
                }
            },
        }
    }

    /// Handle keyboard input while Nav Map is open.
    pub fn handleKey(
        self: *NavMapUI,
        key: u32,
        nav_count: usize,
        uni: ?*const universe_mod.Universe,
    ) Action {
        if (key == sdl_raw.SDLK_ESCAPE or key == sdl_raw.SDLK_N) return .close;
        if (key == sdl_raw.SDLK_A or key == sdl_raw.SDLK_RETURN) return .engage_autopilot;
        if (key == sdl_raw.SDLK_Q) {
            self.mode = .quadrant;
            return .none;
        }
        if (key == sdl_raw.SDLK_S) {
            self.mode = .system;
            return .none;
        }
        if (key == sdl_raw.SDLK_TAB) {
            self.mode = if (self.mode == .system) .quadrant else .system;
            return .none;
        }
        if (key == sdl_raw.SDLK_SPACE or key == sdl_raw.SDLK_DOWN or key == sdl_raw.SDLK_RIGHT) {
            self.cycleNext(nav_count, uni);
            return .none;
        }
        if (key == sdl_raw.SDLK_UP or key == sdl_raw.SDLK_LEFT) {
            if (self.mode == .system and nav_count > 0) {
                self.selected_nav = if (self.selected_nav == 0) nav_count - 1 else self.selected_nav - 1;
            }
            return .none;
        }
        return .none;
    }

    /// Handle mouse clicks on `QUAD`/`NAVI`/`NEXT` buttons and inside the `MAIN` map viewport.
    pub fn handleClick(
        self: *NavMapUI,
        px: i16,
        py: i16,
        assets: *const NavMapAssets,
        current_system: u8,
        nav_points: []const sectors_mod.NavPoint,
        uni: ?*const universe_mod.Universe,
        nav_graph: ?*const nav_graph_mod.NavGraph,
    ) Action {
        if (assets.quad_rect.contains(px, py)) {
            self.mode = .quadrant;
            return .none;
        }
        if (assets.navi_rect.contains(px, py)) {
            self.mode = .system;
            return .none;
        }
        if (assets.next_rect.contains(px, py)) {
            self.cycleNext(nav_points.len, uni);
            return .none;
        }

        if (!assets.main_rect.contains(px, py)) return .none;

        switch (self.mode) {
            .system => {
                if (nav_points.len == 0) return .none;
                const bounds = computeNavBounds(nav_points);
                var best_dist_sq: i32 = 12 * 12;
                var best_idx: ?usize = null;
                for (nav_points, 0..) |np, i| {
                    const sp = navToScreen(assets.main_rect, bounds, np.orig_x, np.orig_z);
                    const dx: i32 = @as(i32, px) - @as(i32, sp.x);
                    const dy: i32 = @as(i32, py) - @as(i32, sp.y);
                    const d2 = dx * dx + dy * dy;
                    if (d2 <= best_dist_sq) {
                        best_dist_sq = d2;
                        best_idx = i;
                    }
                }
                if (best_idx) |idx| {
                    self.selected_nav = idx;
                    // If clicking a jump point directly, update route_dest_system to its destination
                    if (nav_points[idx].kind == .jump_point) {
                        self.route_dest_system = nav_points[idx].target_id;
                    }
                }
            },
            .quadrant => {
                const u = uni orelse return .none;
                const bounds = computeUniverseBounds(u, self.quadrant_filter) orelse return .none;
                var best_dist_sq: i32 = 10 * 10;
                var best_sys: ?u8 = null;
                for (u.quadrants, 0..) |q, qi| {
                    if (self.quadrant_filter) |qf| {
                        if (qf != qi) continue;
                    }
                    for (q.systems) |sys| {
                        const sp = sysToScreen(assets.main_rect, bounds, sys.x, sys.y);
                        const dx: i32 = @as(i32, px) - @as(i32, sp.x);
                        const dy: i32 = @as(i32, py) - @as(i32, sp.y);
                        const d2 = dx * dx + dy * dy;
                        if (d2 <= best_dist_sq) {
                            best_dist_sq = d2;
                            best_sys = sys.index;
                        }
                    }
                }
                if (best_sys) |dest| {
                    if (dest == current_system) {
                        self.route_dest_system = null;
                    } else {
                        self.route_dest_system = dest;
                        // Automatically lock the Jump Point in the current system for the first hop!
                        if (nav_graph) |ng| {
                            if (ng.nextHop(current_system, dest)) |hop| {
                                for (nav_points, 0..) |np, i| {
                                    if (np.kind == .jump_point and np.target_id == hop) {
                                        self.selected_nav = i;
                                        break;
                                    }
                                }
                            }
                        }
                    }
                }
            },
        }
        return .none;
    }

    /// Render the complete Nav Map console, tactical viewport, info panel, buttons, and cursor.
    pub fn render(
        self: *const NavMapUI,
        fb: *framebuffer_mod.Framebuffer,
        palette: *const pal.Palette,
        assets: *const NavMapAssets,
        font: ?*const text_mod.Font,
        mx: i16,
        my: i16,
        current_system: u8,
        player_pos: flight_physics.Vec3,
        nav_points: []const sectors_mod.NavPoint,
        uni: ?*const universe_mod.Universe,
        nav_graph: ?*const nav_graph_mod.NavGraph,
        base_registry: ?*const bases_mod.BaseRegistry,
        has_jump_drive: bool,
    ) void {
        fb.clear(0);

        const col_lane = assets.colors[0];
        const col_sel = assets.colors[1];
        const col_base = assets.colors[2];
        const col_jump = assets.colors[3];
        const col_nav = assets.colors[4];
        const col_red = assets.colors[5];
        const col_white = assets.colors[7];

        // 1. Background console frame (`NAVMAP.IFF/SHAP`) or procedural fallback
        if (assets.bg) |bg| {
            fb.blitSpriteOpaque(bg, 0, 0);
        } else {
            drawRectOutline(fb, assets.main_rect, col_lane);
            drawRectOutline(fb, assets.info_rect, col_lane);
        }

        // 2. Tactical grid inside `MAIN` viewport
        if (assets.grid) |grid| {
            fb.blitSprite(grid, assets.main_rect.x1, assets.main_rect.y1);
        }

        // 3. `QUAD`, `NAVI`, `NEXT` console buttons
        const quad_spr = if (self.mode == .quadrant) (assets.btn_quad[1] orelse assets.btn_quad[0]) else assets.btn_quad[0];
        const navi_spr = if (self.mode == .system) (assets.btn_navi[1] orelse assets.btn_navi[0]) else assets.btn_navi[0];
        const next_spr = if (self.next_flash_timer > 0) (assets.btn_next[1] orelse assets.btn_next[0]) else assets.btn_next[0];
        if (quad_spr) |s| fb.blitSprite(s, assets.quad_rect.x1, assets.quad_rect.y1);
        if (navi_spr) |s| fb.blitSprite(s, assets.navi_rect.x1, assets.navi_rect.y1);
        if (next_spr) |s| fb.blitSprite(s, assets.next_rect.x1, assets.next_rect.y1);

        // 4. Main map viewport contents
        switch (self.mode) {
            .system => self.renderSystemView(fb, assets, font, player_pos, nav_points, col_lane, col_sel, col_base, col_jump, col_nav, col_white),
            .quadrant => self.renderQuadrantView(fb, assets, font, current_system, uni, nav_graph, col_lane, col_sel, col_base, col_jump, col_nav, col_white),
        }

        // 5. Right-side INFO readout panel (`WNDW/INFO`)
        if (font) |f| {
            self.renderInfoPanel(fb, assets, f, current_system, player_pos, nav_points, uni, nav_graph, base_registry, has_jump_drive, col_sel, col_base, col_nav, col_red, col_white);
        }

        // 6. Nav map crosshair cursor (`NAVMAP.IFF/MOUS`)
        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (assets.cursor) |c| {
                options_scene.renderCrosshair(fb, c, palette, mx, my);
            } else {
                drawCrosshairFallback(fb, mx, my, col_white);
            }
        }
    }

    fn renderSystemView(
        self: *const NavMapUI,
        fb: *framebuffer_mod.Framebuffer,
        assets: *const NavMapAssets,
        font: ?*const text_mod.Font,
        player_pos: flight_physics.Vec3,
        nav_points: []const sectors_mod.NavPoint,
        col_lane: u8,
        col_sel: u8,
        col_base: u8,
        col_jump: u8,
        col_nav: u8,
        col_white: u8,
    ) void {
        if (nav_points.len == 0) return;
        const bounds = computeNavBounds(nav_points);

        // Convert player's flight position back to Origin units for plotting
        const inv_scale: f32 = 1.0 / sectors_mod.ORIGIN_TO_FLIGHT_SCALE;
        const p_orig_x: i32 = @intFromFloat(std.math.clamp(player_pos.x * inv_scale, -200_000.0, 200_000.0));
        const p_orig_z: i32 = @intFromFloat(std.math.clamp(player_pos.z * inv_scale, -200_000.0, 200_000.0));
        const p_scr = navToScreen(assets.main_rect, bounds, p_orig_x, p_orig_z);

        // Draw course line from player to selected nav point
        const sel_idx = @min(self.selected_nav, nav_points.len - 1);
        const sel_np = nav_points[sel_idx];
        const sel_scr = navToScreen(assets.main_rect, bounds, sel_np.orig_x, sel_np.orig_z);
        drawDashedLine(fb, p_scr.x, p_scr.y, sel_scr.x, sel_scr.y, col_lane, assets.main_rect);

        // Draw each nav point
        for (nav_points, 0..) |np, i| {
            const sp = navToScreen(assets.main_rect, bounds, np.orig_x, np.orig_z);
            const is_sel = (i == sel_idx);

            switch (np.kind) {
                .base => {
                    drawFilledDot(fb, sp.x, sp.y, 2, col_base);
                },
                .jump_point => {
                    drawCircle(fb, sp.x, sp.y, 3, col_jump);
                    setPixelClipped(fb, sp.x, sp.y, col_nav, assets.main_rect);
                },
                .nav_beacon => {
                    drawDiamond(fb, sp.x, sp.y, 2, col_nav);
                },
            }

            if (is_sel) {
                const pulse: i16 = if (((self.frame_counter / 12) & 1) == 0) 5 else 6;
                drawSelectionBracket(fb, sp.x, sp.y, pulse, col_sel, assets.main_rect);
            }

            if (font) |f| {
                var num_buf: [8]u8 = undefined;
                const lbl = std.fmt.bufPrint(&num_buf, "{d}", .{np.nav_num}) catch "";
                const tx: i16 = sp.x + 5;
                const ty: i16 = sp.y - 3;
                if (tx >= assets.main_rect.x1 and ty >= assets.main_rect.y1 and tx + 6 <= assets.main_rect.x2 and ty + 7 <= assets.main_rect.y2) {
                    _ = f.drawTextColored(fb, @intCast(tx), @intCast(ty), lbl, if (is_sel) col_sel else col_white);
                }
            }
        }

        // Draw player marker on top
        drawPlayerMarker(fb, p_scr.x, p_scr.y, col_white, assets.main_rect);
    }

    fn renderQuadrantView(
        self: *const NavMapUI,
        fb: *framebuffer_mod.Framebuffer,
        assets: *const NavMapAssets,
        font: ?*const text_mod.Font,
        current_system: u8,
        uni: ?*const universe_mod.Universe,
        nav_graph: ?*const nav_graph_mod.NavGraph,
        col_lane: u8,
        col_sel: u8,
        col_base: u8,
        col_jump: u8,
        col_nav: u8,
        col_white: u8,
    ) void {
        const u = uni orelse return;
        const bounds = computeUniverseBounds(u, self.quadrant_filter) orelse return;

        // 1. Draw jump lanes between visible systems
        if (nav_graph) |ng| {
            const n: usize = @min(@as(usize, ng.system_count), 256);
            var i: usize = 0;
            while (i < n) : (i += 1) {
                const sys_a = u.findSystemByIndex(@intCast(i)) orelse continue;
                if (!isSystemVisible(u, @intCast(i), self.quadrant_filter)) continue;
                const pa = sysToScreen(assets.main_rect, bounds, sys_a.x, sys_a.y);

                var j: usize = i + 1;
                while (j < n) : (j += 1) {
                    if (!ng.isAdjacent(@intCast(i), @intCast(j))) continue;
                    const sys_b = u.findSystemByIndex(@intCast(j)) orelse continue;
                    if (!isSystemVisible(u, @intCast(j), self.quadrant_filter)) continue;
                    const pb = sysToScreen(assets.main_rect, bounds, sys_b.x, sys_b.y);
                    drawLineClipped(fb, pa.x, pa.y, pb.x, pb.y, col_lane, assets.main_rect);
                }
            }

            // 2. Highlight plotted shortest path from current_system -> route_dest_system
            if (self.route_dest_system) |dest| {
                var cur = current_system;
                var guard: usize = 0;
                while (cur != dest and guard < 32) : (guard += 1) {
                    const nxt = ng.nextHop(cur, dest) orelse break;
                    const sa = u.findSystemByIndex(cur);
                    const sb = u.findSystemByIndex(nxt);
                    if (sa != null and sb != null) {
                        const pa = sysToScreen(assets.main_rect, bounds, sa.?.x, sa.?.y);
                        const pb = sysToScreen(assets.main_rect, bounds, sb.?.x, sb.?.y);
                        drawLineClipped(fb, pa.x, pa.y, pb.x, pb.y, col_sel, assets.main_rect);
                    }
                    cur = nxt;
                }
            }
        }

        // 3. Draw star system dots
        for (u.quadrants, 0..) |q, qi| {
            if (self.quadrant_filter) |qf| {
                if (qf != qi) continue;
            }
            for (q.systems) |sys| {
                const sp = sysToScreen(assets.main_rect, bounds, sys.x, sys.y);
                const is_player = (sys.index == current_system);
                const is_dest = if (self.route_dest_system) |d| sys.index == d else false;

                const dot_col = if (is_player)
                    col_white
                else if (is_dest)
                    col_sel
                else if (sys.hasBase())
                    col_base
                else
                    col_nav;

                drawFilledDot(fb, sp.x, sp.y, if (is_player or is_dest) 2 else 1, dot_col);
                if (is_player) {
                    drawCircle(fb, sp.x, sp.y, 4, col_white);
                }
                if (is_dest) {
                    const pulse: i16 = if (((self.frame_counter / 12) & 1) == 0) 4 else 5;
                    drawSelectionBracket(fb, sp.x, sp.y, pulse, col_sel, assets.main_rect);
                }
                // Show abbreviated labels when zoomed into a single quadrant
                if (self.quadrant_filter != null and (is_player or is_dest or sys.hasBase())) {
                    if (font) |f| {
                        const tx = sp.x + 4;
                        const ty = sp.y - 3;
                        if (tx >= assets.main_rect.x1 and ty >= assets.main_rect.y1 and ty + 7 <= assets.main_rect.y2) {
                            _ = f.drawTextColoredClipped(fb, @intCast(tx), @intCast(ty), sys.name, if (is_dest) col_sel else col_jump, .{
                                .x1 = @intCast(assets.main_rect.x1),
                                .y1 = @intCast(assets.main_rect.y1),
                                .x2 = @intCast(assets.main_rect.x2),
                                .y2 = @intCast(assets.main_rect.y2),
                            });
                        }
                    }
                }
            }
        }
    }

    fn renderInfoPanel(
        self: *const NavMapUI,
        fb: *framebuffer_mod.Framebuffer,
        assets: *const NavMapAssets,
        f: *const text_mod.Font,
        current_system: u8,
        player_pos: flight_physics.Vec3,
        nav_points: []const sectors_mod.NavPoint,
        uni: ?*const universe_mod.Universe,
        nav_graph: ?*const nav_graph_mod.NavGraph,
        base_registry: ?*const bases_mod.BaseRegistry,
        has_jump_drive: bool,
        col_sel: u8,
        col_base: u8,
        col_nav: u8,
        col_red: u8,
        col_white: u8,
    ) void {
        const ir = assets.info_rect;
        const clip = framebuffer_mod.ClipRect{
            .x1 = @intCast(@max(0, ir.x1)),
            .y1 = @intCast(@max(0, ir.y1)),
            .x2 = @intCast(@min(framebuffer_mod.WIDTH - 1, ir.x2)),
            .y2 = @intCast(@min(framebuffer_mod.HEIGHT - 1, ir.y2)),
        };
        const x: u16 = @intCast(@max(0, ir.x1 + 3));
        var y: u16 = @intCast(@max(0, ir.y1 + 3));
        const line_h: u16 = 9;
        var buf: [48]u8 = undefined;

        const sys_name: []const u8 = if (uni) |u|
            if (u.findSystemByIndex(current_system)) |s| s.name else "Unknown"
        else
            "Troy";

        switch (self.mode) {
            .system => {
                _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "SYS: {s}", .{sys_name}) catch "", col_white, clip);
                y += line_h;

                if (nav_points.len > 0) {
                    const sel = nav_points[@min(self.selected_nav, nav_points.len - 1)];
                    _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "NAV {d} LOCKED", .{sel.nav_num}) catch "", col_sel, clip);
                    y += line_h;

                    switch (sel.kind) {
                        .base => {
                            const bname: []const u8 = if (base_registry) |br|
                                if (br.findByIndex(sel.target_id)) |b| b.name else "Base"
                            else
                                "Base";
                            _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "BASE: {s}", .{bname}) catch "", col_base, clip);
                        },
                        .jump_point => {
                            const dname: []const u8 = if (uni) |u|
                                if (u.findSystemByIndex(sel.target_id)) |s| s.name else "System"
                            else
                                "System";
                            _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "JUMP: {s}", .{dname}) catch "", col_nav, clip);
                        },
                        .nav_beacon => {
                            _ = f.drawTextColoredClipped(fb, x, y, "NAV BEACON", col_nav, clip);
                        },
                    }
                    y += line_h;

                    const target_pos = sel.flightPos();
                    const dx = target_pos.x - player_pos.x;
                    const dy = target_pos.y - player_pos.y;
                    const dz = target_pos.z - player_pos.z;
                    const dist_k: u32 = @intFromFloat(@round(@sqrt(dx * dx + dy * dy + dz * dz) / 10.0));
                    _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "DIST: {d}k", .{dist_k}) catch "", col_white, clip);
                    y += line_h;
                }

                if (self.route_dest_system) |dest| {
                    if (dest != current_system) {
                        const dname = if (uni) |u| (if (u.findSystemByIndex(dest)) |s| s.name else "Dest") else "Dest";
                        const hops = if (nav_graph) |ng| ng.getDistance(current_system, dest) else null;
                        if (hops) |h| {
                            _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "RTE:{s} ({d}j)", .{ dname, h }) catch "", col_sel, clip);
                        } else {
                            _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "RTE: {s}", .{dname}) catch "", col_sel, clip);
                        }
                        y += line_h;
                    }
                }

                _ = f.drawTextColoredClipped(fb, x, y, if (has_jump_drive) "JUMP DRV: RDY" else "NO JUMP DRIVE", if (has_jump_drive) col_sel else col_red, clip);
                y += line_h;
                _ = f.drawTextColoredClipped(fb, x, y, "A:AUTO  N:EXIT", col_white, clip);
            },
            .quadrant => {
                const q_label: []const u8 = if (self.quadrant_filter) |qf|
                    if (uni) |u| (if (qf < u.quadrants.len) u.quadrants[qf].name else "Sector") else "Sector"
                else
                    "Gemini Sector";
                _ = f.drawTextColoredClipped(fb, x, y, q_label, col_white, clip);
                y += line_h;
                _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "HERE: {s}", .{sys_name}) catch "", col_base, clip);
                y += line_h;

                if (self.route_dest_system) |dest| {
                    const dsys = if (uni) |u| u.findSystemByIndex(dest) else null;
                    const dname = if (dsys) |s| s.name else "Unknown";
                    _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "DEST: {s}", .{dname}) catch "", col_sel, clip);
                    y += line_h;

                    if (nav_graph) |ng| {
                        if (ng.getDistance(current_system, dest)) |hops| {
                            const hop_id = ng.nextHop(current_system, dest);
                            const hop_name = if (hop_id) |hi|
                                (if (uni) |u| (if (u.findSystemByIndex(hi)) |s| s.name else "?") else "?")
                            else
                                "-";
                            _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "{d} JMP VIA {s}", .{ hops, hop_name }) catch "", col_nav, clip);
                        } else {
                            _ = f.drawTextColoredClipped(fb, x, y, "UNREACHABLE", col_red, clip);
                        }
                        y += line_h;
                    }

                    if (dsys) |s| {
                        if (s.base_indices.len > 0) {
                            const b0 = if (base_registry) |br| (if (br.findByIndex(s.base_indices[0])) |b| b.name else "Base") else "Base";
                            _ = f.drawTextColoredClipped(fb, x, y, std.fmt.bufPrint(&buf, "BASE: {s}", .{b0}) catch "", col_base, clip);
                        } else {
                            _ = f.drawTextColoredClipped(fb, x, y, "NO BASES", col_nav, clip);
                        }
                        y += line_h;
                    }
                } else {
                    _ = f.drawTextColoredClipped(fb, x, y, "CLICK SYSTEM", col_nav, clip);
                    y += line_h;
                    _ = f.drawTextColoredClipped(fb, x, y, "TO PLOT ROUTE", col_nav, clip);
                    y += line_h;
                }

                _ = f.drawTextColoredClipped(fb, x, y, if (has_jump_drive) "JUMP DRV: RDY" else "NO JUMP DRIVE", if (has_jump_drive) col_sel else col_red, clip);
                y += line_h;
                _ = f.drawTextColoredClipped(fb, x, y, "A:AUTO NEXT:QD", col_white, clip);
            },
        }
    }
};

// ── Coordinate Projection & Drawing Helpers ──────────────────────────

const ScreenPt = struct { x: i16, y: i16 };

const NavBounds = struct {
    min_x: i32,
    max_x: i32,
    min_z: i32,
    max_z: i32,
};

fn computeNavBounds(nav_points: []const sectors_mod.NavPoint) NavBounds {
    var min_x: i32 = -60_000;
    var max_x: i32 = 60_000;
    var min_z: i32 = -60_000;
    var max_z: i32 = 60_000;
    for (nav_points) |np| {
        min_x = @min(min_x, np.orig_x);
        max_x = @max(max_x, np.orig_x);
        min_z = @min(min_z, np.orig_z);
        max_z = @max(max_z, np.orig_z);
    }
    const pad_x = @max(@as(i32, 12_000), @divTrunc(max_x - min_x, 8));
    const pad_z = @max(@as(i32, 12_000), @divTrunc(max_z - min_z, 8));
    return .{
        .min_x = min_x - pad_x,
        .max_x = max_x + pad_x,
        .min_z = min_z - pad_z,
        .max_z = max_z + pad_z,
    };
}

fn navToScreen(r: Rect, b: NavBounds, ox: i32, oz: i32) ScreenPt {
    const rw: i64 = @max(1, @as(i64, r.x2 - r.x1 - 12));
    const rh: i64 = @max(1, @as(i64, r.y2 - r.y1 - 12));
    const rx: i64 = @max(1, @as(i64, b.max_x) - @as(i64, b.min_x));
    const rz: i64 = @max(1, @as(i64, b.max_z) - @as(i64, b.min_z));
    const nx = std.math.clamp(@divTrunc((@as(i64, ox) - @as(i64, b.min_x)) * rw, rx), 0, rw);
    // +Z is forward/north (top of map)
    const ny = std.math.clamp(@divTrunc((@as(i64, b.max_z) - @as(i64, oz)) * rh, rz), 0, rh);
    return .{
        .x = r.x1 + 6 + @as(i16, @intCast(nx)),
        .y = r.y1 + 6 + @as(i16, @intCast(ny)),
    };
}

const UniBounds = struct {
    min_x: i32,
    max_x: i32,
    min_y: i32,
    max_y: i32,
};

fn computeUniverseBounds(uni: *const universe_mod.Universe, quadrant_filter: ?usize) ?UniBounds {
    var min_x: i32 = std.math.maxInt(i32);
    var max_x: i32 = std.math.minInt(i32);
    var min_y: i32 = std.math.maxInt(i32);
    var max_y: i32 = std.math.minInt(i32);
    var count: usize = 0;

    for (uni.quadrants, 0..) |q, qi| {
        if (quadrant_filter) |qf| {
            if (qf != qi) continue;
        }
        for (q.systems) |sys| {
            min_x = @min(min_x, sys.x);
            max_x = @max(max_x, sys.x);
            min_y = @min(min_y, sys.y);
            max_y = @max(max_y, sys.y);
            count += 1;
        }
    }
    if (count == 0) return null;
    const pad_x = @max(@as(i32, 12), @divTrunc(max_x - min_x, 10));
    const pad_y = @max(@as(i32, 12), @divTrunc(max_y - min_y, 10));
    return .{
        .min_x = min_x - pad_x,
        .max_x = max_x + pad_x,
        .min_y = min_y - pad_y,
        .max_y = max_y + pad_y,
    };
}

fn sysToScreen(r: Rect, b: UniBounds, sx: i16, sy: i16) ScreenPt {
    const rw: i64 = @max(1, @as(i64, r.x2 - r.x1 - 12));
    const rh: i64 = @max(1, @as(i64, r.y2 - r.y1 - 12));
    const rx: i64 = @max(1, @as(i64, b.max_x) - @as(i64, b.min_x));
    const ry: i64 = @max(1, @as(i64, b.max_y) - @as(i64, b.min_y));
    const nx = std.math.clamp(@divTrunc((@as(i64, sx) - @as(i64, b.min_x)) * rw, rx), 0, rw);
    const ny = std.math.clamp(@divTrunc((@as(i64, b.max_y) - @as(i64, sy)) * rh, ry), 0, rh);
    return .{
        .x = r.x1 + 6 + @as(i16, @intCast(nx)),
        .y = r.y1 + 6 + @as(i16, @intCast(ny)),
    };
}

fn isSystemVisible(uni: *const universe_mod.Universe, sys_idx: u8, quadrant_filter: ?usize) bool {
    const qf = quadrant_filter orelse return true;
    const sys_q = uni.findQuadrantForSystem(sys_idx) orelse return false;
    return sys_q == qf;
}

fn setPixelClipped(fb: *framebuffer_mod.Framebuffer, x: i16, y: i16, color: u8, clip: Rect) void {
    if (x >= clip.x1 and x <= clip.x2 and y >= clip.y1 and y <= clip.y2 and
        x >= 0 and x < framebuffer_mod.WIDTH and y >= 0 and y < framebuffer_mod.HEIGHT)
    {
        fb.setPixel(@intCast(x), @intCast(y), color);
    }
}

fn drawRectOutline(fb: *framebuffer_mod.Framebuffer, r: Rect, color: u8) void {
    if (r.x2 <= r.x1 or r.y2 <= r.y1) return;
    const x: u16 = @intCast(@max(0, r.x1));
    const y: u16 = @intCast(@max(0, r.y1));
    const w = r.width();
    const h = r.height();
    fb.fillRect(x, y, w, 1, color);
    fb.fillRect(x, y + h - 1, w, 1, color);
    fb.fillRect(x, y, 1, h, color);
    fb.fillRect(x + w - 1, y, 1, h, color);
}

fn drawFilledDot(fb: *framebuffer_mod.Framebuffer, cx: i16, cy: i16, radius: i16, color: u8) void {
    var dy: i16 = -radius;
    while (dy <= radius) : (dy += 1) {
        var dx: i16 = -radius;
        while (dx <= radius) : (dx += 1) {
            const px = cx + dx;
            const py = cy + dy;
            if (px >= 0 and px < framebuffer_mod.WIDTH and py >= 0 and py < framebuffer_mod.HEIGHT) {
                fb.setPixel(@intCast(px), @intCast(py), color);
            }
        }
    }
}

fn drawDiamond(fb: *framebuffer_mod.Framebuffer, cx: i16, cy: i16, r: i16, color: u8) void {
    var dy: i16 = -r;
    while (dy <= r) : (dy += 1) {
        const span = r - @as(i16, @intCast(@abs(dy)));
        var dx: i16 = -span;
        while (dx <= span) : (dx += 1) {
            const px = cx + dx;
            const py = cy + dy;
            if (px >= 0 and px < framebuffer_mod.WIDTH and py >= 0 and py < framebuffer_mod.HEIGHT) {
                fb.setPixel(@intCast(px), @intCast(py), color);
            }
        }
    }
}

fn drawCircle(fb: *framebuffer_mod.Framebuffer, cx: i16, cy: i16, r: i16, color: u8) void {
    var x: i16 = r;
    var y: i16 = 0;
    var err: i16 = 1 - x;
    while (x >= y) {
        const pts = [_]ScreenPt{
            .{ .x = cx + x, .y = cy + y }, .{ .x = cx + y, .y = cy + x },
            .{ .x = cx - y, .y = cy + x }, .{ .x = cx - x, .y = cy + y },
            .{ .x = cx - x, .y = cy - y }, .{ .x = cx - y, .y = cy - x },
            .{ .x = cx + y, .y = cy - x }, .{ .x = cx + x, .y = cy - y },
        };
        for (pts) |p| {
            if (p.x >= 0 and p.x < framebuffer_mod.WIDTH and p.y >= 0 and p.y < framebuffer_mod.HEIGHT) {
                fb.setPixel(@intCast(p.x), @intCast(p.y), color);
            }
        }
        y += 1;
        if (err < 0) {
            err += 2 * y + 1;
        } else {
            x -= 1;
            err += 2 * (y - x + 1);
        }
    }
}

fn drawSelectionBracket(fb: *framebuffer_mod.Framebuffer, cx: i16, cy: i16, half: i16, color: u8, clip: Rect) void {
    const x1 = cx - half;
    const x2 = cx + half;
    const y1 = cy - half;
    const y2 = cy + half;
    var i: i16 = 0;
    while (i < 3) : (i += 1) {
        setPixelClipped(fb, x1 + i, y1, color, clip);
        setPixelClipped(fb, x1, y1 + i, color, clip);
        setPixelClipped(fb, x2 - i, y1, color, clip);
        setPixelClipped(fb, x2, y1 + i, color, clip);
        setPixelClipped(fb, x1 + i, y2, color, clip);
        setPixelClipped(fb, x1, y2 - i, color, clip);
        setPixelClipped(fb, x2 - i, y2, color, clip);
        setPixelClipped(fb, x2, y2 - i, color, clip);
    }
}

fn drawPlayerMarker(fb: *framebuffer_mod.Framebuffer, cx: i16, cy: i16, color: u8, clip: Rect) void {
    setPixelClipped(fb, cx, cy, color, clip);
    setPixelClipped(fb, cx - 2, cy, color, clip);
    setPixelClipped(fb, cx + 2, cy, color, clip);
    setPixelClipped(fb, cx, cy - 2, color, clip);
    setPixelClipped(fb, cx, cy + 2, color, clip);
}

fn drawCrosshairFallback(fb: *framebuffer_mod.Framebuffer, mx: i16, my: i16, color: u8) void {
    const full = Rect{ .x1 = 0, .y1 = 0, .x2 = framebuffer_mod.WIDTH - 1, .y2 = framebuffer_mod.HEIGHT - 1 };
    var i: i16 = -3;
    while (i <= 3) : (i += 1) {
        if (i == 0) continue;
        setPixelClipped(fb, mx + i, my, color, full);
        setPixelClipped(fb, mx, my + i, color, full);
    }
}

fn drawLineClipped(fb: *framebuffer_mod.Framebuffer, x0_in: i16, y0_in: i16, x1: i16, y1: i16, color: u8, clip: Rect) void {
    var x0: i32 = x0_in;
    var y0: i32 = y0_in;
    const dx: i32 = @intCast(@abs(@as(i32, x1) - x0));
    const dy: i32 = -@as(i32, @intCast(@abs(@as(i32, y1) - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err: i32 = dx + dy;
    var steps: usize = 0;
    while (steps < 640) : (steps += 1) {
        setPixelClipped(fb, @intCast(std.math.clamp(x0, -1000, 1000)), @intCast(std.math.clamp(y0, -1000, 1000)), color, clip);
        if (x0 == x1 and y0 == y1) break;
        const e2 = 2 * err;
        if (e2 >= dy) {
            err += dy;
            x0 += sx;
        }
        if (e2 <= dx) {
            err += dx;
            y0 += sy;
        }
    }
}

fn drawDashedLine(fb: *framebuffer_mod.Framebuffer, x0_in: i16, y0_in: i16, x1: i16, y1: i16, color: u8, clip: Rect) void {
    var x0: i32 = x0_in;
    var y0: i32 = y0_in;
    const dx: i32 = @intCast(@abs(@as(i32, x1) - x0));
    const dy: i32 = -@as(i32, @intCast(@abs(@as(i32, y1) - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err: i32 = dx + dy;
    var steps: usize = 0;
    while (steps < 640) : (steps += 1) {
        if ((steps % 4) < 2) {
            setPixelClipped(fb, @intCast(std.math.clamp(x0, -1000, 1000)), @intCast(std.math.clamp(y0, -1000, 1000)), color, clip);
        }
        if (x0 == x1 and y0 == y1) break;
        const e2 = 2 * err;
        if (e2 >= dy) {
            err += dy;
            x0 += sx;
        }
        if (e2 <= dx) {
            err += dx;
            y0 += sy;
        }
    }
}

// ── Tests ────────────────────────────────────────────────────────────

test "NavMapUI switches views, cycles nav points, and engages autopilot on A" {
    const allocator = std.testing.allocator;
    var assets = NavMapAssets.init(allocator, null);
    defer assets.deinit();

    var ui = NavMapUI.init(0, null);
    const navs = [_]sectors_mod.NavPoint{
        .{ .nav_num = 1, .kind = .base, .target_id = 0, .orig_x = 60_000, .orig_y = 0, .orig_z = -40_000, .radius = 2000 },
        .{ .nav_num = 2, .kind = .jump_point, .target_id = 1, .orig_x = -45_000, .orig_y = 0, .orig_z = 30_000, .radius = 2000 },
    };

    try std.testing.expectEqual(ViewMode.system, ui.mode);
    // Cycle to next nav point
    try std.testing.expectEqual(Action.none, ui.handleKey(sdl_raw.SDLK_SPACE, navs.len, null));
    try std.testing.expectEqual(@as(usize, 1), ui.selected_nav);
    // Toggle to quadrant view via QUAD button click
    try std.testing.expectEqual(Action.none, ui.handleClick(220, 155, &assets, 0, &navs, null, null));
    try std.testing.expectEqual(ViewMode.quadrant, ui.mode);
    // Engage autopilot on A
    try std.testing.expectEqual(Action.engage_autopilot, ui.handleKey(sdl_raw.SDLK_A, navs.len, null));
    // Close on N or ESC
    try std.testing.expectEqual(Action.close, ui.handleKey(sdl_raw.SDLK_N, navs.len, null));
    try std.testing.expectEqual(Action.close, ui.handleKey(sdl_raw.SDLK_ESCAPE, navs.len, null));
}

test "NavMapUI quadrant route plotting automatically locks matching jump point" {
    const allocator = std.testing.allocator;
    const testing_helpers = @import("../testing.zig");
    var assets = NavMapAssets.init(allocator, null);
    defer assets.deinit();

    const quad_data = try testing_helpers.loadFixture(allocator, "test_quadrant.bin");
    defer allocator.free(quad_data);
    var uni = try universe_mod.parseUniverse(allocator, quad_data);
    defer uni.deinit();

    const tbl_data = try testing_helpers.loadFixture(allocator, "test_table.bin");
    defer allocator.free(tbl_data);
    var ng = try nav_graph_mod.parseNavGraph(allocator, tbl_data);
    defer ng.deinit();

    // System 0 (Troy) -> System 2 (Oxford) requires first hop System 1 (Palan)
    try std.testing.expectEqual(@as(?u8, 1), ng.nextHop(0, 2));

    const navs = [_]sectors_mod.NavPoint{
        .{ .nav_num = 1, .kind = .base, .target_id = 0, .orig_x = 0, .orig_y = 0, .orig_z = 0, .radius = 2000 },
        .{ .nav_num = 2, .kind = .jump_point, .target_id = 1, .orig_x = 30_000, .orig_y = 0, .orig_z = 20_000, .radius = 2000 },
    };

    var ui = NavMapUI.init(0, null);
    ui.mode = .quadrant;

    const sys2 = uni.findSystemByIndex(2).?;
    const bounds = computeUniverseBounds(&uni, null).?;
    const pt = sysToScreen(assets.main_rect, bounds, sys2.x, sys2.y);

    _ = ui.handleClick(pt.x, pt.y, &assets, 0, &navs, &uni, &ng);
    try std.testing.expectEqual(@as(?u8, 2), ui.route_dest_system);
    // Jump point to system 1 (nav index 1) should now be locked automatically!
    try std.testing.expectEqual(@as(usize, 1), ui.selected_nav);
}

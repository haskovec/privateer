//! Real 3D multi-angle ship sprites (`APPEARNC/*.IFF` `FORM:BM3D`), Target VDU
//! wireframes/sprites (`FORM:MFDS/TARG`), and animated explosions (`FORM:BMAP`)
//! for Wing Commander: Privateer space flight.
//!
//! Origin's `FORM:APPR/FORM:BM3D` ships store:
//!   - `VSHP`: 37 concatenated mini-PAK blocks covering the viewing sphere at
//!     30-degree yaw/pitch increments (`1 top + 5×7 rings + 1 bottom = 37`),
//!     mirrored horizontally for the opposite hemisphere.
//!   - `FORM:MFDS/TARG`: 16-angle `51x51` target VDU sprites for the Right MFD.
//!
//! Origin's `FORM:APPR/FORM:BMAP` explosions (`SMLEXPL.IFF`, `MEDEXPL.IFF`,
//! `BIGEXPL.IFF`) store multi-frame RLE animation sequences in `SHAP`.

const std = @import("std");
const iff = @import("../formats/iff.zig");
const tre = @import("../formats/tre.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("scene_renderer.zig");
const framebuffer_mod = @import("framebuffer.zig");
const flight_physics = @import("../flight/flight_physics.zig");
const spawning_mod = @import("../combat/spawning.zig");
const explosions_mod = @import("../combat/explosions.zig");

pub const Vec3 = flight_physics.Vec3;
pub const Sprite = sprite_mod.Sprite;
pub const Framebuffer = framebuffer_mod.Framebuffer;
pub const ClipRect = framebuffer_mod.ClipRect;

/// Viewing-angle lookup result into a 37-angle `BM3D` `VSHP` sprite sphere.
pub const ViewSelection = struct {
    index: usize,
    flip_x: bool,
};

/// Select the best viewing-angle sprite index (`0..36`) and horizontal mirror flag
/// for a 37-angle Origin `BM3D` ship, given the vector from the ship toward the
/// viewer expressed in the ship's local coordinate frame (`+Z` = nose, `+X` = right, `+Y` = up).
pub fn selectBm3dView(to_viewer_local: Vec3) ViewSelection {
    const len = to_viewer_local.length();
    if (len < 1e-4) return .{ .index = 15, .flip_x = false };

    const inv = 1.0 / len;
    const lx = to_viewer_local.x * inv;
    const ly = std.math.clamp(to_viewer_local.y * inv, -1.0, 1.0);
    const lz = to_viewer_local.z * inv;

    // Elevation angle in degrees: -90 (below) .. +90 (above)
    const elev_deg = std.math.asin(ly) * (180.0 / std.math.pi);
    if (elev_deg >= 75.0) return .{ .index = 0, .flip_x = false };
    if (elev_deg <= -75.0) return .{ .index = 36, .flip_x = false };

    // 5 pitch bands across -75..+75 degrees:
    //   band 0: +45..+75 -> indices  1.. 7
    //   band 1: +15..+45 -> indices  8..14
    //   band 2: -15..+15 -> indices 15..21 (equatorial ring)
    //   band 3: -45..-15 -> indices 22..28
    //   band 4: -75..-45 -> indices 29..35
    const band: usize = if (elev_deg >= 45.0)
        0
    else if (elev_deg >= 15.0)
        1
    else if (elev_deg >= -15.0)
        2
    else if (elev_deg >= -45.0)
        3
    else
        4;

    // Azimuth angle from ship nose (+Z) in degrees: -180..+180
    const az_rad = std.math.atan2(lx, lz);
    const flip_x = az_rad < 0.0;
    const abs_az_deg = @abs(az_rad) * (180.0 / std.math.pi);
    // 7 yaw steps (0, 30, 60, 90, 120, 150, 180)
    const yaw_step: usize = @min(@as(usize, 6), @as(usize, @intFromFloat(@round(abs_az_deg / 30.0))));

    return .{
        .index = 1 + band * 7 + yaw_step,
        .flip_x = flip_x,
    };
}

/// Select a viewing frame index (`0..frame_count-1`) for the 16-angle `TARG` VDU sprite.
pub fn selectTargFrame(to_viewer_local: Vec3, frame_count: usize) usize {
    if (frame_count <= 1) return 0;
    const az = std.math.atan2(to_viewer_local.x, to_viewer_local.z); // -pi..+pi
    const norm = @mod(az + 2.0 * std.math.pi, 2.0 * std.math.pi) / (2.0 * std.math.pi);
    return @min(frame_count - 1, @as(usize, @intFromFloat(norm * @as(f32, @floatFromInt(frame_count)))));
}

/// Blit an indexed RLE `Sprite` centered at `(cx, cy)` with perspective `scale`,
/// optional horizontal mirroring, and strict clipping to `clip`. Transparent index `0` is skipped.
pub fn blitSpriteScaledClipped(
    fb: *Framebuffer,
    spr: Sprite,
    cx: i32,
    cy: i32,
    scale: f32,
    flip_x: bool,
    clip: ClipRect,
) void {
    if (spr.width == 0 or spr.height == 0 or scale <= 0.01) return;
    const clamped = clip.clamped() orelse return;

    const sw_f: f32 = @floatFromInt(spr.width);
    const sh_f: f32 = @floatFromInt(spr.height);
    const dst_w: i32 = @max(1, @as(i32, @intFromFloat(@round(sw_f * scale))));
    const dst_h: i32 = @max(1, @as(i32, @intFromFloat(@round(sh_f * scale))));

    const origin_x: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(spr.header.x1)) * scale));
    const origin_y: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(spr.header.y1)) * scale));

    const start_x: i32 = cx - if (flip_x) (dst_w - 1 - origin_x) else origin_x;
    const start_y: i32 = cy - origin_y;

    const min_x: i32 = @max(start_x, @as(i32, @intCast(clamped.x1)));
    const max_x: i32 = @min(start_x + dst_w - 1, @as(i32, @intCast(clamped.x2)));
    const min_y: i32 = @max(start_y, @as(i32, @intCast(clamped.y1)));
    const max_y: i32 = @min(start_y + dst_h - 1, @as(i32, @intCast(clamped.y2)));
    if (min_x > max_x or min_y > max_y) return;

    const w_usize: usize = spr.width;
    const h_usize: usize = spr.height;

    var dy: i32 = min_y;
    while (dy <= max_y) : (dy += 1) {
        const sy_num: usize = @intCast(dy - start_y);
        const src_y: usize = @min(h_usize - 1, (sy_num * h_usize) / @as(usize, @intCast(dst_h)));
        const row_off = src_y * w_usize;
        const dst_row_off = @as(usize, @intCast(dy)) * framebuffer_mod.WIDTH;

        var dx: i32 = min_x;
        while (dx <= max_x) : (dx += 1) {
            const sx_num: usize = @intCast(dx - start_x);
            var src_x: usize = @min(w_usize - 1, (sx_num * w_usize) / @as(usize, @intCast(dst_w)));
            if (flip_x) src_x = w_usize - 1 - src_x;

            const px = spr.pixels[row_off + src_x];
            if (px != 0) {
                fb.pixels[dst_row_off + @as(usize, @intCast(dx))] = px;
            }
        }
    }
}

/// Decoded 37-angle 3D ship appearance (`VSHP`) + 16-angle Right MFD target display (`TARG`).
pub const ShipAppearance = struct {
    views: []Sprite,
    targ_views: []Sprite,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *ShipAppearance) void {
        for (self.views) |*s| s.deinit();
        if (self.views.len > 0) self.allocator.free(self.views);
        for (self.targ_views) |*s| s.deinit();
        if (self.targ_views.len > 0) self.allocator.free(self.targ_views);
        self.views = &.{};
        self.targ_views = &.{};
    }

    /// Parse a `FORM:APPR/FORM:BM3D` file (e.g. `TALPIR.IFF`, `DRALTHI.IFF`, `DRAYMAN.IFF`).
    pub fn parse(allocator: std.mem.Allocator, iff_data: []const u8) !ShipAppearance {
        var root = iff.parseFile(allocator, iff_data) catch return error.InvalidFormat;
        defer root.deinit();

        if (!root.isContainer()) return error.InvalidFormat;
        const bm3d = root.findForm("BM3D".*) orelse return error.InvalidFormat;

        // 1. Decode concatenated mini-PAK viewing angles from VSHP
        const vshp = bm3d.findChild("VSHP".*) orelse return error.MissingVshp;
        var view_list: std.ArrayListUnmanaged(Sprite) = .empty;
        errdefer {
            for (view_list.items) |*s| s.deinit();
            view_list.deinit(allocator);
        }

        var off: usize = 0;
        while (off + 8 <= vshp.data.len) {
            const bsz: usize = std.mem.readInt(u32, vshp.data[off..][0..4], .little);
            if (bsz < 8 or off + bsz > vshp.data.len) break;
            const entry = std.mem.readInt(u32, vshp.data[off + 4 ..][0..4], .little);
            const ro: usize = @intCast(entry & 0x00FF_FFFF);
            if (ro >= 8 and ro + sprite_mod.HEADER_SIZE <= bsz) {
                if (sprite_mod.decode(allocator, vshp.data[off + ro .. off + bsz])) |spr| {
                    try view_list.append(allocator, spr);
                } else |_| {}
            }
            off += bsz;
        }
        if (view_list.items.len == 0) return error.NoSpritesDecoded;

        // 2. Decode optional 16-angle Right MFD target VDU sprites from FORM:MFDS/TARG
        var targ_list: std.ArrayListUnmanaged(Sprite) = .empty;
        errdefer {
            for (targ_list.items) |*s| s.deinit();
            targ_list.deinit(allocator);
        }

        if (bm3d.findForm("MFDS".*)) |mfds| {
            if (mfds.findChild("TARG".*)) |targ| {
                if (scene_renderer.parseScenePack(allocator, targ.data)) |pack_val| {
                    var pack = pack_val;
                    defer pack.deinit();
                    for (0..pack.spriteCount()) |si| {
                        if (pack.decodeSprite(allocator, si)) |spr| {
                            try targ_list.append(allocator, spr);
                        } else |_| {}
                    }
                } else |_| {}
            }
        }

        return .{
            .views = try view_list.toOwnedSlice(allocator),
            .targ_views = try targ_list.toOwnedSlice(allocator),
            .allocator = allocator,
        };
    }

    pub fn getView(self: *const ShipAppearance, idx: usize) ?Sprite {
        if (self.views.len == 0) return null;
        return self.views[@min(idx, self.views.len - 1)];
    }

    pub fn getTargView(self: *const ShipAppearance, idx: usize) ?Sprite {
        if (self.targ_views.len == 0) return null;
        return self.targ_views[@min(idx, self.targ_views.len - 1)];
    }
};

/// Multi-frame animated explosion sprite sheet parsed from `SMLEXPL.IFF` / `MEDEXPL.IFF` / `BIGEXPL.IFF`.
pub const ExplosionSheet = struct {
    frames: []Sprite,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *ExplosionSheet) void {
        for (self.frames) |*s| s.deinit();
        if (self.frames.len > 0) self.allocator.free(self.frames);
        self.frames = &.{};
    }

    pub fn parse(allocator: std.mem.Allocator, iff_data: []const u8) !ExplosionSheet {
        var root = iff.parseFile(allocator, iff_data) catch return error.InvalidFormat;
        defer root.deinit();

        const bmap = root.findForm("BMAP".*) orelse return error.InvalidFormat;
        const shap = bmap.findChild("SHAP".*) orelse return error.MissingShap;

        var list: std.ArrayListUnmanaged(Sprite) = .empty;
        errdefer {
            for (list.items) |*s| s.deinit();
            list.deinit(allocator);
        }

        if (scene_renderer.parseScenePack(allocator, shap.data)) |pack_val| {
            var pack = pack_val;
            defer pack.deinit();
            for (0..pack.spriteCount()) |i| {
                if (pack.decodeSprite(allocator, i)) |spr| {
                    try list.append(allocator, spr);
                } else |_| {}
            }
        } else |_| {
            // Animated APPEARNC BMAPs (`ASTROID1/2`, `JUMP`, `FOOD`, etc.) store a 0xC1-tagged
            // offset table `[u32 total_size][N * (u24 offset | 0xC1<<24)]` followed by RLE sprites.
            if (shap.data.len < 8) return error.InvalidFormat;
            const total_sz: usize = std.mem.readInt(u32, shap.data[0..4], .little);
            const limit: usize = if (total_sz >= 8 and total_sz <= shap.data.len) total_sz else shap.data.len;
            const first_raw = std.mem.readInt(u32, shap.data[4..8], .little);
            const first_off: usize = @intCast(first_raw & 0x00FF_FFFF);
            if (first_off < 8 or first_off > limit or ((first_off - 4) % 4) != 0) return error.InvalidFormat;
            const frame_count = (first_off - 4) / 4;

            for (0..frame_count) |i| {
                const entry_off = 4 + i * 4;
                const start: usize = @intCast(std.mem.readInt(u32, shap.data[entry_off..][0..4], .little) & 0x00FF_FFFF);
                const end: usize = if (i + 1 < frame_count)
                    @intCast(std.mem.readInt(u32, shap.data[entry_off + 4 ..][0..4], .little) & 0x00FF_FFFF)
                else
                    limit;
                if (start < first_off or end <= start or end > limit) continue;
                if (sprite_mod.decode(allocator, shap.data[start..end])) |spr| {
                    try list.append(allocator, spr);
                } else |_| {}
            }
        }
        if (list.items.len == 0) return error.NoSpritesDecoded;

        return .{
            .frames = try list.toOwnedSlice(allocator),
            .allocator = allocator,
        };
    }

    pub fn frameForProgress(self: *const ExplosionSheet, progress: f32) ?Sprite {
        if (self.frames.len == 0) return null;
        const clamped = std.math.clamp(progress, 0.0, 0.999);
        const idx: usize = @intFromFloat(clamped * @as(f32, @floatFromInt(self.frames.len)));
        return self.frames[@min(idx, self.frames.len - 1)];
    }

    pub fn frameAt(self: *const ExplosionSheet, index: usize) ?Sprite {
        if (self.frames.len == 0) return null;
        return self.frames[index % self.frames.len];
    }
};

/// Alias for multi-frame `FORM:APPR/FORM:BMAP` sprite sheets (bases, jump points, asteroids, suns, pods).
pub const BmapSheet = ExplosionSheet;

/// Bank of decoded 3D ship appearances, explosion sheets, and space landmark/hazard sprites
/// loaded from the active TRE archive.
pub const SpaceSpriteBank = struct {
    pirate: ?ShipAppearance = null,
    retro: ?ShipAppearance = null,
    kilrathi: ?ShipAppearance = null,
    militia: ?ShipAppearance = null,
    confed: ?ShipAppearance = null,
    merchant: ?ShipAppearance = null,

    expl_small: ?ExplosionSheet = null,
    expl_med: ?ExplosionSheet = null,
    expl_big: ?ExplosionSheet = null,

    // Authentic 3D space base / planet / station appearances (4 frames each)
    base_agric: ?BmapSheet = null, // AGRIC.IFF (type 4: Agricultural)
    base_pleasure: ?BmapSheet = null, // PLEASURE.IFF (type 1: Pleasure)
    base_refine: ?BmapSheet = null, // REFINE.IFF (type 2: Refinery)
    base_roid: ?BmapSheet = null, // ROIDBASE.IFF (type 3 Mining / type 5 Pirate)
    base_detroit: ?BmapSheet = null, // DETROIT.IFF (New Detroit, base 32)
    base_const: ?BmapSheet = null, // CONST.IFF (New Constantinople, base 31)
    base_oxford: ?BmapSheet = null, // OXFORD.IFF (Oxford, base 39)
    base_perry: ?BmapSheet = null, // PERRY.IFF (Perry Naval Base, base 41)
    base_derelict: ?BmapSheet = null, // DERLCT.IFF (Derelict Base, base 59)

    // Animated space landmarks, hazards, cargo canisters, and celestial sky props
    jump_point: ?BmapSheet = null, // APPEARNC/JUMP.IFF (9 swirling frames)
    asteroid_1: ?BmapSheet = null, // ASTROID1.IFF (12 rotating frames)
    asteroid_2: ?BmapSheet = null, // ASTROID2.IFF (12 rotating frames)
    cargo_pod: ?BmapSheet = null, // APPEARNC/FOOD.IFF (12 tumbling frames)
    sun_yellow: ?BmapSheet = null, // SUNYEL.IFF
    sun_red: ?BmapSheet = null, // SUNRED.IFF
    sun_blue: ?BmapSheet = null, // SUNBLUE.IFF
    nebula: ?BmapSheet = null, // NEBULA1.IFF

    pub fn init() SpaceSpriteBank {
        return .{};
    }

    pub fn deinit(self: *SpaceSpriteBank) void {
        if (self.pirate) |*s| s.deinit();
        if (self.retro) |*s| s.deinit();
        if (self.kilrathi) |*s| s.deinit();
        if (self.militia) |*s| s.deinit();
        if (self.confed) |*s| s.deinit();
        if (self.merchant) |*s| s.deinit();
        if (self.expl_small) |*e| e.deinit();
        if (self.expl_med) |*e| e.deinit();
        if (self.expl_big) |*e| e.deinit();
        if (self.base_agric) |*b| b.deinit();
        if (self.base_pleasure) |*b| b.deinit();
        if (self.base_refine) |*b| b.deinit();
        if (self.base_roid) |*b| b.deinit();
        if (self.base_detroit) |*b| b.deinit();
        if (self.base_const) |*b| b.deinit();
        if (self.base_oxford) |*b| b.deinit();
        if (self.base_perry) |*b| b.deinit();
        if (self.base_derelict) |*b| b.deinit();
        if (self.jump_point) |*b| b.deinit();
        if (self.asteroid_1) |*b| b.deinit();
        if (self.asteroid_2) |*b| b.deinit();
        if (self.cargo_pod) |*b| b.deinit();
        if (self.sun_yellow) |*b| b.deinit();
        if (self.sun_red) |*b| b.deinit();
        if (self.sun_blue) |*b| b.deinit();
        if (self.nebula) |*b| b.deinit();
        self.* = .{};
    }

    fn loadShip(allocator: std.mem.Allocator, index: *const tre.TreIndex, tre_data: []const u8, filename: []const u8) ?ShipAppearance {
        const entry = index.findEntry(filename) orelse return null;
        const raw = tre.extractFileData(tre_data, entry.offset, entry.size) catch return null;
        return ShipAppearance.parse(allocator, raw) catch null;
    }

    fn loadExplosion(allocator: std.mem.Allocator, index: *const tre.TreIndex, tre_data: []const u8, filename: []const u8) ?ExplosionSheet {
        const entry = index.findEntry(filename) orelse return null;
        const raw = tre.extractFileData(tre_data, entry.offset, entry.size) catch return null;
        return ExplosionSheet.parse(allocator, raw) catch null;
    }

    fn loadBmapBySuffix(allocator: std.mem.Allocator, index: *const tre.TreIndex, tre_data: []const u8, suffix: []const u8) ?BmapSheet {
        const entry = index.findEntryByPathSuffix(suffix) orelse return null;
        const raw = tre.extractFileData(tre_data, entry.offset, entry.size) catch return null;
        return BmapSheet.parse(allocator, raw) catch null;
    }

    /// Load all faction ship appearances, explosions, and 3D space landmarks/hazards from the active TRE.
    pub fn loadFromTre(allocator: std.mem.Allocator, index: *const tre.TreIndex, tre_data: []const u8) SpaceSpriteBank {
        return .{
            .pirate = loadShip(allocator, index, tre_data, "TALPIR.IFF"),
            .retro = loadShip(allocator, index, tre_data, "TALRELIG.IFF"),
            .kilrathi = loadShip(allocator, index, tre_data, "DRALTHI.IFF"),
            .militia = loadShip(allocator, index, tre_data, "TALMIL.IFF"),
            .confed = loadShip(allocator, index, tre_data, "GLADIUS.IFF") orelse loadShip(allocator, index, tre_data, "FIGHTER.IFF"),
            .merchant = loadShip(allocator, index, tre_data, "DRAYMAN.IFF") orelse loadShip(allocator, index, tre_data, "MERCHANT.IFF"),
            .expl_small = loadExplosion(allocator, index, tre_data, "SMLEXPL.IFF"),
            .expl_med = loadExplosion(allocator, index, tre_data, "MEDEXPL.IFF"),
            .expl_big = loadExplosion(allocator, index, tre_data, "BIGEXPL.IFF"),
            .base_agric = loadExplosion(allocator, index, tre_data, "AGRIC.IFF"),
            .base_pleasure = loadExplosion(allocator, index, tre_data, "PLEASURE.IFF"),
            .base_refine = loadExplosion(allocator, index, tre_data, "REFINE.IFF"),
            .base_roid = loadExplosion(allocator, index, tre_data, "ROIDBASE.IFF"),
            .base_detroit = loadExplosion(allocator, index, tre_data, "DETROIT.IFF"),
            .base_const = loadExplosion(allocator, index, tre_data, "CONST.IFF"),
            .base_oxford = loadExplosion(allocator, index, tre_data, "OXFORD.IFF"),
            .base_perry = loadExplosion(allocator, index, tre_data, "PERRY.IFF"),
            .base_derelict = loadExplosion(allocator, index, tre_data, "DERLCT.IFF"),
            .jump_point = loadBmapBySuffix(allocator, index, tre_data, "APPEARNC/JUMP.IFF"),
            .asteroid_1 = loadExplosion(allocator, index, tre_data, "ASTROID1.IFF"),
            .asteroid_2 = loadExplosion(allocator, index, tre_data, "ASTROID2.IFF"),
            .cargo_pod = loadBmapBySuffix(allocator, index, tre_data, "APPEARNC/FOOD.IFF") orelse loadExplosion(allocator, index, tre_data, "FOOD.IFF"),
            .sun_yellow = loadExplosion(allocator, index, tre_data, "SUNYEL.IFF"),
            .sun_red = loadExplosion(allocator, index, tre_data, "SUNRED.IFF"),
            .sun_blue = loadExplosion(allocator, index, tre_data, "SUNBLUE.IFF"),
            .nebula = loadExplosion(allocator, index, tre_data, "NEBULA1.IFF"),
        };
    }

    pub fn loadedShipCount(self: *const SpaceSpriteBank) usize {
        var n: usize = 0;
        if (self.pirate != null) n += 1;
        if (self.retro != null) n += 1;
        if (self.kilrathi != null) n += 1;
        if (self.militia != null) n += 1;
        if (self.confed != null) n += 1;
        if (self.merchant != null) n += 1;
        return n;
    }

    pub fn loadedLandmarkCount(self: *const SpaceSpriteBank) usize {
        var n: usize = 0;
        if (self.base_agric != null) n += 1;
        if (self.base_pleasure != null) n += 1;
        if (self.base_refine != null) n += 1;
        if (self.base_roid != null) n += 1;
        if (self.base_detroit != null) n += 1;
        if (self.base_const != null) n += 1;
        if (self.base_oxford != null) n += 1;
        if (self.base_perry != null) n += 1;
        if (self.base_derelict != null) n += 1;
        if (self.jump_point != null) n += 1;
        if (self.asteroid_1 != null) n += 1;
        if (self.asteroid_2 != null) n += 1;
        if (self.cargo_pod != null) n += 1;
        return n;
    }

    /// Resolve the authentic `FORM:BMAP` sprite sheet for any `BASES.IFF` base ID and base type.
    pub fn baseAppearance(self: *const SpaceSpriteBank, base_id: u8, base_type: u8) ?*const BmapSheet {
        // Unique bases (BASES.IFF type 6) have bespoke planet/station sprites
        switch (base_id) {
            31 => if (self.base_const) |*b| return b, // New Constantinople
            32 => if (self.base_detroit) |*b| return b, // New Detroit
            39 => if (self.base_oxford) |*b| return b, // Oxford
            41 => if (self.base_perry) |*b| return b, // Perry Naval Base
            59 => if (self.base_derelict) |*b| return b, // Derelict Base
            else => {},
        }
        return switch (base_type) {
            1 => if (self.base_pleasure) |*b| b else null,
            2 => if (self.base_refine) |*b| b else null,
            3, 5 => if (self.base_roid) |*b| b else null,
            4 => if (self.base_agric) |*b| b else null,
            6 => if (self.base_perry) |*b| b else if (self.base_const) |*b| b else null,
            else => if (self.base_agric) |*b| b else if (self.base_roid) |*b| b else null,
        };
    }

    pub fn asteroidSheet(self: *const SpaceSpriteBank, variant: u8) ?*const BmapSheet {
        if ((variant & 1) == 0) {
            if (self.asteroid_1) |*a| return a;
            if (self.asteroid_2) |*a| return a;
        } else {
            if (self.asteroid_2) |*a| return a;
            if (self.asteroid_1) |*a| return a;
        }
        return null;
    }

    pub fn sunForSystem(self: *const SpaceSpriteBank, system_id: u8) ?*const BmapSheet {
        return switch (system_id % 3) {
            0 => if (self.sun_yellow) |*s| s else if (self.sun_red) |*s| s else null,
            1 => if (self.sun_red) |*s| s else if (self.sun_yellow) |*s| s else null,
            else => if (self.sun_blue) |*s| s else if (self.sun_yellow) |*s| s else null,
        };
    }

    pub fn shipForFaction(self: *const SpaceSpriteBank, faction: spawning_mod.SpawnFaction) ?*const ShipAppearance {
        return switch (faction) {
            .pirate => if (self.pirate) |*s| s else null,
            .retro => if (self.retro) |*s| s else null,
            .kilrathi => if (self.kilrathi) |*s| s else null,
            .militia => if (self.militia) |*s| s else null,
            .confed => if (self.confed) |*s| s else null,
            .merchant => if (self.merchant) |*s| s else null,
        };
    }

    pub fn explosionForSize(self: *const SpaceSpriteBank, size: explosions_mod.ExplosionSize) ?*const ExplosionSheet {
        return switch (size) {
            .small => if (self.expl_small) |*e| e else null,
            .medium => if (self.expl_med) |*e| e else if (self.expl_big) |*e| e else null,
            .big, .death => if (self.expl_big) |*e| e else if (self.expl_med) |*e| e else null,
        };
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "selectBm3dView covers top pole, bottom pole, equatorial yaw steps, and mirroring" {
    // Top pole (+Y) -> index 0
    const top = selectBm3dView(.{ .x = 0, .y = 1, .z = 0 });
    try std.testing.expectEqual(@as(usize, 0), top.index);

    // Bottom pole (-Y) -> index 36
    const bot = selectBm3dView(.{ .x = 0, .y = -1, .z = 0 });
    try std.testing.expectEqual(@as(usize, 36), bot.index);

    // Equatorial nose (+Z) -> band 2, yaw_step 0 = index 15
    const front = selectBm3dView(.{ .x = 0, .y = 0, .z = 1 });
    try std.testing.expectEqual(@as(usize, 15), front.index);
    try std.testing.expect(!front.flip_x);

    // Equatorial rear (-Z) -> band 2, yaw_step 6 = index 21
    const rear = selectBm3dView(.{ .x = 0, .y = 0, .z = -1 });
    try std.testing.expectEqual(@as(usize, 21), rear.index);

    // Right broadside (+X) -> band 2, yaw_step 3 = index 18, unflipped
    const right_side = selectBm3dView(.{ .x = 1, .y = 0, .z = 0 });
    try std.testing.expectEqual(@as(usize, 18), right_side.index);
    try std.testing.expect(!right_side.flip_x);

    // Left broadside (-X) -> same index 18, mirrored horizontally
    const left_side = selectBm3dView(.{ .x = -1, .y = 0, .z = 0 });
    try std.testing.expectEqual(@as(usize, 18), left_side.index);
    try std.testing.expect(left_side.flip_x);
}

test "blitSpriteScaledClipped scales, mirrors, skips index 0, and respects ClipRect" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.dupe(u8, &[_]u8{
        10, 0,  20,
        0,  30, 0,
        40, 0,  50,
    });
    var spr = Sprite{
        .header = .{ .x1 = 1, .x2 = 1, .y1 = 1, .y2 = 1 },
        .width = 3,
        .height = 3,
        .pixels = pixels,
        .allocator = allocator,
    };
    defer spr.deinit();

    var fb = Framebuffer.create();
    const clip = ClipRect{ .x1 = 10, .y1 = 10, .x2 = 30, .y2 = 30 };
    blitSpriteScaledClipped(&fb, spr, 20, 20, 2.0, false, clip);

    // Center pixel (30) should be drawn at (20, 20), and transparent pixels remain 0
    try std.testing.expectEqual(@as(u8, 30), fb.pixels[20 * framebuffer_mod.WIDTH + 20]);
    try std.testing.expectEqual(@as(u8, 0), fb.pixels[5 * framebuffer_mod.WIDTH + 5]);

    // Mirror horizontally and verify top-left corner becomes 20 instead of 10
    var fb2 = Framebuffer.create();
    blitSpriteScaledClipped(&fb2, spr, 20, 20, 1.0, true, clip);
    try std.testing.expectEqual(@as(u8, 20), fb2.pixels[19 * framebuffer_mod.WIDTH + 19]);
    try std.testing.expectEqual(@as(u8, 10), fb2.pixels[19 * framebuffer_mod.WIDTH + 21]);
}

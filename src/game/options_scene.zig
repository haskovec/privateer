//! OPTIONS.IFF scene parser and animated base scene engine for Wing Commander: Privateer.
//!
//! `DATA\OPTIONS\OPTIONS.IFF` (`FORM:OPTS`) is the master layout database for every
//! landed base screen (landing pads, main concourses, bars, ship dealers, guilds).
//! Each scene ID from `GAMEFLOW.IFF` (`FORM:SCEN.INFO`) indexes directly into
//! `OPTIONS.IFF`'s `TABL` offset table.
//!
//! File layout (reverse-engineered from PRCD.EXE):
//!   FORM:OPTS
//!     TABL                   N * u32 LE file offsets (one per scene ID 0..70)
//!     [at offset]:
//!       u32 LE record_size
//!       FORM:SCEN
//!         FORM:RECT*         axis-aligned clickable hotspot
//!           INFO (1 byte)    hotspot ID matching GAMEFLOW FORM:SPRT.INFO
//!           LABL (cstr)      hover label (e.g., "Launch", "Exit")
//!           CORD (8 bytes)   i16 LE: x1, y1, x2, y2
//!         FORM:REGN*         quadrilateral clickable hotspot
//!           INFO (1 byte)    hotspot ID matching GAMEFLOW FORM:SPRT.INFO
//!           LABL (cstr)      hover label (e.g., "Main Concourse", "Bar")
//!           CORD (16 bytes)  4x (i16, i16) LE in Z-order: TL, TR, BL, BR
//!         FORM:BACK
//!           PALT (2 bytes)   u16 LE palette index into OPTPALS.PAK
//!           SHAP*            background & animated sprite layers from OPTSHPS.PAK:
//!             type 0 (8B):   [u16=0][u16 res_id][i16 x][i16 y]          continuous loop
//!             type 3 (10B):  [u16=3][u16 res_id][i16 x][i16 y][u16 p]   random trigger (hidden when idle)
//!             type 4 (10B):  [u16=4][u16 res_id][i16 x][i16 y][u16 p]   random trigger (frame 0 when idle)
//!             type 5 (10B):  [u16=5][u16 res_id][i16 x][i16 y][u16 div] frame-divided continuous loop
//!         FORM:SHIP (optional, landing pads only)
//!           INFO (4 bytes)   ship type IDs corresponding to the 4 embedded sprites (e.g. [0, 2, 3, 1])
//!           SHAP (N bytes)   embedded 4-sprite SHP pack (Tarsus, Centurion, Galaxy, Orion)

const std = @import("std");
const iff = @import("../formats/iff.zig");
const pak = @import("../formats/pak.zig");
const room_assets = @import("room_assets.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const scene_mod = @import("scene.zig");
const click_region = @import("click_region.zig");

pub const Error = error{
    InvalidFormat,
    SceneNotFound,
    OutOfMemory,
};

/// Animation mode for a `FORM:BACK` `SHAP` layer (matches PRCD.EXE vtables).
pub const AnimType = enum(u16) {
    /// Continuous loop every tick (vtable 0x06cc); static when frame count == 1.
    loop = 0,
    /// Randomly triggered (prob = param / 1000 per tick); hidden when idle (vtable 0x0647).
    random_hidden = 3,
    /// Randomly triggered (prob = param / 1000 per tick); shows frame 0 when idle (vtable 0x0617).
    random_visible = 4,
    /// Continuous loop advancing 1 frame every `param + 1` ticks (vtable 0x0677).
    slow_loop = 5,
};

/// A background or animated sprite layer declared in `FORM:BACK`.
pub const BackShape = struct {
    anim_type: AnimType,
    /// Resource index in `OPTSHPS.PAK` (when `< 300`).
    resource_id: u16,
    x: i16,
    y: i16,
    /// Probability per 1000 (types 3/4) or tick divider (type 5).
    param: u16,
};

/// Geometry for an interactive hotspot (`FORM:RECT` or `FORM:REGN`).
pub const HotspotShape = union(enum) {
    rect: struct { x1: i16, y1: i16, x2: i16, y2: i16 },
    /// 4 vertices in `OPTIONS.IFF` Z-order: [TL, TR, BL, BR].
    quad: [4][2]i16,
};

/// A clickable hotspot defined in `OPTIONS.IFF`.
pub const Hotspot = struct {
    /// Matches `GAMEFLOW.IFF` `FORM:SPRT.info`.
    info: u8,
    /// Owned hover label string (e.g., "Main Concourse", "Launch").
    label: []const u8,
    shape: HotspotShape,
};

/// Embedded player ship overlay (`FORM:SHIP`) for landing pad scenes.
pub const ShipOverlay = struct {
    /// Ship ID mapped to each sprite slot in `shap_data` (typically [0, 2, 3, 1]).
    ship_ids: [4]u8,
    ship_id_count: usize,
    /// Borrowed slice into `OPTIONS.IFF` containing the embedded SHP pack.
    shap_data: []const u8,

    /// Find the sprite index matching `ship_id` (0 = Tarsus), falling back to 0.
    pub fn spriteIndexForShip(self: ShipOverlay, ship_id: u8) usize {
        for (self.ship_ids[0..self.ship_id_count], 0..) |id, i| {
            if (id == ship_id) return i;
        }
        return 0;
    }
};

/// An interactive animated NPC foreground sprite declared in `FORM:FORE/FORM:SPRT`
/// (e.g., Bartenders, Fixers like Sandra Goodin/Lynn Murphy/Monkhouse, Guild Receptionists).
pub const ForeSprite = struct {
    /// Matches `GAMEFLOW.IFF` `FORM:SPRT.info` (e.g., 216=Bartender, 7=Sandra Goodin, 223=Guild NPC).
    sprite_id: u8,
    /// Resource index in `OPTSHPS.PAK` (or `OPTSHPS2.PAK` when >= 300).
    resource_id: u16,
    x: i16,
    y: i16,
    /// Owned hover label string (e.g., "Talk to Bartender").
    label: []const u8,
    /// Clickable bounding box in 320x200 coordinates.
    x1: i16,
    y1: i16,
    x2: i16,
    y2: i16,
    /// Optional frame index sequence from `SEQU` chunk.
    sequence: []u16,
};

/// Parsed metadata for a single scene in `OPTIONS.IFF`.
pub const SceneDef = struct {
    scene_id: u8,
    /// Index into `OPTPALS.PAK` from `FORM:BACK/PALT`.
    palette_id: ?u16,
    back_shapes: []BackShape,
    fore_sprites: []ForeSprite,
    hotspots: []Hotspot,
    ship_overlay: ?ShipOverlay,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *SceneDef) void {
        for (self.hotspots) |hs| {
            self.allocator.free(hs.label);
        }
        self.allocator.free(self.hotspots);
        for (self.fore_sprites) |fs| {
            self.allocator.free(fs.label);
            if (fs.sequence.len > 0) self.allocator.free(fs.sequence);
        }
        self.allocator.free(self.fore_sprites);
        self.allocator.free(self.back_shapes);
    }
};

/// Indexed view over an `OPTIONS.IFF` buffer.
pub const OptionsArchive = struct {
    data: []const u8,
    offsets: []u32,
    allocator: std.mem.Allocator,

    pub fn parse(allocator: std.mem.Allocator, data: []const u8) Error!OptionsArchive {
        if (data.len < 20) return Error.InvalidFormat;
        if (!std.mem.eql(u8, data[0..4], "FORM")) return Error.InvalidFormat;
        if (!std.mem.eql(u8, data[8..12], "OPTS")) return Error.InvalidFormat;
        if (!std.mem.eql(u8, data[12..16], "TABL")) return Error.InvalidFormat;

        const tabl_size = std.mem.readInt(u32, data[16..20], .big);
        if (20 + tabl_size > data.len or tabl_size < 4) return Error.InvalidFormat;

        const count = tabl_size / 4;
        const offsets = allocator.alloc(u32, count) catch return Error.OutOfMemory;
        for (0..count) |i| {
            offsets[i] = std.mem.readInt(u32, data[20 + i * 4 ..][0..4], .little);
        }

        return .{
            .data = data,
            .offsets = offsets,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *OptionsArchive) void {
        self.allocator.free(self.offsets);
    }

    pub fn sceneCount(self: OptionsArchive) usize {
        return self.offsets.len;
    }

    /// Parse the `FORM:SCEN` entry for `scene_id`.
    pub fn parseScene(self: OptionsArchive, allocator: std.mem.Allocator, scene_id: u8) Error!SceneDef {
        if (scene_id >= self.offsets.len) return Error.SceneNotFound;
        const off: usize = self.offsets[scene_id];
        if (off == 0 or off + 4 > self.data.len) return Error.SceneNotFound;

        const rec_size: usize = std.mem.readInt(u32, self.data[off..][0..4], .little);
        const form_start = off + 4;
        const form_end = @min(form_start + rec_size, self.data.len);
        if (form_end <= form_start) return Error.InvalidFormat;

        var root = iff.parseFile(allocator, self.data[form_start..form_end]) catch return Error.InvalidFormat;
        defer root.deinit();

        if (!root.isContainer() or !std.mem.eql(u8, &root.form_type.?, "SCEN")) {
            return Error.InvalidFormat;
        }

        var palette_id: ?u16 = null;
        var back_shapes: std.ArrayListUnmanaged(BackShape) = .empty;
        errdefer back_shapes.deinit(allocator);

        var fore_sprites: std.ArrayListUnmanaged(ForeSprite) = .empty;
        errdefer {
            for (fore_sprites.items) |fs| {
                allocator.free(fs.label);
                if (fs.sequence.len > 0) allocator.free(fs.sequence);
            }
            fore_sprites.deinit(allocator);
        }

        var hotspots: std.ArrayListUnmanaged(Hotspot) = .empty;
        errdefer {
            for (hotspots.items) |hs| allocator.free(hs.label);
            hotspots.deinit(allocator);
        }

        var ship_overlay: ?ShipOverlay = null;

        for (root.children) |child| {
            if (!child.isContainer()) continue;
            const ftype = child.form_type orelse continue;

            if (std.mem.eql(u8, &ftype, "BACK")) {
                for (child.children) |bchild| {
                    if (bchild.isContainer()) continue;
                    if (std.mem.eql(u8, &bchild.tag, "PALT") and bchild.data.len >= 2) {
                        palette_id = std.mem.readInt(u16, bchild.data[0..2], .little);
                    } else if (std.mem.eql(u8, &bchild.tag, "SHAP") and bchild.data.len >= 8) {
                        const raw_type = std.mem.readInt(u16, bchild.data[0..2], .little);
                        const anim_type: AnimType = switch (raw_type) {
                            0 => .loop,
                            3 => .random_hidden,
                            4 => .random_visible,
                            5 => .slow_loop,
                            else => continue, // Matches PRCD.EXE: unknown/malformed types are skipped
                        };
                        const res_id = std.mem.readInt(u16, bchild.data[2..4], .little);
                        const x = std.mem.readInt(i16, bchild.data[4..6], .little);
                        const y = std.mem.readInt(i16, bchild.data[6..8], .little);
                        const param: u16 = if (anim_type != .loop) blk: {
                            if (bchild.data.len < 10) continue;
                            break :blk std.mem.readInt(u16, bchild.data[8..10], .little);
                        } else 0;
                        back_shapes.append(allocator, .{
                            .anim_type = anim_type,
                            .resource_id = res_id,
                            .x = x,
                            .y = y,
                            .param = param,
                        }) catch return Error.OutOfMemory;
                    }
                }
            } else if (std.mem.eql(u8, &ftype, "RECT")) {
                const info_chunk = child.findChild("INFO".*) orelse continue;
                const cord_chunk = child.findChild("CORD".*) orelse continue;
                if (info_chunk.data.len < 1 or cord_chunk.data.len < 8) continue;

                const label_slice = extractLabel(child.findChild("LABL".*));
                const label = allocator.dupe(u8, label_slice) catch return Error.OutOfMemory;
                errdefer allocator.free(label);

                hotspots.append(allocator, .{
                    .info = info_chunk.data[0],
                    .label = label,
                    .shape = .{ .rect = .{
                        .x1 = std.mem.readInt(i16, cord_chunk.data[0..2], .little),
                        .y1 = std.mem.readInt(i16, cord_chunk.data[2..4], .little),
                        .x2 = std.mem.readInt(i16, cord_chunk.data[4..6], .little),
                        .y2 = std.mem.readInt(i16, cord_chunk.data[6..8], .little),
                    } },
                }) catch return Error.OutOfMemory;
            } else if (std.mem.eql(u8, &ftype, "REGN")) {
                const info_chunk = child.findChild("INFO".*) orelse continue;
                const cord_chunk = child.findChild("CORD".*) orelse continue;
                if (info_chunk.data.len < 1 or cord_chunk.data.len < 16) continue;

                const label_slice = extractLabel(child.findChild("LABL".*));
                const label = allocator.dupe(u8, label_slice) catch return Error.OutOfMemory;
                errdefer allocator.free(label);

                var quad: [4][2]i16 = undefined;
                for (0..4) |vi| {
                    quad[vi][0] = std.mem.readInt(i16, cord_chunk.data[vi * 4 ..][0..2], .little);
                    quad[vi][1] = std.mem.readInt(i16, cord_chunk.data[vi * 4 + 2 ..][0..2], .little);
                }
                hotspots.append(allocator, .{
                    .info = info_chunk.data[0],
                    .label = label,
                    .shape = .{ .quad = quad },
                }) catch return Error.OutOfMemory;
            } else if (std.mem.eql(u8, &ftype, "FORE")) {
                for (child.children) |fchild| {
                    if (!fchild.isContainer()) continue;
                    const sft = fchild.form_type orelse continue;
                    if (!std.mem.eql(u8, &sft, "SPRT")) continue;

                    const shap_chunk = fchild.findChild("SHAP".*) orelse continue;
                    if (shap_chunk.data.len < 7) continue;
                    const spr_id = shap_chunk.data[0];
                    const res_id = std.mem.readInt(u16, shap_chunk.data[1..3], .little);
                    const sx = std.mem.readInt(i16, shap_chunk.data[3..5], .little);
                    const sy = std.mem.readInt(i16, shap_chunk.data[5..7], .little);

                    const rect_chunk = fchild.findChild("RECT".*) orelse continue;
                    if (rect_chunk.data.len < 8) continue;
                    const rx1 = std.mem.readInt(i16, rect_chunk.data[0..2], .little);
                    const ry1 = std.mem.readInt(i16, rect_chunk.data[2..4], .little);
                    const rx2 = std.mem.readInt(i16, rect_chunk.data[4..6], .little);
                    const ry2 = std.mem.readInt(i16, rect_chunk.data[6..8], .little);

                    const label_slice = extractLabel(fchild.findChild("LABL".*));
                    const label = allocator.dupe(u8, label_slice) catch return Error.OutOfMemory;
                    errdefer allocator.free(label);

                    var sequence: []u16 = &.{};
                    if (fchild.findChild("SEQU".*)) |sequ_chunk| {
                        const seq_len = sequ_chunk.data.len / 2;
                        if (seq_len > 0) {
                            sequence = allocator.alloc(u16, seq_len) catch return Error.OutOfMemory;
                            for (0..seq_len) |si| {
                                sequence[si] = std.mem.readInt(u16, sequ_chunk.data[si * 2 ..][0..2], .little);
                            }
                        }
                    }
                    errdefer if (sequence.len > 0) allocator.free(sequence);

                    fore_sprites.append(allocator, .{
                        .sprite_id = spr_id,
                        .resource_id = res_id,
                        .x = sx,
                        .y = sy,
                        .label = label,
                        .x1 = rx1,
                        .y1 = ry1,
                        .x2 = rx2,
                        .y2 = ry2,
                        .sequence = sequence,
                    }) catch return Error.OutOfMemory;
                }
            } else if (std.mem.eql(u8, &ftype, "SHIP")) {
                const info_chunk = child.findChild("INFO".*) orelse continue;
                const shap_chunk = child.findChild("SHAP".*) orelse continue;
                if (shap_chunk.data.len < 8) continue;

                var ship_ids: [4]u8 = .{ 0, 1, 2, 3 };
                const n = @min(info_chunk.data.len, 4);
                @memcpy(ship_ids[0..n], info_chunk.data[0..n]);
                ship_overlay = .{
                    .ship_ids = ship_ids,
                    .ship_id_count = n,
                    .shap_data = shap_chunk.data,
                };
            }
        }

        return .{
            .scene_id = scene_id,
            .palette_id = palette_id,
            .back_shapes = back_shapes.toOwnedSlice(allocator) catch return Error.OutOfMemory,
            .fore_sprites = fore_sprites.toOwnedSlice(allocator) catch return Error.OutOfMemory,
            .hotspots = hotspots.toOwnedSlice(allocator) catch return Error.OutOfMemory,
            .ship_overlay = ship_overlay,
            .allocator = allocator,
        };
    }
};

fn extractLabel(maybe_chunk: ?*const iff.Chunk) []const u8 {
    const chunk = maybe_chunk orelse return "";
    const end = std.mem.indexOfScalar(u8, chunk.data, 0) orelse chunk.data.len;
    return chunk.data[0..end];
}

/// A live animated background or foreground NPC layer decoded from `OPTSHPS.PAK`.
pub const AnimatedLayer = struct {
    anim_type: AnimType,
    x: i16,
    y: i16,
    param: u16,
    frames: []sprite_mod.Sprite,
    /// Optional frame playback sequence from `FORM:FORE/FORM:SPRT/SEQU`.
    sequence: []u16 = &.{},
    current_frame: usize = 0,
    active: bool = false,
    tick_counter: u16 = 0,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *AnimatedLayer) void {
        for (self.frames) |*f| {
            var s = f.*;
            s.deinit();
        }
        self.allocator.free(self.frames);
        if (self.sequence.len > 0) self.allocator.free(self.sequence);
    }

    /// Resolve the active sprite index into `self.frames`.
    pub fn frameIndex(self: AnimatedLayer) usize {
        if (self.frames.len == 0) return 0;
        if (self.sequence.len > 0) {
            const seq_pos = self.current_frame % self.sequence.len;
            return @min(@as(usize, self.sequence[seq_pos]), self.frames.len - 1);
        }
        return @min(self.current_frame, self.frames.len - 1);
    }

    /// Whether this layer should be drawn on the current frame.
    pub fn isVisible(self: AnimatedLayer) bool {
        if (self.frames.len == 0) return false;
        return switch (self.anim_type) {
            .random_hidden => self.active,
            .loop, .random_visible, .slow_loop => true,
        };
    }

    /// Advance animation state by one DOS animation tick (matches PRCD.EXE vtable slot 7).
    /// `rand15` is a 15-bit random number in `[0, 32767]` (like Borland C `rand()`).
    pub fn tick(self: *AnimatedLayer, rand15: u15) void {
        if (self.frames.len == 0) return;
        const cycle_len: usize = if (self.sequence.len > 0) self.sequence.len else self.frames.len;
        if (cycle_len <= 1 and self.anim_type != .random_hidden) return;

        switch (self.anim_type) {
            .loop => {
                self.current_frame += 1;
                if (self.current_frame >= cycle_len) self.current_frame = 0;
            },
            .slow_loop => {
                const prev = self.tick_counter;
                self.tick_counter +|= 1;
                if (prev >= self.param) {
                    self.tick_counter = 0;
                    self.current_frame += 1;
                    if (self.current_frame >= cycle_len) self.current_frame = 0;
                }
            },
            .random_hidden => {
                if (self.active) {
                    self.current_frame += 1;
                    if (self.current_frame >= cycle_len) {
                        self.current_frame = 0;
                        self.active = false;
                    }
                } else {
                    const roll: u32 = (@as(u32, rand15) * 1000) / 32768;
                    if (roll < self.param) {
                        self.active = true;
                        self.current_frame = 0;
                    }
                }
            },
            .random_visible => {
                if (self.active) {
                    self.current_frame += 1;
                    if (self.current_frame >= cycle_len) {
                        self.current_frame = 0;
                        self.active = false;
                    }
                } else {
                    const roll: u32 = (@as(u32, rand15) * 1000) / 32768;
                    if (roll < self.param) {
                        self.active = true;
                        self.current_frame = 1;
                    } else {
                        self.current_frame = 0;
                    }
                }
            },
        }
    }
};

/// Paired primary/secondary PAK lookup matching PRCD.EXE's Righteous Fire extension:
/// IDs `< 300` index into `OPTSHPS.PAK` / `OPTPALS.PAK`, while IDs `>= 300` index
/// into `OPTSHPS2.PAK[id - 300]` / `OPTPALS2.PAK[id - 300]`.
pub const PakPair = struct {
    primary: *const pak.PakFile,
    secondary: ?*const pak.PakFile = null,

    pub fn getResource(self: PakPair, id: u16) ?[]const u8 {
        if (id >= room_assets.SECONDARY_PAK_OFFSET) {
            const sec = self.secondary orelse return null;
            const sec_idx: usize = @intCast(id - room_assets.SECONDARY_PAK_OFFSET);
            if (sec_idx >= sec.resourceCount()) return null;
            return sec.getResource(sec_idx) catch null;
        }
        const pri_idx: usize = @intCast(id);
        if (pri_idx >= self.primary.resourceCount()) return null;
        return self.primary.getResource(pri_idx) catch null;
    }
};

/// A fully loaded, animated base scene ready for rendering and hit-testing.
pub const LoadedScene = struct {
    /// 60fps render frames per animation tick (~12 Hz, matching DOS Privateer base pace).
    pub const FRAMES_PER_TICK: u32 = 5;

    layers: []AnimatedLayer,
    ship_sprite: ?sprite_mod.Sprite,
    palette: ?pal.Palette,
    click_regions: []click_region.ClickRegion,
    /// Owned hotspot label strings referenced by `click_regions`.
    owned_labels: [][]const u8,
    frame_accum: u32 = 0,
    rng_state: u32 = 0x1234_5678,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *LoadedScene) void {
        for (self.layers) |*l| l.deinit();
        self.allocator.free(self.layers);
        if (self.ship_sprite) |*spr| {
            var s = spr.*;
            s.deinit();
        }
        self.allocator.free(self.click_regions);
        for (self.owned_labels) |lbl| self.allocator.free(lbl);
        self.allocator.free(self.owned_labels);
    }

    /// Load and decode all visual layers, ship overlay, palette, and click regions for a scene.
    pub fn load(
        allocator: std.mem.Allocator,
        options: OptionsArchive,
        optshps_pak: *const pak.PakFile,
        optpals_pak: *const pak.PakFile,
        gf_scene: scene_mod.Scene,
        player_ship_id: u8,
    ) Error!LoadedScene {
        return loadWithSecondary(
            allocator,
            options,
            .{ .primary = optshps_pak, .secondary = null },
            .{ .primary = optpals_pak, .secondary = null },
            gf_scene,
            player_ship_id,
        );
    }

    /// Load a scene supporting optional Righteous Fire secondary packs (`OPTSHPS2.PAK` / `OPTPALS2.PAK`).
    pub fn loadWithSecondary(
        allocator: std.mem.Allocator,
        options: OptionsArchive,
        optshps: PakPair,
        optpals: PakPair,
        gf_scene: scene_mod.Scene,
        player_ship_id: u8,
    ) Error!LoadedScene {
        var def = try options.parseScene(allocator, gf_scene.info);
        defer def.deinit();

        // 1. Decode all FORM:BACK layers from OPTSHPS.PAK / OPTSHPS2.PAK
        var layers: std.ArrayListUnmanaged(AnimatedLayer) = .empty;
        errdefer {
            for (layers.items) |*l| l.deinit();
            layers.deinit(allocator);
        }

        for (def.back_shapes) |bshape| {
            const res = optshps.getResource(bshape.resource_id) orelse continue;
            var pack = scene_renderer.parseScenePack(allocator, res) catch continue;
            defer pack.deinit();

            const n_frames = pack.spriteCount();
            if (n_frames == 0) continue;

            var frames = allocator.alloc(sprite_mod.Sprite, n_frames) catch return Error.OutOfMemory;
            var decoded_count: usize = 0;
            errdefer {
                for (frames[0..decoded_count]) |*f| {
                    var s = f.*;
                    s.deinit();
                }
                allocator.free(frames);
            }

            for (0..n_frames) |fi| {
                if (pack.decodeSprite(allocator, fi)) |spr| {
                    frames[decoded_count] = spr;
                    decoded_count += 1;
                } else |_| {}
            }

            if (decoded_count == 0) {
                allocator.free(frames);
                continue;
            }
            if (decoded_count < n_frames) {
                frames = allocator.realloc(frames, decoded_count) catch frames;
            }

            layers.append(allocator, .{
                .anim_type = bshape.anim_type,
                .x = bshape.x,
                .y = bshape.y,
                .param = bshape.param,
                .frames = frames,
                .allocator = allocator,
            }) catch return Error.OutOfMemory;
        }

        // 2. Decode player's parked ship from FORM:SHIP (if present)
        var ship_sprite: ?sprite_mod.Sprite = null;
        if (def.ship_overlay) |so| {
            if (scene_renderer.parseScenePack(allocator, so.shap_data)) |ship_pack_val| {
                var ship_pack = ship_pack_val;
                defer ship_pack.deinit();
                const idx = so.spriteIndexForShip(player_ship_id);
                if (idx < ship_pack.spriteCount()) {
                    ship_sprite = ship_pack.decodeSprite(allocator, idx) catch null;
                }
            } else |_| {}
        }
        errdefer if (ship_sprite) |*spr| {
            var s = spr.*;
            s.deinit();
        };

        // 3. Load palette from OPTPALS.PAK / OPTPALS2.PAK
        var palette: ?pal.Palette = null;
        if (def.palette_id) |pid| {
            if (optpals.getResource(pid)) |pal_res| {
                if (pal_res.len == pal.PAL_FILE_SIZE) {
                    palette = pal.parse(pal_res) catch null;
                }
            }
        }

        // 4. Pair OPTIONS.IFF hotspots with GAMEFLOW.IFF FORM:SPRT actions via INFO byte
        var regions: std.ArrayListUnmanaged(click_region.ClickRegion) = .empty;
        errdefer regions.deinit(allocator);
        var labels: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer {
            for (labels.items) |l| allocator.free(l);
            labels.deinit(allocator);
        }

        for (def.hotspots) |hs| {
            // Find matching sprite in GAMEFLOW.IFF for this hotspot's INFO byte.
            var matched_action: ?click_region.Action = null;
            for (gf_scene.sprites) |gf_spr| {
                if (gf_spr.info == hs.info) {
                    matched_action = click_region.parseAction(gf_spr.effect);
                    break;
                }
            }
            // Only expose hotspots that are active in this base's GAMEFLOW definition
            // (skip unmatched entries and decorative/disabled `.none` actions so they
            // cannot display stray hover labels or swallow clicks for underlying hotspots).
            const action = matched_action orelse continue;
            if (action == .none) continue;

            const owned_label = allocator.dupe(u8, hs.label) catch return Error.OutOfMemory;
            labels.append(allocator, owned_label) catch {
                allocator.free(owned_label);
                return Error.OutOfMemory;
            };

            switch (hs.shape) {
                .rect => |r| {
                    const min_x = @min(r.x1, r.x2);
                    const max_x = @max(r.x1, r.x2);
                    const min_y = @min(r.y1, r.y2);
                    const max_y = @max(r.y1, r.y2);
                    const w: u16 = @intCast(@max(0, @as(i32, max_x) - @as(i32, min_x) + 1));
                    const h: u16 = @intCast(@max(0, @as(i32, max_y) - @as(i32, min_y) + 1));
                    regions.append(allocator, .{
                        .x = min_x,
                        .y = min_y,
                        .width = w,
                        .height = h,
                        .sprite_id = hs.info,
                        .action = action,
                        .label = owned_label,
                    }) catch return Error.OutOfMemory;
                },
                .quad => |q| {
                    var min_x: i16 = q[0][0];
                    var max_x: i16 = q[0][0];
                    var min_y: i16 = q[0][1];
                    var max_y: i16 = q[0][1];
                    for (q[1..]) |pt| {
                        min_x = @min(min_x, pt[0]);
                        max_x = @max(max_x, pt[0]);
                        min_y = @min(min_y, pt[1]);
                        max_y = @max(max_y, pt[1]);
                    }
                    const w: u16 = @intCast(@max(0, @as(i32, max_x) - @as(i32, min_x) + 1));
                    const h: u16 = @intCast(@max(0, @as(i32, max_y) - @as(i32, min_y) + 1));
                    regions.append(allocator, .{
                        .x = min_x,
                        .y = min_y,
                        .width = w,
                        .height = h,
                        .sprite_id = hs.info,
                        .action = action,
                        .quad = q,
                        .label = owned_label,
                    }) catch return Error.OutOfMemory;
                },
            }
        }

        // 4b. Decode & register FORM:FORE animated NPC sprites (Bartenders, Fixers, Guild NPCs)
        // matching GAMEFLOW.IFF FORM:SPRT entries for this base/room.
        for (def.fore_sprites) |fs| {
            var matched_effect: ?[]const u8 = null;
            for (gf_scene.sprites) |gf_spr| {
                if (gf_spr.info == fs.sprite_id) {
                    matched_effect = gf_spr.effect;
                    break;
                }
            }
            const gf_effect = matched_effect orelse continue;

            // Decode NPC animation frames from OPTSHPS.PAK / OPTSHPS2.PAK
            if (optshps.getResource(fs.resource_id)) |res| {
                if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                    var pack = pack_val;
                    defer pack.deinit();
                    const n_frames = pack.spriteCount();
                    if (n_frames > 0) {
                        var frames = allocator.alloc(sprite_mod.Sprite, n_frames) catch return Error.OutOfMemory;
                        var decoded_count: usize = 0;
                        errdefer {
                            for (frames[0..decoded_count]) |*f| {
                                var s = f.*;
                                s.deinit();
                            }
                            allocator.free(frames);
                        }
                        for (0..n_frames) |fi| {
                            if (pack.decodeSprite(allocator, fi)) |spr| {
                                frames[decoded_count] = spr;
                                decoded_count += 1;
                            } else |_| {}
                        }
                        if (decoded_count > 0) {
                            if (decoded_count < n_frames) {
                                frames = allocator.realloc(frames, decoded_count) catch frames;
                            }
                            const seq_copy: []u16 = if (fs.sequence.len > 0)
                                allocator.dupe(u16, fs.sequence) catch return Error.OutOfMemory
                            else
                                &.{};
                            errdefer if (seq_copy.len > 0) allocator.free(seq_copy);

                            layers.append(allocator, .{
                                .anim_type = .slow_loop,
                                .x = fs.x,
                                .y = fs.y,
                                .param = 1,
                                .frames = frames,
                                .sequence = seq_copy,
                                .allocator = allocator,
                            }) catch return Error.OutOfMemory;
                        } else {
                            allocator.free(frames);
                        }
                    }
                } else |_| {}
            }

            // Build clickable NPC region (preserving explicit EFCT action or assigning bar conversation)
            var action = click_region.parseAction(gf_effect);
            if (action == .none or action == .scripted) {
                action = if (fs.sprite_id == 216)
                    .{ .bartender_conversation = fs.sprite_id }
                else
                    .{ .bar_conversation = fs.sprite_id };
            }

            const owned_label = allocator.dupe(u8, fs.label) catch return Error.OutOfMemory;
            labels.append(allocator, owned_label) catch {
                allocator.free(owned_label);
                return Error.OutOfMemory;
            };

            const min_x = @min(fs.x1, fs.x2);
            const max_x = @max(fs.x1, fs.x2);
            const min_y = @min(fs.y1, fs.y2);
            const max_y = @max(fs.y1, fs.y2);
            const w: u16 = @intCast(@max(0, @as(i32, max_x) - @as(i32, min_x) + 1));
            const h: u16 = @intCast(@max(0, @as(i32, max_y) - @as(i32, min_y) + 1));
            regions.append(allocator, .{
                .x = min_x,
                .y = min_y,
                .width = w,
                .height = h,
                .sprite_id = fs.sprite_id,
                .action = action,
                .label = owned_label,
            }) catch return Error.OutOfMemory;
        }

        return .{
            .layers = layers.toOwnedSlice(allocator) catch return Error.OutOfMemory,
            .ship_sprite = ship_sprite,
            .palette = palette,
            .click_regions = regions.toOwnedSlice(allocator) catch return Error.OutOfMemory,
            .owned_labels = labels.toOwnedSlice(allocator) catch return Error.OutOfMemory,
            .allocator = allocator,
        };
    }

    fn nextRand15(self: *LoadedScene) u15 {
        // Classic LCG (matches Borland C rand() 15-bit output range)
        self.rng_state = self.rng_state *% 1103515245 +% 12345;
        return @truncate((self.rng_state >> 16) & 0x7FFF);
    }

    /// Advance animation by one 60fps frame.
    pub fn update(self: *LoadedScene) void {
        self.frame_accum += 1;
        if (self.frame_accum >= FRAMES_PER_TICK) {
            self.frame_accum = 0;
            self.stepAnimations();
        }
    }

    /// Advance all animated layers by one animation tick directly.
    pub fn stepAnimations(self: *LoadedScene) void {
        for (self.layers) |*layer| {
            layer.tick(self.nextRand15());
        }
    }

    /// Composite all visible scene layers and the parked ship onto the framebuffer.
    pub fn render(self: *const LoadedScene, fb: *framebuffer_mod.Framebuffer) void {
        fb.clear(0);
        for (self.layers) |layer| {
            if (!layer.isVisible()) continue;
            fb.blitSprite(layer.frames[layer.frameIndex()], layer.x, layer.y);
        }
        if (self.ship_sprite) |ship| {
            fb.blitSprite(ship, 0, 0);
        }
    }
};

/// Find the darkest palette index (0..255) for crisp black outlines.
pub fn findDarkestColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 0;
    var best_lum: u32 = std.math.maxInt(u32);
    for (0..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const lum: u32 = @as(u32, c.r) * 2 + @as(u32, c.g) * 5 + @as(u32, c.b);
        if (lum < best_lum) {
            best_lum = lum;
            best_idx = @intCast(i);
            if (lum == 0) break;
        }
    }
    return best_idx;
}

/// Find the brightest palette index (1..255) for crisp white hover labels and crosshair.
pub fn findBrightestColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 15;
    var best_lum: u32 = 0;
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const lum: u32 = @as(u32, c.r) * 2 + @as(u32, c.g) * 5 + @as(u32, c.b);
        if (lum > best_lum) {
            best_lum = lum;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

/// Render a centered hover label at the bottom of the 320x200 screen (matching original
/// Privateer's `OPTFONT.SHP` white text with a 1px black outline).
pub fn renderHoverLabel(
    fb: *framebuffer_mod.Framebuffer,
    font: *const text_mod.Font,
    palette: *const pal.Palette,
    label: []const u8,
) void {
    if (label.len == 0) return;

    // Keep 1px inter-character spacing so the 1px black outlines sit cleanly between letters
    var opt_font = font.*;
    opt_font.spacing = 1;

    const text_w: i32 = @intCast(opt_font.measureText(label));
    const start_x: i32 = @divTrunc(@as(i32, framebuffer_mod.WIDTH) - text_w, 2);
    const start_y: i32 = 178; // Baseline at y=189 (matches original-first-screen.png)
    const clip = framebuffer_mod.ClipRect{
        .x1 = 0,
        .y1 = 0,
        .x2 = framebuffer_mod.WIDTH - 1,
        .y2 = framebuffer_mod.HEIGHT - 1,
    };

    const outline_color = findDarkestColor(palette);
    const fill_color: u8 = if (palette.colors[15].r >= 200 and palette.colors[15].g >= 200) 15 else findBrightestColor(palette);

    // 1px black outline around all 8 neighbors
    const offsets = [_][2]i32{
        .{ -1, -1 }, .{ 0, -1 }, .{ 1, -1 },
        .{ -1, 0 },  .{ 1, 0 },  .{ -1, 1 },
        .{ 0, 1 },   .{ 1, 1 },
    };
    for (offsets) |d| {
        _ = opt_font.drawTextColoredClipped(fb, start_x + d[0], start_y + d[1], label, outline_color, clip);
    }
    _ = opt_font.drawTextColoredClipped(fb, start_x, start_y, label, fill_color, clip);
}

/// Render the `PNT.SHP` mouse crosshair centered at `(mx, my)` with a 1px black outline.
pub fn renderCrosshair(
    fb: *framebuffer_mod.Framebuffer,
    cursor_sprite: sprite_mod.Sprite,
    palette: *const pal.Palette,
    mx: i16,
    my: i16,
) void {
    const outline_color = findDarkestColor(palette);
    const fill_color: u8 = if (palette.colors[15].r >= 200 and palette.colors[15].g >= 200) 15 else findBrightestColor(palette);

    const origin_x: i32 = @as(i32, mx) - @as(i32, cursor_sprite.header.x1);
    const origin_y: i32 = @as(i32, my) - @as(i32, cursor_sprite.header.y1);

    // Pass 1: 1px black outline (4-connected keeps crosshair crisp)
    const dirs = [_][2]i32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } };
    for (0..cursor_sprite.height) |sy| {
        for (0..cursor_sprite.width) |sx| {
            if (cursor_sprite.pixels[sy * @as(usize, cursor_sprite.width) + sx] == 0) continue;
            const px = origin_x + @as(i32, @intCast(sx));
            const py = origin_y + @as(i32, @intCast(sy));
            for (dirs) |d| {
                const ox = px + d[0];
                const oy = py + d[1];
                if (ox >= 0 and ox < framebuffer_mod.WIDTH and oy >= 0 and oy < framebuffer_mod.HEIGHT) {
                    fb.setPixel(@intCast(ox), @intCast(oy), outline_color);
                }
            }
        }
    }

    // Pass 2: Bright white crosshair pixels
    for (0..cursor_sprite.height) |sy| {
        for (0..cursor_sprite.width) |sx| {
            if (cursor_sprite.pixels[sy * @as(usize, cursor_sprite.width) + sx] == 0) continue;
            const px = origin_x + @as(i32, @intCast(sx));
            const py = origin_y + @as(i32, @intCast(sy));
            if (px >= 0 and px < framebuffer_mod.WIDTH and py >= 0 and py < framebuffer_mod.HEIGHT) {
                fb.setPixel(@intCast(px), @intCast(py), fill_color);
            }
        }
    }
}

// --- Tests ---

test "AnimatedLayer loop wraps frames continuously" {
    const allocator = std.testing.allocator;
    const frames = try allocator.alloc(sprite_mod.Sprite, 3);
    for (frames) |*f| {
        const px = try allocator.alloc(u8, 1);
        px[0] = 1;
        f.* = .{
            .header = .{ .x2 = 0, .x1 = 0, .y1 = 0, .y2 = 0 },
            .width = 1,
            .height = 1,
            .pixels = px,
            .allocator = allocator,
        };
    }

    var layer = AnimatedLayer{
        .anim_type = .loop,
        .x = 220,
        .y = 0,
        .param = 0,
        .frames = frames,
        .allocator = allocator,
    };
    defer layer.deinit();

    try std.testing.expect(layer.isVisible());
    try std.testing.expectEqual(@as(usize, 0), layer.current_frame);
    layer.tick(0);
    try std.testing.expectEqual(@as(usize, 1), layer.current_frame);
    layer.tick(0);
    try std.testing.expectEqual(@as(usize, 2), layer.current_frame);
    layer.tick(0);
    try std.testing.expectEqual(@as(usize, 0), layer.current_frame);
}

test "AnimatedLayer slow_loop divides frame advance rate by param + 1" {
    const allocator = std.testing.allocator;
    const frames = try allocator.alloc(sprite_mod.Sprite, 2);
    for (frames) |*f| {
        const px = try allocator.alloc(u8, 1);
        px[0] = 1;
        f.* = .{
            .header = .{ .x2 = 0, .x1 = 0, .y1 = 0, .y2 = 0 },
            .width = 1,
            .height = 1,
            .pixels = px,
            .allocator = allocator,
        };
    }

    var layer = AnimatedLayer{
        .anim_type = .slow_loop,
        .x = 0,
        .y = 0,
        .param = 2, // advance every 3 ticks
        .frames = frames,
        .allocator = allocator,
    };
    defer layer.deinit();

    layer.tick(0); // prev=0 < 2
    try std.testing.expectEqual(@as(usize, 0), layer.current_frame);
    layer.tick(0); // prev=1 < 2
    try std.testing.expectEqual(@as(usize, 0), layer.current_frame);
    layer.tick(0); // prev=2 >= 2 -> advance!
    try std.testing.expectEqual(@as(usize, 1), layer.current_frame);
}

test "AnimatedLayer random_hidden stays hidden until triggered and hides after cycle" {
    const allocator = std.testing.allocator;
    const frames = try allocator.alloc(sprite_mod.Sprite, 2);
    for (frames) |*f| {
        const px = try allocator.alloc(u8, 1);
        px[0] = 1;
        f.* = .{
            .header = .{ .x2 = 0, .x1 = 0, .y1 = 0, .y2 = 0 },
            .width = 1,
            .height = 1,
            .pixels = px,
            .allocator = allocator,
        };
    }

    var layer = AnimatedLayer{
        .anim_type = .random_hidden,
        .x = 161,
        .y = 0,
        .param = 18,
        .frames = frames,
        .allocator = allocator,
    };
    defer layer.deinit();

    try std.testing.expect(!layer.isVisible());
    // High random roll -> stays hidden
    layer.tick(30000);
    try std.testing.expect(!layer.isVisible());
    // Low random roll (0 * 1000 / 32768 = 0 < 18) -> triggers!
    layer.tick(0);
    try std.testing.expect(layer.isVisible());
    try std.testing.expectEqual(@as(usize, 0), layer.current_frame);
    layer.tick(30000);
    try std.testing.expect(layer.isVisible());
    try std.testing.expectEqual(@as(usize, 1), layer.current_frame);
    // Wraps -> hides again
    layer.tick(30000);
    try std.testing.expect(!layer.isVisible());
}

test "AnimatedLayer single-frame random_hidden flashes in for one tick and hides again" {
    const allocator = std.testing.allocator;
    const frames = try allocator.alloc(sprite_mod.Sprite, 1);
    const px = try allocator.alloc(u8, 1);
    px[0] = 1;
    frames[0] = .{
        .header = .{ .x2 = 0, .x1 = 0, .y1 = 0, .y2 = 0 },
        .width = 1,
        .height = 1,
        .pixels = px,
        .allocator = allocator,
    };

    var layer = AnimatedLayer{
        .anim_type = .random_hidden,
        .x = 0,
        .y = 0,
        .param = 10,
        .frames = frames,
        .allocator = allocator,
    };
    defer layer.deinit();

    try std.testing.expect(!layer.isVisible());
    layer.tick(30000);
    try std.testing.expect(!layer.isVisible());
    // Trigger -> flashes visible on frame 0
    layer.tick(0);
    try std.testing.expect(layer.isVisible());
    try std.testing.expectEqual(@as(usize, 0), layer.current_frame);
    // Next tick -> wraps and hides again
    layer.tick(30000);
    try std.testing.expect(!layer.isVisible());
}

test "ShipOverlay.spriteIndexForShip resolves ship IDs" {
    const overlay = ShipOverlay{
        .ship_ids = .{ 0, 2, 3, 1 },
        .ship_id_count = 4,
        .shap_data = &.{},
    };
    try std.testing.expectEqual(@as(usize, 0), overlay.spriteIndexForShip(0)); // Tarsus
    try std.testing.expectEqual(@as(usize, 1), overlay.spriteIndexForShip(2)); // Centurion
    try std.testing.expectEqual(@as(usize, 2), overlay.spriteIndexForShip(3)); // Galaxy
    try std.testing.expectEqual(@as(usize, 3), overlay.spriteIndexForShip(1)); // Orion
    try std.testing.expectEqual(@as(usize, 0), overlay.spriteIndexForShip(99)); // fallback
}

test "PakPair resolves < 300 from primary and >= 300 from secondary" {
    const allocator = std.testing.allocator;
    // Build two minimal 2-resource PAK buffers
    // PAK layout: [u32 file_size][u32 off0|0xE0<<24][u32 off1|0xE0<<24][payload0][payload1]
    const buildPak = struct {
        fn make(a: []const u8, b: []const u8) [32]u8 {
            var buf: [32]u8 = @splat(0);
            const off0: u32 = 12;
            const off1: u32 = off0 + @as(u32, @intCast(a.len));
            const total: u32 = off1 + @as(u32, @intCast(b.len));
            std.mem.writeInt(u32, buf[0..4], total, .little);
            std.mem.writeInt(u32, buf[4..8], off0 | (@as(u32, 0xE0) << 24), .little);
            std.mem.writeInt(u32, buf[8..12], off1 | (@as(u32, 0xE0) << 24), .little);
            @memcpy(buf[off0 .. off0 + a.len], a);
            @memcpy(buf[off1 .. off1 + b.len], b);
            return buf;
        }
    }.make;

    const pri_buf = buildPak("AAA", "BBB");
    const sec_buf = buildPak("XXX", "YYY");
    var pri = try pak.parse(allocator, pri_buf[0..18]);
    defer pri.deinit();
    var sec = try pak.parse(allocator, sec_buf[0..18]);
    defer sec.deinit();

    const pair = PakPair{ .primary = &pri, .secondary = &sec };
    try std.testing.expectEqualStrings("AAA", pair.getResource(0).?);
    try std.testing.expectEqualStrings("BBB", pair.getResource(1).?);
    try std.testing.expect(pair.getResource(2) == null);
    try std.testing.expectEqualStrings("XXX", pair.getResource(300).?);
    try std.testing.expectEqualStrings("YYY", pair.getResource(301).?);
    try std.testing.expect(pair.getResource(302) == null);
}

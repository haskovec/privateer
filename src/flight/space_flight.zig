//! Space flight controller and cockpit renderer for Wing Commander: Privateer.
//!
//! Connects the flight physics engine, 3D starfield & base nav beacon, Tarsus/ship
//! cockpit sprites (`CLUNKCK.IFF` etc.), `SPACE.PAL` palette, and live HUD dials
//! (SET/KPS speed, 3D radar scope, shield indicator, crosshair, view switching)
//! into a playable 60fps space flight loop.

const std = @import("std");
const flight_physics = @import("flight_physics.zig");
const autopilot_mod = @import("autopilot.zig");
const jump_drive_mod = @import("jump_drive.zig");
const cockpit_mod = @import("../cockpit/cockpit.zig");
const damage_mod = @import("../combat/damage.zig");
const space_combat = @import("../combat/space_combat.zig");
const sectors_mod = @import("../game/sectors.zig");
const universe_mod = @import("../game/universe.zig");
const bases_mod = @import("../game/bases.zig");
const nav_graph_mod = @import("../game/nav_graph.zig");
const pak = @import("../formats/pak.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const ship_sprites = @import("../render/ship_sprites.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const joystick_mod = @import("../input/joystick.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const SPACE_PAL = "SPACE.PAL";
pub const PRIVFNT_SHP = "PRIVFNT.SHP";
pub const TAKEOFFS_PAK = "TAKEOFFS.PAK";
pub const LTOBASES_PAK = "LTOBASES.PAK";
pub const JUMP_PAK = "JUMP.PAK";

pub const MAX_NAV_POINTS: usize = 16;
/// Proximity radius (flight units) within which `J` can initiate a jump at a Jump Point.
pub const JUMP_PROXIMITY: f32 = 450.0;
/// Proximity radius (flight units) within which manual flight counts as arriving at a nav point.
pub const NAV_ARRIVAL_PROXIMITY: f32 = 450.0;
/// Proximity radius (flight units) within which `L` can dock/land at a Base nav point.
pub const DOCK_PROXIMITY: f32 = 650.0;
/// High-speed autopilot cruise velocity (flight units/sec) for responsive system traversal.
pub const AUTOPILOT_CRUISE_SPEED: f32 = 1600.0;

/// Authentic base takeoff animation played when launching from a landing pad.
/// Composites `TAKEOFFS.PAK[1]` (starfield), `LTOBASES.PAK[base]` (drifting base),
/// and `TAKEOFFS.PAK[2 + ship]` (30-frame animated ship takeoff) using `TAKEOFFS.PAK[0]` palette.
pub const TakeoffSequence = struct {
    pub const FRAMES_PER_STEP: u32 = 5; // 12 fps at 60Hz (SPED=5 in TAKEOFFS.IFF)

    palette: pal.Palette,
    bg: ?sprite_mod.Sprite = null,
    base_sprite: ?sprite_mod.Sprite = null,
    ship_frames: []sprite_mod.Sprite,
    ship_x: i16,
    ship_y: i16,
    base_x: i16 = 135,
    base_y: i16 = 62,
    current_frame: usize = 0,
    frame_accum: u32 = 0,
    done: bool = false,
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        takeoffs_data: []const u8,
        ltobases_data: ?[]const u8,
        ship_id: u16,
        base_type: u8,
    ) !TakeoffSequence {
        var tp = try pak.parse(allocator, takeoffs_data);
        defer tp.deinit();

        const pal_res = try tp.getResource(0);
        const palette = try pal.parse(pal_res);

        // Background starfield (TAKEOFFS.PAK[1])
        var bg: ?sprite_mod.Sprite = null;
        if (tp.getResource(1)) |bg_res| {
            if (scene_renderer.parseScenePack(allocator, bg_res)) |sp_val| {
                var sp = sp_val;
                defer sp.deinit();
                bg = sp.decodeSprite(allocator, 0) catch null;
            } else |_| {}
        } else |_| {}
        errdefer if (bg) |*s| s.deinit();

        // Ship takeoff animation (TAKEOFFS.PAK[2..5]) and exact SPRI coordinates from TAKEOFFS.IFF
        const ship_slot: usize = switch (ship_id) {
            1 => 3, // Orion
            2 => 4, // Centurion
            3 => 5, // Galaxy
            else => 2, // Tarsus
        };
        const ship_pos: struct { x: i16, y: i16 } = switch (ship_slot) {
            3 => .{ .x = 108, .y = 67 },
            4 => .{ .x = 104, .y = 66 },
            5 => .{ .x = 116, .y = 70 },
            else => .{ .x = 110, .y = 69 },
        };

        const ship_res = try tp.getResource(ship_slot);
        var ship_pack = try scene_renderer.parseScenePack(allocator, ship_res);
        defer ship_pack.deinit();

        const n_frames = ship_pack.spriteCount();
        if (n_frames == 0) return error.NoFrames;

        const ship_frames = try allocator.alloc(sprite_mod.Sprite, n_frames);
        var decoded: usize = 0;
        errdefer {
            for (ship_frames[0..decoded]) |*f| f.deinit();
            allocator.free(ship_frames);
        }
        for (0..n_frames) |fi| {
            ship_frames[decoded] = try ship_pack.decodeSprite(allocator, fi);
            decoded += 1;
        }

        // Base exterior sprite from LTOBASES.PAK
        var base_sprite: ?sprite_mod.Sprite = null;
        if (ltobases_data) |ld| {
            if (pak.parse(allocator, ld)) |lp_val| {
                var lp = lp_val;
                defer lp.deinit();
                const bidx: usize = @min(@as(usize, base_type), lp.resourceCount() -| 1);
                if (lp.getResource(bidx)) |bres| {
                    if (scene_renderer.parseScenePack(allocator, bres)) |bsp_val| {
                        var bsp = bsp_val;
                        defer bsp.deinit();
                        base_sprite = bsp.decodeSprite(allocator, 0) catch null;
                    } else |_| {}
                } else |_| {}
            } else |_| {}
        }

        return .{
            .palette = palette,
            .bg = bg,
            .base_sprite = base_sprite,
            .ship_frames = ship_frames,
            .ship_x = ship_pos.x,
            .ship_y = ship_pos.y,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *TakeoffSequence) void {
        if (self.bg) |*s| s.deinit();
        if (self.base_sprite) |*s| s.deinit();
        for (self.ship_frames) |*f| f.deinit();
        self.allocator.free(self.ship_frames);
    }

    pub fn skip(self: *TakeoffSequence) void {
        self.done = true;
    }

    /// Advance by one 60fps render frame.
    pub fn update(self: *TakeoffSequence) void {
        if (self.done) return;
        self.frame_accum += 1;
        if (self.frame_accum >= FRAMES_PER_STEP) {
            self.frame_accum = 0;
            self.current_frame += 1;
            if (self.current_frame >= self.ship_frames.len) {
                self.current_frame = self.ship_frames.len - 1;
                self.done = true;
            }
        }
    }

    /// Render the current takeoff frame onto the 320x200 framebuffer.
    pub fn render(self: *const TakeoffSequence, fb: *framebuffer_mod.Framebuffer) void {
        fb.clear(0);
        if (self.bg) |bg| fb.blitSprite(bg, 0, 0);
        if (self.base_sprite) |bs| {
            // Base drifts smoothly left as the ship accelerates away
            const drift: i32 = @as(i32, @intCast(self.current_frame)) * 5;
            fb.blitSprite(bs, @as(i32, self.base_x) - drift, self.base_y);
        }
        if (self.current_frame < self.ship_frames.len) {
            fb.blitSprite(self.ship_frames[self.current_frame], self.ship_x, self.ship_y);
        }
    }
};

/// Authentic hyperspace jump tunnel animation played when jumping between systems (`MIDGAMES/JUMP.PAK`).
/// Uses `JUMP.PAK[0]` palette, `JUMP.PAK[1]` backdrop, `JUMP.PAK[2]` upper tunnel (`y=24`),
/// and `JUMP.PAK[3]` lower tunnel (`y=94`), 42 frames at `SPED=3` (20 fps), matching `MIDGAMES/JUMP.IFF`.
pub const JumpSequence = struct {
    pub const FRAMES_PER_STEP: u32 = 3; // 20 fps at 60Hz (SPED=3 in JUMP.IFF)
    pub const UPPER_Y: i32 = 24;
    pub const LOWER_Y: i32 = 94;

    palette: pal.Palette,
    bg: ?sprite_mod.Sprite = null,
    frames: []sprite_mod.Sprite,
    lower_frames: []sprite_mod.Sprite,
    destination_system: u8,
    origin_system: u8,
    current_frame: usize = 0,
    frame_accum: u32 = 0,
    done: bool = false,
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        jump_pak_data: []const u8,
        origin_system: u8,
        destination_system: u8,
    ) !JumpSequence {
        var jp = try pak.parse(allocator, jump_pak_data);
        defer jp.deinit();

        const pal_res = try jp.getResource(0);
        const palette = try pal.parse(pal_res);

        var bg: ?sprite_mod.Sprite = null;
        if (jp.getResource(1)) |bg_res| {
            if (scene_renderer.parseScenePack(allocator, bg_res)) |sp_val| {
                var sp = sp_val;
                defer sp.deinit();
                if (sp.spriteCount() > 0) bg = sp.decodeSprite(allocator, 0) catch null;
            } else |_| {}
        } else |_| {}
        errdefer if (bg) |*s| s.deinit();

        const upper_res = try jp.getResource(2);
        var upper_pack = try scene_renderer.parseScenePack(allocator, upper_res);
        defer upper_pack.deinit();

        const n_frames = upper_pack.spriteCount();
        if (n_frames == 0) return error.NoFrames;

        const frames = try allocator.alloc(sprite_mod.Sprite, n_frames);
        var decoded: usize = 0;
        errdefer {
            for (frames[0..decoded]) |*f| f.deinit();
            allocator.free(frames);
        }
        for (0..n_frames) |fi| {
            frames[decoded] = try upper_pack.decodeSprite(allocator, fi);
            decoded += 1;
        }

        // Optional lower half (`JUMP.PAK[3]`, 42 frames at y=94)
        var lower_frames: []sprite_mod.Sprite = &.{};
        if (jp.getResource(3)) |lower_res| {
            if (scene_renderer.parseScenePack(allocator, lower_res)) |lp_val| {
                var lp = lp_val;
                defer lp.deinit();
                const ln = lp.spriteCount();
                if (ln > 0) {
                    const lf = try allocator.alloc(sprite_mod.Sprite, ln);
                    var ldec: usize = 0;
                    errdefer {
                        for (lf[0..ldec]) |*f| f.deinit();
                        allocator.free(lf);
                    }
                    for (0..ln) |fi| {
                        lf[ldec] = try lp.decodeSprite(allocator, fi);
                        ldec += 1;
                    }
                    lower_frames = lf;
                }
            } else |_| {}
        } else |_| {}

        return .{
            .palette = palette,
            .bg = bg,
            .frames = frames,
            .lower_frames = lower_frames,
            .origin_system = origin_system,
            .destination_system = destination_system,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *JumpSequence) void {
        if (self.bg) |*s| s.deinit();
        for (self.frames) |*f| f.deinit();
        self.allocator.free(self.frames);
        for (self.lower_frames) |*f| f.deinit();
        if (self.lower_frames.len > 0) self.allocator.free(self.lower_frames);
    }

    pub fn skip(self: *JumpSequence) void {
        self.done = true;
    }

    pub fn update(self: *JumpSequence) void {
        if (self.done) return;
        self.frame_accum += 1;
        if (self.frame_accum >= FRAMES_PER_STEP) {
            self.frame_accum = 0;
            self.current_frame += 1;
            if (self.current_frame >= self.frames.len) {
                self.current_frame = self.frames.len - 1;
                self.done = true;
            }
        }
    }

    pub fn render(self: *const JumpSequence, fb: *framebuffer_mod.Framebuffer) void {
        fb.clear(0);
        if (self.bg) |bg| fb.blitSpriteOpaque(bg, 0, 0);
        if (self.current_frame < self.frames.len) {
            fb.blitSprite(self.frames[self.current_frame], 0, UPPER_Y);
        }
        if (self.current_frame < self.lower_frames.len) {
            fb.blitSprite(self.lower_frames[self.current_frame], 0, LOWER_Y);
        }
    }
};

pub const FlightAction = enum {
    none,
    /// Player requested landing at the nearby base (L or ESC).
    land_at_base,
    /// Player opened the interactive Nav Map (`N`).
    open_nav_map,
    /// Player pressed `J` to initiate a hyperspace jump at a Jump Point.
    initiate_jump,
    /// Player confirmed self-destruct (`Alt + D` twice).
    self_destruct,
};

/// Active camera view (`F1`-`F4` cockpit, `F5`-`F8` external cameras or playable turrets).
pub const CameraMode = enum {
    cockpit,
    /// `F5` — Chase camera behind player ship.
    chase,
    /// `F6` — Elevated tactical overview camera.
    tactical,
    /// `F7` — Close camera tracking the selected target ship.
    target_cam,
    /// `F8` — Orbiting external theater camera.
    theater,
    /// `F5` (when turret 1 equipped) — Playable primary turret (`FORM:TUR1`: Rear on Orion/Centurion, Top on Galaxy).
    turret_1,
    /// `F6` (when turret 2 equipped) — Playable secondary turret (`FORM:TUR2`: Bottom on Galaxy).
    turret_2,
};

/// Active display mode for the cockpit Right MFD / VDU screen.
pub const RightMfdMode = enum {
    /// Target VDU (`V`): real 16-angle rotating `TARG` ship sprite + shield/hull/speed telemetry.
    target,
    /// Damage Report VDU (`R` / `D`): per-facing Front/Rear/Left/Right shield & armor schematic.
    damage,
    /// Communications VDU (`C`): live hailing channels (`1` Land, `2` Taunt, `3` Hail).
    comms,
    /// Weapons & Ordnance VDU (`O` cycle): gun group mode, selected missile, capacitor energy.
    weapons,
    /// In-flight Cargo Manifest & Mission Objectives VDU (`M`).
    manifest,
    /// MFD blanked (`O` cycle).
    off,

    pub fn next(self: RightMfdMode) RightMfdMode {
        return switch (self) {
            .target => .damage,
            .damage => .comms,
            .comms => .weapons,
            .weapons => .manifest,
            .manifest => .off,
            .off => .target,
        };
    }
};

pub const SpawnAnchor = union(enum) {
    base: u8,
    jump_from_system: u8,
    default,
};

const Star3D = struct {
    x: f32,
    y: f32,
    z: f32,
    brightness: u8,
};

pub const NUM_STARS = 140;
const STAR_BOX: f32 = 1000.0;

pub const SpaceFlight = struct {
    flight: flight_physics.FlightState,
    health: damage_mod.ShipHealth,
    ship_id: u16 = 0,
    view_dir: cockpit_mod.ViewDirection = .front,
    cockpit: ?cockpit_mod.CockpitData = null,
    /// Installed playable turret stations synced from `SaveGameData.equipment_ids` (`0x2A`/`0x2C` -> turret 1, `0x2B` -> turret 2).
    has_turret_1: bool = false,
    has_turret_2: bool = false,
    turret_yaw: f32 = 0.0,
    turret_pitch: f32 = 0.0,
    palette: pal.Palette,
    stars: [NUM_STARS]Star3D,
    /// Fallback/active primary target position (kept in sync with selected nav point).
    base_pos: flight_physics.Vec3,
    base_name: [32]u8 = @splat(0),
    base_name_len: usize = 0,
    system_name: [32]u8 = @splat(0),
    system_name_len: usize = 0,

    /// Current star system index (`QUADRANT.IFF` / `SECTORS.IFF`), e.g. 58 = Troy.
    current_system: u8 = 58,
    /// Active system's nav points loaded from `SECTORS.IFF`.
    nav_points: [MAX_NAV_POINTS]sectors_mod.NavPoint = undefined,
    nav_point_count: usize = 0,
    nav_base_types: [MAX_NAV_POINTS]u8 = @splat(0),
    nav_labels: [MAX_NAV_POINTS][24]u8 = @splat(@splat(0)),
    nav_label_lens: [MAX_NAV_POINTS]usize = @splat(0),
    /// Currently selected nav point index (`0..nav_point_count-1`).
    selected_nav: usize = 0,
    /// Optional multi-jump destination system plotted on the Quadrant Map.
    route_dest_system: ?u8 = null,

    autopilot: autopilot_mod.Autopilot = autopilot_mod.Autopilot.init(),
    jump_drive: jump_drive_mod.JumpDrive = jump_drive_mod.JumpDrive.init(58, false),
    combat: space_combat.CombatEngine = space_combat.CombatEngine.init(),
    /// Borrowed bank of decoded `APPEARNC/*.IFF` 3D ship & explosion sprites (optional; falls back to procedural).
    sprite_bank: ?*const ship_sprites.SpaceSpriteBank = null,
    right_mfd: RightMfdMode = .target,
    camera_mode: CameraMode = .cockpit,
    itts_enabled: bool = true,
    target_locked: bool = false,
    self_destruct_timer: u32 = 0,
    paused: bool = false,
    /// Lightweight snapshot synced from `GameState` for the in-flight Manifest & Objectives MFD (`M`).
    manifest_cargo_used: u16 = 0,
    manifest_cargo_cap: u16 = 20,
    manifest_mission_title: [28]u8 = @splat(0),
    manifest_mission_len: usize = 0,
    manifest_mission_sys: [20]u8 = @splat(0),
    manifest_mission_sys_len: usize = 0,
    manifest_mission_prog: u8 = 0,
    manifest_mission_req: u8 = 1,
    manifest_has_mission: bool = false,
    manifest_is_plot: bool = false,
    last_frame_combat: space_combat.FrameSummary = .{},
    arrived_nav_this_frame: ?sectors_mod.NavPoint = null,
    /// Bitmask of nav point indices the player is currently inside (hysteresis for manual nav arrival).
    inside_nav_mask: u16 = 0,
    hit_flash_timer: u8 = 0,
    frame_counter: u32 = 0,

    status_buf: [48]u8 = @splat(0),
    status_len: usize = 0,
    status_timer: u32 = 0,

    /// Cached palette indices for space rendering (resolved from SPACE.PAL).
    col_white: u8,
    col_gray: u8,
    col_dim: u8,
    col_green: u8,
    col_yellow: u8,
    col_cyan: u8,
    col_orange: u8,
    col_red: u8,
    col_dark: u8,

    pub fn init(
        ship_id: u16,
        cockpit_data: ?cockpit_mod.CockpitData,
        space_palette: pal.Palette,
        system_name: []const u8,
        base_name: []const u8,
    ) SpaceFlight {
        const stats = switch (ship_id) {
            1 => flight_physics.ship_stats.orion,
            2 => flight_physics.ship_stats.centurion,
            3 => flight_physics.ship_stats.galaxy,
            else => flight_physics.ship_stats.tarsus,
        };

        var fs = flight_physics.FlightState.init(stats);
        // Launch out of the hangar with modest cruising velocity so stars immediately flow past
        fs.throttle = 0.4;
        fs.velocity = .{ .x = 0, .y = 0, .z = stats.max_speed * 0.4 };

        var stars: [NUM_STARS]Star3D = undefined;
        var rng: u32 = 0x5A17_C0DE;
        for (&stars) |*st| {
            st.* = .{
                .x = (nextFloat(&rng) * 2.0 - 1.0) * STAR_BOX,
                .y = (nextFloat(&rng) * 2.0 - 1.0) * STAR_BOX,
                .z = (nextFloat(&rng) * 2.0 - 1.0) * STAR_BOX,
                .brightness = @intCast(1 + (nextU16(&rng) % 3)),
            };
        }

        const health_spec = switch (ship_id) {
            1 => damage_mod.ship_health_specs.orion,
            2 => damage_mod.ship_health_specs.centurion,
            3 => damage_mod.ship_health_specs.galaxy,
            else => damage_mod.ship_health_specs.tarsus,
        };

        var sf = SpaceFlight{
            .flight = fs,
            .health = damage_mod.ShipHealth.init(health_spec),
            .ship_id = ship_id,
            .cockpit = cockpit_data,
            .palette = space_palette,
            .stars = stars,
            // Place Achilles planet/station ahead and slightly right so the player sees it immediately
            .base_pos = .{ .x = 180.0, .y = 40.0, .z = 650.0 },
            .col_white = findColorNear(&space_palette, 245, 245, 255),
            .col_gray = findColorNear(&space_palette, 150, 160, 175),
            .col_dim = findColorNear(&space_palette, 75, 80, 95),
            .col_green = findColorNear(&space_palette, 40, 225, 60),
            .col_yellow = findColorNear(&space_palette, 240, 220, 60),
            .col_cyan = findColorNear(&space_palette, 60, 210, 235),
            .col_orange = findColorNear(&space_palette, 220, 130, 50),
            .col_red = findColorNear(&space_palette, 235, 35, 35),
            .col_dark = findDarkest(&space_palette),
        };
        const sn = @min(system_name.len, sf.system_name.len);
        @memcpy(sf.system_name[0..sn], system_name[0..sn]);
        sf.system_name_len = sn;
        const bn = @min(base_name.len, sf.base_name.len);
        @memcpy(sf.base_name[0..bn], base_name[0..bn]);
        sf.base_name_len = bn;
        return sf;
    }

    pub fn deinit(self: *SpaceFlight) void {
        if (self.cockpit) |*ck| ck.deinit();
    }

    /// Resolve cockpit ship type from save `current_ship_id`.
    pub fn shipTypeFromId(ship_id: u16) cockpit_mod.ShipType {
        return switch (ship_id) {
            1 => .orion,
            2 => .centurion,
            3 => .galaxy,
            else => .tarsus,
        };
    }

    /// Show a transient cockpit HUD status message (~3 seconds at 60Hz).
    pub fn setStatus(self: *SpaceFlight, msg: []const u8) void {
        const n = @min(msg.len, self.status_buf.len);
        @memcpy(self.status_buf[0..n], msg[0..n]);
        self.status_len = n;
        self.status_timer = 180;
    }

    pub fn getStatus(self: *const SpaceFlight) []const u8 {
        return if (self.status_timer > 0) self.status_buf[0..self.status_len] else "";
    }

    pub fn activeNavPoints(self: *const SpaceFlight) []const sectors_mod.NavPoint {
        return self.nav_points[0..self.nav_point_count];
    }

    pub fn navLabel(self: *const SpaceFlight, idx: usize) []const u8 {
        if (idx >= self.nav_point_count) return self.base_name[0..self.base_name_len];
        return self.nav_labels[idx][0..self.nav_label_lens[idx]];
    }

    /// Populate this `SpaceFlight` with real system nav points from `SECTORS.IFF` and position
    /// the ship near the departure base or arrival jump point.
    pub fn loadSystemNavPoints(
        self: *SpaceFlight,
        system_id: u8,
        system_name: []const u8,
        navs: []const sectors_mod.NavPoint,
        uni: ?*const universe_mod.Universe,
        base_registry: ?*const bases_mod.BaseRegistry,
        nav_graph: ?*const nav_graph_mod.NavGraph,
        anchor: SpawnAnchor,
    ) void {
        self.current_system = system_id;
        self.jump_drive.current_system = system_id;
        self.autopilot.disengage();
        self.combat.clearEntities();

        const sn = @min(system_name.len, self.system_name.len);
        @memcpy(self.system_name[0..sn], system_name[0..sn]);
        self.system_name_len = sn;

        const count = @min(navs.len, MAX_NAV_POINTS);
        self.nav_point_count = count;
        self.nav_base_types = @splat(0);
        for (0..count) |i| {
            const np = navs[i];
            self.nav_points[i] = np;
            var tmp: [32]u8 = undefined;
            const lbl: []const u8 = switch (np.kind) {
                .base => blk: {
                    if (base_registry) |br| {
                        if (br.findByIndex(np.target_id)) |b| {
                            self.nav_base_types[i] = b.base_type;
                            break :blk b.name;
                        }
                    }
                    break :blk std.fmt.bufPrint(&tmp, "BASE {d}", .{np.nav_num}) catch "BASE";
                },
                .jump_point => blk: {
                    const dest_name: []const u8 = if (uni) |u|
                        if (u.findSystemByIndex(np.target_id)) |s| s.name else "JUMP"
                    else
                        "JUMP";
                    break :blk std.fmt.bufPrint(&tmp, "JMP:{s}", .{dest_name}) catch dest_name;
                },
                .nav_beacon => std.fmt.bufPrint(&tmp, "NAV {d}", .{np.nav_num}) catch "NAV",
            };
            const ln = @min(lbl.len, self.nav_labels[i].len);
            @memcpy(self.nav_labels[i][0..ln], lbl[0..ln]);
            self.nav_label_lens[i] = ln;
        }

        // Determine spawn position near departure base or arrival jump point
        var spawn_idx: ?usize = null;
        switch (anchor) {
            .base => |bid| {
                for (0..count) |i| {
                    if (self.nav_points[i].kind == .base and self.nav_points[i].target_id == bid) {
                        spawn_idx = i;
                        break;
                    }
                }
            },
            .jump_from_system => |origin_sys| {
                for (0..count) |i| {
                    if (self.nav_points[i].kind == .jump_point and self.nav_points[i].target_id == origin_sys) {
                        spawn_idx = i;
                        break;
                    }
                }
            },
            .default => {},
        }

        if (spawn_idx) |si| {
            const anchor_pos = self.nav_points[si].flightPos();
            // Spawn 320 units south (-Z) of the anchor facing toward it (+Z) so the player sees it immediately
            self.flight.position = .{ .x = anchor_pos.x, .y = anchor_pos.y, .z = anchor_pos.z - 320.0 };
            self.flight.yaw = 0;
            self.flight.pitch = 0;
            self.flight.throttle = 0.25;
            self.flight.velocity = .{ .x = 0, .y = 0, .z = self.flight.stats.max_speed * 0.25 };
        } else if (count > 0) {
            const p0 = self.nav_points[0].flightPos();
            self.flight.position = .{ .x = p0.x, .y = p0.y, .z = p0.z - 400.0 };
            self.flight.yaw = 0;
            self.flight.pitch = 0;
        }

        // Seed inside_nav_mask for nav points the ship already spawns inside so takeoff/jump entry
        // does not fire a duplicate arrival banner on frame 1.
        self.inside_nav_mask = 0;
        self.markNearbyNavsInside();

        // Select initial nav target:
        // If we have a multi-jump route destination, auto-lock the next hop jump point (or base if we arrived!)
        var target_idx: usize = spawn_idx orelse 0;
        if (self.route_dest_system) |dest| {
            if (dest == system_id) {
                self.route_dest_system = null;
                // Lock the first base in the destination system if any
                for (0..count) |i| {
                    if (self.nav_points[i].kind == .base) {
                        target_idx = i;
                        break;
                    }
                }
            } else if (nav_graph) |ng| {
                if (ng.nextHop(system_id, dest)) |hop| {
                    for (0..count) |i| {
                        if (self.nav_points[i].kind == .jump_point and self.nav_points[i].target_id == hop) {
                            target_idx = i;
                            break;
                        }
                    }
                }
            }
        }
        self.selectNav(target_idx);
    }

    /// Select a nav point index (`0..nav_point_count-1`) and sync primary HUD target fields.
    pub fn selectNav(self: *SpaceFlight, idx: usize) void {
        if (self.nav_point_count == 0) return;
        self.selected_nav = @min(idx, self.nav_point_count - 1);
        self.base_pos = self.nav_points[self.selected_nav].flightPos();
        const lbl = self.navLabel(self.selected_nav);
        const ln = @min(lbl.len, self.base_name.len);
        @memcpy(self.base_name[0..ln], lbl[0..ln]);
        self.base_name_len = ln;
    }

    /// Engage autopilot toward the currently selected nav point.
    pub fn engageAutopilotToSelected(self: *SpaceFlight) void {
        const target = if (self.nav_point_count > 0)
            self.nav_points[@min(self.selected_nav, self.nav_point_count - 1)].flightPos()
        else
            self.base_pos;
        self.autopilot.arrival_radius = 180.0;
        self.autopilot.engage(target);
        var buf: [48]u8 = undefined;
        const lbl = self.navLabel(self.selected_nav);
        self.setStatus(std.fmt.bufPrint(&buf, "AUTOPILOT: {s}", .{lbl}) catch "AUTOPILOT ENGAGED");
    }

    fn markNearbyNavsInside(self: *SpaceFlight) void {
        for (0..self.nav_point_count) |i| {
            const dist = self.nav_points[i].flightPos().sub(self.flight.position).length();
            if (dist <= NAV_ARRIVAL_PROXIMITY) {
                self.inside_nav_mask |= @as(u16, 1) << @intCast(i);
            }
        }
    }

    /// Disengage autopilot cleanly and drop out of high-speed autopilot cruise velocity.
    pub fn disengageAutopilot(self: *SpaceFlight) void {
        self.autopilot.disengage();
        self.flight.setThrottle(0.0);
        self.flight.velocity = flight_physics.Vec3.zero;
        // Mark any nav sphere we are currently inside so hostile interrupt or manual cancel
        // does not immediately retrigger a synthetic manual nav arrival.
        self.markNearbyNavsInside();
    }

    /// Toggle autopilot on (`A`) or off if currently engaged.
    pub fn toggleAutopilot(self: *SpaceFlight) void {
        if (self.autopilot.isEngaged()) {
            self.disengageAutopilot();
            self.setStatus("AUTOPILOT DISENGAGED");
        } else {
            self.engageAutopilotToSelected();
        }
    }

    /// Return the destination system index if the ship is within jump range of a Jump Point.
    pub fn nearbyJumpDestination(self: *const SpaceFlight) ?u8 {
        var best_dist: f32 = JUMP_PROXIMITY;
        var best_dest: ?u8 = null;
        for (self.activeNavPoints()) |np| {
            if (np.kind != .jump_point) continue;
            const d = np.flightPos().sub(self.flight.position).length();
            if (d <= best_dist) {
                best_dist = d;
                best_dest = np.target_id;
            }
        }
        return best_dest;
    }

    /// Return the `BASES.IFF` index if the ship is within docking range of a Base nav point.
    pub fn nearbyBaseId(self: *const SpaceFlight) ?u8 {
        var best_dist: f32 = DOCK_PROXIMITY;
        var best_base: ?u8 = null;
        for (self.activeNavPoints()) |np| {
            if (np.kind != .base) continue;
            const d = np.flightPos().sub(self.flight.position).length();
            if (d <= best_dist) {
                best_dist = d;
                best_base = np.target_id;
            }
        }
        return best_base;
    }

    /// True when the pilot is actively manning a playable turret station (`TUR1` or `TUR2`).
    pub fn isInTurret(self: *const SpaceFlight) bool {
        return self.camera_mode == .turret_1 or self.camera_mode == .turret_2;
    }

    /// World-space forward aim unit vector of the active turret cupola.
    pub fn turretAimDir(self: *const SpaceFlight) flight_physics.Vec3 {
        const yaw = self.flight.yaw + self.turret_yaw;
        const pitch = self.turret_pitch;
        const cp = @cos(pitch);
        return .{
            .x = @sin(yaw) * cp,
            .y = @sin(pitch),
            .z = @cos(yaw) * cp,
        };
    }

    /// Sync installed turret equipment from `SaveGameData` (`0x2A` Top / `0x2C` Tail -> turret 1, `0x2B` Bottom -> turret 2).
    pub fn setInstalledTurrets(self: *SpaceFlight, has_t1: bool, has_t2: bool) void {
        self.has_turret_1 = has_t1 and self.ship_id != 0;
        self.has_turret_2 = has_t2 and self.ship_id == 3;
        if (self.camera_mode == .turret_1 and !self.has_turret_1) self.camera_mode = .cockpit;
        if (self.camera_mode == .turret_2 and !self.has_turret_2) self.camera_mode = .cockpit;
    }

    /// Sync cargo capacity and primary active mission summary for the in-flight Manifest MFD (`M`).
    pub fn syncManifest(
        self: *SpaceFlight,
        cargo_used: u16,
        cargo_cap: u16,
        mission_title: []const u8,
        mission_sys: []const u8,
        progress: u8,
        required: u8,
        is_plot: bool,
    ) void {
        self.manifest_cargo_used = cargo_used;
        self.manifest_cargo_cap = cargo_cap;
        self.manifest_has_mission = mission_title.len > 0;
        self.manifest_is_plot = is_plot;
        const tl = @min(mission_title.len, self.manifest_mission_title.len);
        @memcpy(self.manifest_mission_title[0..tl], mission_title[0..tl]);
        self.manifest_mission_len = tl;
        const sl = @min(mission_sys.len, self.manifest_mission_sys.len);
        @memcpy(self.manifest_mission_sys[0..sl], mission_sys[0..sl]);
        self.manifest_mission_sys_len = sl;
        self.manifest_mission_prog = progress;
        self.manifest_mission_req = @max(@as(u8, 1), required);
    }

    /// Process a discrete key press without modifiers (convenience wrapper around `handleKeyWithMod`).
    pub fn handleKey(self: *SpaceFlight, key: u32) FlightAction {
        return self.handleKeyWithMod(key, 0);
    }

    /// Process a discrete key press with SDL modifier flags (Shift+T reverse target, G/W weapons,
    /// I ITTS, B tractor, S shield level, L land/target-lock, V/R/D/C/M/O VDU modes,
    /// 1-3 Comms actions, Alt+D self-destruct, P pause, F1-F4 cockpit, F5-F8 cameras, N/A/J).
    pub fn handleKeyWithMod(self: *SpaceFlight, key: u32, mod: u16) FlightAction {
        const shift = (mod & sdl_raw.SDL_KMOD_SHIFT) != 0;
        const alt = (mod & sdl_raw.SDL_KMOD_ALT) != 0;

        if (key == sdl_raw.SDLK_P) {
            self.paused = !self.paused;
            self.setStatus(if (self.paused) "GAME PAUSED" else "RESUMED");
            return .none;
        }
        if (self.paused) {
            if (key == sdl_raw.SDLK_ESCAPE) {
                self.paused = false;
                self.setStatus("RESUMED");
            }
            return .none;
        }

        // Alt+D: 2-step armed Self-Destruct (classic 1993 binding)
        if (alt and key == sdl_raw.SDLK_D) {
            if (self.self_destruct_timer > 0) {
                self.self_destruct_timer = 0;
                self.setStatus("SELF-DESTRUCT DETONATED!");
                return .self_destruct;
            }
            self.self_destruct_timer = 300; // 5-second confirmation window at 60Hz
            self.setStatus("SELF-DESTRUCT ARMED! ALT+D TO CONFIRM");
            return .none;
        }

        if (key == sdl_raw.SDLK_ESCAPE) {
            return .land_at_base;
        } else if (key == sdl_raw.SDLK_L) {
            // Land directly when near a base (or in fallback single-base mode with no ships);
            // otherwise toggle/acquire Target Lock (`L`)
            if (self.nearbyBaseId() != null or (self.nav_point_count == 0 and self.combat.ship_count == 0)) {
                return .land_at_base;
            }
            if (self.combat.activeTarget() == null) {
                _ = self.combat.targetNearestHostile(self.flight.position) orelse self.combat.cycleTarget();
            }
            if (self.combat.activeTarget()) |tgt| {
                self.target_locked = !self.target_locked;
                var buf: [48]u8 = undefined;
                self.setStatus(if (self.target_locked)
                    (std.fmt.bufPrint(&buf, "LOCKED: {s}", .{tgt.ship_name}) catch "TARGET LOCKED")
                else
                    "TARGET LOCK RELEASED");
            } else {
                self.target_locked = false;
                self.setStatus("NO BASE OR TARGET TO LOCK");
            }
        } else if (key == sdl_raw.SDLK_N) {
            return .open_nav_map;
        } else if (key == sdl_raw.SDLK_A) {
            self.toggleAutopilot();
        } else if (key == sdl_raw.SDLK_J) {
            return .initiate_jump;
        } else if (key == sdl_raw.SDLK_T) {
            self.target_locked = false;
            const next_tgt = if (shift) self.combat.cycleTargetReverse() else self.combat.cycleTarget();
            if (next_tgt != null) {
                if (self.combat.activeTarget()) |tgt| {
                    var buf: [48]u8 = undefined;
                    self.setStatus(std.fmt.bufPrint(&buf, "TARGET: {s}", .{tgt.ship_name}) catch "TARGET LOCKED");
                }
            } else {
                self.setStatus("NO CONTACTS IN RANGE");
            }
        } else if (key == sdl_raw.SDLK_H) {
            self.target_locked = false;
            if (self.combat.targetNearestHostile(self.flight.position) != null) {
                if (self.combat.activeTarget()) |tgt| {
                    var buf: [48]u8 = undefined;
                    self.setStatus(std.fmt.bufPrint(&buf, "HOSTILE: {s}", .{tgt.ship_name}) catch "HOSTILE LOCKED");
                }
            } else {
                self.setStatus("NO HOSTILES DETECTED");
            }
        } else if (key == sdl_raw.SDLK_I) {
            self.itts_enabled = !self.itts_enabled;
            self.setStatus(if (self.itts_enabled) "ITTS LEAD: ON" else "ITTS LEAD: OFF");
        } else if (key == sdl_raw.SDLK_B) {
            self.setStatus(self.combat.toggleTractorBeam());
        } else if (key == sdl_raw.SDLK_S and !shift and !alt) {
            self.setStatus(self.combat.cycleShieldLevel());
        } else if (key == sdl_raw.SDLK_G) {
            self.setStatus(self.combat.cycleGunMode());
        } else if (key == sdl_raw.SDLK_W) {
            if (self.combat.cycleMissile()) |mname| {
                var buf: [48]u8 = undefined;
                self.setStatus(std.fmt.bufPrint(&buf, "ORDNANCE: {s}", .{mname}) catch "ORDNANCE CYCLED");
            } else {
                self.setStatus("NO MISSILES LOADED");
            }
        } else if (key == sdl_raw.SDLK_V) {
            self.right_mfd = .target;
            self.setStatus("VDU: TARGET");
        } else if (key == sdl_raw.SDLK_R or (key == sdl_raw.SDLK_D and !alt)) {
            self.right_mfd = .damage;
            self.setStatus("VDU: DAMAGE REPORT");
        } else if (key == sdl_raw.SDLK_C) {
            self.right_mfd = .comms;
            self.setStatus("VDU: COMMS (1:LAND 2:TAUNT 3:HAIL)");
        } else if (key == sdl_raw.SDLK_M and !alt) {
            self.right_mfd = .manifest;
            self.setStatus("VDU: MANIFEST & MISSIONS");
        } else if (key == sdl_raw.SDLK_O and !alt) {
            self.right_mfd = self.right_mfd.next();
            const label: []const u8 = switch (self.right_mfd) {
                .target => "VDU: TARGET",
                .damage => "VDU: DAMAGE REPORT",
                .comms => "VDU: COMMS",
                .weapons => "VDU: WEAPONS",
                .manifest => "VDU: MANIFEST & MISSIONS",
                .off => "VDU: OFF",
            };
            self.setStatus(label);
        } else if (self.right_mfd == .comms and (key == sdl_raw.SDLK_1 or key == sdl_raw.SDLK_KP_1)) {
            if (self.nearbyBaseId() != null) {
                self.setStatus("COMM: LANDING CLEARANCE GRANTED");
                return .land_at_base;
            }
            self.setStatus("COMM: NO BASE IN HAILING RANGE");
        } else if (self.right_mfd == .comms and (key == sdl_raw.SDLK_2 or key == sdl_raw.SDLK_KP_2)) {
            if (self.combat.activeTarget()) |tgt| {
                var buf: [48]u8 = undefined;
                self.setStatus(std.fmt.bufPrint(&buf, "TAUNTED {s}!", .{tgt.ship_name}) catch "COMM: TAUNT SENT");
            } else {
                self.setStatus("COMM: NO TARGET TO TAUNT");
            }
        } else if (self.right_mfd == .comms and (key == sdl_raw.SDLK_3 or key == sdl_raw.SDLK_KP_3)) {
            self.setStatus("COMM: ALL LANES CLEAR, PILOT.");
        } else if (key == sdl_raw.SDLK_F1) {
            self.camera_mode = .cockpit;
            self.view_dir = .front;
        } else if (key == sdl_raw.SDLK_F2) {
            self.camera_mode = .cockpit;
            self.view_dir = .left;
        } else if (key == sdl_raw.SDLK_F3) {
            self.camera_mode = .cockpit;
            self.view_dir = .right;
        } else if (key == sdl_raw.SDLK_F4) {
            self.camera_mode = .cockpit;
            self.view_dir = .back;
        } else if (key == sdl_raw.SDLK_F5) {
            if (self.has_turret_1 and self.camera_mode != .turret_1) {
                self.camera_mode = .turret_1;
                if (self.ship_id == 3) {
                    // Galaxy Top Turret (0x2A): 360-degree upper hemisphere
                    self.turret_yaw = 0.0;
                    self.turret_pitch = 0.15;
                    self.setStatus("TOP TURRET (F5:CHASE F1:COCKPIT)");
                } else {
                    // Orion / Centurion Rear Tail Turret (0x2C): aft firing arc
                    self.turret_yaw = std.math.pi;
                    self.turret_pitch = 0.0;
                    self.setStatus("REAR TURRET (F5:CHASE F1:COCKPIT)");
                }
            } else {
                self.camera_mode = .chase;
                self.setStatus("CAMERA: CHASE (F1:COCKPIT)");
            }
        } else if (key == sdl_raw.SDLK_F6) {
            if (self.has_turret_2 and self.camera_mode != .turret_2) {
                self.camera_mode = .turret_2;
                self.turret_yaw = 0.0;
                self.turret_pitch = -0.15;
                self.setStatus("BOTTOM TURRET (F6:TACTICAL F1:COCKPIT)");
            } else {
                self.camera_mode = .tactical;
                self.setStatus("CAMERA: TACTICAL (F1:COCKPIT)");
            }
        } else if (key == sdl_raw.SDLK_F7) {
            self.camera_mode = .target_cam;
            self.setStatus("CAMERA: TARGET (F1:COCKPIT)");
        } else if (key == sdl_raw.SDLK_F8) {
            self.camera_mode = .theater;
            self.setStatus("CAMERA: THEATER (F1:COCKPIT)");
        }
        return .none;
    }

    /// Advance flight physics, autopilot cruise, live space combat, jump cooldown, and starfield.
    pub fn update(self: *SpaceFlight, input: joystick_mod.FlightInput, dt: f32) void {
        if (self.paused) {
            self.arrived_nav_this_frame = null;
            self.last_frame_combat = .{};
            return;
        }
        self.frame_counter +%= 1;
        if (self.status_timer > 0) self.status_timer -= 1;
        if (self.hit_flash_timer > 0) self.hit_flash_timer -= 1;
        if (self.self_destruct_timer > 0) self.self_destruct_timer -= 1;
        if (self.combat.activeTarget() == null) self.target_locked = false;
        self.arrived_nav_this_frame = null;
        self.jump_drive.update(dt);
        const ap_was_engaged = self.autopilot.isEngaged();

        if (ap_was_engaged) {
            const hostile_near = self.combat.hasHostileNear(self.flight.position);
            const ap_state = self.autopilot.update(&self.flight, dt, hostile_near);
            if (ap_state == .interrupted) {
                self.disengageAutopilot();
                _ = self.combat.targetNearestHostile(self.flight.position);
                self.setStatus("HOSTILE CONTACT! AUTOPILOT OFF");
            } else if (ap_state == .arrived) {
                self.flight.velocity = flight_physics.Vec3.zero;
                var buf: [48]u8 = undefined;
                if (self.nav_point_count > 0) {
                    const sel_idx = @min(self.selected_nav, self.nav_point_count - 1);
                    const sel = self.nav_points[sel_idx];
                    self.arrived_nav_this_frame = sel;
                    self.inside_nav_mask |= @as(u16, 1) << @intCast(sel_idx);
                    const lbl = self.navLabel(sel_idx);
                    const suffix: []const u8 = switch (sel.kind) {
                        .base => " (L:LAND)",
                        .jump_point => " (J:JUMP)",
                        .nav_beacon => "",
                    };
                    self.setStatus(std.fmt.bufPrint(&buf, "ARRIVED: {s}{s}", .{ lbl, suffix }) catch "ARRIVED");
                } else {
                    self.setStatus("AUTOPILOT ARRIVED");
                }
            } else {
                // Fast autopilot cruise along direction toward target so crossing a system takes ~2-3s
                const to_tgt = self.autopilot.target.sub(self.flight.position);
                const dist = to_tgt.length();
                if (dist > 1.0) {
                    const dir = to_tgt.scale(1.0 / dist);
                    const cruise = @min(AUTOPILOT_CRUISE_SPEED, @max(self.flight.stats.max_speed, dist * 2.5));
                    self.flight.velocity = dir.scale(cruise);
                    self.flight.position = self.flight.position.add(self.flight.velocity.scale(dt));
                }
            }
        } else {
            if (self.isInTurret()) {
                // While manning a playable turret, steering slews the turret cupola within its firing arc
                const slew_rate: f32 = 2.2;
                self.turret_yaw += input.yaw * slew_rate * dt;
                self.turret_pitch += input.pitch * slew_rate * dt;
                if (self.camera_mode == .turret_1 and self.ship_id != 3) {
                    // Rear Tail Turret (Orion/Centurion): clamp azimuth around aft (pi +/- 1.25 rad)
                    self.turret_yaw = std.math.clamp(self.turret_yaw, std.math.pi - 1.25, std.math.pi + 1.25);
                    self.turret_pitch = std.math.clamp(self.turret_pitch, -0.65, 0.65);
                } else if (self.camera_mode == .turret_1) {
                    // Galaxy Top Turret: full 360 azimuth, upper hemisphere pitch
                    self.turret_pitch = std.math.clamp(self.turret_pitch, -0.15, 1.15);
                } else {
                    // Galaxy Bottom Turret: full 360 azimuth, lower hemisphere pitch
                    self.turret_pitch = std.math.clamp(self.turret_pitch, -1.15, 0.15);
                }
            } else {
                self.flight.applyYaw(input.yaw, dt);
                self.flight.applyPitch(input.pitch, dt);
            }
            self.flight.setThrottle(input.throttle);
            self.flight.afterburner_active = input.afterburner;

            // Smoothly steer velocity toward target speed along forward heading (Privateer arcade-Newtonian feel)
            const target_speed = if (input.afterburner)
                self.flight.stats.afterburner_speed
            else
                self.flight.stats.max_speed * self.flight.throttle;
            const desired_vel = self.flight.forward().scale(target_speed);
            const blend = @min(1.0, dt * 3.0);
            self.flight.velocity = .{
                .x = self.flight.velocity.x + (desired_vel.x - self.flight.velocity.x) * blend,
                .y = self.flight.velocity.y + (desired_vel.y - self.flight.velocity.y) * blend,
                .z = self.flight.velocity.z + (desired_vel.z - self.flight.velocity.z) * blend,
            };
            self.flight.position = self.flight.position.add(self.flight.velocity.scale(dt));
        }

        // Aim turret guns along turret cupola vector when manning a turret station
        self.combat.turret_aim_dir = if (self.isInTurret()) self.turretAimDir() else null;
        self.combat.autopilot_evading = self.autopilot.isEngaged();

        // Track nav-point sphere entry/exit so manual flight also advances Patrol missions and spawns encounters
        for (0..self.nav_point_count) |i| {
            const bit: u16 = @as(u16, 1) << @intCast(i);
            const dist = self.nav_points[i].flightPos().sub(self.flight.position).length();
            if (dist <= NAV_ARRIVAL_PROXIMITY) {
                if (!ap_was_engaged and !self.autopilot.isEngaged() and (self.inside_nav_mask & bit) == 0 and self.arrived_nav_this_frame == null) {
                    self.inside_nav_mask |= bit;
                    const np = self.nav_points[i];
                    self.arrived_nav_this_frame = np;
                    var buf: [48]u8 = undefined;
                    const lbl = self.navLabel(i);
                    const suffix: []const u8 = switch (np.kind) {
                        .base => " (L:LAND)",
                        .jump_point => " (J:JUMP)",
                        .nav_beacon => "",
                    };
                    self.setStatus(std.fmt.bufPrint(&buf, "ARRIVED: {s}{s}", .{ lbl, suffix }) catch "ARRIVED");
                }
            } else if (dist > NAV_ARRIVAL_PROXIMITY + 100.0) {
                self.inside_nav_mask &= ~bit;
            }
        }

        // Advance live 3D space combat (weapons, AI ships, projectiles, shield/armor hits, explosions)
        const allow_fire = !self.autopilot.isEngaged();
        self.last_frame_combat = self.combat.update(
            &self.flight,
            &self.health,
            allow_fire and input.fire_guns,
            allow_fire and !self.isInTurret() and input.fire_missile,
            dt,
        );
        if (self.last_frame_combat.player_hit) {
            self.hit_flash_timer = 10;
        }
        const cmsg = self.last_frame_combat.statusSlice();
        if (cmsg.len > 0) {
            self.setStatus(cmsg);
        }

        // Wrap stars inside [-STAR_BOX, +STAR_BOX] around the ship
        const span = STAR_BOX * 2.0;
        for (&self.stars) |*st| {
            var dx = st.x - self.flight.position.x;
            var dy = st.y - self.flight.position.y;
            var dz = st.z - self.flight.position.z;
            if (dx > STAR_BOX) st.x -= span else if (dx < -STAR_BOX) st.x += span;
            if (dy > STAR_BOX) st.y -= span else if (dy < -STAR_BOX) st.y += span;
            if (dz > STAR_BOX) st.z -= span else if (dz < -STAR_BOX) st.z += span;
            _ = .{ &dx, &dy, &dz };
        }
    }

    const CameraPose = struct {
        pos: flight_physics.Vec3,
        yaw: f32,
        pitch: f32,
    };

    /// Resolve active camera world position & orientation for cockpit (`F1`-`F4`) or external (`F5`-`F8`) views.
    fn activeCameraPose(self: *const SpaceFlight) CameraPose {
        const fwd = self.flight.forward();
        switch (self.camera_mode) {
            .cockpit => {
                const view_yaw_offset: f32 = switch (self.view_dir) {
                    .front, .turret1, .turret2 => 0.0,
                    .right => std.math.pi / 2.0,
                    .back => std.math.pi,
                    .left => -std.math.pi / 2.0,
                };
                return .{
                    .pos = self.flight.position,
                    .yaw = self.flight.yaw + view_yaw_offset,
                    .pitch = if (self.view_dir == .front) self.flight.pitch else 0.0,
                };
            },
            .chase => {
                return .{
                    .pos = .{
                        .x = self.flight.position.x - fwd.x * 65.0,
                        .y = self.flight.position.y - fwd.y * 65.0 + 16.0,
                        .z = self.flight.position.z - fwd.z * 65.0,
                    },
                    .yaw = self.flight.yaw,
                    .pitch = self.flight.pitch - 0.14,
                };
            },
            .tactical => {
                return .{
                    .pos = .{
                        .x = self.flight.position.x - fwd.x * 120.0,
                        .y = self.flight.position.y + 80.0,
                        .z = self.flight.position.z - fwd.z * 120.0,
                    },
                    .yaw = self.flight.yaw,
                    .pitch = -0.52,
                };
            },
            .target_cam => {
                if (self.combat.activeTarget()) |tgt| {
                    const rel = tgt.flight.position.sub(self.flight.position);
                    const dist = @max(1.0, rel.length());
                    const dir = rel.scale(1.0 / dist);
                    const cam_pos = flight_physics.Vec3{
                        .x = tgt.flight.position.x - dir.x * 75.0,
                        .y = tgt.flight.position.y - dir.y * 75.0 + 14.0,
                        .z = tgt.flight.position.z - dir.z * 75.0,
                    };
                    const look = tgt.flight.position.sub(cam_pos);
                    const horiz = @max(0.001, @sqrt(look.x * look.x + look.z * look.z));
                    return .{
                        .pos = cam_pos,
                        .yaw = std.math.atan2(look.x, look.z),
                        .pitch = std.math.atan2(look.y, horiz),
                    };
                }
                return .{
                    .pos = .{
                        .x = self.flight.position.x - fwd.x * 65.0,
                        .y = self.flight.position.y - fwd.y * 65.0 + 16.0,
                        .z = self.flight.position.z - fwd.z * 65.0,
                    },
                    .yaw = self.flight.yaw,
                    .pitch = self.flight.pitch - 0.14,
                };
            },
            .theater => {
                const orbit = @as(f32, @floatFromInt(self.frame_counter)) * 0.012;
                const cam_pos = flight_physics.Vec3{
                    .x = self.flight.position.x + @sin(orbit) * 145.0,
                    .y = self.flight.position.y + 38.0,
                    .z = self.flight.position.z + @cos(orbit) * 145.0,
                };
                const look = self.flight.position.sub(cam_pos);
                const horiz = @max(0.001, @sqrt(look.x * look.x + look.z * look.z));
                return .{
                    .pos = cam_pos,
                    .yaw = std.math.atan2(look.x, look.z),
                    .pitch = std.math.atan2(look.y, horiz),
                };
            },
            .turret_1, .turret_2 => {
                return .{
                    .pos = self.flight.position,
                    .yaw = self.flight.yaw + self.turret_yaw,
                    .pitch = self.turret_pitch,
                };
            },
        }
    }

    /// Transform a world-space delta from the active camera into camera-local coordinates.
    fn worldDeltaToCamera(pose: CameraPose, rel: flight_physics.Vec3) flight_physics.Vec3 {
        const cy = @cos(-pose.yaw);
        const sy = @sin(-pose.yaw);
        const rx = rel.x * cy + rel.z * sy;
        const rz = -rel.x * sy + rel.z * cy;
        const ry = rel.y;

        const cp = @cos(pose.pitch);
        const sp = @sin(pose.pitch);
        return .{
            .x = rx,
            .y = ry * cp - rz * sp,
            .z = ry * sp + rz * cp,
        };
    }

    /// Transform world-space delta from ship position into camera-local coordinates (for radar/cockpit).
    fn worldToCamera(self: *const SpaceFlight, rel: flight_physics.Vec3) flight_physics.Vec3 {
        const pose = self.activeCameraPose();
        return worldDeltaToCamera(pose, rel.add(self.flight.position.sub(pose.pos)));
    }

    /// Render the space scene, nav points/bases/jump wormholes, cockpit overlay, and live HUD dials.
    pub fn render(self: *const SpaceFlight, fb: *framebuffer_mod.Framebuffer, hud_font: ?*const text_mod.Font) void {
        fb.clear(0);

        const focal: f32 = 160.0;
        const cx: f32 = 160.0;
        const cy: f32 = if (self.camera_mode == .turret_2) 132.0 else 90.0;
        const cam_pose = self.activeCameraPose();
        // Clip to canopy above cockpit dashboard in cockpit views, full 320x200 in external/turret views
        const canopy_clip = if (self.camera_mode == .cockpit)
            framebuffer_mod.ClipRect{ .x1 = 0, .y1 = 0, .x2 = 319, .y2 = 165 }
        else
            framebuffer_mod.ClipRect{ .x1 = 0, .y1 = 0, .x2 = 319, .y2 = 199 };

        // 0. Distant system sun & nebula skybox props (infinite distance, deterministic per system_id)
        if (self.sprite_bank) |bank| {
            const sys_angle: f32 = @as(f32, @floatFromInt(self.current_system)) * 1.13 + 0.45;
            if (bank.nebula) |neb_sheet| {
                if (neb_sheet.frameAt(0)) |nspr| {
                    const neb_dir = flight_physics.Vec3{
                        .x = @sin(sys_angle + 2.2) * 0.92,
                        .y = 0.24,
                        .z = @cos(sys_angle + 2.2) * 0.92,
                    };
                    const ncam = worldDeltaToCamera(cam_pose, neb_dir);
                    if (ncam.z > 0.15) {
                        const nxi: i32 = @intFromFloat(cx + (ncam.x / ncam.z) * focal);
                        const nyi: i32 = @intFromFloat(cy - (ncam.y / ncam.z) * focal);
                        ship_sprites.blitSpriteScaledClipped(fb, nspr, nxi, nyi, 1.15, false, canopy_clip);
                    }
                }
            }
            if (bank.sunForSystem(self.current_system)) |sun_sheet| {
                if (sun_sheet.frameAt(0)) |sspr| {
                    const sun_dir = flight_physics.Vec3{
                        .x = @sin(sys_angle) * 0.94,
                        .y = 0.34,
                        .z = @cos(sys_angle) * 0.94,
                    };
                    const scam = worldDeltaToCamera(cam_pose, sun_dir);
                    if (scam.z > 0.15) {
                        const sxi: i32 = @intFromFloat(cx + (scam.x / scam.z) * focal);
                        const syi: i32 = @intFromFloat(cy - (scam.y / scam.z) * focal);
                        ship_sprites.blitSpriteScaledClipped(fb, sspr, sxi, syi, 0.95, false, canopy_clip);
                    }
                }
            }
        }

        // 1. Render 3D starfield
        for (self.stars) |st| {
            const rel = flight_physics.Vec3{
                .x = st.x - self.flight.position.x,
                .y = st.y - self.flight.position.y,
                .z = st.z - self.flight.position.z,
            };
            const cam = self.worldToCamera(rel);
            if (cam.z <= 8.0) continue;

            const sx_f = cx + (cam.x / cam.z) * focal;
            const sy_f = cy - (cam.y / cam.z) * focal;
            if (sx_f < 0 or sx_f >= 320 or sy_f < 0 or sy_f >= 200) continue;
            const sx: u16 = @intFromFloat(sx_f);
            const sy: u16 = @intFromFloat(sy_f);

            const color = if (cam.z < 300.0 and st.brightness >= 2)
                self.col_white
            else if (cam.z < 650.0)
                self.col_gray
            else
                self.col_dim;
            fb.setPixel(sx, sy, color);
            if (cam.z < 200.0 and st.brightness == 3 and sx + 1 < 320) {
                fb.setPixel(sx + 1, sy, color);
            }
        }

        // 2. Render system nav points (authentic 3D base/planet/station sprites, animated jump wormholes, nav beacons)
        if (self.nav_point_count > 0) {
            const sel_idx = @min(self.selected_nav, self.nav_point_count - 1);
            for (self.activeNavPoints(), 0..) |np, i| {
                const cam = self.worldToCamera(np.flightPos().sub(self.flight.position));
                if (cam.z <= 20.0) continue;
                const bx_f = cx + (cam.x / cam.z) * focal;
                const by_f = cy - (cam.y / cam.z) * focal;
                if (bx_f < -80 or bx_f > 400 or by_f < -80 or by_f > 280) continue;
                const bxi: i32 = @intFromFloat(bx_f);
                const byi: i32 = @intFromFloat(by_f);
                const is_sel = (i == sel_idx);

                switch (np.kind) {
                    .base => {
                        var drawn_base = false;
                        var bracket_r: i32 = @intFromFloat(std.math.clamp(9000.0 / cam.z, 5.0, 36.0));
                        if (self.sprite_bank) |bank| {
                            if (bank.baseAppearance(np.target_id, self.nav_base_types[i])) |bsheet| {
                                if (bsheet.frameAt(self.frame_counter / 18)) |bspr| {
                                    const scale = std.math.clamp(240.0 / cam.z, 0.14, 1.55);
                                    ship_sprites.blitSpriteScaledClipped(fb, bspr, bxi, byi, scale, false, canopy_clip);
                                    bracket_r = @max(6, @as(i32, @intFromFloat(@as(f32, @floatFromInt(@max(bspr.width, bspr.height))) * scale * 0.45)) + 3);
                                    drawn_base = true;
                                }
                            }
                        }
                        if (!drawn_base) {
                            const radius: i32 = @intFromFloat(std.math.clamp(9000.0 / cam.z, 3.0, 36.0));
                            drawPlanetDisc(fb, bxi, byi, radius, self.col_orange, self.col_yellow);
                            bracket_r = radius + 4;
                        }
                        if (is_sel) drawTargetBracket(fb, bxi, byi, bracket_r, self.col_green);
                    },
                    .jump_point => {
                        var drawn_jump = false;
                        var bracket_r: i32 = @intFromFloat(std.math.clamp(7000.0 / cam.z, 5.0, 26.0));
                        if (self.sprite_bank) |bank| {
                            if (bank.jump_point) |jsheet| {
                                if (jsheet.frameAt(self.frame_counter / 5)) |jspr| {
                                    const scale = std.math.clamp(200.0 / cam.z, 0.14, 1.45);
                                    ship_sprites.blitSpriteScaledClipped(fb, jspr, bxi, byi, scale, false, canopy_clip);
                                    bracket_r = @max(6, @as(i32, @intFromFloat(@as(f32, @floatFromInt(@max(jspr.width, jspr.height))) * scale * 0.45)) + 3);
                                    drawn_jump = true;
                                }
                            }
                        }
                        if (!drawn_jump) {
                            const base_r: i32 = @intFromFloat(std.math.clamp(7000.0 / cam.z, 3.0, 26.0));
                            const pulse: i32 = @intCast((self.frame_counter / 6) % 4);
                            drawCircleOutline(fb, bxi, byi, base_r, self.col_cyan);
                            if (base_r >= 6) drawCircleOutline(fb, bxi, byi, @max(2, base_r - 3 - pulse), self.col_white);
                            bracket_r = base_r + 4;
                        }
                        if (is_sel) drawTargetBracket(fb, bxi, byi, bracket_r, self.col_green);
                    },
                    .nav_beacon => {
                        const r: i32 = @intFromFloat(std.math.clamp(3500.0 / cam.z, 2.0, 8.0));
                        drawLeadDiamond(fb, bxi, byi, r, self.col_gray);
                        if (is_sel) drawTargetBracket(fb, bxi, byi, r + 4, self.col_green);
                    },
                }
            }
        } else {
            // Fallback single-base beacon when no SECTORS.IFF data is loaded
            const base_rel = self.base_pos.sub(self.flight.position);
            const base_cam = self.worldToCamera(base_rel);
            if (base_cam.z > 20.0) {
                const bx_f = cx + (base_cam.x / base_cam.z) * focal;
                const by_f = cy - (base_cam.y / base_cam.z) * focal;
                const radius: i32 = @intFromFloat(std.math.clamp(9000.0 / base_cam.z, 3.0, 36.0));
                const bxi: i32 = @intFromFloat(bx_f);
                const byi: i32 = @intFromFloat(by_f);
                drawPlanetDisc(fb, bxi, byi, radius, self.col_orange, self.col_yellow);
                drawTargetBracket(fb, bxi, byi, radius + 4, self.col_green);
            }
        }

        // 2a. Render 3D destructible asteroids (ASTROID1/ASTROID2) & proximity mines depth-sorted farthest-to-nearest
        const ProjectedHazard = struct { idx: usize, cam_z: f32, sx: i32, sy: i32 };
        var proj_hazards: [space_combat.MAX_HAZARDS]ProjectedHazard = undefined;
        var haz_proj_count: usize = 0;
        for (self.combat.hazards, 0..) |hslot, hi| {
            const haz = hslot orelse continue;
            const cam = self.worldToCamera(haz.position.sub(self.flight.position));
            if (cam.z <= 10.0) continue;
            const hxf = cx + (cam.x / cam.z) * focal;
            const hyf = cy - (cam.y / cam.z) * focal;
            if (hxf < -60 or hxf > 380 or hyf < -60 or hyf > 260) continue;
            proj_hazards[haz_proj_count] = .{
                .idx = hi,
                .cam_z = cam.z,
                .sx = @intFromFloat(hxf),
                .sy = @intFromFloat(hyf),
            };
            haz_proj_count += 1;
        }
        var hi_sort: usize = 1;
        while (hi_sort < haz_proj_count) : (hi_sort += 1) {
            const key_h = proj_hazards[hi_sort];
            var j: usize = hi_sort;
            while (j > 0 and proj_hazards[j - 1].cam_z < key_h.cam_z) : (j -= 1) {
                proj_hazards[j] = proj_hazards[j - 1];
            }
            proj_hazards[j] = key_h;
        }
        for (proj_hazards[0..haz_proj_count]) |ph| {
            const haz = self.combat.hazards[ph.idx] orelse continue;
            if (haz.kind == .asteroid) {
                var drawn_roid = false;
                if (self.sprite_bank) |bank| {
                    if (bank.asteroidSheet(haz.variant)) |asheet| {
                        const frame_idx: usize = @intFromFloat(@abs(haz.phase));
                        if (asheet.frameAt(frame_idx)) |aspr| {
                            const scale = std.math.clamp(160.0 / ph.cam_z, 0.12, 1.35);
                            ship_sprites.blitSpriteScaledClipped(fb, aspr, ph.sx, ph.sy, scale, (haz.variant & 1) != 0, canopy_clip);
                            drawn_roid = true;
                        }
                    }
                }
                if (!drawn_roid) {
                    const r: i32 = @intFromFloat(std.math.clamp(1800.0 / ph.cam_z, 2.0, 22.0));
                    drawPlanetDisc(fb, ph.sx, ph.sy, r, self.col_gray, self.col_dim);
                }
            } else {
                // Spiked proximity mine with blinking warning LED
                const r: i32 = @intFromFloat(std.math.clamp(900.0 / ph.cam_z, 2.0, 11.0));
                const blink = (((self.frame_counter / 6) +% haz.variant) & 1) == 0;
                const core_col = if (blink) self.col_red else self.col_orange;
                drawPlanetDisc(fb, ph.sx, ph.sy, r, self.col_dark, core_col);
                drawLineClamped(fb, ph.sx - r - 2, ph.sy, ph.sx + r + 2, ph.sy, self.col_gray);
                drawLineClamped(fb, ph.sx, ph.sy - r - 2, ph.sx, ph.sy + r + 2, self.col_gray);
                if (ph.cam_z < 180.0 and blink) {
                    drawCircleOutline(fb, ph.sx, ph.sy, r + 4, self.col_red);
                }
            }
        }

        // 2b. Render 3D AI ships (and player ship in external F5-F8 cameras) depth-sorted farthest-to-nearest
        //     using real 37-angle BM3D sprites aimed from the active camera position
        const ProjectedShip = struct { idx: ?usize, cam_z: f32, sx: i32, sy: i32 };
        var proj_ships: [space_combat.MAX_COMBAT_SHIPS + 1]ProjectedShip = undefined;
        var proj_count: usize = 0;
        for (self.combat.ships, 0..) |slot, si| {
            const ship = slot orelse continue;
            const cam = self.worldToCamera(ship.flight.position.sub(self.flight.position));
            if (cam.z <= 14.0) continue;
            const sx_f = cx + (cam.x / cam.z) * focal;
            const sy_f = cy - (cam.y / cam.z) * focal;
            if (sx_f < -60 or sx_f > 380 or sy_f < -60 or sy_f > 260) continue;
            proj_ships[proj_count] = .{
                .idx = si,
                .cam_z = cam.z,
                .sx = @intFromFloat(sx_f),
                .sy = @intFromFloat(sy_f),
            };
            proj_count += 1;
        }
        // Include player ship in external camera depth sort (`idx = null`), excluding interior cockpit & turret views
        if (self.camera_mode != .cockpit and !self.isInTurret()) {
            const pcam = self.worldToCamera(flight_physics.Vec3.zero);
            if (pcam.z > 10.0) {
                const px_f = cx + (pcam.x / pcam.z) * focal;
                const py_f = cy - (pcam.y / pcam.z) * focal;
                if (px_f >= -60 and px_f <= 380 and py_f >= -60 and py_f <= 260) {
                    proj_ships[proj_count] = .{
                        .idx = null,
                        .cam_z = pcam.z,
                        .sx = @intFromFloat(px_f),
                        .sy = @intFromFloat(py_f),
                    };
                    proj_count += 1;
                }
            }
        }
        // Sort back-to-front (largest cam_z first) so closer ships properly occlude distant ones
        var si_sort: usize = 1;
        while (si_sort < proj_count) : (si_sort += 1) {
            const key_item = proj_ships[si_sort];
            var j: usize = si_sort;
            while (j > 0 and proj_ships[j - 1].cam_z < key_item.cam_z) : (j -= 1) {
                proj_ships[j] = proj_ships[j - 1];
            }
            proj_ships[j] = key_item;
        }

        for (proj_ships[0..proj_count]) |ps| {
            const ship_idx = ps.idx orelse {
                // Depth-sorted player ship silhouette in external cameras
                const psz: i32 = @intFromFloat(std.math.clamp(2200.0 / ps.cam_z, 5.0, 26.0));
                drawShipSilhouette(fb, ps.sx, ps.sy, psz, self.col_cyan, self.col_white, if (self.flight.afterburner_active) self.col_yellow else self.col_orange);
                continue;
            };
            const ship = self.combat.ships[ship_idx] orelse continue;
            const sz: i32 = @intFromFloat(std.math.clamp(2200.0 / ps.cam_z, 3.0, 32.0));
            var drawn_sprite = false;
            var bracket_r: i32 = sz + 5;

            if (self.sprite_bank) |bank| {
                if (bank.shipForFaction(ship.faction)) |app| {
                    const local_dir = shipLocalViewerDir(ship.flight, cam_pose.pos);
                    const view_sel = ship_sprites.selectBm3dView(local_dir);
                    if (app.getView(view_sel.index)) |spr| {
                        const scale = std.math.clamp(190.0 / ps.cam_z, 0.09, 1.35);
                        ship_sprites.blitSpriteScaledClipped(fb, spr, ps.sx, ps.sy, scale, view_sel.flip_x, canopy_clip);
                        bracket_r = @max(6, @as(i32, @intFromFloat(@as(f32, @floatFromInt(@max(spr.width, spr.height))) * scale * 0.45)) + 3);
                        drawn_sprite = true;
                    }
                }
            }

            if (!drawn_sprite) {
                const hull_col = if (ship.hostile_to_player)
                    self.col_red
                else if (ship.faction.toRadarFaction() == .friendly)
                    self.col_cyan
                else
                    self.col_yellow;
                drawShipSilhouette(fb, ps.sx, ps.sy, sz, hull_col, self.col_white, self.col_orange);
            }

            if (self.combat.selected_target == ship_idx) {
                const bcol = if (ship.hostile_to_player) self.col_red else self.col_yellow;
                drawTargetBracket(fb, ps.sx, ps.sy, bracket_r, bcol);
                if (self.target_locked) {
                    const lcol = if (((self.frame_counter / 6) & 1) == 0) self.col_white else self.col_red;
                    drawTargetBracket(fb, ps.sx, ps.sy, bracket_r + 3, lcol);
                }

                // ITTS Predictive Lead Reticle (`I` key) for locked target
                if (self.itts_enabled and self.view_dir == .front) {
                    const dist = ship.flight.position.sub(self.flight.position).length();
                    const gun_spd = @max(120.0, self.combat.primaryGunSpeed());
                    const t_lead = std.math.clamp(dist / gun_spd, 0.0, 2.2);
                    const rel_vel = ship.flight.velocity.sub(self.flight.velocity);
                    const lead_world = ship.flight.position.add(rel_vel.scale(t_lead));
                    const lead_cam = self.worldToCamera(lead_world.sub(self.flight.position));
                    if (lead_cam.z > 14.0) {
                        const lx: i32 = @intFromFloat(cx + (lead_cam.x / lead_cam.z) * focal);
                        const ly: i32 = @intFromFloat(cy - (lead_cam.y / lead_cam.z) * focal);
                        drawLeadDiamond(fb, lx, ly, 4, self.col_cyan);
                    }
                }
            }
        }

        // 2c. Render 3D laser/plasma bolts & missiles
        for (self.combat.projectiles) |pslot| {
            const cp = pslot orelse continue;
            const cam = self.worldToCamera(cp.proj.position.sub(self.flight.position));
            if (cam.z <= 6.0) continue;
            const px_f = cx + (cam.x / cam.z) * focal;
            const py_f = cy - (cam.y / cam.z) * focal;
            if (px_f < -10 or px_f > 330 or py_f < -10 or py_f > 210) continue;
            const pxi: i32 = @intFromFloat(px_f);
            const pyi: i32 = @intFromFloat(py_f);
            const col = self.resolveBoltColor(cp.color);

            // Project tail point slightly behind bolt for a glowing laser streak
            const tail_world = cp.proj.position.sub(cp.proj.velocity.scale(0.025));
            const tail_cam = self.worldToCamera(tail_world.sub(self.flight.position));
            if (tail_cam.z > 6.0) {
                const txi: i32 = @intFromFloat(cx + (tail_cam.x / tail_cam.z) * focal);
                const tyi: i32 = @intFromFloat(cy - (tail_cam.y / tail_cam.z) * focal);
                drawLineClamped(fb, pxi, pyi, txi, tyi, col);
            }
            setClamped(fb, pxi, pyi, self.col_white);
            if (cp.proj.is_missile) {
                setClamped(fb, pxi + 1, pyi, self.col_orange);
                setClamped(fb, pxi, pyi + 1, self.col_orange);
            }
        }

        // 2d. Render 3D explosions (real animated SMLEXPL/MEDEXPL/BIGEXPL sprites with procedural fallback) & debris
        for (self.combat.explosions.explosions) |eslot| {
            const expl = eslot orelse continue;
            const cam = self.worldToCamera(expl.position.sub(self.flight.position));
            if (cam.z <= 8.0) continue;
            const exi: i32 = @intFromFloat(cx + (cam.x / cam.z) * focal);
            const eyi: i32 = @intFromFloat(cy - (cam.y / cam.z) * focal);
            const prog = expl.progress();
            var drawn_expl = false;
            if (self.sprite_bank) |bank| {
                if (bank.explosionForSize(expl.size)) |sheet| {
                    if (sheet.frameForProgress(prog)) |spr| {
                        const base_mult: f32 = switch (expl.size) {
                            .small => 110.0,
                            .medium => 170.0,
                            .big, .death => 230.0,
                        };
                        const scale = std.math.clamp(base_mult / cam.z, 0.14, 1.8);
                        ship_sprites.blitSpriteScaledClipped(fb, spr, exi, eyi, scale, false, canopy_clip);
                        drawn_expl = true;
                    }
                }
            }
            if (!drawn_expl) {
                const scale_r = expl.radius * (0.35 + prog * 1.15);
                const r: i32 = @intFromFloat(std.math.clamp(scale_r * 90.0 / cam.z, 2.0, 42.0));
                const core_col = if (prog < 0.35) self.col_white else if (prog < 0.7) self.col_yellow else self.col_orange;
                drawPlanetDisc(fb, exi, eyi, @max(1, @divTrunc(r, 2)), self.col_orange, core_col);
                drawCircleOutline(fb, exi, eyi, r, if (prog < 0.5) self.col_yellow else self.col_red);
            }
        }
        for (self.combat.debris.particles) |dslot| {
            const dp = dslot orelse continue;
            const cam = self.worldToCamera(dp.position.sub(self.flight.position));
            if (cam.z <= 8.0) continue;
            const dxi: i32 = @intFromFloat(cx + (cam.x / cam.z) * focal);
            const dyi: i32 = @intFromFloat(cy - (cam.y / cam.z) * focal);
            setClamped(fb, dxi, dyi, if (dp.remainingFraction() > 0.5) self.col_yellow else self.col_orange);
        }

        // 2e. Render floating tractorable cargo pods (real FOOD.IFF 12-frame canister sprite + procedural fallback)
        for (self.combat.floating_cargo.items, 0..) |cslot, ci| {
            const pod = cslot orelse continue;
            const rel = pod.position.sub(self.flight.position);
            const cam = self.worldToCamera(rel);
            if (cam.z <= 6.0) continue;
            const pxi: i32 = @intFromFloat(cx + (cam.x / cam.z) * focal);
            const pyi: i32 = @intFromFloat(cy - (cam.y / cam.z) * focal);
            if (pxi < -20 or pxi > 340 or pyi < -20 or pyi > 220) continue;

            // Active Tractor Beam energy cone pulling pods inside TRACTOR_RANGE
            const dist = rel.length();
            if (self.combat.tractor.active and self.combat.tractor.installed and dist <= 500.0 and self.camera_mode == .cockpit and self.view_dir == .front) {
                const beam_col = if (((self.frame_counter / 3) & 1) == 0) self.col_cyan else self.col_white;
                drawLineClamped(fb, 152, 128, pxi, pyi, beam_col);
                drawLineClamped(fb, 168, 128, pxi, pyi, beam_col);
                drawCircleOutline(fb, pxi, pyi, 5, beam_col);
            }

            var drawn_pod = false;
            if (self.sprite_bank) |bank| {
                if (bank.cargo_pod) |psheet| {
                    if (psheet.frameAt((self.frame_counter / 6) +% ci)) |pspr| {
                        const scale = std.math.clamp(95.0 / cam.z, 0.12, 0.75);
                        ship_sprites.blitSpriteScaledClipped(fb, pspr, pxi, pyi, scale, false, canopy_clip);
                        drawn_pod = true;
                    }
                }
            }
            if (!drawn_pod) {
                const r: i32 = @intFromFloat(std.math.clamp(280.0 / cam.z, 2.0, 9.0));
                const pulse_col = if (((self.frame_counter / 10) & 1) == 0) self.col_cyan else self.col_white;
                drawPlanetDisc(fb, pxi, pyi, r, self.col_orange, pulse_col);
                drawCircleOutline(fb, pxi, pyi, r + 1, self.col_cyan);
            }
        }

        // 3. Center gunsight crosshair (cockpit front view and playable turret stations)
        if ((self.camera_mode == .cockpit and self.view_dir == .front) or self.isInTurret()) {
            const hx: u16 = 160;
            const hy: u16 = if (self.camera_mode == .turret_2) 132 else 90;
            const xhair_col = if (self.isInTurret())
                self.col_cyan
            else if (self.combat.activeTarget() != null)
                self.col_yellow
            else
                self.col_green;
            fb.fillRect(hx - 6, hy, 4, 1, xhair_col);
            fb.fillRect(hx + 3, hy, 4, 1, xhair_col);
            fb.fillRect(hx, hy - 6, 1, 4, xhair_col);
            fb.fillRect(hx, hy + 3, 1, 4, xhair_col);
        }

        // 4. Composite authentic ship cockpit or turret frame over space viewport
        if (self.camera_mode == .cockpit) {
            if (self.cockpit) |*ck| {
                if (ck.getView(self.view_dir)) |view| {
                    fb.blitSprite(view.sprite, 0, 0);
                } else if (ck.frontSprite()) |front| {
                    fb.blitSprite(front, 0, 0);
                }
            }
        } else if (self.isInTurret()) {
            const tdir: cockpit_mod.ViewDirection = if (self.camera_mode == .turret_2) .turret2 else .turret1;
            if (self.cockpit) |*ck| {
                if (ck.getView(tdir)) |view| {
                    fb.blitSprite(view.sprite, 0, 0);
                }
            }
        }

        // Brief red hit flash along screen edge when taking enemy fire
        if (self.hit_flash_timer > 0) {
            fb.fillRect(0, 0, 320, 2, self.col_red);
            fb.fillRect(0, 198, 320, 2, self.col_red);
            fb.fillRect(0, 0, 2, 200, self.col_red);
            fb.fillRect(318, 0, 2, 200, self.col_red);
        }

        // 5. Render live cockpit dials & MFD readouts, turret station HUD, or external camera banner
        if (self.camera_mode == .cockpit and self.view_dir == .front) {
            self.renderCockpitHud(fb, hud_font);
        } else if (self.isInTurret()) {
            self.renderTurretHud(fb, hud_font);
        } else if (self.camera_mode != .cockpit) {
            if (hud_font) |font| {
                const cam_lbl: []const u8 = switch (self.camera_mode) {
                    .chase => "CAM: CHASE (F1:COCKPIT)",
                    .tactical => "CAM: TACTICAL (F1:COCKPIT)",
                    .target_cam => "CAM: TARGET (F1:COCKPIT)",
                    .theater => "CAM: THEATER (F1:COCKPIT)",
                    .cockpit, .turret_1, .turret_2 => "",
                };
                _ = font.drawTextColored(fb, 6, 188, cam_lbl, self.col_cyan);
                const status = self.getStatus();
                if (status.len > 0) {
                    const tw = font.measureText(status);
                    const sx: u16 = if (tw < 316) (320 - tw) / 2 else 2;
                    _ = font.drawTextColored(fb, sx, 4, status, self.col_yellow);
                }
            }
        }
    }

    fn resolveBoltColor(self: *const SpaceFlight, c: space_combat.BoltColor) u8 {
        return switch (c) {
            .green => self.col_green,
            .yellow => self.col_yellow,
            .cyan => self.col_cyan,
            .orange => self.col_orange,
            .red => self.col_red,
            .white => self.col_white,
        };
    }

    const HudLayout = struct {
        rad_cx: i32,
        rad_cy: i32,
        rad_r: i32,
        left_x: u16,
        left_y: u16,
        right_x: u16,
        right_y: u16,
        targ_cx: i32,
        targ_cy: i32,
        targ_clip: framebuffer_mod.ClipRect,
        /// True when a ship (Centurion) has a single center front MFD so left telemetry sits compactly in SHLD.
        compact_left: bool,
        /// True for Orion/Centurion/Galaxy whose right/center MFD screen is ~74-88px wide (vs Tarsus full dash).
        compact_right: bool,
    };

    /// Compute authentic per-ship HUD coordinates from the parsed `FORM:COCK` `RADR`/`SHLD`/`AMFD` rects
    /// (verified against `CLUNKCK.IFF` Tarsus, `TUGCK.IFF` Orion, `FIGHTCK.IFF` Centurion, `MERCHCK.IFF` Galaxy).
    pub fn hudLayout(self: *const SpaceFlight) HudLayout {
        // Default Tarsus layout (CLUNKCK.IFF)
        var layout = HudLayout{
            .rad_cx = 114,
            .rad_cy = 144,
            .rad_r = 15,
            .left_x = 38,
            .left_y = 14,
            .right_x = 174,
            .right_y = 130,
            .targ_cx = 274,
            .targ_cy = 158,
            .targ_clip = .{ .x1 = 244, .y1 = 130, .x2 = 304, .y2 = 186 },
            .compact_left = false,
            .compact_right = false,
        };

        const ck = if (self.cockpit) |*c| c else return layout;

        // 1. Radar center & radius directly from FORM:DIAL > FORM:RADR
        if (ck.mfd.dials.radar_rect) |rr| {
            const rw = rr.width();
            const rh = rr.height();
            if (rw >= 12 and rh >= 12) {
                layout.rad_cx = @intCast(rr.x1 + rw / 2);
                layout.rad_cy = @intCast(rr.y1 + rh / 2);
                const min_dim = @min(rw, rh);
                layout.rad_r = @intCast(std.math.clamp(min_dim / 2 -| 2, 11, 20));
            }
        }

        // 2. Ship-specific MFD placement from FORM:CMFD > FORM:AMFD & FORM:SHLD
        switch (self.ship_id) {
            1 => { // Orion (TUGCK.IFF): Left MFD (18..107, 91..160), Right MFD (221..309, 91..160)
                layout.compact_right = true;
                if (ck.mfd.displays[0]) |d0| {
                    layout.left_x = d0.rect.x1 + 3;
                    layout.left_y = d0.rect.y1 + 4;
                }
                if (ck.mfd.displays[1]) |d1| {
                    layout.right_x = d1.rect.x1 + 3;
                    layout.right_y = d1.rect.y1 + 4;
                    layout.targ_cx = @intCast(d1.rect.x1 + d1.rect.width() * 3 / 4);
                    layout.targ_cy = @intCast(d1.rect.y1 + d1.rect.height() * 2 / 3);
                    layout.targ_clip = .{ .x1 = d1.rect.x1 + 2, .y1 = d1.rect.y1 + 2, .x2 = @min(@as(u16, 319), d1.rect.x2 -| 2), .y2 = @min(@as(u16, 199), d1.rect.y2 -| 2) };
                }
            },
            2 => { // Centurion (FIGHTCK.IFF): SHLD (43..92, 122..162), Center MFD (124..202, 112..176), RADR (228..282, 122..162)
                layout.compact_left = true;
                layout.compact_right = true;
                if (ck.mfd.dials.shield_rect) |sr| {
                    layout.left_x = sr.x1 + 2;
                    layout.left_y = sr.y1 + 4;
                }
                if (ck.mfd.displays[0]) |d0| {
                    layout.right_x = d0.rect.x1 + 3;
                    layout.right_y = d0.rect.y1 + 4;
                    layout.targ_cx = @intCast(d0.rect.x1 + d0.rect.width() * 3 / 4);
                    layout.targ_cy = @intCast(d0.rect.y1 + d0.rect.height() * 2 / 3);
                    layout.targ_clip = .{ .x1 = d0.rect.x1 + 2, .y1 = d0.rect.y1 + 2, .x2 = @min(@as(u16, 319), d0.rect.x2 -| 2), .y2 = @min(@as(u16, 199), d0.rect.y2 -| 2) };
                }
            },
            3 => { // Galaxy (MERCHCK.IFF): Left MFD (73..147, 93..158), Right MFD (178..252, 93..158)
                layout.compact_right = true;
                if (ck.mfd.displays[0]) |d0| {
                    layout.left_x = d0.rect.x1 + 3;
                    layout.left_y = d0.rect.y1 + 4;
                }
                if (ck.mfd.displays[1]) |d1| {
                    layout.right_x = d1.rect.x1 + 3;
                    layout.right_y = d1.rect.y1 + 4;
                    layout.targ_cx = @intCast(d1.rect.x1 + d1.rect.width() * 3 / 4);
                    layout.targ_cy = @intCast(d1.rect.y1 + d1.rect.height() * 2 / 3);
                    layout.targ_clip = .{ .x1 = d1.rect.x1 + 2, .y1 = d1.rect.y1 + 2, .x2 = @min(@as(u16, 319), d1.rect.x2 -| 2), .y2 = @min(@as(u16, 199), d1.rect.y2 -| 2) };
                }
            },
            else => { // Tarsus (CLUNKCK.IFF): Upper-left CRT (36..115, 6..70) + right dash
                if (ck.mfd.displays[0]) |d0| {
                    layout.left_x = d0.rect.x1 + 2;
                    layout.left_y = d0.rect.y1 + 6;
                }
            },
        }
        return layout;
    }

    /// Render the playable turret station MFD inside the turret cockpit's `AMFD` screen.
    fn renderTurretHud(self: *const SpaceFlight, fb: *framebuffer_mod.Framebuffer, hud_font: ?*const text_mod.Font) void {
        const font = hud_font orelse return;
        var line: [48]u8 = undefined;

        // Choose authentic turret MFD rect from FORM:CMFD (Galaxy TUR2 = displays[3], TUR1 = displays[2] or [1])
        var mx: u16 = 122;
        var my: u16 = 138;
        if (self.cockpit) |*ck| {
            const disp_idx: usize = if (self.camera_mode == .turret_2)
                3
            else if (self.ship_id == 2)
                1
            else
                2;
            if (disp_idx < ck.mfd.displays.len) {
                if (ck.mfd.displays[disp_idx]) |d| {
                    mx = d.rect.x1 + 4;
                    my = d.rect.y1 + 6;
                }
            }
        }

        const title: []const u8 = if (self.camera_mode == .turret_2)
            "BOT TURRET"
        else if (self.ship_id == 3)
            "TOP TURRET"
        else
            "REAR TURRET";
        _ = font.drawTextColored(fb, mx, my, title, self.col_cyan);

        const az_deg: i32 = @intFromFloat(@round(std.math.radiansToDegrees(self.turret_yaw)));
        const el_deg: i32 = @intFromFloat(@round(std.math.radiansToDegrees(self.turret_pitch)));
        const aim_str = std.fmt.bufPrint(&line, "AZ:{d} EL:{d}", .{ @mod(az_deg, 360), el_deg }) catch "";
        _ = font.drawTextColored(fb, mx, my + 10, aim_str, self.col_green);

        if (self.combat.activeTarget()) |tgt| {
            const tstr = std.fmt.bufPrint(&line, "T:{s}", .{tgt.ship_name}) catch "";
            _ = font.drawTextColored(fb, mx, my + 20, tstr, if (tgt.hostile_to_player) self.col_red else self.col_yellow);
            const sstr = std.fmt.bufPrint(&line, "S:{d}% H:{d}%", .{ tgt.shieldPercent(), tgt.hullPercent() }) catch "";
            _ = font.drawTextColored(fb, mx, my + 30, sstr, self.col_yellow);
        } else {
            _ = font.drawTextColored(fb, mx, my + 20, "SPC:FIRE F1:EXIT", self.col_gray);
        }

        const eng_frac = if (self.combat.loadout.max_energy > 0)
            std.math.clamp(self.combat.loadout.energy / self.combat.loadout.max_energy, 0.0, 1.0)
        else
            1.0;
        const bar_w: u16 = @intFromFloat(@round(eng_frac * 56.0));
        fb.fillRect(mx, my + 42, 56, 4, self.col_dark);
        if (bar_w > 0) fb.fillRect(mx, my + 42, bar_w, 4, if (eng_frac > 0.3) self.col_cyan else self.col_orange);

        const status = self.getStatus();
        if (status.len > 0) {
            const tw = font.measureText(status);
            const sx: u16 = if (tw < 316) (320 - tw) / 2 else 2;
            _ = font.drawTextColored(fb, sx, 4, status, self.col_yellow);
        }
    }

    fn renderCockpitHud(self: *const SpaceFlight, fb: *framebuffer_mod.Framebuffer, hud_font: ?*const text_mod.Font) void {
        const hl = self.hudLayout();
        // 3D Radar scope centered inside this ship's authentic FORM:RADR display
        const rad_cx: i32 = hl.rad_cx;
        const rad_cy: i32 = hl.rad_cy;
        const rad_r: i32 = hl.rad_r;
        drawCircleOutline(fb, rad_cx, rad_cy, rad_r, self.col_green);
        fb.fillRect(@intCast(rad_cx - 1), @intCast(rad_cy), 3, 1, self.col_dim);
        fb.fillRect(@intCast(rad_cx), @intCast(rad_cy - 1), 1, 3, self.col_dim);

        // Plot all nav point blips on radar relative to ship heading
        if (self.nav_point_count > 0) {
            const sel_idx = @min(self.selected_nav, self.nav_point_count - 1);
            for (self.activeNavPoints(), 0..) |np, i| {
                const cam = self.worldToCamera(np.flightPos().sub(self.flight.position));
                const rx = std.math.clamp(cam.x / 2500.0, -0.85, 0.85);
                const ry = std.math.clamp(-cam.z / 2500.0, -0.85, 0.85);
                const blip_x: i32 = rad_cx + @as(i32, @intFromFloat(rx * @as(f32, @floatFromInt(rad_r))));
                const blip_y: i32 = rad_cy + @as(i32, @intFromFloat(ry * @as(f32, @floatFromInt(rad_r))));
                if (blip_x >= 1 and blip_x < 319 and blip_y >= 1 and blip_y < 199) {
                    const col = if (i == sel_idx)
                        self.col_green
                    else if (np.kind == .base)
                        self.col_yellow
                    else
                        self.col_cyan;
                    const sz: u16 = if (i == sel_idx) 3 else 2;
                    fb.fillRect(@intCast(blip_x - 1), @intCast(blip_y - 1), sz, sz, col);
                }
            }
        } else {
            const base_cam = self.worldToCamera(self.base_pos.sub(self.flight.position));
            const rx = std.math.clamp(base_cam.x / 1000.0, -0.85, 0.85);
            const ry = std.math.clamp(-base_cam.z / 1000.0, -0.85, 0.85);
            const blip_x: i32 = rad_cx + @as(i32, @intFromFloat(rx * @as(f32, @floatFromInt(rad_r))));
            const blip_y: i32 = rad_cy + @as(i32, @intFromFloat(ry * @as(f32, @floatFromInt(rad_r))));
            if (blip_x >= 1 and blip_x < 319 and blip_y >= 1 and blip_y < 199) {
                fb.fillRect(@intCast(blip_x - 1), @intCast(blip_y - 1), 3, 3, self.col_yellow);
            }
        }

        // Plot live AI ships on the 3D radar (red = hostile, cyan = friendly, yellow = neutral)
        for (self.combat.ships, 0..) |slot, si| {
            const ship = slot orelse continue;
            const cam = self.worldToCamera(ship.flight.position.sub(self.flight.position));
            const rx = std.math.clamp(cam.x / 1800.0, -0.85, 0.85);
            const ry = std.math.clamp(-cam.z / 1800.0, -0.85, 0.85);
            const blip_x: i32 = rad_cx + @as(i32, @intFromFloat(rx * @as(f32, @floatFromInt(rad_r))));
            const blip_y: i32 = rad_cy + @as(i32, @intFromFloat(ry * @as(f32, @floatFromInt(rad_r))));
            if (blip_x >= 1 and blip_x < 319 and blip_y >= 1 and blip_y < 199) {
                const col = if (ship.hostile_to_player)
                    self.col_red
                else if (ship.faction.toRadarFaction() == .friendly)
                    self.col_green
                else
                    self.col_yellow;
                fb.fillRect(@intCast(blip_x - 1), @intCast(blip_y - 1), 2, 2, col);
                if (self.combat.selected_target == si and ((self.frame_counter / 8) & 1) == 0) {
                    setClamped(fb, blip_x, blip_y, self.col_white);
                }
            }
        }

        // Plot floating cargo salvage pods on radar (blinking cyan/white single pixels)
        for (self.combat.floating_cargo.items) |cslot| {
            const pod = cslot orelse continue;
            const cam = self.worldToCamera(pod.position.sub(self.flight.position));
            const rx = std.math.clamp(cam.x / 1800.0, -0.85, 0.85);
            const ry = std.math.clamp(-cam.z / 1800.0, -0.85, 0.85);
            const blip_x: i32 = rad_cx + @as(i32, @intFromFloat(rx * @as(f32, @floatFromInt(rad_r))));
            const blip_y: i32 = rad_cy + @as(i32, @intFromFloat(ry * @as(f32, @floatFromInt(rad_r))));
            if (blip_x >= 1 and blip_x < 319 and blip_y >= 1 and blip_y < 199) {
                const col = if (((self.frame_counter / 6) & 1) == 0) self.col_white else self.col_cyan;
                setClamped(fb, blip_x, blip_y, col);
            }
        }

        // Plot live 3D asteroids (dim gray) and proximity mines (blinking red/orange) on radar
        for (self.combat.hazards) |hslot| {
            const haz = hslot orelse continue;
            const cam = self.worldToCamera(haz.position.sub(self.flight.position));
            const rx = std.math.clamp(cam.x / 1800.0, -0.85, 0.85);
            const ry = std.math.clamp(-cam.z / 1800.0, -0.85, 0.85);
            const blip_x: i32 = rad_cx + @as(i32, @intFromFloat(rx * @as(f32, @floatFromInt(rad_r))));
            const blip_y: i32 = rad_cy + @as(i32, @intFromFloat(ry * @as(f32, @floatFromInt(rad_r))));
            if (blip_x >= 1 and blip_x < 319 and blip_y >= 1 and blip_y < 199) {
                if (haz.kind == .mine) {
                    const mcol = if ((((self.frame_counter / 6) +% haz.variant) & 1) == 0) self.col_red else self.col_orange;
                    setClamped(fb, blip_x, blip_y, mcol);
                } else {
                    setClamped(fb, blip_x, blip_y, self.col_dim);
                }
            }
        }

        // Primary telemetry CRT & Right/Center interactive MFD readouts positioned per-ship
        if (hud_font) |font| {
            var line: [48]u8 = undefined;
            const set_kps: u32 = @intFromFloat(self.flight.stats.max_speed * self.flight.throttle);
            const cur_kps: u32 = @intFromFloat(self.flight.speed());
            const lx = hl.left_x;
            const ly = hl.left_y;
            const rx = hl.right_x;
            const ry = hl.right_y;

            // Primary Left CRT / SHLD monitor: locked ship combat telemetry or nav target
            const sys_raw = self.system_name[0..self.system_name_len];
            const sys_str = if (hl.compact_left) sys_raw[0..@min(sys_raw.len, 8)] else sys_raw;
            _ = font.drawTextColored(fb, lx, ly, sys_str, self.col_cyan);
            if (self.combat.activeTarget()) |tgt| {
                const tdist: u32 = @intFromFloat(tgt.flight.position.sub(self.flight.position).length());
                const tcol = if (tgt.hostile_to_player) self.col_red else self.col_yellow;
                const tname = if (hl.compact_left) tgt.ship_name[0..@min(tgt.ship_name.len, 7)] else tgt.ship_name;
                const lock_str = std.fmt.bufPrint(&line, "{s}{s}", .{ if (hl.compact_left) "T:" else "LCK:", tname }) catch "";
                _ = font.drawTextColored(fb, lx, ly + 9, lock_str, tcol);
                const sh_str = std.fmt.bufPrint(&line, "S:{d}% H:{d}%", .{ tgt.shieldPercent(), tgt.hullPercent() }) catch "";
                _ = font.drawTextColored(fb, lx, ly + 18, sh_str, self.col_yellow);
                const rng_str = std.fmt.bufPrint(&line, "R:{d}", .{tdist}) catch "";
                _ = font.drawTextColored(fb, lx, ly + 27, rng_str, self.col_green);
                if (!hl.compact_left) {
                    _ = font.drawTextColored(fb, lx, ly + 39, "SPC:GUN F:MSL", self.col_gray);
                }
            } else {
                const target_pos = if (self.nav_point_count > 0)
                    self.nav_points[@min(self.selected_nav, self.nav_point_count - 1)].flightPos()
                else
                    self.base_pos;
                const dist: u32 = @intFromFloat(target_pos.sub(self.flight.position).length());
                const nlbl = self.navLabel(self.selected_nav);
                const nshort = if (hl.compact_left) nlbl[0..@min(nlbl.len, 7)] else nlbl[0..@min(nlbl.len, 11)];
                const tgt_str = std.fmt.bufPrint(&line, "{s}{s}", .{ if (hl.compact_left) ">" else "TGT:", nshort }) catch "";
                _ = font.drawTextColored(fb, lx, ly + 9, tgt_str, self.col_green);
                const dst_str = std.fmt.bufPrint(&line, "RNG:{d}", .{dist}) catch "";
                _ = font.drawTextColored(fb, lx, ly + 18, dst_str, self.col_yellow);

                const st_y: u16 = ly + 27;
                if (self.autopilot.isEngaged()) {
                    _ = font.drawTextColored(fb, lx, st_y, if (hl.compact_left) "AUTO" else "AUTOPILOT", self.col_green);
                } else if (self.nearbyJumpDestination() != null) {
                    _ = font.drawTextColored(fb, lx, st_y, "J: JUMP", self.col_cyan);
                } else if (self.nearbyBaseId() != null) {
                    _ = font.drawTextColored(fb, lx, st_y, "L: LAND", self.col_yellow);
                } else if (self.flight.afterburner_active) {
                    _ = font.drawTextColored(fb, lx, st_y, if (hl.compact_left) "BURN" else "AFTERBURNER", self.col_orange);
                } else if (self.combat.tractor.active and self.combat.tractor.installed) {
                    _ = font.drawTextColored(fb, lx, st_y, if (hl.compact_left) "TRAC ON" else "TRACTOR ON", self.col_cyan);
                } else if (self.combat.floating_cargo.count() > 0) {
                    const pod_str = std.fmt.bufPrint(&line, "PODS:{d}", .{self.combat.floating_cargo.count()}) catch "PODS";
                    _ = font.drawTextColored(fb, lx, st_y, pod_str, self.col_cyan);
                }
                if (!hl.compact_left) {
                    _ = font.drawTextColored(fb, lx, ly + 39, "N:NAV A:AUTO", self.col_gray);
                }
            }

            // Live Shield & Hull % computed from `self.health`
            var cur_s: f32 = 0;
            var max_s: f32 = 0;
            var cur_a: f32 = 0;
            var max_a: f32 = 0;
            for (0..4) |i| {
                cur_s += self.health.shield[i];
                max_s += self.health.max_shield[i];
                cur_a += self.health.armor[i];
                max_a += self.health.max_armor[i];
            }
            const shld_pct: u32 = if (max_s > 0) @intFromFloat(@round(cur_s * 100.0 / max_s)) else 100;
            const hull_pct: u32 = if (max_a > 0) @intFromFloat(@round(cur_a * 100.0 / max_a)) else 100;

            // Right / Center MFD rendering according to active RightMfdMode (`V`, `R`/`D`, `C`, `M`, `O`)
            switch (self.right_mfd) {
                .target => {
                    // Draw rotating 16-angle `TARG` ship sprite inside this ship's MFD rect when locked
                    if (self.combat.activeTarget()) |tgt| {
                        if (self.sprite_bank) |bank| {
                            if (bank.shipForFaction(tgt.faction)) |app| {
                                const local_dir = shipLocalViewerDir(tgt.flight, self.flight.position);
                                const tf = ship_sprites.selectTargFrame(local_dir, app.targ_views.len);
                                if (app.getTargView(tf)) |tspr| {
                                    const tscale: f32 = if (hl.compact_right) 0.6 else 0.9;
                                    ship_sprites.blitSpriteScaledClipped(fb, tspr, hl.targ_cx, hl.targ_cy, tscale, false, hl.targ_clip);
                                }
                            }
                        }
                    }
                    const set_str = if (hl.compact_right)
                        (std.fmt.bufPrint(&line, "S:{d} K:{d}", .{ set_kps, cur_kps }) catch "")
                    else
                        (std.fmt.bufPrint(&line, "SET {d}  KPS {d}", .{ set_kps, cur_kps }) catch "");
                    _ = font.drawTextColored(fb, rx, ry + 2, set_str, self.col_cyan);
                    const shld_str = std.fmt.bufPrint(&line, "S:{d}% H:{d}%", .{ shld_pct, hull_pct }) catch "";
                    _ = font.drawTextColored(fb, rx, ry + 12, shld_str, if (shld_pct > 40 and hull_pct > 50) self.col_green else self.col_red);
                    const wpn_str = std.fmt.bufPrint(&line, "MSL:{d}", .{self.combat.loadout.missile_count}) catch "";
                    _ = font.drawTextColored(fb, rx, ry + 22, wpn_str, self.col_yellow);

                    const eng_frac = if (self.combat.loadout.max_energy > 0)
                        std.math.clamp(self.combat.loadout.energy / self.combat.loadout.max_energy, 0.0, 1.0)
                    else
                        1.0;
                    const bar_max: u16 = if (hl.compact_right) 26 else 32;
                    const bar_x: u16 = if (hl.compact_right) rx else rx + 38;
                    const bar_y: u16 = if (hl.compact_right) ry + 34 else ry + 24;
                    const bar_w: u16 = @intFromFloat(@round(eng_frac * @as(f32, @floatFromInt(bar_max))));
                    fb.fillRect(bar_x, bar_y, bar_max, 4, self.col_dark);
                    if (bar_w > 0) fb.fillRect(bar_x, bar_y, bar_w, 4, if (eng_frac > 0.3) self.col_cyan else self.col_orange);
                },
                .damage => {
                    _ = font.drawTextColored(fb, rx, ry, if (hl.compact_right) "DAMAGE" else "DAMAGE REPORT", self.col_yellow);
                    const labels = [4][]const u8{ "F", "R", "L", "RT" };
                    const bar_max: u16 = if (hl.compact_right) 22 else 28;
                    const sx0: u16 = rx + 14;
                    const ax0: u16 = sx0 + bar_max + 4;
                    for (0..4) |fi| {
                        const row_y: u16 = @intCast(ry + 10 + fi * 10);
                        _ = font.drawTextColored(fb, rx, row_y, labels[fi], self.col_gray);
                        const sf_frac = if (self.health.max_shield[fi] > 0)
                            std.math.clamp(self.health.shield[fi] / self.health.max_shield[fi], 0.0, 1.0)
                        else
                            0.0;
                        const af_frac = if (self.health.max_armor[fi] > 0)
                            std.math.clamp(self.health.armor[fi] / self.health.max_armor[fi], 0.0, 1.0)
                        else
                            0.0;
                        const sw: u16 = @intFromFloat(@round(sf_frac * @as(f32, @floatFromInt(bar_max))));
                        const aw: u16 = @intFromFloat(@round(af_frac * @as(f32, @floatFromInt(bar_max))));
                        fb.fillRect(sx0, row_y + 1, bar_max, 3, self.col_dark);
                        if (sw > 0) fb.fillRect(sx0, row_y + 1, sw, 3, if (sf_frac > 0.4) self.col_cyan else self.col_orange);
                        fb.fillRect(ax0, row_y + 1, bar_max, 3, self.col_dark);
                        if (aw > 0) fb.fillRect(ax0, row_y + 1, aw, 3, if (af_frac > 0.5) self.col_green else self.col_red);
                    }
                },
                .comms => {
                    _ = font.drawTextColored(fb, rx, ry, if (hl.compact_right) "COMMS" else "COMMS CHANNEL", self.col_cyan);
                    _ = font.drawTextColored(fb, rx, ry + 10, if (hl.compact_right) "1:LAND" else "1: LAND CLEAR", if (self.nearbyBaseId() != null) self.col_green else self.col_gray);
                    _ = font.drawTextColored(fb, rx, ry + 20, if (hl.compact_right) "2:TAUNT" else "2: TAUNT TGT", if (self.combat.activeTarget() != null) self.col_yellow else self.col_gray);
                    _ = font.drawTextColored(fb, rx, ry + 30, if (hl.compact_right) "3:HAIL" else "3: HAIL PATROL", self.col_cyan);
                },
                .weapons => {
                    _ = font.drawTextColored(fb, rx, ry, "WEAPONS", self.col_yellow);
                    const gmode: []const u8 = if (self.combat.gun_fire_mode == .full)
                        (if (hl.compact_right) "GUN:FULL" else "MODE: FULL (G)")
                    else
                        (if (hl.compact_right) "GUN:ALT" else "MODE: ALT (G)");
                    _ = font.drawTextColored(fb, rx, ry + 10, gmode, self.col_green);
                    const mname = self.combat.selectedMissileName();
                    const mshort = if (hl.compact_right) mname[0..@min(mname.len, 6)] else mname;
                    const ord_str = std.fmt.bufPrint(&line, "W:{s}({d})", .{ mshort, self.combat.loadout.missile_count }) catch "";
                    _ = font.drawTextColored(fb, rx, ry + 20, ord_str, self.col_cyan);
                    const sh_pct_lvl: u32 = @as(u32, self.combat.shield_level) * 25;
                    const sh_str = if (hl.compact_right)
                        (std.fmt.bufPrint(&line, "S:{d}% I:{s}", .{ sh_pct_lvl, if (self.itts_enabled) "Y" else "N" }) catch "")
                    else
                        (std.fmt.bufPrint(&line, "SHLD:{d}% (S) I:{s}", .{ sh_pct_lvl, if (self.itts_enabled) "ON" else "OFF" }) catch "");
                    _ = font.drawTextColored(fb, rx, ry + 30, sh_str, if (self.combat.shield_level >= 2) self.col_green else self.col_orange);
                },
                .manifest => {
                    _ = font.drawTextColored(fb, rx, ry, if (hl.compact_right) "MANIFEST" else "MANIFEST / MSN", self.col_cyan);
                    const hold_str = std.fmt.bufPrint(&line, "HLD:{d}/{d}", .{ self.manifest_cargo_used, self.manifest_cargo_cap }) catch "";
                    _ = font.drawTextColored(fb, rx, ry + 10, hold_str, self.col_green);
                    if (self.manifest_has_mission) {
                        const max_t: usize = if (hl.compact_right) 11 else 16;
                        const tslice = self.manifest_mission_title[0..@min(self.manifest_mission_len, max_t)];
                        _ = font.drawTextColored(fb, rx, ry + 20, tslice, if (self.manifest_is_plot) self.col_yellow else self.col_white);
                        const max_sys: usize = if (hl.compact_right) 7 else 10;
                        const sslice = self.manifest_mission_sys[0..@min(self.manifest_mission_sys_len, max_sys)];
                        const prog_str = std.fmt.bufPrint(&line, "{s} {d}/{d}", .{ sslice, self.manifest_mission_prog, self.manifest_mission_req }) catch "";
                        _ = font.drawTextColored(fb, rx, ry + 30, prog_str, self.col_cyan);
                    } else {
                        _ = font.drawTextColored(fb, rx, ry + 22, if (hl.compact_right) "NO MSN" else "NO ACTIVE MSN", self.col_gray);
                    }
                },
                .off => {},
            }

            // Centered PAUSED overlay banner
            if (self.paused) {
                const ptxt = "PAUSED - PRESS P TO RESUME";
                const pw = font.measureText(ptxt);
                const px: u16 = if (pw < 316) (320 - pw) / 2 else 2;
                fb.fillRect(px -| 4, 86, pw + 8, 12, self.col_dark);
                _ = font.drawTextColored(fb, px, 88, ptxt, self.col_yellow);
            }

            // Top-center transient status banner
            const status = self.getStatus();
            if (status.len > 0) {
                const tw = font.measureText(status);
                const sx: u16 = if (tw < 316) (320 - tw) / 2 else 2;
                _ = font.drawTextColored(fb, sx, 4, status, self.col_yellow);
            }
        }
    }
};

/// Express the vector from a target ship toward the viewer in the ship's local frame (+Z nose, +X right, +Y up).
fn shipLocalViewerDir(ship_flight: flight_physics.FlightState, viewer_pos: flight_physics.Vec3) flight_physics.Vec3 {
    const rel = viewer_pos.sub(ship_flight.position);
    const cy = @cos(-ship_flight.yaw);
    const sy = @sin(-ship_flight.yaw);
    const rx = rel.x * cy - rel.z * sy;
    const rz = rel.x * sy + rel.z * cy;
    const cp = @cos(-ship_flight.pitch);
    const sp = @sin(-ship_flight.pitch);
    const ry = rel.y * cp - rz * sp;
    const fz = rel.y * sp + rz * cp;
    return .{ .x = rx, .y = ry, .z = fz };
}

fn drawLeadDiamond(fb: *framebuffer_mod.Framebuffer, cx: i32, cy: i32, r: i32, color: u8) void {
    drawLineClamped(fb, cx, cy - r, cx + r, cy, color);
    drawLineClamped(fb, cx + r, cy, cx, cy + r, color);
    drawLineClamped(fb, cx, cy + r, cx - r, cy, color);
    drawLineClamped(fb, cx - r, cy, cx, cy - r, color);
}

fn drawShipSilhouette(fb: *framebuffer_mod.Framebuffer, cx: i32, cy: i32, sz: i32, hull_col: u8, core_col: u8, engine_col: u8) void {
    // Sleek delta-wing fighter silhouette (wings + fuselage + engine core)
    drawLineClamped(fb, cx - sz, cy + @divTrunc(sz, 3), cx, cy - @divTrunc(sz, 2), hull_col);
    drawLineClamped(fb, cx + sz, cy + @divTrunc(sz, 3), cx, cy - @divTrunc(sz, 2), hull_col);
    drawLineClamped(fb, cx - sz, cy + @divTrunc(sz, 3), cx + sz, cy + @divTrunc(sz, 3), hull_col);
    if (sz >= 4) {
        drawLineClamped(fb, cx - @divTrunc(sz, 2), cy, cx + @divTrunc(sz, 2), cy, core_col);
        setClamped(fb, cx, cy + @divTrunc(sz, 3), engine_col);
        setClamped(fb, cx - 1, cy + @divTrunc(sz, 3), engine_col);
        setClamped(fb, cx + 1, cy + @divTrunc(sz, 3), engine_col);
    } else {
        setClamped(fb, cx, cy, core_col);
    }
}

fn drawLineClamped(fb: *framebuffer_mod.Framebuffer, x0_in: i32, y0_in: i32, x1: i32, y1: i32, color: u8) void {
    var x0 = x0_in;
    var y0 = y0_in;
    const dx: i32 = @intCast(@abs(x1 - x0));
    const dy: i32 = -@as(i32, @intCast(@abs(y1 - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err: i32 = dx + dy;
    var steps: usize = 0;
    while (steps < 400) : (steps += 1) {
        setClamped(fb, x0, y0, color);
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

fn drawPlanetDisc(fb: *framebuffer_mod.Framebuffer, cx: i32, cy: i32, r: i32, body_col: u8, lit_col: u8) void {
    const r2 = r * r;
    var dy: i32 = -r;
    while (dy <= r) : (dy += 1) {
        const py = cy + dy;
        if (py < 0 or py >= 200) continue;
        var dx: i32 = -r;
        while (dx <= r) : (dx += 1) {
            if (dx * dx + dy * dy > r2) continue;
            const px = cx + dx;
            if (px < 0 or px >= 320) continue;
            // Simple top-left sunlight shading
            const col = if (dx + dy < -@divTrunc(r, 3)) lit_col else body_col;
            fb.setPixel(@intCast(px), @intCast(py), col);
        }
    }
}

fn drawTargetBracket(fb: *framebuffer_mod.Framebuffer, cx: i32, cy: i32, half: i32, color: u8) void {
    const x1 = cx - half;
    const x2 = cx + half;
    const y1 = cy - half;
    const y2 = cy + half;
    const arm: i32 = 4;
    var i: i32 = 0;
    while (i < arm) : (i += 1) {
        setClamped(fb, x1 + i, y1, color);
        setClamped(fb, x1, y1 + i, color);
        setClamped(fb, x2 - i, y1, color);
        setClamped(fb, x2, y1 + i, color);
        setClamped(fb, x1 + i, y2, color);
        setClamped(fb, x1, y2 - i, color);
        setClamped(fb, x2 - i, y2, color);
        setClamped(fb, x2, y2 - i, color);
    }
}

fn drawCircleOutline(fb: *framebuffer_mod.Framebuffer, cx: i32, cy: i32, r: i32, color: u8) void {
    var x: i32 = r;
    var y: i32 = 0;
    var err: i32 = 1 - x;
    while (x >= y) {
        setClamped(fb, cx + x, cy + y, color);
        setClamped(fb, cx + y, cy + x, color);
        setClamped(fb, cx - y, cy + x, color);
        setClamped(fb, cx - x, cy + y, color);
        setClamped(fb, cx - x, cy - y, color);
        setClamped(fb, cx - y, cy - x, color);
        setClamped(fb, cx + y, cy - x, color);
        setClamped(fb, cx + x, cy - y, color);
        y += 1;
        if (err < 0) {
            err += 2 * y + 1;
        } else {
            x -= 1;
            err += 2 * (y - x + 1);
        }
    }
}

fn setClamped(fb: *framebuffer_mod.Framebuffer, x: i32, y: i32, color: u8) void {
    if (x >= 0 and x < 320 and y >= 0 and y < 200) {
        fb.setPixel(@intCast(x), @intCast(y), color);
    }
}

fn nextU16(state: *u32) u16 {
    state.* = state.* *% 1103515245 +% 12345;
    return @truncate((state.* >> 16) & 0xFFFF);
}

fn nextFloat(state: *u32) f32 {
    return @as(f32, @floatFromInt(nextU16(state))) / 65535.0;
}

fn findDarkest(palette: *const pal.Palette) u8 {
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

test "SpaceFlight renders non-black starfield and responds to steering and landing" {
    var test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    test_pal.colors[15] = .{ .r = 255, .g = 255, .b = 255 };
    test_pal.colors[2] = .{ .r = 40, .g = 220, .b = 60 };
    test_pal.colors[6] = .{ .r = 220, .g = 130, .b = 50 };

    var sf = SpaceFlight.init(0, null, test_pal, "TROY", "ACHILLES");
    defer sf.deinit();

    const start_z = sf.flight.position.z;
    sf.update(.{ .yaw = 0.5, .pitch = 0.0, .throttle = 0.5, .afterburner = false, .fire_guns = false, .fire_missile = false }, 0.1);
    try std.testing.expect(sf.flight.position.z > start_z);
    try std.testing.expect(sf.flight.yaw > 0);

    var fb = framebuffer_mod.Framebuffer.create();
    sf.render(&fb, null);
    var lit_pixels: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) lit_pixels += 1;
    }
    try std.testing.expect(lit_pixels > 50);

    try std.testing.expectEqual(FlightAction.land_at_base, sf.handleKey(sdl_raw.SDLK_L));
}

test "SpaceFlight worldToCamera aligns flight.forward() with +Z for arbitrary yaw and pitch" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    var sf = SpaceFlight.init(0, null, test_pal, "TROY", "ACHILLES");
    defer sf.deinit();

    const cases = [_]struct { yaw: f32, pitch: f32 }{
        .{ .yaw = 0.0, .pitch = 0.6 },
        .{ .yaw = 0.0, .pitch = -0.5 },
        .{ .yaw = 0.7, .pitch = 0.4 },
        .{ .yaw = -1.2, .pitch = -0.35 },
    };
    for (cases) |tc| {
        sf.flight.yaw = tc.yaw;
        sf.flight.pitch = tc.pitch;
        const fwd = sf.flight.forward();
        const cam = sf.worldToCamera(fwd);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.x, 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 0.0), cam.y, 1e-4);
        try std.testing.expectApproxEqAbs(@as(f32, 1.0), cam.z, 1e-4);
    }
}

test "SpaceFlight update applies continuous input.throttle and F1-F4 follow original bindings" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    var sf = SpaceFlight.init(0, null, test_pal, "TROY", "ACHILLES");
    defer sf.deinit();

    sf.update(.{ .throttle = 1.0 }, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), sf.flight.throttle, 1e-5);
    sf.update(.{ .throttle = 0.0 }, 0.1);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), sf.flight.throttle, 1e-5);

    _ = sf.handleKey(sdl_raw.SDLK_F2);
    try std.testing.expectEqual(cockpit_mod.ViewDirection.left, sf.view_dir);
    _ = sf.handleKey(sdl_raw.SDLK_F3);
    try std.testing.expectEqual(cockpit_mod.ViewDirection.right, sf.view_dir);
    _ = sf.handleKey(sdl_raw.SDLK_F4);
    try std.testing.expectEqual(cockpit_mod.ViewDirection.back, sf.view_dir);
    _ = sf.handleKey(sdl_raw.SDLK_F1);
    try std.testing.expectEqual(cockpit_mod.ViewDirection.front, sf.view_dir);
    try std.testing.expectEqual(FlightAction.open_nav_map, sf.handleKey(sdl_raw.SDLK_N));
    try std.testing.expectEqual(FlightAction.initiate_jump, sf.handleKey(sdl_raw.SDLK_J));
}

test "SpaceFlight autopilot navigates from base nav point to jump point and reaches jump proximity" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    var sf = SpaceFlight.init(0, null, test_pal, "Troy", "Achilles");
    defer sf.deinit();

    const navs = [_]sectors_mod.NavPoint{
        .{ .nav_num = 1, .kind = .base, .target_id = 0, .orig_x = 60_000, .orig_y = 0, .orig_z = -40_000, .radius = 2000 },
        .{ .nav_num = 2, .kind = .jump_point, .target_id = 49, .orig_x = -45_000, .orig_y = -20_000, .orig_z = -30_000, .radius = 2000 },
    };
    sf.loadSystemNavPoints(58, "Troy", &navs, null, null, null, .{ .base = 0 });

    // Spawned near Achilles base -> within docking proximity, not jump proximity
    try std.testing.expectEqual(@as(?u8, 0), sf.nearbyBaseId());
    try std.testing.expectEqual(@as(?u8, null), sf.nearbyJumpDestination());

    // Select Jump Point (nav index 1) and engage autopilot
    sf.selectNav(1);
    sf.engageAutopilotToSelected();
    try std.testing.expect(sf.autopilot.isEngaged());

    // Step mid-course so ship accelerates to autopilot cruise speed, then cancel with A -> velocity clears immediately
    sf.update(.{}, 1.0 / 60.0);
    try std.testing.expect(sf.flight.speed() > sf.flight.stats.max_speed);
    _ = sf.handleKey(sdl_raw.SDLK_A);
    try std.testing.expect(!sf.autopilot.isEngaged());
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), sf.flight.speed(), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), sf.flight.throttle, 1e-4);

    // Re-engage autopilot and simulate ~4 seconds at 60fps -> ship arrives at the Jump Point
    sf.engageAutopilotToSelected();
    var tick: usize = 0;
    while (tick < 300 and sf.autopilot.isEngaged()) : (tick += 1) {
        sf.update(.{}, 1.0 / 60.0);
    }
    try std.testing.expect(!sf.autopilot.isEngaged());
    try std.testing.expectEqual(@as(?u8, 49), sf.nearbyJumpDestination());
    try std.testing.expectEqual(@as(?u8, null), sf.nearbyBaseId());
}

test "SpaceFlight manual flight into nav sphere triggers arrived_nav_this_frame once per entry" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    var sf = SpaceFlight.init(0, null, test_pal, "Troy", "Achilles");
    defer sf.deinit();

    const navs = [_]sectors_mod.NavPoint{
        .{ .nav_num = 1, .kind = .base, .target_id = 0, .orig_x = 0, .orig_y = 0, .orig_z = 0, .radius = 2000 },
        .{ .nav_num = 2, .kind = .nav_beacon, .target_id = 0, .orig_x = 0, .orig_y = 0, .orig_z = 12_000, .radius = 2000 },
    };
    sf.loadSystemNavPoints(58, "Troy", &navs, null, null, null, .{ .base = 0 });

    // Frame 1 right after launch near base should not spuriously re-trigger base arrival
    sf.update(.{ .throttle = 1.0 }, 1.0 / 60.0);
    try std.testing.expectEqual(@as(?sectors_mod.NavPoint, null), sf.arrived_nav_this_frame);

    // Fly manually along +Z into Nav 2's arrival sphere without engaging autopilot
    var arrived_count: usize = 0;
    var arrived_nav_num: u8 = 0;
    for (0..300) |_| {
        sf.update(.{ .throttle = 1.0 }, 1.0 / 60.0);
        if (sf.arrived_nav_this_frame) |np| {
            arrived_count += 1;
            arrived_nav_num = np.nav_num;
        }
    }
    try std.testing.expectEqual(@as(usize, 1), arrived_count);
    try std.testing.expectEqual(@as(u8, 2), arrived_nav_num);
}

test "SpaceFlight autopilot hostile interrupt inside nav sphere preserves banner and does not retrigger arrival" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    var sf = SpaceFlight.init(0, null, test_pal, "Troy", "Achilles");
    defer sf.deinit();

    const navs = [_]sectors_mod.NavPoint{
        .{ .nav_num = 1, .kind = .base, .target_id = 0, .orig_x = 0, .orig_y = 0, .orig_z = 0, .radius = 2000 },
        .{ .nav_num = 2, .kind = .nav_beacon, .target_id = 0, .orig_x = 0, .orig_y = 0, .orig_z = 40_000, .radius = 2000 },
    };
    sf.loadSystemNavPoints(58, "Troy", &navs, null, null, null, .{ .base = 0 });

    // Place ship inside Nav 2's proximity sphere (outside autopilot's 180-unit arrival radius)
    // with a hostile pirate nearby, then engage autopilot toward Nav 2 -> hostile interrupt!
    const nav2_pos = navs[1].flightPos();
    sf.flight.position = .{ .x = nav2_pos.x, .y = nav2_pos.y, .z = nav2_pos.z - 300.0 };
    _ = sf.combat.spawnShip(.pirate, .{ .x = nav2_pos.x, .y = nav2_pos.y, .z = nav2_pos.z - 100.0 }, nav2_pos, false);
    sf.selectNav(1);
    sf.engageAutopilotToSelected();

    // Update frame: hostile interrupts autopilot; must NOT trigger arrived_nav_this_frame or overwrite banner
    sf.update(.{}, 1.0 / 60.0);
    try std.testing.expect(!sf.autopilot.isEngaged());
    try std.testing.expectEqual(@as(?sectors_mod.NavPoint, null), sf.arrived_nav_this_frame);
    try std.testing.expectEqualStrings("HOSTILE CONTACT! AUTOPILOT OFF", sf.getStatus());

    // Subsequent frame inside the same sphere also must not spuriously fire manual arrival
    sf.update(.{}, 1.0 / 60.0);
    try std.testing.expectEqual(@as(?sectors_mod.NavPoint, null), sf.arrived_nav_this_frame);
}

test "SpaceFlight handles VDU mode keys (V/R/D/C/O), ITTS (I), weapon cycling (G/W), Shift+T, and Pause (P)" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    var sf = SpaceFlight.init(2, null, test_pal, "Troy", "Achilles");
    defer sf.deinit();

    // Spawn 2 targets so forward/reverse cycling is testable
    const s0 = sf.combat.spawnShip(.pirate, .{ .x = 0, .y = 0, .z = 300 }, .{ .x = 0, .y = 0, .z = 300 }, false).?;
    const s1 = sf.combat.spawnShip(.kilrathi, .{ .x = 80, .y = 0, .z = 400 }, .{ .x = 80, .y = 0, .z = 400 }, false).?;
    sf.combat.selected_target = s0;
    _ = sf.handleKeyWithMod(sdl_raw.SDLK_T, 0);
    try std.testing.expectEqual(@as(?usize, s1), sf.combat.selected_target);
    _ = sf.handleKeyWithMod(sdl_raw.SDLK_T, sdl_raw.SDL_KMOD_SHIFT);
    try std.testing.expectEqual(@as(?usize, s0), sf.combat.selected_target);

    // Toggle ITTS (I) and gun fire mode (G)
    try std.testing.expect(sf.itts_enabled);
    _ = sf.handleKey(sdl_raw.SDLK_I);
    try std.testing.expect(!sf.itts_enabled);
    try std.testing.expectEqual(space_combat.GunFireMode.full, sf.combat.gun_fire_mode);
    _ = sf.handleKey(sdl_raw.SDLK_G);
    try std.testing.expectEqual(space_combat.GunFireMode.alternating, sf.combat.gun_fire_mode);

    // Cycle Right MFD modes via direct keys (R/D/C/V) and O
    _ = sf.handleKey(sdl_raw.SDLK_R);
    try std.testing.expectEqual(RightMfdMode.damage, sf.right_mfd);
    _ = sf.handleKey(sdl_raw.SDLK_C);
    try std.testing.expectEqual(RightMfdMode.comms, sf.right_mfd);
    _ = sf.handleKey(sdl_raw.SDLK_O);
    try std.testing.expectEqual(RightMfdMode.weapons, sf.right_mfd);
    _ = sf.handleKey(sdl_raw.SDLK_V);
    try std.testing.expectEqual(RightMfdMode.target, sf.right_mfd);

    // Pause (P) freezes flight updates until resumed
    _ = sf.handleKey(sdl_raw.SDLK_P);
    try std.testing.expect(sf.paused);
    const pos_before = sf.flight.position;
    sf.update(.{ .throttle = 1.0 }, 1.0 / 60.0);
    try std.testing.expectApproxEqAbs(pos_before.z, sf.flight.position.z, 1e-5);
    _ = sf.handleKey(sdl_raw.SDLK_P);
    try std.testing.expect(!sf.paused);
}

test "SpaceFlight playable turrets: F5/F6 toggle, independent slewing, twin turret fire, and ship guards" {
    const test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 180, .g = 180, .b = 200 }),
    };

    // 1. Tarsus (ship_id = 0) never mounts turrets -> F5/F6 go straight to Chase/Tactical cameras
    var tarsus = SpaceFlight.init(0, null, test_pal, "Troy", "Achilles");
    defer tarsus.deinit();
    tarsus.setInstalledTurrets(true, true);
    try std.testing.expect(!tarsus.has_turret_1);
    try std.testing.expect(!tarsus.has_turret_2);
    _ = tarsus.handleKey(sdl_raw.SDLK_F5);
    try std.testing.expectEqual(CameraMode.chase, tarsus.camera_mode);

    // 2. Galaxy (ship_id = 3) with Top (0x2A) + Bottom (0x2B) turrets
    var galaxy = SpaceFlight.init(3, null, test_pal, "Troy", "Achilles");
    defer galaxy.deinit();
    galaxy.setInstalledTurrets(true, true);
    galaxy.combat.loadout.gun_count = 2;
    galaxy.combat.loadout.missile_count = 2;

    // F5 enters Top Turret; steering slews turret_yaw/pitch without altering ship yaw/pitch
    _ = galaxy.handleKey(sdl_raw.SDLK_F5);
    try std.testing.expectEqual(CameraMode.turret_1, galaxy.camera_mode);
    try std.testing.expect(galaxy.isInTurret());
    const ship_yaw_before = galaxy.flight.yaw;
    const ship_pitch_before = galaxy.flight.pitch;
    galaxy.update(.{ .yaw = 1.0, .pitch = 0.5, .throttle = 0.5, .fire_guns = true, .fire_missile = true }, 0.1);
    try std.testing.expectApproxEqAbs(ship_yaw_before, galaxy.flight.yaw, 1e-5);
    try std.testing.expectApproxEqAbs(ship_pitch_before, galaxy.flight.pitch, 1e-5);
    try std.testing.expect(galaxy.turret_yaw > 0.1);
    try std.testing.expect(galaxy.turret_pitch > 0.2);

    // Twin turret guns fired along turretAimDir(), while forward missiles are suppressed in turret view
    try std.testing.expectEqual(@as(usize, 2), galaxy.combat.projectile_count);
    try std.testing.expectEqual(@as(u16, 2), galaxy.combat.loadout.missile_count);
    const aim = galaxy.turretAimDir();
    var matched_aim: usize = 0;
    for (galaxy.combat.projectiles) |slot| {
        const cp = slot orelse continue;
        const vdir = cp.proj.velocity.normalize();
        if (vdir.dot(aim) > 0.99) matched_aim += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), matched_aim);

    // Pressing F5 again switches to Chase camera; F6 enters Bottom Turret; F6 again -> Tactical; F1 -> Cockpit
    _ = galaxy.handleKey(sdl_raw.SDLK_F5);
    try std.testing.expectEqual(CameraMode.chase, galaxy.camera_mode);
    _ = galaxy.handleKey(sdl_raw.SDLK_F6);
    try std.testing.expectEqual(CameraMode.turret_2, galaxy.camera_mode);
    try std.testing.expect(galaxy.turret_pitch < 0.0);
    _ = galaxy.handleKey(sdl_raw.SDLK_F6);
    try std.testing.expectEqual(CameraMode.tactical, galaxy.camera_mode);
    _ = galaxy.handleKey(sdl_raw.SDLK_F1);
    try std.testing.expectEqual(CameraMode.cockpit, galaxy.camera_mode);
}

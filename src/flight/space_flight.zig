//! Space flight controller and cockpit renderer for Wing Commander: Privateer.
//!
//! Connects the flight physics engine, 3D starfield & base nav beacon, Tarsus/ship
//! cockpit sprites (`CLUNKCK.IFF` etc.), `SPACE.PAL` palette, and live HUD dials
//! (SET/KPS speed, 3D radar scope, shield indicator, crosshair, view switching)
//! into a playable 60fps space flight loop.

const std = @import("std");
const flight_physics = @import("flight_physics.zig");
const cockpit_mod = @import("../cockpit/cockpit.zig");
const damage_mod = @import("../combat/damage.zig");
const pak = @import("../formats/pak.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const joystick_mod = @import("../input/joystick.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const SPACE_PAL = "SPACE.PAL";
pub const PRIVFNT_SHP = "PRIVFNT.SHP";
pub const TAKEOFFS_PAK = "TAKEOFFS.PAK";
pub const LTOBASES_PAK = "LTOBASES.PAK";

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

pub const FlightAction = enum {
    none,
    /// Player requested landing back at the nearby base (L or ESC).
    land_at_base,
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
    view_dir: cockpit_mod.ViewDirection = .front,
    cockpit: ?cockpit_mod.CockpitData = null,
    palette: pal.Palette,
    stars: [NUM_STARS]Star3D,
    /// Position of the base/planet the player just launched from (Achilles in Troy).
    base_pos: flight_physics.Vec3,
    base_name: [32]u8 = @splat(0),
    base_name_len: usize = 0,
    system_name: [32]u8 = @splat(0),
    system_name_len: usize = 0,
    /// Cached palette indices for space rendering (resolved from SPACE.PAL).
    col_white: u8,
    col_gray: u8,
    col_dim: u8,
    col_green: u8,
    col_yellow: u8,
    col_cyan: u8,
    col_orange: u8,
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

    /// Process a discrete key press (view switching F1-F4 matching original 1993 bindings, landing).
    pub fn handleKey(self: *SpaceFlight, key: u32) FlightAction {
        if (key == sdl_raw.SDLK_L or key == sdl_raw.SDLK_ESCAPE) {
            return .land_at_base;
        } else if (key == sdl_raw.SDLK_F1) {
            self.view_dir = .front;
        } else if (key == sdl_raw.SDLK_F2) {
            self.view_dir = .left;
        } else if (key == sdl_raw.SDLK_F3) {
            self.view_dir = .right;
        } else if (key == sdl_raw.SDLK_F4) {
            self.view_dir = .back;
        }
        return .none;
    }

    /// Advance flight physics and wrap the 3D starfield around the ship.
    pub fn update(self: *SpaceFlight, input: joystick_mod.FlightInput, dt: f32) void {
        self.flight.applyYaw(input.yaw, dt);
        self.flight.applyPitch(input.pitch, dt);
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

    /// Transform world-space delta into camera-local coordinates for the active cockpit view.
    fn worldToCamera(self: *const SpaceFlight, rel: flight_physics.Vec3) flight_physics.Vec3 {
        const view_yaw_offset: f32 = switch (self.view_dir) {
            .front => 0.0,
            .right => std.math.pi / 2.0,
            .back => std.math.pi,
            .left => -std.math.pi / 2.0,
        };
        const yaw = self.flight.yaw + view_yaw_offset;
        const pitch = if (self.view_dir == .front) self.flight.pitch else 0.0;

        // Rotate by -yaw around Y
        const cy = @cos(-yaw);
        const sy = @sin(-yaw);
        const rx = rel.x * cy + rel.z * sy;
        const rz = -rel.x * sy + rel.z * cy;
        const ry = rel.y;

        // Undo nose-up pitch (FlightState.forward has y = sin(pitch), z = cos(pitch))
        const cp = @cos(pitch);
        const sp = @sin(pitch);
        return .{
            .x = rx,
            .y = ry * cp - rz * sp,
            .z = ry * sp + rz * cp,
        };
    }

    /// Render the space scene, cockpit overlay, and live HUD dials onto the 320x200 framebuffer.
    pub fn render(self: *const SpaceFlight, fb: *framebuffer_mod.Framebuffer, hud_font: ?*const text_mod.Font) void {
        fb.clear(0);

        const focal: f32 = 160.0;
        const cx: f32 = 160.0;
        const cy: f32 = 90.0;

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

        // 2. Render Achilles planet/base beacon in 3D space
        const base_rel = self.base_pos.sub(self.flight.position);
        const base_cam = self.worldToCamera(base_rel);
        if (base_cam.z > 20.0) {
            const bx_f = cx + (base_cam.x / base_cam.z) * focal;
            const by_f = cy - (base_cam.y / base_cam.z) * focal;
            const radius: i32 = @intFromFloat(std.math.clamp(9000.0 / base_cam.z, 3.0, 36.0));
            const bxi: i32 = @intFromFloat(bx_f);
            const byi: i32 = @intFromFloat(by_f);
            drawPlanetDisc(fb, bxi, byi, radius, self.col_orange, self.col_yellow);
            // Green nav target brackets around the base
            drawTargetBracket(fb, bxi, byi, radius + 4, self.col_green);
        }

        // 3. Center gunsight crosshair (front view only)
        if (self.view_dir == .front) {
            const hx: u16 = 160;
            const hy: u16 = 90;
            fb.fillRect(hx - 6, hy, 4, 1, self.col_green);
            fb.fillRect(hx + 3, hy, 4, 1, self.col_green);
            fb.fillRect(hx, hy - 6, 1, 4, self.col_green);
            fb.fillRect(hx, hy + 3, 1, 4, self.col_green);
        }

        // 4. Composite authentic ship cockpit frame over space viewport
        if (self.cockpit) |*ck| {
            if (ck.getView(self.view_dir)) |view| {
                fb.blitSprite(view.sprite, 0, 0);
            } else if (ck.frontSprite()) |front| {
                fb.blitSprite(front, 0, 0);
            }
        }

        // 5. Render live cockpit dials & MFD readouts (front view)
        if (self.view_dir == .front) {
            self.renderCockpitHud(fb, hud_font);
        }
    }

    fn renderCockpitHud(self: *const SpaceFlight, fb: *framebuffer_mod.Framebuffer, hud_font: ?*const text_mod.Font) void {
        // Left MFD: 3D Radar scope centered inside the left Tarsus MFD screen
        const rad_cx: i32 = 114;
        const rad_cy: i32 = 144;
        const rad_r: i32 = 15;
        drawCircleOutline(fb, rad_cx, rad_cy, rad_r, self.col_green);
        fb.fillRect(@intCast(rad_cx - 1), @intCast(rad_cy), 3, 1, self.col_dim);
        fb.fillRect(@intCast(rad_cx), @intCast(rad_cy - 1), 1, 3, self.col_dim);

        // Plot Achilles base blip on radar relative to ship heading
        const base_cam = self.worldToCamera(self.base_pos.sub(self.flight.position));
        const rx = std.math.clamp(base_cam.x / 1000.0, -0.85, 0.85);
        const ry = std.math.clamp(-base_cam.z / 1000.0, -0.85, 0.85);
        const blip_x: i32 = rad_cx + @as(i32, @intFromFloat(rx * @as(f32, @floatFromInt(rad_r))));
        const blip_y: i32 = rad_cy + @as(i32, @intFromFloat(ry * @as(f32, @floatFromInt(rad_r))));
        if (blip_x >= 1 and blip_x < 319 and blip_y >= 1 and blip_y < 199) {
            fb.fillRect(@intCast(blip_x - 1), @intCast(blip_y - 1), 3, 3, self.col_yellow);
        }

        // Right MFD: System/Target/Shield status & speed readout
        if (hud_font) |font| {
            var line: [40]u8 = undefined;
            const set_kps: u32 = @intFromFloat(self.flight.stats.max_speed * self.flight.throttle);
            const cur_kps: u32 = @intFromFloat(self.flight.speed());
            const dist: u32 = @intFromFloat(self.base_pos.sub(self.flight.position).length());

            // Upper-left CRT (Tarsus monitor interior x=34..116, y=10..70)
            const sys_str = self.system_name[0..self.system_name_len];
            _ = font.drawTextColored(fb, 38, 14, sys_str, self.col_cyan);
            const tgt_str = std.fmt.bufPrint(&line, "TGT: {s}", .{self.base_name[0..self.base_name_len]}) catch "";
            _ = font.drawTextColored(fb, 38, 24, tgt_str, self.col_green);
            const dst_str = std.fmt.bufPrint(&line, "RNG: {d}", .{dist}) catch "";
            _ = font.drawTextColored(fb, 38, 34, dst_str, self.col_yellow);
            if (self.flight.afterburner_active) {
                _ = font.drawTextColored(fb, 38, 46, "AFTERBURNER", self.col_orange);
            }
            _ = font.drawTextColored(fb, 38, 58, "L: LAND", self.col_gray);

            // Right MFD speed & shield readout (x=172..222, y=132..166)
            const set_str = std.fmt.bufPrint(&line, "SET {d}", .{set_kps}) catch "";
            _ = font.drawTextColored(fb, 174, 134, set_str, self.col_cyan);
            const kps_str = std.fmt.bufPrint(&line, "KPS {d}", .{cur_kps}) catch "";
            _ = font.drawTextColored(fb, 174, 144, kps_str, self.col_green);
            _ = font.drawTextColored(fb, 174, 156, "SHLD 100%", self.col_green);
        }
    }
};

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
}

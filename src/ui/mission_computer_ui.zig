//! Concourse Mission Computer UI screen for Wing Commander: Privateer.
//!
//! Renders the authentic "First Sector Mission Machine" (OPTIONS.IFF Entry 58):
//!   - Background: OPTSHPS.PAK[2] with OPTPALS.PAK[2]
//!   - Top animated status lights: OPTSHPS.PAK[191] at (52, 2)
//!   - Mission briefings parsed from MISNTEXT.IFF (FORM:MISN) with token expansion
//!     ($CL client, $DB destination base, $DS system, $EN enemy, $CG cargo, $NN navs, $PY pay)
//!   - Interactive console controls:
//!       Previous Mission (Left Arrow):  (54, 151)  - (86, 175)
//!       Next Mission (Right Arrow):     (92, 151)  - (123, 175)
//!       Accept Mission ("Accept"):      (131, 151) - (168, 175)
//!       Scan / Refresh (Handprint):     (175, 149) - (271, 177)
//!       Exit (bottom strip):            (0, 179)   - (319, 199)

const std = @import("std");
const iff = @import("../formats/iff.zig");
const pak = @import("../formats/pak.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const options_scene = @import("../game/options_scene.zig");
const save_game = @import("../persistence/save_game.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const MISNTEXT_IFF = "MISNTEXT.IFF";
pub const BG_RESOURCE_ID: usize = 2;
pub const LIGHTS_RESOURCE_ID: usize = 191;
pub const PALETTE_ID: usize = 2;
pub const MAX_ACTIVE_MISSIONS: usize = 4;
pub const MAX_OFFERED_MISSIONS: usize = 6;

/// Authentic 1993 Guild membership entry fees (verified from MRCHGLD2/MERCGLD2.PFC).
pub const MERCHANTS_GUILD_FEE: i32 = 1000;
pub const MERCENARIES_GUILD_FEE: i32 = 5000;
/// Persistent `SaveGameData.plot_flags` indices storing Guild memberships.
pub const FLAG_MERCHANTS_GUILD: usize = 4;
pub const FLAG_MERCENARIES_GUILD: usize = 5;
const MIN_GUILD_FLAG_COUNT: u8 = 6;

pub const GuildKind = enum {
    none,
    merchants,
    mercenaries,

    pub fn fee(self: GuildKind) i32 {
        return switch (self) {
            .merchants => MERCHANTS_GUILD_FEE,
            .mercenaries => MERCENARIES_GUILD_FEE,
            .none => 0,
        };
    }

    pub fn displayName(self: GuildKind) []const u8 {
        return switch (self) {
            .merchants => "Merchants' Guild",
            .mercenaries => "Mercenaries' Guild",
            .none => "Mission Computer",
        };
    }

    pub fn isMember(self: GuildKind, save: *const save_game.SaveGameData) bool {
        return switch (self) {
            .merchants => save.plot_flags[FLAG_MERCHANTS_GUILD] != 0,
            .mercenaries => save.plot_flags[FLAG_MERCENARIES_GUILD] != 0,
            .none => true,
        };
    }

    pub fn setMember(self: GuildKind, save: *save_game.SaveGameData) void {
        if (self == .none) return;
        if (save.plot_flag_count < MIN_GUILD_FLAG_COUNT) {
            save.plot_flag_count = MIN_GUILD_FLAG_COUNT;
        }
        switch (self) {
            .merchants => save.plot_flags[FLAG_MERCHANTS_GUILD] = 1,
            .mercenaries => save.plot_flags[FLAG_MERCENARIES_GUILD] = 1,
            .none => {},
        }
    }
};

pub const ActionResult = enum {
    none,
    exit,
};

pub const MissionKind = enum(u8) {
    patrol = 0,
    cargo = 1,
    attack = 2,
    bounty = 3,
};

pub const MissionOffer = struct {
    title: [32]u8 = @splat(0),
    title_len: usize = 0,
    briefing: [256]u8 = @splat(0),
    briefing_len: usize = 0,
    reward: i32 = 1500,
    accepted: bool = false,
    /// True when this mission belongs to the main storyline (Original S0-S7 or RF S8-S14).
    is_plot: bool = false,

    // Live objective tracking metadata
    kind: MissionKind = .patrol,
    target_system: [24]u8 = @splat(0),
    target_system_len: usize = 0,
    target_base: [24]u8 = @splat(0),
    target_base_len: usize = 0,
    target_enemy: [16]u8 = @splat(0),
    target_enemy_len: usize = 0,
    required_count: u8 = 2,
    progress: u8 = 0,
    /// Bitmask of nav point numbers already visited for patrol missions.
    visited_nav_mask: u16 = 0,
    completed: bool = false,

    pub fn titleSlice(self: *const MissionOffer) []const u8 {
        return self.title[0..self.title_len];
    }

    pub fn briefingSlice(self: *const MissionOffer) []const u8 {
        return self.briefing[0..self.briefing_len];
    }

    pub fn targetSystemSlice(self: *const MissionOffer) []const u8 {
        return self.target_system[0..self.target_system_len];
    }

    pub fn targetBaseSlice(self: *const MissionOffer) []const u8 {
        return self.target_base[0..self.target_base_len];
    }

    pub fn targetEnemySlice(self: *const MissionOffer) []const u8 {
        return self.target_enemy[0..self.target_enemy_len];
    }

    /// Record a hostile kill in `system_name` (advances `.attack` and `.bounty` missions).
    /// Returns true if newly completed.
    pub fn recordHostileKill(self: *MissionOffer, system_name: []const u8) bool {
        if (self.completed) return false;
        if (self.kind != .attack and self.kind != .bounty) return false;
        const tgt = self.targetSystemSlice();
        if (tgt.len > 0 and system_name.len > 0 and !std.ascii.eqlIgnoreCase(tgt, system_name)) return false;
        self.progress +|= 1;
        if (self.progress >= @max(@as(u8, 1), self.required_count)) {
            self.completed = true;
            return true;
        }
        return false;
    }

    /// Record arriving at a nav point (advances `.patrol` missions). Returns true if newly completed.
    pub fn recordNavVisit(self: *MissionOffer, system_name: []const u8, nav_num: u8) bool {
        if (self.completed or self.kind != .patrol) return false;
        const tgt = self.targetSystemSlice();
        if (tgt.len > 0 and !std.ascii.eqlIgnoreCase(tgt, system_name)) return false;
        const bit: u16 = if (nav_num < 16) (@as(u16, 1) << @intCast(nav_num)) else 0;
        if (bit != 0 and (self.visited_nav_mask & bit) != 0) return false;
        self.visited_nav_mask |= bit;
        self.progress +|= 1;
        if (self.progress >= @max(@as(u8, 1), self.required_count)) {
            self.completed = true;
            return true;
        }
        return false;
    }

    /// Record docking at a base (completes `.cargo` delivery missions). Returns true if newly completed.
    pub fn recordBaseLanding(self: *MissionOffer, base_name: []const u8) bool {
        if (self.completed or self.kind != .cargo) return false;
        const tgt = self.targetBaseSlice();
        if (tgt.len > 0 and !std.ascii.eqlIgnoreCase(tgt, base_name)) return false;
        self.progress = self.required_count;
        self.completed = true;
        return true;
    }
};

pub const MissionComputerUI = struct {
    offers: [MAX_OFFERED_MISSIONS]MissionOffer = undefined,
    offer_count: usize = 0,
    selected_idx: usize = 0,
    active_missions: [MAX_ACTIVE_MISSIONS]MissionOffer = undefined,
    active_count: usize = 0,
    status_msg: [48]u8 = @splat(0),
    status_len: usize = 0,
    status_timer: u32 = 0,
    anim_frame: usize = 0,
    anim_accum: u32 = 0,
    guild: GuildKind = .none,
    guild_locked: bool = false,

    // Visual assets (owned)
    bg: ?sprite_mod.Sprite = null,
    lights_frames: []sprite_mod.Sprite = &.{},
    palette: ?pal.Palette = null,
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        misntext_data: ?[]const u8,
        optshps_pak: *const pak.PakFile,
        optpals_pak: *const pak.PakFile,
        active: []const MissionOffer,
        seed: u64,
    ) !MissionComputerUI {
        return initForGuild(allocator, misntext_data, optshps_pak, optpals_pak, active, seed, .none, true);
    }

    pub fn initForGuild(
        allocator: std.mem.Allocator,
        misntext_data: ?[]const u8,
        optshps_pak: *const pak.PakFile,
        optpals_pak: *const pak.PakFile,
        active: []const MissionOffer,
        seed: u64,
        guild: GuildKind,
        is_member: bool,
    ) !MissionComputerUI {
        var bg: ?sprite_mod.Sprite = null;
        if (optshps_pak.getResource(BG_RESOURCE_ID)) |res| {
            if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                var pack = pack_val;
                defer pack.deinit();
                bg = pack.decodeSprite(allocator, 0) catch null;
            } else |_| {}
        } else |_| {}
        errdefer if (bg) |*s| s.deinit();

        var lights: std.ArrayListUnmanaged(sprite_mod.Sprite) = .empty;
        errdefer {
            for (lights.items) |*s| s.deinit();
            lights.deinit(allocator);
        }
        if (optshps_pak.getResource(LIGHTS_RESOURCE_ID)) |res| {
            if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                var pack = pack_val;
                defer pack.deinit();
                for (0..pack.spriteCount()) |fi| {
                    if (pack.decodeSprite(allocator, fi)) |spr| {
                        lights.append(allocator, spr) catch {
                            var s = spr;
                            s.deinit();
                        };
                    } else |_| {}
                }
            } else |_| {}
        } else |_| {}

        var palette: ?pal.Palette = null;
        if (optpals_pak.getResource(PALETTE_ID)) |pal_res| {
            if (pal_res.len == pal.PAL_FILE_SIZE) {
                palette = pal.parse(pal_res) catch null;
            }
        } else |_| {}

        var ui = MissionComputerUI{
            .bg = bg,
            .lights_frames = lights.toOwnedSlice(allocator) catch &.{},
            .palette = palette,
            .guild = guild,
            .guild_locked = (guild != .none and !is_member),
            .allocator = allocator,
        };
        const n_active = @min(active.len, MAX_ACTIVE_MISSIONS);
        for (0..n_active) |i| {
            ui.active_missions[i] = active[i];
            ui.active_missions[i].accepted = true;
        }
        ui.active_count = n_active;
        ui.populateOffers(misntext_data, seed);
        if (ui.guild_locked) {
            ui.setStatus(if (guild == .merchants)
                "Members only! Join Guild (1000 cr)"
            else
                "Members only! Join Guild (5000 cr)");
        }
        return ui;
    }

    pub fn activeMissions(self: *const MissionComputerUI) []const MissionOffer {
        return self.active_missions[0..self.active_count];
    }

    pub fn deinit(self: *MissionComputerUI) void {
        if (self.bg) |*s| s.deinit();
        for (self.lights_frames) |*s| s.deinit();
        if (self.lights_frames.len > 0) self.allocator.free(self.lights_frames);
    }

    fn setStatus(self: *MissionComputerUI, msg: []const u8) void {
        const n = @min(msg.len, self.status_msg.len);
        @memcpy(self.status_msg[0..n], msg[0..n]);
        self.status_len = n;
        self.status_timer = 150;
    }

    pub fn statusText(self: *const MissionComputerUI) []const u8 {
        return self.status_msg[0..self.status_len];
    }

    /// Generate offered missions from MISNTEXT.IFF templates (with safe fallback),
    /// preserving any already-accepted active missions at the front of the list.
    pub fn populateOffers(self: *MissionComputerUI, misntext_data: ?[]const u8, seed: u64) void {
        const preserved = @min(self.active_count, MAX_ACTIVE_MISSIONS);
        for (0..preserved) |i| {
            self.offers[i] = self.active_missions[i];
            self.offers[i].accepted = true;
        }
        self.offer_count = preserved;
        self.selected_idx = 0;

        const Spec = struct { form: [4]u8, kind: MissionKind, title: []const u8, reward_base: i32 };
        const standard_specs = [_]Spec{
            .{ .form = "PTRL".*, .kind = .patrol, .title = "PATROL MISSION", .reward_base = 1200 },
            .{ .form = "CRGO".*, .kind = .cargo, .title = "CARGO MISSION", .reward_base = 1800 },
            .{ .form = "ATAK".*, .kind = .attack, .title = "ATTACK MISSION", .reward_base = 2500 },
            .{ .form = "BNTY".*, .kind = .bounty, .title = "BOUNTY MISSION", .reward_base = 3200 },
        };
        const merchant_specs = [_]Spec{
            .{ .form = "CRGO".*, .kind = .cargo, .title = "MERCH GUILD CARGO", .reward_base = 4200 },
            .{ .form = "CRGO".*, .kind = .cargo, .title = "MERCH BULK HAUL", .reward_base = 5400 },
            .{ .form = "PTRL".*, .kind = .patrol, .title = "MERCH LANE ESCORT", .reward_base = 4000 },
            .{ .form = "BNTY".*, .kind = .bounty, .title = "MERCH RAIDER BOUNTY", .reward_base = 6000 },
        };
        const merc_specs = [_]Spec{
            .{ .form = "ATAK".*, .kind = .attack, .title = "MERC GUILD STRIKE", .reward_base = 6500 },
            .{ .form = "BNTY".*, .kind = .bounty, .title = "MERC HIGH BOUNTY", .reward_base = 8000 },
            .{ .form = "ATAK".*, .kind = .attack, .title = "MERC SEARCH & DESTROY", .reward_base = 7500 },
            .{ .form = "PTRL".*, .kind = .patrol, .title = "MERC RECON PATROL", .reward_base = 5200 },
        };
        const specs: []const Spec = switch (self.guild) {
            .merchants => &merchant_specs,
            .mercenaries => &merc_specs,
            .none => &standard_specs,
        };

        var root_opt: ?iff.Chunk = if (misntext_data) |md| iff.parseFile(self.allocator, md) catch null else null;
        defer if (root_opt) |*r| r.deinit();

        const Destination = struct { system: []const u8, base: []const u8 };
        const clients = [_][]const u8{ "Troy Mining Corp", "The Merchants Guild", "Gemini Militia", "Confed Navy" };
        const destinations = [_]Destination{
            .{ .system = "Troy", .base = "Helen" },
            .{ .system = "Regallis", .base = "Kronecker" },
            .{ .system = "Palan", .base = "Basra" },
            .{ .system = "New Detroit", .base = "New Detroit" },
        };
        const enemies = [_][]const u8{ "pirate", "retro", "Kilrathi" };
        const cargos = [_][]const u8{ "Grain", "Iron", "Tungsten", "Mining Equip." };

        var rng: u64 = seed ^ 0x9E37_79B9_7F4A_7C15;
        for (specs, 0..) |sp, i| {
            if (self.offer_count >= MAX_OFFERED_MISSIONS) break;
            rng = rng *% 6364136223846793005 +% 1442695040888963407;
            const pick: usize = @intCast((rng >> 32) & 0xFFFF);

            const reward: i32 = sp.reward_base + @as(i32, @intCast((pick % 8) * 250));
            const raw_tpl = findMissionCopy(root_opt, sp.form, pick) orelse switch (i) {
                0 => "Patrol $NN nav points in the $DS system. Watch for $EN raiders. Pays $PY credits.",
                1 => "$CL seeks pilot to deliver $CG to $DB in the $DS system. Pays $PY credits.",
                2 => "Clear $EN ships from Nav $DN in the $DS system. Pays $PY credits.",
                else => "$CL offers $PY credits for the elimination of a rogue $EN in the $DS system.",
            };

            const dest = destinations[(pick + i) % destinations.len];
            const tgt_sys = dest.system;
            const tgt_base = dest.base;
            const tgt_enemy = enemies[((pick / destinations.len) + i) % enemies.len];
            const nav_count: u8 = @intCast(2 + (pick % 3));
            const req_count: u8 = switch (sp.kind) {
                .patrol => nav_count,
                .cargo => 1,
                .attack => 2,
                .bounty => 1,
            };

            var offer = MissionOffer{
                .reward = reward,
                .kind = sp.kind,
                .required_count = req_count,
            };
            const tlen = @min(sp.title.len, offer.title.len);
            @memcpy(offer.title[0..tlen], sp.title[0..tlen]);
            offer.title_len = tlen;
            const slen = @min(tgt_sys.len, offer.target_system.len);
            @memcpy(offer.target_system[0..slen], tgt_sys[0..slen]);
            offer.target_system_len = slen;
            const blen = @min(tgt_base.len, offer.target_base.len);
            @memcpy(offer.target_base[0..blen], tgt_base[0..blen]);
            offer.target_base_len = blen;
            const elen = @min(tgt_enemy.len, offer.target_enemy.len);
            @memcpy(offer.target_enemy[0..elen], tgt_enemy[0..elen]);
            offer.target_enemy_len = elen;

            var pay_buf: [16]u8 = undefined;
            const pay_str = std.fmt.bufPrint(&pay_buf, "{d}", .{reward}) catch "2000";
            var nav_buf: [8]u8 = undefined;
            const nav_str = std.fmt.bufPrint(&nav_buf, "{d}", .{nav_count}) catch "3";

            offer.briefing_len = expandTokens(
                raw_tpl,
                &offer.briefing,
                clients[(pick + i) % clients.len],
                tgt_base,
                tgt_sys,
                tgt_enemy,
                cargos[(pick + i) % cargos.len],
                nav_str,
                pay_str,
            );
            self.offers[self.offer_count] = offer;
            self.offer_count += 1;
        }
    }

    pub fn acceptSelected(self: *MissionComputerUI) bool {
        if (self.guild_locked) {
            self.setStatus(if (self.guild == .merchants)
                "Members only! Talk to Guild Master."
            else
                "Members only! Talk to Receptionist.");
            return false;
        }
        if (self.offer_count == 0) {
            self.setStatus("No missions available");
            return false;
        }
        if (self.active_count >= MAX_ACTIVE_MISSIONS) {
            self.setStatus("Mission computer full (max 4)");
            return false;
        }
        if (self.offers[self.selected_idx].accepted) {
            self.setStatus("Already accepted");
            return false;
        }
        self.offers[self.selected_idx].accepted = true;
        self.active_missions[self.active_count] = self.offers[self.selected_idx];
        self.active_count += 1;
        self.setStatus("Mission accepted. Thank you.");
        return true;
    }

    pub fn hoverLabel(self: *const MissionComputerUI, mx: i16, my: i16) []const u8 {
        _ = self;
        if (my >= 179 and my <= 199) return "Exit";
        if (mx >= 54 and mx <= 86 and my >= 151 and my <= 175) return "Previous Mission";
        if (mx >= 92 and mx <= 123 and my >= 151 and my <= 175) return "Next Mission";
        if (mx >= 131 and mx <= 168 and my >= 151 and my <= 175) return "Accept Mission";
        if (mx >= 175 and mx <= 271 and my >= 149 and my <= 177) return "Activate Computer";
        return "";
    }

    pub fn handleKey(self: *MissionComputerUI, key: u32) ActionResult {
        if (key == sdl_raw.SDLK_ESCAPE) return .exit;
        if (self.offer_count == 0) return .none;

        if (key == sdl_raw.SDLK_LEFT or key == sdl_raw.SDLK_UP) {
            self.selected_idx = if (self.selected_idx == 0) self.offer_count - 1 else self.selected_idx - 1;
        } else if (key == sdl_raw.SDLK_RIGHT or key == sdl_raw.SDLK_DOWN) {
            self.selected_idx = (self.selected_idx + 1) % self.offer_count;
        } else if (key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER or key == sdl_raw.SDLK_SPACE or key == sdl_raw.SDLK_A) {
            _ = self.acceptSelected();
        }
        return .none;
    }

    pub fn handleClick(self: *MissionComputerUI, mx: i16, my: i16, misntext_data: ?[]const u8, seed: u64) ActionResult {
        if (my >= 179 and my <= 199) return .exit;
        if (self.offer_count > 0) {
            if (mx >= 54 and mx <= 86 and my >= 151 and my <= 175) {
                self.selected_idx = if (self.selected_idx == 0) self.offer_count - 1 else self.selected_idx - 1;
                return .none;
            }
            if (mx >= 92 and mx <= 123 and my >= 151 and my <= 175) {
                self.selected_idx = (self.selected_idx + 1) % self.offer_count;
                return .none;
            }
            if (mx >= 131 and mx <= 168 and my >= 151 and my <= 175) {
                _ = self.acceptSelected();
                return .none;
            }
        }
        if (mx >= 175 and mx <= 271 and my >= 149 and my <= 177) {
            self.populateOffers(misntext_data, seed);
            self.setStatus("Scanning Gemini Sector...");
            return .none;
        }
        return .none;
    }

    pub fn tick(self: *MissionComputerUI) void {
        if (self.status_timer > 0) {
            self.status_timer -= 1;
            if (self.status_timer == 0) self.status_len = 0;
        }
        if (self.lights_frames.len > 1) {
            self.anim_accum += 1;
            if (self.anim_accum >= 6) {
                self.anim_accum = 0;
                self.anim_frame = (self.anim_frame + 1) % self.lights_frames.len;
            }
        }
    }

    pub fn render(
        self: *const MissionComputerUI,
        fb: *framebuffer_mod.Framebuffer,
        palette: *const pal.Palette,
        small_font: ?*const text_mod.Font,
        opt_font: ?*const text_mod.Font,
        cursor: ?sprite_mod.Sprite,
        mx: i16,
        my: i16,
    ) void {
        fb.clear(0);
        if (self.bg) |bg| fb.blitSprite(bg, 0, 0);
        if (self.lights_frames.len > 0) {
            fb.blitSprite(self.lights_frames[self.anim_frame], 52, 2);
        }

        // Render mission briefing inside the glowing green scanline CRT (58, 32)-(208, 128)
        const ink_dark = options_scene.findDarkestColor(palette);
        const ink_accent = findDarkGreen(palette);

        if (small_font) |font| {
            var hdr_buf: [48]u8 = undefined;
            const hdr = std.fmt.bufPrint(
                &hdr_buf,
                "Mission {d} of {d}   Active: {d}",
                .{ if (self.offer_count > 0) self.selected_idx + 1 else 0, self.offer_count, self.active_count },
            ) catch "";
            _ = font.drawTextColored(fb, 58, 33, hdr, ink_dark);
            fb.fillRect(58, 41, 150, 1, ink_dark);

            if (self.offer_count > 0) {
                const offer = &self.offers[self.selected_idx];
                _ = font.drawTextColored(fb, 58, 46, offer.titleSlice(), ink_dark);

                const pay_str = std.fmt.bufPrint(&hdr_buf, "Reward: {d} credits{s}", .{
                    offer.reward,
                    if (offer.accepted) " [ACCEPTED]" else "",
                }) catch "";
                _ = font.drawTextColored(fb, 58, 55, pay_str, ink_accent);

                drawWrapped(fb, font, 58, 67, 150, 126, offer.briefingSlice(), ink_dark);
            } else {
                _ = font.drawTextColored(fb, 58, 60, "No missions currently available.", ink_dark);
            }
        }

        // Status banner or hover label at bottom
        if (self.status_len > 0) {
            if (opt_font) |font| {
                options_scene.renderHoverLabel(fb, font, palette, self.statusText());
            }
        } else {
            const lbl = self.hoverLabel(mx, my);
            if (lbl.len > 0) {
                if (opt_font) |font| {
                    options_scene.renderHoverLabel(fb, font, palette, lbl);
                }
            }
        }

        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (cursor) |c| {
                options_scene.renderCrosshair(fb, c, palette, mx, my);
            }
        }
    }
};

fn findMissionCopy(root_opt: ?iff.Chunk, form_tag: [4]u8, pick: usize) ?[]const u8 {
    const root = root_opt orelse return null;
    for (root.children) |child| {
        if (!child.isContainer()) continue;
        const ft = child.form_type orelse continue;
        if (!std.mem.eql(u8, &ft, &form_tag)) continue;

        var copy_count: usize = 0;
        for (child.children) |sc| {
            if (!sc.isContainer() and std.mem.eql(u8, &sc.tag, "COPY")) copy_count += 1;
        }
        if (copy_count == 0) return null;
        const target = pick % copy_count;
        var seen: usize = 0;
        for (child.children) |sc| {
            if (!sc.isContainer() and std.mem.eql(u8, &sc.tag, "COPY")) {
                if (seen == target) {
                    const end = std.mem.indexOfScalar(u8, sc.data, 0) orelse sc.data.len;
                    return sc.data[0..end];
                }
                seen += 1;
            }
        }
    }
    return null;
}

fn expandTokens(
    tpl: []const u8,
    out: []u8,
    client: []const u8,
    base: []const u8,
    system: []const u8,
    enemy: []const u8,
    cargo: []const u8,
    navs: []const u8,
    pay: []const u8,
) usize {
    var w: usize = 0;
    var i: usize = 0;
    while (i < tpl.len and w < out.len) {
        if (tpl[i] == '$' and i + 2 < tpl.len) {
            const code = tpl[i + 1 .. i + 3];
            const rep: ?[]const u8 = if (std.mem.eql(u8, code, "CL"))
                client
            else if (std.mem.eql(u8, code, "DB"))
                base
            else if (std.mem.eql(u8, code, "DS") or std.mem.eql(u8, code, "DO"))
                system
            else if (std.mem.eql(u8, code, "EN"))
                enemy
            else if (std.mem.eql(u8, code, "CG"))
                cargo
            else if (std.mem.eql(u8, code, "NN") or std.mem.eql(u8, code, "DN"))
                navs
            else if (std.mem.eql(u8, code, "PY"))
                pay
            else
                null;
            if (rep) |r| {
                const n = @min(r.len, out.len - w);
                @memcpy(out[w .. w + n], r[0..n]);
                w += n;
                i += 3;
                continue;
            }
        }
        const ch = tpl[i];
        out[w] = if (ch == '\r' or ch == '\n') ' ' else ch;
        w += 1;
        i += 1;
    }
    return w;
}

fn drawWrapped(
    fb: *framebuffer_mod.Framebuffer,
    font: *const text_mod.Font,
    x: u16,
    start_y: u16,
    max_w: u16,
    max_y: u16,
    text: []const u8,
    color: u8,
) void {
    const line_step: u16 = @max(font.line_height, 5) + 2;
    var y = start_y;
    var pos: usize = 0;
    while (pos < text.len and y + font.line_height <= max_y) {
        while (pos < text.len and text[pos] == ' ') pos += 1;
        if (pos >= text.len) break;

        var end = pos;
        var last_fit = pos;
        while (end < text.len) {
            var word_end = end;
            while (word_end < text.len and text[word_end] != ' ') word_end += 1;
            const candidate = text[pos..word_end];
            if (font.measureText(candidate) <= max_w) {
                last_fit = word_end;
                end = if (word_end < text.len) word_end + 1 else word_end;
            } else {
                if (last_fit == pos) {
                    // Single word longer than line — force-fit characters
                    var cend = pos + 1;
                    while (cend < word_end and font.measureText(text[pos..cend]) <= max_w) cend += 1;
                    last_fit = @max(pos + 1, cend - 1);
                }
                break;
            }
        }
        _ = font.drawTextColored(fb, x, y, text[pos..last_fit], color);
        pos = last_fit;
        y += line_step;
    }
}

fn findDarkGreen(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 0;
    var best_dist: i32 = std.math.maxInt(i32);
    for (0..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const dr = @as(i32, c.r) - 10;
        const dg = @as(i32, c.g) - 65;
        const db = @as(i32, c.b) - 15;
        const dist = dr * dr + dg * dg + db * db;
        if (dist < best_dist) {
            best_dist = dist;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

// --- Tests ---

test "MissionComputerUI browses, accepts up to max 4, and exits on bottom strip" {
    var ui = MissionComputerUI{
        .allocator = std.testing.allocator,
    };
    defer ui.deinit();

    ui.populateOffers(null, 42);
    try std.testing.expectEqual(@as(usize, 4), ui.offer_count);
    try std.testing.expectEqual(@as(usize, 0), ui.selected_idx);

    // Click right arrow -> mission 1
    try std.testing.expectEqual(ActionResult.none, ui.handleClick(105, 160, null, 42));
    try std.testing.expectEqual(@as(usize, 1), ui.selected_idx);

    // Click Accept -> accepted
    try std.testing.expectEqual(ActionResult.none, ui.handleClick(150, 160, null, 42));
    try std.testing.expectEqual(@as(usize, 1), ui.active_count);
    try std.testing.expect(ui.offers[1].accepted);
    const accepted_reward = ui.offers[1].reward;
    var accepted_title_buf: [32]u8 = undefined;
    const accepted_title_len = ui.offers[1].title_len;
    @memcpy(accepted_title_buf[0..accepted_title_len], ui.offers[1].titleSlice());

    // Click Scan / Refresh (handprint 175..271, 149..177) -> accepted mission stays preserved!
    try std.testing.expectEqual(ActionResult.none, ui.handleClick(220, 160, null, 999));
    try std.testing.expectEqual(@as(usize, 1), ui.active_count);
    try std.testing.expect(ui.offers[0].accepted);
    try std.testing.expectEqual(accepted_reward, ui.offers[0].reward);
    try std.testing.expectEqualStrings(accepted_title_buf[0..accepted_title_len], ui.offers[0].titleSlice());
    try std.testing.expect(ui.offer_count > 1);

    // Click bottom Exit strip -> .exit
    try std.testing.expectEqual(ActionResult.exit, ui.handleClick(160, 190, null, 42));
}

test "MissionOffer tracks patrol nav visits, hostile kills, and cargo base landings" {
    var patrol = MissionOffer{ .kind = .patrol, .required_count = 2 };
    @memcpy(patrol.target_system[0..4], "Troy");
    patrol.target_system_len = 4;
    try std.testing.expect(!patrol.recordNavVisit("Palan", 1)); // wrong system
    try std.testing.expect(!patrol.recordNavVisit("Troy", 1));
    try std.testing.expect(!patrol.recordNavVisit("Troy", 1)); // duplicate nav ignored
    try std.testing.expect(patrol.recordNavVisit("Troy", 2));
    try std.testing.expect(patrol.completed);

    var attack = MissionOffer{ .kind = .attack, .required_count = 2 };
    @memcpy(attack.target_system[0..4], "Troy");
    attack.target_system_len = 4;
    try std.testing.expect(!attack.recordHostileKill("Regallis")); // wrong system
    try std.testing.expect(!attack.recordHostileKill("Troy"));
    try std.testing.expect(attack.recordHostileKill("Troy"));
    try std.testing.expect(attack.completed);

    var cargo = MissionOffer{ .kind = .cargo, .required_count = 1 };
    @memcpy(cargo.target_base[0..5], "Helen");
    cargo.target_base_len = 5;
    try std.testing.expect(!cargo.recordBaseLanding("Achilles")); // wrong base
    try std.testing.expect(cargo.recordBaseLanding("Helen"));
    try std.testing.expect(cargo.completed);
}

test "populateOffers always pairs each target_system with an authentic base in that system" {
    var ui = MissionComputerUI{
        .allocator = std.testing.allocator,
    };
    defer ui.deinit();

    var troy_enemy_mask: u8 = 0;
    for (1..25) |seed| {
        ui.populateOffers(null, seed);
        for (ui.offers[0..ui.offer_count]) |offer| {
            const sys = offer.targetSystemSlice();
            const base = offer.targetBaseSlice();
            const enemy = offer.targetEnemySlice();
            if (std.mem.eql(u8, sys, "Troy")) {
                try std.testing.expectEqualStrings("Helen", base);
                if (std.mem.eql(u8, enemy, "pirate")) troy_enemy_mask |= 1;
                if (std.mem.eql(u8, enemy, "retro")) troy_enemy_mask |= 2;
                if (std.mem.eql(u8, enemy, "Kilrathi")) troy_enemy_mask |= 4;
            } else if (std.mem.eql(u8, sys, "Regallis")) {
                try std.testing.expectEqualStrings("Kronecker", base);
            } else if (std.mem.eql(u8, sys, "Palan")) {
                try std.testing.expectEqualStrings("Basra", base);
            } else if (std.mem.eql(u8, sys, "New Detroit")) {
                try std.testing.expectEqualStrings("New Detroit", base);
            } else {
                return error.UnexpectedTargetSystem;
            }
        }
    }
    // Verify enemy faction selection is independent of destination (multiple factions appear in Troy)
    try std.testing.expect(@popCount(troy_enemy_mask) >= 2);
}

//! Quine 4000 Save/Load & Personal Computer UI for Wing Commander: Privateer.
//!
//! Renders on top of the authentic `LOADSAVE.SHP` sprite 0 (the Quine 4000 PDA)
//! using `PCFONT.SHP` on the green LCD screen (`x=20..180, y=16..167`) and maps
//! all physical PDA keypad buttons (`SAVE`, `LOAD`, `MISSIONS`, `FIN`, `MAN`,
//! D-Pad arrows, and `PWR`).

const std = @import("std");
const framebuffer_mod = @import("../render/framebuffer.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const text_mod = @import("../render/text.zig");
const options_scene = @import("../game/options_scene.zig");
const bases = @import("../game/bases.zig");
const save_slots = @import("../persistence/save_slots.zig");
const tractor_cargo = @import("../combat/tractor_cargo.zig");
const reputation = @import("../economy/reputation.zig");
const mission_computer_ui = @import("mission_computer_ui.zig");
const sdl_raw = @import("../sdl.zig").raw;

/// Active screen displayed on the Quine 4000 green LCD.
pub const Mode = enum {
    load,
    save,
    missions,
    fin,
    man,
};

/// Action emitted by keyboard or mouse interaction.
pub const Action = union(enum) {
    none,
    close,
    save_slot: u8,
    load_slot: u8,
    load_autosave,
    delete_slot: u8,
};

/// Axis-aligned hitbox in 320x200 framebuffer coordinates.
pub const Rect = struct {
    x1: i16,
    y1: i16,
    x2: i16,
    y2: i16,

    pub fn contains(self: Rect, px: i16, py: i16) bool {
        return px >= self.x1 and px <= self.x2 and py >= self.y1 and py <= self.y2;
    }
};

/// Physical button hitboxes on `OPTIONS/LOADSAVE.SHP` sprite 0 (320x200).
pub const BUTTONS = struct {
    pub const save = Rect{ .x1 = 217, .y1 = 57, .x2 = 256, .y2 = 74 };
    pub const load = Rect{ .x1 = 258, .y1 = 57, .x2 = 296, .y2 = 74 };
    pub const missions = Rect{ .x1 = 217, .y1 = 76, .x2 = 296, .y2 = 93 };
    pub const fin = Rect{ .x1 = 217, .y1 = 95, .x2 = 259, .y2 = 114 };
    pub const man = Rect{ .x1 = 261, .y1 = 95, .x2 = 296, .y2 = 114 };
    pub const dpad_up = Rect{ .x1 = 252, .y1 = 120, .x2 = 274, .y2 = 141 };
    pub const dpad_down = Rect{ .x1 = 252, .y1 = 144, .x2 = 274, .y2 = 165 };
    pub const dpad_left = Rect{ .x1 = 226, .y1 = 132, .x2 = 250, .y2 = 152 };
    pub const dpad_right = Rect{ .x1 = 276, .y1 = 132, .x2 = 300, .y2 = 152 };
    pub const pwr = Rect{ .x1 = 224, .y1 = 168, .x2 = 262, .y2 = 186 };
};

/// LCD screen text layout constants (inside x=20..180, y=16..167).
const LCD = struct {
    const x: u16 = 25;
    const width: u16 = 152;
    const header_y: u16 = 21;
    const sub_y: u16 = 31;
    const list_y: u16 = 43;
    const row_h: u16 = 9;
    const status_y: u16 = 152;
    const cell_w: u16 = 7;
    const max_chars: usize = 21;
};

/// Live game data displayed in the FIN, MAN, and MISSIONS views.
pub const RenderContext = struct {
    pilot_name: []const u8 = "",
    pilot_callsign: []const u8 = "",
    edition_name: []const u8 = "Privateer",
    base_name: []const u8 = "Unknown",
    ship_name: []const u8 = "Tarsus",
    credits: i32 = 0,
    cargo: ?*const tractor_cargo.CargoHold = null,
    active_missions: []const mission_computer_ui.MissionOffer = &.{},
    base_registry: ?*const bases.BaseRegistry = null,
    campaign_hint: []const u8 = "",
    standings: [reputation.MAX_FACTIONS]i16 = .{ 25, 25, 0, -50, -75, -50, 0, 0 },
    kills_by_faction: [reputation.FACTION_COUNT]u32 = @splat(0),
    merchants_guild: bool = false,
    mercenaries_guild: bool = false,
};

/// Map a numeric ship ID to its display name.
pub fn shipDisplayName(ship_id: u16) []const u8 {
    return switch (ship_id) {
        0 => "Tarsus",
        1 => "Orion",
        2 => "Centurion",
        3 => "Galaxy",
        else => "Starship",
    };
}

/// Interactive Quine 4000 Save/Load & PDA state (zero heap allocations).
pub const SaveLoadUI = struct {
    mode: Mode,
    /// True when opened during active gameplay; false when opened from Title Screen.
    can_save: bool,
    /// Metadata for manual save slots 0..9.
    slots: [save_slots.MAX_SLOTS]save_slots.SlotMetadata,
    /// Optional metadata for `autosave.sav`.
    autosave: ?save_slots.SlotMetadata,
    /// Selected row index in LOAD/SAVE list (0 = AUTO in LOAD mode when autosave exists).
    selected_row: usize = 0,
    /// Selected mission page index in MISSIONS view.
    mission_idx: usize = 0,
    /// Sub-page in FIN view (`0` = Financial & Guilds, `1` = Faction Standings & Kills).
    fin_page: u8 = 0,
    /// Transient status message shown along the bottom of the LCD.
    status_buf: [32]u8 = @splat(0),
    status_len: usize = 0,
    status_timer: u32 = 0,

    pub fn init(
        initial_mode: Mode,
        can_save: bool,
        slots: [save_slots.MAX_SLOTS]save_slots.SlotMetadata,
        autosave: ?save_slots.SlotMetadata,
    ) SaveLoadUI {
        var ui = SaveLoadUI{
            .mode = if (initial_mode == .save and !can_save) .load else initial_mode,
            .can_save = can_save,
            .slots = slots,
            .autosave = autosave,
            .selected_row = 0,
            .mission_idx = 0,
        };
        if (ui.mode == .load) {
            ui.selectFirstOccupiedLoadRow();
        }
        return ui;
    }

    /// Refresh cached slot metadata after a save or delete.
    pub fn refreshSlots(
        self: *SaveLoadUI,
        slots: [save_slots.MAX_SLOTS]save_slots.SlotMetadata,
        autosave: ?save_slots.SlotMetadata,
    ) void {
        self.slots = slots;
        self.autosave = autosave;
        const count = self.rowCount();
        if (count > 0 and self.selected_row >= count) {
            self.selected_row = count - 1;
        }
    }

    /// Set a temporary status message on the bottom LCD line.
    pub fn setStatus(self: *SaveLoadUI, msg: []const u8) void {
        const len = @min(msg.len, self.status_buf.len);
        @memcpy(self.status_buf[0..len], msg[0..len]);
        self.status_len = len;
        self.status_timer = 180; // ~3 seconds at 60 FPS
    }

    pub fn getStatus(self: *const SaveLoadUI) []const u8 {
        return self.status_buf[0..self.status_len];
    }

    /// Advance per-frame status timer.
    pub fn tick(self: *SaveLoadUI) void {
        if (self.status_timer > 0) {
            self.status_timer -= 1;
            if (self.status_timer == 0) {
                self.status_len = 0;
            }
        }
    }

    /// Total selectable rows in the active list view.
    pub fn rowCount(self: *const SaveLoadUI) usize {
        return switch (self.mode) {
            .save => save_slots.MAX_SLOTS,
            .load => save_slots.MAX_SLOTS + @as(usize, if (self.autosave != null) 1 else 0),
            else => 0,
        };
    }

    fn selectFirstOccupiedLoadRow(self: *SaveLoadUI) void {
        if (self.autosave != null) {
            self.selected_row = 0;
            return;
        }
        for (self.slots, 0..) |s, i| {
            if (s.occupied) {
                self.selected_row = i;
                return;
            }
        }
        self.selected_row = 0;
    }

    fn switchMode(self: *SaveLoadUI, target: Mode) void {
        if (!self.can_save and target != .load) {
            self.setStatus("Start a game first");
            return;
        }
        self.mode = target;
        self.selected_row = 0;
        if (target == .load) {
            self.selectFirstOccupiedLoadRow();
        }
    }

    /// Activate the currently selected row in SAVE or LOAD mode.
    fn activateSelectedRow(self: *SaveLoadUI) Action {
        switch (self.mode) {
            .save => {
                if (!self.can_save) {
                    self.setStatus("Start a game first");
                    return .none;
                }
                if (self.selected_row < save_slots.MAX_SLOTS) {
                    return .{ .save_slot = @intCast(self.selected_row) };
                }
                return .none;
            },
            .load => {
                const has_auto = self.autosave != null;
                if (has_auto and self.selected_row == 0) {
                    return .load_autosave;
                }
                const slot_idx = if (has_auto) self.selected_row - 1 else self.selected_row;
                if (slot_idx < save_slots.MAX_SLOTS) {
                    if (self.slots[slot_idx].occupied) {
                        return .{ .load_slot = @intCast(slot_idx) };
                    }
                    self.setStatus("Slot is empty");
                }
                return .none;
            },
            else => return .none,
        }
    }

    /// Return a manual slot index for the currently selected row, if applicable.
    fn selectedManualSlot(self: *const SaveLoadUI) ?u8 {
        switch (self.mode) {
            .save => {
                if (self.selected_row < save_slots.MAX_SLOTS) return @intCast(self.selected_row);
                return null;
            },
            .load => {
                const has_auto = self.autosave != null;
                if (has_auto and self.selected_row == 0) return null;
                const slot_idx = if (has_auto) self.selected_row - 1 else self.selected_row;
                if (slot_idx < save_slots.MAX_SLOTS) return @intCast(slot_idx);
                return null;
            },
            else => return null,
        }
    }

    /// Handle a key press (SDL keycode).
    pub fn handleKey(self: *SaveLoadUI, key: u32, mission_count: usize) Action {
        if (key == sdl_raw.SDLK_ESCAPE) return .close;

        // Mode hotkeys
        if (key == sdl_raw.SDLK_S) {
            self.switchMode(.save);
            return .none;
        }
        if (key == sdl_raw.SDLK_L) {
            self.switchMode(.load);
            return .none;
        }
        if (key == sdl_raw.SDLK_M) {
            self.switchMode(.missions);
            return .none;
        }
        if (key == sdl_raw.SDLK_F) {
            self.switchMode(.fin);
            return .none;
        }
        if (key == sdl_raw.SDLK_C) {
            self.switchMode(.man);
            return .none;
        }

        // Navigation
        if (key == sdl_raw.SDLK_UP) {
            if (self.mode == .missions) {
                if (mission_count > 0) {
                    self.mission_idx = if (self.mission_idx == 0) mission_count - 1 else self.mission_idx - 1;
                }
            } else if (self.mode == .fin) {
                self.fin_page = 1 - self.fin_page;
            } else {
                const count = self.rowCount();
                if (count > 0) {
                    self.selected_row = if (self.selected_row == 0) count - 1 else self.selected_row - 1;
                }
            }
            return .none;
        }
        if (key == sdl_raw.SDLK_DOWN) {
            if (self.mode == .missions) {
                if (mission_count > 0) {
                    self.mission_idx = (self.mission_idx + 1) % mission_count;
                }
            } else if (self.mode == .fin) {
                self.fin_page = 1 - self.fin_page;
            } else {
                const count = self.rowCount();
                if (count > 0) {
                    self.selected_row = (self.selected_row + 1) % count;
                }
            }
            return .none;
        }
        if (key == sdl_raw.SDLK_LEFT) {
            if (self.mode == .missions and mission_count > 0) {
                self.mission_idx = if (self.mission_idx == 0) mission_count - 1 else self.mission_idx - 1;
            } else if (self.mode == .fin) {
                self.fin_page = 1 - self.fin_page;
            }
            return .none;
        }
        if (key == sdl_raw.SDLK_RIGHT) {
            if (self.mode == .missions and mission_count > 0) {
                self.mission_idx = (self.mission_idx + 1) % mission_count;
            } else if (self.mode == .fin) {
                self.fin_page = 1 - self.fin_page;
            }
            return .none;
        }

        // Direct digit selection (0-9) for manual slots
        if (self.mode == .save or self.mode == .load) {
            const digit: ?u8 = if (key >= sdl_raw.SDLK_0 and key <= sdl_raw.SDLK_9)
                @intCast(key - sdl_raw.SDLK_0)
            else if (key == sdl_raw.SDLK_KP_0)
                0
            else if (key >= sdl_raw.SDLK_KP_1 and key <= sdl_raw.SDLK_KP_9)
                @intCast(key - sdl_raw.SDLK_KP_1 + 1)
            else
                null;
            if (digit) |slot_num| {
                const offset: usize = if (self.mode == .load and self.autosave != null) 1 else 0;
                self.selected_row = offset + slot_num;
                return self.activateSelectedRow();
            }
        }

        // Confirm selection
        if (key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER or key == sdl_raw.SDLK_SPACE) {
            return self.activateSelectedRow();
        }

        // Delete occupied manual slot
        if (key == sdl_raw.SDLK_DELETE or key == sdl_raw.SDLK_BACKSPACE) {
            if (self.selectedManualSlot()) |slot_num| {
                if (self.slots[slot_num].occupied) {
                    return .{ .delete_slot = slot_num };
                }
            }
        }

        return .none;
    }

    /// Handle a mouse click in 320x200 framebuffer coordinates.
    pub fn handleClick(self: *SaveLoadUI, px: i16, py: i16, mission_count: usize) Action {
        if (BUTTONS.pwr.contains(px, py)) return .close;
        if (BUTTONS.save.contains(px, py)) {
            self.switchMode(.save);
            return .none;
        }
        if (BUTTONS.load.contains(px, py)) {
            self.switchMode(.load);
            return .none;
        }
        if (BUTTONS.missions.contains(px, py)) {
            self.switchMode(.missions);
            return .none;
        }
        if (BUTTONS.fin.contains(px, py)) {
            self.switchMode(.fin);
            return .none;
        }
        if (BUTTONS.man.contains(px, py)) {
            self.switchMode(.man);
            return .none;
        }

        // D-pad arrows
        if (BUTTONS.dpad_up.contains(px, py)) {
            return self.handleKey(sdl_raw.SDLK_UP, mission_count);
        }
        if (BUTTONS.dpad_down.contains(px, py)) {
            return self.handleKey(sdl_raw.SDLK_DOWN, mission_count);
        }
        if (BUTTONS.dpad_left.contains(px, py)) {
            return self.handleKey(sdl_raw.SDLK_LEFT, mission_count);
        }
        if (BUTTONS.dpad_right.contains(px, py)) {
            return self.handleKey(sdl_raw.SDLK_RIGHT, mission_count);
        }

        // Clicking directly on a slot row on the green LCD screen
        if (self.mode == .save or self.mode == .load) {
            if (px >= 20 and px <= 180 and py >= @as(i16, LCD.list_y)) {
                const rel_y: usize = @intCast(py - @as(i16, LCD.list_y));
                const row = rel_y / LCD.row_h;
                if (row < self.rowCount()) {
                    self.selected_row = row;
                    return self.activateSelectedRow();
                }
            }
        }

        return .none;
    }

    /// Check whether the mouse cursor is hovering over an interactive PDA control.
    pub fn isHoveringInteractive(self: *const SaveLoadUI, px: i16, py: i16) bool {
        if (BUTTONS.pwr.contains(px, py) or
            BUTTONS.save.contains(px, py) or
            BUTTONS.load.contains(px, py) or
            BUTTONS.missions.contains(px, py) or
            BUTTONS.fin.contains(px, py) or
            BUTTONS.man.contains(px, py) or
            BUTTONS.dpad_up.contains(px, py) or
            BUTTONS.dpad_down.contains(px, py) or
            BUTTONS.dpad_left.contains(px, py) or
            BUTTONS.dpad_right.contains(px, py))
        {
            return true;
        }
        if ((self.mode == .save or self.mode == .load) and
            px >= 20 and px <= 180 and py >= @as(i16, LCD.list_y))
        {
            const row: usize = @intCast(@divTrunc(py - @as(i16, LCD.list_y), @as(i16, LCD.row_h)));
            if (row < self.rowCount()) return true;
        }
        return false;
    }

    /// Render the Quine 4000 Save/Load PDA to the 320x200 framebuffer.
    pub fn render(
        self: *const SaveLoadUI,
        fb: *framebuffer_mod.Framebuffer,
        palette: *const pal.Palette,
        bg: ?sprite_mod.Sprite,
        font: ?*const text_mod.Font,
        cursor: ?sprite_mod.Sprite,
        mx: i16,
        my: i16,
        ctx: RenderContext,
    ) void {
        if (bg) |spr| {
            fb.blitSpriteOpaque(spr, 0, 0);
        } else {
            fb.clear(0);
        }

        const border_idx = findDarkOliveColor(palette);

        if (font) |f| {
            switch (self.mode) {
                .load => self.renderSlotList(fb, f, border_idx, true, ctx.base_registry),
                .save => self.renderSlotList(fb, f, border_idx, false, ctx.base_registry),
                .missions => self.renderMissions(fb, f, ctx.active_missions, ctx.campaign_hint),
                .fin => self.renderFinancial(fb, f, ctx),
                .man => self.renderManifest(fb, f, ctx.cargo),
            }

            // Bottom status / hint bar
            const status = self.getStatus();
            if (status.len > 0) {
                drawTrimmed(f, fb, LCD.x, LCD.status_y, status);
            } else {
                const hint: []const u8 = switch (self.mode) {
                    .load => "Click/Enter:Load Del",
                    .save => "Click/Enter:Save Del",
                    .missions => "Arrows:Next  PWR:Exit",
                    .fin => if (self.fin_page == 0) "Arrows:Standings PWR" else "Arrows:Summary   PWR",
                    .man => "SAVE/LOAD or PWR:Exit",
                };
                drawTrimmed(f, fb, LCD.x, LCD.status_y, hint);
            }
        }

        // Crosshair cursor
        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (cursor) |c| {
                options_scene.renderCrosshair(fb, c, palette, mx, my);
            }
        }
    }

    fn renderSlotList(
        self: *const SaveLoadUI,
        fb: *framebuffer_mod.Framebuffer,
        f: *const text_mod.Font,
        border_idx: u8,
        is_load: bool,
        base_registry: ?*const bases.BaseRegistry,
    ) void {
        drawTrimmed(f, fb, LCD.x, LCD.header_y, if (is_load) "=== LOAD GAME ===" else "=== SAVE GAME ===");
        drawTrimmed(f, fb, LCD.x, LCD.sub_y, if (is_load) "Select saved game:" else "Select slot 0-9:");

        const has_auto = is_load and self.autosave != null;
        const total = self.rowCount();

        for (0..total) |row| {
            const ry: u16 = LCD.list_y + @as(u16, @intCast(row)) * LCD.row_h;
            const is_sel = row == self.selected_row;

            if (is_sel) {
                drawOutlineRect(fb, LCD.x - 2, ry - 1, LCD.width + 2, LCD.row_h, border_idx);
            }

            var line_buf: [48]u8 = undefined;
            const prefix: u8 = if (is_sel) '>' else ' ';

            const line: []const u8 = if (has_auto and row == 0) blk: {
                const auto = self.autosave.?;
                break :blk formatSlotLine(&line_buf, prefix, "A", &auto, base_registry);
            } else blk: {
                const slot_idx = if (has_auto) row - 1 else row;
                const slot_meta = &self.slots[slot_idx];
                var id_buf: [2]u8 = .{ @intCast('0' + slot_idx), 0 };
                break :blk formatSlotLine(&line_buf, prefix, id_buf[0..1], slot_meta, base_registry);
            };

            drawTrimmed(f, fb, LCD.x, ry, line);
        }
    }

    fn renderWrapped(
        f: *const text_mod.Font,
        fb: *framebuffer_mod.Framebuffer,
        start_y: u16,
        desc: []const u8,
    ) u16 {
        var pos: usize = 0;
        var line_y: u16 = start_y;
        while (pos < desc.len and line_y + 8 < LCD.status_y) {
            while (pos < desc.len and (desc[pos] == ' ' or desc[pos] == '\n' or desc[pos] == '\r')) pos += 1;
            if (pos >= desc.len) break;
            const rem = desc.len - pos;
            var take: usize = @min(rem, LCD.max_chars);
            if (pos + take < desc.len) {
                if (std.mem.lastIndexOfScalar(u8, desc[pos .. pos + take], ' ')) |sp| {
                    if (sp > 0) take = sp;
                }
            }
            if (std.mem.indexOfScalar(u8, desc[pos .. pos + take], '\n')) |nl| {
                take = nl;
            }
            drawTrimmed(f, fb, LCD.x, line_y, desc[pos .. pos + take]);
            pos += take;
            line_y += 10;
        }
        return line_y;
    }

    fn renderMissions(
        self: *const SaveLoadUI,
        fb: *framebuffer_mod.Framebuffer,
        f: *const text_mod.Font,
        active_missions: []const mission_computer_ui.MissionOffer,
        campaign_hint: []const u8,
    ) void {
        drawTrimmed(f, fb, LCD.x, LCD.header_y, "=== MISSIONS ===");
        if (active_missions.len == 0) {
            if (campaign_hint.len > 0) {
                drawTrimmed(f, fb, LCD.x, LCD.sub_y, "Campaign Log:");
                const next_y = renderWrapped(f, fb, LCD.list_y + 2, campaign_hint);
                if (next_y + 20 < LCD.status_y) {
                    drawTrimmed(f, fb, LCD.x, next_y + 6, "Or visit a Mission");
                    drawTrimmed(f, fb, LCD.x, next_y + 16, "Computer for work.");
                }
            } else {
                drawTrimmed(f, fb, LCD.x, LCD.list_y + 10, "No active missions.");
                drawTrimmed(f, fb, LCD.x, LCD.list_y + 24, "Visit a base Mission");
                drawTrimmed(f, fb, LCD.x, LCD.list_y + 34, "Computer to accept");
                drawTrimmed(f, fb, LCD.x, LCD.list_y + 44, "new contracts.");
            }
            return;
        }

        const idx = self.mission_idx % active_missions.len;
        const m = &active_missions[idx];
        var buf: [48]u8 = undefined;

        const hdr = if (m.is_plot)
            std.fmt.bufPrint(&buf, "[PLOT] {d} of {d}", .{ idx + 1, active_missions.len }) catch "[PLOT]"
        else
            std.fmt.bufPrint(&buf, "Contract {d} of {d}", .{ idx + 1, active_missions.len }) catch "Contract";
        drawTrimmed(f, fb, LCD.x, LCD.sub_y, hdr);

        drawTrimmed(f, fb, LCD.x, LCD.list_y + 2, m.titleSlice());

        const pay = if (m.reward > 0)
            std.fmt.bufPrint(&buf, "Pay:{d}cr ({d}/{d})", .{ m.reward, m.progress, @max(@as(u8, 1), m.required_count) }) catch "Pay: -"
        else
            std.fmt.bufPrint(&buf, "Story ({d}/{d})", .{ m.progress, @max(@as(u8, 1), m.required_count) }) catch "Story";
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 14, pay);

        // Word-wrap briefing text cleanly inside the olive LCD
        _ = renderWrapped(f, fb, LCD.list_y + 28, m.briefingSlice());
    }

    fn renderFinancial(
        self: *const SaveLoadUI,
        fb: *framebuffer_mod.Framebuffer,
        f: *const text_mod.Font,
        ctx: RenderContext,
    ) void {
        var buf: [48]u8 = undefined;
        if (self.fin_page == 1) {
            drawTrimmed(f, fb, LCD.x, LCD.header_y, "=== STANDINGS ===");
            var total_kills: u32 = 0;
            for (ctx.kills_by_faction) |k| total_kills += k;
            drawTrimmed(f, fb, LCD.x, LCD.sub_y, std.fmt.bufPrint(&buf, "Kills: {d}", .{total_kills}) catch "");

            const factions = [_]reputation.Faction{ .confed, .militia, .merchant, .pirate, .kilrathi, .retro };
            for (factions, 0..) |fac, i| {
                const st = ctx.standings[@intFromEnum(fac)];
                const ry: u16 = LCD.list_y + 2 + @as(u16, @intCast(i)) * 12;
                const line = std.fmt.bufPrint(&buf, "{s}: {d} {s}", .{
                    reputation.factionName(fac)[0..@min(reputation.factionName(fac).len, 6)],
                    st,
                    reputation.standingLabel(st),
                }) catch "";
                drawTrimmed(f, fb, LCD.x, ry, line);
            }
            return;
        }

        drawTrimmed(f, fb, LCD.x, LCD.header_y, "=== FINANCIAL ===");
        drawTrimmed(f, fb, LCD.x, LCD.sub_y, ctx.edition_name);

        const name_str = if (ctx.pilot_name.len > 0) ctx.pilot_name else "Unregistered";
        const cs_str = if (ctx.pilot_callsign.len > 0) ctx.pilot_callsign else "---";

        drawTrimmed(f, fb, LCD.x, LCD.list_y + 2, std.fmt.bufPrint(&buf, "Pilot: {s}", .{name_str}) catch "");
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 13, std.fmt.bufPrint(&buf, "Call:  {s}", .{cs_str}) catch "");
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 26, std.fmt.bufPrint(&buf, "Credits: {d}", .{ctx.credits}) catch "");
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 39, std.fmt.bufPrint(&buf, "Ship:  {s}", .{ctx.ship_name}) catch "");
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 52, std.fmt.bufPrint(&buf, "Base:  {s}", .{ctx.base_name}) catch "");
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 65, std.fmt.bufPrint(&buf, "Missions: {d}", .{ctx.active_missions.len}) catch "");
        const guild_str: []const u8 = if (ctx.merchants_guild and ctx.mercenaries_guild)
            "Guild: Merch + Merc"
        else if (ctx.merchants_guild)
            "Guild: Merchants"
        else if (ctx.mercenaries_guild)
            "Guild: Mercenaries"
        else
            "Guild: None";
        drawTrimmed(f, fb, LCD.x, LCD.list_y + 79, guild_str);
    }

    fn renderManifest(
        _: *const SaveLoadUI,
        fb: *framebuffer_mod.Framebuffer,
        f: *const text_mod.Font,
        cargo_opt: ?*const tractor_cargo.CargoHold,
    ) void {
        drawTrimmed(f, fb, LCD.x, LCD.header_y, "=== MANIFEST ===");
        const hold = cargo_opt orelse {
            drawTrimmed(f, fb, LCD.x, LCD.list_y + 10, "No cargo hold.");
            return;
        };

        var buf: [48]u8 = undefined;
        drawTrimmed(f, fb, LCD.x, LCD.sub_y, std.fmt.bufPrint(&buf, "Hold: {d}/{d} tons", .{ hold.used, hold.capacity }) catch "");

        var line_y: u16 = LCD.list_y + 2;
        var shown: usize = 0;
        for (hold.entries) |slot| {
            if (slot) |entry| {
                if (line_y + 8 >= LCD.status_y) break;
                const line = std.fmt.bufPrint(&buf, "Item #{d:0>2}: {d} t", .{ entry.commodity_id, entry.quantity }) catch continue;
                drawTrimmed(f, fb, LCD.x, line_y, line);
                line_y += 10;
                shown += 1;
            }
        }
        if (shown == 0) {
            drawTrimmed(f, fb, LCD.x, LCD.list_y + 12, "Cargo hold is empty.");
        }
    }
};

fn formatSlotLine(
    buf: *[48]u8,
    prefix: u8,
    id_label: []const u8,
    meta: *const save_slots.SlotMetadata,
    base_registry: ?*const bases.BaseRegistry,
) []const u8 {
    if (!meta.occupied) {
        return std.fmt.bufPrint(buf, "{c}{s}: [Empty]", .{ prefix, id_label }) catch "";
    }
    const callsign = meta.getPlayerCallsign();
    const label: []const u8 = if (callsign.len > 0)
        callsign
    else if (base_registry) |reg|
        if (reg.findByIndex(meta.current_base)) |b| b.name else "PILOT"
    else
        "PILOT";

    // Truncate label to 8 chars so credits always fit cleanly in 21 columns
    const short_label = label[0..@min(label.len, 8)];
    return std.fmt.bufPrint(buf, "{c}{s}:{s} {d}cr", .{
        prefix,
        id_label,
        short_label,
        meta.credits,
    }) catch "";
}

fn drawTrimmed(f: *const text_mod.Font, fb: *framebuffer_mod.Framebuffer, x: u16, y: u16, str: []const u8) void {
    const trimmed = str[0..@min(str.len, LCD.max_chars)];
    _ = f.drawTextMonospace(fb, x, y, trimmed, LCD.cell_w, null);
}

fn drawOutlineRect(fb: *framebuffer_mod.Framebuffer, x: u16, y: u16, w: u16, h: u16, color: u8) void {
    if (w < 2 or h < 2) return;
    fb.fillRect(x, y, w, 1, color);
    fb.fillRect(x, y + h - 1, w, 1, color);
    fb.fillRect(x, y, 1, h, color);
    fb.fillRect(x + w - 1, y, 1, h, color);
}

/// Find a dark olive/greenish color in PCMAIN.PAL for the LCD selection frame.
fn findDarkOliveColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 1;
    var best_score: i32 = -1_000_000;
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const lum: i32 = @as(i32, c.r) + @as(i32, c.g) + @as(i32, c.b);
        if (lum < 30 or lum > 220) continue;
        // Prefer olive/green hues with moderate darkness
        const score: i32 = @as(i32, c.g) * 3 - @as(i32, c.b) * 3 - @as(i32, @intCast(@abs(lum - 95)));
        if (score > best_score) {
            best_score = score;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

// ── Tests ────────────────────────────────────────────────────────────

fn emptySlots() [save_slots.MAX_SLOTS]save_slots.SlotMetadata {
    var slots: [save_slots.MAX_SLOTS]save_slots.SlotMetadata = undefined;
    for (0..save_slots.MAX_SLOTS) |i| {
        slots[i] = .{ .slot = @intCast(i) };
    }
    return slots;
}

test "SaveLoadUI forces load mode when opened from title screen (can_save=false)" {
    var ui = SaveLoadUI.init(.save, false, emptySlots(), null);
    try std.testing.expectEqual(Mode.load, ui.mode);

    // Attempting to switch to SAVE from title screen stays in LOAD and sets status
    try std.testing.expectEqual(Action.none, ui.handleClick(235, 65, 0));
    try std.testing.expectEqual(Mode.load, ui.mode);
    try std.testing.expect(ui.getStatus().len > 0);
}

test "SaveLoadUI selects first occupied slot in load mode and loads autosave or manual slot" {
    var slots = emptySlots();
    slots[3].occupied = true;
    slots[3].credits = 25000;

    var ui = SaveLoadUI.init(.load, true, slots, null);
    try std.testing.expectEqual(@as(usize, 3), ui.selected_row);
    try std.testing.expectEqual(Action{ .load_slot = 3 }, ui.handleKey(sdl_raw.SDLK_RETURN, 0));

    // With autosave present, row 0 is AUTO and manual slot 3 shifts to row 4
    const auto_meta = save_slots.SlotMetadata{ .slot = 0xFF, .occupied = true, .credits = 12000 };
    var ui_auto = SaveLoadUI.init(.load, true, slots, auto_meta);
    try std.testing.expectEqual(@as(usize, 0), ui_auto.selected_row);
    try std.testing.expectEqual(Action.load_autosave, ui_auto.handleKey(sdl_raw.SDLK_RETURN, 0));
    try std.testing.expectEqual(Action{ .load_slot = 3 }, ui_auto.handleKey(sdl_raw.SDLK_3, 0));
}

test "SaveLoadUI saves to clicked or digit-selected slot when can_save=true" {
    var ui = SaveLoadUI.init(.save, true, emptySlots(), null);
    try std.testing.expectEqual(Action{ .save_slot = 4 }, ui.handleKey(sdl_raw.SDLK_4, 0));

    // Click row 2 directly on the green LCD
    const click_y: i16 = @intCast(LCD.list_y + 2 * LCD.row_h + 3);
    try std.testing.expectEqual(Action{ .save_slot = 2 }, ui.handleClick(80, click_y, 0));
}

test "SaveLoadUI keypad buttons switch modes and PWR closes" {
    var ui = SaveLoadUI.init(.save, true, emptySlots(), null);

    try std.testing.expectEqual(Action.none, ui.handleClick(275, 65, 0)); // LOAD
    try std.testing.expectEqual(Mode.load, ui.mode);

    try std.testing.expectEqual(Action.none, ui.handleClick(250, 84, 0)); // MISSIONS
    try std.testing.expectEqual(Mode.missions, ui.mode);

    try std.testing.expectEqual(Action.none, ui.handleClick(235, 105, 0)); // FIN
    try std.testing.expectEqual(Mode.fin, ui.mode);

    try std.testing.expectEqual(Action.none, ui.handleClick(275, 105, 0)); // MAN
    try std.testing.expectEqual(Mode.man, ui.mode);

    try std.testing.expectEqual(Action.close, ui.handleClick(240, 176, 0)); // PWR
    try std.testing.expectEqual(Action.close, ui.handleKey(sdl_raw.SDLK_ESCAPE, 0));
}

test "SaveLoadUI Delete key deletes occupied manual slot only" {
    var slots = emptySlots();
    slots[1].occupied = true;
    const auto_meta = save_slots.SlotMetadata{ .slot = 0xFF, .occupied = true };

    var ui = SaveLoadUI.init(.load, true, slots, auto_meta);
    // Row 0 is AUTO — Delete should do nothing
    try std.testing.expectEqual(Action.none, ui.handleKey(sdl_raw.SDLK_DELETE, 0));
    // Move to row 2 (manual slot 1)
    _ = ui.handleKey(sdl_raw.SDLK_DOWN, 0); // row 1 = slot 0 (empty)
    try std.testing.expectEqual(Action.none, ui.handleKey(sdl_raw.SDLK_DELETE, 0));
    _ = ui.handleKey(sdl_raw.SDLK_DOWN, 0); // row 2 = slot 1 (occupied)
    try std.testing.expectEqual(Action{ .delete_slot = 1 }, ui.handleKey(sdl_raw.SDLK_DELETE, 0));
}

test "SaveLoadUI render draws without crashing when bg and font are null" {
    var fb = framebuffer_mod.Framebuffer.create();
    var palette: pal.Palette = undefined;
    @memset(&palette.colors, pal.Color{ .r = 0, .g = 0, .b = 0 });
    palette.colors[10] = .{ .r = 30, .g = 50, .b = 15 };
    palette.header = .{ 0, 0, 0, 0 };

    const ui = SaveLoadUI.init(.load, true, emptySlots(), null);
    ui.render(&fb, &palette, null, null, null, 100, 100, .{});
}

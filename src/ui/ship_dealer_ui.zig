//! Ship Dealer Repair & Upgrade Hangar UI for Wing Commander: Privateer.
//!
//! Renders on top of the authentic Repair & Upgrade Hangar (`OPTSHPS.PAK[23]`
//! with `OPTPALS.PAK[18]`, matching `OPTIONS.IFF` Scene 69) plus the player's
//! parked ship diagram from `OPTIONS/SHIPART.IFF` (`CLNK`/`TUGS`/`FIGH`/`MRCH`)
//! and real item catalog & RLE icons from `OPTIONS/SHIPSTUF.IFF` (`FORM:SHPM`).
//!
//! Also provides authentic ship catalog specs (Tarsus, Orion, Centurion, Galaxy)
//! and trade-in value calculations (`$U1`..`$U4`) for the Ship Dealer Showroom
//! purchase conversations (`BUYTUG.PFC`, `BUYFIGHT.PFC`, `BUYMERCH.PFC`).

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
const tractor_cargo = @import("../combat/tractor_cargo.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const SHIPSTUF_IFF = "SHIPSTUF.IFF";
pub const SHIPART_IFF = "SHIPART.IFF";
pub const BG_RESOURCE_ID: usize = 23;
pub const PALETTE_ID: usize = 18;
pub const CARGO_EXPANSION_ID: u8 = 0x1B;
pub const CARGO_EXPANSION_BONUS: u16 = 25;

/// Playable ship specifications matching 1993 Privateer & `BUY*.PFC` dialogue.
pub const PlayableShip = struct {
    id: u16,
    name: []const u8,
    price: i32,
    trade_in_value: i32,
    base_cargo: u16,
    shipart_tag: [4]u8,
    buy_pfc: []const u8,
    same_pfc: []const u8,
};

pub const PLAYABLE_SHIPS = [_]PlayableShip{
    .{
        .id = 0,
        .name = "Tarsus",
        .price = 50_000,
        .trade_in_value = 25_000,
        .base_cargo = 20,
        .shipart_tag = "CLNK".*,
        .buy_pfc = "BUYTUG",
        .same_pfc = "SAMETUG",
    },
    .{
        .id = 1,
        .name = "Orion",
        .price = 150_000,
        .trade_in_value = 112_500,
        .base_cargo = 35,
        .shipart_tag = "TUGS".*,
        .buy_pfc = "BUYTUG",
        .same_pfc = "SAMETUG",
    },
    .{
        .id = 2,
        .name = "Centurion",
        .price = 200_000,
        .trade_in_value = 150_000,
        .base_cargo = 50,
        .shipart_tag = "FIGH".*,
        .buy_pfc = "BUYFIGHT",
        .same_pfc = "SAMEFGHT",
    },
    .{
        .id = 3,
        .name = "Galaxy",
        .price = 250_000,
        .trade_in_value = 187_500,
        .base_cargo = 150,
        .shipart_tag = "MRCH".*,
        .buy_pfc = "BUYMERCH",
        .same_pfc = "SAMEMRCH",
    },
};

pub fn playableShipById(ship_id: u16) PlayableShip {
    for (PLAYABLE_SHIPS) |s| {
        if (s.id == ship_id) return s;
    }
    return PLAYABLE_SHIPS[0];
}

/// Trade-in quote for upgrading from `current_ship_id` to `target_ship_id`.
pub const ShipTradeQuote = struct {
    target_ship: PlayableShip,
    trade_in_value: i32,
    equipment_value: i32,
    new_ship_price: i32,
    /// Player's credit balance after completing the trade (`< 0` if unaffordable).
    remaining_credits: i32,

    pub fn canAfford(self: ShipTradeQuote) bool {
        return self.remaining_credits >= 0;
    }
};

pub fn computeShipTradeQuote(
    current_ship_id: u16,
    target_ship_id: u16,
    player_credits: i32,
    installed_equipment_value: i32,
) ShipTradeQuote {
    const current = playableShipById(current_ship_id);
    const target = playableShipById(target_ship_id);
    const total_funds: i64 = @as(i64, player_credits) + @as(i64, current.trade_in_value) + @as(i64, installed_equipment_value);
    const rem: i64 = total_funds - @as(i64, target.price);
    return .{
        .target_ship = target,
        .trade_in_value = current.trade_in_value,
        .equipment_value = installed_equipment_value,
        .new_ship_price = target.price,
        .remaining_credits = @intCast(std.math.clamp(rem, std.math.minInt(i32), std.math.maxInt(i32))),
    };
}

/// Upgrade catalog section (Hardware hangar vs Software Booth).
pub const ItemCategory = enum {
    hardware,
    software,
};

/// Single upgrade item parsed from `OPTIONS/SHIPSTUF.IFF` (`FORM:SHPM`).
pub const UpgradeItem = struct {
    id: u8,
    category: ItemCategory,
    name: [32]u8 = @splat(0),
    name_len: usize = 0,
    buy_price: i32 = 0,
    sell_price: i32 = 0,
    icon: ?sprite_mod.Sprite = null,

    pub fn nameSlice(self: *const UpgradeItem) []const u8 {
        return self.name[0..self.name_len];
    }

    pub fn deinit(self: *UpgradeItem) void {
        if (self.icon) |*s| {
            var sp = s.*;
            sp.deinit();
            self.icon = null;
        }
    }
};

/// Parse all undamaged buyable hardware (`FORM:GUNT`) & software (`FORM:SOFT`) items
/// from Origin's `OPTIONS/SHIPSTUF.IFF` (`FORM:SHPM`).
pub fn parseShipStuf(allocator: std.mem.Allocator, data: []const u8) ![]UpgradeItem {
    var root = iff.parseFile(allocator, data) catch return error.InvalidFormat;
    defer root.deinit();

    if (!root.isContainer()) return error.InvalidFormat;
    const rft = root.form_type orelse return error.InvalidFormat;
    if (!std.mem.eql(u8, &rft, "SHPM")) return error.InvalidFormat;

    var items: std.ArrayListUnmanaged(UpgradeItem) = .empty;
    errdefer {
        for (items.items) |*it| it.deinit();
        items.deinit(allocator);
    }

    for (root.children) |child| {
        if (!child.isContainer()) continue;
        const ft = child.form_type orelse continue;
        const category: ItemCategory = if (std.mem.eql(u8, &ft, "GUNT"))
            .hardware
        else if (std.mem.eql(u8, &ft, "SOFT"))
            .software
        else
            continue;

        const info = child.findChild("INFO".*) orelse continue;
        if (info.data.len < 1) continue;
        const item_id = info.data[0];

        // Skip damaged duplicate variants (item_id >= 100 except 0xC7 Maneuvering Jets)
        // and the hidden Steltek gun placeholder (0x09 "???????").
        if ((item_id >= 100 and item_id != 0xC7) or item_id == 0x09) continue;

        const labl = child.findChild("LABL".*) orelse continue;
        const raw_end = std.mem.indexOfScalar(u8, labl.data, 0) orelse labl.data.len;
        const trimmed = std.mem.trimEnd(u8, labl.data[0..raw_end], " ");
        if (trimmed.len == 0) continue;

        const cost = child.findChild("COST".*) orelse continue;
        if (cost.data.len < 8) continue;
        const buy_price = std.mem.readInt(i32, cost.data[0..4], .little);
        const sell_price = std.mem.readInt(i32, cost.data[4..8], .little);

        var icon: ?sprite_mod.Sprite = null;
        if (child.findChild("SHAP".*)) |shap| {
            if (scene_renderer.parseScenePack(allocator, shap.data)) |pack_val| {
                var pack = pack_val;
                defer pack.deinit();
                if (pack.spriteCount() > 0) {
                    icon = pack.decodeSprite(allocator, 0) catch null;
                }
            } else |_| {}
        }

        var item = UpgradeItem{
            .id = item_id,
            .category = category,
            .buy_price = buy_price,
            .sell_price = sell_price,
            .icon = icon,
        };
        const nlen = @min(trimmed.len, item.name.len);
        @memcpy(item.name[0..nlen], trimmed[0..nlen]);
        item.name_len = nlen;

        items.append(allocator, item) catch |err| {
            item.deinit();
            return err;
        };
    }

    return items.toOwnedSlice(allocator);
}

/// Compute total resale value (`$U2`) of a player's installed equipment IDs using `SHIPSTUF.IFF`.
pub fn computeEquipmentResaleValue(allocator: std.mem.Allocator, shipstuf_data: ?[]const u8, equipment_ids: []const u16) i32 {
    if (equipment_ids.len == 0) return 0;
    const data = shipstuf_data orelse return @intCast(equipment_ids.len * 1000);
    const items = parseShipStuf(allocator, data) catch return @intCast(equipment_ids.len * 1000);
    defer {
        for (items) |*it| it.deinit();
        allocator.free(items);
    }

    var total: i32 = 0;
    for (equipment_ids) |eq_id| {
        for (items) |it| {
            if (it.id == eq_id) {
                total +|= it.sell_price;
                break;
            }
        }
    }
    return total;
}

/// Decode the player's hangar ship diagram from `OPTIONS/SHIPART.IFF` (`FORM:SHAR`).
pub fn loadShipHangarSprite(allocator: std.mem.Allocator, shipart_data: []const u8, ship_id: u16) ?sprite_mod.Sprite {
    var root = iff.parseFile(allocator, shipart_data) catch return null;
    defer root.deinit();

    const ship = playableShipById(ship_id);
    for (root.children) |child| {
        if (!child.isContainer()) continue;
        const ft = child.form_type orelse continue;
        if (!std.mem.eql(u8, &ft, &ship.shipart_tag)) continue;

        const appr = child.findForm("APPR".*) orelse return null;
        const shap = appr.findChild("SHAP".*) orelse return null;
        var pack = scene_renderer.parseScenePack(allocator, shap.data) catch return null;
        defer pack.deinit();
        if (pack.spriteCount() == 0) return null;
        return pack.decodeSprite(allocator, 0) catch null;
    }
    return null;
}

/// Active tab in the Repair & Upgrade workshop.
pub const Mode = enum {
    buy,
    sell,
    repair,
};

pub const ActionResult = enum {
    none,
    exit,
};

const Rect = struct {
    x1: i16,
    y1: i16,
    x2: i16,
    y2: i16,

    fn contains(self: Rect, px: i16, py: i16) bool {
        return px >= self.x1 and px <= self.x2 and py >= self.y1 and py <= self.y2;
    }
};

/// Interactive hitboxes (320x200 coordinates), aligning with Scene 69's Showroom & Software signs.
pub const UI_RECTS = struct {
    pub const showroom_exit = Rect{ .x1 = 0, .y1 = 44, .x2 = 70, .y2 = 82 };
    pub const software_sign = Rect{ .x1 = 130, .y1 = 34, .x2 = 188, .y2 = 60 };
    pub const tab_buy = Rect{ .x1 = 6, .y1 = 105, .x2 = 46, .y2 = 117 };
    pub const tab_sell = Rect{ .x1 = 49, .y1 = 105, .x2 = 91, .y2 = 117 };
    pub const tab_repair = Rect{ .x1 = 94, .y1 = 105, .x2 = 148, .y2 = 117 };
    pub const tab_category = Rect{ .x1 = 151, .y1 = 105, .x2 = 205, .y2 = 117 };
    pub const btn_exit = Rect{ .x1 = 278, .y1 = 105, .x2 = 314, .y2 = 117 };
    pub const btn_action = Rect{ .x1 = 206, .y1 = 166, .x2 = 310, .y2 = 181 };
    pub const list_area = Rect{ .x1 = 8, .y1 = 120, .x2 = 198, .y2 = 180 };
};

const VISIBLE_ROWS: usize = 6;
const ROW_H: u16 = 10;

/// Interactive Ship Dealer Repair & Upgrade Workshop UI.
pub const ShipDealerUI = struct {
    allocator: std.mem.Allocator,
    items: []UpgradeItem,
    bg: ?sprite_mod.Sprite = null,
    ship_sprite: ?sprite_mod.Sprite = null,
    palette: ?pal.Palette = null,
    ship_id: u16,

    mode: Mode = .buy,
    category: ItemCategory = .hardware,
    selected_idx: usize = 0,
    scroll_offset: usize = 0,

    status_buf: [48]u8 = @splat(0),
    status_len: usize = 0,
    status_timer: u32 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        shipstuf_data: ?[]const u8,
        shipart_data: ?[]const u8,
        optshps_pak: ?*const pak.PakFile,
        optpals_pak: ?*const pak.PakFile,
        ship_id: u16,
    ) !ShipDealerUI {
        var items: []UpgradeItem = &.{};
        if (shipstuf_data) |sd| {
            items = parseShipStuf(allocator, sd) catch &.{};
        }
        errdefer {
            for (items) |*it| it.deinit();
            if (items.len > 0) allocator.free(items);
        }

        var bg: ?sprite_mod.Sprite = null;
        if (optshps_pak) |sp| {
            if (sp.getResource(BG_RESOURCE_ID)) |res| {
                if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                    var pack = pack_val;
                    defer pack.deinit();
                    if (pack.spriteCount() > 0) {
                        bg = pack.decodeSprite(allocator, 0) catch null;
                    }
                } else |_| {}
            } else |_| {}
        }
        errdefer if (bg) |*s| {
            var sp = s.*;
            sp.deinit();
        };

        var ship_sprite: ?sprite_mod.Sprite = null;
        if (shipart_data) |sa| {
            ship_sprite = loadShipHangarSprite(allocator, sa, ship_id);
        }
        errdefer if (ship_sprite) |*s| {
            var sp = s.*;
            sp.deinit();
        };

        var palette: ?pal.Palette = null;
        if (optpals_pak) |pp| {
            if (pp.getResource(PALETTE_ID)) |pal_res| {
                if (pal_res.len >= pal.PAL_FILE_SIZE) {
                    palette = pal.parse(pal_res) catch null;
                }
            } else |_| {}
        }

        return .{
            .allocator = allocator,
            .items = items,
            .bg = bg,
            .ship_sprite = ship_sprite,
            .palette = palette,
            .ship_id = ship_id,
        };
    }

    pub fn deinit(self: *ShipDealerUI) void {
        for (self.items) |*it| it.deinit();
        if (self.items.len > 0) self.allocator.free(self.items);
        if (self.bg) |*s| {
            var sp = s.*;
            sp.deinit();
        }
        if (self.ship_sprite) |*s| {
            var sp = s.*;
            sp.deinit();
        }
    }

    pub fn tick(self: *ShipDealerUI) void {
        if (self.status_timer > 0) {
            self.status_timer -= 1;
            if (self.status_timer == 0) self.status_len = 0;
        }
    }

    pub fn setStatus(self: *ShipDealerUI, msg: []const u8) void {
        const len = @min(msg.len, self.status_buf.len);
        @memcpy(self.status_buf[0..len], msg[0..len]);
        self.status_len = len;
        self.status_timer = 180;
    }

    pub fn getStatus(self: *const ShipDealerUI) []const u8 {
        return self.status_buf[0..self.status_len];
    }

    fn findItemById(self: *const ShipDealerUI, id: u16) ?*const UpgradeItem {
        for (self.items) |*it| {
            if (it.id == id) return it;
        }
        return null;
    }

    /// Count how many items are visible in the current list (BUY category or SELL installed).
    pub fn visibleListCount(self: *const ShipDealerUI, save: *const save_game.SaveGameData) usize {
        return switch (self.mode) {
            .buy => blk: {
                var n: usize = 0;
                for (self.items) |it| {
                    if (it.category == self.category) n += 1;
                }
                break :blk n;
            },
            .sell => @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT),
            .repair => 0,
        };
    }

    /// Resolve a list index (0..visibleListCount-1) to its UpgradeItem pointer.
    fn itemAtListIndex(self: *const ShipDealerUI, list_idx: usize, save: *const save_game.SaveGameData) ?*const UpgradeItem {
        switch (self.mode) {
            .buy => {
                var n: usize = 0;
                for (self.items) |*it| {
                    if (it.category == self.category) {
                        if (n == list_idx) return it;
                        n += 1;
                    }
                }
                return null;
            },
            .sell => {
                const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
                if (list_idx >= count) return null;
                return self.findItemById(save.equipment_ids[list_idx]);
            },
            .repair => return null,
        }
    }

    /// Count how many copies of `item_id` are currently installed on the player's ship.
    pub fn countInstalled(save: *const save_game.SaveGameData, item_id: u8) usize {
        const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
        var n: usize = 0;
        for (save.equipment_ids[0..count]) |eq| {
            if (eq == item_id) n += 1;
        }
        return n;
    }

    fn clampSelection(self: *ShipDealerUI, save: *const save_game.SaveGameData) void {
        const count = self.visibleListCount(save);
        if (count == 0) {
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return;
        }
        if (self.selected_idx >= count) self.selected_idx = count - 1;
        if (self.selected_idx < self.scroll_offset) {
            self.scroll_offset = self.selected_idx;
        } else if (self.selected_idx >= self.scroll_offset + VISIBLE_ROWS) {
            self.scroll_offset = self.selected_idx - VISIBLE_ROWS + 1;
        }
    }

    /// Compute total repair cost based on armor & shield damage.
    pub fn computeRepairCost(save: *const save_game.SaveGameData) i32 {
        var missing: f32 = 0;
        for (0..4) |i| {
            if (save.max_armor[i] > save.armor[i]) missing += save.max_armor[i] - save.armor[i];
            if (save.max_shield[i] > save.shield[i]) missing += (save.max_shield[i] - save.shield[i]) * 0.5;
        }
        if (missing <= 0.01) return 0;
        const cost: i32 = @intFromFloat(@ceil(missing * 5.0));
        return @max(cost, 100);
    }

    /// Execute the active mode's primary action (Buy item, Sell installed item, or Repair ship).
    pub fn executeAction(
        self: *ShipDealerUI,
        credits: *i32,
        cargo: *tractor_cargo.CargoHold,
        save: *save_game.SaveGameData,
    ) void {
        switch (self.mode) {
            .buy => {
                const item = self.itemAtListIndex(self.selected_idx, save) orelse return;
                if (credits.* < item.buy_price) {
                    self.setStatus("Insufficient credits!");
                    return;
                }
                if (save.equipment_count >= save_game.MAX_EQUIPMENT) {
                    self.setStatus("Equipment bays full!");
                    return;
                }
                credits.* -= item.buy_price;
                save.credits = credits.*;
                save.equipment_ids[save.equipment_count] = item.id;
                save.equipment_count += 1;

                if (item.id == CARGO_EXPANSION_ID) {
                    cargo.capacity +|= CARGO_EXPANSION_BONUS;
                    save.cargo_capacity = cargo.capacity;
                }

                var buf: [48]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "Installed {s}!", .{item.nameSlice()}) catch "Installed!";
                self.setStatus(msg);
            },
            .sell => {
                const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
                if (self.selected_idx >= count) return;
                const eq_id = save.equipment_ids[self.selected_idx];
                const item = self.findItemById(eq_id);

                if (eq_id == CARGO_EXPANSION_ID) {
                    if (cargo.capacity < CARGO_EXPANSION_BONUS or cargo.used > cargo.capacity - CARGO_EXPANSION_BONUS) {
                        self.setStatus("Empty cargo before selling!");
                        return;
                    }
                    cargo.capacity -= CARGO_EXPANSION_BONUS;
                    save.cargo_capacity = cargo.capacity;
                }

                const refund: i32 = if (item) |it| it.sell_price else 500;
                credits.* +|= refund;
                save.credits = credits.*;

                // Shift remaining installed items down
                var i = self.selected_idx;
                while (i + 1 < count) : (i += 1) {
                    save.equipment_ids[i] = save.equipment_ids[i + 1];
                }
                save.equipment_ids[count - 1] = 0;
                save.equipment_count -= 1;
                self.clampSelection(save);

                var buf: [48]u8 = undefined;
                const label = if (item) |it| it.nameSlice() else "Item";
                const msg = std.fmt.bufPrint(&buf, "Sold {s} (+{d} cr)", .{ label, refund }) catch "Sold!";
                self.setStatus(msg);
            },
            .repair => {
                const cost = computeRepairCost(save);
                if (cost == 0) {
                    self.setStatus("Ship is at 100% integrity.");
                    return;
                }
                if (credits.* < cost) {
                    self.setStatus("Insufficient credits to repair!");
                    return;
                }
                credits.* -= cost;
                save.credits = credits.*;
                save.armor = save.max_armor;
                save.shield = save.max_shield;
                var buf: [48]u8 = undefined;
                const msg = std.fmt.bufPrint(&buf, "Ship repaired (-{d} cr)!", .{cost}) catch "Ship repaired!";
                self.setStatus(msg);
            },
        }
    }

    pub fn handleKey(
        self: *ShipDealerUI,
        key: u32,
        credits: *i32,
        cargo: *tractor_cargo.CargoHold,
        save: *save_game.SaveGameData,
    ) ActionResult {
        if (key == sdl_raw.SDLK_ESCAPE) return .exit;

        if (key == sdl_raw.SDLK_B) {
            self.mode = .buy;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        if (key == sdl_raw.SDLK_S) {
            self.mode = .sell;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        if (key == sdl_raw.SDLK_R) {
            self.mode = .repair;
            return .none;
        }
        if (key == sdl_raw.SDLK_TAB or key == sdl_raw.SDLK_T) {
            self.category = if (self.category == .hardware) .software else .hardware;
            self.mode = .buy;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }

        const count = self.visibleListCount(save);
        if (key == sdl_raw.SDLK_UP or key == sdl_raw.SDLK_W) {
            if (count > 0) {
                self.selected_idx = if (self.selected_idx == 0) count - 1 else self.selected_idx - 1;
                self.clampSelection(save);
            }
            return .none;
        }
        if (key == sdl_raw.SDLK_DOWN or key == sdl_raw.SDLK_X) {
            if (count > 0) {
                self.selected_idx = (self.selected_idx + 1) % count;
                self.clampSelection(save);
            }
            return .none;
        }
        if (key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER or key == sdl_raw.SDLK_SPACE) {
            self.executeAction(credits, cargo, save);
            return .none;
        }
        return .none;
    }

    pub fn handleClick(
        self: *ShipDealerUI,
        px: i16,
        py: i16,
        credits: *i32,
        cargo: *tractor_cargo.CargoHold,
        save: *save_game.SaveGameData,
    ) ActionResult {
        if (UI_RECTS.showroom_exit.contains(px, py) or UI_RECTS.btn_exit.contains(px, py)) {
            return .exit;
        }
        if (UI_RECTS.software_sign.contains(px, py) or UI_RECTS.tab_category.contains(px, py)) {
            self.category = if (self.category == .hardware) .software else .hardware;
            self.mode = .buy;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        if (UI_RECTS.tab_buy.contains(px, py)) {
            self.mode = .buy;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        if (UI_RECTS.tab_sell.contains(px, py)) {
            self.mode = .sell;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        if (UI_RECTS.tab_repair.contains(px, py)) {
            self.mode = .repair;
            return .none;
        }
        if (UI_RECTS.btn_action.contains(px, py)) {
            self.executeAction(credits, cargo, save);
            return .none;
        }

        // Click directly on a row in the item list
        if (UI_RECTS.list_area.contains(px, py) and (self.mode == .buy or self.mode == .sell)) {
            const rel_y: usize = @intCast(py - UI_RECTS.list_area.y1);
            const row = rel_y / ROW_H;
            const idx = self.scroll_offset + row;
            if (idx < self.visibleListCount(save)) {
                self.selected_idx = idx;
                self.clampSelection(save);
            }
        }
        return .none;
    }

    pub fn hoverLabel(self: *const ShipDealerUI, px: i16, py: i16) []const u8 {
        if (UI_RECTS.showroom_exit.contains(px, py) or UI_RECTS.btn_exit.contains(px, py)) return "Ship Dealer";
        if (UI_RECTS.software_sign.contains(px, py)) return if (self.category == .hardware) "Software Booth" else "Hardware Bay";
        if (UI_RECTS.tab_buy.contains(px, py)) return "Buy Upgrades";
        if (UI_RECTS.tab_sell.contains(px, py)) return "Sell Equipment";
        if (UI_RECTS.tab_repair.contains(px, py)) return "Repair Ship";
        if (UI_RECTS.tab_category.contains(px, py)) return "Switch Hardware / Software";
        if (UI_RECTS.btn_action.contains(px, py)) {
            return switch (self.mode) {
                .buy => "Install Selected Upgrade",
                .sell => "Sell Selected Equipment",
                .repair => "Repair Hull & Shields",
            };
        }
        return "";
    }

    /// Render the Repair & Upgrade Hangar, parked ship, and upgrade console.
    pub fn render(
        self: *const ShipDealerUI,
        fb: *framebuffer_mod.Framebuffer,
        palette: *const pal.Palette,
        font: ?*const text_mod.Font,
        cursor: ?sprite_mod.Sprite,
        mx: i16,
        my: i16,
        credits: i32,
        cargo: *const tractor_cargo.CargoHold,
        save: *const save_game.SaveGameData,
    ) void {
        fb.clear(0);

        // 1. Repair & Upgrade Hangar background (`OPTSHPS.PAK[23]`)
        if (self.bg) |bg| {
            fb.blitSpriteOpaque(bg, 0, 0);
        }
        // 2. Player's current ship diagram (`SHIPART.IFF`)
        if (self.ship_sprite) |ship| {
            fb.blitSprite(ship, 0, 0);
        }

        const dark_idx = options_scene.findDarkestColor(palette);
        const bright_idx = options_scene.findBrightestColor(palette);
        const accent_idx = findAccentColor(palette);
        const highlight_bg = findPanelShadeColor(palette);

        // 3. Bottom Workshop Console Panel (x=4..315, y=103..197)
        fb.fillRect(4, 103, 312, 95, dark_idx);
        drawBox(fb, 4, 103, 312, 95, accent_idx);

        if (font) |f| {
            // Mode tabs along top of panel
            drawTab(fb, f, UI_RECTS.tab_buy, "BUY", self.mode == .buy, accent_idx, bright_idx, highlight_bg);
            drawTab(fb, f, UI_RECTS.tab_sell, "SELL", self.mode == .sell, accent_idx, bright_idx, highlight_bg);
            drawTab(fb, f, UI_RECTS.tab_repair, "REPAIR", self.mode == .repair, accent_idx, bright_idx, highlight_bg);
            drawTab(
                fb,
                f,
                UI_RECTS.tab_category,
                if (self.category == .hardware) "SOFT" else "HARD",
                false,
                accent_idx,
                bright_idx,
                highlight_bg,
            );
            drawTab(fb, f, UI_RECTS.btn_exit, "EXIT", UI_RECTS.btn_exit.contains(mx, my), accent_idx, bright_idx, highlight_bg);

            // Live credit readout
            var cr_buf: [24]u8 = undefined;
            const cr_str = std.fmt.bufPrint(&cr_buf, "{d}cr", .{credits}) catch "";
            _ = f.drawTextColoredClipped(fb, 209, 108, cr_str, bright_idx, .{ .x1 = 208, .y1 = 105, .x2 = 276, .y2 = 117 });

            // Divider below tab bar
            fb.fillRect(5, 118, 310, 1, accent_idx);
            // Vertical divider between item list and preview/action pane
            fb.fillRect(201, 119, 1, 65, accent_idx);

            switch (self.mode) {
                .buy, .sell => {
                    const count = self.visibleListCount(save);
                    if (count == 0) {
                        const empty_msg = if (self.mode == .sell) "No upgrades installed." else "No items available.";
                        _ = f.drawTextColored(fb, 12, 136, empty_msg, bright_idx);
                    } else {
                        const end_idx = @min(self.scroll_offset + VISIBLE_ROWS, count);
                        for (self.scroll_offset..end_idx) |i| {
                            const row = i - self.scroll_offset;
                            const ry: u16 = 120 + @as(u16, @intCast(row)) * ROW_H;
                            const is_sel = i == self.selected_idx;
                            if (is_sel) {
                                fb.fillRect(6, ry, 194, ROW_H, highlight_bg);
                            }

                            const item_opt = self.itemAtListIndex(i, save);
                            const name_str = if (item_opt) |it| it.nameSlice() else "Unknown";
                            const price: i32 = if (item_opt) |it|
                                (if (self.mode == .buy) it.buy_price else it.sell_price)
                            else
                                0;

                            const col = if (is_sel) bright_idx else accent_idx;
                            _ = f.drawTextColoredClipped(fb, 8, ry + 1, name_str, col, .{ .x1 = 8, .y1 = ry, .x2 = 148, .y2 = ry + ROW_H - 1 });

                            var pbuf: [16]u8 = undefined;
                            const pstr = std.fmt.bufPrint(&pbuf, "{d}", .{price}) catch "";
                            const pw = f.measureText(pstr);
                            _ = f.drawTextColoredClipped(fb, 198 -| pw, ry + 1, pstr, col, .{ .x1 = 150, .y1 = ry, .x2 = 199, .y2 = ry + ROW_H - 1 });
                        }
                    }

                    // Right preview & action pane
                    if (self.itemAtListIndex(self.selected_idx, save)) |sel_item| {
                        // Item RLE sprite icon preview centered inside (205..311, 121..155)
                        if (sel_item.icon) |icon| {
                            const cx: i32 = 258;
                            const cy: i32 = 138;
                            fb.blitSpriteClipped(icon, cx, cy, .{ .x1 = 205, .y1 = 120, .x2 = 312, .y2 = 155 });
                        }
                        const owned = countInstalled(save, sel_item.id);
                        var info_buf: [28]u8 = undefined;
                        const info_str = std.fmt.bufPrint(&info_buf, "Owned: {d}", .{owned}) catch "";
                        _ = f.drawTextColoredClipped(fb, 206, 156, info_str, bright_idx, .{ .x1 = 205, .y1 = 155, .x2 = 312, .y2 = 165 });

                        const btn_lbl = if (self.mode == .buy) "BUY ITEM" else "SELL ITEM";
                        drawTab(fb, f, UI_RECTS.btn_action, btn_lbl, UI_RECTS.btn_action.contains(mx, my), accent_idx, bright_idx, highlight_bg);
                    }
                },
                .repair => {
                    const ship = playableShipById(self.ship_id);
                    const cost = computeRepairCost(save);
                    var buf: [48]u8 = undefined;
                    _ = f.drawTextColored(fb, 10, 124, std.fmt.bufPrint(&buf, "Ship: {s}", .{ship.name}) catch "", bright_idx);
                    _ = f.drawTextColored(fb, 10, 136, std.fmt.bufPrint(&buf, "Cargo Hold: {d}/{d} t", .{ cargo.used, cargo.capacity }) catch "", bright_idx);
                    _ = f.drawTextColored(fb, 10, 148, std.fmt.bufPrint(&buf, "Upgrades: {d}/{d}", .{ save.equipment_count, save_game.MAX_EQUIPMENT }) catch "", bright_idx);
                    const cond = if (cost == 0) "Hull/Shields: 100%" else (std.fmt.bufPrint(&buf, "Repair Cost: {d} cr", .{cost}) catch "");
                    _ = f.drawTextColored(fb, 10, 162, cond, accent_idx);

                    drawTab(fb, f, UI_RECTS.btn_action, "REPAIR ALL", UI_RECTS.btn_action.contains(mx, my), accent_idx, bright_idx, highlight_bg);
                },
            }

            // Bottom status bar (y=185..196)
            fb.fillRect(5, 184, 310, 1, accent_idx);
            const status = self.getStatus();
            const footer: []const u8 = if (status.len > 0)
                status
            else
                "Up/Dn:Select  Enter:Action  Tab:Soft/Hard  Esc:Exit";
            _ = f.drawTextColoredClipped(fb, 8, 187, footer, bright_idx, .{ .x1 = 6, .y1 = 185, .x2 = 313, .y2 = 196 });
        }

        // Crosshair cursor
        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (cursor) |c| {
                options_scene.renderCrosshair(fb, c, palette, mx, my);
            }
        }
    }
};

fn drawBox(fb: *framebuffer_mod.Framebuffer, x: u16, y: u16, w: u16, h: u16, color: u8) void {
    if (w < 2 or h < 2) return;
    fb.fillRect(x, y, w, 1, color);
    fb.fillRect(x, y + h - 1, w, 1, color);
    fb.fillRect(x, y, 1, h, color);
    fb.fillRect(x + w - 1, y, 1, h, color);
}

fn drawTab(
    fb: *framebuffer_mod.Framebuffer,
    f: *const text_mod.Font,
    r: Rect,
    label: []const u8,
    active: bool,
    accent: u8,
    bright: u8,
    bg_shade: u8,
) void {
    const x: u16 = @intCast(r.x1);
    const y: u16 = @intCast(r.y1);
    const w: u16 = @intCast(r.x2 - r.x1 + 1);
    const h: u16 = @intCast(r.y2 - r.y1 + 1);
    if (active) fb.fillRect(x, y, w, h, bg_shade);
    const col = if (active) bright else accent;
    drawBox(fb, x, y, w, h, col);
    const tw = f.measureText(label);
    const tx = x + (w -| tw) / 2;
    _ = f.drawTextColoredClipped(fb, tx, y + 2, label, col, .{ .x1 = x + 1, .y1 = y + 1, .x2 = x + w - 2, .y2 = y + h - 2 });
}

fn findAccentColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 15;
    var best_score: i32 = -1_000_000;
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        // Prefer bright cyan/amber/gold workshop accent tones
        const score: i32 = @as(i32, c.r) * 2 + @as(i32, c.g) * 2 - @as(i32, c.b);
        if (score > best_score) {
            best_score = score;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

fn findPanelShadeColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 1;
    var best_diff: u32 = std.math.maxInt(u32);
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const lum: u32 = (@as(u32, c.r) + @as(u32, c.g) + @as(u32, c.b)) / 3;
        const diff: u32 = if (lum > 48) lum - 48 else 48 - lum;
        if (diff < best_diff) {
            best_diff = diff;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

// ── Tests ────────────────────────────────────────────────────────────

fn makeMockDealer(allocator: std.mem.Allocator) !ShipDealerUI {
    const items = try allocator.alloc(UpgradeItem, 3);
    items[0] = .{ .id = 0x00, .category = .hardware, .buy_price = 1000, .sell_price = 750 };
    @memcpy(items[0].name[0..5], "Laser");
    items[0].name_len = 5;

    items[1] = .{ .id = CARGO_EXPANSION_ID, .category = .hardware, .buy_price = 5000, .sell_price = 3500 };
    @memcpy(items[1].name[0..15], "Cargo Expansion");
    items[1].name_len = 15;

    items[2] = .{ .id = 0x20, .category = .software, .buy_price = 10000, .sell_price = 7500 };
    @memcpy(items[2].name[0..9], "Iris Mk I");
    items[2].name_len = 9;

    return .{
        .allocator = allocator,
        .items = items,
        .ship_id = 0,
    };
}

test "computeShipTradeQuote calculates trade-in, extras, and remaining credits" {
    const q1 = computeShipTradeQuote(0, 2, 180_000, 10_000);
    // 180,000 + 25,000 (Tarsus) + 10,000 (extras) - 200,000 (Centurion) = 15,000
    try std.testing.expect(q1.canAfford());
    try std.testing.expectEqual(@as(i32, 25_000), q1.trade_in_value);
    try std.testing.expectEqual(@as(i32, 200_000), q1.new_ship_price);
    try std.testing.expectEqual(@as(i32, 15_000), q1.remaining_credits);

    const q2 = computeShipTradeQuote(0, 3, 10_000, 0);
    try std.testing.expect(!q2.canAfford());
    try std.testing.expect(q2.remaining_credits < 0);
}

test "ShipDealerUI buy, Cargo Expansion boost, sell, and insufficient credits" {
    const allocator = std.testing.allocator;
    var ui = try makeMockDealer(allocator);
    defer ui.deinit();

    var credits: i32 = 6000;
    var cargo = tractor_cargo.CargoHold.init(20);
    var save = save_game.SaveGameData{ .credits = credits, .cargo_capacity = 20 };

    // Buy Laser (1,000 cr)
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 5000), credits);
    try std.testing.expectEqual(@as(u8, 1), save.equipment_count);
    try std.testing.expectEqual(@as(u16, 0x00), save.equipment_ids[0]);

    // Select Cargo Expansion (index 1) and buy (5,000 cr -> 0 cr left, cargo 20 -> 45)
    _ = ui.handleKey(sdl_raw.SDLK_DOWN, &credits, &cargo, &save);
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 0), credits);
    try std.testing.expectEqual(@as(u16, 45), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 2), save.equipment_count);

    // Try buying again with 0 credits -> rejected
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(u8, 2), save.equipment_count);

    // Switch to SELL mode and sell Laser (+750 cr)
    _ = ui.handleKey(sdl_raw.SDLK_S, &credits, &cargo, &save);
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 750), credits);
    try std.testing.expectEqual(@as(u8, 1), save.equipment_count);
    try std.testing.expectEqual(@as(u16, CARGO_EXPANSION_ID), save.equipment_ids[0]);

    // Sell Cargo Expansion (+3500 cr, cargo 45 -> 20)
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 4250), credits);
    try std.testing.expectEqual(@as(u16, 20), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 0), save.equipment_count);
}

test "ShipDealerUI repair restores damaged armor and shields" {
    const allocator = std.testing.allocator;
    var ui = try makeMockDealer(allocator);
    defer ui.deinit();

    var credits: i32 = 5000;
    var cargo = tractor_cargo.CargoHold.init(20);
    var save = save_game.SaveGameData{
        .credits = credits,
        .armor = .{ 50, 100, 100, 100 },
        .max_armor = .{ 100, 100, 100, 100 },
        .shield = .{ 80, 100, 100, 100 },
        .max_shield = .{ 100, 100, 100, 100 },
    };

    _ = ui.handleKey(sdl_raw.SDLK_R, &credits, &cargo, &save);
    const expected_cost = ShipDealerUI.computeRepairCost(&save);
    try std.testing.expect(expected_cost > 0);

    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 5000) - expected_cost, credits);
    try std.testing.expectEqual(@as(i32, 0), ShipDealerUI.computeRepairCost(&save));
}

test "ShipDealerUI Software Booth toggle and Showroom exit click" {
    const allocator = std.testing.allocator;
    var ui = try makeMockDealer(allocator);
    defer ui.deinit();

    var credits: i32 = 20000;
    var cargo = tractor_cargo.CargoHold.init(20);
    var save = save_game.SaveGameData{ .credits = credits };

    // Click Software sign -> switches to software category
    try std.testing.expectEqual(ActionResult.none, ui.handleClick(155, 48, &credits, &cargo, &save));
    try std.testing.expectEqual(ItemCategory.software, ui.category);
    try std.testing.expectEqual(@as(usize, 1), ui.visibleListCount(&save));

    // Click Showroom exit archway -> exits
    try std.testing.expectEqual(ActionResult.exit, ui.handleClick(30, 60, &credits, &cargo, &save));
}

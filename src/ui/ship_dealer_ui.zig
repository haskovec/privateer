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
const damage_mod = @import("../combat/damage.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const SHIPSTUF_IFF = "SHIPSTUF.IFF";
pub const SHIPART_IFF = "SHIPART.IFF";
pub const BG_RESOURCE_ID: usize = 23;
pub const PALETTE_ID: usize = 18;
pub const CARGO_EXPANSION_ID: u8 = 0x1B;

/// Playable ship specifications matching 1993 Privateer & `BUY*.PFC` dialogue.
pub const PlayableShip = struct {
    id: u16,
    name: []const u8,
    price: i32,
    trade_in_value: i32,
    base_cargo: u16,
    /// Extra cargo capacity added by Cargo Expansion (`0x1B`); 0 means incompatible (Centurion).
    cargo_expansion_bonus: u16,
    gun_mounts: u8,
    launcher_mounts: u8,
    max_shield_level: u8,
    max_engine_level: u8,
    allows_tail_turret: bool,
    allows_top_bottom_turrets: bool,
    shipart_tag: [4]u8,
    buy_pfc: []const u8,
    same_pfc: []const u8,

    /// Base hull armor & shield maxima matching `combat/damage.zig`.
    pub fn healthSpec(self: PlayableShip) damage_mod.ShipHealthSpec {
        return switch (self.id) {
            1 => damage_mod.ship_health_specs.orion,
            2 => damage_mod.ship_health_specs.centurion,
            3 => damage_mod.ship_health_specs.galaxy,
            else => damage_mod.ship_health_specs.tarsus,
        };
    }
};

pub const PLAYABLE_SHIPS = [_]PlayableShip{
    .{
        .id = 0,
        .name = "Tarsus",
        .price = 50_000,
        .trade_in_value = 5_000,
        .base_cargo = 20,
        .cargo_expansion_bonus = 10,
        .gun_mounts = 2,
        .launcher_mounts = 2,
        .max_shield_level = 2,
        .max_engine_level = 2,
        .allows_tail_turret = false,
        .allows_top_bottom_turrets = false,
        .shipart_tag = "CLNK".*,
        .buy_pfc = "BUYTUG",
        .same_pfc = "SAMETUG",
    },
    .{
        .id = 1,
        .name = "Orion",
        .price = 75_000,
        .trade_in_value = 56_250,
        .base_cargo = 50,
        .cargo_expansion_bonus = 25,
        .gun_mounts = 2,
        .launcher_mounts = 1,
        .max_shield_level = 5,
        .max_engine_level = 5,
        .allows_tail_turret = true,
        .allows_top_bottom_turrets = false,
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
        .cargo_expansion_bonus = 0,
        .gun_mounts = 4,
        .launcher_mounts = 2,
        .max_shield_level = 4,
        .max_engine_level = 4,
        .allows_tail_turret = true,
        .allows_top_bottom_turrets = false,
        .shipart_tag = "FIGH".*,
        .buy_pfc = "BUYFIGHT",
        .same_pfc = "SAMEFGHT",
    },
    .{
        .id = 3,
        .name = "Galaxy",
        .price = 150_000,
        .trade_in_value = 112_500,
        .base_cargo = 150,
        .cargo_expansion_bonus = 75,
        .gun_mounts = 2,
        .launcher_mounts = 2,
        .max_shield_level = 3,
        .max_engine_level = 3,
        .allows_tail_turret = false,
        .allows_top_bottom_turrets = true,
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

/// Reset a save's armor/shield values and maxima to full health for `ship_id`.
pub fn initShipHealthOnSave(save: *save_game.SaveGameData, ship_id: u16) void {
    const h = damage_mod.ShipHealth.init(playableShipById(ship_id).healthSpec());
    syncHealthToSave(save, h);
}

/// Ensure a save has non-zero per-ship armor/shield maxima (e.g. fresh default or legacy save).
pub fn ensureShipHealthInitialized(save: *save_game.SaveGameData) void {
    var has_max = false;
    for (0..4) |i| {
        if (save.max_armor[i] > 0 or save.max_shield[i] > 0) {
            has_max = true;
            break;
        }
    }
    if (!has_max) {
        initShipHealthOnSave(save, save.current_ship_id);
    }
}

/// Build a `damage.ShipHealth` snapshot from a save (falling back to the ship's base spec if unset).
pub fn healthFromSave(save: *const save_game.SaveGameData) damage_mod.ShipHealth {
    var has_max = false;
    for (0..4) |i| {
        if (save.max_armor[i] > 0 or save.max_shield[i] > 0) {
            has_max = true;
            break;
        }
    }
    if (!has_max) {
        return damage_mod.ShipHealth.init(playableShipById(save.current_ship_id).healthSpec());
    }
    return .{
        .shield = save.shield,
        .armor = save.armor,
        .max_shield = save.max_shield,
        .max_armor = save.max_armor,
    };
}

/// Copy a live `damage.ShipHealth` back into `SaveGameData`.
pub fn syncHealthToSave(save: *save_game.SaveGameData, health: damage_mod.ShipHealth) void {
    save.shield = health.shield;
    save.armor = health.armor;
    save.max_shield = health.max_shield;
    save.max_armor = health.max_armor;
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

    fn countInstalledInRange(save: *const save_game.SaveGameData, min_id: u8, max_id: u8) usize {
        const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
        var n: usize = 0;
        for (save.equipment_ids[0..count]) |eq| {
            if (eq >= min_id and eq <= max_id) n += 1;
        }
        return n;
    }

    fn countInstalledAny(save: *const save_game.SaveGameData, ids: []const u8) usize {
        const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
        var n: usize = 0;
        for (save.equipment_ids[0..count]) |eq| {
            for (ids) |id| {
                if (eq == id) {
                    n += 1;
                    break;
                }
            }
        }
        return n;
    }

    /// Validate per-ship compatibility, slot limits, and uniqueness before installing `item`.
    /// Returns `null` if the purchase is allowed, or a user-facing rejection message.
    pub fn validateInstall(ship: PlayableShip, item: *const UpgradeItem, save: *const save_game.SaveGameData) ?[]const u8 {
        const id = item.id;
        const superseded_slots: usize = if (id == 0x3B) countInstalledInRange(save, 0x37, 0x3A) else 0;
        if (@as(usize, save.equipment_count) -| superseded_slots >= save_game.MAX_EQUIPMENT) {
            return "Equipment bays full!";
        }

        // Forward/turret energy guns (`0x00`..`0x08`, including RF Fusion Cannon `0x08`)
        // Each installed turret (`0x2A`/`0x2B`/`0x2C`) adds twin (2) gun mounts.
        if (id <= 0x08) {
            const installed_guns = countInstalledInRange(save, 0x00, 0x08);
            const installed_turrets = countInstalledAny(save, &.{ 0x2A, 0x2B, 0x2C });
            const max_guns: usize = @as(usize, ship.gun_mounts) + installed_turrets * 2;
            if (installed_guns >= max_guns) return "All gun mounts full!";
            return null;
        }

        // Missile / Torpedo Launchers & Tractor Beam (`0x16`, `0x18`, `0x15`)
        if (id == 0x16 or id == 0x18 or id == 0x15) {
            if (id == 0x15 and countInstalled(save, 0x15) > 0) return "Already installed!";
            const installed_racks = countInstalledAny(save, &.{ 0x16, 0x18, 0x15 });
            if (installed_racks >= ship.launcher_mounts) return "All launcher racks full!";
            return null;
        }

        // Missiles (`0x0B`..`0x0E`) require a Missile Launcher (`0x16`)
        if (id >= 0x0B and id <= 0x0E) {
            if (countInstalled(save, 0x16) == 0) return "Requires Missile Launcher!";
            if (countInstalledInRange(save, 0x0B, 0x0E) >= 10) return "Missile bay full!";
            return null;
        }

        // Proton Torpedo (`0x10`) requires a Torpedo Launcher (`0x18`)
        if (id == 0x10) {
            if (countInstalled(save, 0x18) == 0) return "Requires Torpedo Launcher!";
            if (countInstalled(save, 0x10) >= 5) return "Torpedo bay full!";
            return null;
        }

        // Shield Generators 1..5 (`0x2D`..`0x31`)
        if (id >= 0x2D and id <= 0x31) {
            const level: u8 = id - 0x2D + 1;
            if (level > ship.max_shield_level) return "Incompatible with ship!";
            if (countInstalled(save, id) > 0) return "Already installed!";
            if (countInstalledInRange(save, 0x2D, 0x31) > 0) return "Sell current shield first!";
            return null;
        }

        // Engine Upgrades 1..5 (`0x3C`..`0x40`)
        if (id >= 0x3C and id <= 0x40) {
            const level: u8 = id - 0x3C + 1;
            if (level > ship.max_engine_level) return "Incompatible with ship!";
            if (countInstalled(save, id) > 0) return "Already installed!";
            if (countInstalledInRange(save, 0x3C, 0x40) > 0) return "Sell current engine first!";
            return null;
        }

        // Armor (`0x19` Plasteel, `0x1A` Tungsten)
        if (id == 0x19 or id == 0x1A) {
            if (countInstalled(save, id) > 0) return "Already installed!";
            if (countInstalledAny(save, &.{ 0x19, 0x1A }) > 0) return "Sell current armor first!";
            return null;
        }

        // ECM Packages 1..3 (`0x34`..`0x36`)
        if (id >= 0x34 and id <= 0x36) {
            if (countInstalled(save, id) > 0) return "Already installed!";
            if (countInstalledInRange(save, 0x34, 0x36) > 0) return "Sell current ECM first!";
            return null;
        }

        // Turrets (`0x2C` Tail, `0x2A` Top, `0x2B` Bottom)
        if (id == 0x2C) {
            if (!ship.allows_tail_turret) return "Incompatible with ship!";
            if (countInstalled(save, id) > 0) return "Already installed!";
            return null;
        }
        if (id == 0x2A or id == 0x2B) {
            if (!ship.allows_top_bottom_turrets) return "Incompatible with ship!";
            if (countInstalled(save, id) > 0) return "Already installed!";
            return null;
        }

        // Cargo Expansion (`0x1B`): once per ship, disallowed on Centurion
        if (id == CARGO_EXPANSION_ID) {
            if (ship.cargo_expansion_bonus == 0) return "Incompatible with ship!";
            if (countInstalled(save, CARGO_EXPANSION_ID) > 0) return "Already installed!";
            return null;
        }

        // Radar / Targeting Software (`0x20`..`0x26`, `0x28`, `0x29`)
        if ((id >= 0x20 and id <= 0x26) or id == 0x28 or id == 0x29) {
            if (countInstalled(save, id) > 0) return "Already installed!";
            if (countInstalledAny(save, &.{ 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x28, 0x29 }) > 0) {
                return "Sell current radar first!";
            }
            return null;
        }

        // Navigation Quadrant Maps (`0x37`..`0x3A`, `0x3B` All Quadrants)
        if (id >= 0x37 and id <= 0x3A) {
            if (countInstalled(save, id) > 0 or countInstalled(save, 0x3B) > 0) return "Already installed!";
            return null;
        }
        if (id == 0x3B) {
            if (countInstalled(save, 0x3B) > 0) return "Already installed!";
            if (countInstalled(save, 0x37) > 0 and
                countInstalled(save, 0x38) > 0 and
                countInstalled(save, 0x39) > 0 and
                countInstalled(save, 0x3A) > 0)
            {
                return "All quadrants already owned!";
            }
            return null;
        }

        // All remaining hardware & software (Jump Drive, Afterburner, Repair Droid, Jets, etc.) are unique
        if (countInstalled(save, id) > 0) return "Already installed!";
        return null;
    }

    /// Validate that selling `eq_id` will not leave orphaned guns or ordnance without hardpoints.
    pub fn validateSell(ship: PlayableShip, eq_id: u16, save: *const save_game.SaveGameData) ?[]const u8 {
        // Turrets (`0x2A`, `0x2B`, `0x2C`): reject if remaining gun mounts cannot hold installed guns
        if (eq_id == 0x2A or eq_id == 0x2B or eq_id == 0x2C) {
            const installed_guns = countInstalledInRange(save, 0x00, 0x08);
            const installed_turrets = countInstalledAny(save, &.{ 0x2A, 0x2B, 0x2C });
            const remaining_max_guns: usize = @as(usize, ship.gun_mounts) + (installed_turrets -| 1) * 2;
            if (installed_guns > remaining_max_guns) return "Sell turret guns first!";
            return null;
        }

        // Missile Launcher (`0x16`): reject selling the last launcher while missiles are loaded
        if (eq_id == 0x16) {
            if (countInstalled(save, 0x16) <= 1 and countInstalledInRange(save, 0x0B, 0x0E) > 0) {
                return "Sell missiles first!";
            }
            return null;
        }

        // Torpedo Launcher (`0x18`): reject selling the last launcher while torpedoes are loaded
        if (eq_id == 0x18) {
            if (countInstalled(save, 0x18) <= 1 and countInstalled(save, 0x10) > 0) {
                return "Sell torpedoes first!";
            }
            return null;
        }

        return null;
    }

    /// Recompute `save.max_armor` / `save.max_shield` from ship base specs + installed armor/shields,
    /// preserving any existing hull/shield damage delta without granting free repairs.
    fn syncHealthMaximaFromEquipment(save: *save_game.SaveGameData) void {
        ensureShipHealthInitialized(save);
        const spec = playableShipById(save.current_ship_id).healthSpec();
        const base_armor = [4]f32{ spec.armor_front, spec.armor_rear, spec.armor_left, spec.armor_right };
        const base_shield = [4]f32{ spec.shield_front, spec.shield_rear, spec.shield_left, spec.shield_right };

        var armor_mult: f32 = 1.0;
        var shield_mult: f32 = 1.0;
        const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
        for (save.equipment_ids[0..count]) |eq| {
            if (eq == 0x19) {
                armor_mult = @max(armor_mult, 1.5);
            } else if (eq == 0x1A) {
                armor_mult = @max(armor_mult, 2.0);
            } else if (eq >= 0x2D and eq <= 0x31) {
                const lvl: f32 = @floatFromInt(eq - 0x2D + 1);
                shield_mult = @max(shield_mult, 1.0 + 0.25 * lvl);
            }
        }

        for (0..4) |i| {
            const new_max_a = base_armor[i] * armor_mult;
            const dmg_a = @max(0.0, save.max_armor[i] - save.armor[i]);
            save.max_armor[i] = new_max_a;
            save.armor[i] = std.math.clamp(new_max_a - dmg_a, 0.0, new_max_a);

            const new_max_s = base_shield[i] * shield_mult;
            const dmg_s = @max(0.0, save.max_shield[i] - save.shield[i]);
            save.max_shield[i] = new_max_s;
            save.shield[i] = std.math.clamp(new_max_s - dmg_s, 0.0, new_max_s);
        }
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
        ensureShipHealthInitialized(save);
        const ship = playableShipById(self.ship_id);

        switch (self.mode) {
            .buy => {
                const item = self.itemAtListIndex(self.selected_idx, save) orelse return;
                if (validateInstall(ship, item, save)) |reason| {
                    self.setStatus(reason);
                    return;
                }
                if (credits.* < item.buy_price) {
                    self.setStatus("Insufficient credits!");
                    return;
                }
                credits.* -= item.buy_price;
                save.credits = credits.*;
                if (item.id == 0x3B) {
                    // Remove superseded individual quadrant maps (`0x37`..`0x3A`) to avoid redundant slots
                    const old_count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
                    var write_idx: usize = 0;
                    for (0..old_count) |ri| {
                        const eq = save.equipment_ids[ri];
                        if (eq >= 0x37 and eq <= 0x3A) continue;
                        save.equipment_ids[write_idx] = eq;
                        write_idx += 1;
                    }
                    for (write_idx..old_count) |zi| save.equipment_ids[zi] = 0;
                    save.equipment_count = @intCast(write_idx);
                }
                save.equipment_ids[save.equipment_count] = item.id;
                save.equipment_count += 1;

                if (item.id == CARGO_EXPANSION_ID) {
                    cargo.capacity +|= ship.cargo_expansion_bonus;
                    save.cargo_capacity = cargo.capacity;
                } else if (item.id == 0x19 or item.id == 0x1A or (item.id >= 0x2D and item.id <= 0x31)) {
                    syncHealthMaximaFromEquipment(save);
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

                if (validateSell(ship, eq_id, save)) |reason| {
                    self.setStatus(reason);
                    return;
                }

                if (eq_id == CARGO_EXPANSION_ID) {
                    const bonus = ship.cargo_expansion_bonus;
                    if (cargo.capacity < bonus or cargo.used > cargo.capacity - bonus) {
                        self.setStatus("Empty cargo before selling!");
                        return;
                    }
                    cargo.capacity -= bonus;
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
                if (eq_id == 0x19 or eq_id == 0x1A or (eq_id >= 0x2D and eq_id <= 0x31)) {
                    syncHealthMaximaFromEquipment(save);
                }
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
                    const health = healthFromSave(save);
                    var cur_armor: f32 = 0;
                    var max_armor: f32 = 0;
                    var cur_shield: f32 = 0;
                    var max_shield: f32 = 0;
                    for (0..4) |i| {
                        cur_armor += health.armor[i];
                        max_armor += health.max_armor[i];
                        cur_shield += health.shield[i];
                        max_shield += health.max_shield[i];
                    }
                    const armor_pct: u32 = if (max_armor > 0) @intFromFloat(@round(cur_armor * 100.0 / max_armor)) else 100;
                    const shield_pct: u32 = if (max_shield > 0) @intFromFloat(@round(cur_shield * 100.0 / max_shield)) else 100;
                    const cost = computeRepairCost(save);
                    var buf: [48]u8 = undefined;
                    _ = f.drawTextColored(fb, 10, 124, std.fmt.bufPrint(&buf, "Ship: {s}  Cargo: {d}/{d}t", .{ ship.name, cargo.used, cargo.capacity }) catch "", bright_idx);
                    _ = f.drawTextColored(fb, 10, 136, std.fmt.bufPrint(&buf, "Hull: {d}%  Shields: {d}%", .{ armor_pct, shield_pct }) catch "", bright_idx);
                    _ = f.drawTextColored(fb, 10, 148, std.fmt.bufPrint(&buf, "Upgrades: {d}/{d}", .{ save.equipment_count, save_game.MAX_EQUIPMENT }) catch "", bright_idx);
                    const cond = if (cost == 0) "Integrity: 100%" else (std.fmt.bufPrint(&buf, "Repair Cost: {d} cr", .{cost}) catch "");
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

test "computeShipTradeQuote calculates authentic 1993 trade-in, extras, and remaining credits" {
    // Tarsus (5,000 trade-in) -> Orion (75,000 price, 50t cargo)
    const q_orion = computeShipTradeQuote(0, 1, 70_000, 10_000);
    // 70,000 + 5,000 + 10,000 - 75,000 = 10,000
    try std.testing.expect(q_orion.canAfford());
    try std.testing.expectEqual(@as(i32, 5_000), q_orion.trade_in_value);
    try std.testing.expectEqual(@as(i32, 75_000), q_orion.new_ship_price);
    try std.testing.expectEqual(@as(u16, 50), q_orion.target_ship.base_cargo);
    try std.testing.expectEqual(@as(i32, 10_000), q_orion.remaining_credits);

    // Tarsus (5,000) -> Centurion (200,000) with 190,000 cr + 10,000 extras = 5,000 remaining
    const q1 = computeShipTradeQuote(0, 2, 190_000, 10_000);
    try std.testing.expect(q1.canAfford());
    try std.testing.expectEqual(@as(i32, 5_000), q1.trade_in_value);
    try std.testing.expectEqual(@as(i32, 200_000), q1.new_ship_price);
    try std.testing.expectEqual(@as(i32, 5_000), q1.remaining_credits);

    // Tarsus (5,000) -> Galaxy (150,000) unaffordable with 10,000 cr
    const q2 = computeShipTradeQuote(0, 3, 10_000, 0);
    try std.testing.expect(!q2.canAfford());
    try std.testing.expectEqual(@as(i32, 150_000), q2.new_ship_price);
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

    // Select Cargo Expansion (index 1) and buy (5,000 cr -> 0 cr left, Tarsus cargo 20 -> 30)
    _ = ui.handleKey(sdl_raw.SDLK_DOWN, &credits, &cargo, &save);
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 0), credits);
    try std.testing.expectEqual(@as(u16, 30), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 2), save.equipment_count);

    // Try buying Cargo Expansion again even with credits -> rejected as duplicate
    credits = 50_000;
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(u8, 2), save.equipment_count);
    try std.testing.expectEqual(@as(u16, 30), cargo.capacity);
    try std.testing.expectEqual(@as(i32, 50_000), credits);
    credits = 0;

    // Switch to SELL mode and sell Laser (+750 cr)
    _ = ui.handleKey(sdl_raw.SDLK_S, &credits, &cargo, &save);
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 750), credits);
    try std.testing.expectEqual(@as(u8, 1), save.equipment_count);
    try std.testing.expectEqual(@as(u16, CARGO_EXPANSION_ID), save.equipment_ids[0]);

    // Sell Cargo Expansion (+3500 cr, Tarsus cargo 30 -> 20)
    ui.executeAction(&credits, &cargo, &save);
    try std.testing.expectEqual(@as(i32, 4250), credits);
    try std.testing.expectEqual(@as(u16, 20), cargo.capacity);
    try std.testing.expectEqual(@as(u8, 0), save.equipment_count);
}

test "ShipDealerUI enforces per-ship hardpoints, uniqueness, and compatibility" {
    const tarsus = playableShipById(0);
    const orion = playableShipById(1);
    const centurion = playableShipById(2);
    const galaxy = playableShipById(3);

    var save = save_game.SaveGameData{ .current_ship_id = 0 };
    const laser = UpgradeItem{ .id = 0x00, .category = .hardware, .buy_price = 1000, .sell_price = 750 };
    const cargo_exp = UpgradeItem{ .id = CARGO_EXPANSION_ID, .category = .hardware, .buy_price = 5000, .sell_price = 3500 };
    const shield2 = UpgradeItem{ .id = 0x2E, .category = .hardware, .buy_price = 30000, .sell_price = 20000 };
    const shield3 = UpgradeItem{ .id = 0x2F, .category = .hardware, .buy_price = 50000, .sell_price = 35000 };
    const tail_turret = UpgradeItem{ .id = 0x2C, .category = .hardware, .buy_price = 10000, .sell_price = 7500 };
    const top_turret = UpgradeItem{ .id = 0x2A, .category = .hardware, .buy_price = 10000, .sell_price = 7500 };
    const iris1 = UpgradeItem{ .id = 0x20, .category = .software, .buy_price = 10000, .sell_price = 7500 };
    const iris2 = UpgradeItem{ .id = 0x21, .category = .software, .buy_price = 30000, .sell_price = 20000 };

    // Tarsus: 2 gun mounts -> 3rd laser rejected
    save.equipment_ids[0] = 0x00;
    save.equipment_ids[1] = 0x00;
    save.equipment_count = 2;
    try std.testing.expect(ShipDealerUI.validateInstall(tarsus, &laser, &save) != null);
    try std.testing.expect(ShipDealerUI.validateInstall(centurion, &laser, &save) == null);

    // Centurion cannot install Cargo Expansion; Orion & Galaxy can
    save.equipment_count = 0;
    try std.testing.expect(ShipDealerUI.validateInstall(centurion, &cargo_exp, &save) != null);
    try std.testing.expect(ShipDealerUI.validateInstall(orion, &cargo_exp, &save) == null);
    try std.testing.expect(ShipDealerUI.validateInstall(galaxy, &cargo_exp, &save) == null);

    // Shield level limits & single shield enforcement
    try std.testing.expect(ShipDealerUI.validateInstall(tarsus, &shield2, &save) == null);
    try std.testing.expect(ShipDealerUI.validateInstall(tarsus, &shield3, &save) != null);
    save.equipment_ids[0] = shield2.id;
    save.equipment_count = 1;
    try std.testing.expect(ShipDealerUI.validateInstall(orion, &shield3, &save) != null);

    // Turret compatibility
    save.equipment_count = 0;
    try std.testing.expect(ShipDealerUI.validateInstall(tarsus, &tail_turret, &save) != null);
    try std.testing.expect(ShipDealerUI.validateInstall(orion, &tail_turret, &save) == null);
    try std.testing.expect(ShipDealerUI.validateInstall(galaxy, &tail_turret, &save) != null);
    try std.testing.expect(ShipDealerUI.validateInstall(galaxy, &top_turret, &save) == null);
    try std.testing.expect(ShipDealerUI.validateInstall(orion, &top_turret, &save) != null);

    // Radar software family exclusivity
    save.equipment_ids[0] = iris1.id;
    save.equipment_count = 1;
    try std.testing.expect(ShipDealerUI.validateInstall(tarsus, &iris1, &save) != null);
    try std.testing.expect(ShipDealerUI.validateInstall(tarsus, &iris2, &save) != null);
}

test "initShipHealthOnSave and ensureShipHealthInitialized populate real per-ship maxima" {
    var save = save_game.SaveGameData{ .current_ship_id = 0 };
    ensureShipHealthInitialized(&save);
    try std.testing.expectEqual(@as(f32, 60), save.max_armor[0]);
    try std.testing.expectEqual(@as(f32, 80), save.max_shield[0]);
    try std.testing.expectEqual(@as(i32, 0), ShipDealerUI.computeRepairCost(&save));

    // Simulate combat damage -> Repair tab immediately prices it
    var h = healthFromSave(&save);
    _ = h.applyDamage(.front, 100); // strips 80 shield + 20 armor
    syncHealthToSave(&save, h);
    try std.testing.expect(ShipDealerUI.computeRepairCost(&save) > 0);

    // Trade-in to Orion sets Orion's full health maxima
    initShipHealthOnSave(&save, 1);
    try std.testing.expectEqual(@as(f32, 100), save.max_armor[0]);
    try std.testing.expectEqual(@as(f32, 120), save.max_shield[0]);
    try std.testing.expectEqual(@as(i32, 0), ShipDealerUI.computeRepairCost(&save));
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

test "ShipDealerUI Fusion Cannon, twin-gun turrets, All Quadrants map replacement, and sell guards" {
    const allocator = std.testing.allocator;
    const orion = playableShipById(1);
    const centurion = playableShipById(2);
    const fusion = UpgradeItem{ .id = 0x08, .category = .hardware, .buy_price = 120000, .sell_price = 80000 };
    const all_quads = UpgradeItem{ .id = 0x3B, .category = .software, .buy_price = 5000, .sell_price = 4000 };

    // 1. Orion (2 forward guns) + Tail Turret (0x2C, +2 twin guns) = 4 total gun mounts, including Fusion Cannon 0x08
    var save = save_game.SaveGameData{ .current_ship_id = 1 };
    save.equipment_ids[0] = 0x2C; // Tail Turret
    save.equipment_ids[1] = 0x08; // Fusion Cannon #1
    save.equipment_ids[2] = 0x08; // Fusion Cannon #2
    save.equipment_ids[3] = 0x08; // Fusion Cannon #3
    save.equipment_count = 4;
    try std.testing.expect(ShipDealerUI.validateInstall(orion, &fusion, &save) == null); // 4th gun fits twin turret
    save.equipment_ids[4] = 0x08; // Fusion Cannon #4
    save.equipment_count = 5;
    try std.testing.expect(ShipDealerUI.validateInstall(orion, &fusion, &save) != null); // 5th gun rejected

    // 2. Selling the Tail Turret while 4 guns are mounted (exceeding 2 forward mounts) is blocked
    try std.testing.expect(ShipDealerUI.validateSell(orion, 0x2C, &save) != null);
    // Remove 2 guns (down to 2 guns) -> selling the Tail Turret is now allowed
    save.equipment_count = 3;
    try std.testing.expect(ShipDealerUI.validateSell(orion, 0x2C, &save) == null);

    // 3. Selling the last Missile / Torpedo Launcher while ordnance is loaded is blocked
    var ord_save = save_game.SaveGameData{ .current_ship_id = 2 };
    ord_save.equipment_ids[0] = 0x16; // Missile Launcher
    ord_save.equipment_ids[1] = 0x0B; // DF Missile
    ord_save.equipment_ids[2] = 0x18; // Torpedo Launcher
    ord_save.equipment_ids[3] = 0x10; // Proton Torpedo
    ord_save.equipment_count = 4;
    try std.testing.expect(ShipDealerUI.validateSell(centurion, 0x16, &ord_save) != null);
    try std.testing.expect(ShipDealerUI.validateSell(centurion, 0x18, &ord_save) != null);
    // If a second Missile Launcher is installed, selling one launcher is allowed
    ord_save.equipment_ids[4] = 0x16;
    ord_save.equipment_count = 5;
    try std.testing.expect(ShipDealerUI.validateSell(centurion, 0x16, &ord_save) == null);

    // 4. All Quadrants (0x3B) rejects if all 4 quadrants already owned, and replaces partial quadrant maps on buy
    var map_save = save_game.SaveGameData{ .current_ship_id = 0 };
    map_save.equipment_ids[0] = 0x37;
    map_save.equipment_ids[1] = 0x38;
    map_save.equipment_ids[2] = 0x39;
    map_save.equipment_ids[3] = 0x3A;
    map_save.equipment_count = 4;
    try std.testing.expect(ShipDealerUI.validateInstall(playableShipById(0), &all_quads, &map_save) != null);

    // Partial quadrant maps (2 owned) -> buying All Quadrants supersedes them cleanly
    const items = try allocator.alloc(UpgradeItem, 1);
    items[0] = all_quads;
    @memcpy(items[0].name[0..13], "All Quadrants");
    items[0].name_len = 13;
    var ui = ShipDealerUI{ .allocator = allocator, .items = items, .ship_id = 0, .category = .software };
    defer ui.deinit();

    var credits: i32 = 10_000;
    var cargo = tractor_cargo.CargoHold.init(20);
    map_save.equipment_ids[2] = 0x00; // keep Laser alongside 2 quadrant maps
    map_save.equipment_ids[3] = 0;
    map_save.equipment_count = 3;
    ui.executeAction(&credits, &cargo, &map_save);
    try std.testing.expectEqual(@as(i32, 5_000), credits);
    try std.testing.expectEqual(@as(u8, 2), map_save.equipment_count); // Laser + All Quadrants (2 partial maps removed)
    try std.testing.expectEqual(@as(u16, 0x00), map_save.equipment_ids[0]);
    try std.testing.expectEqual(@as(u16, 0x3B), map_save.equipment_ids[1]);
}

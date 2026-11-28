//! Commodity Exchange UI screen for Wing Commander: Privateer.
//!
//! Renders the authentic base Commodity Exchange terminal using:
//!   - Background: OPTSHPS.PAK[120] (cargo warehouse) with OPTPALS.PAK[37]
//!   - Selector monitor: OPTSHPS.PAK[204] at (0,0) with OPTSHPS.PAK[205] lit SELL/BUY overlays
//!   - Commodity icons: COMMSTUF.IFF (FORM:COMD -> FORM:ITRN -> INFO[id])
//!   - Prices & availability: COMODTYP.IFF via CommodityRegistry & CommodityExchange
//!   - Labels & messages: COMMTXT.IFF ("Price: ", "Quantity: ", "Cost: ", "Credits: ", ...)
//!   - Click regions matching OPTIONS.IFF Entry 63:
//!       Exit:               (0, 174)   - (319, 199)
//!       Select Items list:  (13, 11)   - (111, 72)
//!       Previous / Up:      (120, 29)  - (126, 41)
//!       Next / Down:        (120, 44)  - (126, 57)
//!       Activate Sell Mode: (32, 77)   - (54, 85)
//!       Activate Buy Mode:  (67, 77)   - (87, 85)

const std = @import("std");
const iff = @import("../formats/iff.zig");
const pak = @import("../formats/pak.zig");
const pal = @import("../formats/pal.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const commodities_mod = @import("../economy/commodities.zig");
const exchange_mod = @import("../economy/exchange.zig");
const tractor_cargo = @import("../combat/tractor_cargo.zig");
const options_scene = @import("../game/options_scene.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const COMMSTUF_IFF = "COMMSTUF.IFF";
pub const COMODTYP_IFF = "COMODTYP.IFF";
pub const COMMTXT_IFF = "COMMTXT.IFF";
pub const BG_RESOURCE_ID: usize = 120;
pub const PALETTE_ID: usize = 37;
pub const MONITOR_RESOURCE_ID: usize = 204;
pub const MODE_BUTTONS_RESOURCE_ID: usize = 205;

pub const Mode = enum { buy, sell };

pub const ActionResult = enum {
    none,
    exit,
};

/// Visible item rows inside the left monitor screen (13, 11) - (111, 72).
const VISIBLE_ROWS: usize = 6;
const LIST_X: i16 = 13;
const LIST_Y: i16 = 11;
const LIST_W: i16 = 98;
const ROW_H: i16 = 10;

/// Right-hand info & transaction panel coordinates.
const PANEL_X: u16 = 158;
const PANEL_Y: u16 = 4;
const PANEL_W: u16 = 156;
const PANEL_H: u16 = 114;

/// Action button inside the right-hand panel ("BUY 1" / "SELL 1").
const ACT_BTN_X1: i16 = 198;
const ACT_BTN_Y1: i16 = 96;
const ACT_BTN_X2: i16 = 274;
const ACT_BTN_Y2: i16 = 111;

/// Parsed icon set from `COMMSTUF.IFF` (indexed by commodity ID 0..63).
pub const CommodityIcons = struct {
    icons: [64]?sprite_mod.Sprite,
    allocator: std.mem.Allocator,

    pub fn parse(allocator: std.mem.Allocator, data: []const u8) CommodityIcons {
        var out = CommodityIcons{
            .icons = @splat(null),
            .allocator = allocator,
        };
        var root = iff.parseFile(allocator, data) catch return out;
        defer root.deinit();

        for (root.children) |child| {
            if (!child.isContainer()) continue;
            const ftype = child.form_type orelse continue;
            if (!std.mem.eql(u8, &ftype, "ITRN")) continue;
            for (child.children) |info_chunk| {
                if (info_chunk.isContainer() or !std.mem.eql(u8, &info_chunk.tag, "INFO")) continue;
                if (info_chunk.data.len < 9) continue;
                const cid: usize = info_chunk.data[0];
                if (cid >= out.icons.len or out.icons[cid] != null) continue;
                var pack = scene_renderer.parseScenePack(allocator, info_chunk.data[1..]) catch continue;
                defer pack.deinit();
                if (pack.spriteCount() > 0) {
                    out.icons[cid] = pack.decodeSprite(allocator, 0) catch null;
                }
            }
        }
        return out;
    }

    pub fn deinit(self: *CommodityIcons) void {
        for (&self.icons) |*slot| {
            if (slot.*) |*spr| {
                spr.deinit();
                slot.* = null;
            }
        }
    }

    pub fn get(self: *const CommodityIcons, commodity_id: u16) ?sprite_mod.Sprite {
        if (commodity_id >= self.icons.len) return null;
        return self.icons[commodity_id];
    }
};

/// Live interactive Commodity Exchange UI state.
pub const CommodityExchangeUI = struct {
    base_type_id: i16,
    mode: Mode = .buy,
    selected_idx: usize = 0,
    scroll_offset: usize = 0,
    status_msg: [40]u8 = @splat(0),
    status_len: usize = 0,
    status_timer: u32 = 0,

    // Visual assets (owned)
    bg: ?sprite_mod.Sprite = null,
    monitor: ?sprite_mod.Sprite = null,
    btn_sell_lit: ?sprite_mod.Sprite = null,
    btn_buy_lit: ?sprite_mod.Sprite = null,
    palette: ?pal.Palette = null,
    icons: CommodityIcons,
    registry: commodities_mod.CommodityRegistry,
    allocator: std.mem.Allocator,

    pub fn init(
        allocator: std.mem.Allocator,
        base_type_id: i16,
        comodtyp_data: []const u8,
        commstuf_data: ?[]const u8,
        optshps_pak: *const pak.PakFile,
        optpals_pak: *const pak.PakFile,
    ) !CommodityExchangeUI {
        var registry = try commodities_mod.parseCommodities(allocator, comodtyp_data);
        errdefer registry.deinit();

        var icons = if (commstuf_data) |cd| CommodityIcons.parse(allocator, cd) else CommodityIcons{
            .icons = @splat(null),
            .allocator = allocator,
        };
        errdefer icons.deinit();

        var bg: ?sprite_mod.Sprite = null;
        if (optshps_pak.getResource(BG_RESOURCE_ID)) |res| {
            if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                var pack = pack_val;
                defer pack.deinit();
                bg = pack.decodeSprite(allocator, 0) catch null;
            } else |_| {}
        } else |_| {}
        errdefer if (bg) |*s| s.deinit();

        var monitor: ?sprite_mod.Sprite = null;
        if (optshps_pak.getResource(MONITOR_RESOURCE_ID)) |res| {
            if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                var pack = pack_val;
                defer pack.deinit();
                monitor = pack.decodeSprite(allocator, 0) catch null;
            } else |_| {}
        } else |_| {}
        errdefer if (monitor) |*s| s.deinit();

        var btn_sell_lit: ?sprite_mod.Sprite = null;
        var btn_buy_lit: ?sprite_mod.Sprite = null;
        if (optshps_pak.getResource(MODE_BUTTONS_RESOURCE_ID)) |res| {
            if (scene_renderer.parseScenePack(allocator, res)) |pack_val| {
                var pack = pack_val;
                defer pack.deinit();
                if (pack.spriteCount() >= 1) btn_sell_lit = pack.decodeSprite(allocator, 0) catch null;
                if (pack.spriteCount() >= 2) btn_buy_lit = pack.decodeSprite(allocator, 1) catch null;
            } else |_| {}
        } else |_| {}
        errdefer {
            if (btn_sell_lit) |*s| s.deinit();
            if (btn_buy_lit) |*s| s.deinit();
        }

        var palette: ?pal.Palette = null;
        if (optpals_pak.getResource(PALETTE_ID)) |pal_res| {
            if (pal_res.len == pal.PAL_FILE_SIZE) {
                palette = pal.parse(pal_res) catch null;
            }
        } else |_| {}

        return .{
            .base_type_id = base_type_id,
            .bg = bg,
            .monitor = monitor,
            .btn_sell_lit = btn_sell_lit,
            .btn_buy_lit = btn_buy_lit,
            .palette = palette,
            .icons = icons,
            .registry = registry,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *CommodityExchangeUI) void {
        if (self.bg) |*s| s.deinit();
        if (self.monitor) |*s| s.deinit();
        if (self.btn_sell_lit) |*s| s.deinit();
        if (self.btn_buy_lit) |*s| s.deinit();
        self.icons.deinit();
        self.registry.deinit();
    }

    pub fn setStatus(self: *CommodityExchangeUI, msg: []const u8) void {
        const n = @min(msg.len, self.status_msg.len);
        @memcpy(self.status_msg[0..n], msg[0..n]);
        self.status_len = n;
        self.status_timer = 150; // ~2.5s at 60fps
    }

    pub fn statusText(self: *const CommodityExchangeUI) []const u8 {
        return self.status_msg[0..self.status_len];
    }

    /// Collect the items visible in the current mode (buy = available at base; sell = held in cargo).
    pub fn collectItems(
        self: *const CommodityExchangeUI,
        cargo: *const tractor_cargo.CargoHold,
        buf: []exchange_mod.AvailableCommodity,
    ) []exchange_mod.AvailableCommodity {
        const ex = exchange_mod.CommodityExchange.init(&self.registry, self.base_type_id);
        switch (self.mode) {
            .buy => return ex.listAvailable(buf),
            .sell => {
                var n: usize = 0;
                for (self.registry.commodities) |comm| {
                    if (n >= buf.len) break;
                    const cid: tractor_cargo.CommodityId = @truncate(comm.id);
                    if (cargo.getQuantity(cid) == 0) continue;
                    // Selling works even if a commodity is scarce at this base (fallback to base_cost)
                    const price = comm.priceAtBase(self.base_type_id) orelse comm.base_cost;
                    buf[n] = .{
                        .id = comm.id,
                        .name = comm.name,
                        .price = price,
                        .category = comm.category,
                    };
                    n += 1;
                }
                return buf[0..n];
            },
        }
    }

    fn clampSelection(self: *CommodityExchangeUI, count: usize) void {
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

    /// Execute a Buy or Sell of 1 unit of the currently selected commodity.
    pub fn executeTransaction(
        self: *CommodityExchangeUI,
        credits: *i32,
        cargo: *tractor_cargo.CargoHold,
    ) void {
        var buf: [64]exchange_mod.AvailableCommodity = undefined;
        const items = self.collectItems(cargo, &buf);
        if (items.len == 0) {
            self.setStatus(if (self.mode == .buy) "NOTHING TO BUY" else "NOTHING TO SELL");
            return;
        }
        self.clampSelection(items.len);
        const item = items[self.selected_idx];
        const ex = exchange_mod.CommodityExchange.init(&self.registry, self.base_type_id);

        switch (self.mode) {
            .buy => {
                _ = ex.buy(item.id, 1, credits, cargo) catch |err| switch (err) {
                    error.InsufficientCredits => {
                        self.setStatus("INSUFFICIENT CREDIT");
                        return;
                    },
                    error.InsufficientCargoSpace => {
                        self.setStatus("NO ROOM ON SHIP");
                        return;
                    },
                    else => {
                        self.setStatus("NOTHING TO BUY");
                        return;
                    },
                };
                self.setStatus("Thank You");
            },
            .sell => {
                const cid: tractor_cargo.CommodityId = @truncate(item.id);
                if (cargo.getQuantity(cid) < 1) {
                    self.setStatus("NOTHING TO SELL");
                    return;
                }
                if (ex.sell(item.id, 1, credits, cargo)) |_| {
                    self.setStatus("Thank You");
                } else |_| {
                    // Allow selling cargo bought elsewhere even if unavailable for purchase here
                    if (cargo.removeCargo(cid, 1)) {
                        credits.* += @as(i32, item.price);
                        self.setStatus("Thank You");
                    } else {
                        self.setStatus("NOTHING TO SELL");
                    }
                }
            },
        }
    }

    /// Return the hover label for `(mx, my)` (matching OPTIONS.IFF Entry 63 labels).
    pub fn hoverLabel(self: *const CommodityExchangeUI, mx: i16, my: i16) []const u8 {
        if (my >= 174 and my <= 199) return "Exit";
        if (mx >= 120 and mx <= 126 and my >= 29 and my <= 41) return "Previous Item";
        if (mx >= 120 and mx <= 126 and my >= 44 and my <= 57) return "Next Item";
        if (mx >= 32 and mx <= 54 and my >= 77 and my <= 85) return "Activate Sell Mode";
        if (mx >= 67 and mx <= 87 and my >= 77 and my <= 85) return "Activate Buy Mode";
        if (mx >= 13 and mx <= 111 and my >= 11 and my <= 72) return "Select Items";
        if (mx >= ACT_BTN_X1 and mx <= ACT_BTN_X2 and my >= ACT_BTN_Y1 and my <= ACT_BTN_Y2) {
            return if (self.mode == .buy) "Buy Item" else "Sell Item";
        }
        return "";
    }

    pub fn handleKey(
        self: *CommodityExchangeUI,
        key: u32,
        credits: *i32,
        cargo: *tractor_cargo.CargoHold,
    ) ActionResult {
        var buf: [64]exchange_mod.AvailableCommodity = undefined;
        const items = self.collectItems(cargo, &buf);

        if (key == sdl_raw.SDLK_ESCAPE) return .exit;
        if (key == sdl_raw.SDLK_UP) {
            if (self.selected_idx > 0) self.selected_idx -= 1;
            self.clampSelection(items.len);
        } else if (key == sdl_raw.SDLK_DOWN) {
            if (self.selected_idx + 1 < items.len) self.selected_idx += 1;
            self.clampSelection(items.len);
        } else if (key == sdl_raw.SDLK_B or key == sdl_raw.SDLK_RIGHT) {
            self.mode = .buy;
            self.selected_idx = 0;
            self.scroll_offset = 0;
        } else if (key == sdl_raw.SDLK_S or key == sdl_raw.SDLK_LEFT) {
            self.mode = .sell;
            self.selected_idx = 0;
            self.scroll_offset = 0;
        } else if (key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER or key == sdl_raw.SDLK_SPACE) {
            self.executeTransaction(credits, cargo);
        }
        return .none;
    }

    pub fn handleClick(
        self: *CommodityExchangeUI,
        mx: i16,
        my: i16,
        credits: *i32,
        cargo: *tractor_cargo.CargoHold,
    ) ActionResult {
        // Exit strip at bottom (0, 174) - (319, 199)
        if (my >= 174 and my <= 199) return .exit;

        var buf: [64]exchange_mod.AvailableCommodity = undefined;
        const items = self.collectItems(cargo, &buf);

        // SELL mode button (32, 77) - (54, 85)
        if (mx >= 32 and mx <= 54 and my >= 77 and my <= 85) {
            self.mode = .sell;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        // BUY mode button (67, 77) - (87, 85)
        if (mx >= 67 and mx <= 87 and my >= 77 and my <= 85) {
            self.mode = .buy;
            self.selected_idx = 0;
            self.scroll_offset = 0;
            return .none;
        }
        // Up arrow (120, 29) - (126, 41)
        if (mx >= 118 and mx <= 128 and my >= 27 and my <= 42) {
            if (self.selected_idx > 0) self.selected_idx -= 1;
            self.clampSelection(items.len);
            return .none;
        }
        // Down arrow (120, 44) - (126, 57)
        if (mx >= 118 and mx <= 128 and my >= 43 and my <= 59) {
            if (self.selected_idx + 1 < items.len) self.selected_idx += 1;
            self.clampSelection(items.len);
            return .none;
        }
        // Item list click (13, 11) - (111, 72)
        if (mx >= LIST_X and mx <= LIST_X + LIST_W and my >= LIST_Y and my < LIST_Y + @as(i16, VISIBLE_ROWS) * ROW_H) {
            const row: usize = @intCast(@divTrunc(my - LIST_Y, ROW_H));
            const idx = self.scroll_offset + row;
            if (idx < items.len) {
                if (idx == self.selected_idx) {
                    // Clicking the already-selected row executes Buy/Sell immediately
                    self.executeTransaction(credits, cargo);
                } else {
                    self.selected_idx = idx;
                }
            }
            return .none;
        }
        // Right-panel BUY / SELL button
        if (mx >= ACT_BTN_X1 and mx <= ACT_BTN_X2 and my >= ACT_BTN_Y1 and my <= ACT_BTN_Y2) {
            self.executeTransaction(credits, cargo);
            return .none;
        }
        return .none;
    }

    pub fn tick(self: *CommodityExchangeUI) void {
        if (self.status_timer > 0) {
            self.status_timer -= 1;
            if (self.status_timer == 0) self.status_len = 0;
        }
    }

    /// Render the complete Commodity Exchange terminal onto the 320x200 framebuffer.
    pub fn render(
        self: *CommodityExchangeUI,
        fb: *framebuffer_mod.Framebuffer,
        palette: *const pal.Palette,
        small_font: ?*const text_mod.Font,
        opt_font: ?*const text_mod.Font,
        cursor: ?sprite_mod.Sprite,
        mx: i16,
        my: i16,
        credits: i32,
        cargo: *const tractor_cargo.CargoHold,
    ) void {
        fb.clear(0);
        if (self.bg) |bg| fb.blitSprite(bg, 0, 0);

        const dark_idx = options_scene.findDarkestColor(palette);
        const bright_idx = options_scene.findBrightestColor(palette);
        const accent_idx = findColorNear(palette, 60, 220, 60); // terminal green
        const highlight_idx = findColorNear(palette, 235, 210, 60); // warm gold
        const border_idx = findColorNear(palette, 130, 140, 160); // steel gray
        const btn_idx = if (self.mode == .buy) findColorNear(palette, 40, 160, 50) else findColorNear(palette, 185, 45, 35);

        // Darken the left monitor interior behind the bezel so text is crisp
        fb.fillRect(10, 9, 105, 65, dark_idx);
        if (self.monitor) |mon| fb.blitSprite(mon, 0, 0);
        if (self.mode == .sell) {
            if (self.btn_sell_lit) |s| fb.blitSprite(s, 0, 0);
        } else {
            if (self.btn_buy_lit) |b| fb.blitSprite(b, 0, 0);
        }

        // Gather items for current mode
        var buf: [64]exchange_mod.AvailableCommodity = undefined;
        const items = self.collectItems(cargo, &buf);
        self.clampSelection(items.len);

        // Render left item list (clipped cleanly inside the CRT bezel)
        const monitor_clip = framebuffer_mod.ClipRect{ .x1 = 12, .y1 = 10, .x2 = 111, .y2 = 72 };
        if (small_font) |font| {
            if (items.len == 0) {
                const empty_msg = if (self.mode == .buy) "NOTHING TO BUY" else "NOTHING TO SELL";
                drawFittedClipped(fb, font, 14, 36, 96, empty_msg, highlight_idx, monitor_clip);
            } else {
                const end_idx = @min(items.len, self.scroll_offset + VISIBLE_ROWS);
                for (self.scroll_offset..end_idx) |i| {
                    const row_y: u16 = @intCast(LIST_Y + @as(i16, @intCast(i - self.scroll_offset)) * ROW_H);
                    const is_sel = (i == self.selected_idx);
                    if (is_sel) {
                        fb.fillRect(12, row_y, 100, 10, btn_idx);
                    }
                    const color = if (is_sel) bright_idx else accent_idx;
                    drawFittedClipped(fb, font, 14, @as(i32, row_y) + 1, 96, items[i].name, color, monitor_clip);
                }
            }
        }

        // Render right-hand commodity info & transaction terminal (all text fitted & clipped inside border)
        fb.fillRect(PANEL_X, PANEL_Y, PANEL_W, PANEL_H, dark_idx);
        drawBorder(fb, PANEL_X, PANEL_Y, PANEL_W, PANEL_H, border_idx);
        const panel_clip = framebuffer_mod.ClipRect{
            .x1 = @as(i32, PANEL_X) + 2,
            .y1 = @as(i32, PANEL_Y) + 2,
            .x2 = @as(i32, PANEL_X) + @as(i32, PANEL_W) - 3,
            .y2 = @as(i32, PANEL_Y) + @as(i32, PANEL_H) - 3,
        };
        const panel_text_max_w: u16 = PANEL_W - 12;

        if (items.len > 0) {
            const item = items[self.selected_idx];
            // Commodity sprite icon from COMMSTUF.IFF
            if (self.icons.get(item.id)) |icon| {
                fb.blitSprite(icon, @as(i32, PANEL_X) + 78, @as(i32, PANEL_Y) + 32);
            }
            if (small_font) |font| {
                // Commodity title
                drawFittedClipped(fb, font, PANEL_X + 6, PANEL_Y + 4, panel_text_max_w, item.name, highlight_idx, panel_clip);

                var line_buf: [48]u8 = undefined;
                const price_str = std.fmt.bufPrint(&line_buf, "Price: {d}", .{item.price}) catch "";
                drawFittedClipped(fb, font, PANEL_X + 6, PANEL_Y + 56, panel_text_max_w, price_str, bright_idx, panel_clip);

                const cid: tractor_cargo.CommodityId = @truncate(item.id);
                const held = cargo.getQuantity(cid);
                const qty_str = std.fmt.bufPrint(&line_buf, "Qty: {d}  Free: {d}", .{ held, cargo.freeSpace() }) catch "";
                drawFittedClipped(fb, font, PANEL_X + 6, PANEL_Y + 68, panel_text_max_w, qty_str, accent_idx, panel_clip);

                const cred_str = std.fmt.bufPrint(&line_buf, "Credits: {d}", .{credits}) catch "";
                drawFittedClipped(fb, font, PANEL_X + 6, PANEL_Y + 80, panel_text_max_w, cred_str, highlight_idx, panel_clip);
            }
        } else if (small_font) |font| {
            var line_buf: [48]u8 = undefined;
            const cred_str = std.fmt.bufPrint(&line_buf, "Credits: {d}", .{credits}) catch "";
            drawFittedClipped(fb, font, PANEL_X + 6, PANEL_Y + 68, panel_text_max_w, cred_str, highlight_idx, panel_clip);
            const cap_str = std.fmt.bufPrint(&line_buf, "Cargo Free: {d}", .{cargo.freeSpace()}) catch "";
            drawFittedClipped(fb, font, PANEL_X + 6, PANEL_Y + 80, panel_text_max_w, cap_str, accent_idx, panel_clip);
        }

        // Action button: BUY 1 / SELL 1
        fb.fillRect(@intCast(ACT_BTN_X1), @intCast(ACT_BTN_Y1), @intCast(ACT_BTN_X2 - ACT_BTN_X1 + 1), @intCast(ACT_BTN_Y2 - ACT_BTN_Y1 + 1), btn_idx);
        drawBorder(fb, @intCast(ACT_BTN_X1), @intCast(ACT_BTN_Y1), @intCast(ACT_BTN_X2 - ACT_BTN_X1 + 1), @intCast(ACT_BTN_Y2 - ACT_BTN_Y1 + 1), bright_idx);
        if (small_font) |font| {
            const btn_lbl = if (self.mode == .buy) "BUY 1" else "SELL 1";
            const tw = font.measureText(btn_lbl);
            const bx: u16 = @intCast(ACT_BTN_X1 + @divTrunc((ACT_BTN_X2 - ACT_BTN_X1 + 1) - @as(i16, @intCast(tw)), 2));
            _ = font.drawTextColored(fb, bx, @intCast(ACT_BTN_Y1 + 4), btn_lbl, bright_idx);
        }

        // Status banner ("Thank You", "INSUFFICIENT CREDIT", etc.)
        if (self.status_len > 0) {
            if (opt_font) |font| {
                options_scene.renderHoverLabel(fb, font, palette, self.statusText());
            } else if (small_font) |font| {
                _ = font.drawTextColored(fb, 90, 180, self.statusText(), highlight_idx);
            }
        } else {
            const lbl = self.hoverLabel(mx, my);
            if (lbl.len > 0) {
                if (opt_font) |font| {
                    options_scene.renderHoverLabel(fb, font, palette, lbl);
                }
            }
        }

        // Crosshair cursor
        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (cursor) |c| {
                options_scene.renderCrosshair(fb, c, palette, mx, my);
            }
        }
    }
};

fn drawFittedClipped(
    fb: *framebuffer_mod.Framebuffer,
    font: *const text_mod.Font,
    x: i32,
    y: i32,
    max_w: u16,
    text: []const u8,
    color: u8,
    clip: framebuffer_mod.ClipRect,
) void {
    var f = font.*;
    if (f.measureText(text) > max_w) f.spacing = 0;
    _ = f.drawTextColoredClipped(fb, x, y, text, color, clip);
}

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

const testing_helpers = @import("../testing.zig");

test "CommodityExchangeUI buy and sell updates credits and cargo" {
    const allocator = std.testing.allocator;
    const data = try testing_helpers.loadFixture(allocator, "test_commodities.bin");
    defer allocator.free(data);

    const registry = try commodities_mod.parseCommodities(allocator, data);
    var ui = CommodityExchangeUI{
        .base_type_id = 0x27,
        .icons = .{ .icons = @splat(null), .allocator = allocator },
        .registry = registry,
        .allocator = allocator,
    };
    defer ui.deinit();

    var credits: i32 = 1000;
    var cargo = tractor_cargo.CargoHold.init(20);

    // Buy 1 unit of first available commodity (Grain, price 7)
    ui.executeTransaction(&credits, &cargo);
    try std.testing.expectEqual(@as(i32, 993), credits);
    try std.testing.expectEqual(@as(u16, 1), cargo.used);
    try std.testing.expectEqualStrings("Thank You", ui.statusText());

    // Switch to Sell mode via click on SELL button (32..54, 77..85)
    try std.testing.expectEqual(ActionResult.none, ui.handleClick(40, 80, &credits, &cargo));
    try std.testing.expectEqual(Mode.sell, ui.mode);

    // Sell 1 unit via click on action button
    try std.testing.expectEqual(ActionResult.none, ui.handleClick(230, 102, &credits, &cargo));
    try std.testing.expectEqual(@as(i32, 1000), credits);
    try std.testing.expectEqual(@as(u16, 0), cargo.used);

    // Clicking bottom Exit strip returns .exit
    try std.testing.expectEqual(ActionResult.exit, ui.handleClick(160, 185, &credits, &cargo));
}

test "CommodityExchangeUI right panel clips text inside panel border" {
    const allocator = std.testing.allocator;
    const data = try testing_helpers.loadFixture(allocator, "test_commodities.bin");
    defer allocator.free(data);

    const registry = try commodities_mod.parseCommodities(allocator, data);
    var ui = CommodityExchangeUI{
        .base_type_id = 0x27,
        .icons = .{ .icons = @splat(null), .allocator = allocator },
        .registry = registry,
        .allocator = allocator,
    };
    defer ui.deinit();

    // Build a wide synthetic 8x8 font covering printable ASCII to stress-test clipping
    var glyphs = try allocator.alloc(?text_mod.Font.Glyph, 128);
    @memset(glyphs, null);
    for (32..127) |ch| {
        const px = try allocator.alloc(u8, 8 * 8);
        @memset(px, 15);
        glyphs[ch] = .{ .width = 8, .height = 8, .y1 = 7, .pixels = px };
    }
    var wide_font = text_mod.Font{
        .glyphs = glyphs,
        .first_char = 0,
        .line_height = 8,
        .max_ascent = 7,
        .spacing = 1,
        .allocator = allocator,
    };
    defer wide_font.deinit();

    var test_pal = pal.Palette{
        .header = .{ 0, 0, 0, 0 },
        .colors = @splat(.{ .r = 0, .g = 0, .b = 0 }),
    };
    test_pal.colors[15] = .{ .r = 255, .g = 255, .b = 255 };
    test_pal.colors[2] = .{ .r = 60, .g = 220, .b = 60 };
    test_pal.colors[6] = .{ .r = 235, .g = 210, .b = 60 };
    test_pal.colors[7] = .{ .r = 130, .g = 140, .b = 160 };

    var fb = framebuffer_mod.Framebuffer.create();
    var cargo = tractor_cargo.CargoHold.init(999);
    _ = cargo.addCargo(0, 500);
    ui.render(&fb, &test_pal, &wide_font, null, null, -1, -1, 99_999_999, &cargo);

    // No pixel to the right of PANEL_X + PANEL_W should be written by text overflow
    for (PANEL_Y .. PANEL_Y + PANEL_H) |y| {
        for (PANEL_X + PANEL_W .. framebuffer_mod.WIDTH) |x| {
            try std.testing.expectEqual(@as(u8, 0), fb.getPixel(@intCast(x), @intCast(y)));
        }
    }
}

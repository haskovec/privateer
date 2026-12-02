//! Interactive close-up Bar & NPC Conversation Scene for Wing Commander: Privateer.
//!
//! Renders full-screen 320x200 close-up conversations using Origin's real assets:
//!   - `OPTIONS/CU.IFF` + `OPTIONS/CU.PAK` (30 close-up bar/guild/office backgrounds
//!     with 128-color lower palettes `0..127`)
//!   - `OPTIONS/FACES.IFF` + `OPTIONS/STATFACE.PAK` (15 animated characters with
//!     `UNIF`, `HEAD`, blinking `EYES`, lip-synced `MOTH`, and 128-color upper
//!     palette `128..255`)
//!   - `CONV/*.PFC` binary dialogue scripts (with `$NM`/`$CS` token expansion and
//!     interactive `0x07` YES / `0x05` NO choices)
//!   - `CONV/*.VPK` / `*.VPF` voice packs via `ConversationVoice` + `AudioPlayer`
//!   - `CONV/RUMORS.IFF`, `BASERUMR.IFF`, `GENRUMOR.IFF`, `BUZZOFF.IFF` rumor tables

const std = @import("std");
const iff = @import("../formats/iff.zig");
const pak = @import("../formats/pak.zig");
const pal = @import("../formats/pal.zig");
const tre = @import("../formats/tre.zig");
const vpk = @import("../formats/vpk.zig");
const sprite_mod = @import("../formats/sprite.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const options_scene = @import("../game/options_scene.zig");
const audio_mod = @import("../audio/audio.zig");
const conversations = @import("conversations.zig");
const conv_audio = @import("conversation_audio.zig");
const rumors = @import("rumors.zig");
const sdl_raw = @import("../sdl.zig").raw;

pub const CU_IFF = "CU.IFF";
pub const CU_PAK = "CU.PAK";
pub const FACES_IFF = "FACES.IFF";
pub const STATFACE_PAK = "STATFACE.PAK";
pub const STATFAC2_PAK = "STATFAC2.PAK";

/// Metadata for a single close-up background in `OPTIONS/CU.IFF`.
pub const CuBgEntry = struct {
    name: [8]u8 = @splat(0),
    name_len: usize = 0,
    resource_id: u16 = 0,
    /// Borrowed slice into `CU.IFF` PALT chunk bytes.
    palt_data: []const u8 = &.{},

    pub fn nameSlice(self: *const CuBgEntry) []const u8 {
        return self.name[0..self.name_len];
    }
};

/// Parsed catalog of close-up backgrounds from `OPTIONS/CU.IFF`.
pub const CuCatalog = struct {
    entries: []CuBgEntry,
    allocator: std.mem.Allocator,

    pub fn parse(allocator: std.mem.Allocator, data: []const u8) !CuCatalog {
        var root = iff.parseFile(allocator, data) catch return error.InvalidFormat;
        defer root.deinit();

        var list: std.ArrayListUnmanaged(CuBgEntry) = .empty;
        errdefer list.deinit(allocator);

        for (root.children) |child| {
            if (!child.isContainer()) continue;
            const ft = child.form_type orelse continue;
            if (!std.mem.eql(u8, &ft, "CUBG")) continue;

            const shap = child.findChild("SHAP".*) orelse continue;
            if (shap.data.len < 10) continue;

            var entry = CuBgEntry{
                .resource_id = std.mem.readInt(u16, shap.data[8..10], .little),
            };
            const name_end = std.mem.indexOfScalar(u8, shap.data[0..8], 0) orelse 8;
            @memcpy(entry.name[0..name_end], shap.data[0..name_end]);
            entry.name_len = name_end;

            if (child.findChild("PALT".*)) |palt| {
                entry.palt_data = palt.data;
            }
            try list.append(allocator, entry);
        }

        return .{
            .entries = try list.toOwnedSlice(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *CuCatalog) void {
        self.allocator.free(self.entries);
    }

    /// Find a close-up background by exact name (case-insensitive), resolving
    /// `randcu_1..3` to the current base type's bar close-up artwork.
    pub fn find(self: *const CuCatalog, raw_name: []const u8, base_type: u8) ?CuBgEntry {
        var resolved_buf: [16]u8 = undefined;
        const lookup_name = resolveRandomCuName(&resolved_buf, raw_name, base_type);

        for (self.entries) |e| {
            if (std.ascii.eqlIgnoreCase(e.nameSlice(), lookup_name)) return e;
        }
        // Fallback to first bar background (`dbbarcu1`)
        for (self.entries) |e| {
            if (std.ascii.eqlIgnoreCase(e.nameSlice(), "dbbarcu1")) return e;
        }
        return if (self.entries.len > 0) self.entries[0] else null;
    }
};

/// Map `randcu_1` / `randcu_2` / `randcu_3` to the appropriate bar close-up background
/// name in `CU.IFF` for the current base type.
pub fn resolveRandomCuName(buf: *[16]u8, raw_name: []const u8, base_type: u8) []const u8 {
    if (std.ascii.startsWithIgnoreCase(raw_name, "randcu_")) {
        const suffix_char: u8 = if (raw_name.len >= 8 and raw_name[7] >= '1' and raw_name[7] <= '3')
            raw_name[7]
        else
            '1';
        const prefix: []const u8 = switch (base_type) {
            1 => "pbarcu", // Pleasure (e.g. Jolson)
            2 => "drbarcu", // Refinery
            3 => "dmbarcu", // Mining (e.g. Achilles)
            4 => "dbbarcu", // Agricultural
            5 => "kbarcu", // Pirate
            6 => "dzbarcu", // Major hub / Military (New Detroit, New Constantinople, Oxford, Perry)
            else => "dbbarcu",
        };
        return std.fmt.bufPrint(buf, "{s}{c}", .{ prefix, suffix_char }) catch "dbbarcu1";
    }
    return raw_name;
}

/// Character face definition parsed from `OPTIONS/FACES.IFF`.
///
/// In `FACES.IFF`, `DATA[12..24]` holds three `(dx, dy)` i16 pairs:
///   - `eyes_dx, eyes_dy`:   `EYES` offset relative to `HEAD` origin
///   - `mouth_dx, mouth_dy`: `MOTH` offset relative to `HEAD` origin
///   - `neck_dx, neck_dy`:   `HEAD` offset relative to `UNIF` at `(160, 90)`,
///                           so `HEAD` is placed at `(160 - neck_dx, 90 - neck_dy)`
pub const FaceDef = struct {
    name: [12]u8 = @splat(0),
    name_len: usize = 0,
    eyes_dx: i16 = 0,
    eyes_dy: i16 = 32,
    mouth_dx: i16 = 0,
    mouth_dy: i16 = 52,
    neck_dx: i16 = 0,
    neck_dy: i16 = 50,
    head_res: ?u16 = null,
    eyes_res: ?u16 = null,
    mouth_res: ?u16 = null,
    unif_res: ?u16 = null,
    hand_res: ?u16 = null,
    /// True when the `FORM:SHAP` entry carries a Righteous Fire `NEWF` marker chunk,
    /// meaning its resource IDs reside in `STATFAC2.PAK` instead of `STATFACE.PAK`.
    use_new_faces: bool = false,

    pub fn nameSlice(self: *const FaceDef) []const u8 {
        return self.name[0..self.name_len];
    }
};

/// Parsed catalog of animated NPC portraits from `OPTIONS/FACES.IFF`.
pub const FaceCatalog = struct {
    /// Borrowed 388-byte PALT chunk (palette entries 128..255).
    palt_data: []const u8,
    faces: []FaceDef,
    allocator: std.mem.Allocator,

    pub fn parse(allocator: std.mem.Allocator, data: []const u8) !FaceCatalog {
        var root = iff.parseFile(allocator, data) catch return error.InvalidFormat;
        defer root.deinit();

        var palt_data: []const u8 = &.{};
        var list: std.ArrayListUnmanaged(FaceDef) = .empty;
        errdefer list.deinit(allocator);

        for (root.children) |child| {
            if (!child.isContainer()) {
                if (std.mem.eql(u8, &child.tag, "PALT")) {
                    palt_data = child.data;
                }
                continue;
            }
            const ft = child.form_type orelse continue;
            if (!std.mem.eql(u8, &ft, "SHAP")) continue;

            const data_chunk = child.findChild("DATA".*) orelse continue;
            if (data_chunk.data.len < 24) continue;

            var def = FaceDef{};
            const name_end = std.mem.indexOfScalar(u8, data_chunk.data[0..12], 0) orelse 12;
            @memcpy(def.name[0..name_end], data_chunk.data[0..name_end]);
            def.name_len = name_end;

            def.eyes_dx = std.mem.readInt(i16, data_chunk.data[12..14], .little);
            def.eyes_dy = std.mem.readInt(i16, data_chunk.data[14..16], .little);
            def.mouth_dx = std.mem.readInt(i16, data_chunk.data[16..18], .little);
            def.mouth_dy = std.mem.readInt(i16, data_chunk.data[18..20], .little);
            def.neck_dx = std.mem.readInt(i16, data_chunk.data[20..22], .little);
            def.neck_dy = std.mem.readInt(i16, data_chunk.data[22..24], .little);

            if (child.findChild("HEAD".*)) |c| if (c.data.len >= 2) {
                def.head_res = std.mem.readInt(u16, c.data[0..2], .little);
            };
            if (child.findChild("EYES".*)) |c| if (c.data.len >= 2) {
                def.eyes_res = std.mem.readInt(u16, c.data[0..2], .little);
            };
            if (child.findChild("MOTH".*)) |c| if (c.data.len >= 2) {
                def.mouth_res = std.mem.readInt(u16, c.data[0..2], .little);
            };
            if (child.findChild("UNIF".*)) |c| if (c.data.len >= 2) {
                def.unif_res = std.mem.readInt(u16, c.data[0..2], .little);
            };
            if (child.findChild("HAND".*)) |c| if (c.data.len >= 2) {
                def.hand_res = std.mem.readInt(u16, c.data[0..2], .little);
            };
            def.use_new_faces = child.findChild("NEWF".*) != null;

            try list.append(allocator, def);
        }

        return .{
            .palt_data = palt_data,
            .faces = try list.toOwnedSlice(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *FaceCatalog) void {
        self.allocator.free(self.faces);
    }

    /// Pool of named bar faces used for `rand_npc` bartenders and patrons.
    const RAND_POOL = [_][]const u8{ "roman", "salman", "taryn", "sandra", "monte", "tayla", "miggs" };

    /// Resolve a PFC speaker name to a `FaceDef` that has actual `STATFACE.PAK` sprites.
    /// Generic random speakers (`rand_npc` / `random*`) map deterministically into `RAND_POOL`;
    /// named speakers (including `pc`) require an exact match and never substitute a random NPC.
    pub fn findForSpeaker(self: *const FaceCatalog, speaker: []const u8, variant_seed: usize) ?FaceDef {
        const is_random = std.ascii.eqlIgnoreCase(speaker, "rand_npc") or
            std.ascii.startsWithIgnoreCase(speaker, "random");
        const lookup: []const u8 = if (is_random)
            RAND_POOL[variant_seed % RAND_POOL.len]
        else
            speaker;

        for (self.faces) |f| {
            if (f.head_res != null and std.ascii.eqlIgnoreCase(f.nameSlice(), lookup)) {
                return f;
            }
        }
        if (!is_random) return null;

        for (self.faces) |f| {
            if (f.head_res != null) return f;
        }
        return null;
    }
};

/// Human-friendly speaker name shown on the subtitle bar.
pub fn speakerDisplayName(speaker: []const u8, pilot_callsign: []const u8, fallback_title: []const u8) []const u8 {
    if (std.ascii.eqlIgnoreCase(speaker, "pc")) {
        return if (pilot_callsign.len > 0) pilot_callsign else "You";
    }
    if (std.ascii.eqlIgnoreCase(speaker, "merchguy")) return "Merchants' Guild";
    if (std.ascii.eqlIgnoreCase(speaker, "mercgirl")) return "Mercenaries' Guild";
    if (std.ascii.eqlIgnoreCase(speaker, "monte")) return "Sandoval";
    if (std.ascii.eqlIgnoreCase(speaker, "sandra")) return "Sandra Goodin";
    if (std.ascii.eqlIgnoreCase(speaker, "taryn")) return "Taryn Cross";
    if (std.ascii.eqlIgnoreCase(speaker, "lynn")) return "Lynn Murphy";
    if (std.ascii.eqlIgnoreCase(speaker, "monkhous")) return "Dr. Monkhouse";
    if (std.ascii.eqlIgnoreCase(speaker, "tayla")) return "Tayla";
    if (std.ascii.eqlIgnoreCase(speaker, "mastersn")) return "Masterson";
    if (std.ascii.eqlIgnoreCase(speaker, "roman")) return "Roman Lynch";
    if (std.ascii.eqlIgnoreCase(speaker, "miggs")) return "Miggs";
    if (std.ascii.eqlIgnoreCase(speaker, "terrel")) return "Admiral Terrell";
    if (std.ascii.eqlIgnoreCase(speaker, "salman")) return "Patron";
    if (std.ascii.eqlIgnoreCase(speaker, "rand_npc")) {
        return if (fallback_title.len > 0) fallback_title else "Bartender";
    }
    return if (speaker.len > 0) speaker else "NPC";
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// Return ordered candidate plot/fixer `.PFC` script stems for a Bar / Office NPC hover label
/// (from `OPTIONS.IFF` `LABL`, e.g. `"Talk to Sandra Goodin"`). Covers both Original (`PRIV.TRE`)
/// and Righteous Fire (`RF.TRE`) campaign script names.
pub fn barFixerScriptCandidates(label: []const u8) []const []const u8 {
    if (containsIgnoreCase(label, "Sandra") or containsIgnoreCase(label, "Goodin")) return &.{ "S7MAC1", "S10MAC1" };
    if (containsIgnoreCase(label, "Sandoval")) return &.{"S0MAC1"};
    if (containsIgnoreCase(label, "Tayla")) return &.{"S1MAC1"};
    if (containsIgnoreCase(label, "Roman") or containsIgnoreCase(label, "Lynch")) return &.{"S2MAC1"};
    if (containsIgnoreCase(label, "Masterson")) return &.{ "S3MAC1", "S11MAC1" };
    if (containsIgnoreCase(label, "Lynn") or containsIgnoreCase(label, "Murphy")) return &.{"S4MAC1"};
    if (containsIgnoreCase(label, "Monkhouse")) return &.{"S4MONK"};
    if (containsIgnoreCase(label, "Taryn") or containsIgnoreCase(label, "Cross")) return &.{"S5MAC1"};
    if (containsIgnoreCase(label, "Miggs")) return &.{"MIGGS"};
    if (containsIgnoreCase(label, "Sociologist")) return &.{"S8MAC1"};
    if (containsIgnoreCase(label, "Informant")) return &.{"S9MAC1"};
    return &.{};
}

/// Resolve a Bar / Office NPC hover label to the first matching `.PFC` script stem present in `tre_index`.
pub fn resolveBarFixerScript(tre_index: *const tre.TreIndex, label: []const u8) ?[]const u8 {
    for (barFixerScriptCandidates(label)) |cand| {
        var check_buf: [24]u8 = undefined;
        const pfc_name = std.fmt.bufPrint(&check_buf, "{s}.PFC", .{cand}) catch continue;
        if (tre_index.findEntry(pfc_name) != null) return cand;
    }
    return null;
}

/// Optional ship trade-in numeric tokens expanded in `BUYFIGHT`/`BUYTUG`/`BUYMERCH.PFC`:
///   - `$U1`: trade-in value of player's current ship
///   - `$U2`: resale value of installed equipment/add-on modules
///   - `$U3`: purchase price of the new ship
///   - `$U4`: remaining credits after the trade
pub const TradeTokens = struct {
    u1_trade_in: i32 = 0,
    u2_extras: i32 = 0,
    u3_price: i32 = 0,
    u4_remaining: i32 = 0,
};

/// Expand `$NM` (player name), `$CS` (callsign), and `$BN` (base name) tokens inside a dialogue line.
pub fn expandDialogueTokens(
    buf: []u8,
    raw: []const u8,
    pilot_name: []const u8,
    pilot_callsign: []const u8,
    base_name: []const u8,
) []const u8 {
    return expandDialogueTokensWithTrade(buf, raw, pilot_name, pilot_callsign, base_name, .{});
}

/// Expand `$NM`, `$CS`, `$BN`, and ship-dealer `$U1`..`$U4` tokens inside a dialogue line.
pub fn expandDialogueTokensWithTrade(
    buf: []u8,
    raw: []const u8,
    pilot_name: []const u8,
    pilot_callsign: []const u8,
    base_name: []const u8,
    trade: TradeTokens,
) []const u8 {
    const name = if (pilot_name.len > 0) pilot_name else "Burrows";
    const callsign = if (pilot_callsign.len > 0) pilot_callsign else "Grayson";
    const base = if (base_name.len > 0) base_name else "Achilles";

    var out_len: usize = 0;
    var i: usize = 0;
    while (i < raw.len and out_len < buf.len) {
        if (raw[i] == '$' and i + 2 < raw.len) {
            const code = raw[i + 1 .. i + 3];
            var num_buf: [20]u8 = undefined;
            const replacement: ?[]const u8 = if (std.ascii.eqlIgnoreCase(code, "NM"))
                name
            else if (std.ascii.eqlIgnoreCase(code, "CS"))
                callsign
            else if (std.ascii.eqlIgnoreCase(code, "BN"))
                base
            else if (std.ascii.eqlIgnoreCase(code, "U1"))
                std.fmt.bufPrint(&num_buf, "{d}", .{trade.u1_trade_in}) catch "0"
            else if (std.ascii.eqlIgnoreCase(code, "U2"))
                std.fmt.bufPrint(&num_buf, "{d}", .{trade.u2_extras}) catch "0"
            else if (std.ascii.eqlIgnoreCase(code, "U3"))
                std.fmt.bufPrint(&num_buf, "{d}", .{trade.u3_price}) catch "0"
            else if (std.ascii.eqlIgnoreCase(code, "U4"))
                std.fmt.bufPrint(&num_buf, "{d}", .{trade.u4_remaining}) catch "0"
            else
                null;

            if (replacement) |rep| {
                const n = @min(rep.len, buf.len - out_len);
                @memcpy(buf[out_len .. out_len + n], rep[0..n]);
                out_len += n;
                i += 3;
                continue;
            }
        }
        buf[out_len] = raw[i];
        out_len += 1;
        i += 1;
    }
    return buf[0..out_len];
}

/// Pick a real bar rumor `.PFC` script stem from the active TRE using
/// `BASERUMR.IFF`, `GENRUMOR.IFF`, `SERRUM0.IFF`, and `BUZZOFF.IFF`.
pub fn pickBarRumorStem(
    allocator: std.mem.Allocator,
    tre_index: *const tre.TreIndex,
    tre_data: []const u8,
    base_type: u8,
    seed: u64,
    out_buf: *[16]u8,
) []const u8 {
    var prng = std.Random.DefaultPrng.init(if (seed == 0) 1 else seed);
    const rand = prng.random();

    // BASERUMR.IFF maps base types 1..5 (Pleasure, Refinery, Mining, Agricultural, Pirate).
    // Type 6 hubs (New Detroit, New Constantinople, Oxford, Perry Naval Base) use general/series rumors directly.
    const has_base_rumors = base_type >= 1 and base_type <= 5;
    const roll = rand.intRangeLessThan(u32, 0, 100);
    const table_candidates: [3][]const u8 = if (has_base_rumors and roll < 50)
        .{ "BASERUMR.IFF", "GENRUMOR.IFF", "BUZZOFF.IFF" }
    else if (roll < 85)
        .{ "GENRUMOR.IFF", if (has_base_rumors) "BASERUMR.IFF" else "SERRUM0.IFF", "BUZZOFF.IFF" }
    else
        .{ "SERRUM0.IFF", "GENRUMOR.IFF", "BUZZOFF.IFF" };

    for (table_candidates) |table_name| {
        if (resolveStemFromTable(allocator, tre_index, tre_data, table_name, base_type, rand, out_buf)) |stem| {
            return stem;
        }
    }
    return "GENRUM1";
}

fn resolveStemFromTable(
    allocator: std.mem.Allocator,
    tre_index: *const tre.TreIndex,
    tre_data: []const u8,
    table_filename: []const u8,
    base_type: u8,
    rand: std.Random,
    out_buf: *[16]u8,
) ?[]const u8 {
    const entry = tre_index.findEntry(table_filename) orelse return null;
    const raw = tre.extractFileData(tre_data, entry.offset, entry.size) catch return null;
    var table = conversations.parseRumorTable(allocator, raw) catch return null;
    defer table.deinit();

    // BASERUMR.IFF maps base_type (1..5) directly to BASE:<name> redirect; return null if unmapped
    const chosen: conversations.ConvReference = if (std.ascii.eqlIgnoreCase(table_filename, "BASERUMR.IFF"))
        table.get(@as(usize, base_type)) orelse return null
    else
        rumors.selectFromTable(&table, rand) orelse return null;

    if (chosen.isBase()) {
        var sub_buf: [20]u8 = undefined;
        const sub_iff = std.fmt.bufPrint(&sub_buf, "{s}.IFF", .{chosen.nameStr()}) catch return null;
        return resolveStemFromTable(allocator, tre_index, tre_data, sub_iff, base_type, rand, out_buf);
    }

    const stem = chosen.nameStr();
    if (stem.len == 0 or stem.len > out_buf.len) return null;
    var pfc_check: [24]u8 = undefined;
    const pfc_name = std.fmt.bufPrint(&pfc_check, "{s}.PFC", .{stem}) catch return null;
    if (tre_index.findEntry(pfc_name) == null) return null;
    @memcpy(out_buf[0..stem.len], stem);
    return out_buf[0..stem.len];
}

/// Playback phase of an interactive conversation.
pub const Phase = enum {
    main,
    awaiting_choice,
    yes_branch,
    no_branch,
    done,
};

/// Result of a key press or mouse click.
pub const InputResult = enum {
    continue_conv,
    finished,
};

/// Choice button hitboxes in 320x200 coordinates.
pub const YES_BTN = struct {
    pub const x1: i16 = 74;
    pub const y1: i16 = 179;
    pub const x2: i16 = 148;
    pub const y2: i16 = 195;

    pub fn contains(px: i16, py: i16) bool {
        return px >= x1 and px <= x2 and py >= y1 and py <= y2;
    }
};

pub const NO_BTN = struct {
    pub const x1: i16 = 172;
    pub const y1: i16 = 179;
    pub const x2: i16 = 246;
    pub const y2: i16 = 195;

    pub fn contains(px: i16, py: i16) bool {
        return px >= x1 and px <= x2 and py >= y1 and py <= y2;
    }
};

/// Active close-up Bar/NPC conversation controller with portraits, animation, and voice audio.
pub const ConversationScene = struct {
    allocator: std.mem.Allocator,
    script: conversations.ConversationScript,
    cu_catalog: ?CuCatalog,
    face_catalog: ?FaceCatalog,
    /// Borrowed TRE pointers (valid while ConversationScene is open).
    tre_data: []const u8,
    tre_index: *const tre.TreIndex,

    base_type: u8,
    npc_variant: usize,
    speaker_fallback: [32]u8 = @splat(0),
    speaker_fallback_len: usize = 0,
    pilot_name: [16]u8 = @splat(0),
    pilot_name_len: usize = 0,
    pilot_callsign: [12]u8 = @splat(0),
    pilot_callsign_len: usize = 0,
    base_name: [24]u8 = @splat(0),
    base_name_len: usize = 0,
    trade_tokens: TradeTokens = .{},

    // Decoded close-up background & NPC portrait sprites for the current line
    palette: pal.Palette,
    bg_sprite: ?sprite_mod.Sprite = null,
    unif_sprite: ?sprite_mod.Sprite = null,
    head_sprite: ?sprite_mod.Sprite = null,
    eyes_frames: []sprite_mod.Sprite = &.{},
    mouth_frames: []sprite_mod.Sprite = &.{},
    active_face: ?FaceDef = null,
    loaded_speaker: [16]u8 = @splat(0),
    loaded_speaker_len: usize = 0,
    loaded_costume: [16]u8 = @splat(0),
    loaded_costume_len: usize = 0,

    // Optional VPK voice pack & SDL audio player
    vpk_file: ?vpk.VpkFile = null,
    audio_player: ?audio_mod.AudioPlayer = null,

    // State & animation
    phase: Phase = .main,
    current_line: usize = 0,
    frame_tick: u32 = 0,
    line_tick: u32 = 0,
    /// True if the player accepted a Yes/No choice during this conversation.
    accepted_choice: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        tre_index: *const tre.TreIndex,
        tre_data: []const u8,
        script_stem: []const u8,
        base_type: u8,
        npc_variant: usize,
        fallback_speaker: []const u8,
        pilot_name: []const u8,
        pilot_callsign: []const u8,
        base_name: []const u8,
        enable_audio: bool,
    ) !ConversationScene {
        // Load <script_stem>.PFC from TRE
        var pfc_buf: [32]u8 = undefined;
        const pfc_name = std.fmt.bufPrint(&pfc_buf, "{s}.PFC", .{script_stem}) catch return error.InvalidFormat;
        const pfc_entry = tre_index.findEntry(pfc_name) orelse return error.ScriptNotFound;
        const pfc_raw = try tre.extractFileData(tre_data, pfc_entry.offset, pfc_entry.size);
        var script = try conversations.parseConversationScript(allocator, pfc_raw);
        errdefer script.deinit();

        // Parse CU.IFF and FACES.IFF metadata
        var cu_catalog: ?CuCatalog = null;
        if (tre_index.findEntry(CU_IFF)) |ce| {
            if (tre.extractFileData(tre_data, ce.offset, ce.size)) |cd| {
                cu_catalog = CuCatalog.parse(allocator, cd) catch null;
            } else |_| {}
        }
        errdefer if (cu_catalog) |*c| c.deinit();

        var face_catalog: ?FaceCatalog = null;
        if (tre_index.findEntry(FACES_IFF)) |fe| {
            if (tre.extractFileData(tre_data, fe.offset, fe.size)) |fd| {
                face_catalog = FaceCatalog.parse(allocator, fd) catch null;
            } else |_| {}
        }
        errdefer if (face_catalog) |*f| f.deinit();

        // Load optional voice pack (<script_stem>.VPK or <script_stem>.VPF)
        var vpk_file: ?vpk.VpkFile = null;
        if (enable_audio) {
            const exts = [_][]const u8{ ".VPK", ".VPF" };
            for (exts) |ext| {
                var vbuf: [32]u8 = undefined;
                const vname = std.fmt.bufPrint(&vbuf, "{s}{s}", .{ script_stem, ext }) catch continue;
                if (tre_index.findEntry(vname)) |ve| {
                    if (tre.extractFileData(tre_data, ve.offset, ve.size)) |vd| {
                        vpk_file = vpk.parse(allocator, vd) catch null;
                        if (vpk_file != null) break;
                    } else |_| {}
                }
            }
        }
        errdefer if (vpk_file) |*vf| vf.deinit();

        var audio_player: ?audio_mod.AudioPlayer = if (enable_audio and vpk_file != null)
            audio_mod.AudioPlayer.init() catch null
        else
            null;
        errdefer if (audio_player) |*ap| ap.deinit();

        var palette: pal.Palette = undefined;
        @memset(&palette.colors, pal.Color{ .r = 0, .g = 0, .b = 0 });
        palette.header = .{ 0, 0, 0, 0 };

        var self = ConversationScene{
            .allocator = allocator,
            .script = script,
            .cu_catalog = cu_catalog,
            .face_catalog = face_catalog,
            .tre_data = tre_data,
            .tre_index = tre_index,
            .base_type = base_type,
            .npc_variant = npc_variant,
            .palette = palette,
            .vpk_file = vpk_file,
            .audio_player = audio_player,
        };

        const fb_len = @min(fallback_speaker.len, self.speaker_fallback.len);
        @memcpy(self.speaker_fallback[0..fb_len], fallback_speaker[0..fb_len]);
        self.speaker_fallback_len = fb_len;

        const nm_len = @min(pilot_name.len, self.pilot_name.len);
        @memcpy(self.pilot_name[0..nm_len], pilot_name[0..nm_len]);
        self.pilot_name_len = nm_len;

        const cs_len = @min(pilot_callsign.len, self.pilot_callsign.len);
        @memcpy(self.pilot_callsign[0..cs_len], pilot_callsign[0..cs_len]);
        self.pilot_callsign_len = cs_len;

        const bn_len = @min(base_name.len, self.base_name.len);
        @memcpy(self.base_name[0..bn_len], base_name[0..bn_len]);
        self.base_name_len = bn_len;

        if (self.findFirstLineInBranch(.main)) |idx| {
            self.current_line = idx;
            self.phase = .main;
            self.prepareCurrentLine();
        } else {
            self.phase = .done;
        }

        return self;
    }

    pub fn deinit(self: *ConversationScene) void {
        if (self.audio_player) |*ap| {
            ap.stop();
            ap.deinit();
        }
        if (self.vpk_file) |*vf| vf.deinit();
        self.freeVisuals();
        if (self.face_catalog) |*fc| fc.deinit();
        if (self.cu_catalog) |*cc| cc.deinit();
        self.script.deinit();
    }

    fn freeVisuals(self: *ConversationScene) void {
        if (self.bg_sprite) |*s| {
            var sp = s.*;
            sp.deinit();
            self.bg_sprite = null;
        }
        if (self.unif_sprite) |*s| {
            var sp = s.*;
            sp.deinit();
            self.unif_sprite = null;
        }
        if (self.head_sprite) |*s| {
            var sp = s.*;
            sp.deinit();
            self.head_sprite = null;
        }
        for (self.eyes_frames) |*s| {
            var sp = s.*;
            sp.deinit();
        }
        if (self.eyes_frames.len > 0) {
            self.allocator.free(self.eyes_frames);
            self.eyes_frames = &.{};
        }
        for (self.mouth_frames) |*s| {
            var sp = s.*;
            sp.deinit();
        }
        if (self.mouth_frames.len > 0) {
            self.allocator.free(self.mouth_frames);
            self.mouth_frames = &.{};
        }
        self.active_face = null;
        self.loaded_speaker_len = 0;
        self.loaded_costume_len = 0;
    }

    pub fn isDone(self: *const ConversationScene) bool {
        return self.phase == .done;
    }

    /// True if the player accepted an interactive YES/NO mission offer, or completed
    /// a linear briefing script that has no YES/NO branch.
    pub fn didAcceptMissionOffer(self: *const ConversationScene) bool {
        const has_branching_choice = self.script.has_choice and
            (self.findFirstLineInBranch(.yes) != null or self.findFirstLineInBranch(.no) != null);
        if (has_branching_choice) return self.accepted_choice;
        return true;
    }

    pub fn currentDialogue(self: *const ConversationScene) ?conversations.DialogueLine {
        if (self.phase == .done or self.current_line >= self.script.lines.len) return null;
        return self.script.lines[self.current_line];
    }

    fn findFirstLineInBranch(self: *const ConversationScene, branch: conversations.DialogueBranch) ?usize {
        for (self.script.lines, 0..) |line, i| {
            if (line.branch == branch) return i;
        }
        return null;
    }

    fn findNextLineInBranch(self: *const ConversationScene, after: usize, branch: conversations.DialogueBranch) ?usize {
        var i = after + 1;
        while (i < self.script.lines.len) : (i += 1) {
            if (self.script.lines[i].branch == branch) return i;
        }
        return null;
    }

    fn prepareCurrentLine(self: *ConversationScene) void {
        self.line_tick = 0;
        const line = self.currentDialogue() orelse return;

        // Reload background/character visuals only when speaker or costume changes
        const same_speaker = std.ascii.eqlIgnoreCase(self.loaded_speaker[0..self.loaded_speaker_len], line.speaker);
        const same_costume = std.ascii.eqlIgnoreCase(self.loaded_costume[0..self.loaded_costume_len], line.costume);
        if (!same_speaker or !same_costume) {
            self.loadVisualsForLine(line);
        }

        // Play voice clip for this line's VPK index
        if (self.audio_player) |*ap| {
            ap.stop();
            if (self.vpk_file) |vf| {
                var cv = conv_audio.ConversationVoice.init(self.allocator, vf, ap);
                _ = cv.playLine(line.voice_index) catch {};
            }
        }
    }

    fn loadVisualsForLine(self: *ConversationScene, line: conversations.DialogueLine) void {
        self.freeVisuals();

        const spk_len = @min(line.speaker.len, self.loaded_speaker.len);
        @memcpy(self.loaded_speaker[0..spk_len], line.speaker[0..spk_len]);
        self.loaded_speaker_len = spk_len;

        const cos_len = @min(line.costume.len, self.loaded_costume.len);
        @memcpy(self.loaded_costume[0..cos_len], line.costume[0..cos_len]);
        self.loaded_costume_len = cos_len;

        // 1. Load close-up background + lower half-palette (0..127)
        if (self.cu_catalog) |*cat| {
            if (cat.find(line.costume, self.base_type)) |bg_def| {
                if (bg_def.palt_data.len >= 4) {
                    pal.applyMoviePalette(&self.palette, bg_def.palt_data) catch {};
                }
                if (self.tre_index.findEntry(CU_PAK)) |ce| {
                    if (tre.extractFileData(self.tre_data, ce.offset, ce.size)) |cu_bytes| {
                        if (pak.parse(self.allocator, cu_bytes)) |cu_pak_val| {
                            var cu_pak = cu_pak_val;
                            defer cu_pak.deinit();
                            if (cu_pak.getResource(bg_def.resource_id)) |res| {
                                if (scene_renderer.parseScenePack(self.allocator, res)) |pack_val| {
                                    var pack = pack_val;
                                    defer pack.deinit();
                                    self.bg_sprite = pack.decodeSprite(self.allocator, 0) catch null;
                                } else |_| {}
                            } else |_| {}
                        } else |_| {}
                    } else |_| {}
                }
            }
        }

        // 2. Apply FACES.IFF upper half-palette (128..255) & decode character sprites
        if (self.face_catalog) |*fcat| {
            if (fcat.palt_data.len >= 4) {
                pal.applyMoviePalette(&self.palette, fcat.palt_data) catch {};
            }
            if (fcat.findForSpeaker(line.speaker, self.npc_variant)) |fdef| {
                self.active_face = fdef;
                const pak_name: []const u8 = if (fdef.use_new_faces) STATFAC2_PAK else STATFACE_PAK;
                const pak_entry = self.tre_index.findEntry(pak_name) orelse self.tre_index.findEntry(STATFACE_PAK);
                if (pak_entry) |se| {
                    if (tre.extractFileData(self.tre_data, se.offset, se.size)) |sf_bytes| {
                        if (pak.parse(self.allocator, sf_bytes)) |sf_pak_val| {
                            var sf_pak = sf_pak_val;
                            defer sf_pak.deinit();

                            if (fdef.unif_res) |rid| self.unif_sprite = decodeSingleFrame(self.allocator, &sf_pak, rid);
                            if (fdef.head_res) |rid| self.head_sprite = decodeSingleFrame(self.allocator, &sf_pak, rid);
                            if (fdef.eyes_res) |rid| self.eyes_frames = decodeAllFrames(self.allocator, &sf_pak, rid);
                            if (fdef.mouth_res) |rid| self.mouth_frames = decodeAllFrames(self.allocator, &sf_pak, rid);
                        } else |_| {}
                    } else |_| {}
                }
            }
        }
    }

    pub fn tick(self: *ConversationScene) void {
        self.frame_tick +%= 1;
        self.line_tick +%= 1;
    }

    /// Advance to the next line or trigger YES/NO choice prompt.
    pub fn advance(self: *ConversationScene) InputResult {
        switch (self.phase) {
            .done => return .finished,
            .awaiting_choice => return .continue_conv,
            .main => {
                if (self.findNextLineInBranch(self.current_line, .main)) |next| {
                    self.current_line = next;
                    self.prepareCurrentLine();
                    return .continue_conv;
                }
                if (self.script.has_choice and
                    (self.findFirstLineInBranch(.yes) != null or self.findFirstLineInBranch(.no) != null))
                {
                    self.phase = .awaiting_choice;
                    return .continue_conv;
                }
                self.phase = .done;
                return .finished;
            },
            .yes_branch => {
                if (self.findNextLineInBranch(self.current_line, .yes)) |next| {
                    self.current_line = next;
                    self.prepareCurrentLine();
                    return .continue_conv;
                }
                self.phase = .done;
                return .finished;
            },
            .no_branch => {
                if (self.findNextLineInBranch(self.current_line, .no)) |next| {
                    self.current_line = next;
                    self.prepareCurrentLine();
                    return .continue_conv;
                }
                self.phase = .done;
                return .finished;
            },
        }
    }

    /// Select YES or NO at an interactive `0x07` choice point.
    pub fn choose(self: *ConversationScene, yes: bool) InputResult {
        if (self.phase != .awaiting_choice) return .continue_conv;
        self.accepted_choice = yes;
        const target: conversations.DialogueBranch = if (yes) .yes else .no;
        if (self.findFirstLineInBranch(target)) |idx| {
            self.phase = if (yes) .yes_branch else .no_branch;
            self.current_line = idx;
            self.prepareCurrentLine();
            return .continue_conv;
        }
        self.phase = .done;
        return .finished;
    }

    pub fn handleKey(self: *ConversationScene, key: u32) InputResult {
        if (key == sdl_raw.SDLK_ESCAPE) {
            self.phase = .done;
            return .finished;
        }
        if (self.phase == .awaiting_choice) {
            if (key == sdl_raw.SDLK_Y or key == sdl_raw.SDLK_1 or key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER) {
                return self.choose(true);
            }
            if (key == sdl_raw.SDLK_N or key == sdl_raw.SDLK_2) {
                return self.choose(false);
            }
            return .continue_conv;
        }
        if (key == sdl_raw.SDLK_SPACE or key == sdl_raw.SDLK_RETURN or key == sdl_raw.SDLK_KP_ENTER) {
            return self.advance();
        }
        return .continue_conv;
    }

    pub fn handleClick(self: *ConversationScene, px: i16, py: i16) InputResult {
        if (self.phase == .awaiting_choice) {
            if (YES_BTN.contains(px, py)) return self.choose(true);
            if (NO_BTN.contains(px, py)) return self.choose(false);
            return .continue_conv;
        }
        return self.advance();
    }

    /// Composite the close-up background, animated character portrait, and crisp subtitles.
    pub fn render(
        self: *const ConversationScene,
        fb: *framebuffer_mod.Framebuffer,
        font: ?*const text_mod.Font,
        cursor: ?sprite_mod.Sprite,
        mx: i16,
        my: i16,
    ) void {
        fb.clear(0);

        // 1. Close-up background (320x200 full-screen backdrop from CU.PAK)
        if (self.bg_sprite) |bg| {
            fb.blitSpriteOpaque(bg, 0, 0);
        }

        // 2. Animated character portrait (UNIF + HEAD + blinking EYES + lip-synced MOTH)
        if (self.active_face) |fdef| {
            const unif_x: i16 = 160;
            const unif_y: i16 = 90;
            const head_x: i16 = unif_x - fdef.neck_dx;
            const head_y: i16 = unif_y - fdef.neck_dy;
            if (self.unif_sprite) |unif| {
                fb.blitSprite(unif, unif_x, unif_y);
            }
            if (self.head_sprite) |head| {
                fb.blitSprite(head, head_x, head_y);
            }
            if (self.eyes_frames.len > 0) {
                // Blink briefly every ~3.5 seconds
                const blinking = (self.frame_tick % 210) >= 202;
                const eye_idx: usize = if (blinking and self.eyes_frames.len > 1) 1 else 0;
                fb.blitSprite(self.eyes_frames[eye_idx], head_x + fdef.eyes_dx, head_y + fdef.eyes_dy);
            }
            if (self.mouth_frames.len > 0) {
                const voice_active = if (self.audio_player) |*ap| ap.isPlaying() else false;
                const talking = (self.phase != .awaiting_choice) and (voice_active or self.line_tick < 140);
                const mouth_idx: usize = if (talking and self.mouth_frames.len > 1)
                    ((self.frame_tick / 5) % @min(self.mouth_frames.len, 6))
                else
                    0;
                fb.blitSprite(self.mouth_frames[mouth_idx], head_x + fdef.mouth_dx, head_y + fdef.mouth_dy);
            }
        }

        // 3. Bottom subtitle panel (y=144..199)
        const dark_idx = options_scene.findDarkestColor(&self.palette);
        const bright_idx = options_scene.findBrightestColor(&self.palette);
        const gold_idx = findGoldColor(&self.palette);

        fb.fillRect(4, 144, 312, 54, dark_idx);
        fb.fillRect(4, 144, 312, 1, gold_idx);
        fb.fillRect(4, 197, 312, 1, gold_idx);
        fb.fillRect(4, 144, 1, 54, gold_idx);
        fb.fillRect(315, 144, 1, 54, gold_idx);

        if (font) |f| {
            if (self.currentDialogue()) |line| {
                const speaker_label = speakerDisplayName(
                    line.speaker,
                    self.pilot_callsign[0..self.pilot_callsign_len],
                    self.speaker_fallback[0..self.speaker_fallback_len],
                );
                _ = f.drawTextColored(fb, 10, 148, speaker_label, gold_idx);

                var expanded_buf: [320]u8 = undefined;
                const expanded = expandDialogueTokensWithTrade(
                    &expanded_buf,
                    line.text,
                    self.pilot_name[0..self.pilot_name_len],
                    self.pilot_callsign[0..self.pilot_callsign_len],
                    self.base_name[0..self.base_name_len],
                    self.trade_tokens,
                );

                // Word-wrap across up to 3 lines inside x=10..310
                drawWrappedSubtitle(fb, f, 10, 159, 298, expanded, bright_idx, 3);

                if (self.phase == .awaiting_choice) {
                    const yes_hover = YES_BTN.contains(mx, my);
                    const no_hover = NO_BTN.contains(mx, my);
                    drawChoiceBtn(fb, f, YES_BTN.x1, YES_BTN.y1, YES_BTN.x2, YES_BTN.y2, "[Y] YES", yes_hover, gold_idx, bright_idx);
                    drawChoiceBtn(fb, f, NO_BTN.x1, NO_BTN.y1, NO_BTN.x2, NO_BTN.y2, "[N] NO", no_hover, gold_idx, bright_idx);
                } else {
                    const hint = "[Click / Space]";
                    const hw = f.measureText(hint);
                    _ = f.drawTextColored(fb, 310 -| hw, 188, hint, gold_idx);
                }
            }
        }

        // Crosshair cursor
        if (mx >= 0 and mx < framebuffer_mod.WIDTH and my >= 0 and my < framebuffer_mod.HEIGHT) {
            if (cursor) |c| {
                options_scene.renderCrosshair(fb, c, &self.palette, mx, my);
            }
        }
    }
};

fn decodeSingleFrame(allocator: std.mem.Allocator, pak_file: *const pak.PakFile, res_id: u16) ?sprite_mod.Sprite {
    const res = pak_file.getResource(res_id) catch return null;
    var pack = scene_renderer.parseScenePack(allocator, res) catch return null;
    defer pack.deinit();
    if (pack.spriteCount() == 0) return null;
    return pack.decodeSprite(allocator, 0) catch null;
}

fn decodeAllFrames(allocator: std.mem.Allocator, pak_file: *const pak.PakFile, res_id: u16) []sprite_mod.Sprite {
    const res = pak_file.getResource(res_id) catch return &.{};
    var pack = scene_renderer.parseScenePack(allocator, res) catch return &.{};
    defer pack.deinit();
    const n = pack.spriteCount();
    if (n == 0) return &.{};

    var frames = allocator.alloc(sprite_mod.Sprite, n) catch return &.{};
    var count: usize = 0;
    for (0..n) |i| {
        if (pack.decodeSprite(allocator, i)) |spr| {
            frames[count] = spr;
            count += 1;
        } else |_| {}
    }
    if (count == 0) {
        allocator.free(frames);
        return &.{};
    }
    if (count < n) {
        frames = allocator.realloc(frames, count) catch frames;
    }
    return frames;
}

fn drawChoiceBtn(
    fb: *framebuffer_mod.Framebuffer,
    f: *const text_mod.Font,
    x1: i16,
    y1: i16,
    x2: i16,
    y2: i16,
    label: []const u8,
    hovered: bool,
    gold_idx: u8,
    bright_idx: u8,
) void {
    const bx: u16 = @intCast(x1);
    const by: u16 = @intCast(y1);
    const bw: u16 = @intCast(x2 - x1 + 1);
    const bh: u16 = @intCast(y2 - y1 + 1);
    const border = if (hovered) bright_idx else gold_idx;
    fb.fillRect(bx, by, bw, 1, border);
    fb.fillRect(bx, by + bh - 1, bw, 1, border);
    fb.fillRect(bx, by, 1, bh, border);
    fb.fillRect(bx + bw - 1, by, 1, bh, border);
    const tw = f.measureText(label);
    const tx = bx + (bw -| tw) / 2;
    _ = f.drawTextColored(fb, tx, by + 4, label, border);
}

fn drawWrappedSubtitle(
    fb: *framebuffer_mod.Framebuffer,
    f: *const text_mod.Font,
    x: u16,
    start_y: u16,
    max_width: u16,
    text: []const u8,
    color: u8,
    max_lines: usize,
) void {
    var rem = text;
    var y = start_y;
    var line_num: usize = 0;

    while (rem.len > 0 and line_num < max_lines) {
        while (rem.len > 0 and rem[0] == ' ') rem = rem[1..];
        if (rem.len == 0) break;

        var last_space: usize = 0;
        var w: u16 = 0;
        var cut: usize = rem.len;
        for (rem, 0..) |ch, i| {
            const single = [1]u8{ch};
            const cw = f.measureText(&single);
            const sp: u16 = if (i > 0) f.spacing else 0;
            if (w + sp + cw > max_width) {
                cut = if (last_space > 0) last_space else if (i > 0) i else 1;
                break;
            }
            w += sp + cw;
            if (ch == ' ') last_space = i;
        }

        _ = f.drawTextColored(fb, x, y, rem[0..cut], color);
        rem = rem[cut..];
        y += @max(f.line_height + 1, 9);
        line_num += 1;
    }
}

fn findGoldColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 15;
    var best_score: i32 = -1_000_000;
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        const score: i32 = @as(i32, c.r) * 2 + @as(i32, c.g) * 2 - @as(i32, c.b) * 3;
        if (score > best_score) {
            best_score = score;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

// ── Tests ────────────────────────────────────────────────────────────

test "expandDialogueTokens replaces $NM, $CS, and $BN case-insensitively" {
    var buf: [128]u8 = undefined;
    const out = expandDialogueTokens(&buf, "$NM. Call me $CS at $BN, $nm!", "Grayson", "HUNTER", "Achilles");
    try std.testing.expectEqualStrings("Grayson. Call me HUNTER at Achilles, Grayson!", out);
}

test "expandDialogueTokensWithTrade expands $U1 through $U4 ship trade values" {
    var buf: [160]u8 = undefined;
    const out = expandDialogueTokensWithTrade(
        &buf,
        "Price $U3, trade-in $U1 + extras $U2 leaves $U4 credits.",
        "Grayson",
        "HUNTER",
        "Achilles",
        .{ .u1_trade_in = 25000, .u2_extras = 7500, .u3_price = 200000, .u4_remaining = 32500 },
    );
    try std.testing.expectEqualStrings("Price 200000, trade-in 25000 + extras 7500 leaves 32500 credits.", out);
}

test "resolveRandomCuName maps randcu_1..3 to base-type bar close-ups" {
    var buf: [16]u8 = undefined;
    try std.testing.expectEqualStrings("pbarcu1", resolveRandomCuName(&buf, "randcu_1", 1));
    try std.testing.expectEqualStrings("drbarcu2", resolveRandomCuName(&buf, "randcu_2", 2));
    try std.testing.expectEqualStrings("dmbarcu3", resolveRandomCuName(&buf, "randcu_3", 3));
    try std.testing.expectEqualStrings("dbbarcu1", resolveRandomCuName(&buf, "randcu_1", 4));
    try std.testing.expectEqualStrings("kbarcu2", resolveRandomCuName(&buf, "randcu_2", 5));
    try std.testing.expectEqualStrings("dzbarcu3", resolveRandomCuName(&buf, "randcu_3", 6));
    try std.testing.expectEqualStrings("mrchcu", resolveRandomCuName(&buf, "mrchcu", 3));
}

test "FaceCatalog.findForSpeaker does not swap random NPC face onto missing named speaker or pc" {
    var roman = FaceDef{ .head_res = 9 };
    @memcpy(roman.name[0..5], "roman");
    roman.name_len = 5;

    var faces = [_]FaceDef{roman};
    const cat = FaceCatalog{
        .palt_data = &.{},
        .faces = &faces,
        .allocator = std.testing.allocator,
    };

    try std.testing.expect(cat.findForSpeaker("roman", 0) != null);
    try std.testing.expect(cat.findForSpeaker("rand_npc", 0) != null);
    try std.testing.expect(cat.findForSpeaker("pc", 0) == null);
    try std.testing.expect(cat.findForSpeaker("unknown_npc", 0) == null);
}

test "speakerDisplayName formats known Privateer NPCs and PC callsign" {
    try std.testing.expectEqualStrings("HUNTER", speakerDisplayName("pc", "HUNTER", ""));
    try std.testing.expectEqualStrings("Merchants' Guild", speakerDisplayName("merchguy", "", ""));
    try std.testing.expectEqualStrings("Mercenaries' Guild", speakerDisplayName("mercgirl", "", ""));
    try std.testing.expectEqualStrings("Sandoval", speakerDisplayName("monte", "", ""));
    try std.testing.expectEqualStrings("Bartender", speakerDisplayName("rand_npc", "", "Bartender"));
}

test "barFixerScriptCandidates maps Bar NPC hover labels to their exact PFC scripts" {
    try std.testing.expectEqualStrings("S7MAC1", barFixerScriptCandidates("Talk to Sandra Goodin")[0]);
    try std.testing.expectEqualStrings("S10MAC1", barFixerScriptCandidates("Talk to Sandra Goodin")[1]);
    try std.testing.expectEqualStrings("S0MAC1", barFixerScriptCandidates("Talk to Sandoval")[0]);
    try std.testing.expectEqualStrings("S1MAC1", barFixerScriptCandidates("Talk to Tayla")[0]);
    try std.testing.expectEqualStrings("S2MAC1", barFixerScriptCandidates("Talk to Roman Lynch")[0]);
    try std.testing.expectEqualStrings("S4MAC1", barFixerScriptCandidates("Talk to Lynn Murphy")[0]);
    try std.testing.expectEqualStrings("S4MONK", barFixerScriptCandidates("Talk to Dr. Monkhouse")[0]);
    try std.testing.expectEqualStrings("S5MAC1", barFixerScriptCandidates("Talk to Taryn Cross")[0]);
    try std.testing.expectEqualStrings("MIGGS", barFixerScriptCandidates("Miggs")[0]);
    const soc = barFixerScriptCandidates("Talk to Sociologist");
    try std.testing.expectEqual(@as(usize, 1), soc.len);
    try std.testing.expectEqualStrings("S8MAC1", soc[0]);
    const inf = barFixerScriptCandidates("Talk to Informant");
    try std.testing.expectEqual(@as(usize, 1), inf.len);
    try std.testing.expectEqualStrings("S9MAC1", inf[0]);
    try std.testing.expectEqual(@as(usize, 0), barFixerScriptCandidates("Talk to Bartender").len);
}

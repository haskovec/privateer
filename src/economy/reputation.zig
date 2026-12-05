//! Faction reputation system for Wing Commander: Privateer.
//!
//! Parses ATTITUDE.IFF (FORM:ATTD) which defines initial faction dispositions,
//! the kill reputation matrix, and the hostility threshold.
//!
//! Structure:
//!   FORM:ATTD
//!     DISP (N*2 bytes: initial disposition per faction, i16 LE each)
//!     KMAT (N*N bytes: kill matrix, i8 values, row=killed faction, col=affected faction)
//!     THRS (2 bytes: hostility threshold, i16 LE)

const std = @import("std");
const iff = @import("../formats/iff.zig");
const spawning = @import("../combat/spawning.zig");

/// Filename inside `PRIV.TRE` / `RF.TRE`.
pub const ATTITUDE_IFF = "ATTITUDE.IFF";

/// Maximum number of factions supported.
pub const MAX_FACTIONS = 8;

/// Faction identifiers matching SpawnFaction ordering.
pub const Faction = enum(u8) {
    confed = 0,
    militia = 1,
    merchant = 2,
    pirate = 3,
    kilrathi = 4,
    retro = 5,
};

pub const FACTION_COUNT = 6;

pub fn factionName(f: Faction) []const u8 {
    return switch (f) {
        .confed => "Confed",
        .militia => "Militia",
        .merchant => "Merchants",
        .pirate => "Pirates",
        .kilrathi => "Kilrathi",
        .retro => "Retros",
    };
}

pub fn standingLabel(standing: i16) []const u8 {
    if (standing >= 50) return "ALLIED";
    if (standing >= 15) return "FRIEND";
    if (standing > -30) return "NEUTRAL";
    if (standing > -60) return "UNFRND";
    return "HOSTILE";
}

pub fn factionFromSpawn(sf: spawning.SpawnFaction) Faction {
    return switch (sf) {
        .confed => .confed,
        .militia => .militia,
        .merchant => .merchant,
        .pirate => .pirate,
        .kilrathi => .kilrathi,
        .retro => .retro,
    };
}

/// Map a `BASES.IFF` base type (`1..6`) to its governing faction for docking fees & hails.
pub fn factionForBaseType(base_type: u8) Faction {
    return switch (base_type) {
        5 => .pirate, // Pirate base (e.g. Oakham, Tuck's)
        6 => .confed, // Military / major hub (e.g. Perry Naval Base, New Detroit, Oxford)
        1, 2, 3, 4 => .merchant, // Pleasure, Refinery, Mining, Agricultural
        else => .militia,
    };
}

/// Authentic default Wing Commander: Privateer faction dispositions and kill matrix.
pub fn defaultAttitude() AttitudeData {
    var data = AttitudeData{
        .faction_count = FACTION_COUNT,
        .initial_dispositions = .{ 25, 25, 0, -50, -75, -50, 0, 0 },
        .kill_matrix = @splat(@splat(0)),
        .hostility_threshold = -30,
    };
    // Rows: killed faction; Cols: [confed, militia, merchant, pirate, kilrathi, retro]
    // Killing Confed
    data.kill_matrix[0][0] = -10;
    data.kill_matrix[0][1] = -6;
    data.kill_matrix[0][2] = -4;
    data.kill_matrix[0][3] = 4;
    data.kill_matrix[0][4] = 3;
    data.kill_matrix[0][5] = 2;
    // Killing Militia
    data.kill_matrix[1][0] = -6;
    data.kill_matrix[1][1] = -10;
    data.kill_matrix[1][2] = -4;
    data.kill_matrix[1][3] = 4;
    data.kill_matrix[1][5] = 2;
    // Killing Merchant
    data.kill_matrix[2][0] = -5;
    data.kill_matrix[2][1] = -5;
    data.kill_matrix[2][2] = -10;
    data.kill_matrix[2][3] = 5;
    data.kill_matrix[2][5] = 2;
    // Killing Pirate
    data.kill_matrix[3][0] = 5;
    data.kill_matrix[3][1] = 3;
    data.kill_matrix[3][2] = 2;
    data.kill_matrix[3][3] = -10;
    // Killing Kilrathi
    data.kill_matrix[4][0] = 6;
    data.kill_matrix[4][1] = 4;
    data.kill_matrix[4][2] = 3;
    data.kill_matrix[4][4] = -10;
    // Killing Retro
    data.kill_matrix[5][0] = 4;
    data.kill_matrix[5][1] = 4;
    data.kill_matrix[5][2] = 5;
    data.kill_matrix[5][5] = -10;
    return data;
}

/// Parse `ATTITUDE.IFF` when in `DISP`/`KMAT`/`THRS` format (with a populated kill matrix),
/// or fall back cleanly to `defaultAttitude()` when loading Origin's raw `AROW` table format
/// (which has no `KMAT` chunk).
pub fn parseAttitudeAuto(allocator: std.mem.Allocator, data: []const u8) AttitudeData {
    const parsed = parseAttitude(allocator, data) catch return defaultAttitude();
    var has_kmat = false;
    for (0..parsed.faction_count) |r| {
        for (0..parsed.faction_count) |c| {
            if (parsed.kill_matrix[r][c] != 0) {
                has_kmat = true;
                break;
            }
        }
        if (has_kmat) break;
    }
    if (!has_kmat) return defaultAttitude();
    return parsed;
}

/// Faction attitude data loaded from ATTITUDE.IFF.
pub const AttitudeData = struct {
    /// Number of factions in the data.
    faction_count: u8,
    /// Initial disposition toward each faction.
    initial_dispositions: [MAX_FACTIONS]i16,
    /// Kill reputation matrix: kill_matrix[killed][affected] = rep change.
    kill_matrix: [MAX_FACTIONS][MAX_FACTIONS]i8,
    /// Below this threshold, a faction becomes hostile to the player.
    hostility_threshold: i16,
};

pub const ParseError = error{
    InvalidFormat,
    MissingData,
};

fn readI16LE(data: []const u8) i16 {
    return @bitCast(std.mem.readInt(u16, data[0..2], .little));
}

/// Parse ATTITUDE.IFF (FORM:ATTD) into AttitudeData.
pub fn parseAttitude(allocator: std.mem.Allocator, data: []const u8) ParseError!AttitudeData {
    var root = iff.parseFile(allocator, data) catch return ParseError.InvalidFormat;
    defer root.deinit();

    if (!root.isContainer()) return ParseError.InvalidFormat;
    if (!std.mem.eql(u8, &root.form_type.?, "ATTD")) return ParseError.InvalidFormat;

    var result = AttitudeData{
        .faction_count = 0,
        .initial_dispositions = @splat(0),
        .kill_matrix = @splat(@splat(0)),
        .hostility_threshold = -30,
    };

    // Parse DISP (initial dispositions)
    if (root.findChild("DISP".*)) |disp| {
        const count: u8 = @intCast(@min(disp.data.len / 2, MAX_FACTIONS));
        result.faction_count = count;
        for (0..count) |i| {
            const offset = i * 2;
            result.initial_dispositions[i] = readI16LE(disp.data[offset .. offset + 2]);
        }
    } else return ParseError.MissingData;

    // Parse KMAT (kill matrix: faction_count x faction_count, i8 each)
    if (root.findChild("KMAT".*)) |kmat| {
        const n = result.faction_count;
        if (kmat.data.len >= @as(usize, n) * @as(usize, n)) {
            for (0..n) |row| {
                for (0..n) |col| {
                    result.kill_matrix[row][col] = @bitCast(kmat.data[row * n + col]);
                }
            }
        }
    }

    // Parse THRS (hostility threshold)
    if (root.findChild("THRS".*)) |thrs| {
        if (thrs.data.len >= 2) {
            result.hostility_threshold = readI16LE(thrs.data[0..2]);
        }
    }

    return result;
}

// ── Player Reputation Tracker ───────────────────────────────────────

/// Tracks the player's reputation with each faction.
pub const PlayerReputation = struct {
    /// Current standing with each faction.
    standings: [MAX_FACTIONS]i16,
    /// Attitude data (kill matrix, thresholds).
    attitude: AttitudeData,

    /// Initialize with default dispositions from attitude data.
    pub fn init(attitude: AttitudeData) PlayerReputation {
        return .{
            .standings = attitude.initial_dispositions,
            .attitude = attitude,
        };
    }

    /// Restore from saved standings (falling back to initial dispositions if all zero,
    /// e.g. for legacy saves created before live reputation tracking).
    pub fn initFromSave(attitude: AttitudeData, saved: [MAX_FACTIONS]i16) PlayerReputation {
        var all_zero = true;
        for (saved[0..FACTION_COUNT]) |s| {
            if (s != 0) {
                all_zero = false;
                break;
            }
        }
        return .{
            .standings = if (all_zero) attitude.initial_dispositions else saved,
            .attitude = attitude,
        };
    }

    /// Copy live standings back into a `SaveGameData.standings` array.
    pub fn syncToSave(self: *const PlayerReputation, dst: *[MAX_FACTIONS]i16) void {
        dst.* = self.standings;
    }

    /// Build a compact per-faction hostility array for `CombatEngine`.
    pub fn hostilityFlags(self: *const PlayerReputation) [FACTION_COUNT]bool {
        var flags: [FACTION_COUNT]bool = @splat(false);
        for (0..FACTION_COUNT) |i| {
            flags[i] = self.standings[i] < self.attitude.hostility_threshold;
        }
        return flags;
    }

    /// Get the player's current standing with a faction.
    pub fn getStanding(self: *const PlayerReputation, faction: Faction) i16 {
        return self.standings[@intFromEnum(faction)];
    }

    /// Check if a faction is hostile to the player (below threshold).
    pub fn isHostile(self: *const PlayerReputation, faction: Faction) bool {
        return self.standings[@intFromEnum(faction)] < self.attitude.hostility_threshold;
    }

    /// Apply reputation changes from killing a member of the given faction.
    pub fn applyKill(self: *PlayerReputation, killed_faction: Faction) void {
        const killed_idx = @intFromEnum(killed_faction);
        const n = self.attitude.faction_count;
        for (0..n) |i| {
            const delta: i16 = self.attitude.kill_matrix[killed_idx][i];
            self.standings[i] = std.math.clamp(
                self.standings[i] + delta,
                -100,
                100,
            );
        }
    }

    /// Directly modify standing with a faction (e.g., from mission rewards).
    pub fn modifyStanding(self: *PlayerReputation, faction: Faction, delta: i16) void {
        const idx = @intFromEnum(faction);
        self.standings[idx] = std.math.clamp(
            self.standings[idx] + delta,
            -100,
            100,
        );
    }
};

// ── Tests ───────────────────────────────────────────────────────────

const testing_helpers = @import("../testing.zig");

fn loadTestAttitude(allocator: std.mem.Allocator) !struct { attitude: AttitudeData, data: []const u8 } {
    const data = try testing_helpers.loadFixture(allocator, "test_attitude.bin");
    const attitude = parseAttitude(allocator, data) catch {
        allocator.free(data);
        return error.TestFixtureError;
    };
    return .{ .attitude = attitude, .data = data };
}

test "parseAttitude loads 6 factions" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    try std.testing.expectEqual(@as(u8, 6), loaded.attitude.faction_count);
}

test "parseAttitude initial dispositions correct" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    try std.testing.expectEqual(@as(i16, 25), loaded.attitude.initial_dispositions[0]); // Confed
    try std.testing.expectEqual(@as(i16, 25), loaded.attitude.initial_dispositions[1]); // Militia
    try std.testing.expectEqual(@as(i16, 0), loaded.attitude.initial_dispositions[2]); // Merchants
    try std.testing.expectEqual(@as(i16, -50), loaded.attitude.initial_dispositions[3]); // Pirates
    try std.testing.expectEqual(@as(i16, -75), loaded.attitude.initial_dispositions[4]); // Kilrathi
    try std.testing.expectEqual(@as(i16, -50), loaded.attitude.initial_dispositions[5]); // Retro
}

test "parseAttitude hostility threshold" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    try std.testing.expectEqual(@as(i16, -30), loaded.attitude.hostility_threshold);
}

test "parseAttitude kill matrix for killing pirate" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    // Kill pirate (index 3): Confed+5, Militia+3, Merchant+2, Pirate-10
    const pirate_row = loaded.attitude.kill_matrix[3];
    try std.testing.expectEqual(@as(i8, 5), pirate_row[0]); // Confed
    try std.testing.expectEqual(@as(i8, 3), pirate_row[1]); // Militia
    try std.testing.expectEqual(@as(i8, 2), pirate_row[2]); // Merchants
    try std.testing.expectEqual(@as(i8, -10), pirate_row[3]); // Pirates
}

test "killing pirate improves Confed reputation" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    var rep = PlayerReputation.init(loaded.attitude);
    const initial_confed = rep.getStanding(.confed);

    rep.applyKill(.pirate);

    try std.testing.expect(rep.getStanding(.confed) > initial_confed);
    try std.testing.expectEqual(initial_confed + 5, rep.getStanding(.confed));
}

test "killing pirate worsens Pirate reputation" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    var rep = PlayerReputation.init(loaded.attitude);
    const initial_pirate = rep.getStanding(.pirate);

    rep.applyKill(.pirate);

    try std.testing.expect(rep.getStanding(.pirate) < initial_pirate);
    try std.testing.expectEqual(initial_pirate - 10, rep.getStanding(.pirate));
}

test "low reputation makes faction hostile" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    var rep = PlayerReputation.init(loaded.attitude);

    // Pirates start at -50 which is below threshold -30, so hostile
    try std.testing.expect(rep.isHostile(.pirate));
    // Kilrathi start at -75, also hostile
    try std.testing.expect(rep.isHostile(.kilrathi));
    // Confed starts at +25, not hostile
    try std.testing.expect(!rep.isHostile(.confed));
    // Merchants start at 0, not hostile
    try std.testing.expect(!rep.isHostile(.merchant));
}

test "reputation can cross hostility threshold" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    var rep = PlayerReputation.init(loaded.attitude);

    // Confed starts at 25, not hostile
    try std.testing.expect(!rep.isHostile(.confed));

    // Kill enough Confed ships to cross the threshold
    // Kill Confed: Confed rep -10 each time
    // Need to go from 25 to below -30: need at least 6 kills (25 - 60 = -35)
    rep.applyKill(.confed);
    rep.applyKill(.confed);
    rep.applyKill(.confed);
    rep.applyKill(.confed);
    rep.applyKill(.confed);
    try std.testing.expect(!rep.isHostile(.confed)); // 25 - 50 = -25, not yet
    rep.applyKill(.confed);
    try std.testing.expect(rep.isHostile(.confed)); // 25 - 60 = -35, hostile!
}

test "reputation is clamped to -100..100" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    var rep = PlayerReputation.init(loaded.attitude);

    // Boost Confed a lot
    rep.modifyStanding(.confed, 200);
    try std.testing.expectEqual(@as(i16, 100), rep.getStanding(.confed));

    // Tank Confed a lot
    rep.modifyStanding(.confed, -300);
    try std.testing.expectEqual(@as(i16, -100), rep.getStanding(.confed));
}

test "modifyStanding applies direct rep changes" {
    const allocator = std.testing.allocator;
    const loaded = try loadTestAttitude(allocator);
    defer allocator.free(loaded.data);

    var rep = PlayerReputation.init(loaded.attitude);
    try std.testing.expectEqual(@as(i16, 0), rep.getStanding(.merchant));

    rep.modifyStanding(.merchant, 15);
    try std.testing.expectEqual(@as(i16, 15), rep.getStanding(.merchant));

    rep.modifyStanding(.merchant, -20);
    try std.testing.expectEqual(@as(i16, -5), rep.getStanding(.merchant));
}

test "parseAttitude rejects non-ATTD form" {
    const allocator = std.testing.allocator;
    const data = "FORM" ++ "\x00\x00\x00\x04" ++ "XXXX";
    try std.testing.expectError(ParseError.InvalidFormat, parseAttitude(allocator, data));
}

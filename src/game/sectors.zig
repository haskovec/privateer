//! Sector nav-point loader for Wing Commander: Privateer.
//!
//! Parses `DATA/SECTORS/SECTORS.IFF` (`FORM:SSSS`), which defines all 69 star
//! systems in the Gemini Sector:
//!   FORM:SSSS
//!     TABL (N * 4 bytes: u32 LE byte offset from start of SECTORS.IFF per system)
//!     [At each offset]: u32 LE record_size, followed by `FORM:SCTR`:
//!       LABL (null-terminated system name)
//!       SPHR (M * 19 bytes: nav-point and encounter spheres)
//!
//! Each 19-byte `SPHR` record encodes:
//!   [0]     sphere_id (u8)
//!   [1]     system_id (u8)
//!   [2]     flags (u8)
//!   [3..6]  x (signed 24-bit LE, Origin space units)
//!   [6]     pad (u8)
//!   [7..10] y (signed 24-bit LE)
//!   [10]    pad (u8)
//!   [11..14] z (signed 24-bit LE)
//!   [14..16] radius (u16 LE)
//!   [16]    kind (u8: 0 = nav beacon / asteroid field, 1 = base, 2 = jump point)
//!   [17]    target_id (u8: BASES.IFF index if kind==1, QUADRANT.IFF system index if kind==2, 0xFF if kind==0)
//!   [18]    nav_num (u8: 1..9 for visible Nav Map points; 0xFF for encounter trigger spheres)

const std = @import("std");
const iff = @import("../formats/iff.zig");
const flight_physics = @import("../flight/flight_physics.zig");

pub const SECTORS_IFF = "SECTORS.IFF";
pub const QUADRANT_IFF = "QUADRANT.IFF";
pub const TABLE_DAT = "TABLE.DAT";
pub const NAVMAP_IFF = "NAVMAP.IFF";
pub const JUMP_PAK = "JUMP.PAK";

/// Scale factor converting Origin 1993 space units (-60000..+60000) to flight-engine world units.
/// With 1/20.0 scaling, a 60,000-unit system spans +-3,000 flight units (takes ~2-4s on autopilot).
pub const ORIGIN_TO_FLIGHT_SCALE: f32 = 1.0 / 20.0;

pub const NavPointKind = enum(u8) {
    nav_beacon = 0,
    base = 1,
    jump_point = 2,
};

pub const NavPoint = struct {
    /// 1-based nav point number shown on the Nav Map (`Nav 1` .. `Nav 9`).
    nav_num: u8,
    kind: NavPointKind,
    /// `BASES.IFF` index for `.base`, destination `QUADRANT.IFF` system index for `.jump_point`, `0xFF` for `.nav_beacon`.
    target_id: u8,
    /// Origin 3D coordinates (signed 24-bit, typically -60000..+60000).
    orig_x: i32,
    orig_y: i32,
    orig_z: i32,
    /// Sphere trigger radius in Origin units.
    radius: u16,

    /// Convert Origin coordinates to 3D flight-engine world coordinates.
    pub fn flightPos(self: NavPoint) flight_physics.Vec3 {
        return .{
            .x = @as(f32, @floatFromInt(self.orig_x)) * ORIGIN_TO_FLIGHT_SCALE,
            .y = @as(f32, @floatFromInt(self.orig_y)) * ORIGIN_TO_FLIGHT_SCALE,
            .z = @as(f32, @floatFromInt(self.orig_z)) * ORIGIN_TO_FLIGHT_SCALE,
        };
    }
};

pub const SystemNavData = struct {
    system_id: u8,
    name: []const u8,
    nav_points: []NavPoint,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *SystemNavData) void {
        self.allocator.free(self.name);
        self.allocator.free(self.nav_points);
    }

    pub fn findBaseNav(self: *const SystemNavData, base_id: u8) ?usize {
        for (self.nav_points, 0..) |np, i| {
            if (np.kind == .base and np.target_id == base_id) return i;
        }
        return null;
    }

    pub fn findJumpNav(self: *const SystemNavData, dest_system: u8) ?usize {
        for (self.nav_points, 0..) |np, i| {
            if (np.kind == .jump_point and np.target_id == dest_system) return i;
        }
        return null;
    }
};

pub const SectorError = error{
    InvalidFormat,
    InvalidSystemIndex,
    OutOfMemory,
};

fn readSigned24LE(b: *const [3]u8) i32 {
    const raw: u32 = @as(u32, b[0]) | (@as(u32, b[1]) << 8) | (@as(u32, b[2]) << 16);
    if ((raw & 0x800000) != 0) {
        return @as(i32, @intCast(raw)) - 0x1000000;
    }
    return @intCast(raw);
}

/// Return how many systems are indexed in `SECTORS.IFF`'s `TABL` chunk.
pub fn systemCount(sectors_data: []const u8) SectorError!usize {
    if (sectors_data.len < 20) return SectorError.InvalidFormat;
    if (!std.mem.eql(u8, sectors_data[0..4], "FORM")) return SectorError.InvalidFormat;
    if (!std.mem.eql(u8, sectors_data[8..12], "SSSS")) return SectorError.InvalidFormat;
    if (!std.mem.eql(u8, sectors_data[12..16], "TABL")) return SectorError.InvalidFormat;
    const tabl_size = std.mem.readInt(u32, sectors_data[16..20], .big);
    if (20 + tabl_size > sectors_data.len) return SectorError.InvalidFormat;
    return tabl_size / 4;
}

/// Parse a single system's `FORM:SCTR` nav points directly from raw `SECTORS.IFF` bytes.
pub fn parseSystemNav(allocator: std.mem.Allocator, sectors_data: []const u8, system_id: u8) SectorError!SystemNavData {
    const count = try systemCount(sectors_data);
    if (system_id >= count) return SectorError.InvalidSystemIndex;

    const tbl_off: usize = 20 + @as(usize, system_id) * 4;
    const rec_off: usize = std.mem.readInt(u32, sectors_data[tbl_off..][0..4], .little);
    if (rec_off + 12 > sectors_data.len) return SectorError.InvalidFormat;

    const rec_size: usize = std.mem.readInt(u32, sectors_data[rec_off..][0..4], .little);
    const iff_start = rec_off + 4;
    if (iff_start + rec_size > sectors_data.len) return SectorError.InvalidFormat;

    var root = iff.parseFile(allocator, sectors_data[iff_start .. iff_start + rec_size]) catch
        return SectorError.InvalidFormat;
    defer root.deinit();

    if (!root.isContainer() or !std.mem.eql(u8, &root.form_type.?, "SCTR")) {
        return SectorError.InvalidFormat;
    }

    const labl_slice: []const u8 = if (root.findChild("LABL".*)) |labl| blk: {
        const end = std.mem.indexOfScalar(u8, labl.data, 0) orelse labl.data.len;
        break :blk labl.data[0..end];
    } else "Unknown";
    const name = allocator.dupe(u8, labl_slice) catch return SectorError.OutOfMemory;
    errdefer allocator.free(name);

    var list: std.ArrayListUnmanaged(NavPoint) = .empty;
    errdefer list.deinit(allocator);

    if (root.findChild("SPHR".*)) |sphr| {
        const stride: usize = 19;
        var pos: usize = 0;
        while (pos + stride <= sphr.data.len) : (pos += stride) {
            const rec = sphr.data[pos .. pos + stride];
            const nav_num = rec[18];
            if (nav_num == 0xFF) continue; // skip outer encounter trigger spheres

            const kind: NavPointKind = switch (rec[16]) {
                1 => .base,
                2 => .jump_point,
                else => .nav_beacon,
            };
            const np = NavPoint{
                .nav_num = nav_num,
                .kind = kind,
                .target_id = rec[17],
                .orig_x = readSigned24LE(rec[3..6]),
                .orig_y = readSigned24LE(rec[7..10]),
                .orig_z = readSigned24LE(rec[11..14]),
                .radius = std.mem.readInt(u16, rec[14..16], .little),
            };
            list.append(allocator, np) catch return SectorError.OutOfMemory;
        }
    }

    // Sort by nav_num ascending (`Nav 1` .. `Nav N`)
    const items = list.toOwnedSlice(allocator) catch return SectorError.OutOfMemory;
    std.mem.sort(NavPoint, items, {}, struct {
        fn lessThan(_: void, a: NavPoint, b: NavPoint) bool {
            return a.nav_num < b.nav_num;
        }
    }.lessThan);

    return .{
        .system_id = system_id,
        .name = name,
        .nav_points = items,
        .allocator = allocator,
    };
}

// ── Tests ────────────────────────────────────────────────────────────

test "readSigned24LE decodes positive and negative Origin space coordinates" {
    // +30,000 = 0x007530
    try std.testing.expectEqual(@as(i32, 30_000), readSigned24LE(&.{ 0x30, 0x75, 0x00 }));
    // -40,000 = 0xFF63C0
    try std.testing.expectEqual(@as(i32, -40_000), readSigned24LE(&.{ 0xC0, 0x63, 0xFF }));
    // -50,000 = 0xFF3CB0
    try std.testing.expectEqual(@as(i32, -50_000), readSigned24LE(&.{ 0xB0, 0x3C, 0xFF }));
    // 0
    try std.testing.expectEqual(@as(i32, 0), readSigned24LE(&.{ 0x00, 0x00, 0x00 }));
}

test "parseSystemNav decodes synthetic FORM:SSSS and filters encounter spheres" {
    const allocator = std.testing.allocator;

    // Build a synthetic FORM:SCTR containing LABL ("Troy\0") + 3 SPHR records (1 base, 1 jump, 1 trigger sphere)
    var sctr_body: std.ArrayListUnmanaged(u8) = .empty;
    defer sctr_body.deinit(allocator);
    try sctr_body.appendSlice(allocator, "SCTR");
    // LABL chunk (5 bytes + 1 pad)
    try sctr_body.appendSlice(allocator, "LABL");
    var len_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_be, 5, .big);
    try sctr_body.appendSlice(allocator, &len_be);
    try sctr_body.appendSlice(allocator, "Troy\x00\x00");
    // SPHR chunk (3 * 19 = 57 bytes + 1 pad)
    try sctr_body.appendSlice(allocator, "SPHR");
    std.mem.writeInt(u32, &len_be, 57, .big);
    try sctr_body.appendSlice(allocator, &len_be);
    // Record 0: Nav 2 = Base Achilles (60000, 0, -40000)
    try sctr_body.appendSlice(allocator, &[_]u8{
        0x0B, 0x00, 0x00,
        0x60, 0xEA, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,
        0xC0, 0x63, 0xFF,
        0xD0, 0x07,
        0x01, 0x00, 0x02,
    });
    // Record 1: Nav 1 = Jump Regallis (-45000, -20000, -30000)
    try sctr_body.appendSlice(allocator, &[_]u8{
        0x0A, 0x00, 0x00,
        0x38, 0x50, 0xFF, 0x00,
        0xE0, 0xB1, 0xFF, 0x00,
        0xD0, 0x8A, 0xFF,
        0xD0, 0x07,
        0x02, 0x31, 0x01,
    });
    // Record 2: Outer trigger sphere (nav_num == 0xFF -> skipped)
    try sctr_body.appendSlice(allocator, &[_]u8{
        0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00,
        0xE0, 0x2E,
        0xFF, 0xFF, 0xFF,
    });
    try sctr_body.append(allocator, 0); // odd pad

    // Wrap into FORM:SSSS with 1 TABL entry at offset 24
    var ssss: std.ArrayListUnmanaged(u8) = .empty;
    defer ssss.deinit(allocator);
    const sctr_total: u32 = @intCast(8 + sctr_body.items.len);
    const total_ssss_body: u32 = 4 + 8 + 4 + 4 + sctr_total;
    try ssss.appendSlice(allocator, "FORM");
    std.mem.writeInt(u32, &len_be, total_ssss_body, .big);
    try ssss.appendSlice(allocator, &len_be);
    try ssss.appendSlice(allocator, "SSSS");
    try ssss.appendSlice(allocator, "TABL");
    std.mem.writeInt(u32, &len_be, 4, .big);
    try ssss.appendSlice(allocator, &len_be);
    var le4: [4]u8 = undefined;
    std.mem.writeInt(u32, &le4, 24, .little);
    try ssss.appendSlice(allocator, &le4);
    std.mem.writeInt(u32, &le4, sctr_total, .little);
    try ssss.appendSlice(allocator, &le4);
    try ssss.appendSlice(allocator, "FORM");
    std.mem.writeInt(u32, &len_be, @intCast(sctr_body.items.len), .big);
    try ssss.appendSlice(allocator, &len_be);
    try ssss.appendSlice(allocator, sctr_body.items);

    try std.testing.expectEqual(@as(usize, 1), try systemCount(ssss.items));

    var nav = try parseSystemNav(allocator, ssss.items, 0);
    defer nav.deinit();

    try std.testing.expectEqualStrings("Troy", nav.name);
    try std.testing.expectEqual(@as(usize, 2), nav.nav_points.len);
    // Sorted by nav_num: Nav 1 (Jump) then Nav 2 (Base)
    try std.testing.expectEqual(@as(u8, 1), nav.nav_points[0].nav_num);
    try std.testing.expectEqual(NavPointKind.jump_point, nav.nav_points[0].kind);
    try std.testing.expectEqual(@as(u8, 49), nav.nav_points[0].target_id);
    try std.testing.expectEqual(@as(i32, -45_000), nav.nav_points[0].orig_x);

    try std.testing.expectEqual(@as(u8, 2), nav.nav_points[1].nav_num);
    try std.testing.expectEqual(NavPointKind.base, nav.nav_points[1].kind);
    try std.testing.expectEqual(@as(u8, 0), nav.nav_points[1].target_id);
    try std.testing.expectEqual(@as(i32, 60_000), nav.nav_points[1].orig_x);
    try std.testing.expectEqual(@as(i32, -40_000), nav.nav_points[1].orig_z);
    try std.testing.expectEqual(@as(?usize, 1), nav.findBaseNav(0));
    try std.testing.expectEqual(@as(?usize, 0), nav.findJumpNav(49));
}

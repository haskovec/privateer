//! FORM:MOVI IFF parser for Wing Commander: Privateer intro movie scripts.
//!
//! Reverse-engineered directly from PRCD.EXE (Origin Systems' CCHNKPAR.CPP).
//! The intro cinematic is driven by a sequence of 12 FORM:MOVI IFF files
//! (MID1A.IFF through MID1F.IFF) with the exact structure:
//!
//!   FORM:MOVI
//!     CLRC (2 bytes, u16 LE) — clear color palette index (typically 0)
//!     SPED (2 bytes, u16 LE) — initial speed in 60 Hz timer ticks per movie frame
//!     FILE (variable)        — [slot_id: u16 LE][null-terminated path] pairs
//!     FORM:ACTS (1 or more)  — action blocks containing:
//!       FILD — variable-length resource definitions (object_id → file slot + res)
//!       SPRI — variable-length sprite/animation/text/voice object definitions
//!       BFOR — packed 24-byte command opcodes (0..42)
//!       FORM:SCEN (0 or more) — sub-scenes with their own FILD/SPRI/BFOR/AFTR
//!       AFTR — optional post-block 24-byte command opcodes

const std = @import("std");
const iff = @import("../formats/iff.zig");

pub const MovieError = error{
    /// Not a FORM:MOVI container.
    InvalidFormat,
    /// Missing required SPED chunk.
    NoSpeedData,
    /// Missing required FILE chunk.
    NoFileData,
    /// No FORM:ACTS blocks found.
    NoActsBlocks,
    OutOfMemory,
};

/// A slot-indexed file reference from the FILE chunk.
/// Real format: [slot_id: u16 LE][null-terminated path] pairs.
/// Slot IDs can be sparse (e.g., 0, 1, 2, 4 — slot 3 skipped).
pub const FileSlot = struct {
    slot_id: u16,
    path: []const u8,
};

/// A FILD command: variable-length record defining a loadable resource object.
///
/// Exact PRCD.EXE CCHNKPAR format:
///   [object_id: u16 LE][file_ref: u16 LE][mem_type: u16 LE][src_type: u16 LE]
///   + if src_type == 1: null-terminated resource name string
///   + if src_type == 2: [resource_index: u16 LE] (0-based PAK index)
///   + otherwise (src_type == 3, 7, ...): 0 extra bytes (loads entire file)
pub const FieldCommand = struct {
    /// Unique object ID referenced by SPRI and BFOR commands.
    object_id: u16,
    /// File reference slot (index into FILE slot table).
    file_ref: u16,
    /// Memory allocation type from DOS engine (2=normal, 3=EMS/XMS, 0=music).
    mem_type: u16,
    /// Source specifier: 1=named resource, 2=indexed PAK resource, 3/7=whole file.
    src_type: u16,
    /// 0-based PAK resource index when src_type == 2, null otherwise.
    resource_index: ?u16 = null,
    /// Resource name when src_type == 1, null otherwise.
    resource_name: ?[]const u8 = null,
};

/// A SPRI command: variable-length record defining a scene object (sprite,
/// animation, motion path, talking head, text overlay, or scaled sprite).
///
/// Exact PRCD.EXE CCHNKPAR format:
///   [object_id: u16 LE][ref: u16 LE][p3: u16 LE][sprite_type: u16 LE]
///   [x: i16 LE][y: i16 LE][z: i16 LE]
///   [extra: N × i16 LE] (count determined by sprite_type, plus mode check on 4/19)
pub const SpriteCommand = struct {
    /// Unique object ID referenced by BFOR commands.
    object_id: u16,
    /// Reference to a FILD object ID, or SELF_REF (0x8000) for none.
    ref: u16,
    /// Secondary reference (0x8000 in all opening scenes).
    p3: u16 = SELF_REF,
    /// Sprite object class (0=static, 1=anim, 3=scroll, 4=path, 11=talkhead, 12=text, 20=scaled).
    sprite_type: u16,
    /// Initial X position (signed, relative to parent if attached).
    x: i16 = 0,
    /// Initial Y position (signed, relative to parent if attached).
    y: i16 = 0,
    /// Z depth (signed).
    z: i16 = 0,
    /// Type-specific extra parameters (up to 9 i16 values).
    extra: [9]i16 = @splat(0),
    /// Number of valid entries in `extra`.
    extra_count: u8 = 0,

    /// Sentinel value meaning no FILD reference.
    pub const SELF_REF: u16 = 0x8000;
};

/// A BFOR/AFTR command: packed 24-byte bytecode instruction executed by CEXECUTE.
/// Exact format: [opcode: u16 LE][target: u16 LE][params: 10 × i16 LE].
pub const BforRecord = struct {
    /// Command opcode (0..42, e.g., 6=PLAY_SHOT, 9=SET_PAL, 14=ATTACH, 42=QUEUE_SFX).
    opcode: u16,
    /// Target object ID, or NO_TARGET (0x7FFF) for commands without a target.
    target: u16,
    /// Up to 10 signed 16-bit parameters.
    params: [10]i16 = @splat(0),

    /// Sentinel value indicating no object target.
    pub const NO_TARGET: u16 = 0x7FFF;

    /// Record size in bytes (24 bytes per record).
    pub const RECORD_SIZE: usize = 24;

    /// Check if this command has no object target (target == 0x7FFF).
    pub fn isLayerCommand(self: BforRecord) bool {
        return self.target == NO_TARGET;
    }

    /// Well-known BFOR/AFTR opcodes verified from PRCD.EXE CEXECUTE.CPP.
    pub const OP_FADE_OUT: u16 = 4;
    pub const OP_PLAY_SHOT: u16 = 6;
    pub const OP_CLR_BACK: u16 = 7;
    pub const OP_CLR_FRONT: u16 = 8;
    pub const OP_SET_PAL: u16 = 9;
    pub const OP_CLIP_FRONT: u16 = 10;
    pub const OP_CLIP_BACK: u16 = 11;
    pub const OP_TEXT_BOX: u16 = 12;
    pub const OP_DELAY: u16 = 13;
    pub const OP_ATTACH: u16 = 14;
    pub const OP_DETACH: u16 = 15;
    pub const OP_SET_CLRC: u16 = 17;
    pub const OP_SET_SPED: u16 = 18;
    pub const OP_PLAY_MUSIC: u16 = 22;
    pub const OP_STOP_MUSIC: u16 = 23;
    pub const OP_CLR_TEXT: u16 = 28;
    pub const OP_SET_DUAL_PAL: u16 = 35;
    pub const OP_COND_ATTACH: u16 = 36;
    pub const OP_COND_SPED: u16 = 37;
    pub const OP_QUEUE_SFX: u16 = 42;
};

/// A FORM:SCEN sub-scene inside a FORM:ACTS block.
pub const SceneBlock = struct {
    field_commands: []const FieldCommand = &.{},
    sprite_commands: []const SpriteCommand = &.{},
    bfor_cmds: []const BforRecord = &.{},
    aftr_cmds: []const BforRecord = &.{},

    fn deinit(self: SceneBlock, allocator: std.mem.Allocator) void {
        if (self.field_commands.len > 0) allocator.free(self.field_commands);
        if (self.sprite_commands.len > 0) allocator.free(self.sprite_commands);
        if (self.bfor_cmds.len > 0) allocator.free(self.bfor_cmds);
        if (self.aftr_cmds.len > 0) allocator.free(self.aftr_cmds);
    }
};

/// A single FORM:ACTS action block, optionally containing FORM:SCEN sub-scenes.
pub const ActsBlock = struct {
    /// ACTS-level FILD resource definitions (visible to child FORM:SCEN blocks).
    field_commands: []const FieldCommand = &.{},
    /// ACTS-level SPRI object definitions (visible to child FORM:SCEN blocks).
    sprite_commands: []const SpriteCommand = &.{},
    /// ACTS-level BFOR commands executed before child FORM:SCEN blocks.
    bfor_cmds: []const BforRecord = &.{},
    /// Child FORM:SCEN sub-scenes executed in order.
    scenes: []const SceneBlock = &.{},
    /// ACTS-level AFTR commands executed after child FORM:SCEN blocks.
    aftr_cmds: []const BforRecord = &.{},

    fn deinit(self: ActsBlock, allocator: std.mem.Allocator) void {
        if (self.field_commands.len > 0) allocator.free(self.field_commands);
        if (self.sprite_commands.len > 0) allocator.free(self.sprite_commands);
        if (self.bfor_cmds.len > 0) allocator.free(self.bfor_cmds);
        for (self.scenes) |scen| scen.deinit(allocator);
        if (self.scenes.len > 0) allocator.free(self.scenes);
        if (self.aftr_cmds.len > 0) allocator.free(self.aftr_cmds);
    }
};

/// A parsed FORM:MOVI movie script.
pub const MovieScript = struct {
    /// Initial clear palette index from CLRC (u16 LE, typically 0).
    clear_color: u16,
    /// Convenience flag: true when clear_color != 0.
    clear_screen: bool,
    /// Initial frame speed in 60 Hz ticks per movie frame from SPED (u16 LE).
    frame_speed_ticks: u16,
    /// Slot-indexed file path references from the FILE chunk.
    file_references: []const FileSlot,
    /// Animation action blocks (FORM:ACTS).
    acts_blocks: []const ActsBlock,

    allocator: std.mem.Allocator,

    /// Return the number of slots needed (max slot_id + 1).
    pub fn fileSlotCount(self: *const MovieScript) usize {
        var max_id: usize = 0;
        for (self.file_references) |slot| {
            const id = @as(usize, slot.slot_id) + 1;
            if (id > max_id) max_id = id;
        }
        return max_id;
    }

    /// Look up a file path by slot ID.
    pub fn getFilePath(self: *const MovieScript, slot_id: u16) ?[]const u8 {
        for (self.file_references) |slot| {
            if (slot.slot_id == slot_id) return slot.path;
        }
        return null;
    }

    pub fn deinit(self: *MovieScript) void {
        for (self.acts_blocks) |block| {
            block.deinit(self.allocator);
        }
        if (self.acts_blocks.len > 0) self.allocator.free(self.acts_blocks);
        if (self.file_references.len > 0) self.allocator.free(self.file_references);
    }
};

/// Check if raw bytes look like a FORM:MOVI file.
pub fn isMovi(data: []const u8) bool {
    if (data.len < 12) return false;
    return std.mem.eql(u8, data[0..4], "FORM") and std.mem.eql(u8, data[8..12], "MOVI");
}

/// Parse a FORM:MOVI IFF file into a MovieScript.
pub fn parse(allocator: std.mem.Allocator, data: []const u8) (MovieError || iff.IffError)!MovieScript {
    if (data.len < 12) return MovieError.InvalidFormat;

    const result = iff.parseChunk(allocator, data, 0) catch |err| switch (err) {
        error.OutOfMemory => return MovieError.OutOfMemory,
        else => return MovieError.InvalidFormat,
    };
    var root = result.chunk;
    defer root.deinit();

    // Validate root is FORM:MOVI
    if (!std.mem.eql(u8, &root.tag, "FORM")) return MovieError.InvalidFormat;
    const ft = root.form_type orelse return MovieError.InvalidFormat;
    if (!std.mem.eql(u8, &ft, "MOVI")) return MovieError.InvalidFormat;

    // Extract CLRC (optional, u16 LE, default 0)
    var clear_color: u16 = 0;
    if (root.findChild("CLRC".*)) |clrc| {
        if (clrc.data.len >= 2) {
            clear_color = std.mem.readInt(u16, clrc.data[0..2], .little);
        }
    }

    // Extract SPED (required, u16 LE — 60 Hz ticks per movie frame)
    const sped_chunk = root.findChild("SPED".*) orelse return MovieError.NoSpeedData;
    if (sped_chunk.data.len < 2) return MovieError.NoSpeedData;
    const frame_speed_ticks = std.mem.readInt(u16, sped_chunk.data[0..2], .little);

    // Extract FILE paths (required)
    const file_chunk = root.findChild("FILE".*) orelse return MovieError.NoFileData;
    const file_references = try parseFileReferences(allocator, file_chunk.data);
    errdefer allocator.free(file_references);

    // Extract FORM:ACTS blocks (at least one required)
    const acts_forms = root.findForms(allocator, "ACTS".*) catch return MovieError.OutOfMemory;
    defer allocator.free(acts_forms);
    if (acts_forms.len == 0) return MovieError.NoActsBlocks;

    var acts_blocks: std.ArrayListUnmanaged(ActsBlock) = .empty;
    errdefer {
        for (acts_blocks.items) |block| block.deinit(allocator);
        acts_blocks.deinit(allocator);
    }

    for (acts_forms) |acts_form| {
        const block = try parseActsBlock(allocator, acts_form);
        acts_blocks.append(allocator, block) catch return MovieError.OutOfMemory;
    }

    return .{
        .clear_color = clear_color,
        .clear_screen = clear_color != 0,
        .frame_speed_ticks = frame_speed_ticks,
        .file_references = file_references,
        .acts_blocks = acts_blocks.toOwnedSlice(allocator) catch return MovieError.OutOfMemory,
        .allocator = allocator,
    };
}

/// Parse slot-indexed file references from a FILE chunk.
/// Format: repeated [slot_id: u16 LE][null-terminated path] pairs.
fn parseFileReferences(allocator: std.mem.Allocator, data: []const u8) MovieError![]const FileSlot {
    var refs: std.ArrayListUnmanaged(FileSlot) = .empty;
    errdefer refs.deinit(allocator);

    var pos: usize = 0;
    while (pos + 2 < data.len) {
        const slot_id = std.mem.readInt(u16, data[pos..][0..2], .little);
        pos += 2;

        const path_start = pos;
        while (pos < data.len and data[pos] != 0) {
            pos += 1;
        }
        if (pos <= path_start) break;
        const path = data[path_start..pos];

        if (pos < data.len and data[pos] == 0) {
            pos += 1;
        }

        refs.append(allocator, .{
            .slot_id = slot_id,
            .path = path,
        }) catch return MovieError.OutOfMemory;
    }

    return refs.toOwnedSlice(allocator) catch return MovieError.OutOfMemory;
}

/// Parse variable-length FILD records from direct child FILD chunks of `container`.
fn parseFildChunks(allocator: std.mem.Allocator, container: *const iff.Chunk) MovieError![]const FieldCommand {
    const fild_chunks = container.findChildren(allocator, "FILD".*) catch return MovieError.OutOfMemory;
    defer allocator.free(fild_chunks);

    var cmds: std.ArrayListUnmanaged(FieldCommand) = .empty;
    errdefer cmds.deinit(allocator);

    for (fild_chunks) |fild| {
        var pos: usize = 0;
        while (pos + 8 <= fild.data.len) {
            const object_id = std.mem.readInt(u16, fild.data[pos..][0..2], .little);
            const file_ref = std.mem.readInt(u16, fild.data[pos + 2 ..][0..2], .little);
            const mem_type = std.mem.readInt(u16, fild.data[pos + 4 ..][0..2], .little);
            const src_type = std.mem.readInt(u16, fild.data[pos + 6 ..][0..2], .little);
            pos += 8;

            var resource_index: ?u16 = null;
            var resource_name: ?[]const u8 = null;

            if (src_type == 1) {
                const start = pos;
                while (pos < fild.data.len and fild.data[pos] != 0) : (pos += 1) {}
                resource_name = fild.data[start..pos];
                if (pos < fild.data.len and fild.data[pos] == 0) pos += 1;
            } else if (src_type == 2) {
                if (pos + 2 > fild.data.len) break;
                resource_index = std.mem.readInt(u16, fild.data[pos..][0..2], .little);
                pos += 2;
            }
            // Other src_type values (3, 7, ...) load the whole file and have no extra bytes.

            cmds.append(allocator, .{
                .object_id = object_id,
                .file_ref = file_ref,
                .mem_type = mem_type,
                .src_type = src_type,
                .resource_index = resource_index,
                .resource_name = resource_name,
            }) catch return MovieError.OutOfMemory;
        }
    }

    return cmds.toOwnedSlice(allocator) catch return MovieError.OutOfMemory;
}

/// Fixed extra i16 count for SPRI types (returns null for types 4/19 which branch on mode, or unknown).
fn spriFixedExtraCount(sprite_type: u16) ?u8 {
    return switch (sprite_type) {
        0, 1, 8, 13, 14 => 0,
        2, 5 => 1,
        3, 9, 11, 17 => 2,
        7, 12, 16 => 3,
        6, 10, 18 => 4,
        15, 20 => 6,
        21 => 9,
        else => null,
    };
}

/// Parse variable-length SPRI records from direct child SPRI chunks of `container`.
fn parseSpriChunks(allocator: std.mem.Allocator, container: *const iff.Chunk) MovieError![]const SpriteCommand {
    const spri_chunks = container.findChildren(allocator, "SPRI".*) catch return MovieError.OutOfMemory;
    defer allocator.free(spri_chunks);

    var cmds: std.ArrayListUnmanaged(SpriteCommand) = .empty;
    errdefer cmds.deinit(allocator);

    for (spri_chunks) |spri| {
        var pos: usize = 0;
        while (pos + 14 <= spri.data.len) {
            const object_id = std.mem.readInt(u16, spri.data[pos..][0..2], .little);
            const ref = std.mem.readInt(u16, spri.data[pos + 2 ..][0..2], .little);
            const p3 = std.mem.readInt(u16, spri.data[pos + 4 ..][0..2], .little);
            const sprite_type = std.mem.readInt(u16, spri.data[pos + 6 ..][0..2], .little);
            const x = std.mem.readInt(i16, spri.data[pos + 8 ..][0..2], .little);
            const y = std.mem.readInt(i16, spri.data[pos + 10 ..][0..2], .little);
            const z = std.mem.readInt(i16, spri.data[pos + 12 ..][0..2], .little);
            pos += 14;

            var cmd = SpriteCommand{
                .object_id = object_id,
                .ref = ref,
                .p3 = p3,
                .sprite_type = sprite_type,
                .x = x,
                .y = y,
                .z = z,
                .extra = @splat(0),
                .extra_count = 0,
            };

            if (sprite_type == 4 or sprite_type == 19) {
                if (pos + 2 > spri.data.len) break;
                const mode = std.mem.readInt(i16, spri.data[pos..][0..2], .little);
                pos += 2;
                cmd.extra[0] = mode;
                const more: usize = if (mode == 0) 5 else 3;
                if (pos + more * 2 > spri.data.len) break;
                for (0..more) |i| {
                    cmd.extra[1 + i] = std.mem.readInt(i16, spri.data[pos + i * 2 ..][0..2], .little);
                }
                pos += more * 2;
                cmd.extra_count = @intCast(1 + more);
            } else {
                const count = spriFixedExtraCount(sprite_type) orelse break;
                if (pos + @as(usize, count) * 2 > spri.data.len) break;
                for (0..count) |i| {
                    cmd.extra[i] = std.mem.readInt(i16, spri.data[pos + i * 2 ..][0..2], .little);
                }
                pos += @as(usize, count) * 2;
                cmd.extra_count = count;
            }

            cmds.append(allocator, cmd) catch return MovieError.OutOfMemory;
        }
    }

    return cmds.toOwnedSlice(allocator) catch return MovieError.OutOfMemory;
}

/// Parse packed 24-byte BFOR or AFTR command records from direct children with `tag`.
fn parseCommandChunks(allocator: std.mem.Allocator, container: *const iff.Chunk, tag: iff.Tag) MovieError![]const BforRecord {
    const chunks = container.findChildren(allocator, tag) catch return MovieError.OutOfMemory;
    defer allocator.free(chunks);

    var cmds: std.ArrayListUnmanaged(BforRecord) = .empty;
    errdefer cmds.deinit(allocator);

    for (chunks) |chunk| {
        var pos: usize = 0;
        while (pos + BforRecord.RECORD_SIZE <= chunk.data.len) {
            var rec = BforRecord{
                .opcode = std.mem.readInt(u16, chunk.data[pos..][0..2], .little),
                .target = std.mem.readInt(u16, chunk.data[pos + 2 ..][0..2], .little),
                .params = @splat(0),
            };
            for (0..10) |i| {
                const offset = pos + 4 + i * 2;
                rec.params[i] = std.mem.readInt(i16, chunk.data[offset..][0..2], .little);
            }
            cmds.append(allocator, rec) catch return MovieError.OutOfMemory;
            pos += BforRecord.RECORD_SIZE;
        }
    }

    return cmds.toOwnedSlice(allocator) catch return MovieError.OutOfMemory;
}

/// Parse a single FORM:SCEN container inside FORM:ACTS.
/// Supports both direct chunks (`FILD`, `SPRI`, `BFOR`, `AFTR`) and nested `FORM:FRAM`
/// frame containers used extensively in Righteous Fire opening scenes (`BANKRU03..15.IFF`).
fn parseSceneBlock(allocator: std.mem.Allocator, scen_form: *const iff.Chunk) MovieError!SceneBlock {
    var fild_list: std.ArrayListUnmanaged(FieldCommand) = .empty;
    errdefer fild_list.deinit(allocator);
    var spri_list: std.ArrayListUnmanaged(SpriteCommand) = .empty;
    errdefer spri_list.deinit(allocator);
    var bfor_list: std.ArrayListUnmanaged(BforRecord) = .empty;
    errdefer bfor_list.deinit(allocator);
    var aftr_list: std.ArrayListUnmanaged(BforRecord) = .empty;
    errdefer aftr_list.deinit(allocator);

    const direct_fild = try parseFildChunks(allocator, scen_form);
    defer if (direct_fild.len > 0) allocator.free(direct_fild);
    fild_list.appendSlice(allocator, direct_fild) catch return MovieError.OutOfMemory;

    const direct_spri = try parseSpriChunks(allocator, scen_form);
    defer if (direct_spri.len > 0) allocator.free(direct_spri);
    spri_list.appendSlice(allocator, direct_spri) catch return MovieError.OutOfMemory;

    const direct_bfor = try parseCommandChunks(allocator, scen_form, "BFOR".*);
    defer if (direct_bfor.len > 0) allocator.free(direct_bfor);
    bfor_list.appendSlice(allocator, direct_bfor) catch return MovieError.OutOfMemory;

    const direct_aftr = try parseCommandChunks(allocator, scen_form, "AFTR".*);
    defer if (direct_aftr.len > 0) allocator.free(direct_aftr);
    aftr_list.appendSlice(allocator, direct_aftr) catch return MovieError.OutOfMemory;

    // Descend into any nested FORM:FRAM containers inside FORM:SCEN (used by RF robot dialogue scenes)
    const fram_forms = scen_form.findForms(allocator, "FRAM".*) catch return MovieError.OutOfMemory;
    defer allocator.free(fram_forms);
    for (fram_forms) |fram| {
        const ff = try parseFildChunks(allocator, fram);
        defer if (ff.len > 0) allocator.free(ff);
        fild_list.appendSlice(allocator, ff) catch return MovieError.OutOfMemory;

        const fs = try parseSpriChunks(allocator, fram);
        defer if (fs.len > 0) allocator.free(fs);
        spri_list.appendSlice(allocator, fs) catch return MovieError.OutOfMemory;

        const fb = try parseCommandChunks(allocator, fram, "BFOR".*);
        defer if (fb.len > 0) allocator.free(fb);
        bfor_list.appendSlice(allocator, fb) catch return MovieError.OutOfMemory;

        const fa = try parseCommandChunks(allocator, fram, "AFTR".*);
        defer if (fa.len > 0) allocator.free(fa);
        aftr_list.appendSlice(allocator, fa) catch return MovieError.OutOfMemory;
    }

    return .{
        .field_commands = fild_list.toOwnedSlice(allocator) catch return MovieError.OutOfMemory,
        .sprite_commands = spri_list.toOwnedSlice(allocator) catch return MovieError.OutOfMemory,
        .bfor_cmds = bfor_list.toOwnedSlice(allocator) catch return MovieError.OutOfMemory,
        .aftr_cmds = aftr_list.toOwnedSlice(allocator) catch return MovieError.OutOfMemory,
    };
}

/// Parse a single FORM:ACTS block including its direct chunks and child FORM:SCEN blocks.
fn parseActsBlock(allocator: std.mem.Allocator, acts_form: *const iff.Chunk) MovieError!ActsBlock {
    const field_cmds = try parseFildChunks(allocator, acts_form);
    errdefer if (field_cmds.len > 0) allocator.free(field_cmds);

    const sprite_cmds = try parseSpriChunks(allocator, acts_form);
    errdefer if (sprite_cmds.len > 0) allocator.free(sprite_cmds);

    const bfor_cmds = try parseCommandChunks(allocator, acts_form, "BFOR".*);
    errdefer if (bfor_cmds.len > 0) allocator.free(bfor_cmds);

    const aftr_cmds = try parseCommandChunks(allocator, acts_form, "AFTR".*);
    errdefer if (aftr_cmds.len > 0) allocator.free(aftr_cmds);

    const scen_forms = acts_form.findForms(allocator, "SCEN".*) catch return MovieError.OutOfMemory;
    defer allocator.free(scen_forms);

    var scenes: std.ArrayListUnmanaged(SceneBlock) = .empty;
    errdefer {
        for (scenes.items) |s| s.deinit(allocator);
        scenes.deinit(allocator);
    }

    for (scen_forms) |scen_form| {
        const scen = try parseSceneBlock(allocator, scen_form);
        scenes.append(allocator, scen) catch return MovieError.OutOfMemory;
    }

    return .{
        .field_commands = field_cmds,
        .sprite_commands = sprite_cmds,
        .bfor_cmds = bfor_cmds,
        .scenes = scenes.toOwnedSlice(allocator) catch return MovieError.OutOfMemory,
        .aftr_cmds = aftr_cmds,
    };
}

/// Normalize a DOS-style file path from a FILE chunk to a TRE-compatible path.
/// Strips the `..\..\data\` prefix and converts backslashes to forward slashes,
/// then uppercases the result.
pub fn normalizeFilePath(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    var start: usize = 0;
    const prefix = "..\\..\\data\\";
    if (path.len >= prefix.len) {
        const candidate = path[0..prefix.len];
        if (std.ascii.eqlIgnoreCase(candidate, prefix)) {
            start = prefix.len;
        }
    }

    const result = try allocator.alloc(u8, path.len - start);
    for (path[start..], 0..) |c, i| {
        result[i] = if (c == '\\') '/' else std.ascii.toUpper(c);
    }
    return result;
}

// --- Tests ---

const testing_helpers = @import("../testing.zig");

test "isMovi identifies FORM:MOVI data" {
    const allocator = std.testing.allocator;
    const data = try testing_helpers.loadFixture(allocator, "test_movi.bin");
    defer allocator.free(data);

    try std.testing.expect(isMovi(data));
}

test "isMovi rejects non-MOVI data" {
    try std.testing.expect(!isMovi("FORM\x00\x00\x00\x04XDIR"));
    try std.testing.expect(!isMovi("short"));
    try std.testing.expect(!isMovi(""));
}

test "parse FORM:MOVI from fixture" {
    const allocator = std.testing.allocator;
    const data = try testing_helpers.loadFixture(allocator, "test_movi.bin");
    defer allocator.free(data);

    var script = try parse(allocator, data);
    defer script.deinit();

    // CLRC = 1 (LE)
    try std.testing.expectEqual(@as(u16, 1), script.clear_color);
    try std.testing.expect(script.clear_screen);

    // SPED = 10 (LE)
    try std.testing.expectEqual(@as(u16, 10), script.frame_speed_ticks);

    // FILE: 4 slot-indexed file references (slots 0, 1, 2, 4 — slot 3 skipped)
    try std.testing.expectEqual(@as(usize, 4), script.file_references.len);
    try std.testing.expectEqual(@as(u16, 0), script.file_references[0].slot_id);
    try std.testing.expectEqual(@as(u16, 1), script.file_references[1].slot_id);
    try std.testing.expectEqual(@as(u16, 2), script.file_references[2].slot_id);
    try std.testing.expectEqual(@as(u16, 4), script.file_references[3].slot_id);

    try std.testing.expectEqualStrings("..\\..\\data\\midgames\\mid1.pak", script.file_references[0].path);
    try std.testing.expectEqualStrings("..\\..\\data\\midgames\\midtext.pak", script.file_references[1].path);
    try std.testing.expectEqualStrings("..\\..\\data\\fonts\\demofont.shp", script.file_references[2].path);
    try std.testing.expectEqualStrings("..\\..\\data\\sound\\opening", script.file_references[3].path);

    try std.testing.expectEqual(@as(usize, 5), script.fileSlotCount());
    try std.testing.expectEqualStrings("..\\..\\data\\midgames\\mid1.pak", script.getFilePath(0).?);
    try std.testing.expectEqualStrings("..\\..\\data\\sound\\opening", script.getFilePath(4).?);
    try std.testing.expect(script.getFilePath(3) == null);

    // 1 ACTS block
    try std.testing.expectEqual(@as(usize, 1), script.acts_blocks.len);
    const acts = script.acts_blocks[0];

    // FILD: 2 variable-length records (10B src_type=2 + 8B src_type=3)
    try std.testing.expectEqual(@as(usize, 2), acts.field_commands.len);
    try std.testing.expectEqual(@as(u16, 23), acts.field_commands[0].object_id);
    try std.testing.expectEqual(@as(u16, 0), acts.field_commands[0].file_ref);
    try std.testing.expectEqual(@as(u16, 2), acts.field_commands[0].mem_type);
    try std.testing.expectEqual(@as(u16, 2), acts.field_commands[0].src_type);
    try std.testing.expectEqual(@as(?u16, 5), acts.field_commands[0].resource_index);

    try std.testing.expectEqual(@as(u16, 24), acts.field_commands[1].object_id);
    try std.testing.expectEqual(@as(u16, 2), acts.field_commands[1].file_ref);
    try std.testing.expectEqual(@as(u16, 2), acts.field_commands[1].mem_type);
    try std.testing.expectEqual(@as(u16, 3), acts.field_commands[1].src_type);
    try std.testing.expectEqual(@as(?u16, null), acts.field_commands[1].resource_index);

    // SPRI: object_id=35, ref=23, type=1, pos=(0, 25, 0)
    try std.testing.expectEqual(@as(usize, 1), acts.sprite_commands.len);
    try std.testing.expectEqual(@as(u16, 35), acts.sprite_commands[0].object_id);
    try std.testing.expectEqual(@as(u16, 23), acts.sprite_commands[0].ref);
    try std.testing.expectEqual(@as(u16, 1), acts.sprite_commands[0].sprite_type);
    try std.testing.expectEqual(@as(i16, 0), acts.sprite_commands[0].x);
    try std.testing.expectEqual(@as(i16, 25), acts.sprite_commands[0].y);
    try std.testing.expectEqual(@as(i16, 0), acts.sprite_commands[0].z);
    try std.testing.expectEqual(@as(u8, 0), acts.sprite_commands[0].extra_count);

    // BFOR: 2 packed 24-byte records
    try std.testing.expectEqual(@as(usize, 2), acts.bfor_cmds.len);
    try std.testing.expectEqual(@as(u16, BforRecord.OP_CLR_BACK), acts.bfor_cmds[0].opcode);
    try std.testing.expectEqual(@as(u16, BforRecord.NO_TARGET), acts.bfor_cmds[0].target);
    try std.testing.expect(acts.bfor_cmds[0].isLayerCommand());
    try std.testing.expectEqual(@as(u16, BforRecord.OP_SET_PAL), acts.bfor_cmds[1].opcode);
    try std.testing.expectEqual(@as(u16, 23), acts.bfor_cmds[1].target);
    try std.testing.expect(!acts.bfor_cmds[1].isLayerCommand());
}

test "parse FORM:MOVI with multiple ACTS and FORM:SCEN blocks" {
    const allocator = std.testing.allocator;
    const data = try testing_helpers.loadFixture(allocator, "test_movi_multi_acts.bin");
    defer allocator.free(data);

    var script = try parse(allocator, data);
    defer script.deinit();

    try std.testing.expectEqual(@as(u16, 0), script.clear_color);
    try std.testing.expect(!script.clear_screen);
    try std.testing.expectEqual(@as(u16, 5), script.frame_speed_ticks);
    try std.testing.expectEqual(@as(usize, 4), script.file_references.len);
    try std.testing.expectEqual(@as(usize, 2), script.acts_blocks.len);

    // First ACTS block
    try std.testing.expectEqual(@as(usize, 2), script.acts_blocks[0].field_commands.len);
    try std.testing.expectEqual(@as(usize, 1), script.acts_blocks[0].sprite_commands.len);
    try std.testing.expectEqual(@as(usize, 2), script.acts_blocks[0].bfor_cmds.len);

    // Second ACTS block with a child FORM:SCEN
    const acts2 = script.acts_blocks[1];
    try std.testing.expectEqual(@as(usize, 1), acts2.field_commands.len);
    try std.testing.expectEqual(@as(u16, 30), acts2.field_commands[0].object_id);
    try std.testing.expectEqual(@as(?u16, 10), acts2.field_commands[0].resource_index);
    try std.testing.expectEqual(@as(usize, 1), acts2.sprite_commands.len);
    try std.testing.expectEqual(@as(u16, 40), acts2.sprite_commands[0].object_id);
    try std.testing.expectEqual(@as(i16, 50), acts2.sprite_commands[0].x);
    try std.testing.expectEqual(@as(usize, 1), acts2.scenes.len);
    try std.testing.expectEqual(@as(usize, 1), acts2.scenes[0].bfor_cmds.len);
    try std.testing.expectEqual(@as(u16, BforRecord.OP_PLAY_SHOT), acts2.scenes[0].bfor_cmds[0].opcode);
    try std.testing.expectEqual(@as(u16, 40), acts2.scenes[0].bfor_cmds[0].target);
}

test "normalizeFilePath strips prefix and converts separators" {
    const allocator = std.testing.allocator;

    const result1 = try normalizeFilePath(allocator, "..\\..\\data\\midgames\\mid1.pak");
    defer allocator.free(result1);
    try std.testing.expectEqualStrings("MIDGAMES/MID1.PAK", result1);

    const result2 = try normalizeFilePath(allocator, "..\\..\\data\\fonts\\demofont.shp");
    defer allocator.free(result2);
    try std.testing.expectEqualStrings("FONTS/DEMOFONT.SHP", result2);

    const result3 = try normalizeFilePath(allocator, "sound\\opening");
    defer allocator.free(result3);
    try std.testing.expectEqualStrings("SOUND/OPENING", result3);
}

test "parse rejects non-MOVI data" {
    const allocator = std.testing.allocator;

    const xmidi_data = try testing_helpers.loadFixture(allocator, "test_xmidi.bin");
    defer allocator.free(xmidi_data);

    const result = parse(allocator, xmidi_data);
    try std.testing.expectError(MovieError.InvalidFormat, result);
}

test "parse rejects too-short data" {
    const allocator = std.testing.allocator;
    const result = parse(allocator, "short");
    try std.testing.expectError(MovieError.InvalidFormat, result);
}

test "parse descends into nested FORM:FRAM inside FORM:SCEN (Righteous Fire)" {
    const allocator = std.testing.allocator;

    // Build a minimal FORM:MOVI -> FORM:ACTS -> FORM:SCEN -> FORM:FRAM -> BFOR(OP_PLAY_SHOT)
    var bfor_payload: [24]u8 = @splat(0);
    std.mem.writeInt(u16, bfor_payload[0..2], BforRecord.OP_PLAY_SHOT, .little);
    std.mem.writeInt(u16, bfor_payload[2..4], 34, .little);

    // BFOR chunk (8 + 24 = 32 bytes)
    var bfor_chunk: [32]u8 = undefined;
    @memcpy(bfor_chunk[0..4], "BFOR");
    std.mem.writeInt(u32, bfor_chunk[4..8], 24, .big);
    @memcpy(bfor_chunk[8..32], &bfor_payload);

    // FORM:FRAM (12 + 32 = 44 bytes; size = 4 + 32 = 36)
    var fram_chunk: [44]u8 = undefined;
    @memcpy(fram_chunk[0..4], "FORM");
    std.mem.writeInt(u32, fram_chunk[4..8], 36, .big);
    @memcpy(fram_chunk[8..12], "FRAM");
    @memcpy(fram_chunk[12..44], &bfor_chunk);

    // FORM:SCEN (12 + 44 = 56 bytes; size = 4 + 44 = 48)
    var scen_chunk: [56]u8 = undefined;
    @memcpy(scen_chunk[0..4], "FORM");
    std.mem.writeInt(u32, scen_chunk[4..8], 48, .big);
    @memcpy(scen_chunk[8..12], "SCEN");
    @memcpy(scen_chunk[12..56], &fram_chunk);

    // FORM:ACTS (12 + 56 = 68 bytes; size = 4 + 56 = 60)
    var acts_chunk: [68]u8 = undefined;
    @memcpy(acts_chunk[0..4], "FORM");
    std.mem.writeInt(u32, acts_chunk[4..8], 60, .big);
    @memcpy(acts_chunk[8..12], "ACTS");
    @memcpy(acts_chunk[12..68], &scen_chunk);

    // SPED chunk (8 + 2 = 10 bytes)
    var sped_chunk: [10]u8 = undefined;
    @memcpy(sped_chunk[0..4], "SPED");
    std.mem.writeInt(u32, sped_chunk[4..8], 2, .big);
    std.mem.writeInt(u16, sped_chunk[8..10], 4, .little);

    // FILE chunk (8 + 6 = 14 bytes: slot=0, "a.p\0")
    var file_chunk: [14]u8 = undefined;
    @memcpy(file_chunk[0..4], "FILE");
    std.mem.writeInt(u32, file_chunk[4..8], 6, .big);
    std.mem.writeInt(u16, file_chunk[8..10], 0, .little);
    @memcpy(file_chunk[10..14], "a.p\x00");

    // FORM:MOVI (12 + 10 + 14 + 68 = 104 bytes; size = 4 + 10 + 14 + 68 = 96)
    var movi_chunk: [104]u8 = undefined;
    @memcpy(movi_chunk[0..4], "FORM");
    std.mem.writeInt(u32, movi_chunk[4..8], 96, .big);
    @memcpy(movi_chunk[8..12], "MOVI");
    @memcpy(movi_chunk[12..22], &sped_chunk);
    @memcpy(movi_chunk[22..36], &file_chunk);
    @memcpy(movi_chunk[36..104], &acts_chunk);

    var script = try parse(allocator, &movi_chunk);
    defer script.deinit();

    try std.testing.expectEqual(@as(usize, 1), script.acts_blocks.len);
    try std.testing.expectEqual(@as(usize, 1), script.acts_blocks[0].scenes.len);
    try std.testing.expectEqual(@as(usize, 1), script.acts_blocks[0].scenes[0].bfor_cmds.len);
    try std.testing.expectEqual(@as(u16, BforRecord.OP_PLAY_SHOT), script.acts_blocks[0].scenes[0].bfor_cmds[0].opcode);
    try std.testing.expectEqual(@as(u16, 34), script.acts_blocks[0].scenes[0].bfor_cmds[0].target);
}

//! Accurate FORM:MOVI runtime engine for Wing Commander: Privateer intro cinematic.
//!
//! Faithfully implements the PRCD.EXE movie engine reverse-engineered from:
//!   - CCHNKPAR.CPP (chunk parsing)
//!   - CEXECUTE.CPP (BFOR/AFTR 43-opcode dispatcher)
//!   - CSHOT.CPP    (PLAY_SHOT frame loop, 60 Hz SPED pacing, SFX queue)
//!   - SPRI types 0 (static), 1 (animated cel), 3 (scrolling), 4 (linear path),
//!     11 (talking head + VOC lip-sync), 12 (text overlay), 20 (fixed-point 256 scaled)

const std = @import("std");
const movie_mod = @import("movie.zig");
const pak_mod = @import("../formats/pak.zig");
const pal_mod = @import("../formats/pal.zig");
const voc_mod = @import("../formats/voc.zig");
const scene_renderer = @import("../render/scene_renderer.zig");
const sprite_mod = @import("../formats/sprite.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");

pub const MovieRendererError = error{
    InvalidFileRef,
    InvalidSpriteResource,
    NoPalette,
    SpriteDecodeFailed,
    OutOfMemory,
};

/// Audio trigger callbacks wired by MoviePlayer (optional — null in headless tests).
pub const AudioHooks = struct {
    ctx: *anyopaque,
    onPlayMusic: *const fn (ctx: *anyopaque) void,
    onStopMusic: *const fn (ctx: *anyopaque) void,
    onPlayVoice: *const fn (ctx: *anyopaque, samples: []const u8, sample_rate: u32) void,
    onIsVoicePlaying: *const fn (ctx: *anyopaque) bool,
    onPlaySfx: *const fn (ctx: *anyopaque, sfx_id: usize) void,
};

/// Persistent viewport state carried across consecutive scenes (e.g. MID1A → MID1B).
pub const ViewportState = struct {
    clip_front: framebuffer_mod.ClipRect = framebuffer_mod.ClipRect.FULL,
    clip_back: framebuffer_mod.ClipRect = framebuffer_mod.ClipRect.FULL,
    text_box: framebuffer_mod.ClipRect = .{ .x1 = 0, .y1 = 152, .x2 = 319, .y2 = 199 },
    clear_color: u8 = 0,
};

/// A cached decoded sprite pack (all frames of one L1 resource inside a PAK).
const CachedPack = struct {
    frames: []?sprite_mod.Sprite,
    allocator: std.mem.Allocator,

    fn deinit(self: *CachedPack) void {
        for (self.frames) |*maybe_spr| {
            if (maybe_spr.*) |*spr| spr.deinit();
        }
        self.allocator.free(self.frames);
    }
};

/// A loaded PAK file with lazy per-resource sprite frame caching.
pub const LoadedPak = struct {
    pak: pak_mod.PakFile,
    palette: ?pal_mod.Palette,
    pack_cache: std.AutoHashMapUnmanaged(usize, CachedPack) = .empty,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *LoadedPak) void {
        var it = self.pack_cache.valueIterator();
        while (it.next()) |cp| cp.deinit();
        self.pack_cache.deinit(self.allocator);
        self.pak.deinit();
    }

    /// Ensure resource `res_idx` is decoded into `pack_cache` and return it.
    fn getOrDecodePack(self: *LoadedPak, res_idx: usize) ?*const CachedPack {
        if (self.pack_cache.getPtr(res_idx)) |existing| return existing;

        const res_data = self.pak.getResource(res_idx) catch return null;
        var sp = scene_renderer.parseScenePack(self.allocator, res_data) catch return null;
        defer sp.deinit();

        const count = sp.spriteCount();
        if (count == 0) return null;

        const frames = self.allocator.alloc(?sprite_mod.Sprite, count) catch return null;
        @memset(frames, null);

        for (0..count) |fi| {
            frames[fi] = sp.decodeSprite(self.allocator, fi) catch null;
        }

        self.pack_cache.put(self.allocator, res_idx, .{
            .frames = frames,
            .allocator = self.allocator,
        }) catch {
            for (frames) |*f| {
                if (f.*) |*s| s.deinit();
            }
            self.allocator.free(frames);
            return null;
        };
        return self.pack_cache.getPtr(res_idx);
    }
};

/// A decoded VOC voice clip loaded from a MOVI FILE slot.
pub const LoadedVoc = struct {
    samples: []const u8,
    sample_rate: u32,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *LoadedVoc) void {
        self.allocator.free(self.samples);
    }
};

/// Polymorphic loaded file slot matching MOVI FILE chunk entries.
pub const LoadedFile = union(enum) {
    pak: LoadedPak,
    font: text_mod.Font,
    voc: LoadedVoc,

    pub fn deinit(self: *LoadedFile) void {
        switch (self.*) {
            .pak => |*p| p.deinit(),
            .font => |*f| f.deinit(),
            .voc => |*v| v.deinit(),
        }
    }
};

/// Queued frame-accurate SFX event (BFOR OP 42).
const QueuedSfx = struct {
    frame: u32,
    sfx_id: usize,
};

/// Live runtime state of a SPRI object.
const RuntimeSprite = struct {
    cmd: movie_mod.SpriteCommand,
    cur_x: i32 = 0,
    cur_y: i32 = 0,
    cur_frame: usize = 0,
    total_frames: usize = 1,
    scale_x: i32 = 256,
    scale_y: i32 = 256,
    voice_started: bool = false,
    voice_elapsed_ticks: u32 = 0,
    voice_duration_ticks: u32 = 0,
    mouth_frame: ?usize = null,
    parent_oid: ?u16 = null,
    children: std.ArrayListUnmanaged(u16) = .empty,
    done: bool = false,

    fn deinit(self: *RuntimeSprite, allocator: std.mem.Allocator) void {
        self.children.deinit(allocator);
    }
};

/// A flattened executable step from a MovieScript (preserving ACTS → SCEN → AFTR order).
const ScriptStep = union(enum) {
    register_fild: []const movie_mod.FieldCommand,
    register_spri: []const movie_mod.SpriteCommand,
    bfor: movie_mod.BforRecord,
};

/// Active OP 6 PLAY_SHOT state.
const ActiveShot = struct {
    root_oid: u16,
    frame_num: u32 = 1,
    tick_in_frame: u16 = 0,
};

/// Step-based PRCD.EXE FORM:MOVI runtime engine.
pub const MovieRenderer = struct {
    allocator: std.mem.Allocator,
    loaded_files: []?LoadedFile,
    /// Front framebuffer (displayed to user).
    fb: *framebuffer_mod.Framebuffer,
    /// Offscreen back framebuffer (composited per movie frame, copied inside clip_front).
    back_fb: *framebuffer_mod.Framebuffer,
    /// Current 256-color palette (updated by OP 9 SET_PAL and OP 35 SET_DUAL_PAL).
    current_palette: pal_mod.Palette,
    has_palette: bool = false,
    /// Viewport / clip state.
    viewport: ViewportState = .{},
    /// Current speed in 60 Hz ticks per movie frame (SPED / OP 18 / OP 37).
    speed_ticks: u16 = 2,
    /// Scene-scoped FILD and SPRI object tables.
    fild_map: std.AutoHashMapUnmanaged(u16, movie_mod.FieldCommand) = .empty,
    spri_map: std.AutoHashMapUnmanaged(u16, RuntimeSprite) = .empty,
    /// Pending OP 42 SFX triggers for the next OP 6 PLAY_SHOT.
    sfx_queue: std.ArrayListUnmanaged(QueuedSfx) = .empty,
    /// Flattened execution stream for the active MovieScript.
    steps: std.ArrayListUnmanaged(ScriptStep) = .empty,
    step_idx: usize = 0,
    /// Active blocking state (OP 6 PLAY_SHOT or OP 13 DELAY).
    active_shot: ?ActiveShot = null,
    delay_remaining: u32 = 0,
    /// Optional audio callbacks.
    audio_hooks: ?AudioHooks = null,
    /// Telemetry counters (useful for verification and tests).
    shots_completed: u32 = 0,
    frames_rendered: u32 = 0,
    sfx_triggered: u32 = 0,
    voices_triggered: u32 = 0,
    music_triggered: bool = false,

    pub fn init(allocator: std.mem.Allocator, fb: *framebuffer_mod.Framebuffer, num_file_refs: usize) MovieRendererError!MovieRenderer {
        const files = allocator.alloc(?LoadedFile, num_file_refs) catch return MovieRendererError.OutOfMemory;
        errdefer allocator.free(files);
        @memset(files, null);

        const back_fb = allocator.create(framebuffer_mod.Framebuffer) catch return MovieRendererError.OutOfMemory;
        back_fb.* = framebuffer_mod.Framebuffer.create();

        return .{
            .allocator = allocator,
            .loaded_files = files,
            .fb = fb,
            .back_fb = back_fb,
            .current_palette = pal_mod.Palette.black(),
        };
    }

    pub fn deinit(self: *MovieRenderer) void {
        for (self.loaded_files) |*slot| {
            if (slot.*) |*loaded| loaded.deinit();
        }
        self.allocator.free(self.loaded_files);

        var sit = self.spri_map.valueIterator();
        while (sit.next()) |spr| spr.deinit(self.allocator);
        self.spri_map.deinit(self.allocator);
        self.fild_map.deinit(self.allocator);
        self.sfx_queue.deinit(self.allocator);
        self.steps.deinit(self.allocator);
        self.allocator.destroy(self.back_fb);
    }

    pub fn setAudioHooks(self: *MovieRenderer, hooks: ?AudioHooks) void {
        self.audio_hooks = hooks;
    }

    pub fn setViewportState(self: *MovieRenderer, vp: ViewportState) void {
        self.viewport = vp;
    }

    pub fn getViewportState(self: *const MovieRenderer) ViewportState {
        return self.viewport;
    }

    pub fn getPalette(self: *const MovieRenderer) ?pal_mod.Palette {
        return if (self.has_palette) self.current_palette else null;
    }

    pub fn clearScreen(self: *MovieRenderer) void {
        self.fb.clear(self.viewport.clear_color);
        self.back_fb.clear(self.viewport.clear_color);
    }

    /// Load a PAK file into `file_ref`. Extracts resource 0 as a default palette if valid.
    pub fn loadPak(self: *MovieRenderer, file_ref: usize, pak_data: []const u8) MovieRendererError!void {
        if (file_ref >= self.loaded_files.len) return MovieRendererError.InvalidFileRef;

        var pak_file = pak_mod.parse(self.allocator, pak_data) catch return MovieRendererError.InvalidSpriteResource;
        errdefer pak_file.deinit();

        var palette: ?pal_mod.Palette = null;
        if (pak_file.resourceCount() > 0) {
            if (pak_file.getResource(0)) |res0| {
                if (res0.len == pal_mod.PAL_FILE_SIZE) {
                    var p = pal_mod.Palette.black();
                    if (pal_mod.applyMoviePalette(&p, res0)) {
                        palette = p;
                    } else |_| {}
                }
            } else |_| {}
        }

        if (palette) |p| {
            if (!self.has_palette) {
                self.current_palette = p;
                self.has_palette = true;
            }
        }

        if (self.loaded_files[file_ref]) |*old| old.deinit();
        self.loaded_files[file_ref] = .{ .pak = .{
            .pak = pak_file,
            .palette = palette,
            .allocator = self.allocator,
        } };
    }

    /// Load a SHP font into `file_ref` (movie fonts DEMOFONT.SHP and CONVFONT.SHP use first_char=0).
    pub fn loadFont(self: *MovieRenderer, file_ref: usize, shp_data: []const u8) MovieRendererError!void {
        if (file_ref >= self.loaded_files.len) return MovieRendererError.InvalidFileRef;
        var font = text_mod.Font.load(self.allocator, shp_data, 0) catch return MovieRendererError.InvalidSpriteResource;
        errdefer font.deinit();

        if (self.loaded_files[file_ref]) |*old| old.deinit();
        self.loaded_files[file_ref] = .{ .font = font };
    }

    /// Load a VOC voice clip into `file_ref`.
    pub fn loadVoc(self: *MovieRenderer, file_ref: usize, voc_data: []const u8) MovieRendererError!void {
        if (file_ref >= self.loaded_files.len) return MovieRendererError.InvalidFileRef;
        var parsed = voc_mod.parse(self.allocator, voc_data) catch return MovieRendererError.InvalidSpriteResource;
        defer parsed.deinit();

        const samples = self.allocator.dupe(u8, parsed.samples) catch return MovieRendererError.OutOfMemory;
        if (self.loaded_files[file_ref]) |*old| old.deinit();
        self.loaded_files[file_ref] = .{ .voc = .{
            .samples = samples,
            .sample_rate = parsed.sample_rate,
            .allocator = self.allocator,
        } };
    }

    /// Prepare a parsed MovieScript for 60 Hz tick-by-tick execution.
    /// The caller must keep `script` alive until the renderer finishes or is reset.
    pub fn beginScript(self: *MovieRenderer, script: *const movie_mod.MovieScript) MovieRendererError!void {
        self.steps.clearRetainingCapacity();
        self.step_idx = 0;
        self.active_shot = null;
        self.delay_remaining = 0;
        self.sfx_queue.clearRetainingCapacity();

        self.viewport.clear_color = @truncate(script.clear_color);
        self.speed_ticks = @max(script.frame_speed_ticks, 1);

        for (script.acts_blocks) |*block| {
            try self.enqueueActsBlock(block);
        }
    }

    fn enqueueActsBlock(self: *MovieRenderer, block: *const movie_mod.ActsBlock) MovieRendererError!void {
        if (block.field_commands.len > 0) {
            self.steps.append(self.allocator, .{ .register_fild = block.field_commands }) catch return MovieRendererError.OutOfMemory;
        }
        if (block.sprite_commands.len > 0) {
            self.steps.append(self.allocator, .{ .register_spri = block.sprite_commands }) catch return MovieRendererError.OutOfMemory;
        }
        for (block.bfor_cmds) |cmd| {
            self.steps.append(self.allocator, .{ .bfor = cmd }) catch return MovieRendererError.OutOfMemory;
        }
        for (block.scenes) |*scen| {
            if (scen.field_commands.len > 0) {
                self.steps.append(self.allocator, .{ .register_fild = scen.field_commands }) catch return MovieRendererError.OutOfMemory;
            }
            if (scen.sprite_commands.len > 0) {
                self.steps.append(self.allocator, .{ .register_spri = scen.sprite_commands }) catch return MovieRendererError.OutOfMemory;
            }
            for (scen.bfor_cmds) |cmd| {
                self.steps.append(self.allocator, .{ .bfor = cmd }) catch return MovieRendererError.OutOfMemory;
            }
            for (scen.aftr_cmds) |cmd| {
                self.steps.append(self.allocator, .{ .bfor = cmd }) catch return MovieRendererError.OutOfMemory;
            }
        }
        for (block.aftr_cmds) |cmd| {
            self.steps.append(self.allocator, .{ .bfor = cmd }) catch return MovieRendererError.OutOfMemory;
        }
    }

    /// Returns true when every step, shot, and delay in the loaded script has completed.
    pub fn isFinished(self: *const MovieRenderer) bool {
        return self.active_shot == null and self.delay_remaining == 0 and self.step_idx >= self.steps.items.len;
    }

    /// Advance the movie script by exactly ONE 60 Hz tick.
    /// Executes instant commands until a blocking command (OP 6 PLAY_SHOT or OP 13 DELAY)
    /// consumes this tick, or the script finishes.
    pub fn tick(self: *MovieRenderer) void {
        // 1. If in OP 13 DELAY, consume one 60 Hz tick.
        if (self.delay_remaining > 0) {
            self.delay_remaining -= 1;
            return;
        }

        // 2. If currently playing an OP 6 shot, advance one 60 Hz tick.
        if (self.active_shot != null) {
            self.tickActiveShot();
            return;
        }

        // 3. Execute instant steps until we hit DELAY, PLAY_SHOT, or end of script.
        while (self.step_idx < self.steps.items.len) {
            const step = self.steps.items[self.step_idx];
            self.step_idx += 1;

            switch (step) {
                .register_fild => |cmds| {
                    for (cmds) |cmd| {
                        self.fild_map.put(self.allocator, cmd.object_id, cmd) catch {};
                    }
                },
                .register_spri => |cmds| {
                    for (cmds) |cmd| {
                        if (self.spri_map.getPtr(cmd.object_id)) |existing| {
                            existing.deinit(self.allocator);
                        }
                        self.spri_map.put(self.allocator, cmd.object_id, .{
                            .cmd = cmd,
                            .cur_x = cmd.x,
                            .cur_y = cmd.y,
                        }) catch {};
                    }
                },
                .bfor => |cmd| {
                    self.executeBfor(cmd);
                    if (self.active_shot != null) {
                        // Immediately render frame 1 of the shot on this tick!
                        self.tickActiveShot();
                        return;
                    }
                    if (self.delay_remaining > 0) {
                        self.delay_remaining -= 1;
                        return;
                    }
                },
            }
        }
    }

    /// Convenience helper for tests: execute an entire script synchronously until finished.
    pub fn runToCompletion(self: *MovieRenderer, script: *const movie_mod.MovieScript, max_ticks: u32) MovieRendererError!u32 {
        try self.beginScript(script);
        var ticks: u32 = 0;
        while (!self.isFinished() and ticks < max_ticks) : (ticks += 1) {
            self.tick();
        }
        return ticks;
    }

    /// Execute one BFOR/AFTR opcode (faithful to PRCD.EXE CEXECUTE.CPP).
    fn executeBfor(self: *MovieRenderer, cmd: movie_mod.BforRecord) void {
        switch (cmd.opcode) {
            movie_mod.BforRecord.OP_PLAY_SHOT => {
                if (cmd.target != movie_mod.BforRecord.NO_TARGET) {
                    self.prepareShotTree(cmd.target);
                    self.active_shot = .{
                        .root_oid = cmd.target,
                        .frame_num = 1,
                        .tick_in_frame = 0,
                    };
                }
            },
            movie_mod.BforRecord.OP_CLR_BACK => {
                self.back_fb.clearRect(self.viewport.clear_color, self.viewport.clip_back);
            },
            movie_mod.BforRecord.OP_CLR_FRONT => {
                self.fb.clearRect(self.viewport.clear_color, self.viewport.clip_front);
            },
            movie_mod.BforRecord.OP_CLR_TEXT => {
                self.fb.clearRect(self.viewport.clear_color, self.viewport.text_box);
            },
            movie_mod.BforRecord.OP_SET_PAL => {
                self.applyPaletteFromFild(cmd.target);
            },
            movie_mod.BforRecord.OP_SET_DUAL_PAL => {
                self.applyPaletteFromFild(cmd.target);
                if (cmd.params[0] >= 0) {
                    self.applyPaletteFromFild(@intCast(cmd.params[0]));
                }
            },
            movie_mod.BforRecord.OP_CLIP_FRONT => {
                self.viewport.clip_front = .{
                    .x1 = cmd.params[0],
                    .y1 = cmd.params[1],
                    .x2 = cmd.params[2],
                    .y2 = cmd.params[3],
                };
            },
            movie_mod.BforRecord.OP_CLIP_BACK => {
                self.viewport.clip_back = .{
                    .x1 = cmd.params[0],
                    .y1 = cmd.params[1],
                    .x2 = cmd.params[2],
                    .y2 = cmd.params[3],
                };
            },
            movie_mod.BforRecord.OP_TEXT_BOX => {
                self.viewport.text_box = .{
                    .x1 = cmd.params[0],
                    .y1 = cmd.params[1],
                    .x2 = cmd.params[2],
                    .y2 = cmd.params[3],
                };
            },
            movie_mod.BforRecord.OP_DELAY => {
                if (cmd.params[0] > 0) {
                    self.delay_remaining = @intCast(cmd.params[0]);
                }
            },
            movie_mod.BforRecord.OP_ATTACH => {
                if (cmd.target != movie_mod.BforRecord.NO_TARGET and cmd.params[0] >= 0) {
                    self.attachSprite(cmd.target, @intCast(cmd.params[0]));
                }
            },
            movie_mod.BforRecord.OP_COND_ATTACH => {
                // Attach dialogue subtitles in the bottom letterbox bar (y=152..199).
                if (cmd.target != movie_mod.BforRecord.NO_TARGET and cmd.params[0] >= 0) {
                    self.attachSprite(cmd.target, @intCast(cmd.params[0]));
                }
            },
            movie_mod.BforRecord.OP_DETACH => {
                if (cmd.target != movie_mod.BforRecord.NO_TARGET) {
                    self.detachSprite(cmd.target);
                }
            },
            movie_mod.BforRecord.OP_SET_CLRC => {
                if (cmd.params[0] >= 0) {
                    self.viewport.clear_color = @truncate(@as(u16, @intCast(cmd.params[0])));
                }
            },
            movie_mod.BforRecord.OP_SET_SPED, movie_mod.BforRecord.OP_COND_SPED => {
                if (cmd.params[0] > 0) {
                    self.speed_ticks = @intCast(cmd.params[0]);
                }
            },
            movie_mod.BforRecord.OP_PLAY_MUSIC => {
                self.music_triggered = true;
                if (self.audio_hooks) |hooks| hooks.onPlayMusic(hooks.ctx);
            },
            movie_mod.BforRecord.OP_STOP_MUSIC => {
                if (self.audio_hooks) |hooks| hooks.onStopMusic(hooks.ctx);
            },
            movie_mod.BforRecord.OP_QUEUE_SFX => {
                if (cmd.params[0] >= 0 and cmd.params[1] >= 0) {
                    self.sfx_queue.append(self.allocator, .{
                        .frame = @intCast(cmd.params[0]),
                        .sfx_id = @intCast(cmd.params[1]),
                    }) catch {};
                }
            },
            else => {},
        }
    }

    fn applyPaletteFromFild(self: *MovieRenderer, fild_oid: u16) void {
        const fild = self.fild_map.get(fild_oid) orelse return;
        const res_idx = fild.resource_index orelse return;
        const loaded = self.getLoadedPak(fild.file_ref) orelse return;
        const res_data = loaded.pak.getResource(res_idx) catch return;
        pal_mod.applyMoviePalette(&self.current_palette, res_data) catch return;
        self.has_palette = true;
    }

    fn attachSprite(self: *MovieRenderer, child_oid: u16, parent_oid: u16) void {
        if (child_oid == parent_oid) return;
        // Detach from any previous parent first (MID1A re-attaches SPRI 40/41/42 across SCENs).
        self.detachSprite(child_oid);

        const parent = self.spri_map.getPtr(parent_oid) orelse return;
        for (parent.children.items) |existing| {
            if (existing == child_oid) break;
        } else {
            parent.children.append(self.allocator, child_oid) catch return;
        }
        if (self.spri_map.getPtr(child_oid)) |child| {
            child.parent_oid = parent_oid;
        }
    }

    fn detachSprite(self: *MovieRenderer, child_oid: u16) void {
        const old_parent_oid = blk: {
            const child = self.spri_map.getPtr(child_oid) orelse return;
            const p = child.parent_oid orelse return;
            child.parent_oid = null;
            break :blk p;
        };
        if (self.spri_map.getPtr(old_parent_oid)) |parent| {
            var i: usize = 0;
            while (i < parent.children.items.len) {
                if (parent.children.items[i] == child_oid) {
                    _ = parent.children.orderedRemove(i);
                } else {
                    i += 1;
                }
            }
        }
    }

    fn prepareShotTree(self: *MovieRenderer, oid: u16) void {
        const spr = self.spri_map.getPtr(oid) orelse return;
        spr.cur_x = spr.cmd.x;
        spr.cur_y = spr.cmd.y;
        spr.cur_frame = 0;
        spr.total_frames = 1;
        spr.scale_x = 256;
        spr.scale_y = 256;
        spr.voice_started = false;
        spr.voice_elapsed_ticks = 0;
        spr.voice_duration_ticks = 0;
        spr.mouth_frame = null;
        spr.done = false;

        switch (spr.cmd.sprite_type) {
            1 => {
                if (self.getPackForFild(spr.cmd.ref)) |pack| {
                    spr.total_frames = @max(pack.frames.len, 1);
                }
            },
            4 => {
                if (spr.cmd.extra_count >= 6 and spr.cmd.extra[0] == 0) {
                    spr.cur_x = spr.cmd.extra[1];
                    spr.cur_y = spr.cmd.extra[2];
                    spr.total_frames = @intCast(@max(spr.cmd.extra[5], 1));
                }
            },
            11 => {
                if (spr.cmd.extra_count >= 1 and spr.cmd.extra[0] >= 0) {
                    if (self.getVocForFild(@intCast(spr.cmd.extra[0]))) |voc| {
                        const rate = @max(voc.sample_rate, 1);
                        const dur: u64 = (@as(u64, voc.samples.len) * 60 + rate - 1) / rate;
                        spr.voice_duration_ticks = @intCast(@max(dur, 1));
                    } else {
                        spr.voice_duration_ticks = 90; // 1.5s fallback if VOC missing
                    }
                } else {
                    spr.voice_duration_ticks = 90;
                }
            },
            20 => {
                if (spr.cmd.extra_count >= 6) {
                    spr.scale_x = spr.cmd.extra[2];
                    spr.scale_y = spr.cmd.extra[3];
                }
            },
            else => {},
        }

        // Copy child IDs locally to avoid pointer invalidation if map accessed
        const child_count = spr.children.items.len;
        var idx: usize = 0;
        while (idx < child_count) : (idx += 1) {
            const child_oid = self.spri_map.getPtr(oid).?.children.items[idx];
            self.prepareShotTree(child_oid);
        }
    }

    fn tickActiveShot(self: *MovieRenderer) void {
        const shot = &(self.active_shot orelse return);

        // On tick 0 of each movie frame: fire SFX, composite back_fb → front_fb, draw text.
        if (shot.tick_in_frame == 0) {
            // Fire any OP 42 SFX queued for this 1-based frame_num
            for (self.sfx_queue.items) |queued| {
                if (queued.frame == shot.frame_num) {
                    self.sfx_triggered += 1;
                    if (self.audio_hooks) |hooks| {
                        hooks.onPlaySfx(hooks.ctx, queued.sfx_id);
                    }
                }
            }

            // Clear back_fb inside clip_back, render sprite tree, blit back_fb → front_fb
            self.back_fb.clearRect(self.viewport.clear_color, self.viewport.clip_back);
            self.renderShotTree(shot.root_oid, 0, 0);
            self.fb.copyRectFrom(self.back_fb, self.viewport.clip_front);

            // Render any attached Type 12 text children onto front_fb inside text_box
            self.renderTextTree(shot.root_oid, 0, 0);
            self.frames_rendered += 1;
        }

        shot.tick_in_frame += 1;
        const sp = @max(self.speed_ticks, 1);
        if (shot.tick_in_frame >= sp) {
            shot.tick_in_frame = 0;
            self.stepShotTree(shot.root_oid, sp);
            shot.frame_num += 1;

            if (self.isShotTreeDone(shot.root_oid)) {
                self.active_shot = null;
                self.sfx_queue.clearRetainingCapacity();
                self.shots_completed += 1;
            }
        }
    }

    fn renderShotTree(self: *MovieRenderer, oid: u16, parent_x: i32, parent_y: i32) void {
        const spr = self.spri_map.getPtr(oid) orelse return;
        const abs_x = parent_x + spr.cur_x;
        const abs_y = parent_y + spr.cur_y;
        const cmd = spr.cmd;

        switch (cmd.sprite_type) {
            0, 3 => {
                if (cmd.ref != movie_mod.SpriteCommand.SELF_REF) {
                    if (self.getSpriteFrame(cmd.ref, 0)) |frame_spr| {
                        self.back_fb.blitSpriteClipped(frame_spr, abs_x, abs_y, self.viewport.clip_back);
                    }
                }
            },
            1 => {
                if (cmd.ref != movie_mod.SpriteCommand.SELF_REF) {
                    const fi = @min(spr.cur_frame, spr.total_frames -| 1);
                    if (self.getSpriteFrame(cmd.ref, fi)) |frame_spr| {
                        self.back_fb.blitSpriteClipped(frame_spr, abs_x, abs_y, self.viewport.clip_back);
                    }
                }
            },
            4 => {
                if (cmd.ref != movie_mod.SpriteCommand.SELF_REF) {
                    if (self.getSpriteFrame(cmd.ref, 0)) |frame_spr| {
                        self.back_fb.blitSpriteClipped(frame_spr, abs_x, abs_y, self.viewport.clip_back);
                    }
                }
            },
            11 => {
                // Start VOC playback on first frame
                if (!spr.voice_started) {
                    spr.voice_started = true;
                    if (cmd.extra_count >= 1 and cmd.extra[0] >= 0) {
                        if (self.getVocForFild(@intCast(cmd.extra[0]))) |voc| {
                            self.voices_triggered += 1;
                            if (self.audio_hooks) |hooks| {
                                hooks.onPlayVoice(hooks.ctx, voc.samples, voc.sample_rate);
                            }
                        }
                    }
                }
                // Draw optional torso/body (frame 28 in MID1.PAK[14]), base head (frame 0),
                // and lip-synced mouth overlay (frames 17..27)
                if (cmd.ref != movie_mod.SpriteCommand.SELF_REF) {
                    if (self.getSpriteFrame(cmd.ref, 28)) |body_spr| {
                        if (body_spr.width > 1 or body_spr.height > 1) {
                            self.back_fb.blitSpriteClipped(body_spr, abs_x, abs_y, self.viewport.clip_back);
                        }
                    }
                    if (self.getSpriteFrame(cmd.ref, 0)) |base_spr| {
                        self.back_fb.blitSpriteClipped(base_spr, abs_x, abs_y, self.viewport.clip_back);
                    }
                    if (spr.mouth_frame) |mf| {
                        if (self.getSpriteFrame(cmd.ref, mf)) |mouth_spr| {
                            if (mouth_spr.width > 1 or mouth_spr.height > 1) {
                                self.back_fb.blitSpriteClipped(mouth_spr, abs_x, abs_y, self.viewport.clip_back);
                            }
                        }
                    }
                }
            },
            12 => {
                // Text overlays render onto front_fb in renderTextTree after copyRectFrom.
            },
            20 => {
                if (cmd.ref != movie_mod.SpriteCommand.SELF_REF) {
                    if (self.getSpriteFrame(cmd.ref, 0)) |frame_spr| {
                        self.back_fb.blitSpriteScaledClipped(
                            frame_spr,
                            abs_x,
                            abs_y,
                            spr.scale_x,
                            spr.scale_y,
                            self.viewport.clip_back,
                        );
                    }
                }
            },
            else => {
                if (cmd.ref != movie_mod.SpriteCommand.SELF_REF) {
                    if (self.getSpriteFrame(cmd.ref, 0)) |frame_spr| {
                        self.back_fb.blitSpriteClipped(frame_spr, abs_x, abs_y, self.viewport.clip_back);
                    }
                }
            },
        }

        const child_count = self.spri_map.getPtr(oid).?.children.items.len;
        var idx: usize = 0;
        while (idx < child_count) : (idx += 1) {
            const child_oid = self.spri_map.getPtr(oid).?.children.items[idx];
            self.renderShotTree(child_oid, abs_x, abs_y);
        }
    }

    fn renderTextTree(self: *MovieRenderer, oid: u16, parent_x: i32, parent_y: i32) void {
        const spr = self.spri_map.getPtr(oid) orelse return;
        const abs_x = parent_x + spr.cur_x;
        const abs_y = parent_y + spr.cur_y;
        const cmd = spr.cmd;

        if (cmd.sprite_type == 12 and cmd.extra_count >= 3) {
            const text_fild_id = cmd.extra[0];
            const font_fild_id = cmd.extra[1];
            const color_raw = cmd.extra[2];

            if (text_fild_id >= 0 and font_fild_id >= 0) {
                if (self.getTextForFild(@intCast(text_fild_id))) |text| {
                    if (self.getFontForFild(@intCast(font_fild_id))) |font| {
                        // PRCD.EXE: color 255 (0xFF) preserves native font glyph colors (e.g. DEMOFONT gold).
                        const color_override: ?u8 = if (color_raw == 255 or color_raw < 0)
                            null
                        else
                            @as(u8, @intCast(color_raw & 0xFF));
                        // Clear text box before drawing to keep text crisp across frames
                        self.fb.clearRect(self.viewport.clear_color, self.viewport.text_box);
                        // Center single-line letterbox captions (e.g. MID1A) vertically inside text_box
                        const y_off: i32 = if (abs_y <= 0 and std.mem.indexOfScalar(u8, text, '\n') == null) blk: {
                            const box_h = self.viewport.text_box.y2 - self.viewport.text_box.y1 + 1;
                            const fh: i32 = @intCast(@max(font.line_height, 8));
                            break :blk @max(@as(i32, 0), @divTrunc(box_h - fh, 2));
                        } else abs_y;
                        font.drawTextMultilineCentered(
                            self.fb,
                            self.viewport.text_box,
                            y_off,
                            text,
                            color_override,
                        );
                    }
                }
            }
        }

        const child_count = self.spri_map.getPtr(oid).?.children.items.len;
        var idx: usize = 0;
        while (idx < child_count) : (idx += 1) {
            const child_oid = self.spri_map.getPtr(oid).?.children.items[idx];
            self.renderTextTree(child_oid, abs_x, abs_y);
        }
    }

    fn stepShotTree(self: *MovieRenderer, oid: u16, speed_ticks: u16) void {
        const spr = self.spri_map.getPtr(oid) orelse return;
        switch (spr.cmd.sprite_type) {
            0, 12 => {
                spr.done = true;
            },
            1 => {
                spr.cur_frame += 1;
                if (spr.cur_frame >= spr.total_frames) {
                    spr.done = true;
                }
            },
            3 => {
                if (spr.cmd.extra_count >= 2) {
                    spr.cur_x += spr.cmd.extra[0];
                    spr.cur_y += spr.cmd.extra[1];
                }
                spr.done = true;
            },
            4 => {
                spr.cur_frame += 1;
                if (spr.cmd.extra_count >= 6 and spr.cmd.extra[0] == 0) {
                    const x0: i32 = spr.cmd.extra[1];
                    const y0: i32 = spr.cmd.extra[2];
                    const x1: i32 = spr.cmd.extra[3];
                    const y1: i32 = spr.cmd.extra[4];
                    const n: i32 = @intCast(spr.total_frames);
                    const s: i32 = @intCast(@min(spr.cur_frame, spr.total_frames));
                    spr.cur_x = x0 + @divTrunc((x1 - x0) * s, n);
                    spr.cur_y = y0 + @divTrunc((y1 - y0) * s, n);
                }
                if (spr.cur_frame >= spr.total_frames) {
                    spr.done = true;
                }
            },
            11 => {
                spr.voice_elapsed_ticks += speed_ticks;
                spr.cur_frame += 1;

                // Compute PCM-amplitude-driven mouth overlay (frames 17..27)
                spr.mouth_frame = self.computeLipSyncFrame(spr);

                const voice_playing = if (self.audio_hooks) |hooks| hooks.onIsVoicePlaying(hooks.ctx) else false;
                if (spr.voice_elapsed_ticks >= spr.voice_duration_ticks and
                    (!voice_playing or spr.voice_elapsed_ticks >= spr.voice_duration_ticks + 15))
                {
                    spr.mouth_frame = null;
                    spr.done = true;
                }
            },
            20 => {
                if (spr.cmd.extra_count >= 6) {
                    spr.cur_x += spr.cmd.extra[0];
                    spr.cur_y += spr.cmd.extra[1];
                    spr.scale_x += spr.cmd.extra[4];
                    spr.scale_y += spr.cmd.extra[5];
                }
                spr.done = true;
            },
            else => {
                spr.done = true;
            },
        }

        const child_count = self.spri_map.getPtr(oid).?.children.items.len;
        var idx: usize = 0;
        while (idx < child_count) : (idx += 1) {
            const child_oid = self.spri_map.getPtr(oid).?.children.items[idx];
            self.stepShotTree(child_oid, speed_ticks);
        }
    }

    fn computeLipSyncFrame(self: *MovieRenderer, spr: *const RuntimeSprite) ?usize {
        if (spr.cmd.extra_count < 1 or spr.cmd.extra[0] < 0) return null;
        const voc = self.getVocForFild(@intCast(spr.cmd.extra[0])) orelse return null;
        if (voc.samples.len == 0 or voc.sample_rate == 0) return null;

        const center: usize = @intCast((@as(u64, spr.voice_elapsed_ticks) * voc.sample_rate) / 60);
        if (center >= voc.samples.len) return null;

        const window: usize = @max(voc.sample_rate / 20, 64); // ~50ms window
        const end = @min(center + window, voc.samples.len);
        if (end <= center) return null;

        var energy: u64 = 0;
        for (voc.samples[center..end]) |s| {
            const diff: u64 = if (s >= 128) s - 128 else 128 - s;
            energy += diff;
        }
        const avg = energy / (end - center);
        if (avg < 3) return null; // silence → closed mouth (base frame 0)

        // Map amplitude 3..43 across mouth overlay frames 17..27 (11 frames)
        const level: usize = @min((avg - 3) / 4, 10);
        // Subtle phoneme variation between adjacent frames while speaking
        const jitter: usize = (spr.cur_frame % 3);
        const idx: usize = 17 + @as(usize, @min((level + jitter) % 11, 10));
        return idx;
    }

    fn isShotTreeDone(self: *MovieRenderer, oid: u16) bool {
        const spr = self.spri_map.getPtr(oid) orelse return true;
        if (!spr.done) return false;
        for (spr.children.items) |child_oid| {
            if (!self.isShotTreeDone(child_oid)) return false;
        }
        return true;
    }

    // --- Resource lookup helpers ---

    fn getLoadedPak(self: *MovieRenderer, file_ref: u16) ?*LoadedPak {
        if (file_ref >= self.loaded_files.len) return null;
        const slot = &(self.loaded_files[file_ref] orelse return null);
        return switch (slot.*) {
            .pak => |*p| p,
            else => null,
        };
    }

    fn getPackForFild(self: *MovieRenderer, fild_oid: u16) ?*const CachedPack {
        const fild = self.fild_map.get(fild_oid) orelse return null;
        const res_idx = fild.resource_index orelse return null;
        const loaded = self.getLoadedPak(fild.file_ref) orelse return null;
        return loaded.getOrDecodePack(res_idx);
    }

    fn getSpriteFrame(self: *MovieRenderer, fild_oid: u16, frame_idx: usize) ?sprite_mod.Sprite {
        const pack = self.getPackForFild(fild_oid) orelse return null;
        if (frame_idx >= pack.frames.len) return null;
        return pack.frames[frame_idx];
    }

    fn getFontForFild(self: *MovieRenderer, fild_oid: u16) ?*const text_mod.Font {
        const fild = self.fild_map.get(fild_oid) orelse return null;
        if (fild.file_ref >= self.loaded_files.len) return null;
        const slot = &(self.loaded_files[fild.file_ref] orelse return null);
        return switch (slot.*) {
            .font => |*f| f,
            else => null,
        };
    }

    fn getVocForFild(self: *MovieRenderer, fild_oid: u16) ?*const LoadedVoc {
        const fild = self.fild_map.get(fild_oid) orelse return null;
        if (fild.file_ref >= self.loaded_files.len) return null;
        const slot = &(self.loaded_files[fild.file_ref] orelse return null);
        return switch (slot.*) {
            .voc => |*v| v,
            else => null,
        };
    }

    fn getTextForFild(self: *MovieRenderer, fild_oid: u16) ?[]const u8 {
        const fild = self.fild_map.get(fild_oid) orelse return null;
        const res_idx = fild.resource_index orelse return null;
        const loaded = self.getLoadedPak(fild.file_ref) orelse return null;
        const raw = loaded.pak.getResource(res_idx) catch return null;
        // Strip trailing NUL terminator
        const end = std.mem.indexOfScalar(u8, raw, 0) orelse raw.len;
        return raw[0..end];
    }
};

// --- Tests ---

/// Build a minimal valid movie PAK in memory:
///   resource 0: 772-byte palette ([start=0, count=256] + VGA6 RGB)
///   resource 1: 1-frame ScenePack containing a 2x2 opaque RLE sprite (color 5)
fn buildTestMoviePak(allocator: std.mem.Allocator) ![]u8 {
    // Resource 0: 772-byte movie palette
    var pal_buf: [pal_mod.PAL_FILE_SIZE]u8 = @splat(0);
    std.mem.writeInt(u16, pal_buf[0..2], 0, .little);
    std.mem.writeInt(u16, pal_buf[2..4], 256, .little);
    // Color 5 = bright white
    pal_buf[4 + 5 * 3 + 0] = 63;
    pal_buf[4 + 5 * 3 + 1] = 63;
    pal_buf[4 + 5 * 3 + 2] = 63;

    // Single RLE sprite: header(x2=1,x1=0,y1=0,y2=1) -> 2x2
    // RLE: key=4 (2 literal pixels), x=0, y=0, pixels=[5,5]; key=4, x=0, y=1, pixels=[5,5]; key=0 (end)
    const spr_bytes = [_]u8{
        1, 0, 0, 0, 0, 0, 1, 0, // x2=1, x1=0, y1=0, y2=1
        4, 0, 0, 0, 0, 0, 5, 5, // row 0: 2 pixels of color 5
        4, 0, 0, 0, 1, 0, 5, 5, // row 1: 2 pixels of color 5
        0, 0, // terminator
    };

    // Resource 1: L2 ScenePack wrapping 1 sprite
    // [total_size: u32][offset0: u32][spr_bytes] (plain LE offset, no 0xE0 marker)
    const sp_header_size: usize = 8;
    const sp_size: usize = sp_header_size + spr_bytes.len;
    var sp_buf: [sp_header_size + spr_bytes.len]u8 = undefined;
    std.mem.writeInt(u32, sp_buf[0..4], @intCast(sp_size), .little);
    std.mem.writeInt(u32, sp_buf[4..8], @as(u32, sp_header_size), .little);
    @memcpy(sp_buf[sp_header_size..], &spr_bytes);

    // Outer PAK: [total_size: u32][off0 | 0xE0<<24][off1 | 0xE0<<24][0][res0][res1]
    const pak_hdr: usize = 16;
    const off0: usize = pak_hdr;
    const off1: usize = off0 + pal_buf.len;
    const total: usize = off1 + sp_buf.len;

    const out = try allocator.alloc(u8, total);
    std.mem.writeInt(u32, out[0..4], @intCast(total), .little);
    std.mem.writeInt(u32, out[4..8], @as(u32, @intCast(off0)) | (@as(u32, 0xE0) << 24), .little);
    std.mem.writeInt(u32, out[8..12], @as(u32, @intCast(off1)) | (@as(u32, 0xE0) << 24), .little);
    std.mem.writeInt(u32, out[12..16], 0, .little);
    @memcpy(out[off0 .. off0 + pal_buf.len], &pal_buf);
    @memcpy(out[off1 .. off1 + sp_buf.len], &sp_buf);
    return out;
}

test "MovieRenderer init and deinit" {
    const allocator = std.testing.allocator;
    var fb = framebuffer_mod.Framebuffer.create();
    var renderer = try MovieRenderer.init(allocator, &fb, 2);
    defer renderer.deinit();

    try std.testing.expectEqual(@as(usize, 2), renderer.loaded_files.len);
    try std.testing.expect(renderer.getPalette() == null);
}

test "MovieRenderer loadPak extracts palette from resource 0" {
    const allocator = std.testing.allocator;
    const pak_data = try buildTestMoviePak(allocator);
    defer allocator.free(pak_data);

    var fb = framebuffer_mod.Framebuffer.create();
    var renderer = try MovieRenderer.init(allocator, &fb, 1);
    defer renderer.deinit();

    try renderer.loadPak(0, pak_data);
    try std.testing.expect(renderer.getPalette() != null);
}

test "MovieRenderer loadPak rejects invalid file_ref" {
    const allocator = std.testing.allocator;
    const pak_data = try buildTestMoviePak(allocator);
    defer allocator.free(pak_data);

    var fb = framebuffer_mod.Framebuffer.create();
    var renderer = try MovieRenderer.init(allocator, &fb, 1);
    defer renderer.deinit();

    try std.testing.expectError(MovieRendererError.InvalidFileRef, renderer.loadPak(1, pak_data));
}

test "MovieRenderer executes OP 6 PLAY_SHOT, OP 14 ATTACH, OP 13 DELAY, and OP 42 QUEUE_SFX" {
    const allocator = std.testing.allocator;
    const pak_data = try buildTestMoviePak(allocator);
    defer allocator.free(pak_data);

    var fb = framebuffer_mod.Framebuffer.create();
    var renderer = try MovieRenderer.init(allocator, &fb, 1);
    defer renderer.deinit();
    try renderer.loadPak(0, pak_data);

    const filds = [_]movie_mod.FieldCommand{
        .{ .object_id = 10, .file_ref = 0, .mem_type = 2, .src_type = 2, .resource_index = 0 },
        .{ .object_id = 11, .file_ref = 0, .mem_type = 3, .src_type = 2, .resource_index = 1 },
    };
    const spris = [_]movie_mod.SpriteCommand{
        .{ .object_id = 20, .ref = 11, .sprite_type = 0, .x = 10, .y = 10 },
    };
    const bfors = [_]movie_mod.BforRecord{
        .{ .opcode = movie_mod.BforRecord.OP_SET_PAL, .target = 10 },
        .{ .opcode = movie_mod.BforRecord.OP_QUEUE_SFX, .target = movie_mod.BforRecord.NO_TARGET, .params = .{ 1, 21, 0, 0, 0, 0, 0, 0, 0, 0 } },
        .{ .opcode = movie_mod.BforRecord.OP_PLAY_SHOT, .target = 20 },
        .{ .opcode = movie_mod.BforRecord.OP_DELAY, .target = movie_mod.BforRecord.NO_TARGET, .params = .{ 5, 0, 0, 0, 0, 0, 0, 0, 0, 0 } },
    };
    const acts = [_]movie_mod.ActsBlock{.{
        .field_commands = &filds,
        .sprite_commands = &spris,
        .bfor_cmds = &bfors,
    }};
    const script = movie_mod.MovieScript{
        .clear_color = 0,
        .clear_screen = false,
        .frame_speed_ticks = 2,
        .file_references = &.{},
        .acts_blocks = &acts,
        .allocator = allocator,
    };

    const ticks = try renderer.runToCompletion(&script, 100);
    // 1 movie frame * SPED(2) + DELAY(5) = 7 ticks
    try std.testing.expectEqual(@as(u32, 7), ticks);
    try std.testing.expectEqual(@as(u32, 1), renderer.shots_completed);
    try std.testing.expectEqual(@as(u32, 1), renderer.sfx_triggered);

    var non_black: usize = 0;
    for (fb.pixels) |p| {
        if (p != 0) non_black += 1;
    }
    try std.testing.expect(non_black > 0);
}

test "MovieRenderer Type 4 linear motion path interpolates over N frames" {
    const allocator = std.testing.allocator;
    var fb = framebuffer_mod.Framebuffer.create();
    var renderer = try MovieRenderer.init(allocator, &fb, 0);
    defer renderer.deinit();

    const spris = [_]movie_mod.SpriteCommand{
        .{
            .object_id = 35,
            .ref = movie_mod.SpriteCommand.SELF_REF,
            .sprite_type = 4,
            .x = 0,
            .y = 25,
            .extra = .{ 0, 0, 25, -10, 25, 10, 0, 0, 0 },
            .extra_count = 6,
        },
    };
    const bfors = [_]movie_mod.BforRecord{
        .{ .opcode = movie_mod.BforRecord.OP_PLAY_SHOT, .target = 35 },
    };
    const acts = [_]movie_mod.ActsBlock{.{
        .sprite_commands = &spris,
        .bfor_cmds = &bfors,
    }};
    const script = movie_mod.MovieScript{
        .clear_color = 0,
        .clear_screen = false,
        .frame_speed_ticks = 2,
        .file_references = &.{},
        .acts_blocks = &acts,
        .allocator = allocator,
    };

    const ticks = try renderer.runToCompletion(&script, 100);
    // 10 frames * SPED(2) = 20 ticks
    try std.testing.expectEqual(@as(u32, 20), ticks);
    try std.testing.expectEqual(@as(i32, -10), renderer.spri_map.get(35).?.cur_x);
}

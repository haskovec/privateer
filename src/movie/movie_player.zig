//! Movie player integration for Wing Commander: Privateer intro cinematic.
//!
//! Orchestrates all 12 opening scenes from OPENING.PAK (mid1a → mid1f) at exact
//! 60 Hz DOS timer synchronization (matching PRCD.EXE's AIL 60 Hz timer):
//!   - Loads per-scene FORM:MOVI scripts and FILE slot assets (PAK, SHP font, VOC)
//!   - Carries persistent viewport clip rects across consecutive scenes (MID1A → MID1B)
//!   - Triggers OPENING.GEN music on BFOR OP 22, overlapping combat SFX on OP 42,
//!     and lip-synced VOC speech on SPRI Type 11
//!   - Smooth fade-to-black transition upon completion

const std = @import("std");
const movie_mod = @import("movie.zig");
const movie_renderer_mod = @import("movie_renderer.zig");
const opening_mod = @import("opening.zig");
const tre_mod = @import("../formats/tre.zig");
const pal_mod = @import("../formats/pal.zig");
const framebuffer_mod = @import("../render/framebuffer.zig");
const movie_music_mod = @import("movie_music.zig");
const movie_voice_mod = @import("movie_voice.zig");
const movie_sfx_mod = @import("movie_sfx.zig");
const audio_mod = @import("../audio/audio.zig");
const music_player_mod = @import("../audio/music_player.zig");

/// Playback status returned by the movie player.
pub const Status = enum {
    /// Movie is actively playing scenes.
    playing,
    /// Fading to black before transitioning to title.
    fade_out,
    /// Movie playback complete (or skipped). Transition to title.
    done,
};

/// Number of frames for fade-to-black at movie end (~0.5s at 60fps).
pub const FADE_FRAMES: u32 = 30;

/// Audio state for the intro movie cinematic.
///
/// Manages 3 independent audio layers:
///   1. Music: OPENING.GEN XMIDI → PCM on MusicPlayer (started by BFOR OP 22)
///   2. Voice: SPEECH/MID01/*.VOC on dedicated AudioPlayer (started by SPRI Type 11)
///   3. SFX:   SOUNDFX.PAK on 8-channel MultiChannelPlayer (triggered by BFOR OP 42)
pub const MovieAudio = struct {
    allocator: std.mem.Allocator,

    // Music (OPENING.GEN or Righteous Fire OPEN.GEN → XMIDI → PCM)
    music_pcm: ?[]u8,
    music_track_buf: [48]u8 = @splat(0),
    music_track_len: usize = 0,
    music_player: ?music_player_mod.MusicPlayer,
    music_started: bool,

    // Voice clips (dedicated channel — never cut off by SFX)
    voice_set: movie_voice_mod.MovieVoiceSet,
    voice_player: ?audio_mod.AudioPlayer,

    // Sound effects (SOUNDFX.PAK nested VOC bank + 8-channel mixer)
    sfx_bank: movie_sfx_mod.SfxBank,
    sfx_player: ?audio_mod.MultiChannelPlayer,

    pub fn init(allocator: std.mem.Allocator) MovieAudio {
        return .{
            .allocator = allocator,
            .music_pcm = null,
            .music_player = null,
            .music_started = false,
            .voice_set = movie_voice_mod.MovieVoiceSet.init(allocator),
            .voice_player = null,
            .sfx_bank = movie_sfx_mod.SfxBank.init(allocator),
            .sfx_player = null,
        };
    }

    pub fn deinit(self: *MovieAudio) void {
        self.stopAll();
        if (self.music_player) |*mp| mp.deinit();
        if (self.voice_player) |*vp| vp.deinit();
        if (self.sfx_player) |*sp| sp.deinit();
        if (self.music_pcm) |pcm| self.allocator.free(pcm);
        self.voice_set.deinit();
        self.sfx_bank.deinit();
        self.music_pcm = null;
        self.music_player = null;
        self.voice_player = null;
        self.sfx_player = null;
    }

    /// Load an explicit music track stem referenced by a FORM:MOVI FILE slot
    /// (e.g. `..\..\data\sound\open` → `OPEN.GEN` in Righteous Fire, or `opening` → `OPENING.GEN`).
    /// No-op if the same track is already loaded.
    pub fn loadMusicTrack(
        self: *MovieAudio,
        tre_index: *const tre_mod.TreIndex,
        tre_data: []const u8,
        track_stem: []const u8,
    ) void {
        if (track_stem.len == 0 or track_stem.len > self.music_track_buf.len) return;
        if (self.music_pcm != null and std.ascii.eqlIgnoreCase(self.music_track_buf[0..self.music_track_len], track_stem)) {
            return;
        }
        const new_pcm = movie_music_mod.loadTrackFromTreIndex(
            self.allocator,
            tre_index,
            tre_data,
            track_stem,
        ) catch return;
        if (self.music_pcm) |old_pcm| self.allocator.free(old_pcm);
        self.music_pcm = new_pcm;
        @memcpy(self.music_track_buf[0..track_stem.len], track_stem);
        self.music_track_len = track_stem.len;
    }

    /// Load all audio assets from the TRE archive. Failures are non-fatal.
    pub fn loadFromTre(
        self: *MovieAudio,
        tre_index: *const tre_mod.TreIndex,
        tre_data: []const u8,
    ) void {
        self.music_pcm = movie_music_mod.loadFromTreIndex(
            self.allocator,
            tre_index,
            tre_data,
        ) catch null;

        self.voice_set.loadFromTre(tre_index, tre_data);

        if (tre_index.findEntry("SOUNDFX.PAK")) |entry| {
            if (tre_mod.extractFileData(tre_data, entry.offset, entry.size)) |sfx_data| {
                self.sfx_bank.loadFromPak(sfx_data) catch {};
            } else |_| {}
        }

        std.debug.print("Movie audio: music={s}, sfx={d}\n", .{
            if (self.music_pcm != null) "loaded" else "missing",
            self.sfx_bank.loadedCount(),
        });
    }

    /// Open SDL audio devices for playback. Call after loadFromTre().
    pub fn initPlayback(self: *MovieAudio) void {
        self.music_player = music_player_mod.MusicPlayer.init(self.allocator) catch null;
        self.voice_player = audio_mod.AudioPlayer.init() catch null;
        self.sfx_player = audio_mod.MultiChannelPlayer.init() catch null;
    }

    /// Start playing the opening music track (triggered by BFOR OP 22).
    pub fn startMusic(self: *MovieAudio) void {
        if (self.music_started) return;
        const pcm = self.music_pcm orelse return;
        if (self.music_player) |*mp| {
            const owned = self.allocator.dupe(u8, pcm) catch return;
            mp.playPcm(owned, .opening);
            self.music_started = true;
            std.debug.print("Movie music started ({d} bytes PCM)\n", .{pcm.len});
        }
    }

    pub fn stopMusic(self: *MovieAudio) void {
        if (self.music_player) |*mp| mp.stop();
        self.music_started = false;
    }

    pub fn playVoice(self: *MovieAudio, samples: []const u8, sample_rate: u32) void {
        const vp = &(self.voice_player orelse return);
        vp.play(samples, sample_rate) catch {};
    }

    pub fn isVoicePlaying(self: *const MovieAudio) bool {
        const vp = &(self.voice_player orelse return false);
        return vp.isPlaying();
    }

    /// Play a sound effect by SOUNDFX.PAK inner resource index (triggered by BFOR OP 42).
    pub fn playSfx(self: *MovieAudio, sfx_index: usize) void {
        const sample = self.sfx_bank.getSample(sfx_index) orelse return;
        if (self.sfx_player) |*sp| {
            sp.play(sample.samples, sample.sample_rate) catch {};
        } else if (self.voice_player) |*vp| {
            vp.play(sample.samples, sample.sample_rate) catch {};
        }
    }

    pub fn stopAll(self: *MovieAudio) void {
        if (self.music_player) |*mp| mp.stop();
        if (self.voice_player) |*vp| vp.stop();
        if (self.sfx_player) |*sp| sp.stopAll();
        self.music_started = false;
    }

    pub fn loadedAssetCount(self: *const MovieAudio) usize {
        var count: usize = 0;
        if (self.music_pcm != null) count += 1;
        count += self.voice_set.loadedCount();
        count += self.sfx_bank.loadedCount();
        return count;
    }

    /// Build AudioHooks pointing to this MovieAudio instance.
    pub fn hooks(self: *MovieAudio) movie_renderer_mod.AudioHooks {
        return .{
            .ctx = @ptrCast(self),
            .onPlayMusic = &hookPlayMusic,
            .onStopMusic = &hookStopMusic,
            .onPlayVoice = &hookPlayVoice,
            .onIsVoicePlaying = &hookIsVoicePlaying,
            .onPlaySfx = &hookPlaySfx,
        };
    }

    fn hookPlayMusic(ctx: *anyopaque) void {
        const self: *MovieAudio = @ptrCast(@alignCast(ctx));
        self.startMusic();
    }
    fn hookStopMusic(ctx: *anyopaque) void {
        const self: *MovieAudio = @ptrCast(@alignCast(ctx));
        self.stopMusic();
    }
    fn hookPlayVoice(ctx: *anyopaque, samples: []const u8, sample_rate: u32) void {
        const self: *MovieAudio = @ptrCast(@alignCast(ctx));
        self.playVoice(samples, sample_rate);
    }
    fn hookIsVoicePlaying(ctx: *anyopaque) bool {
        const self: *const MovieAudio = @ptrCast(@alignCast(ctx));
        return self.isVoicePlaying();
    }
    fn hookPlaySfx(ctx: *anyopaque, sfx_id: usize) void {
        const self: *MovieAudio = @ptrCast(@alignCast(ctx));
        self.playSfx(sfx_id);
    }
};

const FileExt = enum { pak, shp, voc, none };

fn extensionLower(basename: []const u8) FileExt {
    if (std.mem.lastIndexOfScalar(u8, basename, '.')) |dot| {
        const ext = basename[dot..];
        if (std.ascii.eqlIgnoreCase(ext, ".pak")) return .pak;
        if (std.ascii.eqlIgnoreCase(ext, ".shp")) return .shp;
        if (std.ascii.eqlIgnoreCase(ext, ".voc")) return .voc;
    }
    return .none;
}

pub const MoviePlayer = struct {
    allocator: std.mem.Allocator,

    // Scene playlist (owned)
    sequence: opening_mod.OpeningSequence,
    current_scene_idx: usize,

    // Current scene state (script is heap-allocated so slice pointers in renderer stay stable)
    script: ?*movie_mod.MovieScript,
    renderer: ?movie_renderer_mod.MovieRenderer,
    viewport_state: movie_renderer_mod.ViewportState,

    // TRE data (borrowed — lifetime must exceed MoviePlayer)
    tre_data: []const u8,
    tre_index: *const tre_mod.TreIndex,

    // Framebuffer (borrowed)
    fb: *framebuffer_mod.Framebuffer,

    // Current palette for presentation
    current_palette: ?pal_mod.Palette,

    // Audio (heap-allocated so AudioHooks ctx pointer remains stable even if MoviePlayer moves)
    audio: ?*MovieAudio,

    // Playback status
    status: Status,
    fade_frame: u32,

    // Cumulative telemetry across all scenes
    total_ticks: u32 = 0,
    total_shots: u32 = 0,
    total_sfx: u32 = 0,
    total_voices: u32 = 0,

    /// Initialize the movie player with a parsed opening sequence.
    /// Takes ownership of `sequence` (will be freed on deinit).
    pub fn init(
        allocator: std.mem.Allocator,
        sequence: opening_mod.OpeningSequence,
        tre_data: []const u8,
        tre_index: *const tre_mod.TreIndex,
        fb: *framebuffer_mod.Framebuffer,
    ) MoviePlayer {
        var player = MoviePlayer{
            .allocator = allocator,
            .sequence = sequence,
            .current_scene_idx = 0,
            .script = null,
            .renderer = null,
            .viewport_state = .{},
            .tre_data = tre_data,
            .tre_index = tre_index,
            .fb = fb,
            .current_palette = null,
            .audio = null,
            .status = .playing,
            .fade_frame = 0,
        };

        if (sequence.sceneCount() == 0) {
            player.status = .done;
            return player;
        }

        player.loadCurrentScene();
        return player;
    }

    /// Initialize a MoviePlayer for a single FORM:MOVI scene (e.g. `"takeoffs"` → `TAKEOFFS.IFF`).
    pub fn initSingleScene(
        allocator: std.mem.Allocator,
        scene_name: []const u8,
        tre_data: []const u8,
        tre_index: *const tre_mod.TreIndex,
        fb: *framebuffer_mod.Framebuffer,
    ) !MoviePlayer {
        const names = try allocator.alloc([]const u8, 1);
        errdefer allocator.free(names);
        names[0] = try allocator.dupe(u8, scene_name);
        const seq = opening_mod.OpeningSequence{
            .scene_names = names,
            .allocator = allocator,
        };
        return init(allocator, seq, tre_data, tre_index, fb);
    }

    /// Load and initialize movie audio (music, voice clips, multi-channel SFX).
    /// Music starts automatically when MID1A executes BFOR OP 22.
    pub fn initAudio(self: *MoviePlayer) void {
        const ma = self.allocator.create(MovieAudio) catch return;
        ma.* = MovieAudio.init(self.allocator);
        ma.loadFromTre(self.tre_index, self.tre_data);
        // If scene 0 already declared a specific music FILE slot (e.g. `open` in Righteous Fire),
        // prefer that exact track over the generic fallback.
        if (self.script) |s| {
            for (s.file_references) |slot| {
                const ref_basename = std.fs.path.basenameWindows(slot.path);
                if (extensionLower(ref_basename) == .none) {
                    ma.loadMusicTrack(self.tre_index, self.tre_data, ref_basename);
                }
            }
        }
        ma.initPlayback();
        self.audio = ma;
        if (self.renderer) |*r| {
            r.setAudioHooks(ma.hooks());
        }
    }

    /// Release all owned resources.
    pub fn deinit(self: *MoviePlayer) void {
        if (self.audio) |a| {
            a.deinit();
            self.allocator.destroy(a);
            self.audio = null;
        }
        if (self.renderer) |*r| {
            r.deinit();
            self.renderer = null;
        }
        if (self.script) |s| {
            s.deinit();
            self.allocator.destroy(s);
            self.script = null;
        }
        self.sequence.deinit();
    }

    /// Get the current palette for framebuffer presentation.
    pub fn getPalette(self: *const MoviePlayer) ?pal_mod.Palette {
        if (self.renderer) |*r| {
            if (r.getPalette()) |p| return p;
        }
        return self.current_palette;
    }

    /// Get the fade multiplier for the current frame.
    pub fn getFade(self: *const MoviePlayer) f32 {
        if (self.status == .fade_out) {
            if (self.fade_frame >= FADE_FRAMES) return 0.0;
            const progress: f32 = @as(f32, @floatFromInt(self.fade_frame)) /
                @as(f32, @floatFromInt(FADE_FRAMES));
            return 1.0 - progress;
        }
        return 1.0;
    }

    /// Skip the intro movie (e.g., Escape/Space). Stops audio and sets status to done.
    pub fn skip(self: *MoviePlayer) void {
        if (self.audio) |a| a.stopAll();
        self.status = .done;
    }

    /// Advance the movie by one 60 Hz game frame.
    pub fn update(self: *MoviePlayer) void {
        switch (self.status) {
            .playing => self.updatePlaying(),
            .fade_out => self.updateFadeOut(),
            .done => {},
        }
    }

    fn updatePlaying(self: *MoviePlayer) void {
        var renderer = &(self.renderer orelse {
            self.status = .done;
            return;
        });

        renderer.tick();
        self.total_ticks += 1;

        if (renderer.getPalette()) |p| {
            self.current_palette = p;
        }

        if (renderer.isFinished()) {
            self.viewport_state = renderer.getViewportState();
            self.total_shots += renderer.shots_completed;
            self.total_sfx += renderer.sfx_triggered;
            self.total_voices += renderer.voices_triggered;
            self.advanceScene();
        }
    }

    fn updateFadeOut(self: *MoviePlayer) void {
        self.fade_frame += 1;
        if (self.fade_frame >= FADE_FRAMES) {
            self.status = .done;
        }
    }

    fn advanceScene(self: *MoviePlayer) void {
        if (self.renderer) |*r| {
            r.deinit();
            self.renderer = null;
        }
        if (self.script) |s| {
            s.deinit();
            self.allocator.destroy(s);
            self.script = null;
        }

        self.current_scene_idx += 1;

        if (self.current_scene_idx >= self.sequence.sceneCount()) {
            if (self.audio) |a| a.stopAll();
            self.status = .fade_out;
            self.fade_frame = 0;
            return;
        }

        self.loadCurrentScene();
    }

    fn loadCurrentScene(self: *MoviePlayer) void {
        while (self.current_scene_idx < self.sequence.sceneCount()) {
            const path = (self.sequence.getSceneTrePath(self.allocator, self.current_scene_idx) catch {
                self.current_scene_idx += 1;
                continue;
            }) orelse {
                self.current_scene_idx += 1;
                continue;
            };
            defer self.allocator.free(path);

            const basename = std.fs.path.basename(path);
            const entry = self.tre_index.findEntry(basename) orelse {
                self.current_scene_idx += 1;
                continue;
            };
            const movi_data = tre_mod.extractFileData(self.tre_data, entry.offset, entry.size) catch {
                self.current_scene_idx += 1;
                continue;
            };

            const script_ptr = self.allocator.create(movie_mod.MovieScript) catch {
                self.status = .done;
                return;
            };
            script_ptr.* = movie_mod.parse(self.allocator, movi_data) catch {
                self.allocator.destroy(script_ptr);
                self.current_scene_idx += 1;
                continue;
            };

            var renderer = movie_renderer_mod.MovieRenderer.init(
                self.allocator,
                self.fb,
                script_ptr.fileSlotCount(),
            ) catch {
                script_ptr.deinit();
                self.allocator.destroy(script_ptr);
                self.current_scene_idx += 1;
                continue;
            };

            // Preserve persistent viewport clip rects & current palette from prior scene
            renderer.setViewportState(self.viewport_state);
            if (self.current_palette) |p| {
                renderer.current_palette = p;
                renderer.has_palette = true;
            }
            if (self.audio) |a| {
                renderer.setAudioHooks(a.hooks());
            }

            // Load all FILE slots referenced by this scene (PAK, SHP font, VOC voice, XMIDI music)
            for (script_ptr.file_references) |slot| {
                const ref_basename = std.fs.path.basenameWindows(slot.path);
                const ext = extensionLower(ref_basename);
                if (ext == .none) {
                    // Extensionless sound track reference (e.g. `opening` or RF `open`)
                    if (self.audio) |a| {
                        a.loadMusicTrack(self.tre_index, self.tre_data, ref_basename);
                    }
                    continue;
                }

                if (self.tre_index.findEntry(ref_basename)) |ref_entry| {
                    const file_data = tre_mod.extractFileData(
                        self.tre_data,
                        ref_entry.offset,
                        ref_entry.size,
                    ) catch continue;

                    switch (ext) {
                        .shp => renderer.loadFont(@as(usize, slot.slot_id), file_data) catch {},
                        .pak => renderer.loadPak(@as(usize, slot.slot_id), file_data) catch {},
                        .voc => renderer.loadVoc(@as(usize, slot.slot_id), file_data) catch {},
                        .none => {},
                    }
                }
            }

            renderer.beginScript(script_ptr) catch {
                renderer.deinit();
                script_ptr.deinit();
                self.allocator.destroy(script_ptr);
                self.current_scene_idx += 1;
                continue;
            };

            if (renderer.getPalette()) |p| {
                self.current_palette = p;
            }

            self.script = script_ptr;
            self.renderer = renderer;

            const scene_name = self.sequence.getSceneName(self.current_scene_idx) orelse "?";
            std.debug.print("Movie scene [{d}/{d}]: {s} ({d} ACTS, SPED={d})\n", .{
                self.current_scene_idx + 1,
                self.sequence.sceneCount(),
                scene_name,
                script_ptr.acts_blocks.len,
                script_ptr.frame_speed_ticks,
            });
            return;
        }

        // Ran out of scenes
        if (self.audio) |a| a.stopAll();
        self.status = .fade_out;
        self.fade_frame = 0;
    }
};

// --- Tests ---

test "MoviePlayer with empty sequence is immediately done" {
    const allocator = std.testing.allocator;
    const names = try allocator.alloc([]const u8, 0);
    const seq = opening_mod.OpeningSequence{
        .scene_names = names,
        .allocator = allocator,
    };

    var fb = framebuffer_mod.Framebuffer.create();
    var player = MoviePlayer.init(allocator, seq, &.{}, undefined, &fb);
    defer player.deinit();

    try std.testing.expectEqual(Status.done, player.status);
}

test "MoviePlayer skip sets status to done" {
    const allocator = std.testing.allocator;
    const names = try allocator.alloc([]const u8, 0);
    const seq = opening_mod.OpeningSequence{
        .scene_names = names,
        .allocator = allocator,
    };

    var fb = framebuffer_mod.Framebuffer.create();
    var player = MoviePlayer.init(allocator, seq, &.{}, undefined, &fb);
    defer player.deinit();

    player.skip();
    try std.testing.expectEqual(Status.done, player.status);
}

test "MoviePlayer getFade returns 1.0 when not fading" {
    const allocator = std.testing.allocator;
    const names = try allocator.alloc([]const u8, 0);
    const seq = opening_mod.OpeningSequence{
        .scene_names = names,
        .allocator = allocator,
    };

    var fb = framebuffer_mod.Framebuffer.create();
    var player = MoviePlayer.init(allocator, seq, &.{}, undefined, &fb);
    defer player.deinit();

    try std.testing.expectEqual(@as(f32, 1.0), player.getFade());
}

test "MoviePlayer fade_out decreases fade over time" {
    const allocator = std.testing.allocator;
    const names = try allocator.alloc([]const u8, 0);
    const seq = opening_mod.OpeningSequence{
        .scene_names = names,
        .allocator = allocator,
    };

    var fb = framebuffer_mod.Framebuffer.create();
    var player = MoviePlayer.init(allocator, seq, &.{}, undefined, &fb);
    defer player.deinit();

    player.status = .fade_out;
    player.fade_frame = 0;
    try std.testing.expectEqual(@as(f32, 1.0), player.getFade());

    player.fade_frame = FADE_FRAMES / 2;
    const half_fade = player.getFade();
    try std.testing.expect(half_fade < 1.0 and half_fade > 0.0);

    player.fade_frame = FADE_FRAMES;
    try std.testing.expectEqual(@as(f32, 0.0), player.getFade());
}

test "MoviePlayer fade_out completes after FADE_FRAMES updates" {
    const allocator = std.testing.allocator;
    const names = try allocator.alloc([]const u8, 0);
    const seq = opening_mod.OpeningSequence{
        .scene_names = names,
        .allocator = allocator,
    };

    var fb = framebuffer_mod.Framebuffer.create();
    var player = MoviePlayer.init(allocator, seq, &.{}, undefined, &fb);
    defer player.deinit();

    player.status = .fade_out;
    player.fade_frame = 0;

    for (0..FADE_FRAMES) |_| {
        try std.testing.expectEqual(Status.fade_out, player.status);
        player.update();
    }
    try std.testing.expectEqual(Status.done, player.status);
}

test "MovieAudio init and stopAll" {
    const allocator = std.testing.allocator;
    var audio = MovieAudio.init(allocator);
    defer audio.deinit();

    try std.testing.expect(audio.music_pcm == null);
    try std.testing.expect(!audio.music_started);
    try std.testing.expectEqual(@as(usize, 0), audio.loadedAssetCount());

    audio.music_started = true;
    audio.stopAll();
    try std.testing.expect(!audio.music_started);
}

test "MoviePlayer skip stops audio" {
    const allocator = std.testing.allocator;
    const names = try allocator.alloc([]const u8, 0);
    const seq = opening_mod.OpeningSequence{
        .scene_names = names,
        .allocator = allocator,
    };

    var fb = framebuffer_mod.Framebuffer.create();
    var player = MoviePlayer.init(allocator, seq, &.{}, undefined, &fb);
    defer player.deinit();

    const ma = try allocator.create(MovieAudio);
    ma.* = MovieAudio.init(allocator);
    ma.music_started = true;
    player.audio = ma;

    player.skip();
    try std.testing.expectEqual(Status.done, player.status);
    try std.testing.expect(!player.audio.?.music_started);
}

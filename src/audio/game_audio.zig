//! Unified in-game Music & Sound Effects engine for Wing Commander: Privateer.
//!
//! Connects Origin's real XMIDI music archives (`OPENING.GEN`, `OPEN.GEN`,
//! `BASETUNE.GEN`, `BASETUN2.GEN`, `COMBAT.GEN`, `VICTORY.GEN`, `CREDITS.GEN`,
//! with `.ADL` fallback) and `SOUNDFX.PAK` VOC samples into a live, non-blocking
//! multi-channel SDL3 audio controller with:
//!   - Lazy PCM caching per track so transitions between Concourse, Bar,
//!     Commodity Exchange, Ship Dealer, Space Cruise, and Combat are instant.
//!   - Automatic music ducking during voiced NPC conversations.
//!   - One-shot `VICTORY.GEN` fanfare on mission completion that smoothly
//!     resumes the previous ambient track.
//!   - Real `SOUNDFX.PAK` VOC clips mapped onto all 24 `SoundEffect` slots
//!     with procedural synthesis fallback when an archive is absent.
//!   - Headless-safe operation (`enable_hardware_audio = false` or no audio device).

const std = @import("std");
const tre = @import("../formats/tre.zig");
const pak_mod = @import("../formats/pak.zig");
const music_fmt = @import("../formats/music.zig");
const music_player_mod = @import("music_player.zig");
const sound_effects_mod = @import("sound_effects.zig");
const movie_sfx_mod = @import("../movie/movie_sfx.zig");

pub const SoundEffect = sound_effects_mod.SoundEffect;

/// Logical in-game music moods mapped to Privateer's multi-sequence XMIDI tracks.
pub const GameMusicTrack = enum(u8) {
    none = 0,
    title = 1,
    base_concourse = 2,
    base_bar = 3,
    base_exchange = 4,
    base_dealer = 5,
    space_cruise = 6,
    space_combat = 7,
    victory = 8,
    credits = 9,

    pub const COUNT: usize = 10;

    pub fn isLooping(self: GameMusicTrack) bool {
        return self != .none and self != .victory;
    }

    pub fn toLegacyMusicState(self: GameMusicTrack) music_player_mod.MusicState {
        return switch (self) {
            .none => .none,
            .title => .opening,
            .base_concourse, .base_bar, .base_exchange, .base_dealer => .base,
            .space_cruise, .space_combat => .combat,
            .victory => .victory,
            .credits => .credits,
        };
    }
};

/// Describes which XMIDI file stem (with optional fallback stem) and sequence index
/// correspond to a `GameMusicTrack`.
pub const TrackSpec = struct {
    primary_stem: []const u8,
    fallback_stem: ?[]const u8 = null,
    seq_index: usize = 0,
};

/// Resolve the XMIDI filename stem and sequence index for a music mood.
pub fn trackSpec(track: GameMusicTrack, is_righteous_fire: bool) ?TrackSpec {
    return switch (track) {
        .none => null,
        .title => if (is_righteous_fire)
            .{ .primary_stem = "OPEN", .fallback_stem = "OPENING", .seq_index = 0 }
        else
            .{ .primary_stem = "OPENING", .fallback_stem = "OPEN", .seq_index = 0 },
        .base_concourse => if (is_righteous_fire)
            .{ .primary_stem = "BASETUN2", .fallback_stem = "BASETUNE", .seq_index = 0 }
        else
            .{ .primary_stem = "BASETUNE", .seq_index = 0 },
        .base_bar => if (is_righteous_fire)
            .{ .primary_stem = "BASETUN2", .fallback_stem = "BASETUNE", .seq_index = 1 }
        else
            .{ .primary_stem = "BASETUNE", .seq_index = 1 },
        .base_exchange => .{ .primary_stem = "BASETUNE", .seq_index = 2 },
        .base_dealer => .{ .primary_stem = "BASETUNE", .seq_index = 3 },
        // In COMBAT.GEN's inner PAK, resource 0 is a sub-PAK of short stingers,
        // resource 1 (11.9KB) is ambient space flight, and resource 2 (22.5KB) is combat.
        .space_cruise => .{ .primary_stem = "COMBAT", .seq_index = 1 },
        .space_combat => .{ .primary_stem = "COMBAT", .seq_index = 2 },
        .victory => .{ .primary_stem = "VICTORY", .seq_index = 0 },
        .credits => .{ .primary_stem = "CREDITS", .seq_index = 0 },
    };
}

/// Map a `SHIPSTUF.IFF` gun item ID (`0x00`..`0x08`) to its `SoundEffect`.
pub fn gunEffectForItemId(item_id: u8) SoundEffect {
    return switch (item_id) {
        0x00 => .gun_laser,
        0x01 => .gun_mass_driver,
        0x02 => .gun_meson,
        0x03 => .gun_neutron,
        0x04 => .gun_particle,
        0x05 => .gun_tachyon,
        0x06 => .gun_ionic_pulse,
        0x07 => .gun_plasma,
        0x08 => .gun_plasma, // Steltek Gun
        else => .gun_laser,
    };
}

/// Map a `SHIPSTUF.IFF` ordnance item ID (`0x0B`..`0x10`) to missile vs torpedo launch SFX.
pub fn ordnanceEffectForItemId(item_id: u8) SoundEffect {
    return if (item_id == 0x10) .torpedo_launch else .missile_launch;
}

fn renderDirectXmidi(
    allocator: std.mem.Allocator,
    xmidi_data: []const u8,
    seq_index: usize,
) ![]u8 {
    var mf = music_fmt.parse(allocator, xmidi_data) catch return error.InvalidMusicFormat;
    defer mf.deinit();

    if (mf.format != .xmidi or mf.sequences.len == 0) return error.InvalidMusicFormat;

    const chosen_idx = @min(seq_index, mf.sequences.len - 1);
    const seq = mf.sequences[chosen_idx];
    if (seq.event_data.len == 0) return error.EmptySequence;

    const events = music_player_mod.decodeXmidiEvents(allocator, seq.event_data) catch return error.DecodeFailed;
    defer allocator.free(events);
    if (events.len == 0) return error.EmptySequence;

    return music_player_mod.renderEventsToPcm(allocator, events, music_player_mod.MusicPlayer.SAMPLE_RATE);
}

fn unwrapAndRenderXmidi(
    allocator: std.mem.Allocator,
    data: []const u8,
    seq_index: usize,
    depth: u8,
) ![]u8 {
    if (music_fmt.isXmidi(data)) {
        return renderDirectXmidi(allocator, data, seq_index);
    }
    if (depth >= 3) return error.InvalidMusicFormat;

    var archive = pak_mod.parse(allocator, data) catch return error.InvalidMusicFormat;
    defer archive.deinit();
    const count = archive.resourceCount();
    if (count == 0) return error.InvalidMusicFormat;

    // Single-resource wrapper PAKs (like COMBAT.GEN's outer PAK) unwrap resource 0 while preserving seq_index.
    if (count == 1) {
        const inner = archive.getResource(0) catch return error.InvalidMusicFormat;
        return unwrapAndRenderXmidi(allocator, inner, seq_index, depth + 1);
    }

    const res = archive.getResource(@min(seq_index, count - 1)) catch return error.InvalidMusicFormat;
    return unwrapAndRenderXmidi(allocator, res, 0, depth + 1);
}

/// Render a specific XMIDI sequence from raw `.GEN` / `.ADL` bytes to 8-bit unsigned mono PCM.
/// Handles direct XMIDI files (`OPENING.GEN`, `VICTORY.GEN`), single-level PAK-wrapped
/// XMIDI collections (`BASETUNE.GEN`, `BASETUN2.GEN`), and nested PAKs (`COMBAT.GEN`).
pub fn renderXmidiSequenceToPcm(
    allocator: std.mem.Allocator,
    file_data: []const u8,
    seq_index: usize,
) ![]u8 {
    return unwrapAndRenderXmidi(allocator, file_data, seq_index, 0);
}

/// Extract and render a `GameMusicTrack` from an active TRE archive.
/// Tries `.GEN` first then `.ADL` on `primary_stem`, falling back to `fallback_stem` if needed.
pub fn loadTrackPcmFromTre(
    allocator: std.mem.Allocator,
    tre_index: *const tre.TreIndex,
    tre_data: []const u8,
    track: GameMusicTrack,
    is_righteous_fire: bool,
) ![]u8 {
    const spec = trackSpec(track, is_righteous_fire) orelse return error.InvalidTrack;
    const stems = [_]?[]const u8{ spec.primary_stem, spec.fallback_stem };
    const exts = [_][]const u8{ ".GEN", ".ADL" };

    for (stems) |stem_opt| {
        const stem = stem_opt orelse continue;
        for (exts) |ext| {
            var name_buf: [32]u8 = undefined;
            const filename = std.fmt.bufPrint(&name_buf, "{s}{s}", .{ stem, ext }) catch continue;
            if (tre_index.findEntry(filename)) |entry| {
                const raw = tre.extractFileData(tre_data, entry.offset, entry.size) catch continue;
                if (renderXmidiSequenceToPcm(allocator, raw, spec.seq_index)) |pcm| {
                    return pcm;
                } else |_| {}
            }
        }
    }
    return error.TrackNotFound;
}

/// Mapping of `SoundEffect` slots to authentic `SOUNDFX.PAK` inner VOC indices (0..42).
const VocMapping = struct { effect: SoundEffect, voc_index: usize };
const SOUNDFX_MAPPINGS = [_]VocMapping{
    .{ .effect = .gun_laser, .voc_index = 0 },
    .{ .effect = .gun_mass_driver, .voc_index = 1 },
    .{ .effect = .gun_meson, .voc_index = 2 },
    .{ .effect = .gun_neutron, .voc_index = 3 },
    .{ .effect = .gun_particle, .voc_index = 4 },
    .{ .effect = .gun_tachyon, .voc_index = 5 },
    .{ .effect = .gun_ionic_pulse, .voc_index = 6 },
    .{ .effect = .gun_plasma, .voc_index = 7 },
    .{ .effect = .missile_launch, .voc_index = 18 },
    .{ .effect = .torpedo_launch, .voc_index = 19 },
    .{ .effect = .shield_hit, .voc_index = 20 },
    .{ .effect = .armor_hit, .voc_index = 26 },
    .{ .effect = .explosion_small, .voc_index = 24 },
    .{ .effect = .explosion_medium, .voc_index = 23 },
    .{ .effect = .explosion_big, .voc_index = 22 },
    .{ .effect = .explosion_death, .voc_index = 21 },
    .{ .effect = .afterburner_engage, .voc_index = 27 },
    .{ .effect = .afterburner_loop, .voc_index = 28 },
    .{ .effect = .autopilot_engage, .voc_index = 31 },
    .{ .effect = .jump_drive, .voc_index = 39 },
    .{ .effect = .tractor_beam, .voc_index = 30 },
    .{ .effect = .button_click, .voc_index = 34 },
    .{ .effect = .missile_lock_warning, .voc_index = 36 },
    .{ .effect = .comm_beep, .voc_index = 35 },
};

/// Live in-game audio engine managing looping XMIDI music and multi-channel VOC sound effects.
pub const GameAudio = struct {
    allocator: std.mem.Allocator,
    /// Heap-allocated SoundBank so `sound_mixer.bank` remains pointer-stable if `GameAudio` moves.
    sound_bank: *sound_effects_mod.SoundBank,
    /// Decoded VOC samples from `SOUNDFX.PAK` (backing borrowed `SoundSample` slices in `sound_bank`).
    sfx_bank: movie_sfx_mod.SfxBank,
    music_player: ?music_player_mod.MusicPlayer = null,
    sound_mixer: ?sound_effects_mod.SoundMixer = null,

    /// Lazily rendered PCM cache indexed by `@intFromEnum(GameMusicTrack)`.
    track_cache: [GameMusicTrack.COUNT]?[]u8 = @splat(null),
    /// True for slots where loading already failed so we don't retry every frame.
    track_failed: [GameMusicTrack.COUNT]bool = @splat(false),

    active_track: GameMusicTrack = .none,
    resume_track: GameMusicTrack = .none,
    is_righteous_fire: bool = false,
    voc_sfx_loaded: usize = 0,

    music_muted: bool = false,
    sfx_muted: bool = false,
    music_ducked: bool = false,
    music_volume: f32 = 0.45,
    sfx_volume: f32 = 0.85,

    /// Cooldown ticks (at 60Hz) keeping combat music active briefly between dogfight passes.
    combat_hold_ticks: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, enable_hardware_audio: bool) !GameAudio {
        const bank_ptr = try allocator.create(sound_effects_mod.SoundBank);
        errdefer allocator.destroy(bank_ptr);
        bank_ptr.* = sound_effects_mod.SoundBank.init(allocator);
        errdefer bank_ptr.deinit();
        try bank_ptr.loadDefaults();

        var ga = GameAudio{
            .allocator = allocator,
            .sound_bank = bank_ptr,
            .sfx_bank = movie_sfx_mod.SfxBank.init(allocator),
        };

        if (enable_hardware_audio) {
            ga.music_player = music_player_mod.MusicPlayer.init(allocator) catch null;
            if (ga.music_player) |*mp| {
                mp.setVolume(ga.effectiveMusicVolume());
            }
            ga.sound_mixer = sound_effects_mod.SoundMixer.init(bank_ptr) catch null;
            if (ga.sound_mixer) |*sm| {
                sm.setVolume(ga.effectiveSfxVolume());
            }
        }

        return ga;
    }

    pub fn deinit(self: *GameAudio) void {
        if (self.music_player) |*mp| {
            mp.deinit();
            self.music_player = null;
        }
        if (self.sound_mixer) |*sm| {
            sm.deinit();
            self.sound_mixer = null;
        }
        self.clearTrackCache();
        self.sound_bank.deinit();
        self.allocator.destroy(self.sound_bank);
        self.sfx_bank.deinit();
    }

    fn clearTrackCache(self: *GameAudio) void {
        if (self.music_player) |*mp| {
            mp.stop();
        }
        for (&self.track_cache) |*slot| {
            if (slot.*) |buf| {
                self.allocator.free(buf);
                slot.* = null;
            }
        }
        self.track_failed = @splat(false);
        self.active_track = .none;
        self.resume_track = .none;
        self.combat_hold_ticks = 0;
    }

    /// Reload sound effect VOCs from `SOUNDFX.PAK` and reset cached XMIDI tracks for the active TRE.
    pub fn loadFromTre(
        self: *GameAudio,
        tre_index: *const tre.TreIndex,
        tre_data: []const u8,
        is_righteous_fire: bool,
    ) void {
        if (self.sound_mixer) |*sm| sm.stopAll();
        self.clearTrackCache();
        self.is_righteous_fire = is_righteous_fire;

        // Reset SoundBank to procedural defaults before freeing previous SfxBank (which may back borrowed slices)
        self.sound_bank.deinit();
        self.sound_bank.* = sound_effects_mod.SoundBank.init(self.allocator);
        self.sound_bank.loadDefaults() catch {};

        self.sfx_bank.deinit();
        self.sfx_bank = movie_sfx_mod.SfxBank.init(self.allocator);
        self.voc_sfx_loaded = 0;

        if (tre_index.findEntry("SOUNDFX.PAK")) |entry| {
            if (tre.extractFileData(tre_data, entry.offset, entry.size)) |pak_bytes| {
                if (self.sfx_bank.loadFromPak(pak_bytes)) |_| {
                    for (SOUNDFX_MAPPINGS) |m| {
                        if (self.sfx_bank.getSample(m.voc_index)) |sample| {
                            self.sound_bank.load(m.effect, movie_sfx_mod.SfxBank.toSoundSample(sample));
                            self.voc_sfx_loaded += 1;
                        }
                    }
                } else |_| {}
            } else |_| {}
        }
    }

    pub fn effectiveMusicVolume(self: *const GameAudio) f32 {
        if (self.music_muted) return 0.0;
        return if (self.music_ducked) self.music_volume * 0.35 else self.music_volume;
    }

    pub fn effectiveSfxVolume(self: *const GameAudio) f32 {
        return if (self.sfx_muted) 0.0 else self.sfx_volume;
    }

    fn applyVolumes(self: *GameAudio) void {
        if (self.music_player) |*mp| {
            mp.setVolume(self.effectiveMusicVolume());
        }
        if (self.sound_mixer) |*sm| {
            sm.setVolume(self.effectiveSfxVolume());
        }
    }

    /// Duck music during voiced NPC conversations so speech stays clearly audible.
    pub fn setDucked(self: *GameAudio, ducked: bool) void {
        if (self.music_ducked == ducked) return;
        self.music_ducked = ducked;
        self.applyVolumes();
    }

    /// Update music and SFX volume sliders (`0.0..1.0`, from Options screen / `privateer.json`).
    pub fn setVolumes(self: *GameAudio, sfx_volume: f32, music_volume: f32) void {
        self.sfx_volume = std.math.clamp(sfx_volume, 0.0, 1.0);
        self.music_volume = std.math.clamp(music_volume, 0.0, 1.0);
        self.applyVolumes();
    }

    /// Toggle both music and sound effects mute (`Shift+S` classic 1993 Toggle Sound).
    /// Returns true if audio is now muted.
    pub fn toggleAllMute(self: *GameAudio) bool {
        const mute = !(self.music_muted and self.sfx_muted);
        self.music_muted = mute;
        self.sfx_muted = mute;
        self.applyVolumes();
        return mute;
    }

    /// Toggle music mute (`M` key while landed / `Ctrl+M` in space). Returns the new muted state.
    pub fn toggleMusicMute(self: *GameAudio) bool {
        self.music_muted = !self.music_muted;
        self.applyVolumes();
        return self.music_muted;
    }

    /// Toggle sound effects mute. Returns the new muted state.
    pub fn toggleSfxMute(self: *GameAudio) bool {
        self.sfx_muted = !self.sfx_muted;
        self.applyVolumes();
        return self.sfx_muted;
    }

    /// Stop background music immediately (e.g., when the intro movie takes over audio).
    pub fn stopMusic(self: *GameAudio) void {
        if (self.music_player) |*mp| mp.stop();
        self.active_track = .none;
        self.resume_track = .none;
        self.combat_hold_ticks = 0;
    }

    /// Switch to `track` if not already playing it, rendering and caching PCM on first play.
    pub fn setMusicTrack(
        self: *GameAudio,
        track: GameMusicTrack,
        tre_index: *const tre.TreIndex,
        tre_data: []const u8,
    ) void {
        if (track == self.active_track) return;

        // If a one-shot victory fanfare is currently playing, remember the new ambient target
        // to resume once the fanfare finishes instead of cutting it off prematurely.
        if (self.active_track == .victory and track != .none and track != .victory) {
            if (self.music_player) |*mp| {
                if (mp.isPlaying()) {
                    self.resume_track = track;
                    return;
                }
            }
        }

        if (track == .none) {
            self.stopMusic();
            return;
        }

        const idx: usize = @intFromEnum(track);
        if (self.track_cache[idx] == null and !self.track_failed[idx]) {
            if (loadTrackPcmFromTre(self.allocator, tre_index, tre_data, track, self.is_righteous_fire)) |pcm| {
                self.track_cache[idx] = pcm;
            } else |_| {
                self.track_failed[idx] = true;
            }
        }

        const pcm = self.track_cache[idx] orelse return;
        self.active_track = track;
        if (self.music_player) |*mp| {
            mp.setVolume(self.effectiveMusicVolume());
            mp.playPcmBorrowed(pcm, track.toLegacyMusicState(), track.isLooping());
        }
    }

    /// Play the one-shot `VICTORY.GEN` mission-complete fanfare and automatically resume
    /// the current ambient track when it finishes.
    pub fn playVictoryFanfare(
        self: *GameAudio,
        tre_index: *const tre.TreIndex,
        tre_data: []const u8,
    ) void {
        if (self.active_track != .victory) {
            self.resume_track = self.active_track;
        }
        self.active_track = .none; // force switch
        self.setMusicTrack(.victory, tre_index, tre_data);
    }

    /// Play a sound effect on the multi-channel mixer (no-op if muted or headless).
    pub fn playSfx(self: *GameAudio, effect: SoundEffect) void {
        if (self.sfx_muted) return;
        if (self.sound_mixer) |*sm| {
            _ = sm.play(effect);
        }
    }

    /// Maintain music looping and resume ambient track after a one-shot victory fanfare completes.
    pub fn update(
        self: *GameAudio,
        tre_index: *const tre.TreIndex,
        tre_data: []const u8,
    ) void {
        if (self.combat_hold_ticks > 0) self.combat_hold_ticks -= 1;

        if (self.music_player) |*mp| {
            mp.update();
            if (self.active_track == .victory and !mp.isPlaying()) {
                const next = self.resume_track;
                self.resume_track = .none;
                self.active_track = .none;
                if (next != .none) {
                    self.setMusicTrack(next, tre_index, tre_data);
                }
            }
        }
    }
};

// ── Tests ───────────────────────────────────────────────────────────

test "trackSpec selects authentic GEN stems and sequence indices for Original and RF" {
    const orig_title = trackSpec(.title, false).?;
    try std.testing.expectEqualStrings("OPENING", orig_title.primary_stem);
    const rf_title = trackSpec(.title, true).?;
    try std.testing.expectEqualStrings("OPEN", rf_title.primary_stem);

    const orig_base = trackSpec(.base_concourse, false).?;
    try std.testing.expectEqualStrings("BASETUNE", orig_base.primary_stem);
    try std.testing.expectEqual(@as(usize, 0), orig_base.seq_index);

    const rf_bar = trackSpec(.base_bar, true).?;
    try std.testing.expectEqualStrings("BASETUN2", rf_bar.primary_stem);
    try std.testing.expectEqual(@as(usize, 1), rf_bar.seq_index);

    const combat = trackSpec(.space_combat, false).?;
    try std.testing.expectEqualStrings("COMBAT", combat.primary_stem);
    try std.testing.expectEqual(@as(usize, 2), combat.seq_index);
    try std.testing.expect(!GameMusicTrack.victory.isLooping());
    try std.testing.expect(GameMusicTrack.space_combat.isLooping());
}

test "gunEffectForItemId and ordnanceEffectForItemId map SHIPSTUF IDs" {
    try std.testing.expectEqual(SoundEffect.gun_laser, gunEffectForItemId(0x00));
    try std.testing.expectEqual(SoundEffect.gun_mass_driver, gunEffectForItemId(0x01));
    try std.testing.expectEqual(SoundEffect.gun_particle, gunEffectForItemId(0x04));
    try std.testing.expectEqual(SoundEffect.gun_tachyon, gunEffectForItemId(0x05));
    try std.testing.expectEqual(SoundEffect.gun_plasma, gunEffectForItemId(0x07));
    try std.testing.expectEqual(SoundEffect.missile_launch, ordnanceEffectForItemId(0x0C));
    try std.testing.expectEqual(SoundEffect.torpedo_launch, ordnanceEffectForItemId(0x10));
}

test "GameAudio headless init, volume ducking, and mute toggles" {
    var ga = try GameAudio.init(std.testing.allocator, false);
    defer ga.deinit();

    try std.testing.expectEqual(@as(usize, SoundEffect.COUNT), ga.sound_bank.loadedCount());
    const base_vol = ga.effectiveMusicVolume();
    try std.testing.expect(base_vol > 0.0);

    ga.setDucked(true);
    try std.testing.expect(ga.effectiveMusicVolume() < base_vol);
    ga.setDucked(false);
    try std.testing.expectApproxEqAbs(base_vol, ga.effectiveMusicVolume(), 1e-5);

    try std.testing.expect(ga.toggleMusicMute());
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), ga.effectiveMusicVolume(), 1e-5);
    try std.testing.expect(!ga.toggleMusicMute());

    try std.testing.expect(ga.toggleSfxMute());
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), ga.effectiveSfxVolume(), 1e-5);
    try std.testing.expect(!ga.toggleSfxMute());

    // playSfx in headless mode is a clean no-op
    ga.playSfx(.gun_laser);

    // stopMusic clears any leftover combat tension hold timer
    ga.combat_hold_ticks = 360;
    ga.stopMusic();
    try std.testing.expectEqual(@as(u32, 0), ga.combat_hold_ticks);
}

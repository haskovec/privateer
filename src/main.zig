const std = @import("std");
const privateer = @import("privateer");

const iso9660 = privateer.iso9660;
const tre = privateer.tre;
const pak = privateer.pak;
const pal = privateer.pal;
const scene_mod = privateer.scene;
const options_scene_mod = privateer.options_scene;
const scene_renderer = privateer.scene_renderer;
const ship_sprites_mod = privateer.ship_sprites;
const framebuffer_mod = privateer.framebuffer;
const viewport_mod = privateer.viewport;
const game_state_mod = privateer.game_state;
const click_region = privateer.click_region;
const sprite_mod = privateer.sprite;
const room_assets = privateer.room_assets;
const text_mod = privateer.text;
const movie_player_mod = privateer.movie_player;
const opening_mod = privateer.opening;
const movie_music_mod = privateer.movie_music;
const game_audio_mod = privateer.game_audio;
const quine_terminal_mod = privateer.quine_terminal;
const save_load_ui_mod = privateer.save_load_ui;
const options_menu_mod = privateer.options_menu;
const edition_selector_mod = privateer.edition_selector;
const commodity_exchange_ui_mod = privateer.commodity_exchange_ui;
const mission_computer_ui_mod = privateer.mission_computer_ui;
const campaign_mod = privateer.campaign;
const ship_dealer_ui_mod = privateer.ship_dealer_ui;
const nav_map_ui_mod = privateer.nav_map_ui;
const conversation_scene_mod = privateer.conversation_scene;
const config_mod = privateer.config;
const bases_mod = privateer.bases;
const universe_mod = privateer.universe;
const nav_graph_mod = privateer.nav_graph;
const sectors_mod = privateer.sectors;
const tractor_cargo_mod = privateer.tractor_cargo;
const reputation_mod = privateer.reputation;
const landing_fees_mod = privateer.landing_fees;
const weapons_mod = privateer.weapons;
const space_combat_mod = privateer.space_combat;
const cockpit_mod = privateer.cockpit;
const space_flight_mod = privateer.space_flight;
const save_game_mod = privateer.save_game;
const save_slots_mod = privateer.save_slots;
const auto_save_mod = privateer.auto_save;
const shp_mod = privateer.shp;

/// Deferred ship purchase awaiting the player's YES/NO decision in `BUY*.PFC`.
const PendingShipPurchase = struct {
    target_ship_id: u16,
    remaining_credits: i32,
};

/// Holds all live game data and rendering state for the main loop.
const GameState = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    data_dir: []const u8,
    mod_dir: []const u8,
    output_dir: []const u8,
    current_settings: config_mod.Settings,
    options_menu: ?options_menu_mod.OptionsMenu,
    saved_palette_before_options: ?pal.Palette,
    quit_confirm_open: bool,

    // Raw game data (owned ISO: GAME.bin or GAME.DAT)
    game_dat: []const u8,
    pvd: iso9660.PrimaryVolumeDescriptor,
    available_editions: config_mod.AvailableEditions,
    edition: config_mod.GameEdition,
    play_movie: bool,
    edition_selector: edition_selector_mod.EditionSelector,
    // Slice into game_dat for the active TRE archive (PRIV.TRE or RF.TRE)
    tre_data: []const u8,
    // Indexed TRE for fast lookups
    tre_index: tre.TreIndex,

    // Rendering
    fb: framebuffer_mod.Framebuffer,
    palette: pal.Palette,
    /// Saved PCMAIN.PAL so returning to title/registration restores UI colors.
    main_palette: pal.Palette,
    renderer: *privateer.sdl.raw.SDL_Renderer,
    window: *privateer.window.Window,
    viewport_mode: viewport_mod.Mode,

    // Scene & sector navigation systems
    gameflow: scene_mod.GameFlow,
    base_registry: ?bases_mod.BaseRegistry,
    universe: ?universe_mod.Universe,
    nav_graph: ?nav_graph_mod.NavGraph,
    weapon_data: ?weapons_mod.WeaponData,
    nav_map_assets: nav_map_ui_mod.NavMapAssets,
    options_archive: ?options_scene_mod.OptionsArchive,
    state_machine: game_state_mod.GameStateMachine,

    // Active OPTIONS.IFF animated base scene (layers, parked ship, palette, click regions)
    loaded_scene: ?options_scene_mod.LoadedScene,
    // Active base terminal overlays while landed
    exchange_ui: ?commodity_exchange_ui_mod.CommodityExchangeUI,
    mission_ui: ?mission_computer_ui_mod.MissionComputerUI,
    ship_dealer_ui: ?ship_dealer_ui_mod.ShipDealerUI,
    active_conversation: ?conversation_scene_mod.ConversationScene,
    pending_ship_purchase: ?PendingShipPurchase,
    pending_plot_mission: bool,
    pending_guild_join: mission_computer_ui_mod.GuildKind,
    base_status_msg: [64]u8,
    base_status_len: usize,
    base_status_timer: u32,
    conversation_count: u64,
    active_missions: [mission_computer_ui_mod.MAX_ACTIVE_MISSIONS]mission_computer_ui_mod.MissionOffer,
    active_mission_count: usize,
    // Hover label font (OPTFONT.SHP), crisp 7x8 terminal font (CONVFONT.SHP),
    // compact briefing font (MSSGFONT.SHP), cockpit font (PRIVFNT.SHP), cursors
    opt_font: ?text_mod.Font,
    conv_font: ?text_mod.Font,
    comm_font: ?text_mod.Font,
    hud_font: ?text_mod.Font,
    cursor_hover: ?sprite_mod.Sprite,
    cursor_idle: ?sprite_mod.Sprite,

    // Active takeoff sequence, hyperspace jump sequence, space flight, and Nav Map overlay
    takeoff_seq: ?space_flight_mod.TakeoffSequence,
    jump_seq: ?space_flight_mod.JumpSequence,
    space_flight: ?space_flight_mod.SpaceFlight,
    nav_map_ui: ?nav_map_ui_mod.NavMapUI,

    // Player live economy, reputation, landing fees & cargo state
    player_credits: i32,
    player_cargo: tractor_cargo_mod.CargoHold,
    reputation: reputation_mod.PlayerReputation,
    landing_fees: landing_fees_mod.LandingFees,

    // Legacy fallback background/overlays/click regions (used only if OPTIONS.IFF is absent)
    current_bg: ?sprite_mod.Sprite,
    current_overlays: []scene_renderer.PositionedSprite,
    click_regions: []click_region.ClickRegion,

    // Title screen state
    title_bg: ?sprite_mod.Sprite,
    title_palette: ?pal.Palette,
    title_font: ?text_mod.Font,
    /// Fade-in progress for title screen (0 = start of fade, TITLE_FADE_FRAMES = done).
    title_fade_frame: u32,

    // Intro movie player (null when not playing intro)
    movie_player: ?movie_player_mod.MoviePlayer,

    // Quine 4000 registration terminal (null when not in registration)
    quine_terminal: ?quine_terminal_mod.QuineTerminal,
    // Quine 4000 Save/Load & PDA overlay (null when closed)
    save_load_ui: ?save_load_ui_mod.SaveLoadUI,
    // Quine 4000 PDA background sprite (LOADSAVE.SHP sprite 0)
    quine_bg: ?sprite_mod.Sprite,
    // Quine 4000 LCD font (PCFONT.SHP)
    quine_font: ?text_mod.Font,

    // Current save data (populated after registration or load)
    current_save: ?save_game_mod.SaveGameData,

    // Unified in-game XMIDI music & SOUNDFX.PAK VOC sound effects engine
    game_audio: ?game_audio_mod.GameAudio,
    // Decoded 37-angle BM3D ship sprites, 16-angle TARG VDU sprites & BMAP explosion sheets
    space_sprites: ship_sprites_mod.SpaceSpriteBank,
    prev_afterburner: bool,

    frame_count: u64,

    /// Number of frames for the title screen fade-in (~1 second at 60fps).
    const TITLE_FADE_FRAMES: u32 = 60;

    fn deinit(self: *GameState) void {
        if (self.game_audio) |*ga| ga.deinit();
        if (self.movie_player) |*mp| mp.deinit();
        if (self.takeoff_seq) |*ts| ts.deinit();
        if (self.jump_seq) |*js| js.deinit();
        if (self.space_flight) |*sf| sf.deinit();
        self.space_sprites.deinit();
        if (self.exchange_ui) |*ex| ex.deinit();
        if (self.mission_ui) |*mu| mu.deinit();
        if (self.ship_dealer_ui) |*sd| sd.deinit();
        if (self.active_conversation) |*cv| cv.deinit();
        if (self.base_registry) |*br| br.deinit();
        if (self.universe) |*u| u.deinit();
        if (self.nav_graph) |*ng| ng.deinit();
        if (self.weapon_data) |*wd| wd.deinit();
        self.nav_map_assets.deinit();
        if (self.loaded_scene) |*ls| {
            ls.deinit();
        }
        if (self.options_archive) |*oa| {
            oa.deinit();
        }
        if (self.opt_font) |*f| {
            f.deinit();
        }
        if (self.conv_font) |*f| {
            f.deinit();
        }
        if (self.comm_font) |*f| {
            f.deinit();
        }
        if (self.hud_font) |*f| {
            f.deinit();
        }
        if (self.cursor_hover) |*s| {
            var spr = s.*;
            spr.deinit();
        }
        if (self.cursor_idle) |*s| {
            var spr = s.*;
            spr.deinit();
        }
        if (self.current_bg) |*bg| {
            var s = bg.*;
            s.deinit();
        }
        if (self.title_bg) |*bg| {
            var s = bg.*;
            s.deinit();
        }
        if (self.quine_bg) |*bg| {
            var s = bg.*;
            s.deinit();
        }
        if (self.title_font) |*f| {
            f.deinit();
        }
        if (self.quine_font) |*f| {
            f.deinit();
        }
        freeOverlays(self.allocator, self.current_overlays);
        self.allocator.free(self.click_regions);
        self.gameflow.deinit();
        self.tre_index.deinit();
        self.allocator.free(self.data_dir);
        self.allocator.free(self.mod_dir);
        self.allocator.free(self.output_dir);
        self.allocator.free(self.game_dat);
    }
};

/// Convert window pixel coordinates to framebuffer (320x200) coordinates.
fn windowToFb(win: *const privateer.window.Window, wx: f32, wy: f32, vp_mode: viewport_mod.Mode) struct { x: i16, y: i16 } {
    const vp = viewport_mod.compute(vp_mode, @intCast(win.width), @intCast(win.height));
    // Map window coords into viewport-relative coords, then scale to 320x200
    const rx = (wx - vp.x) / vp.w * @as(f32, framebuffer_mod.WIDTH);
    const ry = (wy - vp.y) / vp.h * @as(f32, framebuffer_mod.HEIGHT);
    return .{
        .x = @intFromFloat(std.math.clamp(rx, -1000, 1000)),
        .y = @intFromFloat(std.math.clamp(ry, -1000, 1000)),
    };
}

/// Load a specific palette from OPTPALS.PAK by resource index.
fn loadOptpalsPalette(tre_data: []const u8, index: *const tre.TreIndex, pal_idx: usize) ?pal.Palette {
    const entry = index.findEntry("OPTPALS.PAK") orelse return null;
    const file_data = tre.extractFileData(tre_data, entry.offset, entry.size) catch return null;
    var pak_file = pak.parse(std.heap.page_allocator, file_data) catch return null;
    defer pak_file.deinit();
    const pal_data = pak_file.getResource(pal_idx) catch return null;
    if (pal_data.len != pal.PAL_FILE_SIZE) return null;
    return pal.parse(pal_data) catch null;
}

/// Load a scene background sprite from a PAK file in the TRE.
fn loadSceneBackground(allocator: std.mem.Allocator, tre_data: []const u8, index: *const tre.TreIndex, pak_name: []const u8, resource_idx: usize) !struct { sprite: sprite_mod.Sprite, palette: ?pal.Palette } {
    const entry = index.findEntry(pak_name) orelse return error.FileNotFound;
    const file_data = try tre.extractFileData(tre_data, entry.offset, entry.size);
    var pak_file = try pak.parse(allocator, file_data);
    defer pak_file.deinit();

    // Check if resource 0 is a palette (772 bytes)
    var scene_palette: ?pal.Palette = null;
    if (pak_file.resourceCount() > 0) {
        const r0 = try pak_file.getResource(0);
        if (r0.len == pal.PAL_FILE_SIZE) {
            scene_palette = try pal.parse(r0);
        }
    }

    const resource = try pak_file.getResource(resource_idx);
    var pack = try scene_renderer.parseScenePack(allocator, resource);
    defer pack.deinit();

    const spr = try pack.decodeSprite(allocator, 0);
    return .{ .sprite = spr, .palette = scene_palette };
}

/// Build click regions from a scene's sprite EFCT data.
/// Each GAMEFLOW sprite INFO byte is a global OPTSHPS.PAK resource index pointing
/// to that hotspot's own scene pack. Sprite 0's header gives the click region bounds.
fn buildClickRegions(allocator: std.mem.Allocator, scene: scene_mod.Scene, optshps_pak: *const pak.PakFile) ![]click_region.ClickRegion {
    var regions: std.ArrayListUnmanaged(click_region.ClickRegion) = .empty;
    defer regions.deinit(allocator);

    for (scene.sprites) |spr| {
        if (spr.effect.len > 0) {
            const action = click_region.parseAction(spr.effect);
            if (action != .none) {
                var x: i16 = 0;
                var y: i16 = 0;
                var w: u16 = 320;
                var h: u16 = 200;

                // Sprite INFO byte = global OPTSHPS.PAK resource index
                // Each hotspot has its own scene pack; sprite 0's header gives bounds
                const resource = optshps_pak.getResource(spr.info) catch null;
                if (resource) |res| {
                    var spr_pack = scene_renderer.parseScenePack(allocator, res) catch null;
                    if (spr_pack) |*sp| {
                        defer sp.deinit();
                        if (sp.getSpriteHeader(0)) |header| {
                            const sw = header.width() catch 0;
                            const sh = header.height() catch 0;
                            if (sw > 0 and sh > 0) {
                                // Sprite screen position when rendered at center (0,0):
                                // top-left = (-x1, -y1)
                                const left: i32 = -@as(i32, header.x1);
                                const top: i32 = -@as(i32, header.y1);
                                x = @intCast(@max(@as(i32, 0), left));
                                y = @intCast(@max(@as(i32, 0), top));
                                w = sw;
                                h = sh;
                            }
                        } else |_| {}
                    }
                }

                try regions.append(allocator, .{
                    .x = x,
                    .y = y,
                    .width = w,
                    .height = h,
                    .sprite_id = spr.info,
                    .action = action,
                });
            }
        }
    }

    return regions.toOwnedSlice(allocator);
}

/// Find which room contains a given scene ID, preferring the current room.
fn findRoomForScene(gameflow: *const scene_mod.GameFlow, scene_id: u8, preferred_room: ?u8) ?u8 {
    // Check preferred room first
    if (preferred_room) |pref| {
        if (gameflow.findRoom(pref)) |room| {
            for (room.scenes) |s| {
                if (s.info == scene_id) return pref;
            }
        }
    }
    // Search all rooms
    for (gameflow.rooms) |room| {
        for (room.scenes) |s| {
            if (s.info == scene_id) return room.info;
        }
    }
    return null;
}

/// Free overlay sprite pixel data and the overlay array itself.
fn freeOverlays(allocator: std.mem.Allocator, overlays: []scene_renderer.PositionedSprite) void {
    for (overlays) |*overlay| {
        var spr = overlay.sprite;
        spr.deinit();
    }
    allocator.free(overlays);
}

/// Load overlay sprites for a scene's interactive hotspots from OPTSHPS.PAK.
/// Each GAMEFLOW sprite INFO byte is a global OPTSHPS.PAK resource index.
/// Sprite 0 of each hotspot's scene pack provides the visual overlay.
fn loadOverlaySprites(allocator: std.mem.Allocator, scene: scene_mod.Scene, optshps_pak: *const pak.PakFile) []scene_renderer.PositionedSprite {
    var overlays: std.ArrayListUnmanaged(scene_renderer.PositionedSprite) = .empty;

    for (scene.sprites) |spr| {
        const resource = optshps_pak.getResource(spr.info) catch continue;
        var spr_pack = scene_renderer.parseScenePack(allocator, resource) catch continue;
        defer spr_pack.deinit();

        // Decode sprite 0 (the visual overlay)
        var decoded = spr_pack.decodeSprite(allocator, 0) catch continue;

        // Overlay sprites are rendered at center (0,0); the header encodes screen position
        overlays.append(allocator, .{
            .sprite = decoded,
            .x = 0,
            .y = 0,
        }) catch {
            decoded.deinit();
            continue;
        };
    }

    return overlays.toOwnedSlice(allocator) catch &.{};
}

/// Load a scene palette from OPTPALS.PAK based on scene ID.
fn loadScenePalette(state: *GameState, scene_id: u8) void {
    // Determine which palette to use
    const room_first_scene: ?u8 = if (state.state_machine.current_room) |rid| blk: {
        const room = state.gameflow.findRoom(rid) orelse break :blk null;
        if (room.scenes.len > 0) break :blk room.scenes[0].info;
        break :blk null;
    } else null;

    const pal_idx = room_assets.paletteIndex(scene_id, room_first_scene) orelse return;

    const optpals_entry = state.tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return;
    const optpals_data = tre.extractFileData(state.tre_data, optpals_entry.offset, optpals_entry.size) catch return;
    var optpals_pak = pak.parse(state.allocator, optpals_data) catch return;
    defer optpals_pak.deinit();

    const pal_resource = optpals_pak.getResource(pal_idx) catch return;
    if (pal_resource.len == pal.PAL_FILE_SIZE) {
        state.palette = pal.parse(pal_resource) catch return;
    }
}

/// Load a landing scene using OPTIONS.IFF (`FORM:BACK`, `FORM:SHIP`, `FORM:RECT`/`FORM:REGN`),
/// paired with `GAMEFLOW.IFF` hotspot actions, `OPTSHPS.PAK` sprite packs, and `OPTPALS.PAK`.
/// Falls back to direct resource indexing only when `OPTIONS.IFF` is unavailable.
fn loadLandingScene(state: *GameState, room_id: u8, scene_id: u8) void {
    // Find the room in gameflow
    const room = state.gameflow.findRoom(room_id) orelse return;

    // Find the scene within the room
    var target_scene: ?scene_mod.Scene = null;
    for (room.scenes) |scn| {
        if (scn.info == scene_id) {
            target_scene = scn;
            break;
        }
    }
    const scn = target_scene orelse return;

    // Update state machine
    state.state_machine.setScene(room_id, scene_id);

    // Free previous OPTIONS.IFF animated scene
    if (state.loaded_scene) |*ls| {
        ls.deinit();
        state.loaded_scene = null;
    }

    // Free previous legacy fallback buffers
    if (state.current_bg) |*bg| {
        var s = bg.*;
        s.deinit();
        state.current_bg = null;
    }
    freeOverlays(state.allocator, state.current_overlays);
    state.current_overlays = &.{};
    state.allocator.free(state.click_regions);
    state.click_regions = &.{};

    // Open OPTSHPS.PAK and OPTPALS.PAK
    const optshps_entry = state.tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return;
    const optshps_data = tre.extractFileData(state.tre_data, optshps_entry.offset, optshps_entry.size) catch return;
    var optshps_pak = pak.parse(state.allocator, optshps_data) catch return;
    defer optshps_pak.deinit();

    // Primary path: OPTIONS.IFF scene engine (exact backgrounds, palettes, animations, ship, hotspots)
    if (state.options_archive) |opt_archive| {
        const optpals_entry = state.tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return;
        const optpals_data = tre.extractFileData(state.tre_data, optpals_entry.offset, optpals_entry.size) catch return;
        var optpals_pak = pak.parse(state.allocator, optpals_data) catch return;
        defer optpals_pak.deinit();

        // Open optional Righteous Fire secondary packs (OPTSHPS2.PAK / OPTPALS2.PAK, IDs >= 300)
        var optshps2_pak: ?pak.PakFile = null;
        if (state.tre_index.findEntry(room_assets.OPTSHPS2_PAK)) |e2| {
            if (tre.extractFileData(state.tre_data, e2.offset, e2.size)) |d2| {
                optshps2_pak = pak.parse(state.allocator, d2) catch null;
            } else |_| {}
        }
        defer if (optshps2_pak) |*p2| p2.deinit();

        var optpals2_pak: ?pak.PakFile = null;
        if (state.tre_index.findEntry(room_assets.OPTPALS2_PAK)) |e2| {
            if (tre.extractFileData(state.tre_data, e2.offset, e2.size)) |d2| {
                optpals2_pak = pak.parse(state.allocator, d2) catch null;
            } else |_| {}
        }
        defer if (optpals2_pak) |*p2| p2.deinit();

        const ship_id: u8 = if (state.current_save) |sv| @truncate(sv.current_ship_id) else @truncate(state.edition.startingShipId());
        if (options_scene_mod.LoadedScene.loadWithSecondary(
            state.allocator,
            opt_archive,
            .{ .primary = &optshps_pak, .secondary = if (optshps2_pak) |*p2| p2 else null },
            .{ .primary = &optpals_pak, .secondary = if (optpals2_pak) |*p2| p2 else null },
            scn,
            ship_id,
        )) |loaded| {
            if (loaded.palette) |scene_pal| {
                state.palette = scene_pal;
            }
            std.debug.print(
                "Scene loaded (OPTIONS.IFF): room={d} scene={d} layers={d} ship={} regions={d}\n",
                .{ room_id, scene_id, loaded.layers.len, loaded.ship_sprite != null, loaded.click_regions.len },
            );
            state.loaded_scene = loaded;
            return;
        } else |err| {
            std.debug.print("Warning: OPTIONS.IFF scene {d} load failed ({}), falling back\n", .{ scene_id, err });
        }
    }

    // Legacy fallback (only if OPTIONS.IFF is missing)
    const bg_resource = optshps_pak.getResource(scene_id) catch return;
    var bg_pack = scene_renderer.parseScenePack(state.allocator, bg_resource) catch return;
    defer bg_pack.deinit();
    state.current_bg = bg_pack.decodeSprite(state.allocator, 0) catch null;
    state.click_regions = buildClickRegions(state.allocator, scn, &optshps_pak) catch &.{};
    state.current_overlays = loadOverlaySprites(state.allocator, scn, &optshps_pak);
    loadScenePalette(state, scene_id);
}

/// Main per-frame update callback.
fn update(state_ptr: *anyopaque) void {
    const state: *GameState = @ptrCast(@alignCast(state_ptr));
    state.frame_count += 1;

    // Hide OS cursor while landed, in conversation, in the edition launcher, in Quine 4000 PDA, or in Options
    if (state.state_machine.state == .landed or
        state.state_machine.state == .conversation or
        state.state_machine.state == .edition_select or
        state.save_load_ui != null or
        state.options_menu != null)
    {
        if (privateer.sdl.raw.SDL_CursorVisible()) {
            _ = privateer.sdl.raw.SDL_HideCursor();
        }
    } else {
        if (!privateer.sdl.raw.SDL_CursorVisible()) {
            _ = privateer.sdl.raw.SDL_ShowCursor();
        }
    }

    // Active Quit Confirmation modal (`Alt + X`)
    if (state.quit_confirm_open) {
        updateQuitConfirm(state);
        updateGameAudio(state);
        return;
    }

    // Active Options Menu overlay (`Alt + O` or Title Screen Options)
    if (state.options_menu != null) {
        updateOptionsMenu(state);
        updateGameAudio(state);
        return;
    }

    // Global 1993 hotkeys (outside registration text entry):
    //   Alt+X -> Quit confirmation dialog
    //   Alt+O -> In-game Options menu (resolution, fullscreen, viewport, SFX/Music volume)
    //   Shift+S -> Toggle all sound/music mute
    if (state.state_machine.state != .registration) {
        for (state.window.keyEvents()) |ev| {
            const alt = (ev.mod & privateer.sdl.raw.SDL_KMOD_ALT) != 0;
            const shift = (ev.mod & privateer.sdl.raw.SDL_KMOD_SHIFT) != 0;
            if (alt and ev.key == privateer.sdl.raw.SDLK_X) {
                state.quit_confirm_open = true;
                updateQuitConfirm(state);
                updateGameAudio(state);
                return;
            }
            if (alt and ev.key == privateer.sdl.raw.SDLK_O) {
                openOptionsMenu(state);
                updateOptionsMenu(state);
                updateGameAudio(state);
                return;
            }
            if (shift and !alt and ev.key == privateer.sdl.raw.SDLK_S) {
                if (state.game_audio) |*ga| {
                    const muted = ga.toggleAllMute();
                    if (state.space_flight) |*sf| {
                        sf.setStatus(if (muted) "SOUND: OFF (SHIFT+S)" else "SOUND: ON (SHIFT+S)");
                    } else {
                        setBaseStatus(state, if (muted) "SOUND: OFF (SHIFT+S)" else "SOUND: ON (SHIFT+S)");
                    }
                }
            }
        }
    }

    if (state.save_load_ui != null) {
        updateSaveLoad(state);
        updateGameAudio(state);
        return;
    }

    switch (state.state_machine.state) {
        .edition_select => updateEditionSelect(state),
        .intro_movie => updateIntroMovie(state),
        .title => updateTitle(state),
        .registration => updateRegistration(state),
        .landed => updateLanded(state),
        .animation => updateAnimation(state),
        .space_flight => updateSpaceFlight(state),
        .conversation => updateConversation(state),
        else => updateDefault(state),
    }

    updateGameAudio(state);
}

fn playSfx(state: *GameState, effect: game_audio_mod.SoundEffect) void {
    if (state.game_audio) |*ga| {
        ga.playSfx(effect);
    }
}

fn openOptionsMenu(state: *GameState) void {
    state.current_settings.fullscreen = state.window.fullscreen;
    state.current_settings.viewport_mode = state.viewport_mode;
    state.options_menu = options_menu_mod.OptionsMenu.init(state.current_settings);
    if (state.saved_palette_before_options == null) {
        state.saved_palette_before_options = state.palette;
    }
}

fn closeOptionsMenu(state: *GameState) void {
    state.options_menu = null;
    if (state.saved_palette_before_options) |saved_pal| {
        state.palette = saved_pal;
        state.saved_palette_before_options = null;
    } else if (state.state_machine.state == .landed) {
        if (state.loaded_scene) |ls| {
            if (ls.palette) |p| state.palette = p;
        }
    }
    if (state.state_machine.state == .title) {
        state.title_fade_frame = GameState.TITLE_FADE_FRAMES;
    }
}

fn applyOptionsSettings(state: *GameState, new_settings: config_mod.Settings) void {
    var sanitized = new_settings;
    sanitized.sanitize();
    state.current_settings = sanitized;
    state.viewport_mode = sanitized.viewport_mode;
    state.window.setFullscreen(sanitized.fullscreen);
    if (!sanitized.fullscreen) {
        state.window.setSize(@intCast(sanitized.windowWidth()), @intCast(sanitized.windowHeight()));
    }
    if (state.game_audio) |*ga| {
        ga.setVolumes(sanitized.sfx_volume, sanitized.music_volume);
    }
    const cfg_to_save = config_mod.Config{
        .data_dir = state.data_dir,
        .mod_dir = state.mod_dir,
        .output_dir = state.output_dir,
        .settings = sanitized,
        .allocator = state.allocator,
    };
    config_mod.save(state.io, state.allocator, cfg_to_save, config_mod.CONFIG_FILE) catch |err| {
        std.debug.print("Warning: failed to save {s}: {}\n", .{ config_mod.CONFIG_FILE, err });
    };
}

fn updateOptionsMenu(state: *GameState) void {
    const om = if (state.options_menu) |*m| m else return;
    const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);

    var result: options_menu_mod.ClickResult = .none;
    for (state.window.keyEvents()) |ev| {
        result = om.handleKey(ev.key);
        if (result != .none) break;
    }
    if (result == .none and state.window.mouse_clicked and fb_pos.x >= 0 and fb_pos.y >= 0) {
        result = om.handleClick(@intCast(fb_pos.x), @intCast(fb_pos.y));
    }

    switch (result) {
        .accept => {
            const accepted = om.editing;
            applyOptionsSettings(state, accepted);
            playSfx(state, .comm_beep);
            closeOptionsMenu(state);
            if (state.space_flight) |*sf| {
                sf.setStatus("OPTIONS SAVED");
            } else {
                setBaseStatus(state, "OPTIONS SAVED");
            }
            return;
        },
        .cancel => {
            playSfx(state, .button_click);
            closeOptionsMenu(state);
            return;
        },
        .none => {},
    }

    const font_ptr: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.quine_font) |*f| f else if (state.title_font) |*f| f else null;
    const is_hover = options_menu_mod.OptionsMenu.isHoveringInteractive(fb_pos.x, fb_pos.y);
    const cursor = if (is_hover) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
    om.renderWithFont(&state.fb, &state.main_palette, font_ptr, cursor, fb_pos.x, fb_pos.y);
    state.fb.applyPalette(&state.main_palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn updateQuitConfirm(state: *GameState) void {
    for (state.window.keyEvents()) |ev| {
        if (ev.key == privateer.sdl.raw.SDLK_Y or ev.key == privateer.sdl.raw.SDLK_RETURN or ev.key == privateer.sdl.raw.SDLK_KP_ENTER) {
            state.window.quit_requested = true;
            state.quit_confirm_open = false;
            return;
        }
        if (ev.key == privateer.sdl.raw.SDLK_N or ev.key == privateer.sdl.raw.SDLK_ESCAPE) {
            state.quit_confirm_open = false;
            return;
        }
    }

    const pal_ref: *const pal.Palette = if (state.space_flight) |*sf| &sf.palette else &state.palette;
    const bg_col = options_scene_mod.findDarkestColor(pal_ref);
    const bright = options_scene_mod.findBrightestColor(pal_ref);
    state.fb.fillRect(60, 72, 200, 56, bg_col);
    state.fb.fillRect(60, 72, 200, 1, bright);
    state.fb.fillRect(60, 127, 200, 1, bright);
    state.fb.fillRect(60, 72, 1, 56, bright);
    state.fb.fillRect(259, 72, 1, 56, bright);
    const font_ptr: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.quine_font) |*f| f else if (state.title_font) |*f| f else null;
    if (font_ptr) |f| {
        const q1 = "QUIT PRIVATEER?";
        const q2 = "[Y / ENTER] YES   [N / ESC] NO";
        const w1 = f.measureText(q1);
        const w2 = f.measureText(q2);
        _ = f.drawTextColored(&state.fb, if (w1 < 320) (320 - w1) / 2 else 72, 86, q1, bright);
        _ = f.drawTextColored(&state.fb, if (w2 < 320) (320 - w2) / 2 else 72, 106, q2, bright);
    }
    state.fb.applyPalette(pal_ref);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn isBarSceneLoaded(state: *const GameState) bool {
    if (state.loaded_scene) |ls| {
        for (ls.click_regions) |reg| {
            if (reg.action == .bartender_conversation or reg.sprite_id == 216) return true;
        }
    }
    return false;
}

/// Synchronize dynamic XMIDI music track, conversation ducking, and looping refills with live game state.
fn updateGameAudio(state: *GameState) void {
    var ga = &(state.game_audio orelse return);

    // Duck background music during voiced NPC conversations so speech stays clearly audible
    ga.setDucked(state.state_machine.state == .conversation);

    if (state.state_machine.state != .space_flight and state.state_machine.state != .combat) {
        ga.combat_hold_ticks = 0;
    }

    const desired_track: game_audio_mod.GameMusicTrack = switch (state.state_machine.state) {
        .intro_movie => .none, // MoviePlayer owns synchronized cinematic soundtrack
        .edition_select, .title, .registration => .title,
        .landed, .conversation, .animation => blk: {
            if (state.exchange_ui != null) break :blk .base_exchange;
            if (state.ship_dealer_ui != null) break :blk .base_dealer;
            if (isBarSceneLoaded(state)) break :blk .base_bar;
            break :blk .base_concourse;
        },
        .space_flight => blk: {
            if (state.space_flight) |*sf| {
                const cres = sf.last_frame_combat;
                if (sf.combat.hasHostileNear(sf.flight.position) or cres.player_hit or cres.enemy_hit or cres.fired_gun_id != null) {
                    ga.combat_hold_ticks = 360; // Keep combat tension active for ~6s between dogfight passes
                }
            }
            break :blk if (ga.combat_hold_ticks > 0) .space_combat else .space_cruise;
        },
        .combat => .space_combat,
        else => .none,
    };

    ga.setMusicTrack(desired_track, &state.tre_index, state.tre_data);
    ga.update(&state.tre_index, state.tre_data);
}

/// Start the active edition's opening movie (from `GFMIDGAM.IFF` -> `OPENING.PAK`)
/// and transition into `.intro_movie`, or directly to `.title` if disabled/unavailable.
fn startOpeningMovie(state: *GameState) void {
    if (state.movie_player) |*mp| {
        mp.deinit();
        state.movie_player = null;
    }

    if (state.play_movie) load_opening: {
        const gfmidgam_entry = state.tre_index.findEntry("GFMIDGAM.IFF") orelse break :load_opening;
        const gfmidgam_data = tre.extractFileData(state.tre_data, gfmidgam_entry.offset, gfmidgam_entry.size) catch break :load_opening;
        var midgame_table = opening_mod.parseMidgameTable(state.allocator, gfmidgam_data) catch break :load_opening;
        defer midgame_table.deinit();

        const opening_filename = midgame_table.getOpeningFilename() orelse break :load_opening;
        const opening_entry = state.tre_index.findEntry(opening_filename) orelse break :load_opening;
        const opening_data = tre.extractFileData(state.tre_data, opening_entry.offset, opening_entry.size) catch break :load_opening;

        const sequence = opening_mod.parsePlaylist(state.allocator, opening_data) catch break :load_opening;
        std.debug.print("Opening sequence loaded for {s} ({d} scenes)\n", .{
            state.edition.displayName(),
            sequence.sceneCount(),
        });

        if (state.game_audio) |*ga| ga.stopMusic();
        state.movie_player = movie_player_mod.MoviePlayer.init(
            state.allocator,
            sequence,
            state.tre_data,
            &state.tre_index,
            &state.fb,
        );
        state.movie_player.?.initAudio();
        state.state_machine.transition(.intro_movie) catch {
            state.state_machine = .{ .state = .intro_movie, .current_room = null, .current_scene = null };
        };
        return;
    }

    state.state_machine.transition(.title) catch {
        state.state_machine = .{ .state = .title, .current_room = null, .current_scene = null };
    };
    state.title_fade_frame = 0;
}

/// Mount a different TRE archive (`PRIV.TRE` or `RF.TRE`) from the already-loaded ISO
/// and reload edition-specific databases (`GAMEFLOW.IFF`, `OPTIONS.IFF`, `BASES.IFF`, `PCMAIN.PAL`).
fn switchEdition(state: *GameState, chosen: config_mod.GameEdition) !void {
    if (chosen == state.edition) return;

    const tre_info = try iso9660.findFile(state.allocator, state.game_dat, state.pvd, chosen.treFilename());
    const new_tre_data = try iso9660.readFileData(state.game_dat, tre_info.lba, tre_info.size);
    var new_tre_index = try tre.TreIndex.build(state.allocator, new_tre_data);
    errdefer new_tre_index.deinit();

    // Load new GAMEFLOW.IFF
    var new_gameflow: scene_mod.GameFlow = .{ .rooms = &.{}, .allocator = state.allocator };
    if (new_tre_index.findEntry("GAMEFLOW.IFF")) |gf_entry| {
        const gf_data = try tre.extractFileData(new_tre_data, gf_entry.offset, gf_entry.size);
        new_gameflow = try scene_mod.parseGameFlow(state.allocator, gf_data);
    }
    errdefer new_gameflow.deinit();

    // Load new OPTIONS.IFF
    var new_options: ?options_scene_mod.OptionsArchive = null;
    if (new_tre_index.findEntry(room_assets.OPTIONS_IFF)) |opt_entry| {
        if (tre.extractFileData(new_tre_data, opt_entry.offset, opt_entry.size)) |od| {
            new_options = options_scene_mod.OptionsArchive.parse(state.allocator, od) catch null;
        } else |_| {}
    }
    errdefer if (new_options) |*oa| oa.deinit();

    // Load new BASES.IFF
    var new_bases: ?bases_mod.BaseRegistry = null;
    if (new_tre_index.findEntry("BASES.IFF")) |b_entry| {
        if (tre.extractFileData(new_tre_data, b_entry.offset, b_entry.size)) |bd| {
            new_bases = bases_mod.parseBases(state.allocator, bd) catch null;
        } else |_| {}
    }
    errdefer if (new_bases) |*br| br.deinit();

    // Load new QUADRANT.IFF, TABLE.DAT, NAVMAP.IFF
    var new_universe: ?universe_mod.Universe = null;
    if (new_tre_index.findEntry(sectors_mod.QUADRANT_IFF)) |q_entry| {
        if (tre.extractFileData(new_tre_data, q_entry.offset, q_entry.size)) |qd| {
            new_universe = universe_mod.parseUniverse(state.allocator, qd) catch null;
        } else |_| {}
    }
    errdefer if (new_universe) |*u| u.deinit();

    var new_nav_graph: ?nav_graph_mod.NavGraph = null;
    if (new_tre_index.findEntry(sectors_mod.TABLE_DAT)) |t_entry| {
        if (tre.extractFileData(new_tre_data, t_entry.offset, t_entry.size)) |td| {
            new_nav_graph = nav_graph_mod.parseNavGraph(state.allocator, td) catch null;
        } else |_| {}
    }
    errdefer if (new_nav_graph) |*ng| ng.deinit();

    const new_navmap_data: ?[]const u8 = if (new_tre_index.findEntry(sectors_mod.NAVMAP_IFF)) |nm_entry|
        tre.extractFileData(new_tre_data, nm_entry.offset, nm_entry.size) catch null
    else
        null;
    var new_nav_map_assets = nav_map_ui_mod.NavMapAssets.init(state.allocator, new_navmap_data);
    errdefer new_nav_map_assets.deinit();

    var new_weapon_data = loadWeaponData(state.allocator, new_tre_data, &new_tre_index);
    errdefer if (new_weapon_data) |*wd| wd.deinit();

    // Free active TRE-dependent state and swap in the chosen edition
    if (state.movie_player) |*mp| {
        mp.deinit();
        state.movie_player = null;
    }
    if (state.loaded_scene) |*ls| {
        ls.deinit();
        state.loaded_scene = null;
    }
    if (state.exchange_ui) |*ex| {
        ex.deinit();
        state.exchange_ui = null;
    }
    if (state.mission_ui) |*mu| {
        mu.deinit();
        state.mission_ui = null;
    }
    if (state.ship_dealer_ui) |*sd| {
        sd.deinit();
        state.ship_dealer_ui = null;
    }
    if (state.active_conversation) |*cv| {
        cv.deinit();
        state.active_conversation = null;
    }
    if (state.jump_seq) |*js| {
        js.deinit();
        state.jump_seq = null;
    }
    state.nav_map_ui = null;
    state.pending_ship_purchase = null;
    state.save_load_ui = null;
    if (state.options_archive) |*oa| oa.deinit();
    if (state.base_registry) |*br| br.deinit();
    if (state.universe) |*u| u.deinit();
    if (state.nav_graph) |*ng| ng.deinit();
    if (state.weapon_data) |*wd| wd.deinit();
    state.nav_map_assets.deinit();
    state.gameflow.deinit();
    state.tre_index.deinit();

    state.edition = chosen;
    state.tre_data = new_tre_data;
    state.tre_index = new_tre_index;
    state.gameflow = new_gameflow;
    state.options_archive = new_options;
    state.base_registry = new_bases;
    state.universe = new_universe;
    state.nav_graph = new_nav_graph;
    state.weapon_data = new_weapon_data;
    state.nav_map_assets = new_nav_map_assets;
    state.player_credits = chosen.startingCredits();
    state.player_cargo = tractor_cargo_mod.CargoHold.init(chosen.startingCargoCapacity());
    state.active_mission_count = 0;
    state.pending_plot_mission = false;
    state.pending_guild_join = .none;
    state.base_status_timer = 0;
    state.base_status_len = 0;
    state.reputation = reputation_mod.PlayerReputation.init(loadAttitudeFromTre(state.allocator, &state.tre_index, state.tre_data));
    state.landing_fees = loadLandingFeesFromTre(state.allocator, &state.tre_index, state.tre_data);
    if (state.game_audio) |*ga| {
        ga.loadFromTre(&state.tre_index, state.tre_data, chosen == .righteous_fire);
    }
    state.space_sprites.deinit();
    state.space_sprites = ship_sprites_mod.SpaceSpriteBank.loadFromTre(state.allocator, &state.tre_index, state.tre_data);

    if (state.tre_index.findEntry("PCMAIN.PAL")) |pal_entry| {
        if (tre.extractFileData(state.tre_data, pal_entry.offset, pal_entry.size)) |pd| {
            if (pal.parse(pd)) |p| {
                state.palette = p;
                state.main_palette = p;
            } else |_| {}
        } else |_| {}
    }

    const title_z: [:0]const u8 = switch (chosen) {
        .privateer => "Wing Commander: Privateer",
        .righteous_fire => "Wing Commander: Privateer - Righteous Fire",
    };
    _ = privateer.sdl.raw.SDL_SetWindowTitle(state.window.sdl_window, title_z.ptr);
    std.debug.print("Mounted {s} ({s}, {d} TRE entries)\n", .{
        chosen.displayName(),
        chosen.treFilename(),
        state.tre_index.count(),
    });
}

fn updateEditionSelect(state: *GameState) void {
    const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);
    state.edition_selector.updateHover(fb_pos.x, fb_pos.y);

    var result: edition_selector_mod.SelectionResult = .none;
    for (state.window.keyEvents()) |ev| {
        result = state.edition_selector.handleKey(ev.key);
        if (result != .none) break;
    }
    if (result == .none and state.window.mouse_clicked) {
        result = state.edition_selector.handleClick(fb_pos.x, fb_pos.y);
    }

    if (result == .exit) {
        state.window.quit_requested = true;
        return;
    }
    if (edition_selector_mod.EditionSelector.toEdition(result)) |chosen| {
        switchEdition(state, chosen) catch |err| {
            std.debug.print("Failed to mount {s}: {}\n", .{ chosen.displayName(), err });
            return;
        };
        startOpeningMovie(state);
        return;
    }

    const pal_ptr = if (state.title_palette) |*tp| tp else &state.palette;
    const title_font: ?*const text_mod.Font = if (state.opt_font) |*f| f else null;
    const body_font: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.comm_font) |*f| f else null;
    const sub_font: ?*const text_mod.Font = if (state.comm_font) |*f| f else body_font;
    const hovered = edition_selector_mod.EditionSelector.hitTestRow(fb_pos.x, fb_pos.y) != null;
    const cursor = if (hovered) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;

    state.edition_selector.render(
        &state.fb,
        pal_ptr,
        state.title_bg,
        title_font,
        body_font,
        sub_font,
        cursor,
        fb_pos.x,
        fb_pos.y,
    );
    state.fb.applyPalette(pal_ptr);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn updateIntroMovie(state: *GameState) void {
    var mp = &(state.movie_player orelse {
        // No movie player — skip to title
        state.state_machine.transition(.title) catch {};
        state.title_fade_frame = 0;
        return;
    });

    // Escape, Space, Enter, or mouse click skips the intro movie
    if (state.window.key_pressed == privateer.sdl.raw.SDLK_ESCAPE or
        state.window.key_pressed == privateer.sdl.raw.SDLK_SPACE or
        state.window.key_pressed == privateer.sdl.raw.SDLK_RETURN or
        state.window.mouse_clicked)
    {
        mp.skip();
    }

    // Advance movie state
    mp.update();

    // Render framebuffer with the movie palette and fade
    if (mp.getPalette()) |pal_val| {
        var movie_pal = pal_val;
        const fade = mp.getFade();
        if (fade < 1.0) {
            state.fb.applyPaletteWithFade(&movie_pal, fade);
        } else {
            state.fb.applyPalette(&movie_pal);
        }
    } else {
        state.fb.applyPalette(&state.palette);
    }

    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );

    // Check if movie is done
    if (mp.status == .done) {
        // Clean up movie player
        mp.deinit();
        state.movie_player = null;
        // Transition to title screen with fade-in
        state.state_machine.transition(.title) catch {};
        state.title_fade_frame = 0;
        std.debug.print("Intro movie complete, transitioning to title screen\n", .{});
    }
}

fn updateTitle(state: *GameState) void {
    // Render title screen
    if (state.title_bg) |bg| {
        const view = scene_renderer.SceneView{ .background = bg };
        scene_renderer.renderScene(&state.fb, view);

        // Menu text (NEW/LOAD/OPTIONS/QUIT) is already part of the pre-rendered
        // title screen image in scene pack 181. No font overlay needed.

        // Fade-in from black over TITLE_FADE_FRAMES (~1 second at 60fps)
        const pal_ptr = if (state.title_palette) |*tp| tp else &state.palette;
        if (state.title_fade_frame < GameState.TITLE_FADE_FRAMES) {
            const fade: f32 = @as(f32, @floatFromInt(state.title_fade_frame)) /
                @as(f32, @floatFromInt(GameState.TITLE_FADE_FRAMES));
            state.fb.applyPaletteWithFade(pal_ptr, fade);
            state.title_fade_frame += 1;
        } else {
            state.fb.applyPalette(pal_ptr);
        }
    } else {
        // No title background loaded — render a basic screen
        state.fb.clear(0);
        state.fb.applyPalette(&state.palette);
    }

    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );

    // Title menu input handling
    // Keyboard shortcuts: N=New, L=Load, O=Options, Q=Quit, Enter/Space=New
    const key = state.window.key_pressed;
    var action: enum { none, new_game, load_game, options, quit } = .none;

    if (key == privateer.sdl.raw.SDLK_N or key == privateer.sdl.raw.SDLK_RETURN or
        key == privateer.sdl.raw.SDLK_SPACE or key == privateer.sdl.raw.SDLK_KP_ENTER)
    {
        action = .new_game;
    } else if (key == privateer.sdl.raw.SDLK_L) {
        action = .load_game;
    } else if (key == privateer.sdl.raw.SDLK_O) {
        action = .options;
    } else if (key == privateer.sdl.raw.SDLK_Q or key == privateer.sdl.raw.SDLK_ESCAPE) {
        action = .quit;
    } else if (state.window.mouse_clicked) {
        // Click in the bottom menu region: detect which item was hit
        const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);
        if (fb_pos.y >= framebuffer_mod.HEIGHT - 20) {
            const quarter = framebuffer_mod.WIDTH / 4;
            if (fb_pos.x < quarter) {
                action = .new_game;
            } else if (fb_pos.x < quarter * 2) {
                action = .load_game;
            } else if (fb_pos.x < quarter * 3) {
                action = .options;
            } else {
                action = .quit;
            }
        } else {
            // Click anywhere else starts a new game (legacy behavior)
            action = .new_game;
        }
    }

    switch (action) {
        .new_game => {
            state.palette = state.main_palette;
            state.state_machine.transition(.registration) catch return;
            state.quine_terminal = quine_terminal_mod.QuineTerminal.init();
        },
        .load_game => {
            openSaveLoad(state, .load, false);
        },
        .options => {
            openOptionsMenu(state);
        },
        .quit => {
            state.window.quit_requested = true;
        },
        .none => {},
    }
}

fn updateRegistration(state: *GameState) void {
    const qt = if (state.quine_terminal) |*t| t else {
        // No terminal — cancel back to title
        state.state_machine.transition(.title) catch {};
        return;
    };

    // Process all key presses received this frame (supports fast typing without drops)
    for (state.window.keyEvents()) |ev| {
        const result = qt.handleKeyPress(ev.key, ev.mod);
        switch (result) {
            .cancelled => {
                state.quine_terminal = null;
                state.state_machine.transition(.title) catch {};
                state.title_fade_frame = GameState.TITLE_FADE_FRAMES; // skip fade on return
                return;
            },
            .completed => {
                completeRegistration(state, qt);
                return;
            },
            .continue_input => {},
        }
    }

    // Handle mouse clicks (PWR cancels, LCD fields & D-pad switch between Name and Callsign)
    if (state.window.mouse_clicked) {
        const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);
        const click_result = qt.handleClick(fb_pos.x, fb_pos.y);
        if (click_result == .cancelled) {
            state.quine_terminal = null;
            state.state_machine.transition(.title) catch {};
            state.title_fade_frame = GameState.TITLE_FADE_FRAMES;
            return;
        }
    }

    // Render Quine terminal with LOADSAVE.SHP background and PCFONT.SHP LCD font
    const font_ptr: ?*const text_mod.Font = if (state.quine_font) |*f| f else if (state.title_font) |*f| f else null;
    qt.render(&state.fb, state.quine_bg, font_ptr);
    state.fb.applyPalette(&state.palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn resolveSystemForBase(state: *const GameState, base_id: u8) u8 {
    if (state.universe) |u| {
        if (u.findSystemForBase(base_id)) |sys_id| return sys_id;
    }
    return if (state.edition == .righteous_fire) 67 else 58;
}

fn hasJumpDriveInstalled(save: *const save_game_mod.SaveGameData) bool {
    const count = @min(@as(usize, save.equipment_count), save_game_mod.MAX_EQUIPMENT);
    for (save.equipment_ids[0..count]) |eq| {
        if (eq == 0x43) return true;
    }
    return false;
}

fn hasTractorBeamInstalled(save: *const save_game_mod.SaveGameData) bool {
    const count = @min(@as(usize, save.equipment_count), save_game_mod.MAX_EQUIPMENT);
    for (save.equipment_ids[0..count]) |eq| {
        if (eq == 0x15) return true;
    }
    return false;
}

fn hasTurret1Installed(save: *const save_game_mod.SaveGameData) bool {
    const want_id: u16 = switch (save.current_ship_id) {
        1, 2 => 0x2C, // Orion / Centurion Tail Turret
        3 => 0x2A, // Galaxy Top Turret
        else => return false,
    };
    const count = @min(@as(usize, save.equipment_count), save_game_mod.MAX_EQUIPMENT);
    for (save.equipment_ids[0..count]) |eq| {
        if (eq == want_id) return true;
    }
    return false;
}

fn hasTurret2Installed(save: *const save_game_mod.SaveGameData) bool {
    if (save.current_ship_id != 3) return false; // Galaxy Bottom Turret only
    const count = @min(@as(usize, save.equipment_count), save_game_mod.MAX_EQUIPMENT);
    for (save.equipment_ids[0..count]) |eq| {
        if (eq == 0x2B) return true;
    }
    return false;
}

fn loadAttitudeFromTre(allocator: std.mem.Allocator, tre_index: *const tre.TreIndex, tre_data: []const u8) reputation_mod.AttitudeData {
    if (tre_index.findEntry(reputation_mod.ATTITUDE_IFF)) |ae| {
        if (tre.extractFileData(tre_data, ae.offset, ae.size)) |raw| {
            return reputation_mod.parseAttitudeAuto(allocator, raw);
        } else |_| {}
    }
    return reputation_mod.defaultAttitude();
}

fn loadLandingFeesFromTre(allocator: std.mem.Allocator, tre_index: *const tre.TreIndex, tre_data: []const u8) landing_fees_mod.LandingFees {
    if (tre_index.findEntry(landing_fees_mod.LANDFEE_IFF)) |le| {
        if (tre.extractFileData(tre_data, le.offset, le.size)) |raw| {
            if (landing_fees_mod.parseLandingFees(allocator, raw)) |lf| return lf else |_| {}
        } else |_| {}
    }
    return .{ .fee = landing_fees_mod.DEFAULT_FEE };
}

fn completeRegistration(state: *GameState, qt: *const quine_terminal_mod.QuineTerminal) void {
    // Initialize new game save data with registered name/callsign and edition defaults
    var save = save_game_mod.SaveGameData{};
    save.setPlayerName(qt.getName());
    save.setPlayerCallsign(qt.getCallsign());
    save.credits = state.edition.startingCredits();
    save.current_ship_id = state.edition.startingShipId();
    ship_dealer_ui_mod.initShipHealthOnSave(&save, save.current_ship_id);
    save.current_base = state.edition.startingBase();
    save.current_system = resolveSystemForBase(state, save.current_base);
    campaign_mod.initForEdition(&save, state.edition == .righteous_fire);
    state.reputation = reputation_mod.PlayerReputation.init(state.reputation.attitude);
    state.reputation.syncToSave(&save.standings);
    if (state.edition == .righteous_fire) {
        // Righteous Fire starter Centurion comes equipped with a Jump Drive (`0x43`)
        save.equipment_ids[0] = 0x43;
        save.equipment_count = 1;
    }
    save.state = .landed;
    state.current_save = save;
    state.player_credits = save.credits;
    state.player_cargo = tractor_cargo_mod.CargoHold.init(state.edition.startingCargoCapacity());
    state.active_mission_count = 0;

    state.quine_terminal = null;
    state.state_machine.transition(.loading) catch return;
    state.state_machine.transition(.landed) catch return;
    if (state.gameflow.findRoom(save.current_base) orelse (if (state.gameflow.rooms.len > 0) &state.gameflow.rooms[0] else null)) |room| {
        if (room.initialSceneId()) |entry_scene| {
            loadLandingScene(state, room.info, entry_scene);
        }
    }
    performAutoSaveNow(state);
    std.debug.print("New game started ({s}): name=\"{s}\" callsign=\"{s}\" base={d} ship={d}\n", .{
        state.edition.displayName(),
        save.getPlayerName(),
        save.getPlayerCallsign(),
        save.current_base,
        save.current_ship_id,
    });
}

fn editionSaveSubdir(edition: config_mod.GameEdition) []const u8 {
    return switch (edition) {
        .privateer => "privateer",
        .righteous_fire => "righteous_fire",
    };
}

fn currentUnixTimestamp(io: std.Io) i64 {
    return std.Io.Clock.real.now(io).toSeconds();
}

/// Snapshot all live player/ship/location/cargo state into a SaveGameData struct.
fn captureSaveData(state: *const GameState) save_game_mod.SaveGameData {
    var save = state.current_save orelse save_game_mod.SaveGameData{};
    save.credits = state.player_credits;
    save.state = state.state_machine.state;
    save.current_room = state.state_machine.current_room;
    save.current_scene = state.state_machine.current_scene;
    if (save.current_base == 0xFF) {
        save.current_base = state.state_machine.current_room orelse state.edition.startingBase();
    }

    // Sync ship hull & shield health
    save.tractor_installed = hasTractorBeamInstalled(&save);
    if (state.space_flight) |sf| {
        ship_dealer_ui_mod.syncHealthToSave(&save, sf.health);
        save.tractor_active = save.tractor_installed and sf.combat.tractor.active;
    } else {
        ship_dealer_ui_mod.ensureShipHealthInitialized(&save);
        if (!save.tractor_installed) save.tractor_active = false;
    }
    state.reputation.syncToSave(&save.standings);

    // Sync cargo hold
    save.cargo_capacity = state.player_cargo.capacity;
    save.cargo_entries = @splat(.{});
    var cargo_count: u8 = 0;
    for (state.player_cargo.entries) |slot| {
        if (slot) |entry| {
            if (cargo_count < save_game_mod.MAX_CARGO_ENTRIES) {
                save.cargo_entries[cargo_count] = .{
                    .commodity_id = entry.commodity_id,
                    .quantity = entry.quantity,
                };
                cargo_count += 1;
            }
        }
    }
    save.cargo_entry_count = cargo_count;
    return save;
}

/// Restore live engine state from a loaded SaveGameData and enter the saved base scene.
fn applyLoadedSave(state: *GameState, loaded: save_game_mod.SaveGameData) void {
    // Close any open overlays or flight controllers
    state.save_load_ui = null;
    if (state.exchange_ui) |*ex| {
        ex.deinit();
        state.exchange_ui = null;
    }
    if (state.mission_ui) |*mu| {
        mu.deinit();
        state.mission_ui = null;
    }
    if (state.ship_dealer_ui) |*sd| {
        sd.deinit();
        state.ship_dealer_ui = null;
    }
    if (state.active_conversation) |*cv| {
        cv.deinit();
        state.active_conversation = null;
    }
    state.pending_ship_purchase = null;
    if (state.takeoff_seq) |*ts| {
        ts.deinit();
        state.takeoff_seq = null;
    }
    if (state.jump_seq) |*js| {
        js.deinit();
        state.jump_seq = null;
    }
    state.nav_map_ui = null;
    if (state.space_flight) |*sf| {
        sf.deinit();
        state.space_flight = null;
    }

    state.current_save = loaded;
    ship_dealer_ui_mod.ensureShipHealthInitialized(&state.current_save.?);
    campaign_mod.normalizeForEdition(&state.current_save.?, state.edition == .righteous_fire);
    state.reputation = reputation_mod.PlayerReputation.initFromSave(state.reputation.attitude, loaded.standings);
    state.reputation.syncToSave(&state.current_save.?.standings);
    state.player_credits = loaded.credits;
    const cap = if (loaded.cargo_capacity > 0) loaded.cargo_capacity else state.edition.startingCargoCapacity();
    var hold = tractor_cargo_mod.CargoHold.init(cap);
    const count = @min(@as(usize, loaded.cargo_entry_count), save_game_mod.MAX_CARGO_ENTRIES);
    for (loaded.cargo_entries[0..count]) |entry| {
        if (entry.quantity > 0) {
            _ = hold.addCargo(entry.commodity_id, entry.quantity);
        }
    }
    state.player_cargo = hold;
    state.active_mission_count = 0;
    state.pending_plot_mission = false;
    state.pending_guild_join = .none;
    state.base_status_timer = 0;
    state.base_status_len = 0;
    restoreActivePlotMissionFromSave(state);

    // Transition cleanly to landed state
    if (state.state_machine.state == .title) {
        state.state_machine.transition(.loading) catch {
            state.state_machine = .{ .state = .landed, .current_room = null, .current_scene = null };
        };
        if (state.state_machine.state == .loading) {
            state.state_machine.transition(.landed) catch {
                state.state_machine = .{ .state = .landed, .current_room = null, .current_scene = null };
            };
        }
    } else if (state.state_machine.state != .landed) {
        state.state_machine = .{ .state = .landed, .current_room = null, .current_scene = null };
    }

    // Load exact saved room & scene if valid, otherwise fall back to base entry scene
    if (loaded.current_room) |rid| {
        if (loaded.current_scene) |sid| {
            if (state.gameflow.findRoom(rid)) |room| {
                for (room.scenes) |sc| {
                    if (sc.info == sid) {
                        loadLandingScene(state, rid, sid);
                        return;
                    }
                }
            }
        }
    }

    const base_id = if (loaded.current_base != 0xFF) loaded.current_base else state.edition.startingBase();
    if (state.gameflow.findRoom(base_id) orelse (if (state.gameflow.rooms.len > 0) &state.gameflow.rooms[0] else null)) |room| {
        if (room.initialSceneId()) |entry_scene| {
            loadLandingScene(state, room.info, entry_scene);
        }
    }
}

/// Write an automatic landing save (`autosave.sav`) to the active edition's save folder.
fn performAutoSaveNow(state: *GameState) void {
    var dir = save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition)) catch return;
    defer dir.close(state.io);

    const data = captureSaveData(state);
    state.current_save = data;
    _ = auto_save_mod.onLanding(state.allocator, state.io, dir, &data, currentUnixTimestamp(state.io));
}

/// Open the Quine 4000 Save/Load & PDA overlay.
fn openSaveLoad(state: *GameState, mode: save_load_ui_mod.Mode, can_save: bool) void {
    var slots: [save_slots_mod.MAX_SLOTS]save_slots_mod.SlotMetadata = undefined;
    for (0..save_slots_mod.MAX_SLOTS) |i| {
        slots[i] = .{ .slot = @intCast(i) };
    }
    var auto_meta: ?save_slots_mod.SlotMetadata = null;

    if (save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition))) |dir_val| {
        var dir = dir_val;
        defer dir.close(state.io);
        slots = save_slots_mod.listSlots(state.io, dir);
        auto_meta = auto_save_mod.getAutoSaveMetadata(state.io, dir);
    } else |_| {}

    state.palette = state.main_palette;
    state.save_load_ui = save_load_ui_mod.SaveLoadUI.init(mode, can_save, slots, auto_meta);
}

fn closeSaveLoad(state: *GameState) void {
    state.save_load_ui = null;
    if (state.state_machine.state == .landed) {
        if (state.loaded_scene) |ls| {
            if (ls.palette) |p| state.palette = p;
        }
    } else if (state.state_machine.state == .title) {
        state.title_fade_frame = GameState.TITLE_FADE_FRAMES;
    }
}

fn refreshSaveLoadSlots(state: *GameState, ui: *save_load_ui_mod.SaveLoadUI) void {
    if (save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition))) |dir_val| {
        var dir = dir_val;
        defer dir.close(state.io);
        ui.refreshSlots(
            save_slots_mod.listSlots(state.io, dir),
            auto_save_mod.getAutoSaveMetadata(state.io, dir),
        );
    } else |_| {}
}

fn updateSaveLoad(state: *GameState) void {
    const ui = if (state.save_load_ui) |*u| u else return;
    ui.tick();

    const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);
    var action: save_load_ui_mod.Action = .none;

    for (state.window.keyEvents()) |ev| {
        action = ui.handleKey(ev.key, state.active_mission_count);
        if (action != .none) break;
    }
    if (action == .none and state.window.mouse_clicked) {
        action = ui.handleClick(fb_pos.x, fb_pos.y, state.active_mission_count);
    }

    switch (action) {
        .none => {},
        .close => {
            closeSaveLoad(state);
            return;
        },
        .save_slot => |slot_num| {
            var dir = save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition)) catch {
                ui.setStatus("Save dir error!");
                return;
            };
            defer dir.close(state.io);

            const data = captureSaveData(state);
            state.current_save = data;
            if (save_slots_mod.saveToSlot(state.allocator, state.io, dir, slot_num, &data, currentUnixTimestamp(state.io))) {
                var msg_buf: [32]u8 = undefined;
                const msg = std.fmt.bufPrint(&msg_buf, "Saved to Slot {d}!", .{slot_num}) catch "Saved!";
                ui.setStatus(msg);
                refreshSaveLoadSlots(state, ui);
            } else |_| {
                ui.setStatus("Save failed!");
            }
        },
        .load_slot => |slot_num| {
            var dir = save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition)) catch {
                ui.setStatus("Save dir error!");
                return;
            };
            defer dir.close(state.io);

            if (save_slots_mod.loadFromSlot(state.io, dir, slot_num)) |loaded| {
                applyLoadedSave(state, loaded.data);
                return;
            } else |_| {
                ui.setStatus("Load failed!");
            }
        },
        .load_autosave => {
            var dir = save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition)) catch {
                ui.setStatus("Save dir error!");
                return;
            };
            defer dir.close(state.io);

            if (auto_save_mod.loadAutoSave(state.io, dir)) |loaded| {
                applyLoadedSave(state, loaded.data);
                return;
            } else |_| {
                ui.setStatus("Auto-save missing!");
            }
        },
        .delete_slot => |slot_num| {
            var dir = save_slots_mod.openSaveDir(state.io, state.allocator, state.output_dir, editionSaveSubdir(state.edition)) catch {
                ui.setStatus("Save dir error!");
                return;
            };
            defer dir.close(state.io);

            if (save_slots_mod.deleteSlot(state.io, dir, slot_num)) {
                var msg_buf: [32]u8 = undefined;
                const msg = std.fmt.bufPrint(&msg_buf, "Deleted Slot {d}", .{slot_num}) catch "Deleted!";
                ui.setStatus(msg);
                refreshSaveLoadSlots(state, ui);
            } else |_| {
                ui.setStatus("Delete failed!");
            }
        },
    }

    const base_idx: u8 = if (state.current_save) |sv| sv.current_base else state.edition.startingBase();
    const base_name: []const u8 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| b.name else "Unknown"
    else
        "Unknown";
    const ship_id: u16 = if (state.current_save) |sv| sv.current_ship_id else state.edition.startingShipId();

    var hint_buf: [96]u8 = undefined;
    const campaign_hint: []const u8 = if (state.current_save) |*sv|
        campaign_mod.formatPdaHint(&hint_buf, sv, state.edition == .righteous_fire)
    else
        "";

    const ctx = save_load_ui_mod.RenderContext{
        .pilot_name = if (state.current_save) |*sv| sv.getPlayerName() else "",
        .pilot_callsign = if (state.current_save) |*sv| sv.getPlayerCallsign() else "",
        .edition_name = state.edition.displayName(),
        .base_name = base_name,
        .ship_name = save_load_ui_mod.shipDisplayName(ship_id),
        .credits = state.player_credits,
        .cargo = &state.player_cargo,
        .active_missions = state.active_missions[0..state.active_mission_count],
        .base_registry = if (state.base_registry) |*reg| reg else null,
        .campaign_hint = campaign_hint,
        .standings = state.reputation.standings,
        .kills_by_faction = if (state.current_save) |sv| sv.kills_by_faction else @splat(0),
        .merchants_guild = if (state.current_save) |*sv| mission_computer_ui_mod.GuildKind.merchants.isMember(sv) else false,
        .mercenaries_guild = if (state.current_save) |*sv| mission_computer_ui_mod.GuildKind.mercenaries.isMember(sv) else false,
    };

    const font_ptr: ?*const text_mod.Font = if (state.quine_font) |*f| f else if (state.title_font) |*f| f else null;
    const is_hover = ui.isHoveringInteractive(fb_pos.x, fb_pos.y);
    const cursor = if (is_hover) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
    ui.render(&state.fb, &state.main_palette, state.quine_bg, font_ptr, cursor, fb_pos.x, fb_pos.y, ctx);
    state.fb.applyPalette(&state.main_palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn openCommodityExchange(state: *GameState) void {
    if (state.exchange_ui) |*ex| {
        ex.deinit();
        state.exchange_ui = null;
    }

    const comod_entry = state.tre_index.findEntry(commodity_exchange_ui_mod.COMODTYP_IFF) orelse return;
    const comod_data = tre.extractFileData(state.tre_data, comod_entry.offset, comod_entry.size) catch return;

    const commstuf_data: ?[]const u8 = if (state.tre_index.findEntry(commodity_exchange_ui_mod.COMMSTUF_IFF)) |ce|
        tre.extractFileData(state.tre_data, ce.offset, ce.size) catch null
    else
        null;

    const optshps_entry = state.tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return;
    const optshps_data = tre.extractFileData(state.tre_data, optshps_entry.offset, optshps_entry.size) catch return;
    var optshps_pak = pak.parse(state.allocator, optshps_data) catch return;
    defer optshps_pak.deinit();

    const optpals_entry = state.tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return;
    const optpals_data = tre.extractFileData(state.tre_data, optpals_entry.offset, optpals_entry.size) catch return;
    var optpals_pak = pak.parse(state.allocator, optpals_data) catch return;
    defer optpals_pak.deinit();

    // Determine current base type ID from BASES.IFF (Achilles = base 0, base_type = 3)
    const base_idx: u8 = if (state.current_save) |sv| sv.current_base else 0;
    const base_type_id: i16 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| @as(i16, b.base_type) else 3
    else
        3;

    const ui = commodity_exchange_ui_mod.CommodityExchangeUI.init(
        state.allocator,
        base_type_id,
        comod_data,
        commstuf_data,
        &optshps_pak,
        &optpals_pak,
    ) catch |err| {
        std.debug.print("Failed to open Commodity Exchange: {}\n", .{err});
        return;
    };
    if (ui.palette) |p| state.palette = p;
    state.exchange_ui = ui;
    std.debug.print("Commodity Exchange opened (base={d}, type={d})\n", .{ base_idx, base_type_id });
}

fn openMissionComputer(state: *GameState) void {
    if (state.mission_ui) |*mu| {
        mu.deinit();
        state.mission_ui = null;
    }
    if (state.ship_dealer_ui) |*sd| {
        sd.deinit();
        state.ship_dealer_ui = null;
    }
    if (state.active_conversation) |*cv| {
        cv.deinit();
        state.active_conversation = null;
    }
    state.pending_ship_purchase = null;
    state.save_load_ui = null;

    const optshps_entry = state.tre_index.findEntry(room_assets.OPTSHPS_PAK) orelse return;
    const optshps_data = tre.extractFileData(state.tre_data, optshps_entry.offset, optshps_entry.size) catch return;
    var optshps_pak = pak.parse(state.allocator, optshps_data) catch return;
    defer optshps_pak.deinit();

    const optpals_entry = state.tre_index.findEntry(room_assets.OPTPALS_PAK) orelse return;
    const optpals_data = tre.extractFileData(state.tre_data, optpals_entry.offset, optpals_entry.size) catch return;
    var optpals_pak = pak.parse(state.allocator, optpals_data) catch return;
    defer optpals_pak.deinit();

    const misntext_data: ?[]const u8 = if (state.tre_index.findEntry(mission_computer_ui_mod.MISNTEXT_IFF)) |me|
        tre.extractFileData(state.tre_data, me.offset, me.size) catch null
    else
        null;

    const scene_id = state.state_machine.current_scene orelse 0;
    const guild: mission_computer_ui_mod.GuildKind = if (scene_id == 59)
        .mercenaries
    else if (scene_id == 61)
        .merchants
    else
        .none;
    const is_member = guild.isMember(ensureCurrentSave(state));

    const ui = mission_computer_ui_mod.MissionComputerUI.initForGuild(
        state.allocator,
        misntext_data,
        &optshps_pak,
        &optpals_pak,
        state.active_missions[0..state.active_mission_count],
        state.frame_count + 1,
        guild,
        is_member,
    ) catch |err| {
        std.debug.print("Failed to open Mission Computer: {}\n", .{err});
        return;
    };
    if (ui.palette) |p| state.palette = p;
    state.mission_ui = ui;
    std.debug.print("Mission Computer opened ({d} missions offered)\n", .{ui.offer_count});
}

fn ensureCurrentSave(state: *GameState) *save_game_mod.SaveGameData {
    if (state.current_save == null) {
        var save = save_game_mod.SaveGameData{};
        save.credits = state.player_credits;
        save.current_ship_id = state.edition.startingShipId();
        ship_dealer_ui_mod.initShipHealthOnSave(&save, save.current_ship_id);
        save.current_base = state.edition.startingBase();
        save.current_system = resolveSystemForBase(state, save.current_base);
        save.cargo_capacity = state.player_cargo.capacity;
        save.state = .landed;
        state.current_save = save;
    } else {
        ship_dealer_ui_mod.ensureShipHealthInitialized(&state.current_save.?);
    }
    return &state.current_save.?;
}

fn openShipDealer(state: *GameState) void {
    if (state.ship_dealer_ui) |*sd| {
        sd.deinit();
        state.ship_dealer_ui = null;
    }
    state.save_load_ui = null;

    const save = ensureCurrentSave(state);

    const shipstuf_data: ?[]const u8 = if (state.tre_index.findEntry(ship_dealer_ui_mod.SHIPSTUF_IFF)) |se|
        tre.extractFileData(state.tre_data, se.offset, se.size) catch null
    else
        null;
    const shipart_data: ?[]const u8 = if (state.tre_index.findEntry(ship_dealer_ui_mod.SHIPART_IFF)) |ae|
        tre.extractFileData(state.tre_data, ae.offset, ae.size) catch null
    else
        null;

    var optshps_pak: ?pak.PakFile = null;
    if (state.tre_index.findEntry(room_assets.OPTSHPS_PAK)) |oe| {
        if (tre.extractFileData(state.tre_data, oe.offset, oe.size)) |od| {
            optshps_pak = pak.parse(state.allocator, od) catch null;
        } else |_| {}
    }
    defer if (optshps_pak) |*p| p.deinit();

    var optpals_pak: ?pak.PakFile = null;
    if (state.tre_index.findEntry(room_assets.OPTPALS_PAK)) |pe| {
        if (tre.extractFileData(state.tre_data, pe.offset, pe.size)) |pd| {
            optpals_pak = pak.parse(state.allocator, pd) catch null;
        } else |_| {}
    }
    defer if (optpals_pak) |*p| p.deinit();

    const ui = ship_dealer_ui_mod.ShipDealerUI.init(
        state.allocator,
        shipstuf_data,
        shipart_data,
        if (optshps_pak) |*p| p else null,
        if (optpals_pak) |*p| p else null,
        save.current_ship_id,
    ) catch |err| {
        std.debug.print("Failed to open Ship Dealer: {}\n", .{err});
        return;
    };
    if (ui.palette) |p| state.palette = p;
    state.ship_dealer_ui = ui;
}

fn startShipPurchaseConversation(state: *GameState, target_ship_id: u16) void {
    const save = ensureCurrentSave(state);
    const current_ship_id = save.current_ship_id;
    const target_ship = ship_dealer_ui_mod.playableShipById(target_ship_id);

    const shipstuf_data: ?[]const u8 = if (state.tre_index.findEntry(ship_dealer_ui_mod.SHIPSTUF_IFF)) |se|
        tre.extractFileData(state.tre_data, se.offset, se.size) catch null
    else
        null;
    const eq_count = @min(@as(usize, save.equipment_count), save_game_mod.MAX_EQUIPMENT);
    const eq_value = ship_dealer_ui_mod.computeEquipmentResaleValue(
        state.allocator,
        shipstuf_data,
        save.equipment_ids[0..eq_count],
    );
    const quote = ship_dealer_ui_mod.computeShipTradeQuote(
        current_ship_id,
        target_ship_id,
        state.player_credits,
        eq_value,
    );

    const script_stem: []const u8 = if (current_ship_id == target_ship_id)
        target_ship.same_pfc
    else if (!quote.canAfford())
        "TOOPOOR"
    else
        target_ship.buy_pfc;

    const base_idx: u8 = save.current_base;
    const base_type: u8 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| b.base_type else 3
    else
        3;
    const base_name: []const u8 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| b.name else "Achilles"
    else
        "Achilles";

    state.conversation_count +%= 1;
    var conv = conversation_scene_mod.ConversationScene.init(
        state.allocator,
        &state.tre_index,
        state.tre_data,
        script_stem,
        base_type,
        @intCast(state.conversation_count),
        "Ship Dealer",
        save.getPlayerName(),
        save.getPlayerCallsign(),
        base_name,
        true,
    ) catch |err| {
        std.debug.print("Warning: failed to start ship purchase conversation '{s}': {}\n", .{ script_stem, err });
        return;
    };

    conv.trade_tokens = .{
        .u1_trade_in = quote.trade_in_value,
        .u2_extras = quote.equipment_value,
        .u3_price = quote.new_ship_price,
        // `TOOPOOR.PFC` reads "short by about $U4 credits", so display shortfall as a positive number.
        .u4_remaining = if (quote.remaining_credits < 0)
            @intCast(@min(@abs(quote.remaining_credits), @as(u32, std.math.maxInt(i32))))
        else
            quote.remaining_credits,
    };

    state.state_machine.transition(.conversation) catch {
        conv.deinit();
        return;
    };
    if (state.active_conversation) |*old| old.deinit();
    state.active_conversation = conv;
    state.pending_ship_purchase = if (current_ship_id != target_ship_id and quote.canAfford())
        .{ .target_ship_id = target_ship_id, .remaining_credits = quote.remaining_credits }
    else
        null;
}

fn startLaunch(state: *GameState) void {
    playSfx(state, .afterburner_engage);
    if (state.takeoff_seq) |*ts| {
        ts.deinit();
        state.takeoff_seq = null;
    }

    // Play authentic TAKEOFFS.PAK + LTOBASES.PAK takeoff sequence, then transition to space flight
    if (state.tre_index.findEntry(space_flight_mod.TAKEOFFS_PAK)) |t_entry| {
        if (tre.extractFileData(state.tre_data, t_entry.offset, t_entry.size)) |t_data| {
            const l_data: ?[]const u8 = if (state.tre_index.findEntry(space_flight_mod.LTOBASES_PAK)) |l_entry|
                tre.extractFileData(state.tre_data, l_entry.offset, l_entry.size) catch null
            else
                null;
            const ship_id: u16 = if (state.current_save) |sv| sv.current_ship_id else 0;
            const base_idx: u8 = if (state.current_save) |sv| sv.current_base else 0;
            const base_type: u8 = if (state.base_registry) |reg|
                if (reg.findByIndex(base_idx)) |b| b.base_type else 3
            else
                3;
            if (space_flight_mod.TakeoffSequence.init(state.allocator, t_data, l_data, ship_id, base_type)) |seq| {
                state.takeoff_seq = seq;
                std.debug.print("Launch takeoff sequence started (ship={d}, base_type={d})\n", .{ ship_id, base_type });
                return;
            } else |_| {}
        } else |_| {}
    }

    enterSpaceFlight(state);
}

fn loadWeaponData(allocator: std.mem.Allocator, tre_data: []const u8, tre_index: *const tre.TreIndex) ?weapons_mod.WeaponData {
    var guns: []weapons_mod.GunType = &.{};
    if (tre_index.findEntry("GUNS.IFF")) |ge| {
        if (tre.extractFileData(tre_data, ge.offset, ge.size)) |gd| {
            guns = weapons_mod.parseGuns(allocator, gd) catch &.{};
        } else |_| {}
    }
    errdefer if (guns.len > 0) allocator.free(guns);

    var missiles: []weapons_mod.MissileType = &.{};
    var launchers: []weapons_mod.LauncherType = &.{};
    if (tre_index.findEntry("WEAPONS.IFF")) |we| {
        if (tre.extractFileData(tre_data, we.offset, we.size)) |wd| {
            if (weapons_mod.parseWeapons(allocator, wd)) |parsed| {
                missiles = parsed.missile_types;
                launchers = parsed.launcher_types;
            } else |_| {}
        } else |_| {}
    }
    if (guns.len == 0 and missiles.len == 0 and launchers.len == 0) return null;
    return .{
        .gun_types = guns,
        .missile_types = missiles,
        .launcher_types = launchers,
        .allocator = allocator,
    };
}

fn consumeOneMissileFromSave(save: *save_game_mod.SaveGameData, item_id: u8) void {
    const count = @min(@as(usize, save.equipment_count), save_game_mod.MAX_EQUIPMENT);
    for (0..count) |i| {
        if (save.equipment_ids[i] == item_id) {
            var j = i;
            while (j + 1 < count) : (j += 1) {
                save.equipment_ids[j] = save.equipment_ids[j + 1];
            }
            save.equipment_ids[count - 1] = 0;
            save.equipment_count -= 1;
            return;
        }
    }
}

fn activeCombatMissionInfo(state: *const GameState) struct { active: bool, enemy: []const u8 } {
    for (state.active_missions[0..state.active_mission_count]) |*m| {
        if (!m.completed and (m.kind == .attack or m.kind == .bounty)) {
            return .{ .active = true, .enemy = m.targetEnemySlice() };
        }
    }
    return .{ .active = false, .enemy = "" };
}

fn setBaseStatus(state: *GameState, msg: []const u8) void {
    const n = @min(msg.len, state.base_status_msg.len);
    @memcpy(state.base_status_msg[0..n], msg[0..n]);
    state.base_status_len = n;
    state.base_status_timer = 240; // ~4 seconds at 60 FPS
}

fn insertPlotMissionOffer(state: *GameState, offer: mission_computer_ui_mod.MissionOffer) void {
    // Replace any existing plot mission slot first to avoid duplicates
    for (state.active_missions[0..state.active_mission_count]) |*m| {
        if (m.is_plot) {
            m.* = offer;
            return;
        }
    }
    if (state.active_mission_count < mission_computer_ui_mod.MAX_ACTIVE_MISSIONS) {
        state.active_missions[state.active_mission_count] = offer;
        state.active_mission_count += 1;
    } else {
        // Reserve the final slot for the main storyline mission
        state.active_missions[mission_computer_ui_mod.MAX_ACTIVE_MISSIONS - 1] = offer;
    }
}

fn restoreActivePlotMissionFromSave(state: *GameState) void {
    const save = if (state.current_save) |*sv| sv else return;
    const is_rf = state.edition == .righteous_fire;
    if (!campaign_mod.isMissionActive(save)) return;
    const ch = campaign_mod.currentChapter(save, is_rf) orelse return;
    const offer = campaign_mod.buildPlotMissionOffer(state.allocator, &state.tre_index, state.tre_data, ch);
    insertPlotMissionOffer(state, offer);
}

fn activateCurrentPlotMission(state: *GameState) void {
    const save = ensureCurrentSave(state);
    const is_rf = state.edition == .righteous_fire;
    const ch = campaign_mod.currentChapter(save, is_rf) orelse return;
    const offer = campaign_mod.buildPlotMissionOffer(state.allocator, &state.tre_index, state.tre_data, ch);
    insertPlotMissionOffer(state, offer);
    campaign_mod.markMissionActive(save);
    playSfx(state, .comm_beep);
    var msg_buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, "ACCEPTED: {s}", .{offer.titleSlice()}) catch offer.titleSlice();
    setBaseStatus(state, msg);
    performAutoSaveNow(state);
    std.debug.print("Plot mission accepted: {s} ({s}) -> {s}\n", .{
        ch.iff_name,
        offer.titleSlice(),
        offer.targetSystemSlice(),
    });
}

/// Pay out rewards for any newly completed missions, advance campaign plot chapters,
/// and remove completed entries from `state.active_missions`.
fn processCompletedMissions(state: *GameState, sf_opt: ?*space_flight_mod.SpaceFlight) void {
    var total_paid: i32 = 0;
    var completed_any = false;
    var completed_plot = false;
    var completed_cargo = false;
    var completed_combat = false;
    var write_idx: usize = 0;
    for (0..state.active_mission_count) |i| {
        const m = state.active_missions[i];
        if (m.completed) {
            completed_any = true;
            total_paid +|= m.reward;
            if (m.is_plot) completed_plot = true;
            if (m.kind == .cargo) completed_cargo = true else completed_combat = true;
        } else {
            state.active_missions[write_idx] = m;
            write_idx += 1;
        }
    }
    state.active_mission_count = write_idx;

    if (!completed_any) return;

    const save = ensureCurrentSave(state);
    if (total_paid > 0) {
        state.player_credits +|= total_paid;
        save.credits = state.player_credits;
    }
    if (completed_cargo) {
        state.reputation.modifyStanding(.merchant, 4);
    }
    if (completed_combat) {
        state.reputation.modifyStanding(.confed, 4);
        state.reputation.modifyStanding(.militia, 3);
    }
    if (completed_plot) {
        state.reputation.modifyStanding(.confed, 4);
        state.reputation.modifyStanding(.merchant, 4);
    }
    state.reputation.syncToSave(&save.standings);
    if (sf_opt) |sf| {
        sf.combat.syncReputation(&state.reputation);
    }

    var msg_buf: [64]u8 = undefined;
    var msg: []const u8 = if (total_paid > 0)
        std.fmt.bufPrint(&msg_buf, "MISSION COMPLETE! +{d} CR", .{total_paid}) catch "MISSION COMPLETE!"
    else
        "MISSION COMPLETE!";

    if (completed_plot) {
        const is_rf = state.edition == .righteous_fire;
        if (campaign_mod.completeCurrentChapter(save, is_rf)) |outcome| {
            var banner_buf: [64]u8 = undefined;
            const banner = campaign_mod.formatCompletionBanner(&banner_buf, outcome);
            msg = if (total_paid > 0)
                std.fmt.bufPrint(&msg_buf, "{s} (+{d} CR)", .{ banner, total_paid }) catch banner
            else
                std.fmt.bufPrint(&msg_buf, "{s}", .{banner}) catch "PLOT COMPLETE!";

            // Immediately refresh live ship weapons if a Steltek Gun milestone was awarded in space
            if (outcome.granted_equipment_id != null) {
                if (sf_opt) |sf| {
                    const wptr: ?*const weapons_mod.WeaponData = if (state.weapon_data) |*wd| wd else null;
                    sf.combat.loadout = space_combat_mod.WeaponLoadout.fromSave(save, wptr);
                }
            }
        }
    }

    if (sf_opt) |sf| {
        sf.setStatus(msg);
    } else {
        setBaseStatus(state, msg);
    }
    playSfx(state, .comm_beep);
    if (state.game_audio) |*ga| {
        ga.playVictoryFanfare(&state.tre_index, state.tre_data);
    }
    std.debug.print("{s} (credits={d})\n", .{ msg, state.player_credits });
}

/// Load `SECTORS.IFF` nav points for `system_id` into `sf`, positioning the ship at `anchor`.
fn loadSystemIntoSpaceFlight(
    state: *GameState,
    sf: *space_flight_mod.SpaceFlight,
    system_id: u8,
    anchor: space_flight_mod.SpawnAnchor,
) void {
    const save = ensureCurrentSave(state);
    save.current_system = system_id;
    sf.jump_drive.installed = hasJumpDriveInstalled(save);
    sf.setInstalledTurrets(hasTurret1Installed(save), hasTurret2Installed(save));
    sf.combat.tractor.installed = hasTractorBeamInstalled(save);
    sf.combat.tractor.active = save.tractor_active and sf.combat.tractor.installed;
    sf.combat.cargo_free_space = state.player_cargo.freeSpace();
    sf.combat.syncReputation(&state.reputation);
    const wptr: ?*const weapons_mod.WeaponData = if (state.weapon_data) |*wd| wd else null;
    sf.combat.loadout = space_combat_mod.WeaponLoadout.fromSave(save, wptr);

    const uni_ptr: ?*const universe_mod.Universe = if (state.universe) |*u| u else null;
    const base_ptr: ?*const bases_mod.BaseRegistry = if (state.base_registry) |*br| br else null;
    const graph_ptr: ?*const nav_graph_mod.NavGraph = if (state.nav_graph) |*ng| ng else null;

    const sys_name: []const u8 = if (uni_ptr) |u|
        if (u.findSystemByIndex(system_id)) |s| s.name else "UNKNOWN"
    else
        "TROY";

    var loaded_navs = false;
    if (state.tre_index.findEntry(sectors_mod.SECTORS_IFF)) |se| {
        if (tre.extractFileData(state.tre_data, se.offset, se.size)) |sdata| {
            if (sectors_mod.parseSystemNav(state.allocator, sdata, system_id)) |sys_nav_val| {
                var sys_nav = sys_nav_val;
                defer sys_nav.deinit();
                const display_name = if (sys_nav.name.len > 0) sys_nav.name else sys_name;
                sf.loadSystemNavPoints(system_id, display_name, sys_nav.nav_points, uni_ptr, base_ptr, graph_ptr, anchor);
                loaded_navs = true;
            } else |_| {}
        } else |_| {}
    }

    if (!loaded_navs) {
        // Fallback when SECTORS.IFF is unavailable
        sf.loadSystemNavPoints(system_id, sys_name, &.{}, uni_ptr, base_ptr, graph_ptr, anchor);
    }

    // Spawn an initial ambient encounter & local asteroid/minefield hazards around the arrival anchor
    const cm = activeCombatMissionInfo(state);
    const spawn_kind: sectors_mod.NavPointKind = switch (anchor) {
        .base => .base,
        .jump_from_system => .jump_point,
        .default => .nav_beacon,
    };
    const anchor_base_type: u8 = switch (anchor) {
        .base => |bid| if (base_ptr) |br|
            if (br.findByIndex(bid)) |b| b.base_type else 0
        else
            0,
        else => 0,
    };
    var anchor_center = sf.flight.position;
    if (anchor == .base) {
        const bid = anchor.base;
        for (sf.activeNavPoints()) |np| {
            if (np.kind == .base and np.target_id == bid) {
                anchor_center = np.flightPos();
                break;
            }
        }
    }
    const seed: u32 = @truncate(state.frame_count ^ (@as(u64, system_id) * 2654435761));
    sf.combat.spawnEncounterAtNav(sf.flight.position, spawn_kind, seed, cm.active, cm.enemy);
    sf.combat.spawnHazardsForNav(anchor_center, sf.flight.position, spawn_kind, anchor_base_type, system_id, seed);
}

fn completeHyperspaceJump(state: *GameState, sf: *space_flight_mod.SpaceFlight, origin_sys: u8, dest_sys: u8) void {
    if (sf.jump_drive.state == .jumping) {
        _ = sf.jump_drive.complete();
    } else {
        sf.jump_drive.current_system = dest_sys;
    }
    loadSystemIntoSpaceFlight(state, sf, dest_sys, .{ .jump_from_system = origin_sys });
    state.palette = sf.palette;
    state.window.keyboard.setThrottle(sf.flight.throttle);

    var msg_buf: [48]u8 = undefined;
    const arrived_name = sf.system_name[0..sf.system_name_len];
    sf.setStatus(std.fmt.bufPrint(&msg_buf, "ARRIVED IN {s}", .{arrived_name}) catch "JUMP COMPLETE");
    std.debug.print("Hyperspace jump complete: {d} -> {d} ({s})\n", .{ origin_sys, dest_sys, arrived_name });
}

fn enterSpaceFlight(state: *GameState) void {
    state.state_machine.completeAnimation(.space_flight) catch {};

    if (state.space_flight) |*sf| {
        sf.deinit();
        state.space_flight = null;
    }
    if (state.jump_seq) |*js| {
        js.deinit();
        state.jump_seq = null;
    }
    state.nav_map_ui = null;

    const save = ensureCurrentSave(state);
    const ship_id: u16 = save.current_ship_id;
    const ship_type = space_flight_mod.SpaceFlight.shipTypeFromId(ship_id);

    // Load SPACE.PAL
    var space_pal = state.main_palette;
    if (state.tre_index.findEntry(space_flight_mod.SPACE_PAL)) |pal_entry| {
        if (tre.extractFileData(state.tre_data, pal_entry.offset, pal_entry.size)) |pal_data| {
            space_pal = pal.parse(pal_data) catch state.main_palette;
        } else |_| {}
    }

    // Load ship cockpit (CLUNKCK.IFF for Tarsus, etc.)
    var cockpit_data: ?cockpit_mod.CockpitData = null;
    if (state.tre_index.findEntry(ship_type.iffFilename())) |ck_entry| {
        if (tre.extractFileData(state.tre_data, ck_entry.offset, ck_entry.size)) |ck_bytes| {
            cockpit_data = cockpit_mod.parseCockpitIff(state.allocator, ck_bytes) catch null;
        } else |_| {}
    }

    const base_idx: u8 = if (save.current_base != 0xFF) save.current_base else state.edition.startingBase();
    const sys_id: u8 = resolveSystemForBase(state, base_idx);
    const base_name: []const u8 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| b.name else "ACHILLES"
    else
        "ACHILLES";
    const sys_name: []const u8 = if (state.universe) |u|
        if (u.findSystemByIndex(sys_id)) |s| s.name else "TROY"
    else
        "TROY";

    state.palette = space_pal;
    var sf = space_flight_mod.SpaceFlight.init(
        ship_id,
        cockpit_data,
        space_pal,
        sys_name,
        base_name,
    );
    sf.health = ship_dealer_ui_mod.healthFromSave(save);
    sf.sprite_bank = &state.space_sprites;
    loadSystemIntoSpaceFlight(state, &sf, sys_id, .{ .base = base_idx });

    state.space_flight = sf;
    state.window.keyboard.setThrottle(state.space_flight.?.flight.throttle);
    std.debug.print("Entered space flight ({s}, sys={d} {s}, navs={d}, jump_drive={})\n", .{
        ship_type.iffFilename(),
        sys_id,
        sys_name,
        state.space_flight.?.nav_point_count,
        state.space_flight.?.jump_drive.installed,
    });
}

fn updateAnimation(state: *GameState) void {
    var ts = &(state.takeoff_seq orelse {
        enterSpaceFlight(state);
        return;
    });

    // Allow Escape, Space, Enter, or click to skip takeoff animation directly to space flight
    if (state.window.key_pressed == privateer.sdl.raw.SDLK_ESCAPE or
        state.window.key_pressed == privateer.sdl.raw.SDLK_SPACE or
        state.window.key_pressed == privateer.sdl.raw.SDLK_RETURN or
        state.window.mouse_clicked)
    {
        ts.skip();
    }

    ts.update();
    ts.render(&state.fb);
    state.fb.applyPalette(&ts.palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );

    if (ts.done) {
        ts.deinit();
        state.takeoff_seq = null;
        enterSpaceFlight(state);
    }
}

fn updateSpaceFlight(state: *GameState) void {
    const sf = if (state.space_flight) |*s| s else {
        enterSpaceFlight(state);
        return;
    };

    // 1. If a hyperspace jump tunnel animation (`JUMP.PAK`) is playing, advance & render it
    if (state.jump_seq) |*js| {
        if (state.window.key_pressed == privateer.sdl.raw.SDLK_ESCAPE or
            state.window.key_pressed == privateer.sdl.raw.SDLK_SPACE or
            state.window.key_pressed == privateer.sdl.raw.SDLK_RETURN or
            state.window.mouse_clicked)
        {
            js.skip();
        }
        js.update();
        js.render(&state.fb);
        state.fb.applyPalette(&js.palette);
        state.fb.presentWithMode(
            state.renderer,
            @intCast(state.window.width),
            @intCast(state.window.height),
            state.viewport_mode,
        );
        if (js.done) {
            const origin = js.origin_system;
            const dest = js.destination_system;
            js.deinit();
            state.jump_seq = null;
            completeHyperspaceJump(state, sf, origin, dest);
        }
        return;
    }

    // 2. If interactive Nav Map (`NAVMAP.IFF`) is open, handle input & render over space flight
    if (state.nav_map_ui) |*nm| {
        const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);
        const uni_ptr: ?*const universe_mod.Universe = if (state.universe) |*u| u else null;
        const graph_ptr: ?*const nav_graph_mod.NavGraph = if (state.nav_graph) |*ng| ng else null;
        const base_ptr: ?*const bases_mod.BaseRegistry = if (state.base_registry) |*br| br else null;

        nm.tick();
        var action: nav_map_ui_mod.Action = .none;
        for (state.window.keyEvents()) |ev| {
            action = nm.handleKey(ev.key, sf.nav_point_count, uni_ptr);
            if (action != .none) break;
        }
        if (action == .none and state.window.mouse_clicked) {
            action = nm.handleClick(
                fb_pos.x,
                fb_pos.y,
                &state.nav_map_assets,
                sf.current_system,
                sf.activeNavPoints(),
                uni_ptr,
                graph_ptr,
            );
        }

        // Sync selected nav target & plotted multi-jump destination back to SpaceFlight
        sf.selectNav(nm.selected_nav);
        sf.route_dest_system = nm.route_dest_system;

        if (action == .close or action == .engage_autopilot) {
            state.nav_map_ui = null;
            if (action == .engage_autopilot) {
                sf.engageAutopilotToSelected();
            }
            return;
        }

        const font_ptr: ?*const text_mod.Font = if (state.hud_font) |*f| f else if (state.comm_font) |*f| f else if (state.conv_font) |*f| f else null;
        nm.render(
            &state.fb,
            &sf.palette,
            &state.nav_map_assets,
            font_ptr,
            fb_pos.x,
            fb_pos.y,
            sf.current_system,
            sf.flight.position,
            sf.activeNavPoints(),
            uni_ptr,
            graph_ptr,
            base_ptr,
            sf.jump_drive.installed,
        );
        state.fb.applyPalette(&sf.palette);
        state.fb.presentWithMode(
            state.renderer,
            @intCast(state.window.width),
            @intCast(state.window.height),
            state.viewport_mode,
        );
        return;
    }

    // 3. Normal space flight key handling (F1-F4 cockpit, F5-F8 cameras, N nav map, A autopilot,
    //    J jump, L land/target-lock, M Manifest MFD, S shield level, Alt+D self-destruct,
    //    Ctrl+M music mute, Alt+M SFX mute, Shift+S toggle sound)
    const was_autopilot = sf.autopilot.isEngaged();
    for (state.window.keyEvents()) |ev| {
        const alt = (ev.mod & privateer.sdl.raw.SDL_KMOD_ALT) != 0;
        const ctrl = (ev.mod & privateer.sdl.raw.SDL_KMOD_CTRL) != 0;
        if (ev.key == privateer.sdl.raw.SDLK_M and (alt or ctrl)) {
            if (state.game_audio) |*ga| {
                if (alt) {
                    const muted = ga.toggleSfxMute();
                    sf.setStatus(if (muted) "SFX MUTED" else "SFX ON");
                } else {
                    const muted = ga.toggleMusicMute();
                    sf.setStatus(if (muted) "MUSIC MUTED" else "MUSIC ON");
                }
            }
            continue;
        }
        if (ev.key == privateer.sdl.raw.SDLK_T or ev.key == privateer.sdl.raw.SDLK_H or
            ev.key == privateer.sdl.raw.SDLK_V or ev.key == privateer.sdl.raw.SDLK_R or
            ev.key == privateer.sdl.raw.SDLK_D or ev.key == privateer.sdl.raw.SDLK_C or
            ev.key == privateer.sdl.raw.SDLK_M or ev.key == privateer.sdl.raw.SDLK_O or
            ev.key == privateer.sdl.raw.SDLK_I or ev.key == privateer.sdl.raw.SDLK_B or
            ev.key == privateer.sdl.raw.SDLK_S or ev.key == privateer.sdl.raw.SDLK_G or
            ev.key == privateer.sdl.raw.SDLK_W)
        {
            playSfx(state, .comm_beep);
        }
        const flight_act = sf.handleKeyWithMod(ev.key, ev.mod);
        switch (flight_act) {
            .none => {},
            .self_destruct => {
                playSfx(state, .explosion_death);
                ejectPilotToSafeBase(state, sf);
                return;
            },
            .open_nav_map => {
                playSfx(state, .button_click);
                state.nav_map_ui = nav_map_ui_mod.NavMapUI.init(sf.selected_nav, sf.route_dest_system);
                return;
            },
            .initiate_jump => {
                const dest_sys = sf.nearbyJumpDestination() orelse {
                    sf.setStatus("APPROACH A JUMP POINT FIRST");
                    continue;
                };
                const save = ensureCurrentSave(state);
                sf.jump_drive.installed = hasJumpDriveInstalled(save);
                if (!sf.jump_drive.installed) {
                    sf.setStatus("NO JUMP DRIVE - BUY AT DEALER");
                    continue;
                }
                if (sf.jump_drive.state == .cooldown) {
                    sf.setStatus("JUMP DRIVE RECHARGING");
                    continue;
                }
                if (state.nav_graph) |ng| {
                    sf.jump_drive.initiate(dest_sys, ng) catch |err| {
                        const msg = switch (err) {
                            error.NoJumpDrive => "NO JUMP DRIVE - BUY AT DEALER",
                            error.NotAdjacent => "JUMP POINT NOT CONNECTED",
                            error.SameSystem => "ALREADY IN SYSTEM",
                            error.JumpInProgress => "JUMP IN PROGRESS",
                        };
                        sf.setStatus(msg);
                        continue;
                    };
                } else {
                    sf.jump_drive.destination_system = dest_sys;
                    sf.jump_drive.state = .jumping;
                }

                const origin_sys = sf.current_system;
                sf.disengageAutopilot();
                playSfx(state, .jump_drive);
                if (state.tre_index.findEntry(space_flight_mod.JUMP_PAK)) |je| {
                    if (tre.extractFileData(state.tre_data, je.offset, je.size)) |jdata| {
                        if (space_flight_mod.JumpSequence.init(state.allocator, jdata, origin_sys, dest_sys)) |seq| {
                            state.jump_seq = seq;
                            return;
                        } else |_| {}
                    } else |_| {}
                }
                completeHyperspaceJump(state, sf, origin_sys, dest_sys);
                return;
            },
            .land_at_base => {
                // Determine base to land at: nearby Base nav point in current system (or fallback if no SECTORS.IFF)
                const target_base: ?u8 = if (sf.nav_point_count > 0)
                    sf.nearbyBaseId()
                else if (state.current_save) |sv|
                    sv.current_base
                else
                    state.edition.startingBase();

                const base_idx = target_base orelse {
                    if (ev.key == privateer.sdl.raw.SDLK_ESCAPE and sf.autopilot.isEngaged()) {
                        sf.disengageAutopilot();
                        sf.setStatus("AUTOPILOT DISENGAGED");
                    } else {
                        sf.setStatus("AUTOPILOT TO A BASE TO LAND");
                    }
                    continue;
                };

                const landed_health = sf.health;
                const landed_sys = sf.current_system;
                playSfx(state, .comm_beep);
                sf.deinit();
                state.space_flight = null;
                state.nav_map_ui = null;
                const save = ensureCurrentSave(state);
                save.current_base = base_idx;
                save.current_system = landed_sys;
                ship_dealer_ui_mod.syncHealthToSave(save, landed_health);

                // Complete any Cargo delivery missions targeting this base & charge standing-adjusted landing fee
                var landing_fee_paid: i32 = 0;
                if (state.base_registry) |br| {
                    if (br.findByIndex(base_idx)) |b| {
                        const base_fac = reputation_mod.factionForBaseType(b.base_type);
                        landing_fee_paid = state.landing_fees.deductAdjustedFee(
                            &state.player_credits,
                            state.reputation.getStanding(base_fac),
                        );
                        save.credits = state.player_credits;
                        for (state.active_missions[0..state.active_mission_count]) |*m| {
                            _ = m.recordBaseLanding(b.name);
                        }
                        processCompletedMissions(state, null);
                    }
                }
                if (landing_fee_paid > 0 and state.base_status_timer == 0) {
                    var fee_buf: [48]u8 = undefined;
                    const fee_msg = std.fmt.bufPrint(&fee_buf, "DOCKING FEE: -{d} CR", .{landing_fee_paid}) catch "DOCKED";
                    setBaseStatus(state, fee_msg);
                }

                state.state_machine.transition(.landed) catch return;
                if (state.gameflow.findRoom(base_idx) orelse (if (state.gameflow.rooms.len > 0) &state.gameflow.rooms[0] else null)) |room| {
                    if (room.initialSceneId()) |entry_scene| {
                        loadLandingScene(state, room.info, entry_scene);
                    }
                }
                performAutoSaveNow(state);
                return;
            },
        }
    }

    const dt: f32 = 1.0 / @as(f32, @floatFromInt(privateer.window.TARGET_FPS));
    if (!was_autopilot and sf.autopilot.isEngaged()) {
        playSfx(state, .autopilot_engage);
    }
    if (was_autopilot and !sf.autopilot.isEngaged()) {
        // Zero sticky keyboard throttle immediately if autopilot was cancelled via A/ESC
        state.window.keyboard.setThrottle(0.0);
    }
    const ap_before_update = sf.autopilot.isEngaged();
    const input = state.window.getFlightInput();
    if (!state.prev_afterburner and input.afterburner and !ap_before_update) {
        playSfx(state, .afterburner_engage);
    }
    state.prev_afterburner = input.afterburner;

    sf.combat.cargo_free_space = state.player_cargo.freeSpace();
    sf.update(input, dt);
    if (ap_before_update and !sf.autopilot.isEngaged()) {
        // Zero sticky keyboard throttle on autopilot arrival/interrupt so the ship holds station
        state.window.keyboard.setThrottle(0.0);
        if (sf.arrived_nav_this_frame == null) {
            // Hostile contact interrupted autopilot
            playSfx(state, .missile_lock_warning);
        }
    }

    // Handle nav-point arrival: spawn encounter + hazards & advance Patrol mission objectives
    if (sf.arrived_nav_this_frame) |arrived_np| {
        playSfx(state, .comm_beep);
        const cm = activeCombatMissionInfo(state);
        const seed: u32 = @truncate(state.frame_count ^ (@as(u64, arrived_np.nav_num) * 1664525));
        const arrived_base_type: u8 = if (arrived_np.kind == .base) blk: {
            if (state.base_registry) |br| {
                if (br.findByIndex(arrived_np.target_id)) |b| break :blk b.base_type;
            }
            break :blk 0;
        } else 0;
        sf.combat.spawnEncounterAtNav(arrived_np.flightPos(), arrived_np.kind, seed, cm.active, cm.enemy);
        sf.combat.spawnHazardsForNav(arrived_np.flightPos(), sf.flight.position, arrived_np.kind, arrived_base_type, sf.current_system, seed);
        const sys_str = sf.system_name[0..sf.system_name_len];
        for (state.active_missions[0..state.active_mission_count]) |*m| {
            _ = m.recordNavVisit(sys_str, arrived_np.nav_num);
        }
        processCompletedMissions(state, sf);
    }

    // Sync live combat results (SFX, missiles fired, bounties, kills, mission completion, player destruction)
    const cres = sf.last_frame_combat;
    if (cres.fired_gun_id) |gid| {
        playSfx(state, game_audio_mod.gunEffectForItemId(gid));
    }
    if (cres.fired_missile_id) |mid| {
        playSfx(state, game_audio_mod.ordnanceEffectForItemId(mid));
        consumeOneMissileFromSave(ensureCurrentSave(state), mid);
    }
    if (cres.player_destroyed) {
        playSfx(state, .explosion_death);
    } else if (cres.player_armor_hit) {
        playSfx(state, .armor_hit);
    } else if (cres.player_hit) {
        playSfx(state, .shield_hit);
    }
    if (cres.ship_destroyed) {
        playSfx(state, .explosion_big);
    } else if (cres.enemy_hit) {
        playSfx(state, .explosion_small);
    }
    if (cres.bounties_earned > 0) {
        const save = ensureCurrentSave(state);
        state.player_credits +|= cres.bounties_earned;
        save.credits = state.player_credits;
    }
    // Apply per-faction kill statistics & live reputation shifts
    var any_faction_kill = false;
    for (cres.killed_faction_counts, 0..) |cnt, fi| {
        if (cnt == 0) continue;
        any_faction_kill = true;
        const save = ensureCurrentSave(state);
        save.kills_by_faction[fi] +|= cnt;
        const fac: reputation_mod.Faction = @enumFromInt(@as(u8, @intCast(fi)));
        var kc: u8 = 0;
        while (kc < cnt) : (kc += 1) {
            state.reputation.applyKill(fac);
        }
    }
    if (any_faction_kill) {
        const save = ensureCurrentSave(state);
        state.reputation.syncToSave(&save.standings);
        sf.combat.syncReputation(&state.reputation);
    }
    // Scoop tractorable floating cargo pods into the live CargoHold
    if (cres.collected_cargo_count > 0) {
        var added_units: u16 = 0;
        for (cres.collected_cargo[0..cres.collected_cargo_count]) |pod| {
            if (state.player_cargo.addCargo(pod.commodity_id, pod.quantity)) {
                added_units += pod.quantity;
            }
        }
        if (added_units > 0) {
            playSfx(state, .comm_beep);
            var cbuf: [48]u8 = undefined;
            const cmsg = std.fmt.bufPrint(&cbuf, "CARGO SCOOPED! ({d}/{d} T)", .{
                state.player_cargo.used,
                state.player_cargo.capacity,
            }) catch "CARGO SCOOPED!";
            sf.setStatus(cmsg);
        }
    } else if (cres.cargo_hold_full_blocked and sf.status_timer == 0) {
        sf.setStatus("CARGO HOLD FULL!");
    }
    if (cres.hostiles_destroyed > 0) {
        const sys_str = sf.system_name[0..sf.system_name_len];
        var k: u8 = 0;
        while (k < cres.hostiles_destroyed) : (k += 1) {
            for (state.active_missions[0..state.active_mission_count]) |*m| {
                _ = m.recordHostileKill(sys_str);
            }
        }
        processCompletedMissions(state, sf);
    }
    if (cres.player_destroyed) {
        ejectPilotToSafeBase(state, sf);
        return;
    }

    // Sync live Cargo Hold + primary active mission into the in-flight Manifest MFD (`M`)
    if (state.active_mission_count > 0) {
        const m0 = &state.active_missions[0];
        sf.syncManifest(
            state.player_cargo.used,
            state.player_cargo.capacity,
            m0.titleSlice(),
            m0.targetSystemSlice(),
            m0.progress,
            m0.required_count,
            m0.is_plot,
        );
    } else {
        sf.syncManifest(state.player_cargo.used, state.player_cargo.capacity, "", "", 0, 1, false);
    }

    const font_ptr: ?*const text_mod.Font = if (state.hud_font) |*f| f else if (state.quine_font) |*f| f else null;
    sf.render(&state.fb, font_ptr);
    state.fb.applyPalette(&sf.palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn ejectPilotToSafeBase(state: *GameState, sf: *space_flight_mod.SpaceFlight) void {
    // Eject & rescue player back to last safe base with 25% hull so Repair Hangar shows damage
    const save = ensureCurrentSave(state);
    var rescue_health = sf.health;
    for (0..4) |fi| {
        rescue_health.shield[fi] = 0;
        rescue_health.armor[fi] = @max(10.0, rescue_health.max_armor[fi] * 0.25);
    }
    ship_dealer_ui_mod.syncHealthToSave(save, rescue_health);
    sf.deinit();
    state.space_flight = null;
    state.nav_map_ui = null;
    state.state_machine.transition(.landed) catch return;
    const rescue_base: u8 = if (save.current_base != 0xFF) save.current_base else state.edition.startingBase();
    if (state.gameflow.findRoom(rescue_base) orelse (if (state.gameflow.rooms.len > 0) &state.gameflow.rooms[0] else null)) |room| {
        if (room.initialSceneId()) |entry_scene| {
            loadLandingScene(state, room.info, entry_scene);
        }
    }
    performAutoSaveNow(state);
    std.debug.print("Ship destroyed — pilot ejected and rescued to base {d}\n", .{rescue_base});
}

fn updateLanded(state: *GameState) void {
    const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);

    // If Ship Dealer Repair & Upgrade Hangar is open, handle & render it on top of the landed state
    if (state.ship_dealer_ui) |*sd| {
        const save = ensureCurrentSave(state);
        sd.tick();
        var should_exit = false;
        for (state.window.keyEvents()) |ev| {
            if (sd.handleKey(ev.key, &state.player_credits, &state.player_cargo, save) == .exit) {
                should_exit = true;
                break;
            }
        }
        if (!should_exit and state.window.mouse_clicked) {
            if (sd.handleClick(fb_pos.x, fb_pos.y, &state.player_credits, &state.player_cargo, save) == .exit) {
                should_exit = true;
            }
        }
        if (should_exit) {
            sd.deinit();
            state.ship_dealer_ui = null;
            performAutoSaveNow(state);
            if (state.loaded_scene) |ls| {
                if (ls.palette) |p| state.palette = p;
            }
            return;
        }

        const small_font: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.comm_font) |*f| f else if (state.hud_font) |*f| f else null;
        const is_hover = sd.hoverLabel(fb_pos.x, fb_pos.y).len > 0;
        const cursor = if (is_hover) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
        sd.render(&state.fb, &state.palette, small_font, cursor, fb_pos.x, fb_pos.y, state.player_credits, &state.player_cargo, save);
        state.fb.applyPalette(&state.palette);
        state.fb.presentWithMode(
            state.renderer,
            @intCast(state.window.width),
            @intCast(state.window.height),
            state.viewport_mode,
        );
        return;
    }

    // If Mission Computer terminal is open, handle & render it on top of the landed state
    if (state.mission_ui) |*mu| {
        mu.tick();
        var should_exit = false;
        for (state.window.keyEvents()) |ev| {
            if (mu.handleKey(ev.key) == .exit) {
                should_exit = true;
                break;
            }
        }
        if (!should_exit and state.window.mouse_clicked) {
            const misntext_data: ?[]const u8 = if (state.tre_index.findEntry(mission_computer_ui_mod.MISNTEXT_IFF)) |me|
                tre.extractFileData(state.tre_data, me.offset, me.size) catch null
            else
                null;
            if (mu.handleClick(fb_pos.x, fb_pos.y, misntext_data, state.frame_count + 1) == .exit) {
                should_exit = true;
            }
        }
        const accepted = mu.activeMissions();
        @memcpy(state.active_missions[0..accepted.len], accepted);
        state.active_mission_count = accepted.len;
        if (should_exit) {
            mu.deinit();
            state.mission_ui = null;
            if (state.loaded_scene) |ls| {
                if (ls.palette) |p| state.palette = p;
            }
            return;
        }

        const small_font: ?*const text_mod.Font = if (state.comm_font) |*f| f else if (state.hud_font) |*f| f else null;
        const opt_font: ?*const text_mod.Font = if (state.opt_font) |*f| f else null;
        const is_hover = mu.hoverLabel(fb_pos.x, fb_pos.y).len > 0;
        const cursor = if (is_hover) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
        mu.render(&state.fb, &state.palette, small_font, opt_font, cursor, fb_pos.x, fb_pos.y);
        state.fb.applyPalette(&state.palette);
        state.fb.presentWithMode(
            state.renderer,
            @intCast(state.window.width),
            @intCast(state.window.height),
            state.viewport_mode,
        );
        return;
    }

    // If Commodity Exchange terminal is open, handle & render it on top of the landed state
    if (state.exchange_ui) |*ex| {
        ex.tick();
        var should_exit = false;
        for (state.window.keyEvents()) |ev| {
            if (ex.handleKey(ev.key, &state.player_credits, &state.player_cargo) == .exit) {
                should_exit = true;
                break;
            }
        }
        if (!should_exit and state.window.mouse_clicked) {
            if (ex.handleClick(fb_pos.x, fb_pos.y, &state.player_credits, &state.player_cargo) == .exit) {
                should_exit = true;
            }
        }
        if (state.current_save) |*sv| {
            sv.credits = state.player_credits;
        }
        if (should_exit) {
            ex.deinit();
            state.exchange_ui = null;
            if (state.loaded_scene) |ls| {
                if (ls.palette) |p| state.palette = p;
            }
            return;
        }

        const small_font: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.comm_font) |*f| f else if (state.hud_font) |*f| f else null;
        const opt_font: ?*const text_mod.Font = if (state.opt_font) |*f| f else null;
        const is_hover = ex.hoverLabel(fb_pos.x, fb_pos.y).len > 0;
        const cursor = if (is_hover) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
        ex.render(&state.fb, &state.palette, small_font, opt_font, cursor, fb_pos.x, fb_pos.y, state.player_credits, &state.player_cargo);
        state.fb.applyPalette(&state.palette);
        state.fb.presentWithMode(
            state.renderer,
            @intCast(state.window.width),
            @intCast(state.window.height),
            state.viewport_mode,
        );
        return;
    }

    // Advance scene animations and render current scene
    const active_regions: []const click_region.ClickRegion = if (state.loaded_scene) |*ls| blk: {
        ls.update();
        ls.render(&state.fb);
        break :blk ls.click_regions;
    } else blk: {
        if (state.current_bg) |bg| {
            const view = scene_renderer.SceneView{
                .background = bg,
                .sprites = state.current_overlays,
            };
            scene_renderer.renderScene(&state.fb, view);
        } else {
            state.fb.clear(0);
        }
        break :blk state.click_regions;
    };

    // Hit-test mouse hover for label display and crosshair style
    const hovered = click_region.hitTest(active_regions, fb_pos.x, fb_pos.y);
    if (hovered) |hit| {
        if (hit.region.label.len > 0) {
            if (state.opt_font) |*font| {
                options_scene_mod.renderHoverLabel(&state.fb, font, &state.palette, hit.region.label);
            }
        }
    }

    // Render transient base notification banner (e.g. plot mission accepted / completed)
    if (state.base_status_timer > 0) {
        state.base_status_timer -= 1;
        if (state.base_status_len > 0) {
            const msg = state.base_status_msg[0..state.base_status_len];
            const banner_font: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.hud_font) |*f| f else null;
            if (banner_font) |bf| {
                const dark = options_scene_mod.findDarkestColor(&state.palette);
                const bright = options_scene_mod.findBrightestColor(&state.palette);
                const tw = bf.measureText(msg);
                const bar_w: u16 = @min(@as(u16, 312), tw + 12);
                const bar_x: u16 = (framebuffer_mod.WIDTH - bar_w) / 2;
                state.fb.fillRect(bar_x, 4, bar_w, 13, dark);
                state.fb.fillRect(bar_x, 4, bar_w, 1, bright);
                state.fb.fillRect(bar_x, 16, bar_w, 1, bright);
                _ = bf.drawTextColored(&state.fb, bar_x + 6, 7, msg, bright);
            }
        }
    }

    // Draw in-game crosshair cursor (PNT.SHP) when mouse is over the 320x200 viewport
    if (fb_pos.x >= 0 and fb_pos.x < framebuffer_mod.WIDTH and fb_pos.y >= 0 and fb_pos.y < framebuffer_mod.HEIGHT) {
        const maybe_cursor = if (hovered != null) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
        if (maybe_cursor) |cursor| {
            options_scene_mod.renderCrosshair(&state.fb, cursor, &state.palette, fb_pos.x, fb_pos.y);
        }
    }

    state.fb.applyPalette(&state.palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );

    // Handle mouse clicks for scene transitions and base facilities
    if (state.window.mouse_clicked) {
        if (hovered) |result| {
            playSfx(state, .button_click);
            // In Guild scenes (59 Mercenaries' Guild, 61 Merchants' Guild), sprite 225 ("Computer")
            // opens the Mission Computer directly rather than a face-to-face NPC conversation.
            if (result.region.sprite_id == 225) {
                openMissionComputer(state);
                return;
            }
            const action = state.state_machine.handleAction(result.region.action) catch return;
            switch (action) {
                .scene_transition => |target| {
                    // Find the room containing the target scene (prefer current room)
                    const room_id = findRoomForScene(&state.gameflow, target, state.state_machine.current_room);
                    if (room_id) |rid| {
                        loadLandingScene(state, rid, target);
                    }
                },
                .commodity_exchange => {
                    openCommodityExchange(state);
                },
                .mission_computer => {
                    openMissionComputer(state);
                },
                .ship_dealer => {
                    openShipDealer(state);
                },
                .equipment_dealer => |ship_id| {
                    startShipPurchaseConversation(state, ship_id);
                },
                .bar_conversation, .bartender_conversation => {
                    openConversation(state, result.region.*);
                },
                .launch, .takeoff => {
                    startLaunch(state);
                },
                else => {},
            }
        }
    }

    // Keyboard shortcuts while landed at a base:
    //   Alt+S / F5 / Q  → Open Quine 4000 PDA (Save / Missions / Financial / Manifest)
    //   Alt+L / F9      → Open Quine 4000 PDA directly in Load mode
    //   Escape          → Return to title screen
    for (state.window.keyEvents()) |ev| {
        const alt = (ev.mod & privateer.sdl.raw.SDL_KMOD_ALT) != 0;
        if ((alt and ev.key == privateer.sdl.raw.SDLK_S) or
            ev.key == privateer.sdl.raw.SDLK_F5 or
            (!alt and ev.key == privateer.sdl.raw.SDLK_Q))
        {
            openSaveLoad(state, .save, true);
            return;
        }
        if ((alt and ev.key == privateer.sdl.raw.SDLK_L) or ev.key == privateer.sdl.raw.SDLK_F9) {
            openSaveLoad(state, .load, true);
            return;
        }
        if (ev.key == privateer.sdl.raw.SDLK_M) {
            if (state.game_audio) |*ga| {
                if (alt) {
                    _ = ga.toggleSfxMute();
                } else {
                    _ = ga.toggleMusicMute();
                }
            }
        }
    }

    // Escape key returns to title
    if (state.window.key_pressed == privateer.sdl.raw.SDLK_ESCAPE) {
        // Reset to title
        state.state_machine = game_state_mod.GameStateMachine.init();
        state.palette = state.main_palette;
        if (state.loaded_scene) |*ls| {
            ls.deinit();
            state.loaded_scene = null;
        }
        if (state.current_bg) |*bg| {
            var s = bg.*;
            s.deinit();
            state.current_bg = null;
        }
        freeOverlays(state.allocator, state.current_overlays);
        state.current_overlays = &.{};
    }
}

fn openConversation(state: *GameState, region: click_region.ClickRegion) void {
    if (state.active_conversation) |*cv| {
        cv.deinit();
        state.active_conversation = null;
    }
    state.pending_plot_mission = false;
    state.pending_guild_join = .none;

    state.conversation_count +%= 1;

    const base_idx: u8 = if (state.current_save) |sv| sv.current_base else state.edition.startingBase();
    const base_type: u8 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| b.base_type else 3
    else
        3;
    const base_name: []const u8 = if (state.base_registry) |reg|
        if (reg.findByIndex(base_idx)) |b| b.name else "Achilles"
    else
        "Achilles";

    var stem_buf: [16]u8 = undefined;
    var fallback_speaker: []const u8 = "Bartender";

    const script_stem: []const u8 = blk: {
        // Guild NPCs (Scene 59 Mercenaries' Guild Receptionist, Scene 61 Merchants' Guild Master)
        // Authentic PFC mapping: *1 = already member, *2 = join offer (1000/5000 cr), *3 = insufficient funds
        const scene_id = state.state_machine.current_scene orelse 0;
        if (region.sprite_id == 223 and (scene_id == 59 or scene_id == 61)) {
            const guild: mission_computer_ui_mod.GuildKind = if (scene_id == 59) .mercenaries else .merchants;
            fallback_speaker = guild.displayName();
            const save = ensureCurrentSave(state);
            if (guild.isMember(save)) {
                break :blk if (guild == .mercenaries) "MERCGLD1" else "MRCHGLD1";
            }
            if (state.player_credits >= guild.fee()) {
                state.pending_guild_join = guild;
                break :blk if (guild == .mercenaries) "MERCGLD2" else "MRCHGLD2";
            }
            break :blk if (guild == .mercenaries) "MERCGLD3" else "MRCHGLD3";
        }

        // Named bar / office fixers (matched against active campaign chapter first)
        if (region.sprite_id != 216) {
            if (region.label.len > 8 and std.ascii.startsWithIgnoreCase(region.label, "Talk to ")) {
                fallback_speaker = region.label[8..];
            } else if (region.label.len > 0) {
                fallback_speaker = region.label;
            } else {
                fallback_speaker = "Patron";
            }

            const save = ensureCurrentSave(state);
            const is_rf = state.edition == .righteous_fire;
            if (campaign_mod.resolveActiveFixerScript(save, is_rf, &state.tre_index, region.label)) |choice| {
                state.pending_plot_mission = choice.offers_plot_mission;
                break :blk choice.stem;
            }

            if (conversation_scene_mod.resolveBarFixerScript(&state.tre_index, region.label)) |cand| {
                break :blk cand;
            }
        }

        // Bartender (sprite 216) or patron rumor via BASERUMR / GENRUMOR / SERRUM0
        break :blk conversation_scene_mod.pickBarRumorStem(
            state.allocator,
            &state.tre_index,
            state.tre_data,
            base_type,
            state.frame_count ^ (state.conversation_count *% 2654435761),
            &stem_buf,
        );
    };

    const pilot_name: []const u8 = if (state.current_save) |*sv| sv.getPlayerName() else "";
    const pilot_callsign: []const u8 = if (state.current_save) |*sv| sv.getPlayerCallsign() else "";

    const conv = conversation_scene_mod.ConversationScene.init(
        state.allocator,
        &state.tre_index,
        state.tre_data,
        script_stem,
        base_type,
        @intCast(state.conversation_count),
        fallback_speaker,
        pilot_name,
        pilot_callsign,
        base_name,
        true,
    ) catch |err| {
        std.debug.print("Warning: failed to open conversation '{s}': {}\n", .{ script_stem, err });
        state.pending_plot_mission = false;
        state.pending_guild_join = .none;
        state.state_machine.transition(.landed) catch {};
        return;
    };

    state.active_conversation = conv;
}

fn finishConversation(state: *GameState) void {
    const accepted_ship = if (state.active_conversation) |*cv|
        cv.accepted_choice
    else
        false;
    const accepted_plot = if (state.active_conversation) |*cv|
        cv.didAcceptMissionOffer()
    else
        false;

    if (state.active_conversation) |*cv| {
        cv.deinit();
        state.active_conversation = null;
    }

    const pending = state.pending_ship_purchase;
    state.pending_ship_purchase = null;
    const offer_plot = state.pending_plot_mission;
    state.pending_plot_mission = false;
    const join_guild = state.pending_guild_join;
    state.pending_guild_join = .none;

    state.state_machine.transition(.landed) catch return;

    if (offer_plot and accepted_plot) {
        activateCurrentPlotMission(state);
    }

    if (join_guild != .none and accepted_plot) {
        const fee = join_guild.fee();
        if (state.player_credits >= fee) {
            const save = ensureCurrentSave(state);
            state.player_credits -= fee;
            save.credits = state.player_credits;
            join_guild.setMember(save);
            if (join_guild == .merchants) {
                state.reputation.modifyStanding(.merchant, 10);
            } else {
                state.reputation.modifyStanding(.militia, 10);
            }
            state.reputation.syncToSave(&save.standings);
            playSfx(state, .comm_beep);
            if (state.game_audio) |*ga| {
                ga.playVictoryFanfare(&state.tre_index, state.tre_data);
            }
            var gbuf: [64]u8 = undefined;
            const gmsg = std.fmt.bufPrint(&gbuf, "JOINED {s}! (-{d} CR)", .{ join_guild.displayName(), fee }) catch "JOINED GUILD!";
            setBaseStatus(state, gmsg);
            performAutoSaveNow(state);
            std.debug.print("{s} (credits={d})\n", .{ gmsg, state.player_credits });
        }
    }

    var completed_ship_purchase = false;
    if (accepted_ship) {
        if (pending) |deal| {
            const new_ship = ship_dealer_ui_mod.playableShipById(deal.target_ship_id);
            const save = ensureCurrentSave(state);
            state.player_credits = deal.remaining_credits;
            save.credits = deal.remaining_credits;
            save.current_ship_id = deal.target_ship_id;
            save.equipment_count = 0;
            save.equipment_ids = @splat(0);
            save.tractor_installed = false;
            save.tractor_active = false;
            ship_dealer_ui_mod.initShipHealthOnSave(save, deal.target_ship_id);

            // Transfer existing cargo into the new ship's cargo hold (clamped to new capacity)
            var new_hold = tractor_cargo_mod.CargoHold.init(new_ship.base_cargo);
            for (state.player_cargo.entries) |slot| {
                if (slot) |entry| {
                    const free_space = new_hold.capacity -| new_hold.used;
                    const qty = @min(entry.quantity, free_space);
                    if (qty > 0) _ = new_hold.addCargo(entry.commodity_id, qty);
                }
            }
            state.player_cargo = new_hold;
            save.cargo_capacity = new_hold.capacity;
            performAutoSaveNow(state);
            completed_ship_purchase = true;
        }
    }

    if (completed_ship_purchase) {
        // Reload the showroom scene so the newly purchased ship replaces the traded-in ship sprite
        if (state.state_machine.current_room) |room_id| {
            if (state.state_machine.current_scene) |scene_id| {
                loadLandingScene(state, room_id, scene_id);
                return;
            }
        }
    }

    if (state.loaded_scene) |ls| {
        if (ls.palette) |p| state.palette = p;
    } else if (state.state_machine.current_room) |room_id| {
        if (state.state_machine.current_scene) |scene_id| {
            loadLandingScene(state, room_id, scene_id);
        }
    }
}

fn updateConversation(state: *GameState) void {
    const conv = if (state.active_conversation) |*c| c else {
        finishConversation(state);
        return;
    };

    conv.tick();
    const fb_pos = windowToFb(state.window, state.window.mouse_x, state.window.mouse_y, state.viewport_mode);

    var done = conv.isDone();
    if (!done) {
        for (state.window.keyEvents()) |ev| {
            if (conv.handleKey(ev.key) == .finished) {
                done = true;
                break;
            }
        }
    }
    if (!done and state.window.mouse_clicked) {
        if (conv.handleClick(fb_pos.x, fb_pos.y) == .finished) {
            done = true;
        }
    }

    if (done) {
        finishConversation(state);
        return;
    }

    const font_ptr: ?*const text_mod.Font = if (state.conv_font) |*f| f else if (state.comm_font) |*f| f else if (state.hud_font) |*f| f else null;
    const is_hover = conv.phase == .awaiting_choice and
        (conversation_scene_mod.YES_BTN.contains(fb_pos.x, fb_pos.y) or conversation_scene_mod.NO_BTN.contains(fb_pos.x, fb_pos.y));
    const cursor = if (is_hover) state.cursor_hover orelse state.cursor_idle else state.cursor_idle orelse state.cursor_hover;
    conv.render(&state.fb, font_ptr, cursor, fb_pos.x, fb_pos.y);

    state.fb.applyPalette(&conv.palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

fn updateDefault(state: *GameState) void {
    state.fb.clear(0);
    state.fb.applyPalette(&state.palette);
    state.fb.presentWithMode(
        state.renderer,
        @intCast(state.window.width),
        @intCast(state.window.height),
        state.viewport_mode,
    );
}

/// Find the brightest color in a palette (by luminance), skipping index 0 (transparent/black).
/// Returns the palette index that will be most visible for text rendering.
fn findBrightestColor(palette: *const pal.Palette) u8 {
    var best_idx: u8 = 15; // fallback
    var best_lum: u32 = 0;
    for (1..pal.COLOR_COUNT) |i| {
        const c = palette.colors[i];
        // Approximate luminance: 2*R + 5*G + B (weighted for human perception, avoids floats)
        const lum: u32 = @as(u32, c.r) * 2 + @as(u32, c.g) * 5 + @as(u32, c.b);
        if (lum > best_lum) {
            best_lum = lum;
            best_idx = @intCast(i);
        }
    }
    return best_idx;
}

/// Load all game data and initialize the game state.
fn initGameState(
    allocator: std.mem.Allocator,
    io: std.Io,
    cfg: *const privateer.config.Config,
    win: *privateer.window.Window,
    play_movie: bool,
) !*GameState {
    // Locate GAME.bin (Privateer + Righteous Fire) or GAME.DAT (Privateer only)
    const iso_path = try config_mod.findGameIso(io, allocator, cfg.data_dir);
    defer allocator.free(iso_path);

    std.debug.print("Loading {s}...\n", .{iso_path});

    const game_dat = try config_mod.readFileAuto(io, allocator, iso_path);
    errdefer allocator.free(game_dat);

    std.debug.print("ISO image loaded ({d} bytes)\n", .{game_dat.len});

    // Probe ISO for PRIV.TRE and RF.TRE
    const pvd = try iso9660.readPvd(game_dat);
    const available = config_mod.detectEditions(allocator, game_dat, pvd);
    if (!available.has_privateer and !available.has_righteous_fire) {
        return error.FileNotFound;
    }

    // Decide initial edition and whether to show the launch-time edition selector
    const show_selector = available.hasBoth() and cfg.edition == null;
    const initial_edition: config_mod.GameEdition = blk: {
        if (cfg.edition) |requested| {
            if (available.contains(requested)) break :blk requested;
            std.debug.print("Warning: requested edition {s} not found in ISO, falling back\n", .{requested.displayName()});
        }
        break :blk if (available.has_privateer) .privateer else .righteous_fire;
    };

    const tre_info = try iso9660.findFile(allocator, game_dat, pvd, initial_edition.treFilename());
    const tre_data = try iso9660.readFileData(game_dat, tre_info.lba, tre_info.size);

    std.debug.print("{s} found ({d} bytes; RF available={})\n", .{
        initial_edition.treFilename(),
        tre_data.len,
        available.has_righteous_fire,
    });

    // Build TRE index for fast lookups
    var tre_index = try tre.TreIndex.build(allocator, tre_data);
    errdefer tre_index.deinit();

    std.debug.print("TRE index built ({d} entries)\n", .{tre_index.count()});

    // Load main palette
    var palette: pal.Palette = undefined;
    if (tre_index.findEntry("PCMAIN.PAL")) |pal_entry| {
        const pal_data = try tre.extractFileData(tre_data, pal_entry.offset, pal_entry.size);
        palette = try pal.parse(pal_data);
        std.debug.print("PCMAIN.PAL loaded\n", .{});
    } else {
        // Fallback: all-black palette
        @memset(&palette.colors, pal.Color{ .r = 0, .g = 0, .b = 0 });
        palette.header = .{ 0, 0, 0, 0 };
        std.debug.print("Warning: PCMAIN.PAL not found, using black palette\n", .{});
    }

    // Load GAMEFLOW.IFF
    var gameflow: scene_mod.GameFlow = undefined;
    if (tre_index.findEntry("GAMEFLOW.IFF")) |gf_entry| {
        const gf_data = try tre.extractFileData(tre_data, gf_entry.offset, gf_entry.size);
        gameflow = try scene_mod.parseGameFlow(allocator, gf_data);
        std.debug.print("GAMEFLOW.IFF loaded ({d} rooms, {d} scenes)\n", .{ gameflow.rooms.len, gameflow.totalScenes() });
    } else {
        // Empty gameflow
        gameflow = .{ .rooms = &.{}, .allocator = allocator };
        std.debug.print("Warning: GAMEFLOW.IFF not found\n", .{});
    }

    // Create framebuffer and SDL texture
    var fb = framebuffer_mod.Framebuffer.create();
    try fb.createTexture(win.renderer);

    // Load title screen from OPTSHPS.PAK scene pack 181 (the pre-rendered title
    // screen image: planet, ship, "PRIVATEER" text, frame, and menu bar) with
    // OPTPALS.PAK palette 39 (the title screen's dark purple palette).
    var title_bg: ?sprite_mod.Sprite = null;
    var title_palette: ?pal.Palette = null;
    const title_result = loadSceneBackground(allocator, tre_data, &tre_index, "OPTSHPS.PAK", 181) catch null;
    if (title_result) |result| {
        title_bg = result.sprite;
        if (loadOptpalsPalette(tre_data, &tre_index, 39)) |title_pal| {
            title_palette = title_pal;
        } else {
            title_palette = result.palette;
        }
        std.debug.print("Title screen loaded from OPTSHPS.PAK scene pack 181\n", .{});
    } else {
        std.debug.print("Warning: Could not load title screen\n", .{});
    }

    // Load Quine 4000 PDA background from LOADSAVE.SHP sprite 0
    var quine_bg: ?sprite_mod.Sprite = null;
    if (tre_index.findEntry(quine_terminal_mod.LOADSAVE_SHP)) |shp_entry| {
        const shp_data = tre.extractFileData(tre_data, shp_entry.offset, shp_entry.size) catch null;
        if (shp_data) |sd| {
            var shp_file = shp_mod.parse(allocator, sd) catch null;
            if (shp_file) |*shp| {
                defer shp.deinit();
                quine_bg = shp.decodeSprite(allocator, quine_terminal_mod.QUINE_SPRITE_IDX) catch null;
                if (quine_bg != null) {
                    std.debug.print("LOADSAVE.SHP sprite 0 loaded (Quine 4000 background)\n", .{});
                }
            }
        }
    }
    if (quine_bg == null) {
        std.debug.print("Warning: Could not load Quine 4000 background from LOADSAVE.SHP\n", .{});
    }

    // Load PCFONT.SHP for Quine 4000 PDA terminal text
    var quine_font: ?text_mod.Font = null;
    if (tre_index.findEntry(quine_terminal_mod.PCFONT_SHP)) |font_entry| {
        const font_data = tre.extractFileData(tre_data, font_entry.offset, font_entry.size) catch null;
        if (font_data) |fd| {
            quine_font = text_mod.Font.load(allocator, fd, 0) catch null;
            if (quine_font != null) {
                std.debug.print("PCFONT.SHP loaded ({d} glyphs)\n", .{quine_font.?.glyphCount()});
            }
        }
    }
    if (quine_font == null) {
        std.debug.print("Warning: Could not load PCFONT.SHP\n", .{});
    }

    // Try to load DEMOFONT.SHP for title screen text
    var title_font: ?text_mod.Font = null;
    if (tre_index.findEntry("DEMOFONT.SHP")) |font_entry| {
        const font_data = tre.extractFileData(tre_data, font_entry.offset, font_entry.size) catch null;
        if (font_data) |fd| {
            title_font = text_mod.Font.load(allocator, fd, 0) catch null;
            if (title_font != null) {
                std.debug.print("DEMOFONT.SHP loaded ({d} glyphs)\n", .{title_font.?.glyphCount()});
            }
        }
    }
    if (title_font == null) {
        std.debug.print("Warning: Could not load DEMOFONT.SHP\n", .{});
    }

    // Load OPTIONS.IFF (base scene layouts, animations, hotspots, ship overlays)
    var options_archive: ?options_scene_mod.OptionsArchive = null;
    if (tre_index.findEntry(room_assets.OPTIONS_IFF)) |opt_entry| {
        const opt_data = tre.extractFileData(tre_data, opt_entry.offset, opt_entry.size) catch null;
        if (opt_data) |od| {
            options_archive = options_scene_mod.OptionsArchive.parse(allocator, od) catch null;
            if (options_archive) |oa| {
                std.debug.print("OPTIONS.IFF loaded ({d} scene entries)\n", .{oa.sceneCount()});
            }
        }
    }
    if (options_archive == null) {
        std.debug.print("Warning: Could not load OPTIONS.IFF\n", .{});
    }

    // Load OPTFONT.SHP for base hotspot hover labels
    var opt_font: ?text_mod.Font = null;
    if (tre_index.findEntry(room_assets.OPTFONT_SHP)) |font_entry| {
        const font_data = tre.extractFileData(tre_data, font_entry.offset, font_entry.size) catch null;
        if (font_data) |fd| {
            opt_font = text_mod.Font.load(allocator, fd, 0) catch null;
            if (opt_font != null) {
                std.debug.print("OPTFONT.SHP loaded ({d} glyphs)\n", .{opt_font.?.glyphCount()});
            }
        }
    }

    // Load PNT.SHP for base crosshair mouse cursor (sprite 0 = hover, sprite 1 = idle)
    var cursor_hover: ?sprite_mod.Sprite = null;
    var cursor_idle: ?sprite_mod.Sprite = null;
    if (tre_index.findEntry(room_assets.PNT_SHP)) |pnt_entry| {
        const pnt_data = tre.extractFileData(tre_data, pnt_entry.offset, pnt_entry.size) catch null;
        if (pnt_data) |pd| {
            var pnt_shp = shp_mod.parse(allocator, pd) catch null;
            if (pnt_shp) |*ps| {
                defer ps.deinit();
                cursor_hover = ps.decodeSprite(allocator, 0) catch null;
                cursor_idle = ps.decodeSprite(allocator, 1) catch null;
            }
        }
    }

    // Load BASES.IFF for base names and economy base types
    var base_registry: ?bases_mod.BaseRegistry = null;
    if (tre_index.findEntry("BASES.IFF")) |b_entry| {
        if (tre.extractFileData(tre_data, b_entry.offset, b_entry.size)) |b_data| {
            base_registry = bases_mod.parseBases(allocator, b_data) catch null;
        } else |_| {}
    }

    // Load QUADRANT.IFF (69 star systems), TABLE.DAT (jump graph), and NAVMAP.IFF (Nav Map art)
    var universe: ?universe_mod.Universe = null;
    if (tre_index.findEntry(sectors_mod.QUADRANT_IFF)) |q_entry| {
        if (tre.extractFileData(tre_data, q_entry.offset, q_entry.size)) |qd| {
            universe = universe_mod.parseUniverse(allocator, qd) catch null;
            if (universe) |u| {
                std.debug.print("QUADRANT.IFF loaded ({d} quadrants, {d} systems)\n", .{ u.quadrants.len, u.totalSystems() });
            }
        } else |_| {}
    }

    var nav_graph: ?nav_graph_mod.NavGraph = null;
    if (tre_index.findEntry(sectors_mod.TABLE_DAT)) |t_entry| {
        if (tre.extractFileData(tre_data, t_entry.offset, t_entry.size)) |td| {
            nav_graph = nav_graph_mod.parseNavGraph(allocator, td) catch null;
        } else |_| {}
    }

    const navmap_data: ?[]const u8 = if (tre_index.findEntry(sectors_mod.NAVMAP_IFF)) |nm_entry|
        tre.extractFileData(tre_data, nm_entry.offset, nm_entry.size) catch null
    else
        null;
    const nav_map_assets = nav_map_ui_mod.NavMapAssets.init(allocator, navmap_data);
    const weapon_data = loadWeaponData(allocator, tre_data, &tre_index);

    // Load CONVFONT.SHP for sharp 1-bit 7x8 Commodity Exchange terminal text
    var conv_font: ?text_mod.Font = null;
    if (tre_index.findEntry("CONVFONT.SHP")) |font_entry| {
        const font_data = tre.extractFileData(tre_data, font_entry.offset, font_entry.size) catch null;
        if (font_data) |fd| {
            conv_font = text_mod.Font.load(allocator, fd, 0) catch null;
            if (conv_font != null) {
                std.debug.print("CONVFONT.SHP loaded ({d} glyphs)\n", .{conv_font.?.glyphCount()});
            }
        }
    }

    // Load MSSGFONT.SHP for compact 4x5 Mission Computer briefing text
    var comm_font: ?text_mod.Font = null;
    if (tre_index.findEntry("MSSGFONT.SHP")) |font_entry| {
        const font_data = tre.extractFileData(tre_data, font_entry.offset, font_entry.size) catch null;
        if (font_data) |fd| {
            comm_font = text_mod.Font.load(allocator, fd, 0) catch null;
        }
    }

    // Load PRIVFNT.SHP for small cockpit HUD text
    var hud_font: ?text_mod.Font = null;
    if (tre_index.findEntry(space_flight_mod.PRIVFNT_SHP)) |font_entry| {
        const font_data = tre.extractFileData(tre_data, font_entry.offset, font_entry.size) catch null;
        if (font_data) |fd| {
            hud_font = text_mod.Font.load(allocator, fd, 0) catch null;
            if (hud_font != null) {
                std.debug.print("PRIVFNT.SHP loaded ({d} glyphs)\n", .{hud_font.?.glyphCount()});
            }
        }
    }

    const data_dir_copy = try allocator.dupe(u8, cfg.data_dir);
    errdefer allocator.free(data_dir_copy);
    const mod_dir_copy = try allocator.dupe(u8, cfg.mod_dir);
    errdefer allocator.free(mod_dir_copy);
    const output_dir_copy = try allocator.dupe(u8, cfg.output_dir);
    errdefer allocator.free(output_dir_copy);

    // Allocate GameState on the heap first so borrowed pointers (&state.fb,
    // &state.tre_index) given to MoviePlayer remain valid for its entire lifetime.
    const state = try allocator.create(GameState);
    state.* = .{
        .allocator = allocator,
        .io = io,
        .data_dir = data_dir_copy,
        .mod_dir = mod_dir_copy,
        .output_dir = output_dir_copy,
        .current_settings = cfg.settings,
        .options_menu = null,
        .saved_palette_before_options = null,
        .quit_confirm_open = false,
        .game_dat = game_dat,
        .pvd = pvd,
        .available_editions = available,
        .edition = initial_edition,
        .play_movie = play_movie,
        .edition_selector = edition_selector_mod.EditionSelector.init(),
        .tre_data = tre_data,
        .tre_index = tre_index,
        .fb = fb,
        .palette = palette,
        .main_palette = palette,
        .renderer = win.renderer,
        .window = win,
        .viewport_mode = cfg.settings.viewport_mode,
        .gameflow = gameflow,
        .base_registry = base_registry,
        .universe = universe,
        .nav_graph = nav_graph,
        .weapon_data = weapon_data,
        .nav_map_assets = nav_map_assets,
        .options_archive = options_archive,
        .state_machine = game_state_mod.GameStateMachine.init(),
        .loaded_scene = null,
        .exchange_ui = null,
        .mission_ui = null,
        .ship_dealer_ui = null,
        .active_conversation = null,
        .pending_ship_purchase = null,
        .pending_plot_mission = false,
        .pending_guild_join = .none,
        .base_status_msg = @splat(0),
        .base_status_len = 0,
        .base_status_timer = 0,
        .conversation_count = 0,
        .active_missions = undefined,
        .active_mission_count = 0,
        .opt_font = opt_font,
        .conv_font = conv_font,
        .comm_font = comm_font,
        .hud_font = hud_font,
        .cursor_hover = cursor_hover,
        .cursor_idle = cursor_idle,
        .takeoff_seq = null,
        .jump_seq = null,
        .space_flight = null,
        .nav_map_ui = null,
        .player_credits = initial_edition.startingCredits(),
        .player_cargo = tractor_cargo_mod.CargoHold.init(initial_edition.startingCargoCapacity()),
        .reputation = reputation_mod.PlayerReputation.init(loadAttitudeFromTre(allocator, &tre_index, tre_data)),
        .landing_fees = loadLandingFeesFromTre(allocator, &tre_index, tre_data),
        .current_bg = null,
        .current_overlays = &.{},
        .click_regions = &.{},
        .title_bg = title_bg,
        .title_palette = title_palette,
        .title_font = title_font,
        .title_fade_frame = 0,
        .movie_player = null,
        .quine_terminal = null,
        .save_load_ui = null,
        .quine_bg = quine_bg,
        .quine_font = quine_font,
        .current_save = null,
        .game_audio = blk: {
            var ga = game_audio_mod.GameAudio.init(allocator, true) catch break :blk null;
            ga.setVolumes(cfg.settings.sfx_volume, cfg.settings.music_volume);
            ga.loadFromTre(&tre_index, tre_data, initial_edition == .righteous_fire);
            std.debug.print("In-game audio initialized ({d} SOUNDFX.PAK VOC clips loaded)\n", .{ga.voc_sfx_loaded});
            break :blk ga;
        },
        .space_sprites = blk: {
            const sb = ship_sprites_mod.SpaceSpriteBank.loadFromTre(allocator, &tre_index, tre_data);
            std.debug.print("Loaded 3D space sprites ({d} faction ship appearances)\n", .{sb.loadedShipCount()});
            break :blk sb;
        },
        .prev_afterburner = false,
        .frame_count = 0,
    };

    if (show_selector) {
        // Both PRIV.TRE and RF.TRE are present — let the player pick an edition first.
        state.state_machine = .{ .state = .edition_select, .current_room = null, .current_scene = null };
    } else {
        const title_z: [:0]const u8 = switch (initial_edition) {
            .privateer => "Wing Commander: Privateer",
            .righteous_fire => "Wing Commander: Privateer - Righteous Fire",
        };
        _ = privateer.sdl.raw.SDL_SetWindowTitle(win.sdl_window, title_z.ptr);
        startOpeningMovie(state);
    }

    return state;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    std.debug.print("Privateer engine starting...\n", .{});

    // Load unified config (privateer.json → env var → defaults)
    var cfg = try privateer.config.load(io, allocator, privateer.config.CONFIG_FILE);
    defer cfg.deinit();

    // Apply macOS bundle override (Resources/data inside .app)
    privateer.config.applyBundleOverride(io, &cfg);

    // Apply PRIVATEER_DATA env var override for data_dir
    privateer.config.applyEnvOverride(init.minimal.environ, &cfg) catch {};

    // Apply CLI arg overrides
    const argv = try init.minimal.args.toSlice(arena);
    const args = try privateer.config.argSlices(arena, argv);

    // Intro movie plays by default (like original Privateer); pass --no-movie to skip
    var play_movie = true;
    if (args.len > 1) {
        for (args[1..]) |arg| {
            if (std.mem.eql(u8, arg, "--movie")) {
                play_movie = true;
            } else if (std.mem.eql(u8, arg, "--no-movie")) {
                play_movie = false;
            }
        }
        try privateer.config.applyArgs(&cfg, args[1..]);
    }

    privateer.sdl.init() catch |err| {
        std.debug.print("Failed to initialize SDL: {}\n", .{err});
        return err;
    };
    defer privateer.sdl.shutdown();

    const width: c_int = @intCast(cfg.settings.windowWidth());
    const height: c_int = @intCast(cfg.settings.windowHeight());
    var win = privateer.window.Window.create(width, height) catch |err| {
        std.debug.print("Failed to create window: {}\n", .{err});
        return err;
    };
    defer win.destroy();

    // Initialize game state (loads GAME.bin / GAME.DAT, PRIV.TRE / RF.TRE, palettes, scenes)
    var state = initGameState(allocator, io, &cfg, &win, play_movie) catch |err| {
        std.debug.print("Failed to load game data: {}\n", .{err});
        std.debug.print("Make sure GAME.bin or GAME.DAT is in your data directory: {s}\n", .{cfg.data_dir});
        std.debug.print("Set PRIVATEER_DATA environment variable or edit privateer.json\n", .{});
        return err;
    };
    defer {
        state.fb.destroy();
        state.deinit();
        allocator.destroy(state);
    }

    std.debug.print("Game initialized. Starting main loop...\n", .{});

    win.runLoop(io, @ptrCast(state), &update);

    std.debug.print("Privateer engine shutting down after {d} frames.\n", .{state.frame_count});
}

test "main module loads engine" {
    _ = privateer;
    try std.testing.expect(true);
}

//! Privateer - Wing Commander: Privateer reimplementation
//! Core engine library root module.

const std = @import("std");

// Foundation
pub const testing_helpers = @import("testing.zig");
pub const sdl = @import("sdl.zig");
pub const config = @import("config.zig");

// File format parsers
pub const iso9660 = @import("formats/iso9660.zig");
pub const tre = @import("formats/tre.zig");
pub const iff = @import("formats/iff.zig");
pub const pal = @import("formats/pal.zig");
pub const sprite = @import("formats/sprite.zig");
pub const shp = @import("formats/shp.zig");
pub const pak = @import("formats/pak.zig");
pub const voc = @import("formats/voc.zig");
pub const vpk = @import("formats/vpk.zig");
pub const music = @import("formats/music.zig");

// Rendering pipeline
pub const png = @import("render/png.zig");
pub const render = @import("render/render.zig");
pub const window = @import("render/window.zig");
pub const framebuffer = @import("render/framebuffer.zig");
pub const upscale = @import("render/upscale.zig");
pub const viewport = @import("render/viewport.zig");
pub const text = @import("render/text.zig");
pub const scene_renderer = @import("render/scene_renderer.zig");
pub const ship_sprites = @import("render/ship_sprites.zig");
pub const kitty_graphics = @import("render/kitty_graphics.zig");

// Game systems
pub const scene = @import("game/scene.zig");
pub const options_scene = @import("game/options_scene.zig");
pub const click_region = @import("game/click_region.zig");
pub const game_state = @import("game/game_state.zig");
pub const midgame = @import("game/midgame.zig");
// Movie/cinematic system
pub const movie = @import("movie/movie.zig");
pub const opening = @import("movie/opening.zig");
pub const movie_text = @import("movie/movie_text.zig");
pub const movie_renderer = @import("movie/movie_renderer.zig");
pub const movie_music = @import("movie/movie_music.zig");
pub const movie_voice = @import("movie/movie_voice.zig");
pub const movie_sfx = @import("movie/movie_sfx.zig");
pub const movie_player = @import("movie/movie_player.zig");
pub const universe = @import("game/universe.zig");
pub const bases = @import("game/bases.zig");
pub const nav_graph = @import("game/nav_graph.zig");
pub const nav_map = @import("game/nav_map.zig");
pub const sectors = @import("game/sectors.zig");
pub const room_assets = @import("game/room_assets.zig");
// Mission system
pub const missions = @import("missions/missions.zig");
pub const mission_computer = @import("missions/mission_computer.zig");
pub const mission_tracker = @import("missions/mission_tracker.zig");
pub const plot_missions = @import("missions/plot_missions.zig");
pub const plot_series = @import("missions/plot_series.zig");
pub const campaign = @import("missions/campaign.zig");

// Economy & Trading
pub const commodities = @import("economy/commodities.zig");
pub const exchange = @import("economy/exchange.zig");
pub const ship_dealer = @import("economy/ship_dealer.zig");
pub const landing_fees = @import("economy/landing_fees.zig");
pub const reputation = @import("economy/reputation.zig");

// Flight systems
pub const flight_physics = @import("flight/flight_physics.zig");
pub const space_flight = @import("flight/space_flight.zig");
pub const autopilot = @import("flight/autopilot.zig");
pub const jump_drive = @import("flight/jump_drive.zig");

// Combat
pub const weapons = @import("combat/weapons.zig");
pub const projectiles = @import("combat/projectiles.zig");
pub const damage = @import("combat/damage.zig");
pub const ai = @import("combat/ai.zig");
pub const spawning = @import("combat/spawning.zig");
pub const explosions = @import("combat/explosions.zig");
pub const tractor_cargo = @import("combat/tractor_cargo.zig");
pub const space_combat = @import("combat/space_combat.zig");

// Cockpit & HUD
pub const cockpit = @import("cockpit/cockpit.zig");
pub const mfd = @import("cockpit/mfd.zig");
pub const radar = @import("cockpit/radar.zig");
pub const damage_display = @import("cockpit/damage_display.zig");
pub const targeting = @import("cockpit/targeting.zig");
pub const messages = @import("cockpit/messages.zig");

// Conversation system
pub const conversations = @import("conversations/conversations.zig");
pub const conversation_ui = @import("conversations/conversation_ui.zig");
pub const conversation_audio = @import("conversations/conversation_audio.zig");
pub const conversation_scene = @import("conversations/conversation_scene.zig");
pub const bar_encounters = @import("conversations/bar_encounters.zig");
pub const rumors = @import("conversations/rumors.zig");

// Audio
pub const audio = @import("audio/audio.zig");
pub const sound_effects = @import("audio/sound_effects.zig");
pub const music_player = @import("audio/music_player.zig");
pub const game_audio = @import("audio/game_audio.zig");

// Persistence (save/load)
pub const save_game = @import("persistence/save_game.zig");
pub const save_slots = @import("persistence/save_slots.zig");
pub const auto_save = @import("persistence/auto_save.zig");

// Input
pub const joystick = @import("input/joystick.zig");
pub const keyboard = @import("input/keyboard.zig");

// Settings & UI
pub const settings = @import("settings.zig");
pub const options_menu = @import("ui/options_menu.zig");
pub const quine_terminal = @import("ui/quine_terminal.zig");
pub const save_load_ui = @import("ui/save_load_ui.zig");
pub const edition_selector = @import("ui/edition_selector.zig");
pub const commodity_exchange_ui = @import("ui/commodity_exchange_ui.zig");
pub const mission_computer_ui = @import("ui/mission_computer_ui.zig");
pub const ship_dealer_ui = @import("ui/ship_dealer_ui.zig");
pub const nav_map_ui = @import("ui/nav_map_ui.zig");

// Modding support
pub const mod_loader = @import("modding/mod_loader.zig");
pub const config_overrides = @import("modding/config_overrides.zig");
pub const asset_watcher = @import("modding/asset_watcher.zig");

// CLI tools
pub const extract = @import("cli/extract.zig");
pub const repack = @import("cli/repack.zig");
pub const validate = @import("cli/validate.zig");
pub const palette_viewer = @import("cli/palette_viewer.zig");
pub const macos_bundle = @import("cli/macos_bundle.zig");
pub const sprite_viewer = @import("cli/sprite_viewer.zig");

// Tests
pub const integration_tests = @import("integration_tests.zig");

test "engine module loads" {
    try std.testing.expect(true);
}

test {
    // Pull in tests from all submodules
    std.testing.refAllDecls(@This());
}

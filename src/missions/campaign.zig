//! Campaign plot mission progression for Wing Commander: Privateer and Righteous Fire.
//!
//! Connects the original 23-mission Privateer storyline (`S0MA`–`S7MB`) and the
//! 26-mission Righteous Fire storyline (`S8MA`–`S14MB`) to live bar/office fixer
//! encounters, `MISSIONS/S*.IFF` briefing & reward data, Quine 4000 PDA tracking,
//! space combat/patrol/cargo objective completion, and `SaveGameData` persistence.
//!
//! Persistent state in `SaveGameData`:
//!   - `plot_series`:    Active series number (`0`..`7` Original, `8`..`14` Righteous Fire)
//!   - `plot_mission`:   Mission index within series (`0` = A, `1` = B, etc.)
//!   - `plot_completed`: True when the active edition's final campaign mission finishes
//!   - `plot_flags[0]`:  `1` while the current chapter's mission is accepted & active
//!   - `plot_flags[1]`:  `1` once the mysterious Alien Artifact is discovered (`S0MA`)
//!   - `plot_flags[2]`:  `1` once the Steltek Gun (`0x09`) is awarded (`S5MD`)
//!   - `plot_flags[3]`:  `1` once the Boosted Steltek Gun (`0x0A`) is awarded (`S13MB`)

const std = @import("std");
const tre = @import("../formats/tre.zig");
const plot_missions = @import("plot_missions.zig");
const mission_computer_ui = @import("../ui/mission_computer_ui.zig");
const save_game = @import("../persistence/save_game.zig");

/// Authentic equipment IDs for campaign milestone weapons.
pub const STELTEK_GUN_ID: u16 = 0x09;
pub const STELTEK_BOOST_GUN_ID: u16 = 0x0A;

/// Indices into `SaveGameData.plot_flags`.
pub const FLAG_MISSION_ACTIVE: usize = 0;
pub const FLAG_ARTIFACT_FOUND: usize = 1;
pub const FLAG_STELTEK_GUN: usize = 2;
pub const FLAG_STELTEK_BOOST: usize = 3;
pub const MIN_PLOT_FLAG_COUNT: u8 = 4;

/// Special story milestones awarded upon completing key campaign chapters.
pub const MilestoneReward = enum(u8) {
    none = 0,
    artifact = 1,
    steltek_gun = 2,
    steltek_boost = 3,
};

/// Metadata for one plot mission chapter in Original Privateer or Righteous Fire.
pub const PlotChapter = struct {
    series: u8,
    mission: u8,
    /// Filename inside TRE (e.g., `"S0MA.IFF"`, `"S12MB1.IFF"`).
    iff_name: []const u8,
    /// Primary fixer offer conversation script stem (e.g., `"S0MAC1"`, `"S13MAC1A"`).
    briefing_pfc: []const u8,
    /// Optional reminder script stem while the mission is already active (e.g., `"S1MAC2"`).
    reminder_pfc: []const u8,
    /// Human-readable fixer name for PDA / HUD prompts.
    fixer_name: []const u8,
    /// Substring matched case-insensitively against `OPTIONS.IFF` hover `LABL`.
    fixer_label_keyword: []const u8,
    /// Base where the player meets the fixer.
    fixer_base: []const u8,
    /// Concise mission title shown in the Quine 4000 PDA and cockpit HUD.
    title: []const u8,
    /// Live objective category tracked during space flight / landing.
    kind: mission_computer_ui.MissionKind,
    /// Exact `QUADRANT.IFF` target system name.
    target_system: []const u8,
    /// Exact `BASES.IFF` destination base name (used for `.cargo` deliveries).
    target_base: []const u8,
    /// Hostile faction keyword for `.attack` / `.bounty` encounter spawning.
    target_enemy: []const u8,
    /// Required nav visits (`.patrol`), kills (`.attack`/`.bounty`), or deliveries (`.cargo`).
    required_count: u8,
    /// Fallback credit payout used only when the `.IFF` `PAYS` chunk is `0`.
    fallback_reward: i32,
    /// Special story milestone granted on completion.
    milestone: MilestoneReward = .none,
};

/// Result returned when completing a plot mission chapter.
pub const CompletionOutcome = struct {
    completed_chapter: PlotChapter,
    next_chapter: ?PlotChapter,
    campaign_finished: bool,
    milestone: MilestoneReward,
    granted_equipment_id: ?u16,
};

/// Original Wing Commander: Privateer campaign (`PRIV.TRE`, 23 missions: `S0MA`–`S7MB`).
pub const ORIGINAL_CHAPTERS = [_]PlotChapter{
    // Series 0 — Sandoval (New Detroit)
    .{
        .series = 0,
        .mission = 0,
        .iff_name = "S0MA.IFF",
        .briefing_pfc = "S0MAC1",
        .reminder_pfc = "S0MAC2",
        .fixer_name = "Sandoval",
        .fixer_label_keyword = "Sandoval",
        .fixer_base = "New Detroit",
        .title = "PLOT: SANDOVAL CARGO",
        .kind = .cargo,
        .target_system = "Newcastle",
        .target_base = "Liverpool",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 15000,
        .milestone = .artifact,
    },
    // Series 1 — Tayla (New Detroit -> Oakham)
    .{
        .series = 1,
        .mission = 0,
        .iff_name = "S1MA.IFF",
        .briefing_pfc = "S1MAC1",
        .reminder_pfc = "S1MAC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "New Detroit",
        .title = "PLOT: PLASTICS TO OAKHAM",
        .kind = .cargo,
        .target_system = "Pentonville",
        .target_base = "Oakham",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    .{
        .series = 1,
        .mission = 1,
        .iff_name = "S1MB.IFF",
        .briefing_pfc = "S1MBC1",
        .reminder_pfc = "S1MBC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Oakham",
        .title = "PLOT: BRILLIANCE TO TROY",
        .kind = .cargo,
        .target_system = "Troy",
        .target_base = "Hector",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 15000,
    },
    .{
        .series = 1,
        .mission = 2,
        .iff_name = "S1MC.IFF",
        .briefing_pfc = "S1MCC1",
        .reminder_pfc = "S1MCC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Oakham",
        .title = "PLOT: BRILLIANCE RUN 2",
        .kind = .cargo,
        .target_system = "New Constantinople",
        .target_base = "New Constantinople",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 20000,
    },
    .{
        .series = 1,
        .mission = 3,
        .iff_name = "S1MD.IFF",
        .briefing_pfc = "S1MDC1",
        .reminder_pfc = "S1MDC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Oakham",
        .title = "PLOT: BRILLIANCE RUN 3",
        .kind = .cargo,
        .target_system = "New Constantinople",
        .target_base = "New Constantinople",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    // Series 2 — Roman Lynch (New Detroit)
    .{
        .series = 2,
        .mission = 0,
        .iff_name = "S2MA.IFF",
        .briefing_pfc = "S2MAC1",
        .reminder_pfc = "S2MAC2",
        .fixer_name = "Roman Lynch",
        .fixer_label_keyword = "Roman",
        .fixer_base = "New Detroit",
        .title = "PLOT: MESSAGE TO SEELIG",
        .kind = .patrol,
        .target_system = "Pentonville",
        .target_base = "",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    .{
        .series = 2,
        .mission = 1,
        .iff_name = "S2MB.IFF",
        .briefing_pfc = "S2MBC1",
        .reminder_pfc = "S2MBC2",
        .fixer_name = "Roman Lynch",
        .fixer_label_keyword = "Roman",
        .fixer_base = "New Detroit",
        .title = "PLOT: WEAPONS TO SIVA",
        .kind = .cargo,
        .target_system = "Rikel",
        .target_base = "Siva",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 15000,
    },
    .{
        .series = 2,
        .mission = 2,
        .iff_name = "S2MC.IFF",
        .briefing_pfc = "S2MCC1",
        .reminder_pfc = "S2MCC2",
        .fixer_name = "Roman Lynch",
        .fixer_label_keyword = "Roman",
        .fixer_base = "New Detroit",
        .title = "PLOT: SMUGGLE REGIS",
        .kind = .cargo,
        .target_system = "Castor",
        .target_base = "Romulus",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 30000,
    },
    .{
        .series = 2,
        .mission = 3,
        .iff_name = "S2MD.IFF",
        .briefing_pfc = "S2MDC1",
        .reminder_pfc = "S2MDC2",
        .fixer_name = "Roman Lynch",
        .fixer_label_keyword = "Roman",
        .fixer_base = "New Detroit",
        .title = "PLOT: COLLECT RESEARCHER",
        .kind = .cargo,
        .target_system = "Newcastle",
        .target_base = "Liverpool",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 30000,
    },
    // Series 3 — Masterson (Oxford Library)
    .{
        .series = 3,
        .mission = 0,
        .iff_name = "S3MA.IFF",
        .briefing_pfc = "S3MAC1",
        .reminder_pfc = "S3MAC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "PLOT: ESCORT TOTH",
        .kind = .patrol,
        .target_system = "Oxford",
        .target_base = "",
        .target_enemy = "pirate",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 3,
        .mission = 1,
        .iff_name = "S3MB.IFF",
        .briefing_pfc = "S3MBC1",
        .reminder_pfc = "S3MBC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "PLOT: DESTROY RHOMBUS",
        .kind = .bounty,
        .target_system = "Oxford",
        .target_base = "",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    .{
        .series = 3,
        .mission = 2,
        .iff_name = "S3MC.IFF",
        .briefing_pfc = "S3MCC1",
        .reminder_pfc = "S3MCC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "PLOT: ESCORT VULCAN",
        .kind = .patrol,
        .target_system = "Oxford",
        .target_base = "",
        .target_enemy = "pirate",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 3,
        .mission = 3,
        .iff_name = "S3MD.IFF",
        .briefing_pfc = "S3MDC1",
        .reminder_pfc = "S3MDC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "PLOT: ESCORT SUPPLY",
        .kind = .patrol,
        .target_system = "Oxford",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    // Series 4 — Lynn Murphy & Dr. Monkhouse (Palan / Basra)
    .{
        .series = 4,
        .mission = 0,
        .iff_name = "S4MA.IFF",
        .briefing_pfc = "S4MAC1",
        .reminder_pfc = "S4MAC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Palan",
        .title = "PLOT: PALAN INTERCEPT",
        .kind = .attack,
        .target_system = "Palan",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 15000,
    },
    .{
        .series = 4,
        .mission = 1,
        .iff_name = "S4MB.IFF",
        .briefing_pfc = "S4MBC1",
        .reminder_pfc = "S4MBC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Palan",
        .title = "PLOT: PALAN PATROL",
        .kind = .attack,
        .target_system = "Palan",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 4,
        .mission = 2,
        .iff_name = "S4MC.IFF",
        .briefing_pfc = "S4MCC1",
        .reminder_pfc = "S4MCC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Palan",
        .title = "PLOT: BREAK BLOCKADE",
        .kind = .attack,
        .target_system = "Palan",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 15000,
    },
    .{
        .series = 4,
        .mission = 3,
        .iff_name = "S4MD.IFF",
        .briefing_pfc = "S4MDC1",
        .reminder_pfc = "S4MDC2",
        .fixer_name = "Dr. Monkhouse",
        .fixer_label_keyword = "Monkhouse",
        .fixer_base = "Palan",
        .title = "PLOT: ESCORT MONKHOUSE",
        .kind = .cargo,
        .target_system = "Palan",
        .target_base = "Basra",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 5000,
    },
    // Series 5 — Taryn Cross (New Constantinople -> Delta Prime Derelict)
    .{
        .series = 5,
        .mission = 0,
        .iff_name = "S5MA.IFF",
        .briefing_pfc = "S5MAC1",
        .reminder_pfc = "S5MAC2",
        .fixer_name = "Taryn Cross",
        .fixer_label_keyword = "Taryn",
        .fixer_base = "New Constantinople",
        .title = "PLOT: MAP DELTA",
        .kind = .patrol,
        .target_system = "Delta",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 4,
        .fallback_reward = 10000,
    },
    .{
        .series = 5,
        .mission = 1,
        .iff_name = "S5MB.IFF",
        .briefing_pfc = "S5MBC1",
        .reminder_pfc = "S5MBC2",
        .fixer_name = "Taryn Cross",
        .fixer_label_keyword = "Taryn",
        .fixer_base = "New Constantinople",
        .title = "PLOT: MAP BETA",
        .kind = .patrol,
        .target_system = "Beta",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 3,
        .fallback_reward = 10000,
    },
    .{
        .series = 5,
        .mission = 2,
        .iff_name = "S5MC.IFF",
        .briefing_pfc = "S5MCC1",
        .reminder_pfc = "S5MCC2",
        .fixer_name = "Taryn Cross",
        .fixer_label_keyword = "Taryn",
        .fixer_base = "New Constantinople",
        .title = "PLOT: MAP GAMMA",
        .kind = .patrol,
        .target_system = "Gamma",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 3,
        .fallback_reward = 10000,
    },
    .{
        .series = 5,
        .mission = 3,
        .iff_name = "S5MD.IFF",
        .briefing_pfc = "S5MDC1",
        .reminder_pfc = "S5MDC2",
        .fixer_name = "Taryn Cross",
        .fixer_label_keyword = "Taryn",
        .fixer_base = "New Constantinople",
        .title = "PLOT: DELTA PRIME",
        .kind = .patrol,
        .target_system = "Delta Prime",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 2,
        .fallback_reward = 10000,
        .milestone = .steltek_gun,
    },
    // Series 7 — Capt. Sandra Goodin & Admiral Terrell (Perry Naval Base Finale)
    .{
        .series = 7,
        .mission = 0,
        .iff_name = "S7MA.IFF",
        .briefing_pfc = "S7MAC1",
        .reminder_pfc = "S7MAC2",
        .fixer_name = "Sandra Goodin",
        .fixer_label_keyword = "Sandra",
        .fixer_base = "New Constantinople",
        .title = "PLOT: MEET ADM. TERRELL",
        .kind = .cargo,
        .target_system = "Perry",
        .target_base = "Perry Naval Base",
        .target_enemy = "Kilrathi",
        .required_count = 1,
        .fallback_reward = 0,
    },
    .{
        .series = 7,
        .mission = 1,
        .iff_name = "S7MB.IFF",
        .briefing_pfc = "S7MBC1",
        .reminder_pfc = "S7MBC2",
        .fixer_name = "Admiral Terrell",
        .fixer_label_keyword = "Terrell",
        .fixer_base = "Perry Naval Base",
        .title = "PLOT: STELTEK DRONE",
        .kind = .bounty,
        .target_system = "Blockade Point Tango",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 1,
        .fallback_reward = 30000,
    },
};

/// Righteous Fire expansion campaign (`RF.TRE`, 26 missions: `S8MA`–`S14MB`).
pub const RF_CHAPTERS = [_]PlotChapter{
    // Series 8 — Tayla (Oakham -> Tuck's)
    .{
        .series = 8,
        .mission = 0,
        .iff_name = "S8MA.IFF",
        .briefing_pfc = "S8MAC1",
        .reminder_pfc = "S8MAC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Oakham",
        .title = "RF: GOODS TO TUCK'S",
        .kind = .cargo,
        .target_system = "Sherwood",
        .target_base = "Tuck's",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    .{
        .series = 8,
        .mission = 1,
        .iff_name = "S8MB.IFF",
        .briefing_pfc = "S8MBC1",
        .reminder_pfc = "S8MBC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Tuck's",
        .title = "RF: SARATOV RUN",
        .kind = .cargo,
        .target_system = "Prasepe",
        .target_base = "Saratov",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 20000,
    },
    .{
        .series = 8,
        .mission = 2,
        .iff_name = "S8MC.IFF",
        .briefing_pfc = "S8MCC1",
        .reminder_pfc = "S8MCC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Tuck's",
        .title = "RF: SPEKE RUN",
        .kind = .cargo,
        .target_system = "Junction",
        .target_base = "Speke",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 30000,
    },
    .{
        .series = 8,
        .mission = 3,
        .iff_name = "S8MD.IFF",
        .briefing_pfc = "S8MDC1",
        .reminder_pfc = "S8MDC2",
        .fixer_name = "Tayla",
        .fixer_label_keyword = "Tayla",
        .fixer_base = "Tuck's",
        .title = "RF: BASQUE RUN",
        .kind = .cargo,
        .target_system = "Pyrenees",
        .target_base = "Basque",
        .target_enemy = "pirate",
        .required_count = 1,
        .fallback_reward = 40000,
    },
    // Series 9 — Lynn Murphy (Jolson)
    .{
        .series = 9,
        .mission = 0,
        .iff_name = "S9MA.IFF",
        .briefing_pfc = "S9MAC1",
        .reminder_pfc = "S9MAC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Jolson",
        .title = "RF: PATROL 44-P-IM",
        .kind = .patrol,
        .target_system = "44-P-IM",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 9,
        .mission = 1,
        .iff_name = "S9MB.IFF",
        .briefing_pfc = "S9MBC1",
        .reminder_pfc = "S9MBC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Jolson",
        .title = "RF: ORE TO LIVERPOOL",
        .kind = .cargo,
        .target_system = "Newcastle",
        .target_base = "Liverpool",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 20000,
    },
    .{
        .series = 9,
        .mission = 2,
        .iff_name = "S9MC.IFF",
        .briefing_pfc = "S9MCC1",
        .reminder_pfc = "S9MCC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Jolson",
        .title = "RF: FOOD TO DETROIT",
        .kind = .cargo,
        .target_system = "New Detroit",
        .target_base = "New Detroit",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 30000,
    },
    .{
        .series = 9,
        .mission = 3,
        .iff_name = "S9MD.IFF",
        .briefing_pfc = "S9MDC1",
        .reminder_pfc = "S9MDC2",
        .fixer_name = "Lynn Murphy",
        .fixer_label_keyword = "Lynn",
        .fixer_base = "Jolson",
        .title = "RF: CLEAR METSOR",
        .kind = .attack,
        .target_system = "Metsor",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 50000,
    },
    // Series 10 — Sandra Goodin (Perry Naval Base)
    .{
        .series = 10,
        .mission = 0,
        .iff_name = "S10MA.IFF",
        .briefing_pfc = "S10MAC1",
        .reminder_pfc = "S10MAC2",
        .fixer_name = "Sandra Goodin",
        .fixer_label_keyword = "Sandra",
        .fixer_base = "Perry Naval Base",
        .title = "RF: DEFEND NITIR",
        .kind = .attack,
        .target_system = "Nitir",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 10,
        .mission = 1,
        .iff_name = "S10MB.IFF",
        .briefing_pfc = "S10MBC1",
        .reminder_pfc = "S10MBC2",
        .fixer_name = "Sandra Goodin",
        .fixer_label_keyword = "Sandra",
        .fixer_base = "Perry Naval Base",
        .title = "RF: DEFEND CHARON",
        .kind = .attack,
        .target_system = "Hyades",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 10,
        .mission = 2,
        .iff_name = "S10MC.IFF",
        .briefing_pfc = "S10MCC1",
        .reminder_pfc = "S10MCC2",
        .fixer_name = "Sandra Goodin",
        .fixer_label_keyword = "Sandra",
        .fixer_base = "Perry Naval Base",
        .title = "RF: NEW CALEDONIA",
        .kind = .patrol,
        .target_system = "New Caledonia",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 10,
        .mission = 3,
        .iff_name = "S10MD.IFF",
        .briefing_pfc = "S10MDC1",
        .reminder_pfc = "S10MDC2",
        .fixer_name = "Sandra Goodin",
        .fixer_label_keyword = "Sandra",
        .fixer_base = "Perry Naval Base",
        .title = "RF: PATROL REGALLIS",
        .kind = .patrol,
        .target_system = "Regallis",
        .target_base = "",
        .target_enemy = "Kilrathi",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    // Series 11 — Masterson (Oxford Library)
    .{
        .series = 11,
        .mission = 0,
        .iff_name = "S11MA.IFF",
        .briefing_pfc = "S11MAC1",
        .reminder_pfc = "S11MAC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "RF: RESEARCH TO EDOM",
        .kind = .cargo,
        .target_system = "New Constantinople",
        .target_base = "Edom",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    .{
        .series = 11,
        .mission = 1,
        .iff_name = "S11MB.IFF",
        .briefing_pfc = "S11MBC1",
        .reminder_pfc = "S11MBC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "RF: CLEAR OXFORD",
        .kind = .attack,
        .target_system = "Oxford",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 11,
        .mission = 2,
        .iff_name = "S11MC.IFF",
        .briefing_pfc = "S11MCC1",
        .reminder_pfc = "S11MCC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "RF: BOOKS TO BURTON",
        .kind = .cargo,
        .target_system = "Junction",
        .target_base = "Burton",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    .{
        .series = 11,
        .mission = 3,
        .iff_name = "S11MD.IFF",
        .briefing_pfc = "S11MDC1",
        .reminder_pfc = "S11MDC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "RF: ESCORT TRANSPORT",
        .kind = .patrol,
        .target_system = "Oxford",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 10000,
    },
    .{
        .series = 11,
        .mission = 4,
        .iff_name = "S11ME.IFF",
        .briefing_pfc = "S11MEC1",
        .reminder_pfc = "S11MEC2",
        .fixer_name = "Masterson",
        .fixer_label_keyword = "Receptionist",
        .fixer_base = "Oxford",
        .title = "RF: ARTWORK TO PERRY",
        .kind = .cargo,
        .target_system = "Perry",
        .target_base = "Perry Naval Base",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 10000,
    },
    // Series 12 — Sociologist Monte & Contact (Oxford -> New Detroit -> Drake -> Troy)
    .{
        .series = 12,
        .mission = 0,
        .iff_name = "S12MA.IFF",
        .briefing_pfc = "S12MAC1",
        .reminder_pfc = "S12MAC2",
        .fixer_name = "Sociologist",
        .fixer_label_keyword = "Sociologist",
        .fixer_base = "Oxford",
        .title = "RF: ESCORT MONTE",
        .kind = .cargo,
        .target_system = "New Detroit",
        .target_base = "New Detroit",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 0,
    },
    .{
        .series = 12,
        .mission = 1,
        .iff_name = "S12MB1.IFF",
        .briefing_pfc = "S12MBC1",
        .reminder_pfc = "S12MBC2",
        .fixer_name = "Sociologist",
        .fixer_label_keyword = "Sociologist",
        .fixer_base = "New Detroit",
        .title = "RF: CONTACT ON DRAKE",
        .kind = .cargo,
        .target_system = "Capella",
        .target_base = "Drake",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 0,
    },
    .{
        .series = 12,
        .mission = 2,
        .iff_name = "S12MB2.IFF",
        .briefing_pfc = "S12MBC4",
        .reminder_pfc = "S12MBC2",
        .fixer_name = "Informant",
        .fixer_label_keyword = "Informant",
        .fixer_base = "Drake",
        .title = "RF: DOCS TO MONTE",
        .kind = .cargo,
        .target_system = "New Detroit",
        .target_base = "New Detroit",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 0,
    },
    .{
        .series = 12,
        .mission = 3,
        .iff_name = "S12MC.IFF",
        .briefing_pfc = "S12MCC1",
        .reminder_pfc = "S12MCC2",
        .fixer_name = "Sociologist",
        .fixer_label_keyword = "Sociologist",
        .fixer_base = "New Detroit",
        .title = "RF: NEXUS INTERCEPT",
        .kind = .attack,
        .target_system = "Nexus",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 5000,
    },
    .{
        .series = 12,
        .mission = 4,
        .iff_name = "S12MD.IFF",
        .briefing_pfc = "S12MDC1",
        .reminder_pfc = "S12MDC2",
        .fixer_name = "Sociologist",
        .fixer_label_keyword = "Sociologist",
        .fixer_base = "New Detroit",
        .title = "RF: HUNT MENESCH",
        .kind = .bounty,
        .target_system = "Troy",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 20000,
    },
    // Series 13 — Sandra Goodin & Admiral Terrell (Perry Naval Base)
    .{
        .series = 13,
        .mission = 0,
        .iff_name = "S13MA.IFF",
        .briefing_pfc = "S13MAC1A",
        .reminder_pfc = "S13MAC2",
        .fixer_name = "Sandra Goodin",
        .fixer_label_keyword = "Sandra",
        .fixer_base = "Perry Naval Base",
        .title = "RF: BLOCKADE ALPHA",
        .kind = .patrol,
        .target_system = "Blockade Point Alpha",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 20000,
    },
    .{
        .series = 13,
        .mission = 1,
        .iff_name = "S13MB.IFF",
        .briefing_pfc = "S13MBC1",
        .reminder_pfc = "S13MBC2",
        .fixer_name = "Admiral Terrell",
        .fixer_label_keyword = "Terrell",
        .fixer_base = "Perry Naval Base",
        .title = "RF: PURGE DEATH SYS",
        .kind = .attack,
        .target_system = "Death",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 20000,
        .milestone = .steltek_boost,
    },
    // Series 14 — Informant & Miggs (Valhalla -> Eden Showdown with Mordecai Jones)
    .{
        .series = 14,
        .mission = 0,
        .iff_name = "S14MA.IFF",
        .briefing_pfc = "S14MAC1",
        .reminder_pfc = "S14MAC2",
        .fixer_name = "Informant",
        .fixer_label_keyword = "Informant",
        .fixer_base = "New Constantinople",
        .title = "RF: FIND EDEN JUMP",
        .kind = .patrol,
        .target_system = "Valhalla",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 2,
        .fallback_reward = 0,
    },
    .{
        .series = 14,
        .mission = 1,
        .iff_name = "S14MB.IFF",
        .briefing_pfc = "S14MBC1",
        .reminder_pfc = "S14EDEN",
        .fixer_name = "Miggs",
        .fixer_label_keyword = "Miggs",
        .fixer_base = "Gaea",
        .title = "RF: MORDECAI JONES",
        .kind = .bounty,
        .target_system = "Eden",
        .target_base = "",
        .target_enemy = "retro",
        .required_count = 1,
        .fallback_reward = 80000,
    },
};

/// Return the full chapter table for the active edition.
pub fn chaptersForEdition(is_rf: bool) []const PlotChapter {
    return if (is_rf) &RF_CHAPTERS else &ORIGINAL_CHAPTERS;
}

/// Initialize a new save file's campaign fields for Original Privateer or Righteous Fire.
pub fn initForEdition(save: *save_game.SaveGameData, is_rf: bool) void {
    save.plot_series = if (is_rf) 8 else 0;
    save.plot_mission = 0;
    save.plot_completed = false;
    save.plot_flags = @splat(0);
    save.plot_flag_count = MIN_PLOT_FLAG_COUNT;
}

/// Normalize an existing save's campaign fields when loading (handles legacy saves
/// created before campaign tracking or RF saves whose `plot_series` defaulted to 0).
pub fn normalizeForEdition(save: *save_game.SaveGameData, is_rf: bool) void {
    if (save.plot_flag_count < MIN_PLOT_FLAG_COUNT) {
        save.plot_flag_count = MIN_PLOT_FLAG_COUNT;
    }
    if (save.plot_completed) return;
    if (is_rf and save.plot_series < 8) {
        save.plot_series = 8;
        save.plot_mission = 0;
        save.plot_flags[FLAG_MISSION_ACTIVE] = 0;
        return;
    }
    if (!is_rf and save.plot_series >= 8) {
        save.plot_series = 0;
        save.plot_mission = 0;
        save.plot_flags[FLAG_MISSION_ACTIVE] = 0;
        return;
    }
    // Clamp invalid (series, mission) coordinates to the first valid chapter.
    if (findChapterIndex(save.plot_series, save.plot_mission, is_rf) == null) {
        const list = chaptersForEdition(is_rf);
        save.plot_series = list[0].series;
        save.plot_mission = list[0].mission;
        save.plot_flags[FLAG_MISSION_ACTIVE] = 0;
    }
}

/// Find the linear index (`0..len-1`) of `(series, mission)` in the edition's chapter table.
pub fn findChapterIndex(series: u8, mission: u8, is_rf: bool) ?usize {
    for (chaptersForEdition(is_rf), 0..) |ch, i| {
        if (ch.series == series and ch.mission == mission) return i;
    }
    return null;
}

/// Return the player's current campaign chapter, or `null` if the campaign is complete.
pub fn currentChapter(save: *const save_game.SaveGameData, is_rf: bool) ?PlotChapter {
    if (save.plot_completed) return null;
    const list = chaptersForEdition(is_rf);
    if (findChapterIndex(save.plot_series, save.plot_mission, is_rf)) |idx| {
        return list[idx];
    }
    return list[0];
}

/// Return the 1-based chapter number and total chapters for HUD/PDA display.
pub fn chapterProgress(save: *const save_game.SaveGameData, is_rf: bool) struct { current: usize, total: usize } {
    const list = chaptersForEdition(is_rf);
    if (save.plot_completed) return .{ .current = list.len, .total = list.len };
    const idx = findChapterIndex(save.plot_series, save.plot_mission, is_rf) orelse 0;
    return .{ .current = idx + 1, .total = list.len };
}

/// True when the current chapter's plot mission has been accepted and is underway.
pub fn isMissionActive(save: *const save_game.SaveGameData) bool {
    if (save.plot_completed) return false;
    return save.plot_flags[FLAG_MISSION_ACTIVE] != 0;
}

/// Mark the current chapter's plot mission as accepted and active.
pub fn markMissionActive(save: *save_game.SaveGameData) void {
    if (save.plot_flag_count < MIN_PLOT_FLAG_COUNT) {
        save.plot_flag_count = MIN_PLOT_FLAG_COUNT;
    }
    save.plot_flags[FLAG_MISSION_ACTIVE] = 1;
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

/// Check whether an `OPTIONS.IFF` hover label (e.g. `"Talk to Sandoval"`, `"Talk to Tayla"`,
/// `"Talk to Receptionist"`) matches the current campaign chapter's fixer.
pub fn matchesCurrentFixer(save: *const save_game.SaveGameData, is_rf: bool, region_label: []const u8) bool {
    const ch = currentChapter(save, is_rf) orelse return false;
    if (containsIgnoreCase(region_label, ch.fixer_label_keyword)) return true;
    if (containsIgnoreCase(region_label, ch.fixer_name)) return true;
    // Allow "Admiral Terrell's Office" / "Talk to Admiral Terrell" interchangeably
    if (std.ascii.eqlIgnoreCase(ch.fixer_label_keyword, "Terrell") and containsIgnoreCase(region_label, "Admiral")) {
        return true;
    }
    return false;
}

/// Result of resolving a bar/office NPC conversation against the active campaign state.
pub const FixerScriptChoice = struct {
    stem: []const u8,
    /// True when accepting this conversation should activate the current chapter's plot mission.
    offers_plot_mission: bool,
};

fn pfcExists(tre_index: *const tre.TreIndex, stem: []const u8) bool {
    var buf: [32]u8 = undefined;
    const pfc_name = std.fmt.bufPrint(&buf, "{s}.PFC", .{stem}) catch return false;
    return tre_index.findEntry(pfc_name) != null;
}

/// Resolve the exact campaign `.PFC` script when talking to the current chapter's fixer.
/// Returns `null` if the NPC is not the active chapter's fixer (caller falls back to
/// generic fixer / bar rumor scripts).
pub fn resolveActiveFixerScript(
    save: *const save_game.SaveGameData,
    is_rf: bool,
    tre_index: *const tre.TreIndex,
    region_label: []const u8,
) ?FixerScriptChoice {
    const ch = currentChapter(save, is_rf) orelse return null;
    if (!matchesCurrentFixer(save, is_rf, region_label)) return null;

    if (isMissionActive(save)) {
        if (ch.reminder_pfc.len > 0 and pfcExists(tre_index, ch.reminder_pfc)) {
            return .{ .stem = ch.reminder_pfc, .offers_plot_mission = false };
        }
        if (pfcExists(tre_index, ch.briefing_pfc)) {
            return .{ .stem = ch.briefing_pfc, .offers_plot_mission = false };
        }
        return null;
    }

    if (pfcExists(tre_index, ch.briefing_pfc)) {
        return .{ .stem = ch.briefing_pfc, .offers_plot_mission = true };
    }
    return null;
}

/// Build a live `MissionOffer` for `chapter`, loading the authentic `TEXT` briefing
/// and `PAYS` credit reward from `MISSIONS/S*.IFF` inside the active TRE archive.
pub fn buildPlotMissionOffer(
    allocator: std.mem.Allocator,
    tre_index: *const tre.TreIndex,
    tre_data: []const u8,
    chapter: PlotChapter,
) mission_computer_ui.MissionOffer {
    var offer = mission_computer_ui.MissionOffer{
        .reward = chapter.fallback_reward,
        .accepted = true,
        .is_plot = true,
        .kind = chapter.kind,
        .required_count = @max(@as(u8, 1), chapter.required_count),
    };

    const tlen = @min(chapter.title.len, offer.title.len);
    @memcpy(offer.title[0..tlen], chapter.title[0..tlen]);
    offer.title_len = tlen;

    const slen = @min(chapter.target_system.len, offer.target_system.len);
    @memcpy(offer.target_system[0..slen], chapter.target_system[0..slen]);
    offer.target_system_len = slen;

    const blen = @min(chapter.target_base.len, offer.target_base.len);
    @memcpy(offer.target_base[0..blen], chapter.target_base[0..blen]);
    offer.target_base_len = blen;

    const elen = @min(chapter.target_enemy.len, offer.target_enemy.len);
    @memcpy(offer.target_enemy[0..elen], chapter.target_enemy[0..elen]);
    offer.target_enemy_len = elen;

    // Parse real FORM:MSSN data from TRE for authentic briefing text & PAYS reward
    var loaded_briefing = false;
    if (tre_index.findEntry(chapter.iff_name)) |entry| {
        if (tre.extractFileData(tre_data, entry.offset, entry.size)) |raw| {
            if (plot_missions.parsePlotMission(allocator, raw)) |pm_val| {
                var pm = pm_val;
                defer pm.deinit();

                if (pm.reward > 0) {
                    offer.reward = pm.reward;
                }
                const trimmed = std.mem.trim(u8, pm.briefing, " \t\r\n");
                if (trimmed.len > 0) {
                    const bl = copyCollapsedWhitespace(&offer.briefing, trimmed);
                    offer.briefing_len = bl;
                    loaded_briefing = true;
                }
            } else |_| {}
        } else |_| {}
    }

    if (!loaded_briefing) {
        var fallback_buf: [160]u8 = undefined;
        const desc = if (chapter.kind == .cargo)
            std.fmt.bufPrint(&fallback_buf, "Deliver {s}'s cargo to {s} in {s} system.", .{
                chapter.fixer_name,
                chapter.target_base,
                chapter.target_system,
            }) catch chapter.title
        else if (chapter.kind == .patrol)
            std.fmt.bufPrint(&fallback_buf, "Patrol {d} nav points in {s} system for {s}.", .{
                chapter.required_count,
                chapter.target_system,
                chapter.fixer_name,
            }) catch chapter.title
        else
            std.fmt.bufPrint(&fallback_buf, "Eliminate hostile {s} targets in {s} system for {s}.", .{
                if (chapter.target_enemy.len > 0) chapter.target_enemy else "raider",
                chapter.target_system,
                chapter.fixer_name,
            }) catch chapter.title;
        const dl = @min(desc.len, offer.briefing.len);
        @memcpy(offer.briefing[0..dl], desc[0..dl]);
        offer.briefing_len = dl;
    }

    return offer;
}

fn copyCollapsedWhitespace(dst: []u8, src: []const u8) usize {
    var out: usize = 0;
    var prev_space = false;
    for (src) |c| {
        if (out >= dst.len) break;
        const is_ws = (c == ' ' or c == '\t' or c == '\r' or c == '\n');
        if (is_ws) {
            if (!prev_space and out > 0) {
                dst[out] = ' ';
                out += 1;
            }
            prev_space = true;
        } else {
            dst[out] = c;
            out += 1;
            prev_space = false;
        }
    }
    while (out > 0 and dst[out - 1] == ' ') out -= 1;
    return out;
}

/// Install a campaign milestone equipment item (e.g. Steltek Gun `0x09` or Boosted `0x0A`)
/// onto `save` if not already present. Returns the granted item ID, or `null` if unchanged.
fn grantMilestoneEquipment(save: *save_game.SaveGameData, item_id: u16) ?u16 {
    const count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
    // If upgrading to Boosted Steltek Gun, replace existing standard Steltek Gun in-place
    if (item_id == STELTEK_BOOST_GUN_ID) {
        for (save.equipment_ids[0..count]) |*eq| {
            if (eq.* == STELTEK_BOOST_GUN_ID) return null;
            if (eq.* == STELTEK_GUN_ID) {
                eq.* = STELTEK_BOOST_GUN_ID;
                return STELTEK_BOOST_GUN_ID;
            }
        }
    } else {
        for (save.equipment_ids[0..count]) |eq| {
            if (eq == item_id) return null;
        }
    }

    if (count < save_game.MAX_EQUIPMENT) {
        save.equipment_ids[count] = item_id;
        save.equipment_count = @intCast(count + 1);
        return item_id;
    }
    return null;
}

/// Complete the current campaign chapter, grant any story milestones, and advance
/// `save.plot_series` / `save.plot_mission` (or set `save.plot_completed = true`).
pub fn completeCurrentChapter(save: *save_game.SaveGameData, is_rf: bool) ?CompletionOutcome {
    const ch = currentChapter(save, is_rf) orelse return null;
    const list = chaptersForEdition(is_rf);
    const idx = findChapterIndex(ch.series, ch.mission, is_rf) orelse return null;

    if (save.plot_flag_count < MIN_PLOT_FLAG_COUNT) {
        save.plot_flag_count = MIN_PLOT_FLAG_COUNT;
    }

    var granted_eq: ?u16 = null;
    switch (ch.milestone) {
        .none => {},
        .artifact => {
            save.plot_flags[FLAG_ARTIFACT_FOUND] = 1;
        },
        .steltek_gun => {
            save.plot_flags[FLAG_STELTEK_GUN] = 1;
            granted_eq = grantMilestoneEquipment(save, STELTEK_GUN_ID);
        },
        .steltek_boost => {
            save.plot_flags[FLAG_STELTEK_BOOST] = 1;
            granted_eq = grantMilestoneEquipment(save, STELTEK_BOOST_GUN_ID);
        },
    }

    // Clear active mission flag for the completed chapter
    save.plot_flags[FLAG_MISSION_ACTIVE] = 0;

    if (idx + 1 < list.len) {
        const next_ch = list[idx + 1];
        save.plot_series = next_ch.series;
        save.plot_mission = next_ch.mission;
        return .{
            .completed_chapter = ch,
            .next_chapter = next_ch,
            .campaign_finished = false,
            .milestone = ch.milestone,
            .granted_equipment_id = granted_eq,
        };
    }

    save.plot_completed = true;
    return .{
        .completed_chapter = ch,
        .next_chapter = null,
        .campaign_finished = true,
        .milestone = ch.milestone,
        .granted_equipment_id = granted_eq,
    };
}

/// Format a concise multi-line campaign guidance string for the Quine 4000 PDA Missions screen.
pub fn formatPdaHint(buf: []u8, save: *const save_game.SaveGameData, is_rf: bool) []const u8 {
    if (save.plot_completed) {
        return std.fmt.bufPrint(buf, "{s} CAMPAIGN COMPLETE!", .{
            if (is_rf) "RF" else "STORY",
        }) catch "CAMPAIGN COMPLETE!";
    }
    const ch = currentChapter(save, is_rf) orelse return "";
    const prog = chapterProgress(save, is_rf);
    if (isMissionActive(save)) {
        return std.fmt.bufPrint(buf, "STORY {d}/{d}: ACTIVE", .{ prog.current, prog.total }) catch "STORY ACTIVE";
    }
    return std.fmt.bufPrint(buf, "STORY {d}/{d}: Meet {s} at {s}.", .{
        prog.current,
        prog.total,
        ch.fixer_name,
        ch.fixer_base,
    }) catch "Meet story fixer";
}

/// Format a short one-line status banner after completing a campaign mission.
pub fn formatCompletionBanner(buf: []u8, outcome: CompletionOutcome) []const u8 {
    if (outcome.campaign_finished) {
        return std.fmt.bufPrint(buf, "CAMPAIGN COMPLETE! VICTORY!", .{}) catch "CAMPAIGN COMPLETE!";
    }
    if (outcome.granted_equipment_id) |eq_id| {
        if (eq_id == STELTEK_GUN_ID) {
            return std.fmt.bufPrint(buf, "STELTEK GUN INSTALLED!", .{}) catch "STELTEK GUN!";
        }
        if (eq_id == STELTEK_BOOST_GUN_ID) {
            return std.fmt.bufPrint(buf, "STELTEK GUN BOOSTED!", .{}) catch "STELTEK BOOSTED!";
        }
    }
    if (outcome.next_chapter) |next_ch| {
        return std.fmt.bufPrint(buf, "PLOT DONE! NEXT: {s} @ {s}", .{
            next_ch.fixer_name,
            next_ch.fixer_base,
        }) catch "PLOT MISSION COMPLETE!";
    }
    return "PLOT MISSION COMPLETE!";
}

// ── Tests ───────────────────────────────────────────────────────────

test "Original campaign has 23 chapters from S0MA to S7MB" {
    try std.testing.expectEqual(@as(usize, 23), ORIGINAL_CHAPTERS.len);
    try std.testing.expectEqualStrings("S0MA.IFF", ORIGINAL_CHAPTERS[0].iff_name);
    try std.testing.expectEqualStrings("S7MB.IFF", ORIGINAL_CHAPTERS[ORIGINAL_CHAPTERS.len - 1].iff_name);
}

test "Righteous Fire campaign has 26 chapters from S8MA to S14MB" {
    try std.testing.expectEqual(@as(usize, 26), RF_CHAPTERS.len);
    try std.testing.expectEqualStrings("S8MA.IFF", RF_CHAPTERS[0].iff_name);
    try std.testing.expectEqualStrings("S14MB.IFF", RF_CHAPTERS[RF_CHAPTERS.len - 1].iff_name);
}

test "Full Original campaign progression S0MA -> S7MB awards Artifact and Steltek Gun" {
    var save = save_game.SaveGameData{};
    initForEdition(&save, false);

    try std.testing.expectEqual(@as(u8, 0), save.plot_series);
    try std.testing.expectEqual(@as(u8, 0), save.plot_mission);
    try std.testing.expect(!save.plot_completed);
    try std.testing.expect(!isMissionActive(&save));

    var steps: usize = 0;
    var saw_artifact = false;
    var saw_steltek = false;
    while (!save.plot_completed) : (steps += 1) {
        const ch = currentChapter(&save, false).?;
        markMissionActive(&save);
        try std.testing.expect(isMissionActive(&save));
        const outcome = completeCurrentChapter(&save, false).?;
        try std.testing.expectEqualStrings(ch.iff_name, outcome.completed_chapter.iff_name);
        try std.testing.expect(!isMissionActive(&save));
        if (outcome.milestone == .artifact) saw_artifact = true;
        if (outcome.granted_equipment_id == STELTEK_GUN_ID) saw_steltek = true;
        try std.testing.expect(steps < 30);
    }

    try std.testing.expectEqual(@as(usize, 23), steps);
    try std.testing.expect(save.plot_completed);
    try std.testing.expect(saw_artifact);
    try std.testing.expect(saw_steltek);
    try std.testing.expectEqual(@as(u8, 1), save.plot_flags[FLAG_ARTIFACT_FOUND]);
    try std.testing.expectEqual(@as(u8, 1), save.plot_flags[FLAG_STELTEK_GUN]);
    try std.testing.expectEqual(@as(u16, STELTEK_GUN_ID), save.equipment_ids[0]);
}

test "Full Righteous Fire campaign progression S8MA -> S14MB upgrades Steltek Gun" {
    var save = save_game.SaveGameData{};
    initForEdition(&save, true);
    // Start with standard Steltek Gun installed to verify in-place upgrade
    save.equipment_ids[0] = STELTEK_GUN_ID;
    save.equipment_count = 1;

    try std.testing.expectEqual(@as(u8, 8), save.plot_series);
    try std.testing.expectEqual(@as(u8, 0), save.plot_mission);

    var steps: usize = 0;
    var saw_boost = false;
    while (!save.plot_completed) : (steps += 1) {
        markMissionActive(&save);
        const outcome = completeCurrentChapter(&save, true).?;
        if (outcome.granted_equipment_id == STELTEK_BOOST_GUN_ID) saw_boost = true;
        try std.testing.expect(steps < 35);
    }

    try std.testing.expectEqual(@as(usize, 26), steps);
    try std.testing.expect(save.plot_completed);
    try std.testing.expect(saw_boost);
    try std.testing.expectEqual(@as(u8, 1), save.plot_flags[FLAG_STELTEK_BOOST]);
    try std.testing.expectEqual(@as(u8, 1), save.equipment_count);
    try std.testing.expectEqual(@as(u16, STELTEK_BOOST_GUN_ID), save.equipment_ids[0]);
}

test "normalizeForEdition upgrades legacy RF save from series 0 to series 8" {
    var save = save_game.SaveGameData{};
    save.plot_series = 0;
    save.plot_mission = 0;
    normalizeForEdition(&save, true);
    try std.testing.expectEqual(@as(u8, 8), save.plot_series);
    try std.testing.expectEqual(@as(u8, 0), save.plot_mission);
}

test "matchesCurrentFixer matches exact OPTIONS.IFF labels for active chapter" {
    var save = save_game.SaveGameData{};
    initForEdition(&save, false);
    try std.testing.expect(matchesCurrentFixer(&save, false, "Talk to Sandoval"));
    try std.testing.expect(!matchesCurrentFixer(&save, false, "Talk to Tayla"));

    // Advance to S1MA (Tayla)
    _ = completeCurrentChapter(&save, false);
    try std.testing.expect(matchesCurrentFixer(&save, false, "Talk to Tayla"));
    try std.testing.expect(!matchesCurrentFixer(&save, false, "Talk to Sandoval"));

    // Advance to S3MA (Masterson via Oxford Library Receptionist)
    save.plot_series = 3;
    save.plot_mission = 0;
    try std.testing.expect(matchesCurrentFixer(&save, false, "Talk to Receptionist"));
}

test "Campaign state round-trips through SaveGameData binary serialization" {
    var save = save_game.SaveGameData{};
    initForEdition(&save, false);
    _ = completeCurrentChapter(&save, false); // Now at S1MA with Artifact flag set
    markMissionActive(&save);

    const bytes = try save_game.serialize(std.testing.allocator, &save);
    defer std.testing.allocator.free(bytes);

    const restored = try save_game.deserialize(bytes);
    try std.testing.expectEqual(@as(u8, 1), restored.plot_series);
    try std.testing.expectEqual(@as(u8, 0), restored.plot_mission);
    try std.testing.expect(isMissionActive(&restored));
    try std.testing.expectEqual(@as(u8, 1), restored.plot_flags[FLAG_ARTIFACT_FOUND]);
    try std.testing.expectEqualStrings("S1MA.IFF", currentChapter(&restored, false).?.iff_name);
}

test "formatPdaHint displays active fixer and completion status" {
    var buf: [96]u8 = undefined;
    var save = save_game.SaveGameData{};
    initForEdition(&save, false);

    const hint0 = formatPdaHint(&buf, &save, false);
    try std.testing.expectEqualStrings("STORY 1/23: Meet Sandoval at New Detroit.", hint0);

    markMissionActive(&save);
    const hint_act = formatPdaHint(&buf, &save, false);
    try std.testing.expectEqualStrings("STORY 1/23: ACTIVE", hint_act);

    save.plot_completed = true;
    const hint_done = formatPdaHint(&buf, &save, false);
    try std.testing.expectEqualStrings("STORY CAMPAIGN COMPLETE!", hint_done);
}

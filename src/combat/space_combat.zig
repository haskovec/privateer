//! Live 3D space combat engine for Wing Commander: Privateer.
//!
//! Ties together weapon loadouts (synced from `SaveGameData` equipment and
//! `GUNS.IFF`/`WEAPONS.IFF`), AI ships (`ai.zig` + `spawning.zig`), live
//! player & enemy projectiles (`weapons.zig`), directional shield/armor damage
//! (`damage.zig`), explosions & debris (`explosions.zig`), and target cycling.

const std = @import("std");
const flight_physics = @import("../flight/flight_physics.zig");
const weapons_mod = @import("weapons.zig");
const damage_mod = @import("damage.zig");
const ai_mod = @import("ai.zig");
const spawning_mod = @import("spawning.zig");
const explosions_mod = @import("explosions.zig");
const tractor_cargo = @import("tractor_cargo.zig");
const reputation_mod = @import("../economy/reputation.zig");
const radar_mod = @import("../cockpit/radar.zig");
const save_game = @import("../persistence/save_game.zig");
const sectors_mod = @import("../game/sectors.zig");

const Vec3 = flight_physics.Vec3;
const FlightState = flight_physics.FlightState;
const ShipHealth = damage_mod.ShipHealth;
const AiController = ai_mod.AiController;
const AiTarget = ai_mod.AiTarget;
const SpawnFaction = spawning_mod.SpawnFaction;

pub const MAX_COMBAT_SHIPS: usize = 16;
pub const MAX_COMBAT_PROJECTILES: usize = 96;
pub const MAX_HAZARDS: usize = 24;
pub const MAX_GUNS: usize = 8;
pub const MAX_MISSILES: usize = 16;

/// Distance at which hostile contacts interrupt autopilot (matching 1993 Privateer).
pub const HOSTILE_INTERRUPT_RANGE: f32 = 1000.0;
/// Seconds without taking a hit before player shields begin recharging.
pub const SHIELD_REGEN_DELAY: f32 = 3.0;
/// Shield recharge rate per facing (points per second).
pub const SHIELD_REGEN_RATE: f32 = 4.0;
/// Proximity detonation radius for space mines around pirate/asteroid nav fields.
pub const MINE_TRIGGER_RADIUS: f32 = 55.0;

pub const HazardKind = enum {
    asteroid,
    mine,
};

/// Live 3D destructible asteroid or proximity mine hazard in space.
pub const SpaceHazard = struct {
    kind: HazardKind,
    position: Vec3,
    velocity: Vec3,
    radius: f32,
    hp: i32,
    /// Sprite sheet variant (`0` = ASTROID1, `1` = ASTROID2) or mine blink offset.
    variant: u8 = 0,
    /// Animation phase (advances continuously for rotating asteroid frames / pulsing mines).
    phase: f32 = 0.0,
    /// Brief cooldown after player asteroid impact to prevent multi-frame hits.
    collision_cooldown: f32 = 0.0,
};

pub const BoltColor = enum {
    green,
    yellow,
    cyan,
    orange,
    red,
    white,
};

pub const GunMount = struct {
    item_id: u8,
    name: []const u8,
    damage: u16,
    speed: f32,
    energy_cost: f32,
    refire_delay: f32,
    color: BoltColor,
};

pub const MissileSlot = struct {
    item_id: u8,
    name: []const u8,
    damage: u16,
    speed: f32,
    tracking: weapons_mod.TrackingType,
};

/// Resolve authentic weapon stats for an equipment ID (`0x00`..`0x08`), consulting
/// `GUNS.IFF` `WeaponData` when loaded and falling back to authentic 1993 values.
pub fn gunSpecForItem(item_id: u8, weapon_data: ?*const weapons_mod.WeaponData) GunMount {
    var spec: GunMount = switch (item_id) {
        0x00 => .{ .item_id = 0x00, .name = "Laser", .damage = 12, .speed = 900.0, .energy_cost = 4.0, .refire_delay = 0.22, .color = .green },
        0x01 => .{ .item_id = 0x01, .name = "Mass Driver", .damage = 16, .speed = 950.0, .energy_cost = 5.0, .refire_delay = 0.24, .color = .yellow },
        0x02 => .{ .item_id = 0x02, .name = "Meson", .damage = 20, .speed = 920.0, .energy_cost = 6.5, .refire_delay = 0.26, .color = .cyan },
        0x03 => .{ .item_id = 0x03, .name = "Neutron", .damage = 28, .speed = 860.0, .energy_cost = 9.0, .refire_delay = 0.30, .color = .yellow },
        0x04 => .{ .item_id = 0x04, .name = "Particle", .damage = 32, .speed = 1000.0, .energy_cost = 10.0, .refire_delay = 0.28, .color = .cyan },
        0x05 => .{ .item_id = 0x05, .name = "Tachyon", .damage = 40, .speed = 1050.0, .energy_cost = 12.0, .refire_delay = 0.28, .color = .green },
        0x06 => .{ .item_id = 0x06, .name = "Ionic Pulse", .damage = 46, .speed = 980.0, .energy_cost = 14.0, .refire_delay = 0.32, .color = .cyan },
        0x07 => .{ .item_id = 0x07, .name = "Plasma", .damage = 58, .speed = 850.0, .energy_cost = 18.0, .refire_delay = 0.36, .color = .orange },
        0x08 => .{ .item_id = 0x08, .name = "Fusion", .damage = 72, .speed = 920.0, .energy_cost = 20.0, .refire_delay = 0.38, .color = .white },
        0x09 => .{ .item_id = 0x09, .name = "Steltek", .damage = 85, .speed = 1150.0, .energy_cost = 16.0, .refire_delay = 0.24, .color = .cyan },
        0x0A => .{ .item_id = 0x0A, .name = "Steltek+", .damage = 115, .speed = 1250.0, .energy_cost = 18.0, .refire_delay = 0.22, .color = .white },
        else => .{ .item_id = 0x00, .name = "Laser", .damage = 12, .speed = 900.0, .energy_cost = 4.0, .refire_delay = 0.22, .color = .green },
    };

    if (weapon_data) |wd| {
        if (wd.findGun(item_id)) |g| {
            if (g.damage > 0) spec.damage = @max(@as(u16, 8), @min(g.damage, 120));
            if (g.speed > 0) spec.speed = std.math.clamp(@as(f32, @floatFromInt(g.speed)), 600.0, 1400.0);
        }
    }
    return spec;
}

/// Resolve authentic missile/torpedo stats for an equipment ID (`0x0B`..`0x0E`, `0x10`).
pub fn missileSpecForItem(item_id: u8, weapon_data: ?*const weapons_mod.WeaponData) MissileSlot {
    var spec: MissileSlot = switch (item_id) {
        0x0B => .{ .item_id = 0x0B, .name = "DF Missile", .damage = 45, .speed = 620.0, .tracking = .dumbfire },
        0x0C => .{ .item_id = 0x0C, .name = "HS Missile", .damage = 60, .speed = 580.0, .tracking = .heat_seeking },
        0x0D => .{ .item_id = 0x0D, .name = "IR Missile", .damage = 75, .speed = 600.0, .tracking = .image_recognition },
        0x0E => .{ .item_id = 0x0E, .name = "FF Missile", .damage = 90, .speed = 620.0, .tracking = .friend_or_foe },
        0x10 => .{ .item_id = 0x10, .name = "Torpedo", .damage = 150, .speed = 460.0, .tracking = .torpedo },
        else => .{ .item_id = 0x0C, .name = "HS Missile", .damage = 60, .speed = 580.0, .tracking = .heat_seeking },
    };

    if (weapon_data) |wd| {
        // Map SHIPSTUF ordnance ID to WEAPONS.IFF missile ID (0x0B..0x0E -> 1..4, 0x10 -> 5)
        const weap_id: u8 = if (item_id >= 0x0B and item_id <= 0x0E) (item_id - 0x0B + 1) else if (item_id == 0x10) 5 else 0;
        if (weap_id > 0) {
            if (wd.findMissile(weap_id)) |m| {
                if (m.damage > 0) spec.damage = @max(@as(u16, 30), @min(m.damage, 250));
            }
        }
    }
    return spec;
}

/// Active player weapon loadout synced from `SaveGameData.equipment_ids`.
pub const WeaponLoadout = struct {
    guns: [MAX_GUNS]GunMount = undefined,
    gun_count: usize = 0,
    missiles: [MAX_MISSILES]MissileSlot = undefined,
    missile_count: usize = 0,

    energy: f32 = 100.0,
    max_energy: f32 = 100.0,
    energy_regen: f32 = 30.0,
    gun_cooldown: f32 = 0.0,
    missile_cooldown: f32 = 0.0,

    pub fn defaultStarter() WeaponLoadout {
        var lo = WeaponLoadout{};
        lo.guns[0] = gunSpecForItem(0x00, null);
        lo.guns[1] = gunSpecForItem(0x00, null);
        lo.gun_count = 2;
        return lo;
    }

    /// Build a live weapon loadout from the player's installed Ship Dealer equipment.
    pub fn fromSave(save: *const save_game.SaveGameData, weapon_data: ?*const weapons_mod.WeaponData) WeaponLoadout {
        var lo = WeaponLoadout{};
        const eq_count = @min(@as(usize, save.equipment_count), save_game.MAX_EQUIPMENT);
        for (save.equipment_ids[0..eq_count]) |raw_id| {
            if (raw_id <= 0x0A) {
                if (lo.gun_count < MAX_GUNS) {
                    lo.guns[lo.gun_count] = gunSpecForItem(@intCast(raw_id), weapon_data);
                    lo.gun_count += 1;
                }
            } else if ((raw_id >= 0x0B and raw_id <= 0x0E) or raw_id == 0x10) {
                if (lo.missile_count < MAX_MISSILES) {
                    lo.missiles[lo.missile_count] = missileSpecForItem(@intCast(raw_id), weapon_data);
                    lo.missile_count += 1;
                }
            } else if (raw_id >= 0x3C and raw_id <= 0x40) {
                // Engine upgrades boost capacitor capacity & recharge rate
                const lvl: f32 = @floatFromInt(raw_id - 0x3C + 1);
                lo.max_energy = 100.0 + lvl * 25.0;
                lo.energy = lo.max_energy;
                lo.energy_regen = 30.0 + lvl * 8.0;
            }
        }

        // Every playable ship comes with baseline twin Lasers if no guns were bought yet
        if (lo.gun_count == 0) {
            lo.guns[0] = gunSpecForItem(0x00, weapon_data);
            lo.guns[1] = gunSpecForItem(0x00, weapon_data);
            lo.gun_count = 2;
        }
        return lo;
    }

    pub fn primaryGunName(self: *const WeaponLoadout) []const u8 {
        if (self.gun_count == 0) return "NONE";
        return self.guns[0].name;
    }

    pub fn activeMissileName(self: *const WeaponLoadout) []const u8 {
        if (self.missile_count == 0) return "EMPTY";
        return self.missiles[0].name;
    }
};

pub const CombatShip = struct {
    flight: FlightState,
    health: ShipHealth,
    ai: AiController,
    faction: SpawnFaction,
    ship_name: []const u8,
    bounty: i32,
    radius: f32 = 22.0,
    gun_cooldown: f32 = 0.0,
    missile_cooldown: f32 = 3.0,
    hostile_to_player: bool,
    provoked_by_player: bool = false,
    mission_target: bool = false,

    pub fn shieldPercent(self: *const CombatShip) u32 {
        var cur: f32 = 0;
        var max: f32 = 0;
        for (0..4) |i| {
            cur += self.health.shield[i];
            max += self.health.max_shield[i];
        }
        return if (max > 0) @intFromFloat(@round(cur * 100.0 / max)) else 0;
    }

    pub fn hullPercent(self: *const CombatShip) u32 {
        var cur: f32 = 0;
        var max: f32 = 0;
        for (0..4) |i| {
            cur += self.health.armor[i];
            max += self.health.max_armor[i];
        }
        return if (max > 0) @intFromFloat(@round(cur * 100.0 / max)) else 0;
    }
};

pub const CombatProjectile = struct {
    proj: weapons_mod.Projectile,
    from_player: bool,
    color: BoltColor,
};

pub const FrameSummary = struct {
    hostiles_destroyed: u8 = 0,
    bounties_earned: i32 = 0,
    /// Per-faction kill count this frame (indexed by `reputation.Faction`).
    killed_faction_counts: [reputation_mod.FACTION_COUNT]u8 = @splat(0),
    /// Floating cargo pods scooped into the ship this frame.
    collected_cargo: [8]tractor_cargo.CollectedItem = undefined,
    collected_cargo_count: usize = 0,
    tractor_pulling: bool = false,
    cargo_hold_full_blocked: bool = false,
    player_hit: bool = false,
    player_armor_hit: bool = false,
    player_destroyed: bool = false,
    enemy_hit: bool = false,
    ship_destroyed: bool = false,
    hostile_near_player: bool = false,
    fired_gun_id: ?u8 = null,
    fired_missile_id: ?u8 = null,
    last_kill_name: []const u8 = "",
    status_msg: [48]u8 = @splat(0),
    status_len: usize = 0,

    pub fn statusSlice(self: *const FrameSummary) []const u8 {
        return self.status_msg[0..self.status_len];
    }

    fn setStatus(self: *FrameSummary, msg: []const u8) void {
        const n = @min(msg.len, self.status_msg.len);
        @memcpy(self.status_msg[0..n], msg[0..n]);
        self.status_len = n;
    }
};

pub const GunFireMode = enum {
    full,
    alternating,
};

/// Live 3D combat controller owned by `SpaceFlight`.
pub const CombatEngine = struct {
    loadout: WeaponLoadout = WeaponLoadout.defaultStarter(),
    gun_fire_mode: GunFireMode = .full,
    next_alt_gun: usize = 0,
    ships: [MAX_COMBAT_SHIPS]?CombatShip = @splat(null),
    ship_count: usize = 0,
    projectiles: [MAX_COMBAT_PROJECTILES]?CombatProjectile = @splat(null),
    projectile_count: usize = 0,
    hazards: [MAX_HAZARDS]?SpaceHazard = @splat(null),
    hazard_count: usize = 0,
    explosions: explosions_mod.ExplosionSystem = explosions_mod.ExplosionSystem.init(),
    debris: explosions_mod.DebrisSystem = explosions_mod.DebrisSystem.init(),
    floating_cargo: tractor_cargo.FloatingCargoSystem = tractor_cargo.FloatingCargoSystem.init(),
    tractor: tractor_cargo.TractorBeam = tractor_cargo.TractorBeam.init(),
    /// Live free space in player's cargo hold (synced from `GameState.player_cargo`).
    cargo_free_space: u16 = 32,
    /// Per-faction hostility flags synced from `PlayerReputation` (default: Pirates/Kilrathi/Retros hostile).
    faction_hostile: [reputation_mod.FACTION_COUNT]bool = .{ false, false, false, true, true, true },

    /// Optional world-space aim direction when manning a playable ship turret (`F5`/`F6`).
    /// When set, `firePlayerGuns` fires twin turret barrels along this vector instead of ship forward.
    turret_aim_dir: ?Vec3 = null,
    /// True while autopilot is actively cruising so high-speed warp does not take unavoidable hazard hits.
    autopilot_evading: bool = false,
    selected_target: ?usize = null,
    /// Shield power allocation level (`0` = OFF, `1` = 25%, `2` = 50%, `3` = 75%, `4` = 100%).
    shield_level: u8 = 4,
    shield_regen_timer: f32 = 0.0,
    rng_state: u32 = 0xC0BA_7711,

    pub fn init() CombatEngine {
        return .{};
    }

    pub fn clearEntities(self: *CombatEngine) void {
        self.ships = @splat(null);
        self.ship_count = 0;
        self.projectiles = @splat(null);
        self.projectile_count = 0;
        self.hazards = @splat(null);
        self.hazard_count = 0;
        self.explosions = explosions_mod.ExplosionSystem.init();
        self.debris = explosions_mod.DebrisSystem.init();
        self.floating_cargo.clear();
        self.selected_target = null;
    }

    /// Compute the effective AI radar faction for a ship given live hostility to the player.
    fn aiFactionForShip(faction: SpawnFaction, hostile_to_player: bool) radar_mod.Faction {
        if (hostile_to_player) return .hostile;
        return if (faction.toRadarFaction() == .friendly) .friendly else .neutral;
    }

    /// Sync faction hostility flags from live `PlayerReputation` and update existing NPC ships
    /// (allowing unprovoked non-mission ships to stand down cleanly to patrol when standing recovers).
    pub fn syncReputation(self: *CombatEngine, rep: *const reputation_mod.PlayerReputation) void {
        self.faction_hostile = rep.hostilityFlags();
        for (&self.ships) |*slot| {
            if (slot.*) |*ship| {
                const fidx = @intFromEnum(reputation_mod.factionFromSpawn(ship.faction));
                ship.hostile_to_player = ship.mission_target or ship.provoked_by_player or self.faction_hostile[fidx];
                ship.ai.faction = aiFactionForShip(ship.faction, ship.hostile_to_player);
                if (!ship.hostile_to_player and (ship.ai.state == .attack or ship.ai.state == .flee)) {
                    ship.ai.state = .patrol;
                    ship.ai.target_index = null;
                }
            }
        }
    }

    /// Toggle the Tractor Beam (`B` key) and return a cockpit status string.
    pub fn toggleTractorBeam(self: *CombatEngine) []const u8 {
        if (!self.tractor.installed) return "NO TRACTOR BEAM INSTALLED";
        self.tractor.toggle();
        return if (self.tractor.active) "TRACTOR BEAM: ACTIVE" else "TRACTOR BEAM: OFF";
    }

    /// Cycle shield power allocation (`S` key: 100% -> 75% -> 50% -> 25% -> OFF -> 100%).
    /// Lowering shields diverts extra energy to gun capacitor regeneration.
    pub fn cycleShieldLevel(self: *CombatEngine) []const u8 {
        self.shield_level = if (self.shield_level == 0) 4 else self.shield_level - 1;
        return switch (self.shield_level) {
            4 => "SHIELDS: 100% (FULL)",
            3 => "SHIELDS: 75% (+10% WPN)",
            2 => "SHIELDS: 50% (+20% WPN)",
            1 => "SHIELDS: 25% (+30% WPN)",
            else => "SHIELDS: OFF (+40% WPN)",
        };
    }

    fn nextRand(self: *CombatEngine) u32 {
        self.rng_state = self.rng_state *% 1664525 +% 1013904223;
        return self.rng_state;
    }

    fn nextFloatSigned(self: *CombatEngine) f32 {
        const r: u16 = @truncate(self.nextRand() >> 16);
        return (@as(f32, @floatFromInt(r)) / 32767.5) - 1.0;
    }

    /// Spawn a single AI ship at `pos` patrolling around `patrol_center`.
    pub fn spawnShip(
        self: *CombatEngine,
        faction: SpawnFaction,
        pos: Vec3,
        patrol_center: Vec3,
        mission_target: bool,
    ) ?usize {
        for (&self.ships, 0..) |*slot, i| {
            if (slot.* != null) continue;

            var fs = FlightState.init(faction.shipStats());
            fs.position = pos;
            fs.throttle = 0.5;
            const fidx = @intFromEnum(reputation_mod.factionFromSpawn(faction));
            const hostile = mission_target or self.faction_hostile[fidx];
            var ai = AiController.init(faction.aiConstants(), aiFactionForShip(faction, hostile));
            ai.patrol_center = patrol_center;

            const name: []const u8 = switch (faction) {
                .pirate => "Talon",
                .kilrathi => "Dralthi",
                .retro => "Talon (Retro)",
                .confed => "Gladius",
                .militia => "Orion",
                .merchant => "Galaxy",
            };
            const bounty: i32 = switch (faction) {
                .pirate => 350,
                .retro => 300,
                .kilrathi => 600,
                else => 0,
            };

            // Scale NPC health moderately so dogfights feel brisk and authentic
            var health = ShipHealth.init(faction.healthSpec());
            for (0..4) |fi| {
                health.shield[fi] *= 0.65;
                health.max_shield[fi] *= 0.65;
                health.armor[fi] *= 0.65;
                health.max_armor[fi] *= 0.65;
            }

            slot.* = .{
                .flight = fs,
                .health = health,
                .ai = ai,
                .faction = faction,
                .ship_name = name,
                .bounty = bounty,
                .hostile_to_player = hostile,
                .mission_target = mission_target,
            };
            self.ship_count += 1;
            return i;
        }
        return null;
    }

    /// Spawn a contextual encounter around a nav point (base patrol, jump-point raiders, or mission wing).
    pub fn spawnEncounterAtNav(
        self: *CombatEngine,
        center: Vec3,
        nav_kind: sectors_mod.NavPointKind,
        seed: u32,
        has_combat_mission: bool,
        enemy_hint: []const u8,
    ) void {
        self.rng_state ^= seed ^ 0x9E37_79B9;

        // Avoid crowding if there are already ships right next to this nav point
        var nearby: usize = 0;
        for (self.ships) |slot| {
            if (slot) |s| {
                if (s.flight.position.sub(center).length() < 900.0) nearby += 1;
            }
        }
        if (nearby >= 3) return;

        const hostile_faction: SpawnFaction = if (containsIgnoreCase(enemy_hint, "kilrathi"))
            .kilrathi
        else if (containsIgnoreCase(enemy_hint, "retro"))
            .retro
        else if ((self.nextRand() & 3) == 0)
            .retro
        else
            .pirate;

        switch (nav_kind) {
            .base => {
                // Friendly patrol + merchant around bases; add raiders if on an attack/bounty mission
                const p_off = Vec3{ .x = 260.0, .y = 35.0, .z = 220.0 };
                _ = self.spawnShip(.militia, center.add(p_off), center, false);
                if (has_combat_mission) {
                    const h1 = Vec3{ .x = -340.0, .y = 20.0, .z = 360.0 };
                    const idx = self.spawnShip(hostile_faction, center.add(h1), center, true);
                    if (self.selected_target == null) self.selected_target = idx;
                }
            },
            .jump_point, .nav_beacon => {
                // Hostile raiders guarding jump points & deep-space nav beacons
                const count: usize = if (has_combat_mission) 2 else 2;
                var first_idx: ?usize = null;
                for (0..count) |k| {
                    const angle: f32 = @as(f32, @floatFromInt(k)) * 2.2 + self.nextFloatSigned() * 0.4;
                    const dist: f32 = 340.0 + @as(f32, @floatFromInt(k)) * 120.0;
                    const pos = Vec3{
                        .x = center.x + @cos(angle) * dist,
                        .y = center.y + self.nextFloatSigned() * 60.0,
                        .z = center.z + @sin(angle) * dist,
                    };
                    const idx = self.spawnShip(hostile_faction, pos, center, has_combat_mission);
                    if (first_idx == null) first_idx = idx;
                }
                if (self.selected_target == null) self.selected_target = first_idx;
            },
        }
    }

    /// Cycle radar/weapons target lock (`T`) across all live ships.
    pub fn cycleTarget(self: *CombatEngine) ?usize {
        if (self.ship_count == 0) {
            self.selected_target = null;
            return null;
        }
        const start: usize = if (self.selected_target) |cur| (cur + 1) % MAX_COMBAT_SHIPS else 0;
        for (0..MAX_COMBAT_SHIPS) |step| {
            const idx = (start + step) % MAX_COMBAT_SHIPS;
            if (self.ships[idx] != null) {
                self.selected_target = idx;
                return idx;
            }
        }
        self.selected_target = null;
        return null;
    }

    /// Lock onto the nearest hostile ship (`H` key or auto-retarget after a kill).
    pub fn targetNearestHostile(self: *CombatEngine, player_pos: Vec3) ?usize {
        var best_dist: f32 = std.math.floatMax(f32);
        var best_idx: ?usize = null;
        for (self.ships, 0..) |slot, i| {
            if (slot) |s| {
                if (!s.hostile_to_player) continue;
                const d = s.flight.position.sub(player_pos).length();
                if (d < best_dist) {
                    best_dist = d;
                    best_idx = i;
                }
            }
        }
        self.selected_target = best_idx;
        return best_idx;
    }

    /// Spawn a single asteroid or proximity mine hazard into an open slot.
    pub fn spawnHazard(self: *CombatEngine, hazard: SpaceHazard) ?usize {
        for (&self.hazards, 0..) |*slot, i| {
            if (slot.* != null) continue;
            slot.* = hazard;
            self.hazard_count += 1;
            return i;
        }
        return null;
    }

    /// Populate authentic 3D asteroid belts and proximity minefields around a nav point,
    /// guaranteeing a clear safety corridor around `player_pos` and base docking lanes.
    pub fn spawnHazardsForNav(
        self: *CombatEngine,
        center: Vec3,
        player_pos: Vec3,
        nav_kind: sectors_mod.NavPointKind,
        base_type: u8,
        system_id: u8,
        seed: u32,
    ) void {
        self.hazards = @splat(null);
        self.hazard_count = 0;

        var asteroid_count: usize = 0;
        var mine_count: usize = 0;
        switch (nav_kind) {
            .nav_beacon => {
                asteroid_count = 10;
                mine_count = 3;
            },
            .base => {
                if (base_type == 3) {
                    // Mining base embedded in an asteroid belt
                    asteroid_count = 8;
                } else if (base_type == 5) {
                    // Pirate asteroid base with defensive perimeter mines
                    asteroid_count = 8;
                    mine_count = 3;
                }
            },
            .jump_point => {},
        }
        if (asteroid_count == 0 and mine_count == 0) return;

        self.rng_state ^= seed ^ (@as(u32, system_id) *% 2654435761) ^ 0xA57E_01D5;

        const min_base_clear: f32 = if (nav_kind == .base) 220.0 else 90.0;
        const min_player_clear: f32 = 240.0;

        for (0..asteroid_count) |ai| {
            var pos = center;
            var placed = false;
            for (0..12) |_| {
                const angle = self.nextFloatSigned() * std.math.pi;
                const dist = min_base_clear + @abs(self.nextFloatSigned()) * 420.0;
                const cand = Vec3{
                    .x = center.x + @cos(angle) * dist,
                    .y = center.y + self.nextFloatSigned() * 140.0,
                    .z = center.z + @sin(angle) * dist,
                };
                if (cand.sub(player_pos).length() >= min_player_clear) {
                    pos = cand;
                    placed = true;
                    break;
                }
            }
            if (!placed) continue;

            _ = self.spawnHazard(.{
                .kind = .asteroid,
                .position = pos,
                .velocity = .{
                    .x = self.nextFloatSigned() * 10.0,
                    .y = self.nextFloatSigned() * 5.0,
                    .z = self.nextFloatSigned() * 10.0,
                },
                .radius = 24.0,
                .hp = 30,
                .variant = @intCast(ai & 1),
                .phase = @as(f32, @floatFromInt(ai)) * 1.7,
            });
        }

        for (0..mine_count) |mi| {
            var pos = center;
            var placed = false;
            for (0..12) |_| {
                const angle = self.nextFloatSigned() * std.math.pi;
                const dist = min_base_clear + 40.0 + @abs(self.nextFloatSigned()) * 320.0;
                const cand = Vec3{
                    .x = center.x + @cos(angle) * dist,
                    .y = center.y + self.nextFloatSigned() * 90.0,
                    .z = center.z + @sin(angle) * dist,
                };
                if (cand.sub(player_pos).length() >= min_player_clear) {
                    pos = cand;
                    placed = true;
                    break;
                }
            }
            if (!placed) continue;

            _ = self.spawnHazard(.{
                .kind = .mine,
                .position = pos,
                .velocity = Vec3.zero,
                .radius = 16.0,
                .hp = 12,
                .variant = @intCast(mi & 3),
                .phase = @as(f32, @floatFromInt(mi)) * 2.1,
            });
        }
    }

    /// Cycle target selection backward (Shift+T).
    pub fn cycleTargetReverse(self: *CombatEngine) ?usize {
        if (self.ship_count == 0) {
            self.selected_target = null;
            return null;
        }
        const start = self.selected_target orelse 0;
        for (1..MAX_COMBAT_SHIPS + 1) |step| {
            const idx = (start + MAX_COMBAT_SHIPS - (step % MAX_COMBAT_SHIPS)) % MAX_COMBAT_SHIPS;
            if (self.ships[idx] != null) {
                self.selected_target = idx;
                return idx;
            }
        }
        self.selected_target = null;
        return null;
    }

    /// Toggle gun firing mode between Full Volley and Alternating single-gun fire (`G`).
    pub fn cycleGunMode(self: *CombatEngine) []const u8 {
        self.gun_fire_mode = switch (self.gun_fire_mode) {
            .full => .alternating,
            .alternating => .full,
        };
        return switch (self.gun_fire_mode) {
            .full => "GUNS: FULL VOLLEY",
            .alternating => "GUNS: ALTERNATING",
        };
    }

    /// Rotate the missile/ordnance bay to select the next loaded weapon (`W`).
    pub fn cycleMissile(self: *CombatEngine) ?[]const u8 {
        if (self.loadout.missile_count == 0) return null;
        if (self.loadout.missile_count > 1) {
            const first = self.loadout.missiles[0];
            var i: usize = 0;
            while (i + 1 < self.loadout.missile_count) : (i += 1) {
                self.loadout.missiles[i] = self.loadout.missiles[i + 1];
            }
            self.loadout.missiles[self.loadout.missile_count - 1] = first;
        }
        return self.loadout.missiles[0].name;
    }

    pub fn selectedMissileName(self: *const CombatEngine) []const u8 {
        if (self.loadout.missile_count == 0) return "EMPTY";
        return self.loadout.missiles[0].name;
    }

    pub fn primaryGunSpeed(self: *const CombatEngine) f32 {
        if (self.loadout.gun_count == 0) return 520.0;
        return self.loadout.guns[0].speed;
    }

    pub fn activeTarget(self: *const CombatEngine) ?*const CombatShip {
        const idx = self.selected_target orelse return null;
        if (idx >= MAX_COMBAT_SHIPS) return null;
        return if (self.ships[idx]) |*s| s else null;
    }

    /// Check if any hostile ship is within autopilot interruption range.
    pub fn hasHostileNear(self: *const CombatEngine, player_pos: Vec3) bool {
        for (self.ships) |slot| {
            if (slot) |s| {
                if (!s.hostile_to_player) continue;
                if (s.flight.position.sub(player_pos).length() <= HOSTILE_INTERRUPT_RANGE) {
                    return true;
                }
            }
        }
        return false;
    }

    fn spawnProjectile(self: *CombatEngine, p: CombatProjectile) bool {
        for (&self.projectiles) |*slot| {
            if (slot.* == null) {
                slot.* = p;
                self.projectile_count += 1;
                return true;
            }
        }
        return false;
    }

    /// Fire the player's installed guns forward along ship heading, or along `turret_aim_dir` when manning a turret.
    pub fn firePlayerGuns(self: *CombatEngine, player_flight: *const FlightState) bool {
        if (self.loadout.gun_count == 0 or self.loadout.gun_cooldown > 0.0) return false;

        // Turret stations mount twin guns (at most 2 barrels); size energy, cooldown, and alternating state to match.
        const is_turret = self.turret_aim_dir != null;
        const active_guns = @min(self.loadout.gun_count, if (is_turret) @as(usize, 2) else @as(usize, 4));
        const start_gi: usize = if (self.gun_fire_mode == .alternating) self.next_alt_gun % active_guns else 0;
        const end_gi: usize = if (self.gun_fire_mode == .alternating) start_gi + 1 else active_guns;

        var total_energy: f32 = 0.0;
        var max_delay: f32 = if (self.gun_fire_mode == .alternating) 0.14 else 0.22;
        for (self.loadout.guns[start_gi..end_gi]) |g| {
            total_energy += g.energy_cost;
            const d = if (self.gun_fire_mode == .alternating) g.refire_delay * 0.65 else g.refire_delay;
            max_delay = @max(max_delay, d);
        }
        if (self.loadout.energy < total_energy) return false;

        self.loadout.energy -= total_energy;
        self.loadout.gun_cooldown = max_delay;
        if (self.gun_fire_mode == .alternating) {
            self.next_alt_gun = (start_gi + 1) % active_guns;
        }

        const fwd = if (self.turret_aim_dir) |tdir| tdir.normalize() else player_flight.forward();
        // Compute right vector perpendicular to aim in XZ plane for wingtip/turret barrel offsets
        var right = Vec3{ .x = fwd.z, .y = 0, .z = -fwd.x };
        if (right.length() < 0.01) {
            right = .{ .x = 1, .y = 0, .z = 0 };
        } else {
            right = right.normalize();
        }

        // Mild aim assist if the targeted ship is inside a narrow 6-degree cone near the gunsight
        var aim_dir = fwd;
        if (self.activeTarget()) |tgt| {
            const to_tgt = tgt.flight.position.sub(player_flight.position);
            const dist = to_tgt.length();
            if (dist > 15.0 and dist < 1400.0) {
                const dir = to_tgt.scale(1.0 / dist);
                if (dir.dot(fwd) > 0.994) {
                    aim_dir = dir;
                }
            }
        }

        for (start_gi..end_gi) |gi| {
            const g = self.loadout.guns[gi];
            const side: f32 = if ((gi & 1) == 0) -1.0 else 1.0;
            const spread: f32 = if (is_turret) 3.5 else if (gi >= 2) 10.0 else 5.0;
            const muzzle = player_flight.position
                .add(fwd.scale(16.0))
                .add(right.scale(side * spread));
            // Keep turret bolts strictly on the aimed crosshair vector rather than deflecting along ship cruise velocity.
            const bolt_vel = if (is_turret)
                aim_dir.scale(g.speed)
            else
                aim_dir.scale(g.speed).add(player_flight.velocity.scale(0.35));

            _ = self.spawnProjectile(.{
                .proj = .{
                    .position = muzzle,
                    .velocity = bolt_vel,
                    .lifetime = 2.0,
                    .damage = g.damage,
                    .is_missile = false,
                    .tracking = .dumbfire,
                    .target_index = null,
                },
                .from_player = true,
                .color = g.color,
            });
        }
        return true;
    }

    /// Launch a missile/torpedo from the player's installed ordnance bay.
    /// Returns the consumed `SHIPSTUF` item ID on success, or `null` if empty / on cooldown.
    pub fn firePlayerMissile(self: *CombatEngine, player_flight: *const FlightState) ?u8 {
        if (self.loadout.missile_count == 0 or self.loadout.missile_cooldown > 0.0) return null;

        const m = self.loadout.missiles[0];
        // Shift remaining missiles down
        var i: usize = 0;
        while (i + 1 < self.loadout.missile_count) : (i += 1) {
            self.loadout.missiles[i] = self.loadout.missiles[i + 1];
        }
        self.loadout.missile_count -= 1;
        self.loadout.missile_cooldown = 0.75;

        const fwd = player_flight.forward();
        const muzzle = player_flight.position.add(fwd.scale(18.0));
        const tgt_idx: ?usize = if (m.tracking != .dumbfire) self.selected_target else null;

        _ = self.spawnProjectile(.{
            .proj = .{
                .position = muzzle,
                .velocity = fwd.scale(m.speed).add(player_flight.velocity.scale(0.25)),
                .lifetime = 4.5,
                .damage = m.damage,
                .is_missile = true,
                .tracking = m.tracking,
                .target_index = tgt_idx,
            },
            .from_player = true,
            .color = .white,
        });
        return m.item_id;
    }

    /// Advance all combat entities, weapons, projectiles, damage, and explosions by `dt` seconds.
    pub fn update(
        self: *CombatEngine,
        player_flight: *const FlightState,
        player_health: *ShipHealth,
        fire_guns: bool,
        fire_missile: bool,
        dt: f32,
    ) FrameSummary {
        var summary = FrameSummary{};

        // 1. Cooldowns, capacitor recharge (boosted when shields lowered), and player shield recharge
        if (self.loadout.gun_cooldown > 0.0) self.loadout.gun_cooldown = @max(0.0, self.loadout.gun_cooldown - dt);
        if (self.loadout.missile_cooldown > 0.0) self.loadout.missile_cooldown = @max(0.0, self.loadout.missile_cooldown - dt);
        const wpn_boost: f32 = 1.0 + @as(f32, @floatFromInt(4 -| self.shield_level)) * 0.10;
        self.loadout.energy = @min(self.loadout.max_energy, self.loadout.energy + self.loadout.energy_regen * wpn_boost * dt);

        const shield_frac: f32 = @as(f32, @floatFromInt(@min(self.shield_level, 4))) * 0.25;
        if (self.shield_regen_timer > 0.0) {
            self.shield_regen_timer = @max(0.0, self.shield_regen_timer - dt);
        }
        for (0..4) |fi| {
            const target_cap = player_health.max_shield[fi] * shield_frac;
            if (player_health.shield[fi] > target_cap) {
                player_health.shield[fi] = @max(target_cap, player_health.shield[fi] - SHIELD_REGEN_RATE * 3.0 * dt);
            } else if (self.shield_regen_timer <= 0.0 and player_health.shield[fi] < target_cap) {
                player_health.shield[fi] = @min(target_cap, player_health.shield[fi] + SHIELD_REGEN_RATE * dt);
            }
        }

        // 2. Player weapon triggers
        if (fire_guns) {
            if (self.firePlayerGuns(player_flight) and self.loadout.gun_count > 0) {
                summary.fired_gun_id = self.loadout.guns[0].item_id;
            }
        }
        if (fire_missile) {
            if (self.firePlayerMissile(player_flight)) |mid| {
                summary.fired_missile_id = mid;
                summary.setStatus("MISSILE LAUNCHED!");
            } else if (self.loadout.missile_count == 0) {
                summary.setStatus("NO MISSILES LOADED");
            }
        }

        // 3. Update AI ships (each sees the player as target 0)
        const player_target = [_]AiTarget{.{
            .position = player_flight.position,
            .velocity = player_flight.velocity,
            .faction = .friendly,
        }};

        for (&self.ships) |*slot| {
            if (slot.*) |*ship| {
                if (ship.gun_cooldown > 0.0) ship.gun_cooldown = @max(0.0, ship.gun_cooldown - dt);
                if (ship.missile_cooldown > 0.0) ship.missile_cooldown = @max(0.0, ship.missile_cooldown - dt);

                // Sync AI faction to live player hostility and drop attack lock if stood down
                ship.ai.faction = aiFactionForShip(ship.faction, ship.hostile_to_player);
                if (!ship.hostile_to_player and (ship.ai.state == .attack or ship.ai.state == .flee)) {
                    ship.ai.state = .patrol;
                    ship.ai.target_index = null;
                }
                const action = ship.ai.update(&ship.flight, &ship.health, &player_target, dt);

                // Smoothly steer AI velocity along its forward heading
                const speed = ship.flight.stats.max_speed * ship.flight.throttle;
                const desired_vel = ship.flight.forward().scale(speed);
                const blend = @min(1.0, dt * 3.0);
                ship.flight.velocity = .{
                    .x = ship.flight.velocity.x + (desired_vel.x - ship.flight.velocity.x) * blend,
                    .y = ship.flight.velocity.y + (desired_vel.y - ship.flight.velocity.y) * blend,
                    .z = ship.flight.velocity.z + (desired_vel.z - ship.flight.velocity.z) * blend,
                };
                ship.flight.position = ship.flight.position.add(ship.flight.velocity.scale(dt));

                if (ship.hostile_to_player and ship.flight.position.sub(player_flight.position).length() <= HOSTILE_INTERRUPT_RANGE) {
                    summary.hostile_near_player = true;
                }

                // AI gun fire toward player
                if (ship.hostile_to_player and action.fire_guns and ship.gun_cooldown <= 0.0) {
                    ship.gun_cooldown = 0.85;
                    const to_p = player_flight.position.sub(ship.flight.position);
                    const dist = to_p.length();
                    if (dist > 10.0) {
                        const dir = to_p.scale(1.0 / dist);
                        const dmg: u16 = switch (ship.faction) {
                            .kilrathi => 14,
                            .pirate => 10,
                            .retro => 9,
                            else => 12,
                        };
                        _ = self.spawnProjectile(.{
                            .proj = .{
                                .position = ship.flight.position.add(dir.scale(24.0)),
                                .velocity = dir.scale(680.0),
                                .lifetime = 2.0,
                                .damage = dmg,
                                .is_missile = false,
                                .tracking = .dumbfire,
                                .target_index = null,
                            },
                            .from_player = false,
                            .color = .red,
                        });
                    }
                }
            }
        }

        // 4. Advance projectiles, guide missiles, and resolve collisions
        for (&self.projectiles) |*pslot| {
            if (pslot.*) |*cp| {
                // Guided player missile steering
                if (cp.from_player and cp.proj.is_missile) {
                    if (cp.proj.target_index) |ti| {
                        if (ti < MAX_COMBAT_SHIPS) {
                            if (self.ships[ti]) |tgt| {
                                steerMissile(&cp.proj, tgt.flight.position, dt);
                            }
                        }
                    }
                }

                if (!cp.proj.update(dt)) {
                    pslot.* = null;
                    self.projectile_count -= 1;
                    continue;
                }

                if (cp.from_player) {
                    // Check hit against NPC ships
                    var hit_ship: ?usize = null;
                    for (&self.ships, 0..) |*sslot, si| {
                        if (sslot.*) |*ship| {
                            if (cp.proj.position.sub(ship.flight.position).length() <= ship.radius) {
                                hit_ship = si;
                                const facing = damage_mod.determineFacing(
                                    cp.proj.position,
                                    ship.flight.position,
                                    ship.flight.yaw,
                                );
                                _ = ship.health.applyDamage(facing, @floatFromInt(cp.proj.damage));
                                // Shooting a neutral/friendly ship turns it hostile
                                ship.provoked_by_player = true;
                                ship.hostile_to_player = true;
                                summary.enemy_hit = true;
                                _ = self.explosions.spawn(cp.proj.position, .small);

                                if (ship.health.isDestroyed()) {
                                    summary.ship_destroyed = true;
                                    const fidx = @intFromEnum(reputation_mod.factionFromSpawn(ship.faction));
                                    summary.killed_faction_counts[fidx] +|= 1;
                                    _ = self.explosions.spawn(ship.flight.position, .big);
                                    var debris_rng = std.Random.DefaultPrng.init(self.nextRand());
                                    _ = self.debris.spawnBurst(ship.flight.position, 10, explosions_mod.default_debris_type, &debris_rng);
                                    // Drop 1-2 tractorable cargo pods from destroyed ship
                                    var cargo_rng = std.Random.DefaultPrng.init(self.nextRand());
                                    const pod_count: u8 = 1 + @as(u8, @intCast(self.nextRand() % 2));
                                    const pod_commodity = cargoCommodityForFaction(ship.faction, self.nextRand());
                                    _ = self.floating_cargo.spawnBurst(ship.flight.position, pod_commodity, pod_count, &cargo_rng);
                                    if (ship.faction.toRadarFaction() == .hostile or ship.mission_target) {
                                        summary.hostiles_destroyed +|= 1;
                                        summary.bounties_earned +|= ship.bounty;
                                    }
                                    summary.last_kill_name = ship.ship_name;
                                    var buf: [48]u8 = undefined;
                                    if (ship.bounty > 0) {
                                        summary.setStatus(std.fmt.bufPrint(&buf, "{s} DESTROYED (+{d} CR)", .{ ship.ship_name, ship.bounty }) catch "TARGET DESTROYED!");
                                    } else {
                                        summary.setStatus(std.fmt.bufPrint(&buf, "{s} DESTROYED!", .{ship.ship_name}) catch "TARGET DESTROYED!");
                                    }
                                    sslot.* = null;
                                    self.ship_count -= 1;
                                    if (self.selected_target == si) {
                                        _ = self.targetNearestHostile(player_flight.position);
                                    }
                                }
                                break;
                            }
                        }
                    }
                    if (hit_ship != null) {
                        pslot.* = null;
                        self.projectile_count -= 1;
                        continue;
                    }
                } else {
                    // Enemy projectile checking hit against player
                    if (cp.proj.position.sub(player_flight.position).length() <= 24.0) {
                        const facing = damage_mod.determineFacing(
                            cp.proj.position,
                            player_flight.position,
                            player_flight.yaw,
                        );
                        const armor_before = player_health.getArmor(facing);
                        _ = player_health.applyDamage(facing, @floatFromInt(cp.proj.damage));
                        self.shield_regen_timer = SHIELD_REGEN_DELAY;
                        summary.player_hit = true;
                        if (player_health.getArmor(facing) < armor_before) {
                            summary.player_armor_hit = true;
                        }
                        if (player_health.isDestroyed()) {
                            summary.player_destroyed = true;
                            _ = self.explosions.spawn(player_flight.position, .death);
                        }
                        pslot.* = null;
                        self.projectile_count -= 1;
                        continue;
                    }
                }

                // Check projectile impact against destructible asteroids & proximity mines
                for (&self.hazards) |*hslot| {
                    if (hslot.*) |*haz| {
                        if (cp.proj.position.sub(haz.position).length() <= haz.radius) {
                            haz.hp -= @intCast(cp.proj.damage);
                            _ = self.explosions.spawn(cp.proj.position, .small);
                            if (cp.from_player) summary.enemy_hit = true;
                            if (haz.hp <= 0) {
                                _ = self.explosions.spawn(haz.position, .medium);
                                var debris_rng = std.Random.DefaultPrng.init(self.nextRand());
                                _ = self.debris.spawnBurst(haz.position, 6, explosions_mod.default_debris_type, &debris_rng);
                                if (haz.kind == .asteroid) {
                                    // Shattering metallic asteroids can yield salvageable Iron/Tungsten/Gold ore
                                    if ((self.nextRand() % 3) == 0) {
                                        const ore_ids = [_]u8{ 2, 3, 5 }; // Iron, Tungsten, Gold/Ore
                                        const ore_id = ore_ids[self.nextRand() % ore_ids.len];
                                        var cargo_rng = std.Random.DefaultPrng.init(self.nextRand());
                                        _ = self.floating_cargo.spawnBurst(haz.position, ore_id, 1, &cargo_rng);
                                    }
                                    if (cp.from_player and summary.status_len == 0) {
                                        summary.setStatus("ASTEROID SHATTERED!");
                                    }
                                } else {
                                    if (cp.from_player and summary.status_len == 0) {
                                        summary.setStatus("MINE DESTROYED!");
                                    }
                                }
                                hslot.* = null;
                                self.hazard_count -= 1;
                            }
                            pslot.* = null;
                            self.projectile_count -= 1;
                            break;
                        }
                    }
                }
            }
        }

        // 4b. Advance space hazards (drifting asteroids + proximity mine triggers)
        for (&self.hazards) |*hslot| {
            if (hslot.*) |*haz| {
                haz.position = haz.position.add(haz.velocity.scale(dt));
                haz.phase += dt * 3.0;
                if (haz.collision_cooldown > 0.0) {
                    haz.collision_cooldown = @max(0.0, haz.collision_cooldown - dt);
                }

                if (self.autopilot_evading) continue;

                const delta = haz.position.sub(player_flight.position);
                const dist = delta.length();
                if (haz.kind == .mine and dist <= MINE_TRIGGER_RADIUS) {
                    const facing = damage_mod.determineFacing(
                        haz.position,
                        player_flight.position,
                        player_flight.yaw,
                    );
                    const armor_before = player_health.getArmor(facing);
                    _ = player_health.applyDamage(facing, 32.0);
                    self.shield_regen_timer = SHIELD_REGEN_DELAY;
                    summary.player_hit = true;
                    if (player_health.getArmor(facing) < armor_before) {
                        summary.player_armor_hit = true;
                    }
                    if (player_health.isDestroyed()) {
                        summary.player_destroyed = true;
                        _ = self.explosions.spawn(player_flight.position, .death);
                    }
                    _ = self.explosions.spawn(haz.position, .big);
                    var debris_rng = std.Random.DefaultPrng.init(self.nextRand());
                    _ = self.debris.spawnBurst(haz.position, 8, explosions_mod.default_debris_type, &debris_rng);
                    summary.setStatus("PROXIMITY MINE!");
                    hslot.* = null;
                    self.hazard_count -= 1;
                } else if (haz.kind == .asteroid and dist <= haz.radius + 16.0 and haz.collision_cooldown <= 0.0) {
                    const facing = damage_mod.determineFacing(
                        haz.position,
                        player_flight.position,
                        player_flight.yaw,
                    );
                    const armor_before = player_health.getArmor(facing);
                    _ = player_health.applyDamage(facing, 22.0);
                    self.shield_regen_timer = SHIELD_REGEN_DELAY;
                    summary.player_hit = true;
                    if (player_health.getArmor(facing) < armor_before) {
                        summary.player_armor_hit = true;
                    }
                    if (player_health.isDestroyed()) {
                        summary.player_destroyed = true;
                        _ = self.explosions.spawn(player_flight.position, .death);
                    }
                    // Nudge asteroid outward so the ship cannot get trapped inside it
                    const push_dir = if (dist > 0.1) delta.scale(1.0 / dist) else Vec3{ .x = 0, .y = 0, .z = 1 };
                    haz.position = player_flight.position.add(push_dir.scale(haz.radius + 20.0));
                    haz.collision_cooldown = 0.75;
                    _ = self.explosions.spawn(haz.position, .small);
                    summary.setStatus("ASTEROID IMPACT!");
                }
            }
        }

        // 5. Advance explosions, debris, floating cargo pods, and Tractor Beam pull/scoop
        self.explosions.update(dt);
        self.debris.update(dt);
        self.floating_cargo.update(dt);
        const pulled = self.tractor.applyPull(player_flight.position, &self.floating_cargo, dt);
        summary.tractor_pulling = pulled > 0;
        self.collectNearbyCargo(player_flight.position, &summary);

        return summary;
    }

    fn collectNearbyCargo(self: *CombatEngine, ship_pos: Vec3, summary: *FrameSummary) void {
        if (!self.tractor.installed or !self.tractor.active) return;
        var remaining = self.cargo_free_space;
        for (&self.floating_cargo.items) |*slot| {
            const item = slot.* orelse continue;
            if (ship_pos.sub(item.position).length() > tractor_cargo.PICKUP_RADIUS) continue;
            if (remaining < item.quantity) {
                summary.cargo_hold_full_blocked = true;
                continue;
            }
            if (summary.collected_cargo_count < summary.collected_cargo.len) {
                summary.collected_cargo[summary.collected_cargo_count] = .{
                    .commodity_id = item.commodity_id,
                    .quantity = item.quantity,
                };
                summary.collected_cargo_count += 1;
                remaining -= item.quantity;
                slot.* = null;
                self.floating_cargo.active_count -= 1;
            }
        }
    }
};

fn cargoCommodityForFaction(faction: SpawnFaction, seed: u32) tractor_cargo.CommodityId {
    const pirate_loot = [_]u8{ 0, 2, 7, 14 }; // Grain, Iron, Plastics, Brilliance/Contraband
    const merchant_loot = [_]u8{ 0, 1, 3, 6 }; // Grain, Food, Tungsten, Tech
    const retro_loot = [_]u8{ 0, 1, 2 }; // Grain, Food, Iron
    const mil_loot = [_]u8{ 2, 3, 6, 8 }; // Iron, Tungsten, Tech, Medical
    return switch (faction) {
        .pirate => pirate_loot[seed % pirate_loot.len],
        .merchant => merchant_loot[seed % merchant_loot.len],
        .retro => retro_loot[seed % retro_loot.len],
        .kilrathi, .confed, .militia => mil_loot[seed % mil_loot.len],
    };
}

fn steerMissile(proj: *weapons_mod.Projectile, target_pos: Vec3, dt: f32) void {
    const to_t = target_pos.sub(proj.position);
    const dist = to_t.length();
    if (dist < 0.01) return;
    const speed = proj.velocity.length();
    if (speed < 0.01) return;

    const desired = to_t.scale(1.0 / dist);
    const cur = proj.velocity.scale(1.0 / speed);
    const turn_rate: f32 = switch (proj.tracking) {
        .heat_seeking => 2.5,
        .image_recognition => 3.5,
        .friend_or_foe => 3.0,
        .torpedo => 1.2,
        else => 0.0,
    };
    if (turn_rate <= 0.0) return;
    const t = @min(turn_rate * dt, 1.0);
    const dir = (Vec3{
        .x = cur.x + (desired.x - cur.x) * t,
        .y = cur.y + (desired.y - cur.y) * t,
        .z = cur.z + (desired.z - cur.z) * t,
    }).normalize();
    proj.velocity = dir.scale(speed);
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

// ── Tests ────────────────────────────────────────────────────────────

test "WeaponLoadout.fromSave reads installed guns, missiles, and engine capacitor boosts" {
    var save = save_game.SaveGameData{};
    save.equipment_ids[0] = 0x04; // Particle Cannon
    save.equipment_ids[1] = 0x05; // Tachyon Cannon
    save.equipment_ids[2] = 0x0C; // HS Missile
    save.equipment_ids[3] = 0x0D; // IR Missile
    save.equipment_ids[4] = 0x3E; // Engine Upgrade 3
    save.equipment_count = 5;

    const lo = WeaponLoadout.fromSave(&save, null);
    try std.testing.expectEqual(@as(usize, 2), lo.gun_count);
    try std.testing.expectEqualStrings("Particle", lo.guns[0].name);
    try std.testing.expectEqualStrings("Tachyon", lo.guns[1].name);
    try std.testing.expectEqual(@as(usize, 2), lo.missile_count);
    try std.testing.expect(lo.max_energy > 100.0);
}

test "CombatEngine player fires guns and destroys hostile pirate for bounty" {
    var ce = CombatEngine.init();
    var pflight = FlightState.init(flight_physics.ship_stats.centurion);
    var phealth = ShipHealth.init(damage_mod.ship_health_specs.centurion);

    // Give player twin Plasma Guns (0x07) so kill happens rapidly
    var save = save_game.SaveGameData{};
    save.equipment_ids[0] = 0x07;
    save.equipment_ids[1] = 0x07;
    save.equipment_ids[2] = 0x0C; // 1 HS Missile
    save.equipment_count = 3;
    ce.loadout = WeaponLoadout.fromSave(&save, null);

    // Spawn pirate directly ahead along +Z
    const enemy_idx = ce.spawnShip(.pirate, .{ .x = 0, .y = 0, .z = 220.0 }, .{ .x = 0, .y = 0, .z = 220.0 }, true).?;
    ce.selected_target = enemy_idx;
    try std.testing.expect(ce.hasHostileNear(pflight.position));

    // Launch missile + hold guns until pirate explodes
    var total_kills: u8 = 0;
    var total_bounty: i32 = 0;
    var fired_missile: ?u8 = null;
    var step: usize = 0;
    while (step < 240 and total_kills == 0) : (step += 1) {
        const res = ce.update(&pflight, &phealth, true, step == 0, 1.0 / 60.0);
        total_kills +|= res.hostiles_destroyed;
        total_bounty +|= res.bounties_earned;
        if (res.fired_missile_id) |mid| fired_missile = mid;
    }

    try std.testing.expectEqual(@as(?u8, 0x0C), fired_missile);
    try std.testing.expectEqual(@as(usize, 0), ce.loadout.missile_count);
    try std.testing.expectEqual(@as(u8, 1), total_kills);
    try std.testing.expectEqual(@as(i32, 350), total_bounty);
    try std.testing.expectEqual(@as(usize, 0), ce.ship_count);
    try std.testing.expect(ce.explosions.count() > 0);
}

test "CombatEngine hostile pirate damages player shields and armor on correct facing" {
    var ce = CombatEngine.init();
    const pflight = FlightState.init(flight_physics.ship_stats.tarsus);
    var phealth = ShipHealth.init(damage_mod.ship_health_specs.tarsus);
    const initial_front_shield = phealth.shield[0];

    // Spawn enemy projectile heading straight into player's nose (+Z -> 0)
    _ = ce.spawnProjectile(.{
        .proj = .{
            .position = .{ .x = 0, .y = 0, .z = 20.0 },
            .velocity = .{ .x = 0, .y = 0, .z = -400.0 },
            .lifetime = 1.0,
            .damage = 25,
            .is_missile = false,
            .tracking = .dumbfire,
            .target_index = null,
        },
        .from_player = false,
        .color = .red,
    });

    const res = ce.update(&pflight, &phealth, false, false, 1.0 / 60.0);
    try std.testing.expect(res.player_hit);
    try std.testing.expect(phealth.shield[0] < initial_front_shield);
}

test "CombatEngine turret firing charges only active turret barrels and keeps off-boresight bolts on crosshair" {
    var ce = CombatEngine.init();
    var pflight = FlightState.init(flight_physics.ship_stats.centurion);
    pflight.velocity = .{ .x = 0.0, .y = 0.0, .z = 300.0 }; // Full forward cruise

    // Equip 4 identical Laser guns (energy_cost = 6.0 each -> 12.0 for twin turret, 24.0 for 4-gun forward)
    var save = save_game.SaveGameData{};
    save.equipment_ids[0] = 0x00;
    save.equipment_ids[1] = 0x00;
    save.equipment_ids[2] = 0x00;
    save.equipment_ids[3] = 0x00;
    save.equipment_count = 4;
    ce.loadout = WeaponLoadout.fromSave(&save, null);
    try std.testing.expectEqual(@as(usize, 4), ce.loadout.gun_count);
    const single_cost = ce.loadout.guns[0].energy_cost;

    // 1. Full mode in turret with energy for 2 barrels (< 4 barrels) must fire 2 bolts and spend 2*cost
    ce.turret_aim_dir = .{ .x = 1.0, .y = 0.0, .z = 0.0 }; // 90-degree beam shot
    ce.gun_fire_mode = .full;
    ce.loadout.energy = single_cost * 2.5;
    try std.testing.expect(ce.firePlayerGuns(&pflight));
    try std.testing.expectEqual(@as(usize, 2), ce.projectile_count);
    try std.testing.expectApproxEqAbs(single_cost * 0.5, ce.loadout.energy, 1e-4);

    // Every turret bolt must travel strictly along turret_aim_dir (unaffected by ship's +Z velocity)
    for (ce.projectiles) |slot| {
        const cp = slot orelse continue;
        const dir = cp.proj.velocity.normalize();
        try std.testing.expect(dir.dot(ce.turret_aim_dir.?) > 0.9999);
        try std.testing.expectApproxEqAbs(ce.loadout.guns[0].speed, cp.proj.velocity.length(), 1e-3);
    }

    // 2. Alternating mode in turret fires 1 barrel, spends 1*cost, and toggles between turret barrels 0 and 1
    ce.projectiles = @splat(null);
    ce.projectile_count = 0;
    ce.loadout.gun_cooldown = 0.0;
    ce.loadout.energy = single_cost * 1.5;
    ce.gun_fire_mode = .alternating;
    ce.next_alt_gun = 0;
    ce.turret_aim_dir = .{ .x = 0.0, .y = 0.0, .z = -1.0 }; // Direct aft rear-turret shot
    try std.testing.expect(ce.firePlayerGuns(&pflight));
    try std.testing.expectEqual(@as(usize, 1), ce.projectile_count);
    try std.testing.expectApproxEqAbs(single_cost * 0.5, ce.loadout.energy, 1e-4);
    try std.testing.expectEqual(@as(usize, 1), ce.next_alt_gun);
    for (ce.projectiles) |slot| {
        const cp = slot orelse continue;
        const dir = cp.proj.velocity.normalize();
        try std.testing.expect(dir.dot(ce.turret_aim_dir.?) > 0.9999);
        try std.testing.expectApproxEqAbs(ce.loadout.guns[0].speed, cp.proj.velocity.length(), 1e-3);
    }
}

test "CombatEngine asteroid fields and proximity mines: safe spawning, shooting, impact, and detonation" {
    var ce = CombatEngine.init();
    var pflight = FlightState.init(flight_physics.ship_stats.tarsus);
    var phealth = ShipHealth.init(damage_mod.ship_health_specs.tarsus);

    // 1. Spawning hazards at a nav_beacon creates asteroids & mines all outside the 240-unit player safe corridor
    const center = Vec3{ .x = 0, .y = 0, .z = 320.0 };
    ce.spawnHazardsForNav(center, pflight.position, .nav_beacon, 0, 58, 12345);
    try std.testing.expect(ce.hazard_count >= 6);
    var seen_asteroid = false;
    var seen_mine = false;
    for (ce.hazards) |slot| {
        const h = slot orelse continue;
        try std.testing.expect(h.position.sub(pflight.position).length() >= 239.0);
        if (h.kind == .asteroid) seen_asteroid = true;
        if (h.kind == .mine) seen_mine = true;
    }
    try std.testing.expect(seen_asteroid);
    try std.testing.expect(seen_mine);

    // Jump points and agricultural planets spawn clear orbital space (0 hazards)
    ce.spawnHazardsForNav(center, pflight.position, .jump_point, 0, 58, 12345);
    try std.testing.expectEqual(@as(usize, 0), ce.hazard_count);
    ce.spawnHazardsForNav(center, pflight.position, .base, 4, 58, 12345);
    try std.testing.expectEqual(@as(usize, 0), ce.hazard_count);

    // 2. Shooting a destructible asteroid shatters it with explosion + status
    _ = ce.spawnHazard(.{
        .kind = .asteroid,
        .position = .{ .x = 0, .y = 0, .z = 120.0 },
        .velocity = Vec3.zero,
        .radius = 24.0,
        .hp = 15,
        .variant = 0,
    });
    _ = ce.spawnProjectile(.{
        .proj = .{
            .position = .{ .x = 0, .y = 0, .z = 100.0 },
            .velocity = .{ .x = 0, .y = 0, .z = 500.0 },
            .lifetime = 1.0,
            .damage = 25,
            .is_missile = false,
            .tracking = .dumbfire,
            .target_index = null,
        },
        .from_player = true,
        .color = .green,
    });
    const res_shoot = ce.update(&pflight, &phealth, false, false, 1.0 / 60.0);
    try std.testing.expectEqual(@as(usize, 0), ce.hazard_count);
    try std.testing.expectEqualStrings("ASTEROID SHATTERED!", res_shoot.statusSlice());
    try std.testing.expect(ce.explosions.count() > 0);

    // 3. Flying into an asteroid damages player shields & nudges asteroid away (skipped while autopilot_evading)
    const sh_before_impact = phealth.shield[0];
    const roid_idx = ce.spawnHazard(.{
        .kind = .asteroid,
        .position = .{ .x = 0, .y = 0, .z = 25.0 },
        .velocity = Vec3.zero,
        .radius = 24.0,
        .hp = 30,
    }).?;
    ce.autopilot_evading = true;
    const res_ap = ce.update(&pflight, &phealth, false, false, 1.0 / 60.0);
    try std.testing.expect(!res_ap.player_hit);
    try std.testing.expectApproxEqAbs(sh_before_impact, phealth.shield[0], 1e-4);

    ce.autopilot_evading = false;
    const res_impact = ce.update(&pflight, &phealth, false, false, 1.0 / 60.0);
    try std.testing.expect(res_impact.player_hit);
    try std.testing.expect(phealth.shield[0] < sh_before_impact);
    try std.testing.expectEqualStrings("ASTEROID IMPACT!", res_impact.statusSlice());
    try std.testing.expect(ce.hazards[roid_idx].?.position.z > 40.0);

    // 4. Proximity mine detonates when player enters MINE_TRIGGER_RADIUS
    ce.clearEntities();
    const sh_before_mine = phealth.shield[0];
    _ = ce.spawnHazard(.{
        .kind = .mine,
        .position = .{ .x = 0, .y = 0, .z = 40.0 },
        .velocity = Vec3.zero,
        .radius = 16.0,
        .hp = 12,
    });
    const res_mine = ce.update(&pflight, &phealth, false, false, 1.0 / 60.0);
    try std.testing.expect(res_mine.player_hit);
    try std.testing.expectEqual(@as(usize, 0), ce.hazard_count);
    try std.testing.expect(phealth.shield[0] < sh_before_mine);
    try std.testing.expectEqualStrings("PROXIMITY MINE!", res_mine.statusSlice());
}

//! Quine 4000 computer terminal UI for Wing Commander: Privateer.
//! Renders the new-game registration screen where the player enters
//! their name and callsign. Uses the pre-rendered LOADSAVE.SHP sprite 0
//! (the Quine 4000 PDA device) as background with PCMAIN palette, then
//! overlays registration text on the green screen area.

const std = @import("std");
const framebuffer_mod = @import("../render/framebuffer.zig");
const text_mod = @import("../render/text.zig");
const sprite_mod = @import("../formats/sprite.zig");

/// TRE path for the Quine 4000 device sprite.
pub const LOADSAVE_SHP = "LOADSAVE.SHP";

/// TRE path for the Quine 4000 LCD font (mixed-case olive-green anti-aliased glyphs).
pub const PCFONT_SHP = "PCFONT.SHP";

/// Sprite index within LOADSAVE.SHP for the Quine 4000 background.
pub const QUINE_SPRITE_IDX: usize = 0;

/// Color palette index for fallback clear when LOADSAVE.SHP is absent.
const C = struct {
    const black: u8 = 0;
};

/// Text layout on the green LCD screen (x=20..180, y=16..167) of LOADSAVE.SHP.
/// Matches the original DOS Quine 4000 registration screen (PCSTRING.IFF + PCFONT.SHP).
const T = struct {
    const x: u16 = 30;
    const input_x: u16 = 35;
    const header_y: u16 = 36;
    const header_line: u16 = 8;
    const name_label_y: u16 = 62;
    const name_input_y: u16 = 75;
    const callsign_label_y: u16 = 88;
    const callsign_input_y: u16 = 101;
    const cell_w: u16 = 7;
};

/// PWR button hitbox on LOADSAVE.SHP (320x200 coordinates) to cancel registration.
pub const PWR_BUTTON = struct {
    pub const x1: i16 = 224;
    pub const y1: i16 = 168;
    pub const x2: i16 = 262;
    pub const y2: i16 = 186;

    pub fn contains(px: i16, py: i16) bool {
        return px >= x1 and px <= x2 and py >= y1 and py <= y2;
    }
};

/// Maximum character lengths for input fields.
pub const MAX_NAME_LEN: usize = 16;
pub const MAX_CALLSIGN_LEN: usize = 12;

/// Input phase of the registration flow.
pub const Phase = enum {
    enter_name,
    enter_callsign,
    done,
};

/// Result of handling a key press.
pub const Result = enum {
    continue_input,
    cancelled,
    completed,
};

/// Quine 4000 terminal state.
pub const QuineTerminal = struct {
    phase: Phase,
    name_buf: [MAX_NAME_LEN]u8,
    name_len: usize,
    callsign_buf: [MAX_CALLSIGN_LEN]u8,
    callsign_len: usize,
    cursor_counter: u32,

    /// Create a new Quine terminal in the name entry phase.
    pub fn init() QuineTerminal {
        return .{
            .phase = .enter_name,
            .name_buf = @splat(0),
            .name_len = 0,
            .callsign_buf = @splat(0),
            .callsign_len = 0,
            .cursor_counter = 0,
        };
    }

    /// Get the entered name as a slice.
    pub fn getName(self: *const QuineTerminal) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    /// Get the entered callsign as a slice.
    pub fn getCallsign(self: *const QuineTerminal) []const u8 {
        return self.callsign_buf[0..self.callsign_len];
    }

    /// Handle a mouse click in 320x200 framebuffer coordinates.
    /// Allows clicking PWR to cancel, clicking the Name/Callsign fields on the LCD,
    /// or clicking the D-pad Up/Down arrows to switch fields.
    pub fn handleClick(self: *QuineTerminal, px: i16, py: i16) Result {
        if (PWR_BUTTON.contains(px, py)) return .cancelled;

        // LCD Name region or D-pad Up arrow → focus Name field
        const in_name_field = px >= 20 and px <= 180 and py >= 58 and py <= 84;
        const in_dpad_up = px >= 252 and px <= 274 and py >= 120 and py <= 141;
        if (in_name_field or in_dpad_up) {
            self.phase = .enter_name;
            self.cursor_counter = 0;
            return .continue_input;
        }

        // LCD Callsign region or D-pad Down arrow → focus Callsign field
        const in_callsign_field = px >= 20 and px <= 180 and py >= 85 and py <= 125;
        const in_dpad_down = px >= 252 and px <= 274 and py >= 144 and py <= 165;
        if (in_callsign_field or in_dpad_down) {
            self.phase = .enter_callsign;
            self.cursor_counter = 0;
            return .continue_input;
        }

        return .continue_input;
    }

    /// Handle a key press. Returns the result of the input action.
    /// key: SDL keycode, key_mod: SDL modifier flags.
    pub fn handleKeyPress(self: *QuineTerminal, key: u32, key_mod: u16) Result {
        const c = @import("../sdl.zig").raw;

        if (key == c.SDLK_ESCAPE) return .cancelled;

        const is_enter = key == c.SDLK_RETURN or key == c.SDLK_KP_ENTER or key == c.SDLK_RETURN2;

        // Tab / Up / Down allow switching between Name and Callsign fields at any time
        if (key == c.SDLK_TAB) {
            self.phase = if (self.phase == .enter_name) .enter_callsign else .enter_name;
            self.cursor_counter = 0;
            return .continue_input;
        }
        if (key == c.SDLK_DOWN and self.phase == .enter_name) {
            self.phase = .enter_callsign;
            self.cursor_counter = 0;
            return .continue_input;
        }
        if (key == c.SDLK_UP and self.phase == .enter_callsign) {
            self.phase = .enter_name;
            self.cursor_counter = 0;
            return .continue_input;
        }

        switch (self.phase) {
            .enter_name => {
                if (is_enter) {
                    if (self.name_len == 0) return .continue_input;
                    self.phase = .enter_callsign;
                    self.cursor_counter = 0;
                    return .continue_input;
                }
                if (key == c.SDLK_BACKSPACE) {
                    if (self.name_len > 0) self.name_len -= 1;
                    self.cursor_counter = 0;
                    return .continue_input;
                }
                if (charFromKey(key, key_mod)) |ch| {
                    if (self.name_len < MAX_NAME_LEN) {
                        self.name_buf[self.name_len] = ch;
                        self.name_len += 1;
                        self.cursor_counter = 0;
                    }
                }
                return .continue_input;
            },
            .enter_callsign => {
                if (is_enter) {
                    if (self.callsign_len == 0) return .continue_input;
                    if (self.name_len == 0) {
                        self.phase = .enter_name;
                        self.cursor_counter = 0;
                        return .continue_input;
                    }
                    self.phase = .done;
                    return .completed;
                }
                if (key == c.SDLK_BACKSPACE) {
                    if (self.callsign_len > 0) {
                        self.callsign_len -= 1;
                    } else {
                        self.phase = .enter_name;
                    }
                    self.cursor_counter = 0;
                    return .continue_input;
                }
                if (charFromKey(key, key_mod)) |ch| {
                    if (self.callsign_len < MAX_CALLSIGN_LEN) {
                        self.callsign_buf[self.callsign_len] = ch;
                        self.callsign_len += 1;
                        self.cursor_counter = 0;
                    }
                }
                return .continue_input;
            },
            .done => return .completed,
        }
    }

    /// Render the Quine 4000 terminal.
    /// bg: optional LOADSAVE.SHP sprite 0 (the PDA device).
    /// font: optional font for text rendering (null in unit tests).
    pub fn render(self: *QuineTerminal, fb: *framebuffer_mod.Framebuffer, bg: ?sprite_mod.Sprite, font: ?*const text_mod.Font) void {
        self.cursor_counter +%= 1;

        // Blit the pre-rendered PDA device background
        if (bg) |spr| {
            fb.blitSpriteOpaque(spr, 0, 0);
        } else {
            fb.clear(C.black);
        }

        // Overlay registration text on the green LCD screen using PCFONT.SHP's
        // native 3-shade olive LCD palette colors (color_override = null).
        if (font) |f| {
            _ = f.drawTextMonospace(fb, T.x, T.header_y, "Please register your", T.cell_w, null);
            _ = f.drawTextMonospace(fb, T.x, T.header_y + T.header_line, "   new Quine 4000", T.cell_w, null);

            _ = f.drawTextMonospace(fb, T.x, T.name_label_y, "Enter Name:", T.cell_w, null);
            _ = f.drawTextMonospace(fb, T.input_x, T.name_input_y, self.getName(), T.cell_w, null);

            _ = f.drawTextMonospace(fb, T.x, T.callsign_label_y, "Enter Callsign:", T.cell_w, null);
            _ = f.drawTextMonospace(fb, T.input_x, T.callsign_input_y, self.getCallsign(), T.cell_w, null);

            const show_cursor = (self.cursor_counter / 24 % 2) == 0;
            if (show_cursor) {
                switch (self.phase) {
                    .enter_name => {
                        const cx = T.input_x + @as(u16, @intCast(self.name_len)) * T.cell_w;
                        _ = f.drawTextMonospace(fb, cx, T.name_input_y, "_", T.cell_w, null);
                    },
                    .enter_callsign => {
                        const cx = T.input_x + @as(u16, @intCast(self.callsign_len)) * T.cell_w;
                        _ = f.drawTextMonospace(fb, cx, T.callsign_input_y, "_", T.cell_w, null);
                    },
                    .done => {},
                }
            }
        }
    }
};

/// Convert an SDL keycode + modifier to an ASCII character supported by PCFONT.SHP.
fn charFromKey(key: u32, key_mod: u16) ?u8 {
    const c = @import("../sdl.zig").raw;
    const shift = (key_mod & c.SDL_KMOD_SHIFT) != 0;
    const caps = (key_mod & c.SDL_KMOD_CAPS) != 0;
    if (key >= c.SDLK_A and key <= c.SDLK_Z) {
        const base: u8 = @intCast(key - c.SDLK_A);
        const upper = shift != caps;
        return if (upper) 'A' + base else 'a' + base;
    }
    if (key >= c.SDLK_0 and key <= c.SDLK_9) {
        if (!shift) return @intCast(key - c.SDLK_0 + '0');
        return null;
    }
    if (key == c.SDLK_SPACE) return ' ';
    if (key == c.SDLK_MINUS) return if (shift) '_' else '-';
    if (key == c.SDLK_APOSTROPHE and !shift) return '\'';
    if (key == c.SDLK_PERIOD and !shift) return '.';
    return null;
}

// --- Tests ---

test "QuineTerminal init starts in enter_name phase" {
    const qt = QuineTerminal.init();
    try std.testing.expectEqual(Phase.enter_name, qt.phase);
    try std.testing.expectEqual(@as(usize, 0), qt.name_len);
    try std.testing.expectEqual(@as(usize, 0), qt.callsign_len);
}

test "charFromKey returns lowercase letters without shift" {
    const c = @import("../sdl.zig").raw;
    try std.testing.expectEqual(@as(?u8, 'a'), charFromKey(c.SDLK_A, 0));
    try std.testing.expectEqual(@as(?u8, 'z'), charFromKey(c.SDLK_Z, 0));
}

test "charFromKey returns uppercase letters with shift" {
    const c = @import("../sdl.zig").raw;
    try std.testing.expectEqual(@as(?u8, 'A'), charFromKey(c.SDLK_A, c.SDL_KMOD_SHIFT));
    try std.testing.expectEqual(@as(?u8, 'Z'), charFromKey(c.SDLK_Z, c.SDL_KMOD_SHIFT));
}

test "charFromKey returns digits" {
    const c = @import("../sdl.zig").raw;
    try std.testing.expectEqual(@as(?u8, '0'), charFromKey(c.SDLK_0, 0));
    try std.testing.expectEqual(@as(?u8, '9'), charFromKey(c.SDLK_9, 0));
}

test "charFromKey returns space" {
    const c = @import("../sdl.zig").raw;
    try std.testing.expectEqual(@as(?u8, ' '), charFromKey(c.SDLK_SPACE, 0));
}

test "charFromKey returns null for non-printable" {
    const c = @import("../sdl.zig").raw;
    try std.testing.expectEqual(@as(?u8, null), charFromKey(c.SDLK_ESCAPE, 0));
    try std.testing.expectEqual(@as(?u8, null), charFromKey(c.SDLK_RETURN, 0));
}

test "handleKeyPress appends characters in name phase" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_J, c.SDL_KMOD_SHIFT);
    _ = qt.handleKeyPress(c.SDLK_O, 0);
    _ = qt.handleKeyPress(c.SDLK_E, 0);
    try std.testing.expectEqualStrings("Joe", qt.getName());
    try std.testing.expectEqual(Phase.enter_name, qt.phase);
}

test "handleKeyPress backspace deletes in name phase" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    _ = qt.handleKeyPress(c.SDLK_B, 0);
    try std.testing.expectEqualStrings("ab", qt.getName());
    _ = qt.handleKeyPress(c.SDLK_BACKSPACE, 0);
    try std.testing.expectEqualStrings("a", qt.getName());
}

test "handleKeyPress backspace on empty name does nothing" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    const result = qt.handleKeyPress(c.SDLK_BACKSPACE, 0);
    try std.testing.expectEqual(Result.continue_input, result);
    try std.testing.expectEqual(@as(usize, 0), qt.name_len);
}

test "handleKeyPress enter with empty name stays in name phase" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    const result = qt.handleKeyPress(c.SDLK_RETURN, 0);
    try std.testing.expectEqual(Result.continue_input, result);
    try std.testing.expectEqual(Phase.enter_name, qt.phase);
}

test "handleKeyPress enter advances from name to callsign phase" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    const result = qt.handleKeyPress(c.SDLK_RETURN, 0);
    try std.testing.expectEqual(Result.continue_input, result);
    try std.testing.expectEqual(Phase.enter_callsign, qt.phase);
}

test "handleKeyPress enter with callsign completes registration" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    _ = qt.handleKeyPress(c.SDLK_RETURN, 0);
    _ = qt.handleKeyPress(c.SDLK_B, 0);
    const result = qt.handleKeyPress(c.SDLK_RETURN, 0);
    try std.testing.expectEqual(Result.completed, result);
    try std.testing.expectEqual(Phase.done, qt.phase);
}

test "handleKeyPress escape cancels" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    const result = qt.handleKeyPress(c.SDLK_ESCAPE, 0);
    try std.testing.expectEqual(Result.cancelled, result);
}

test "handleKeyPress escape cancels from callsign phase" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    _ = qt.handleKeyPress(c.SDLK_RETURN, 0);
    const result = qt.handleKeyPress(c.SDLK_ESCAPE, 0);
    try std.testing.expectEqual(Result.cancelled, result);
}

test "handleKeyPress enforces max name length" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    for (0..MAX_NAME_LEN + 5) |_| {
        _ = qt.handleKeyPress(c.SDLK_A, 0);
    }
    try std.testing.expectEqual(MAX_NAME_LEN, qt.name_len);
}

test "handleKeyPress enforces max callsign length" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    _ = qt.handleKeyPress(c.SDLK_RETURN, 0);
    for (0..MAX_CALLSIGN_LEN + 5) |_| {
        _ = qt.handleKeyPress(c.SDLK_B, 0);
    }
    try std.testing.expectEqual(MAX_CALLSIGN_LEN, qt.callsign_len);
}

test "full registration flow" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, c.SDL_KMOD_SHIFT);
    _ = qt.handleKeyPress(c.SDLK_C, 0);
    _ = qt.handleKeyPress(c.SDLK_E, 0);
    try std.testing.expectEqualStrings("Ace", qt.getName());
    _ = qt.handleKeyPress(c.SDLK_RETURN, 0);
    try std.testing.expectEqual(Phase.enter_callsign, qt.phase);
    _ = qt.handleKeyPress(c.SDLK_M, c.SDL_KMOD_SHIFT);
    _ = qt.handleKeyPress(c.SDLK_A, 0);
    _ = qt.handleKeyPress(c.SDLK_V, 0);
    _ = qt.handleKeyPress(c.SDLK_E, 0);
    _ = qt.handleKeyPress(c.SDLK_R, 0);
    _ = qt.handleKeyPress(c.SDLK_I, 0);
    _ = qt.handleKeyPress(c.SDLK_C, 0);
    _ = qt.handleKeyPress(c.SDLK_K, 0);
    try std.testing.expectEqualStrings("Maverick", qt.getCallsign());
    const result = qt.handleKeyPress(c.SDLK_RETURN, 0);
    try std.testing.expectEqual(Result.completed, result);
    try std.testing.expectEqual(Phase.done, qt.phase);
}

test "render without sprite clears to black" {
    var qt = QuineTerminal.init();
    var fb = framebuffer_mod.Framebuffer.create();
    qt.render(&fb, null, null);
    // Without a background sprite, framebuffer should be cleared to black
    try std.testing.expectEqual(C.black, fb.getPixel(0, 0));
    try std.testing.expectEqual(C.black, fb.getPixel(160, 100));
}

test "handleKeyPress backspace on empty callsign returns to enter_name" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    _ = qt.handleKeyPress(c.SDLK_A, c.SDL_KMOD_SHIFT);
    _ = qt.handleKeyPress(c.SDLK_RETURN, 0);
    try std.testing.expectEqual(Phase.enter_callsign, qt.phase);

    _ = qt.handleKeyPress(c.SDLK_BACKSPACE, 0);
    try std.testing.expectEqual(Phase.enter_name, qt.phase);
    try std.testing.expectEqualStrings("A", qt.getName());
}

test "charFromKey accepts punctuation supported by PCFONT" {
    const c = @import("../sdl.zig").raw;
    try std.testing.expectEqual(@as(?u8, '-'), charFromKey(c.SDLK_MINUS, 0));
    try std.testing.expectEqual(@as(?u8, '_'), charFromKey(c.SDLK_MINUS, c.SDL_KMOD_SHIFT));
    try std.testing.expectEqual(@as(?u8, '\''), charFromKey(c.SDLK_APOSTROPHE, 0));
    try std.testing.expectEqual(@as(?u8, '.'), charFromKey(c.SDLK_PERIOD, 0));
}

test "PWR_BUTTON hitbox contains PWR region and rejects LCD area" {
    try std.testing.expect(PWR_BUTTON.contains(242, 177));
    try std.testing.expect(!PWR_BUTTON.contains(100, 100));
}

test "Tab, Down, Up, and mouse clicks switch between name and callsign fields" {
    const c = @import("../sdl.zig").raw;
    var qt = QuineTerminal.init();
    try std.testing.expectEqual(Phase.enter_name, qt.phase);

    // Tab switches to callsign even before typing
    _ = qt.handleKeyPress(c.SDLK_TAB, 0);
    try std.testing.expectEqual(Phase.enter_callsign, qt.phase);

    // Up returns to name
    _ = qt.handleKeyPress(c.SDLK_UP, 0);
    try std.testing.expectEqual(Phase.enter_name, qt.phase);

    // Down moves to callsign
    _ = qt.handleKeyPress(c.SDLK_DOWN, 0);
    try std.testing.expectEqual(Phase.enter_callsign, qt.phase);

    // Clicking Name LCD area focuses name
    try std.testing.expectEqual(Result.continue_input, qt.handleClick(60, 70));
    try std.testing.expectEqual(Phase.enter_name, qt.phase);

    // Clicking Callsign LCD area focuses callsign
    try std.testing.expectEqual(Result.continue_input, qt.handleClick(60, 95));
    try std.testing.expectEqual(Phase.enter_callsign, qt.phase);

    // Clicking PWR cancels
    try std.testing.expectEqual(Result.cancelled, qt.handleClick(242, 177));
}

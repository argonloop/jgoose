// Colours and moving shape of the status line, selected by /ui presets or legacy config.
namespace theme;
import std;

let COLORS = ["gold", "lavender", "sky", "mint", "peach", "mist"];
let COLORS_ABOUT = ["Gold and blue, the default", "Calm and neutral purple", "Cool blue, like a classic developer tool",
                    "Fresh and light green", "Warm, close to orange", "Almost grey, colour only when something needs you"];
let SHAPES = ["square", "breathing", "arc", "moon", "filling", "pulse", "ring", "rattle-pulse", "waverows", "helix"];
let SHAPES_ABOUT = ["A bar slides round a small square, the default", "One dot fades in and out", "A thin arc runs round",
                    "A half-filled circle turns", "The circle fills, then empties", "A dot grows and shrinks", "A gap runs round a ring",
                    "A ring spreads from the centre", "A wave rolls across", "Two strands twist"];

// What a colour is for: columns of RGB.
let SPINNER: i64 = 0;
let STEP:    i64 = 1;
let FILE:    i64 = 2;
let DONE:    i64 = 3;
let FAILED:  i64 = 4;
let ASKS:    i64 = 5;
let ROLES:   i64 = 6;
let RGB = [0xf5cf9f, 0xa9c7f7, 0xa9c7f7, 0xb5e3c0, 0xf6b3bd, 0xf5dda4,
           0xcdb8f5, 0xcdb8f5, 0xa9c7f7, 0xb5e3c0, 0xf6b3bd, 0xf5dda4,
           0xa8d3f5, 0xa8d3f5, 0xb9c3f7, 0xb4e4cf, 0xf5b5b5, 0xf3e0a6,
           0xabe3cc, 0xabe3cc, 0xa6d8ea, 0xc3e8a8, 0xf7b8b0, 0xf4dfa0,
           0xf9c9ab, 0xf9c9ab, 0xf4b8cf, 0xbfe2b8, 0xf2a3a3, 0xf6e0a0,
           0xcfd3de, 0xcfd3de, 0xcfd3de, 0xb9dcc3, 0xf0b4b8, 0xeedcae];

let BRAILLE = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
let ARC = ["◜", "◝", "◞", "◟"];
let MOON = ["◐", "◓", "◑", "◒"];
let FILLING = ["○", "◔", "◑", "◕", "●", "◕", "◑", "◔"];
let PULSE = ["·", "•", "●", "•"];
let RING = ["⣾", "⣽", "⣻", "⢿", "⡿", "⣟", "⣯", "⣷"];
let BREATH = [100, 90, 75, 55, 40, 30, 40, 55, 75, 90];   // brightness of the breathing dot, percent
// Status line loaders of the workspaces, 3 or 4 columns wide. Frames and intervals from https://github.com/vyfor/rattles (MIT or Apache-2.0).
let RATTLE_PULSE = ["⠀⠶⠀", "⠰⣿⠆", "⢾⣉⡷", "⣏⠀⣹", "⡁⠀⢈"];
let WAVEROWS = ["⠖⠉⠉⠑", "⡠⠖⠉⠉", "⣠⡠⠖⠉", "⣄⣠⡠⠖", "⠢⣄⣠⡠", "⠙⠢⣄⣠", "⠉⠙⠢⣄", "⠊⠉⠙⠢",
                "⠜⠊⠉⠙", "⡤⠜⠊⠉", "⣀⡤⠜⠊", "⢤⣀⡤⠜", "⠣⢤⣀⡤", "⠑⠣⢤⣀", "⠉⠑⠣⢤", "⠋⠉⠑⠣"];
let HELIX = ["⢌⣉⢎⣉", "⣉⡱⣉⡱", "⣉⢎⣉⢎", "⡱⣉⡱⣉", "⢎⣉⢎⣉", "⣉⡱⣉⡱", "⣉⢎⣉⢎", "⡱⣉⡱⣉",
             "⢎⣉⢎⣉", "⣉⡱⣉⡱", "⣉⢎⣉⢎", "⡱⣉⡱⣉", "⢎⣉⢎⣉", "⣉⡱⣉⡱", "⣉⢎⣉⢎", "⡱⣉⡱⣉"];

var color:     i64  = 0;
var shape:     i64  = 0;
var truecolor: bool = false;

fn index_color(name: const u8[:]) -> i64 { for i in 0..COLORS.len { if COLORS[i] == name { return i; } } return -1; }
fn index_shape(name: const u8[:]) -> i64 { for i in 0..SHAPES.len { if SHAPES[i] == name { return i; } } return -1; }

// 24-bit colour, or the nearest shade of the 6 x 6 x 6 colour cube.
fn level(v: i64) -> i64 { return if v < 48 { 0 } else if v < 115 { 1 } else { (v - 35) / 40 }; }
fn fg(out: u8[>..]&, r: i64, g: i64, b: i64) {
    if truecolor { out.append(str("\x1b[38;2;", r, ";", g, ";", b, "m")); }
    else { out.append(str("\x1b[38;5;", 16 + 36 * level(r) + 6 * level(g) + level(b), "m")); }
}
// ---------- tokens ----------
// Colours by meaning, for the whole chat window. A workspace only changes the accent; the status colours stay the same.
// Every token has its RGB value and the 256-colour index used without 24-bit colour: first the dark set, then the light one.
let SURFACE:        i64 = 0;    // window background
let RAISED:         i64 = 1;    // header
let INPUT:          i64 = 2;    // inside of the composer
let SELECTION:      i64 = 3;    // selected row, always together with a marker
let TEXT:           i64 = 4;
let MUTED:          i64 = 5;    // secondary text
let BORDER:         i64 = 6;    // rules, box edges, free cells of a meter
let ACCENT_FOCUS:   i64 = 7;
let ACCENT_MINIMAL: i64 = 8;
let ACCENT_SWARM:   i64 = 9;
let INFO:           i64 = 10;
let SUCCESS:        i64 = 11;
let WARNING:        i64 = 12;
let ERROR:          i64 = 13;
let CODE:           i64 = 14;
// The card behind a reply and its markdown, after dpi-tui, the terminal client of Durable Pi.
let REPLY:        i64 = 15;     // background
let REPLY_TEXT:   i64 = 16;
let REPLY_ACCENT: i64 = 17;     // headings, list marks
let REPLY_CODE:   i64 = 18;     // inline code
let REPLY_MUTED:  i64 = 19;     // fences, quotes, rules, link targets
let REPLY_LINK:   i64 = 20;
// Backgrounds of the other rows in the chat, one per type. Like REPLY they are faint: close to the window background.
// The 256 colours have no faint dark tints, only greys, so there some types share a shade.
let ROW_USER:     i64 = 21;     // blue
let ROW_THINK:    i64 = 22;     // violet
let ROW_TOOL:     i64 = 23;     // gold
let ROW_OUTPUT:   i64 = 24;     // grey
let ROW_INFO:     i64 = 25;     // cyan
let ROW_ERROR:    i64 = 26;     // red
let TOKENS:       i64 = 27;
let TOKEN_RGB = [0x1f1d1a, 0x2b2824, 0x25231f, 0x3a3328, 0xd8d0c4, 0xaaa093, 0x7e7568, 0x62ded1, 0xcfd3de, 0xcdb8f5,
                 0x95bcff, 0x83dba8, 0xefc27c, 0xff929a, 0xffaf87,
                 0x1f2a20, 0xf2eeee, 0xff8997, 0xc9a87c, 0xb39c86, 0x8ec5ff,
                 0x212733, 0x28232f, 0x2d2917, 0x262626, 0x1a2a30, 0x35211f,
                 0xfafaf8, 0xeef0f3, 0xf4f5f7, 0xd0ece8, 0x1f242c, 0x525b69, 0x76808c, 0x00625c, 0x3d4450, 0x6b3fa0,
                 0x1950aa, 0x0f622d, 0x7d4800, 0xaa1928, 0x873714,
                 0xeff7f0, 0x1f242c, 0xa61e3c, 0x7a4a00, 0x6b5847, 0x1950aa,
                 0xe9f0fb, 0xf3eefa, 0xfaf4e2, 0xf1f2f3, 0xe8f5f7, 0xfceceb];
let TOKEN_256 = [234, 236, 235, 237, 252, 247, 243, 80, 252, 183,
                 111, 115, 222, 210, 216,
                 235, 255, 211, 180, 144, 117,
                 236, 234, 236, 235, 234, 237,
                 231, 255, 255, 254, 235, 240, 244, 23, 238, 55,
                 25, 22, 94, 124, 88,
                 194, 235, 125, 94, 240, 25,
                 189, 225, 230, 255, 195, 224];
var light:      bool = false; // use the light set
var chosen:     bool = false;   // the user picked light or dark (config.json or /ui): the terminal does not decide
var term_light: bool = false;   // the terminal said its background is light

// Reads the terminal's answer to "which background colour?" (OSC 11): "11;rgb:RRRR/GGGG/BBBB", 1 to 4 hex digits each.
// Returns 1 for a light background, 0 for a dark one, -1 when it is another message.
fn background(reply: const u8[:]) -> i32 {
    let k = find(reply, "rgb");
    guard starts_with(reply, "11;") && k == 3 else { return -1; }
    let colon = find(reply, ":");
    guard colon > 0 else { return -1; }
    var sum = 0; var n = 0; var ok = true;
    each_split(reply[colon + 1..], '/') {
        var v: i64 = 0; var top: i64 = 1;
        for c in it {
            let d: i64 = if c >= '0' && c <= '9' { (c - '0') as i64 } else if c >= 'a' && c <= 'f' { (c - 'a') as i64 + 10 } else if c >= 'A' && c <= 'F' { (c - 'A') as i64 + 10 } else { -1 };
            if d < 0 { ok = false; }
            v = v * 16 + d; top *= 16;
        }
        if it.len == 0 || it.len > 4 { ok = false; }
        else if n < 3 { sum += v * 255 / (top - 1) * (if n == 0 { 299 } else if n == 1 { 587 } else { 114 }); }
        n++;
    };
    guard ok && n >= 3 else { return -1; }
    return if sum / 1000 > 127 { 1 } else { 0 };
}

// Appends the escape that selects a token, as the text colour or as the background.
// In the dark set the window and the composer take the terminal's own background, as in jcode.
fn token(id: i64, out: u8[>..]&, back: bool = false) {
    if back && !light && (id == SURFACE || id == INPUT) { out.append("\x1b[49m"); return; }
    let i = if light { id + TOKENS } else { id };
    if truecolor {
        let v = TOKEN_RGB[i];
        out.append(str(if back { "\x1b[48;2;" } else { "\x1b[38;2;" }, v / 65536, ";", v / 256 % 256, ";", v % 256, "m"));
    } else { out.append(str(if back { "\x1b[48;5;" } else { "\x1b[38;5;" }, TOKEN_256[i], "m")); }
}

// The colour of a role, faded towards a dark background when bright is below 100.
// The light set has no pastel palettes: there every role takes its token, faded towards the light background.
fn paint(role: i64, out: u8[>..]&, bright: i64 = 100) {
    if light {
        let id = if role == FILE { INFO } else if role == DONE { SUCCESS } else if role == FAILED { ERROR } else if role == ASKS { WARNING }
                 else if COLORS[color] == "lavender" { ACCENT_SWARM } else if COLORS[color] == "mist" { ACCENT_MINIMAL } else { ACCENT_FOCUS };
        if bright >= 100 { token(id, out); return; }
        let c = TOKEN_RGB[id + TOKENS]; let s = TOKEN_RGB[SURFACE + TOKENS];
        let m = 100 - bright;
        fg(out, (c / 65536 * bright + s / 65536 * m) / 100, (c / 256 % 256 * bright + s / 256 % 256 * m) / 100, (c % 256 * bright + s % 256 * m) / 100);
        return;
    }
    let v = RGB[color * ROLES + role];
    let r = v / 65536; let g = v / 256 % 256; let b = v % 256;
    let s = TOKEN_RGB[SURFACE]; let d = 100 - bright;
    fg(out, (r * bright + s / 65536 * d) / 100, (g * bright + s / 256 % 256 * d) / 100, (b * bright + s % 256 * d) / 100);
}

// The one-column spinner at time t, coloured. The square has no one-column form, so braille dots stand in for it.
// The wide loaders have none either: arc, breathing and ring stand in for rattle-pulse, waverows and helix.
fn spin(t: f64, out: u8[>..]&) {
    let ms = (t * 1000.0) as i64;
    if shape == 1 || shape == 8 { paint(SPINNER, out, BREATH[ms / 110 % BREATH.len]); out.append("●"); return; }
    paint(SPINNER, out);
    out.append(if shape == 2 || shape == 7 { ARC[ms / 130 % ARC.len] }
               else if shape == 3 { MOON[ms / 160 % MOON.len] }
               else if shape == 4 { FILLING[ms / 170 % FILLING.len] }
               else if shape == 5 { PULSE[ms / 200 % PULSE.len] }
               else if shape == 6 || shape == 9 { RING[ms / 90 % RING.len] }
               else { BRAILLE[ms / 100 % BRAILLE.len] });
}

// The status line loader at time t, coloured, and its width in columns. Shapes without a wide form use the one-column spinner.
fn loader_cols() -> i64 { return if shape == 7 { 3 } else if shape == 8 || shape == 9 { 4 } else { 1 }; }
fn loader(t: f64, out: u8[>..]&) {
    if loader_cols() == 1 { spin(t, out); return; }
    let ms = (t * 1000.0) as i64;
    paint(SPINNER, out);
    out.append(if shape == 7 { RATTLE_PULSE[ms / 180 % RATTLE_PULSE.len] }
               else if shape == 8 { WAVEROWS[ms / 90 % WAVEROWS.len] }
               else { HELIX[ms / 80 % HELIX.len] });
}

// Applies legacy theme words: a colour, a shape, both, or "default". Changes nothing and returns false on an unknown word.
fn choose(words: const u8[:]) -> bool {
    var c = color; var s = shape; var ok = true;
    each_split(words, ' ') {
        guard it.len > 0;
        if it == "default" { c = 0; s = 0; }
        else if index_color(it) >= 0 { c = index_color(it); }
        else if index_shape(it) >= 0 { s = index_shape(it); }
        else { ok = false; }
    };
    if ok { color = c; shape = s; }
    return ok;
}

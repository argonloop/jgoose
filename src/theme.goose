// Colours and moving shape of the status line, chosen with /themes. Saved in config.json as "theme" and "spinner".
namespace theme;
import std;

let COLORS = ["gold", "lavender", "sky", "mint", "peach", "mist"];
let COLORS_ABOUT = ["Gold and blue, the default", "Calm and neutral purple", "Cool blue, like a classic developer tool",
                    "Fresh and light green", "Warm, close to orange", "Almost grey, colour only when something needs you"];
let SHAPES = ["square", "breathing", "arc", "moon", "filling", "pulse", "ring"];
let SHAPES_ABOUT = ["A bar slides round a small square, the default", "One dot fades in and out", "A thin arc runs round",
                    "A half-filled circle turns", "The circle fills, then empties", "A dot grows and shrinks", "A gap runs round a ring"];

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
// The colour of a role, faded towards a dark background when bright is below 100.
fn paint(role: i64, out: u8[>..]&, bright: i64 = 100) {
    let v = RGB[color * ROLES + role];
    let r = v / 65536; let g = v / 256 % 256; let b = v % 256;
    let d = 100 - bright;
    fg(out, (r * bright + 30 * d) / 100, (g * bright + 29 * d) / 100, (b * bright + 38 * d) / 100);
}

// The one-column spinner at time t, coloured. The square has no one-column form, so braille dots stand in for it.
fn spin(t: f64, out: u8[>..]&) {
    let ms = (t * 1000.0) as i64;
    if shape == 1 { paint(SPINNER, out, BREATH[ms / 110 % BREATH.len]); out.append("●"); return; }
    paint(SPINNER, out);
    out.append(if shape == 2 { ARC[ms / 130 % ARC.len] }
               else if shape == 3 { MOON[ms / 160 % MOON.len] }
               else if shape == 4 { FILLING[ms / 170 % FILLING.len] }
               else if shape == 5 { PULSE[ms / 200 % PULSE.len] }
               else if shape == 6 { RING[ms / 90 % RING.len] }
               else { BRAILLE[ms / 100 % BRAILLE.len] });
}

// Applies "/themes" words: a colour, a shape, both, or "default". Changes nothing and returns false on an unknown word.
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

// Picker rows, "name\tabout\n" each.
fn color_rows(out: u8[>..]&) { for i in 0..COLORS.len { if i > 0 { out.push('\n'); } out.append(str(COLORS[i], "\t", COLORS_ABOUT[i])); } }
fn shape_rows(out: u8[>..]&) { for i in 0..SHAPES.len { if i > 0 { out.push('\n'); } out.append(str(SHAPES[i], "\t", SHAPES_ABOUT[i])); } }

// Plain list with the current choice marked.
fn show(out: u8[>..]&) {
    out.append("colors:");
    for i in 0..COLORS.len { out.append(str("\n  ", if i == color { "* " } else { "  " }, COLORS[i], " - ", COLORS_ABOUT[i])); }
    out.append("\nmoving shapes:");
    for i in 0..SHAPES.len { out.append(str("\n  ", if i == shape { "* " } else { "  " }, SHAPES[i], " - ", SHAPES_ABOUT[i])); }
    out.append("\nswitch with /themes <color> <shape>, for example /themes lavender breathing");
}

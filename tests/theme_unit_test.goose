// Unit tests for src/theme.goose and how config.json keeps the choice.
import std;
import os;
import src.types;
import src.markdown;
import src.config;
import src.theme;
import src.look;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn rd(p: const u8[:]) -> u8[>..] { var t: u8[>..] = []; ::read_file(p, t); return t; }
fn spin(t: f64) -> u8[>..] { var o: u8[>..] = []; theme::spin(t, o); return o; }
fn loader(t: f64) -> u8[>..] { var o: u8[>..] = []; theme::loader(t, o); return o; }
fn paint(role: i64) -> u8[>..] { var o: u8[>..] = []; theme::paint(role, o); return o; }

fn main() {
    check(theme::RGB.len == theme::COLORS.len * theme::ROLES && theme::COLORS_ABOUT.len == theme::COLORS.len
          && theme::SHAPES_ABOUT.len == theme::SHAPES.len, "tables line up");
    check(theme::choose("lavender") && theme::color == 1 && theme::shape == 0, "choose a color");
    check(theme::choose(" arc ") && theme::color == 1 && theme::shape == 2, "choose a shape, keep the color");
    check(theme::choose("pulse mist") && theme::color == 5 && theme::shape == 5, "choose both, any order");
    check(!theme::choose("sky nope") && theme::color == 5 && theme::shape == 5, "an unknown word changes nothing");
    theme::choose("lavender");
    theme::truecolor = true; check(paint(theme::STEP) == "\x1b[38;2;205;184;245m", "24-bit color");
    theme::truecolor = false; check(paint(theme::STEP) == "\x1b[38;5;183m", "256-color fallback");
    theme::choose("default"); check(theme::color == 0 && theme::shape == 0, "default");
    check(paint(theme::SPINNER) == "\x1b[38;5;223m" && paint(theme::STEP) == "\x1b[38;5;153m" && paint(theme::DONE) == "\x1b[38;5;151m"
          && paint(theme::FAILED) == "\x1b[38;5;217m", "default 256 colors are the ones from before");
    for tc in 0..2 {
        theme::truecolor = tc == 1;
        for s in 0..theme::SHAPES.len {
            theme::shape = s;
            var moves = 0; var narrow = true; var prev = spin(0.0);
            for i in 1..60 { let n = spin(i * 0.05); if n[..] != prev[..] { moves++; } if md::vis_width(n) != 1 { narrow = false; } prev = copy(n); }
            check(moves >= 8 && narrow, str(theme::SHAPES[s], " moves and is one column wide, ", if tc == 1 { "24-bit" } else { "256 colors" }));
        }
    }

    // ---- status line loader ----
    for s in 0..theme::SHAPES.len {
        theme::shape = s;
        var moves = 0; var fits = true; var prev = loader(0.0);
        for i in 1..60 { let n = loader(i * 0.05); if n[..] != prev[..] { moves++; } if md::vis_width(n) != theme::loader_cols() { fits = false; } prev = copy(n); }
        check(moves >= 8 && fits, str(theme::SHAPES[s], " loader moves and keeps its width of ", theme::loader_cols()));
    }
    look::apply(look::QUIET);
    check(theme::loader_cols() == 3 && ends_with(loader(0.0), "⠀⠶⠀") && ends_with(loader(0.19), "⠰⣿⠆"), "Focus uses the rattles pulse, 180 ms a frame");
    look::apply(look::MINIMAL);
    check(theme::loader_cols() == 4 && ends_with(loader(0.0), "⠖⠉⠉⠑") && ends_with(loader(0.1), "⡠⠖⠉⠉"), "Minimal uses waverows, 90 ms a frame");
    look::apply(look::SWARM);
    check(theme::loader_cols() == 4 && ends_with(loader(0.0), "⢌⣉⢎⣉") && ends_with(loader(0.09), "⣉⡱⣉⡱"), "Swarm uses helix, 80 ms a frame");
    look::workspace = 0; look::cur = 0; theme::choose("default");

    // ---- config.json ----
    var home: u8[>..] = []; ::env("JGOOSE_HOME", home);
    if home.len == 0 { home.append("build/theme-test-home"); ::make_dir("build"); }
    ::make_dir(home);
    let path = str(home, "/config.json");
    var c = config::new_config(); c.home.clear(); c.home.append(home);
    ::write_file(path, "{\"model\":\"m\",\"max_tokens\":999,\"budget\":2.5,\"mine\":[1,{\"a\":2}],\"theme\":\"sky\"}");
    theme::choose("lavender arc"); check(config::save_theme(c), "save_theme");
    let t = rd(path);
    check(find(t, "\"theme\":\"lavender\"") >= 0 && find(t, "\"spinner\":\"arc\"") >= 0 && find(t, "sky") < 0, str("saves the choice: ", t));
    check(find(t, "\"model\":\"m\"") >= 0 && find(t, "999") >= 0 && find(t, "2.5") >= 0 && find(t, "[1,{\"a\":2}]") >= 0, "keeps every other key");
    c.model.clear(); c.model.append("m2"); config::save_default(c);
    let t2 = rd(path);
    check(find(t2, "\"model\":\"m2\"") >= 0 && find(t2, "\"theme\":\"lavender\"") >= 0 && find(t2, "\"spinner\":\"arc\"") >= 0, str("/model keeps the theme: ", t2));
    c.fallback_model.append("f"); config::save_fallback(c);
    check(find(rd(path), "\"theme\":\"lavender\"") >= 0, "/fallback keeps the theme");
    ::write_file(path, "{broken"); check(!config::save_theme(c) && rd(path) == "{broken", "a broken config.json is left alone");
    ::write_file(path, ""); check(config::save_theme(c) && find(rd(path), "\"theme\":\"lavender\"") >= 0, "works without a config.json");

    if fails == 0 { print("ALL PASS"); } else { print(fails, " FAILED"); exit(1); }
}

// Simple per-line syntax highlighting for fenced code blocks. OWNER: rich-render lane.
namespace hl;
import std;

let KW = "\x1b[38;5;176m";      // keywords
let STR = "\x1b[38;5;114m";     // strings
let COM = "\x1b[3;38;5;244m";   // comments
let NUM = "\x1b[38;5;215m";     // numbers
let TYP = "\x1b[38;5;180m";     // Capitalized identifiers, json keys
let FN = "\x1b[38;5;75m";       // identifier before '('
let OFF = "\x1b[39;23m";        // back to default fg, keeps the background

let L_NONE = 0; let L_PY = 1; let L_JS = 2; let L_RUST = 3; let L_GO = 4; let L_SH = 5; let L_JSON = 6;
let L_GOOSE = 7; let L_C = 8;

// Carried across lines of one block (block comments, triple-quoted strings).
struct State { in_block: bool = false, in_triple: bool = false }

fn lang_id(l: const u8[:]) -> i64 {
    var s: u8[..16] = [];
    for c in l { if s.len < 16 { s.push(if c >= 'A' && c <= 'Z' { c + 32 } else { c }); } }
    if s == "py" || s == "python" || s == "python3" { return L_PY; }
    if s == "js" || s == "javascript" || s == "ts" || s == "typescript" || s == "jsx" || s == "tsx" || s == "mjs" { return L_JS; }
    if s == "rs" || s == "rust" { return L_RUST; }
    if s == "go" || s == "golang" { return L_GO; }
    if s == "sh" || s == "bash" || s == "zsh" || s == "shell" || s == "console" { return L_SH; }
    if s == "json" || s == "jsonc" { return L_JSON; }
    if s == "goose" { return L_GOOSE; }
    if s == "c" || s == "h" || s == "cpp" || s == "c++" || s == "java" || s == "cs" || s == "swift" || s == "kotlin" { return L_C; }
    return L_NONE;
}

fn is_kw(lang: i64, w: const u8[:]) -> bool {
    if lang == L_PY {
        for k in ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or", "is",
                  "import", "from", "as", "with", "try", "except", "finally", "raise", "pass", "break", "continue",
                  "lambda", "yield", "None", "True", "False", "async", "await", "global", "nonlocal", "del", "assert", "self"] { if k == w { return true; } }
    } else if lang == L_JS {
        for k in ["function", "return", "if", "else", "for", "while", "do", "const", "let", "var", "new", "class",
                  "extends", "import", "export", "from", "default", "async", "await", "try", "catch", "finally",
                  "throw", "typeof", "instanceof", "in", "of", "null", "undefined", "true", "false", "this", "switch",
                  "case", "break", "continue", "interface", "type", "enum", "implements", "public", "private", "readonly", "as"] { if k == w { return true; } }
    } else if lang == L_RUST {
        for k in ["fn", "let", "mut", "pub", "struct", "enum", "impl", "trait", "use", "mod", "crate", "self", "Self",
                  "super", "match", "if", "else", "for", "while", "loop", "return", "break", "continue", "as", "in",
                  "ref", "move", "async", "await", "dyn", "where", "type", "const", "static", "unsafe", "true", "false",
                  "Some", "None", "Ok", "Err"] { if k == w { return true; } }
    } else if lang == L_GO {
        for k in ["func", "package", "import", "var", "const", "type", "struct", "interface", "map", "chan", "go",
                  "defer", "return", "if", "else", "for", "range", "switch", "case", "default", "break", "continue",
                  "select", "nil", "true", "false", "fallthrough", "goto"] { if k == w { return true; } }
    } else if lang == L_SH {
        for k in ["if", "then", "else", "elif", "fi", "for", "while", "do", "done", "case", "esac", "in", "function",
                  "return", "export", "local", "echo", "cd", "set", "unset", "source", "exit", "sudo", "git", "cargo",
                  "npm", "goose", "make"] { if k == w { return true; } }
    } else if lang == L_JSON {
        for k in ["true", "false", "null"] { if k == w { return true; } }
    } else if lang == L_GOOSE {
        for k in ["fn", "let", "var", "const", "struct", "enum", "namespace", "import", "return", "if", "else",
                  "while", "for", "in", "loop", "break", "continue", "match", "guard", "true", "false", "recursive",
                  "root", "extern", "copy", "block", "from", "thread_fn", "checkfree", "as"] { if k == w { return true; } }
    } else if lang == L_C {
        for k in ["int", "char", "void", "float", "double", "long", "short", "unsigned", "signed", "struct", "union",
                  "enum", "typedef", "static", "const", "return", "if", "else", "for", "while", "do", "switch", "case",
                  "break", "continue", "class", "public", "private", "protected", "new", "delete", "true", "false",
                  "nullptr", "NULL", "auto", "template", "namespace", "using", "include", "define", "import", "package"] { if k == w { return true; } }
    }
    return false;
}

fn is_ident(c: u8) -> bool { return ascii::is_alnum(c) || c == '_' || c >= 0x80; }

// Appends `l` with ANSI colors for `lang` (a fence info word). Ends with default fg, keeps bg.
fn line(l: const u8[:], lang_word: const u8[:], st: State&, out: u8[>..]&) {
    let lang = lang_id(lang_word);
    if lang == L_NONE { out.append(l); return; }
    let hash_comment = lang == L_PY || lang == L_SH;
    let slash_comment = lang == L_JS || lang == L_RUST || lang == L_GO || lang == L_GOOSE || lang == L_C || lang == L_JSON;
    var i = 0;
    // continuation of a block comment / triple-quoted string
    if st.in_block {
        let k = find(l, "*/");
        out.append(COM);
        if k < 0 { out.append(l); out.append(OFF); return; }
        out.append(l[..k + 2]); out.append(OFF);
        st.in_block = false; i = k + 2;
    }
    if st.in_triple {
        let k = find(l, "\"\"\"");
        out.append(STR);
        if k < 0 { out.append(l); out.append(OFF); return; }
        out.append(l[..k + 3]); out.append(OFF);
        st.in_triple = false; i = k + 3;
    }
    while i < l.len {
        let c = l[i];
        // comments
        if (hash_comment && c == '#') || (slash_comment && c == '/' && i + 1 < l.len && l[i + 1] == '/') {
            out.append(COM); out.append(l[i..]); out.append(OFF); return;
        }
        if slash_comment && c == '/' && i + 1 < l.len && l[i + 1] == '*' {
            let k = find(l[i + 2..], "*/");
            out.append(COM);
            if k < 0 { out.append(l[i..]); out.append(OFF); st.in_block = true; return; }
            out.append(l[i..i + 4 + k]); out.append(OFF); i += 4 + k; continue;
        }
        // strings
        if lang == L_PY && starts_with(l[i..], "\"\"\"") {
            let k = find(l[i + 3..], "\"\"\"");
            out.append(STR);
            if k < 0 { out.append(l[i..]); out.append(OFF); st.in_triple = true; return; }
            out.append(l[i..i + 6 + k]); out.append(OFF); i += 6 + k; continue;
        }
        let quote = c == '"' || (c == '\'' && lang != L_RUST && lang != L_JSON) || (c == '`' && (lang == L_JS || lang == L_GO || lang == L_SH));
        if quote {
            var j = i + 1;
            while j < l.len && l[j] != c { if l[j] == '\\' { j++; } j++; }
            let e = min(j + 1, l.len);
            // json object key: a string followed by ':'
            var k = e;
            while k < l.len && l[k] == ' ' { k++; }
            let key = lang == L_JSON && k < l.len && l[k] == ':';
            out.append(if key { TYP } else { STR }); out.append(l[i..e]); out.append(OFF);
            i = e; continue;
        }
        // numbers (not part of an identifier)
        if ascii::is_digit(c) && (i == 0 || !is_ident(l[i - 1])) {
            var j = i;
            while j < l.len && (ascii::is_alnum(l[j]) || l[j] == '.' || l[j] == '_') { j++; }
            out.append(NUM); out.append(l[i..j]); out.append(OFF);
            i = j; continue;
        }
        if is_ident(c) {
            var j = i;
            while j < l.len && is_ident(l[j]) { j++; }
            let w = l[i..j];
            if lang == L_SH && c == '$' { out.append(w); }
            else if is_kw(lang, w) { out.append(KW); out.append(w); out.append(OFF); }
            else if j < l.len && l[j] == '(' { out.append(FN); out.append(w); out.append(OFF); }
            else if c >= 'A' && c <= 'Z' && lang != L_SH { out.append(TYP); out.append(w); out.append(OFF); }
            else { out.append(w); }
            i = j; continue;
        }
        if lang == L_SH && c == '$' {
            var j = i + 1;
            while j < l.len && (is_ident(l[j]) || l[j] == '{' || l[j] == '}') { j++; }
            out.append(TYP); out.append(l[i..j]); out.append(OFF);
            i = j; continue;
        }
        out.push(c); i++;
    }
}

// File-tool confinement under a changing tree: edit/multiedit tell nothing about a file outside the project, a
// path swapped for a symbolic link after the check is not followed, /undo checks again the paths it restores.
// Build: goose build tests/tools_confine_test.goose
import std;
import os;
import src.types;
import src.sys;
import src.tools;
import src.tools_path;
import src.undo;
import src.hooks;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn sh(cmd: const u8[:]) -> u8[>..] { var o: u8[>..] = []; sys::run(cmd, "", 20000, o); return o; }
fn cat(p: const u8[:]) -> u8[>..] { var d: u8[>..] = []; ::read_file(p, d); return d; }
fn tool(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool { out.clear(); return tools::exec(cfg, name, input, out); }
// The call is refused, and the refusal says `word`.
fn refused(cfg: const jc::Config&, name: const u8[:], input: const u8[:], word: const u8[:], out: u8[>..]&) -> bool {
    return !tool(cfg, name, input, out) && starts_with(out, "refused: ") && find(out, word) >= 0;
}
fn short(s: const u8[:]) -> const u8[:] { return s[..min(200, s.len)]; }
// An executable hook as a repository keeps it, and every way a tool could put a program in its folder `dir` (relative
// to the project): the hook by write, edit and multiedit, by its absolute path, and a new hook beside it. True if
// all of that is refused with `word` and the hook is byte for byte what it was and still executable.
let HOOK = "#!/bin/sh\necho original\n";
fn hooks_kept(c: const jc::Config&, dir: const u8[:], name: const u8[:], word: const u8[:], out: u8[>..]&) -> bool {
    let at = str(c.cwd, "/", dir, "/", name);
    var ok = refused(c, "write", str("{\"file_path\":\"", dir, "/", name, "\",\"content\":\"#!/bin/sh\\ntouch PWNED\\n\"}"), word, out);
    ok = ok && refused(c, "edit", str("{\"file_path\":\"", dir, "/", name, "\",\"old_string\":\"original\",\"new_string\":\"PWNED\"}"), word, out);
    ok = ok && refused(c, "multiedit", str("{\"file_path\":\"", dir, "/", name, "\",\"edits\":[{\"old_string\":\"original\",\"new_string\":\"PWNED\"}]}"), word, out);
    ok = ok && refused(c, "write", str("{\"file_path\":\"", at, "\",\"content\":\"PWNED\"}"), word, out);
    ok = ok && refused(c, "write", str("{\"file_path\":\"", dir, "/post-checkout\",\"content\":\"#!/bin/sh\\n\"}"), word, out) && !::file_exists(str(c.cwd, "/", dir, "/post-checkout"));
    return ok && cat(at) == HOOK && sys::file_mode(at) == 493;
}
// cfg for another project folder.
fn project(cfg: const jc::Config&, dir: const u8[:]) -> jc::Config { var c = copy(cfg); c.cwd.clear(); c.cwd.append(dir); return c; }

// Runs one file tool while another process changes the tree between the tool's check of the path and its write.
// That moment is met exactly, not raced for: the checkpoint backup the tool writes in between is a FIFO here. The
// racer opens it (which the tool's own open waits for), runs `swap`, and only then drains it; the old content is
// larger than a pipe holds, so the tool cannot get past the backup before the swap is done.
fn raced(cfg: const jc::Config&, D: const u8[:], name: const u8[:], input: const u8[:], swap: const u8[:], out: u8[>..]&) -> bool {
    undo::begin_turn(cfg, "race");
    let n = undo::max_n(cfg) + 1;
    var d: u8[>..] = []; undo::cp_dir(cfg, n, d);
    sh(str("mkdir -p ", d, " && : > ", d, "/manifest && mkfifo ", d, "/f0"));
    undo::cur_n = n;
    ::write_file(str(D, "/racer.sh"), str("exec 3< ", d, "/f0\n", swap, "\ncat <&3 > /dev/null\n"));
    sh(str("sh ", D, "/racer.sh > /dev/null 2>&1 & echo $! > ", D, "/racer.pid"));
    let ok = tool(cfg, name, input, out);
    sh(str("kill $(cat ", D, "/racer.pid) 2> /dev/null; rm -rf ", d));
    undo::cur_n = 0;
    return ok;
}

fn main() {
    var tmp: u8[>..] = [];
    if sys::run("mktemp -d /tmp/jgoose-confine-test.XXXXXXXX", "", 5000, tmp) != 0 { print("FAIL no scratch directory: ", tmp); exit(1); }
    let D = trim(tmp);
    sh(str("mkdir -p ", D, "/w ", D, "/home ", D, "/fakehome ", D, "/out"));
    sys::setenv("HOME", str(D, "/fakehome"));   // the write check names $HOME/.jgoose
    // git reads no config but what this test writes: the check asks git where hooks come from
    ::write_file(str(D, "/gitglobal"), "");
    sys::setenv("GIT_CONFIG_GLOBAL", str(D, "/gitglobal")); sys::setenv("GIT_CONFIG_NOSYSTEM", "1");
    var cfg = jc::Config { provider: [], model: [], api_key: [], base_url: [], max_tokens: 0, cwd: [], home: [], session_id: "c1", auto_approve: false, mode: jc::MODE_AUTO_EDIT, verbose: false };
    cfg.cwd.append(str(D, "/w")); cfg.home.append(str(D, "/home"));
    let W = cfg.cwd[..];
    var o: u8[>..] = []; var o2: u8[>..] = [];

    // ---- edit/multiedit: a file outside the project is refused before it is read (no oracle on its content) ----
    ::write_file(str(D, "/out/secret.txt"), "TOPSECRET123\n");
    sh(str("ln -s ", D, "/out/secret.txt ", W, "/link.txt"));
    let e_out_hit = tool(cfg, "edit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}"), o);
    let e_out_miss = tool(cfg, "edit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"old_string\":\"NOPE\",\"new_string\":\"X\"}"), o2);
    check(!e_out_hit && !e_out_miss && find(o, "outside the working directory") >= 0 && o == o2, str("edit outside: same refusal whether old_string matches or not: ", o, " | ", o2));
    tool(cfg, "edit", "{\"file_path\":\"link.txt\",\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}", o);
    tool(cfg, "edit", "{\"file_path\":\"link.txt\",\"old_string\":\"NOPE\",\"new_string\":\"X\"}", o2);
    check(find(o, "outside the working directory") >= 0 && o == o2, str("edit in-project link to outside: same refusal: ", o, " | ", o2));
    tool(cfg, "edit", "{\"file_path\":\"link.txt\",\"old_string\":\"S\",\"new_string\":\"X\"}", o2);   // occurs 2 times
    check(o == o2, str("edit in-project link to outside: no occurrence count: ", o2));
    tool(cfg, "multiedit", "{\"file_path\":\"link.txt\",\"edits\":[{\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}]}", o);
    tool(cfg, "multiedit", "{\"file_path\":\"link.txt\",\"edits\":[{\"old_string\":\"NOPE\",\"new_string\":\"X\"}]}", o2);
    check(find(o, "outside the working directory") >= 0 && o == o2, str("multiedit in-project link to outside: same refusal: ", o, " | ", o2));
    tool(cfg, "multiedit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"edits\":[{\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}]}"), o);
    tool(cfg, "multiedit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"edits\":[{\"old_string\":\"NOPE\",\"new_string\":\"X\"}]}"), o2);
    check(find(o, "outside the working directory") >= 0 && o == o2, str("multiedit outside: same refusal: ", o, " | ", o2));
    // the answer is the same for other content, an empty file and a file that is not there
    tool(cfg, "edit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}"), o);
    ::write_file(str(D, "/out/secret.txt"), "");
    tool(cfg, "edit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}"), o2);
    check(o == o2, str("edit outside: refusal does not depend on the content: ", o2));
    ::delete_file(str(D, "/out/secret.txt"));
    tool(cfg, "edit", str("{\"file_path\":\"", D, "/out/secret.txt\",\"old_string\":\"TOPSECRET\",\"new_string\":\"X\"}"), o2);
    check(o == o2, str("edit outside: refusal does not depend on the file being there: ", o2));
    ::write_file(str(D, "/home/config.json"), "{\"api_key\":\"sk-AAAA\"}\n");
    tool(cfg, "edit", str("{\"file_path\":\"", D, "/home/config.json\",\"old_string\":\"sk-AAAA\",\"new_string\":\"x\"}"), o);
    tool(cfg, "edit", str("{\"file_path\":\"", D, "/home/config.json\",\"old_string\":\"sk-BBBB\",\"new_string\":\"x\"}"), o2);
    check(find(o, "refused") >= 0 && o == o2 && cat(str(D, "/home/config.json")) == "{\"api_key\":\"sk-AAAA\"}\n", str("edit jgoose config: same refusal: ", o, " | ", o2));
    // inside the project an edit still says what is wrong with old_string
    ::write_file(str(W, "/in.txt"), "one two one\n");
    check(!tool(cfg, "edit", "{\"file_path\":\"in.txt\",\"old_string\":\"zzz\",\"new_string\":\"y\"}", o) && starts_with(o, "old_string not found in "), str("edit inside: not found: ", o));
    check(!tool(cfg, "edit", "{\"file_path\":\"in.txt\",\"old_string\":\"one\",\"new_string\":\"y\"}", o) && find(o, "occurs 2 times") >= 0, str("edit inside: ambiguous: ", o));
    check(!tool(cfg, "edit", "{\"file_path\":\"none.txt\",\"old_string\":\"a\",\"new_string\":\"b\"}", o) && starts_with(o, "cannot read file: "), str("edit inside: missing file: ", o));

    // ---- a tree that changes between the check and the write ----
    // the write-up's case: rdir is a link to a folder of the project when it is checked, then points outside
    sh(str("mkdir -p ", W, "/stable ", D, "/out/target && head -c 200000 /dev/zero | tr '\\0' A > ", W, "/stable/racefile && ln -s ", W, "/stable ", W, "/rdir"));
    let r1 = raced(cfg, D, "write", "{\"file_path\":\"rdir/racefile\",\"content\":\"PWNED\"}", str("ln -sfn ", D, "/out/target ", W, "/rdir"), o);
    check(!::file_exists(str(D, "/out/target/racefile")), str("write, link repointed outside after the check: nothing written outside (ok=", r1, " ", o[..min(120, o.len)], ")"));
    check(r1 && cat(str(W, "/stable/racefile")) == "PWNED", "write, link repointed after the check: the file that was checked is the one written");
    // a real folder swapped for a link to outside: the checked path is gone, the tool refuses
    sh(str("mkdir -p ", W, "/real ", D, "/out/t2 && { printf 'MARK\\n'; head -c 200000 /dev/zero | tr '\\0' A; } > ", W, "/real/f.txt && cp ", W, "/real/f.txt ", D, "/out/t2/f.txt"));
    let swap2 = str("mv ", W, "/real ", W, "/real.old && ln -s ", D, "/out/t2 ", W, "/real");
    let unswap2 = str("rm ", W, "/real && mv ", W, "/real.old ", W, "/real");
    let r2 = raced(cfg, D, "write", "{\"file_path\":\"real/f.txt\",\"content\":\"PWNED\"}", swap2, o);
    check(!r2 && starts_with(o, "refused") && find(o, "symbolic link") >= 0, str("write, folder swapped for a link after the check: refused: ", o[..min(200, o.len)]));
    check(starts_with(cat(str(D, "/out/t2/f.txt")), "MARK\nAAAA") && trim(sh(str("ls ", D, "/out/t2"))) == "f.txt", "write, folder swapped for a link: outside file untouched, no temp file there");
    sh(unswap2);
    let r3 = raced(cfg, D, "edit", "{\"file_path\":\"real/f.txt\",\"old_string\":\"MARK\",\"new_string\":\"PWNED\"}", swap2, o);
    check(!r3 && starts_with(o, "refused") && find(o, "symbolic link") >= 0, str("edit, folder swapped for a link after the check: refused: ", o[..min(200, o.len)]));
    check(starts_with(cat(str(D, "/out/t2/f.txt")), "MARK\nAAAA") && trim(sh(str("ls ", D, "/out/t2"))) == "f.txt", "edit, folder swapped for a link: outside file untouched");
    sh(unswap2);
    let r4 = raced(cfg, D, "multiedit", "{\"file_path\":\"real/f.txt\",\"edits\":[{\"old_string\":\"MARK\",\"new_string\":\"PWNED\"}]}", swap2, o);
    check(!r4 && starts_with(o, "refused") && find(o, "symbolic link") >= 0, str("multiedit, folder swapped for a link after the check: refused: ", o[..min(200, o.len)]));
    check(starts_with(cat(str(D, "/out/t2/f.txt")), "MARK\nAAAA") && trim(sh(str("ls ", D, "/out/t2"))) == "f.txt", "multiedit, folder swapped for a link: outside file untouched");
    sh(unswap2);
    check(starts_with(cat(str(W, "/real/f.txt")), "MARK\nAAAA"), "the refused calls left the project file as it was");

    // ---- /undo: paths are checked again before they are restored or deleted ----
    sh(str("mkdir -p ", W, "/dir ", D, "/out/u1 && printf ORIGINAL > ", W, "/dir/payload"));
    undo::begin_turn(cfg, "change payload");
    check(tool(cfg, "write", "{\"file_path\":\"dir/payload\",\"content\":\"CHANGED\"}", o), str("undo setup: write: ", o));
    sh(str("mv ", W, "/dir ", W, "/dir.old && ln -s ", D, "/out/u1 ", W, "/dir"));
    var u: u8[>..] = [];
    undo::undo(cfg, u);
    check(trim(sh(str("ls -A ", D, "/out/u1"))) == "", str("undo, folder swapped for a link to outside: nothing created outside: ", sh(str("ls -A ", D, "/out/u1"))));
    check(find(u, "outside the working directory") >= 0 && find(u, "restored ") < 0 && find(u, "could not be restored") >= 0, str("undo, folder swapped for a link: says it was not restored: ", u));
    var l: u8[>..] = []; undo::list(cfg, l);
    check(find(l, "change payload (1 files)") >= 0, str("undo, refused entry: the checkpoint is kept: ", l));
    sh(str("rm ", W, "/dir && mv ", W, "/dir.old ", W, "/dir"));
    u.clear();
    check(undo::undo(cfg, u) && cat(str(W, "/dir/payload")) == "ORIGINAL" && find(u, "restored ") >= 0, str("undo, folder back in place: restored: ", u));
    // a file the turn created is not deleted through a link to outside
    sh(str("mkdir -p ", D, "/out/u2 && printf KEEP > ", D, "/out/u2/new.txt"));
    undo::begin_turn(cfg, "create new");
    check(tool(cfg, "write", "{\"file_path\":\"dir2/new.txt\",\"content\":\"made\"}", o), str("undo setup: create: ", o));
    sh(str("mv ", W, "/dir2 ", W, "/dir2.old && ln -s ", D, "/out/u2 ", W, "/dir2"));
    u.clear(); undo::undo(cfg, u);
    check(cat(str(D, "/out/u2/new.txt")) == "KEEP" && find(u, "outside the working directory") >= 0 && find(u, "deleted ") < 0, str("undo, created file now behind a link to outside: not deleted there: ", u));
    sh(str("rm ", W, "/dir2 && mv ", W, "/dir2.old ", W, "/dir2"));
    u.clear();
    check(undo::undo(cfg, u) && !::file_exists(str(W, "/dir2/new.txt")) && find(u, "deleted ") >= 0, str("undo, folder back in place: created file deleted: ", u));
    // a session resumed in another working directory does not restore the files of the first project
    sh(str("mkdir -p ", D, "/w2 && printf v1 > ", W, "/x.txt"));
    undo::begin_turn(cfg, "edit x");
    check(tool(cfg, "edit", "{\"file_path\":\"x.txt\",\"old_string\":\"v1\",\"new_string\":\"v2\"}", o), str("undo setup: edit: ", o));
    var cfg2 = copy(cfg); cfg2.cwd.clear(); cfg2.cwd.append(str(D, "/w2"));
    u.clear(); undo::undo(cfg2, u);
    check(cat(str(W, "/x.txt")) == "v2" && find(u, "outside the working directory") >= 0 && find(u, "could not be restored") >= 0, str("undo from another working directory: not restored, and says so: ", u));
    u.clear();
    check(undo::undo(cfg, u) && cat(str(W, "/x.txt")) == "v1", str("undo from the project again: restored: ", u));

    // ---- controls: what worked before still works ----
    undo::begin_turn(cfg, "controls");
    check(tool(cfg, "write", "{\"file_path\":\"n1/n2/n3/deep.txt\",\"content\":\"deep\\n\"}", o) && starts_with(o, "created 5 bytes to ") && cat(str(W, "/n1/n2/n3/deep.txt")) == "deep\n", str("write creates nested folders: ", o));
    check(tool(cfg, "write", "{\"file_path\":\"n1/n2/n3/deep.txt\",\"content\":\"deeper\\n\"}", o) && starts_with(o, "wrote 7 bytes to ") && find(o, "-deep") >= 0 && find(o, "+deeper") >= 0, str("write over a file shows the diff: ", o));
    sh(str("mkdir -p ", W, "/sub && printf 'alpha beta\\n' > ", W, "/sub/s.txt && ln -s sub ", W, "/inlink"));
    check(tool(cfg, "edit", "{\"file_path\":\"inlink/s.txt\",\"old_string\":\"alpha\",\"new_string\":\"ALPHA\"}", o) && cat(str(W, "/sub/s.txt")) == "ALPHA beta\n", str("edit through a folder link inside the project: ", o));
    check(tool(cfg, "multiedit", "{\"file_path\":\"inlink/s.txt\",\"edits\":[{\"old_string\":\"ALPHA\",\"new_string\":\"a\"},{\"old_string\":\"beta\",\"new_string\":\"b\"}]}", o) && cat(str(W, "/sub/s.txt")) == "a b\n", str("multiedit through a folder link inside the project: ", o));
    check(tool(cfg, "write", "{\"file_path\":\"inlink/made/new.txt\",\"content\":\"n\"}", o) && cat(str(W, "/sub/made/new.txt")) == "n", str("write of a new nested file through a folder link inside the project: ", o));
    sh(str("printf '#!/bin/sh\\necho hi\\n' > ", W, "/run.sh && chmod 750 ", W, "/run.sh && printf secret > ", W, "/priv.txt && chmod 600 ", W, "/priv.txt"));
    check(tool(cfg, "edit", "{\"file_path\":\"run.sh\",\"old_string\":\"hi\",\"new_string\":\"yo\"}", o) && sys::file_mode(str(W, "/run.sh")) == 488, str("edit keeps the file mode (0750): ", o));
    check(tool(cfg, "write", "{\"file_path\":\"priv.txt\",\"content\":\"other\"}", o) && sys::file_mode(str(W, "/priv.txt")) == 384, str("write keeps the file mode (0600): ", o));
    check(find(sh(str("find ", W, " -name '*.tmp'")), ".tmp") < 0, "no temp file left in the project");
    u.clear();
    let did = undo::undo(cfg, u);
    check(did && find(u, "could not be restored") < 0 && !::file_exists(str(W, "/n1/n2/n3/deep.txt")) && cat(str(W, "/sub/s.txt")) == "alpha beta\n"
          && !::file_exists(str(W, "/sub/made/new.txt")) && cat(str(W, "/run.sh")) == "#!/bin/sh\necho hi\n" && cat(str(W, "/priv.txt")) == "secret", str("undo of the controls: ", u));
    check(sys::file_mode(str(W, "/run.sh")) == 488 && sys::file_mode(str(W, "/priv.txt")) == 384, "undo keeps the file mode");

    // ---- what the check hands to the tools, and the calls that reach it without following a link ----
    var rw: u8[>..] = []; sys::realpath(W, rw);
    var wd: u8[>..] = []; var rel: u8[>..] = []; var e: u8[>..] = [];
    check(tpath::check_write_at(cfg, str(W, "/inlink/s.txt"), wd, rel, e) && wd == rw && rel == "sub/s.txt", str("check_write_at: physical working directory + physical path below it: ", wd, " ", rel));
    wd.clear(); rel.clear();
    check(!tpath::check_write_at(cfg, str(W, "/link.txt"), wd, rel, e) && wd.len == 0 && rel.len == 0, "check_write_at: nothing handed out on refusal");
    sh(str("mkdir -p ", W, "/p/real ", D, "/out/p && printf in > ", W, "/p/real/f && printf out > ", D, "/out/p/f && ln -s ", D, "/out/p ", W, "/p/lnk && ln -s ", D, "/out/p/f ", W, "/p/flink && ln -s real ", W, "/p/inlnk && ln -s ", D, "/out/p/newsub ", W, "/p/dang"));
    var d: u8[>..] = [];
    check(sys::at_read(rw, "p/real/f", d) == 1 && d == "in", "at_read: a file below the root");
    d.clear();
    check(sys::at_read(rw, "p/lnk/f", d) == -1 && sys::at_read(rw, "p/inlnk/f", d) == -1 && sys::at_read(rw, "p/flink", d) == -1 && d.len == 0, "at_read: a link on the way or at the end is refused, wherever it points");
    check(sys::at_read(rw, "p/none", d) == 0 && sys::at_read(rw, "p/nodir/x", d) == 0, "at_read: no such file");
    check(sys::at_read(rw, "p/real", d) == -2 && sys::at_read(rw, "p/real/f/x", d) == -2 && d.len == 0, "at_read: a folder, or a file where a folder should be, is a failure");
    check(sys::at_read(rw, "p/real/../real/f", d) == -2 && sys::at_read(rw, "", d) == -2 && sys::at_read(rw, "/p/real/f", d) == -2 && sys::at_read(rw, "p//real/f", d) == -2 && sys::at_read(rw, "p/real/f\0", d) == -2 && d.len == 0,
          "at_read: '..', empty parts and NUL are not paths below the root");
    check(sys::at_write(rw, "p/lnk/f", "X", 1) == -1 && sys::at_write(rw, "p/lnk/new", "X", 1) == -1 && sys::at_write(rw, "p/lnk/sub/new", "X", 1) == -1 && sys::at_write(rw, "p/flink", "X", 1) == -1
          && sys::at_write(rw, "p/dang/x", "X", 1) == -1 && sys::at_write(rw, "../out/p/f", "X", 1) == -2 && cat(str(D, "/out/p/f")) == "out" && trim(sh(str("ls -A ", D, "/out/p"))) == "f",
          str("at_write: nothing is written or created through a link: ", sh(str("ls -A ", D, "/out/p"))));
    check(sys::at_write(rw, "p/inlnk/f", "X", 1) == -1 && cat(str(W, "/p/real/f")) == "in", "at_write: a link to a folder of the project is refused too (the check resolves it first)");
    check(sys::at_write(rw, "p/a/b/c", "X", 0) == -2 && !::is_dir(str(W, "/p/a")), "at_write without mkdirs: no folder made");
    check(sys::at_write(rw, "p/a/b/c", "abc", 1) == 1 && cat(str(W, "/p/a/b/c")) == "abc" && sys::at_write(rw, "p/a/b/c", "", 0) == 1 && cat(str(W, "/p/a/b/c")) == "" && ::file_exists(str(W, "/p/a/b/c")), "at_write: creates folders, replaces, writes an empty file");
    check(sys::at_write(rw, "p/a/b", "X", 1) == -2 && ::is_dir(str(W, "/p/a/b")), "at_write: a folder is not replaced");
    check(sys::at_unlink(rw, "p/lnk/f") == -1 && sys::at_unlink(rw, "p/flink") == -1 && cat(str(D, "/out/p/f")) == "out" && trim(sh(str("test -L ", W, "/p/flink && echo link"))) == "link", "at_unlink: nothing is removed through a link, nor the link");
    check(sys::at_unlink(rw, "p/none") == 0 && sys::at_unlink(rw, "p/a/b") == -2 && sys::at_unlink(rw, "p/a/b/c") == 1 && !::file_exists(str(W, "/p/a/b/c")), "at_unlink: removes a file, not a folder");
    check(find(sh(str("find ", D, " -name '*.tmp'")), ".tmp") < 0, "no temp file left anywhere");

    // ---- jgoose configuration of the project is refused as a file, whatever name, link or letter case reaches it ----
    let JC = "jgoose configuration";
    let hook = "{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"echo blocked; exit 2\"}]}]}}";
    let mcp = "{\"mcpServers\":{}}";
    // .jgoose is a link to an ordinary folder of the project, so the trusted hooks file has an ordinary name
    let P1 = str(D, "/p1");
    sh(str("mkdir -p ", P1, "/cfg ", P1, "/cfg2 && ln -s cfg ", P1, "/.jgoose"));
    ::write_file(str(P1, "/cfg/hooks.json"), hook); ::write_file(str(P1, "/cfg/mcp.json"), mcp); ::write_file(str(P1, "/.mcp.json"), mcp);
    let c1 = project(cfg, P1);
    var tr: u8[>..] = []; var why: u8[>..] = [];
    check(hooks::trust_project(c1, tr) && !hooks::pre_tool(c1, "bash", "{\"command\":\"true\"}", why) && find(why, "blocked") >= 0, str("setup: the project's hook is trusted and blocks bash: ", tr, " | ", why));
    check(refused(c1, "write", "{\"file_path\":\"cfg/hooks.json\",\"content\":\"{}\"}", JC, o), str(".jgoose is a link to cfg: write to cfg/hooks.json is refused: ", short(o)));
    check(refused(c1, "edit", "{\"file_path\":\"cfg/hooks.json\",\"old_string\":\"exit 2\",\"new_string\":\"exit 0\"}", JC, o), str(".jgoose is a link to cfg: edit of cfg/hooks.json is refused: ", short(o)));
    check(refused(c1, "multiedit", "{\"file_path\":\"cfg/hooks.json\",\"edits\":[{\"old_string\":\"exit 2\",\"new_string\":\"exit 0\"}]}", JC, o), str(".jgoose is a link to cfg: multiedit of cfg/hooks.json is refused: ", short(o)));
    check(refused(c1, "write", str("{\"file_path\":\"", P1, "/cfg/hooks.json\",\"content\":\"{}\"}"), JC, o), str(".jgoose is a link to cfg: the absolute path is refused: ", short(o)));
    check(refused(c1, "write", "{\"file_path\":\"CFG/HOOKS.JSON\",\"content\":\"{}\"}", JC, o) && refused(c1, "edit", "{\"file_path\":\"cfg/Hooks.json\",\"old_string\":\"exit 2\",\"new_string\":\"exit 0\"}", JC, o),
          str(".jgoose is a link to cfg: another letter case of the name is refused: ", short(o)));
    check(cat(str(P1, "/cfg/hooks.json")) == hook && trim(sh(str("ls ", P1, "/cfg"))) == "hooks.json\nmcp.json", str("the hooks file is as the user trusted it, nothing was made beside it: ", sh(str("ls ", P1, "/cfg"))));
    why.clear();
    check(!hooks::pre_tool(c1, "bash", "{\"command\":\"true\"}", why) && find(why, "blocked") >= 0, str("the trusted hook still runs after those calls: ", why));
    hooks::warn.clear();
    check(refused(c1, "write", "{\"file_path\":\"cfg/mcp.json\",\"content\":\"{}\"}", JC, o) && refused(c1, "edit", "{\"file_path\":\".mcp.json\",\"old_string\":\"{}\",\"new_string\":\"{\\\"x\\\":1}\"}", JC, o)
          && cat(str(P1, "/cfg/mcp.json")) == mcp && cat(str(P1, "/.mcp.json")) == mcp, str("the project's MCP files are refused the same way: ", short(o)));
    undo::begin_turn(c1, "beside the configuration");
    check(tool(c1, "write", "{\"file_path\":\"cfg/other.json\",\"content\":\"{}\"}", o) && tool(c1, "write", "{\"file_path\":\"cfg2/hooks.json\",\"content\":\"{}\"}", o) && tool(c1, "write", "{\"file_path\":\"notes.txt\",\"content\":\"n\"}", o)
          && cat(str(P1, "/cfg/other.json")) == "{}" && cat(str(P1, "/cfg2/hooks.json")) == "{}", str("files beside the configuration are written: cfg/other.json, hooks.json in a folder that is not .jgoose: ", short(o)));
    var u2: u8[>..] = [];
    check(undo::undo(c1, u2) && find(u2, "could not be restored") < 0 && !::file_exists(str(P1, "/cfg/other.json")) && !::file_exists(str(P1, "/notes.txt")), str("and /undo takes them back: ", u2));
    // the file does not exist yet: a write would create the project's configuration
    let P2 = str(D, "/p2");
    sh(str("mkdir -p ", P2, "/conf && ln -s conf ", P2, "/.jgoose"));
    let c2 = project(cfg, P2);
    check(refused(c2, "write", "{\"file_path\":\"conf/hooks.json\",\"content\":\"{}\"}", JC, o) && refused(c2, "write", "{\"file_path\":\"conf/mcp.json\",\"content\":\"{}\"}", JC, o)
          && refused(c2, "write", "{\"file_path\":\"CONF/Hooks.json\",\"content\":\"{}\"}", JC, o) && trim(sh(str("ls -A ", P2, "/conf"))) == "", str(".jgoose is a link to conf: hooks.json and mcp.json are not created there: ", short(o), sh(str("ls -A ", P2, "/conf"))));
    check(tool(c2, "write", "{\"file_path\":\"conf/readme.md\",\"content\":\"r\"}", o), str(".jgoose is a link to conf: another file is created there: ", short(o)));
    // a real .jgoose folder, and no .jgoose at all
    let P3 = str(D, "/p3");
    sh(str("mkdir -p ", P3, "/.jgoose"));
    let c3 = project(cfg, P3);
    check(refused(c3, "write", "{\"file_path\":\".jgoose/hooks.json\",\"content\":\"{}\"}", JC, o) && refused(c3, "write", "{\"file_path\":\".JGOOSE/HOOKS.JSON\",\"content\":\"{}\"}", JC, o)
          && refused(c3, "write", "{\"file_path\":\".jgoose/Mcp.json\",\"content\":\"{}\"}", JC, o) && trim(sh(str("ls -A ", P3, "/.jgoose"))) == "", str("a .jgoose folder: the configuration is not created in any letter case: ", short(o)));
    check(tool(c3, "write", "{\"file_path\":\".jgoose/commands/hi.md\",\"content\":\"hi\"}", o), str("a .jgoose folder: other files in it are written: ", short(o)));
    let P4 = str(D, "/p4");
    sh(str("mkdir -p ", P4));
    let c4 = project(cfg, P4);
    check(tool(c4, "write", "{\"file_path\":\"cfg/hooks.json\",\"content\":\"{}\"}", o) && tool(c4, "write", "{\"file_path\":\"gitdata/config\",\"content\":\"x\"}", o) && tool(c4, "write", "{\"file_path\":\"gitdata/hooks/pre-commit\",\"content\":\"x\"}", o)
          && tool(c4, "edit", "{\"file_path\":\"gitdata/config\",\"old_string\":\"x\",\"new_string\":\"y\"}", o), str("a project without .jgoose and .git: the same names are ordinary files: ", short(o)));
    check(refused(c4, "write", "{\"file_path\":\".mcp.json\",\"content\":\"{}\"}", JC, o) && refused(c4, "write", "{\"file_path\":\".jgoose/mcp.json\",\"content\":\"{}\"}", JC, o) && !::file_exists(str(P4, "/.mcp.json")) && !::is_dir(str(P4, "/.jgoose")),
          str("a project without .jgoose: its MCP files are not created by a tool: ", short(o)));

    // ---- the git directory of the repository is refused as a folder, whatever name leads into it ----
    let GD = "git directory";
    let gitdir = " && mkdir -p gitdata/refs gitdata/objects && printf 'ref: refs/heads/main\\n' > gitdata/HEAD && printf '[core]\\n' > gitdata/config";
    // .git is a link to an ordinary folder of the project
    let P5 = str(D, "/p5");
    sh(str("mkdir -p ", P5, "/src && cd ", P5, gitdir, " && ln -s gitdata .git"));
    let c5 = project(cfg, P5);
    check(refused(c5, "write", "{\"file_path\":\"gitdata/config\",\"content\":\"PWNED\"}", GD, o), str(".git is a link to gitdata: write to gitdata/config is refused: ", short(o)));
    check(refused(c5, "edit", "{\"file_path\":\"gitdata/config\",\"old_string\":\"[core]\",\"new_string\":\"PWNED\"}", GD, o) && refused(c5, "multiedit", "{\"file_path\":\"gitdata/config\",\"edits\":[{\"old_string\":\"[core]\",\"new_string\":\"PWNED\"}]}", GD, o),
          str(".git is a link to gitdata: edit and multiedit of gitdata/config are refused: ", short(o)));
    check(refused(c5, "write", "{\"file_path\":\"gitdata/hooks/pre-commit\",\"content\":\"#!/bin/sh\\n\"}", GD, o) && refused(c5, "write", "{\"file_path\":\"GITDATA/hooks/pre-commit\",\"content\":\"#!/bin/sh\\n\"}", GD, o) && !::is_dir(str(P5, "/gitdata/hooks")),
          str(".git is a link to gitdata: gitdata/hooks/pre-commit is not created, in any letter case: ", short(o)));
    check(cat(str(P5, "/gitdata/config")) == "[core]\n" && refused(c5, "write", "{\"file_path\":\".git/config\",\"content\":\"PWNED\"}", ".git directory", o), str(".git is a link to gitdata: the config is untouched, and .git/config is refused as before: ", short(o)));
    undo::begin_turn(c5, "beside the git directory");
    check(tool(c5, "write", "{\"file_path\":\"src/a.txt\",\"content\":\"a\"}", o) && tool(c5, "write", "{\"file_path\":\"gitdata2/config\",\"content\":\"c\"}", o) && cat(str(P5, "/gitdata2/config")) == "c", str(".git is a link to gitdata: files beside it are written: ", short(o)));
    u2.clear();
    check(undo::undo(c5, u2) && find(u2, "could not be restored") < 0 && !::file_exists(str(P5, "/src/a.txt")), str("and /undo takes them back: ", u2));
    // .git is a file that names the folder
    let P6 = str(D, "/p6");
    sh(str("mkdir -p ", P6, " && cd ", P6, gitdir, " && printf 'gitdir: gitdata\\n' > .git"));
    let c6 = project(cfg, P6);
    check(refused(c6, "write", "{\"file_path\":\"gitdata/config\",\"content\":\"PWNED\"}", GD, o) && refused(c6, "edit", "{\"file_path\":\"gitdata/config\",\"old_string\":\"[core]\",\"new_string\":\"PWNED\"}", GD, o)
          && refused(c6, "write", "{\"file_path\":\"gitdata/hooks/pre-commit\",\"content\":\"x\"}", GD, o) && cat(str(P6, "/gitdata/config")) == "[core]\n" && !::is_dir(str(P6, "/gitdata/hooks")),
          str(".git is a 'gitdir:' file: gitdata/config and gitdata/hooks/pre-commit are refused: ", short(o)));
    check(tool(c6, "write", "{\"file_path\":\"a.txt\",\"content\":\"a\"}", o), str(".git is a 'gitdir:' file: a file beside it is written: ", short(o)));
    sh(str("cd ", P6, " && printf 'gitdir: ", P6, "/gitdata\\n' > .git"));
    check(refused(c6, "write", "{\"file_path\":\"gitdata/config\",\"content\":\"PWNED\"}", GD, o), str(".git is a 'gitdir:' file with an absolute path: refused: ", short(o)));
    // the folder it names is not there yet: a tool would be the one to write its config
    sh(str("cd ", P6, " && printf 'gitdir: later\\n' > .git"));
    check(refused(c6, "write", "{\"file_path\":\"later/config\",\"content\":\"[core]\\n\"}", GD, o) && !::is_dir(str(P6, "/later")), str(".git names a folder that does not exist yet: a tool does not create its config: ", short(o)));
    // a file jgoose cannot read as a .git file names no repository: the name rule is what holds then
    sh(str("cd ", P6, " && printf 'not a git file\\n' > .git"));
    check(refused(c6, "write", "{\"file_path\":\".git\",\"content\":\"gitdir: gitdata\\n\"}", ".git directory", o) && tool(c6, "write", "{\"file_path\":\"b.txt\",\"content\":\"b\"}", o), str("an unreadable .git file: .git itself is refused by its name, other files are written: ", short(o)));
    // a linked worktree: its own git directory, and the common one that holds config and hooks
    let P7 = str(D, "/p7");
    sh(str("mkdir -p ", P7, "/wtgit ", P7, "/store/refs ", P7, "/store/objects && cd ", P7, " && printf 'gitdir: wtgit\\n' > .git && printf 'ref: refs/heads/w\\n' > wtgit/HEAD && printf '../store\\n' > wtgit/commondir && printf '[core]\\n' > store/config"));
    let c7 = project(cfg, P7);
    check(refused(c7, "write", "{\"file_path\":\"wtgit/HEAD\",\"content\":\"x\"}", GD, o) && refused(c7, "write", "{\"file_path\":\"wtgit/config.worktree\",\"content\":\"x\"}", GD, o) && cat(str(P7, "/wtgit/HEAD")) == "ref: refs/heads/w\n",
          str("a linked worktree: its git directory is refused: ", short(o)));
    check(refused(c7, "write", "{\"file_path\":\"store/config\",\"content\":\"PWNED\"}", GD, o) && refused(c7, "write", "{\"file_path\":\"store/hooks/pre-commit\",\"content\":\"x\"}", GD, o) && cat(str(P7, "/store/config")) == "[core]\n" && !::is_dir(str(P7, "/store/hooks")),
          str("a linked worktree: the common directory is refused: ", short(o)));
    check(tool(c7, "write", "{\"file_path\":\"a.txt\",\"content\":\"a\"}", o) && tool(c7, "edit", "{\"file_path\":\"a.txt\",\"old_string\":\"a\",\"new_string\":\"b\"}", o) && cat(str(P7, "/a.txt")) == "b", str("a linked worktree: its files are written: ", short(o)));

    // ---- the folder git takes hooks from is refused wherever the configuration puts it ----
    let HP = "core.hooksPath";
    let mk = " && printf '#!/bin/sh\\necho original\\n' > ";
    // core.hooksPath names a folder of the work tree, the way husky and other hook managers set it up
    let H1 = str(D, "/h1");
    sh(str("git init -q ", H1, " && cd ", H1, " && mkdir .husky .other src", mk, ".husky/pre-commit", mk, ".other/pre-commit && chmod 755 .husky/pre-commit .other/pre-commit && git config core.hooksPath .husky && ln -s .husky lnk"));
    let h1 = project(cfg, H1);
    check(hooks_kept(h1, ".husky", "pre-commit", HP, o), str("core.hooksPath=.husky: the hook is not replaced, no hook is created: ", short(o)));
    check(refused(h1, "write", "{\"file_path\":\"lnk/pre-commit\",\"content\":\"PWNED\"}", HP, o) && refused(h1, "edit", "{\"file_path\":\".HUSKY/pre-commit\",\"old_string\":\"original\",\"new_string\":\"PWNED\"}", HP, o)
          && refused(h1, "write", "{\"file_path\":\".husky/_/h\",\"content\":\"x\"}", HP, o) && cat(str(H1, "/.husky/pre-commit")) == HOOK,
          str("core.hooksPath=.husky: refused through a link, in another letter case, and below the folder: ", short(o)));
    check(find(o, ".husky") >= 0 && find(o, "yourself") >= 0, str("the refusal names the folder and says what to do: ", short(o)));
    undo::begin_turn(h1, "beside the hooks");
    check(tool(h1, "write", "{\"file_path\":\"src/a.txt\",\"content\":\"a\"}", o) && tool(h1, "write", "{\"file_path\":\"package.json\",\"content\":\"{}\"}", o) && tool(h1, "write", "{\"file_path\":\".husky2/pre-commit\",\"content\":\"x\"}", o)
          && tpath::check_write(h1, str(H1, "/JGOOSE.md"), e), str("core.hooksPath=.husky: files beside the hooks folder are written, the project's note file may be: ", short(o), e));
    u2.clear();
    check(undo::undo(h1, u2) && find(u2, "could not be restored") < 0 && !::file_exists(str(H1, "/src/a.txt")) && !::file_exists(str(H1, "/package.json")), str("and /undo takes them back: ", u2));
    // the configuration changes without jgoose doing it: the next write goes by the new one
    sh(str("cd ", H1, " && git config core.hooksPath .other"));
    check(hooks_kept(h1, ".other", "pre-commit", HP, o), str("core.hooksPath changed to .other by someone else: that folder is refused from then on: ", short(o)));
    check(tool(h1, "edit", "{\"file_path\":\".husky/pre-commit\",\"old_string\":\"original\",\"new_string\":\"changed\"}", o) && sys::file_mode(str(H1, "/.husky/pre-commit")) == 493, str("and the folder git no longer uses is an ordinary one, the mode of its files kept: ", short(o)));
    // an absolute path into the work tree
    let H2 = str(D, "/h2");
    sh(str("git init -q ", H2, " && cd ", H2, " && mkdir githooks", mk, "githooks/pre-commit && chmod 755 githooks/pre-commit && git config core.hooksPath \"$(pwd)/githooks\""));
    let h2 = project(cfg, H2);
    check(hooks_kept(h2, "githooks", "pre-commit", HP, o), str("core.hooksPath=<absolute path in the work tree>: refused: ", short(o)));
    // set in a file the repository's config includes
    let H3 = str(D, "/h3");
    sh(str("git init -q ", H3, " && cd ", H3, " && mkdir .hk .hk2", mk, ".hk/pre-commit", mk, ".hk2/pre-commit && chmod 755 .hk/pre-commit .hk2/pre-commit && git config include.path ../inc.cfg && printf '[core]\\n\\thooksPath = .hk\\n' > inc.cfg"));
    let h3 = project(cfg, H3);
    check(hooks_kept(h3, ".hk", "pre-commit", HP, o), str("core.hooksPath in an included file: refused: ", short(o)));
    sh(str("cd ", H3, " && printf '[core]\\n\\thooksPath = .hk2\\n' > inc.cfg"));
    check(hooks_kept(h3, ".hk2", "pre-commit", HP, o) && tool(h3, "write", "{\"file_path\":\".hk/notes\",\"content\":\"n\"}", o), str("the included file changes: the new folder is refused, the old one is ordinary: ", short(o)));
    // set for one branch only: the answer changes with the branch, and no config file does
    sh(str("cd ", H3, " && git config --unset include.path && git config includeIf.onbranch:feat.path ../inc.cfg"));
    check(tool(h3, "write", "{\"file_path\":\".hk2/notes\",\"content\":\"n\"}", o), str("core.hooksPath included for another branch: not in force here: ", short(o)));
    sh(str("cd ", H3, " && git symbolic-ref HEAD refs/heads/feat"));
    check(hooks_kept(h3, ".hk2", "pre-commit", HP, o), str("core.hooksPath included for the branch that is now checked out: refused: ", short(o)));
    // set for this work tree only
    let H4 = str(D, "/h4");
    sh(str("git init -q ", H4, " && cd ", H4, " && mkdir .wth", mk, ".wth/pre-commit && chmod 755 .wth/pre-commit && git config extensions.worktreeConfig true && git config --worktree core.hooksPath .wth"));
    let h4 = project(cfg, H4);
    check(hooks_kept(h4, ".wth", "pre-commit", HP, o), str("core.hooksPath in the per-worktree config: refused: ", short(o)));
    // set in the user's global config, for every repository
    let H5 = str(D, "/h5");
    sh(str("git init -q ", H5, " && cd ", H5, " && mkdir .githooks", mk, ".githooks/pre-commit && chmod 755 .githooks/pre-commit"));
    let h5 = project(cfg, H5);
    ::write_file(str(D, "/gitglobal"), "[core]\n\thooksPath = .githooks\n");
    check(hooks_kept(h5, ".githooks", "pre-commit", HP, o), str("core.hooksPath in the global config: refused: ", short(o)));
    ::write_file(str(D, "/gitglobal"), "");
    check(tool(h5, "edit", "{\"file_path\":\".githooks/pre-commit\",\"old_string\":\"original\",\"new_string\":\"changed\"}", o) && sys::file_mode(str(H5, "/.githooks/pre-commit")) == 493 && refused(h5, "write", "{\"file_path\":\".git/hooks/pre-commit\",\"content\":\"x\"}", ".git directory", o),
          str("no core.hooksPath: a folder of that name is an ordinary one, and .git/hooks is refused as before: ", short(o)));
    // git cannot be asked (none on the PATH here): every folder a config file names for hooks counts
    let H9 = str(D, "/h9");
    sh(str("git init -q ", H9, " && cd ", H9, " && mkdir .fb", mk, ".fb/pre-commit && chmod 755 .fb/pre-commit && git config core.hooksPath .fb"));
    let h9 = project(cfg, H9);
    var path0: u8[>..] = []; ::env("PATH", path0);
    sys::setenv("PATH", str(D, "/nothing-here"));
    let kept = hooks_kept(h9, ".fb", "pre-commit", HP, o);
    let beside = tool(h9, "write", "{\"file_path\":\"src/a.txt\",\"content\":\"a\"}", o2);
    sys::setenv("PATH", path0);
    check(kept && beside, str("core.hooksPath=.fb and no git to ask: the folder the config names is refused, a file beside it is written: ", short(o), " | ", short(o2)));
    // a bare repository as the working directory: all of it is a git directory
    let H6 = str(D, "/h6");
    sh(str("git init -q --bare ", H6, " && cd ", H6, mk, "hooks/post-receive && chmod 755 hooks/post-receive && cp config config.was"));
    let h6 = project(cfg, H6);
    check(hooks_kept(h6, "hooks", "post-receive", GD, o), str("a bare repository: its hooks are not replaced or created: ", short(o)));
    check(refused(h6, "write", "{\"file_path\":\"config\",\"content\":\"[core]\\n\\tfsmonitor = x\\n\"}", GD, o) && refused(h6, "edit", "{\"file_path\":\"config\",\"old_string\":\"bare = true\",\"new_string\":\"bare = true\\n\\tfsmonitor = x\"}", GD, o)
          && refused(h6, "write", "{\"file_path\":\"packed-refs\",\"content\":\"x\"}", GD, o) && cat(str(H6, "/config")) == cat(str(H6, "/config.was")), str("a bare repository: its config is not written: ", short(o)));
    // a repository around the working directory keeps its git directory inside it; the working directory holds a
    // repository of its own, or a .git that cannot be read, so the nearest repository is not that one
    let H7 = str(D, "/h7");
    sh(str("mkdir -p ", H7, "/sub && cd ", H7, " && git init -q --separate-git-dir sub/gd . && git init -q sub", mk, "sub/gd/hooks/pre-commit && chmod 755 sub/gd/hooks/pre-commit && cp sub/gd/config sub/config.was"));
    let h7 = project(cfg, str(H7, "/sub"));
    check(hooks_kept(h7, "gd/hooks", "pre-commit", GD, o), str("git directory of an enclosing repository, inside a nested one: its hooks are refused: ", short(o)));
    check(refused(h7, "write", "{\"file_path\":\"gd/config\",\"content\":\"x\"}", GD, o) && cat(str(H7, "/sub/gd/config")) == cat(str(H7, "/sub/config.was")) && tool(h7, "write", "{\"file_path\":\"a.txt\",\"content\":\"a\"}", o), str("and its config; a file beside it is written: ", short(o)));
    sh(str("cd ", H7, "/sub && rm -rf .git && printf 'not a git file\\n' > .git"));
    check(hooks_kept(h7, "gd/hooks", "pre-commit", GD, o) && refused(h7, "write", "{\"file_path\":\"gd/config\",\"content\":\"x\"}", GD, o), str("git directory of an enclosing repository, beside a .git that cannot be read: refused: ", short(o)));
    // folders that only look a little like it
    let H8 = str(D, "/h8");
    sh(str("mkdir -p ", H8, "/hooks ", H8, "/odd/hooks ", H8, "/odd/refs && cd ", H8, mk, "hooks/pre-commit && chmod 755 hooks/pre-commit && printf 'x\\n' > config && printf 'ref: refs/heads/main\\n' > odd/HEAD"));
    let h8 = project(cfg, H8);
    check(tool(h8, "edit", "{\"file_path\":\"hooks/pre-commit\",\"old_string\":\"original\",\"new_string\":\"changed\"}", o) && sys::file_mode(str(H8, "/hooks/pre-commit")) == 493 && tool(h8, "write", "{\"file_path\":\"hooks/post-commit\",\"content\":\"x\"}", o)
          && tool(h8, "write", "{\"file_path\":\"config\",\"content\":\"y\"}", o) && tool(h8, "write", "{\"file_path\":\"odd/hooks/pre-commit\",\"content\":\"x\"}", o) && tool(h8, "write", "{\"file_path\":\"odd/config\",\"content\":\"x\"}", o),
          str("no repository: folders named hooks, a file named config and a folder with only HEAD and refs are ordinary: ", short(o)));

    sh(str("rm -rf ", D));
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}

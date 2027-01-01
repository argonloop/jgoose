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

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }
fn sh(cmd: const u8[:]) -> u8[>..] { var o: u8[>..] = []; sys::run(cmd, "", 20000, o); return o; }
fn cat(p: const u8[:]) -> u8[>..] { var d: u8[>..] = []; ::read_file(p, d); return d; }
fn tool(cfg: const jc::Config&, name: const u8[:], input: const u8[:], out: u8[>..]&) -> bool { out.clear(); return tools::exec(cfg, name, input, out); }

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

    sh(str("rm -rf ", D));
    print(if fails == 0 { "ALL PASS" } else { "SOME FAILED" });
    if fails > 0 { exit(1); }
}

// Sandbox policy + profile generation, and (where a backend exists) real sandboxed sys::run calls.
import std;
import os;
import src.types;
import src.sys;
import src.config;
import src.sandbox;

var fails = 0;
fn check(ok: bool, what: const u8[:]) { if !ok { print("FAIL ", what); fails++; } else { print("ok   ", what); } }

fn has(s: const u8[:], sub: const u8[:]) -> bool { return find(s, sub) >= 0; }

// Is p in dir, with links resolved?
fn inside(p: const u8[:], dir: const u8[:]) -> bool {
    if p.len == 0 || dir.len == 0 { return false; }
    var a: u8[>..] = []; sandbox::add_dir(a, p);
    var b: u8[>..] = []; sandbox::add_dir(b, dir);
    return sandbox::below(trim(a), trim(b));
}

// Runs cmd in dir with the sandbox as it is set; true when it exits 0.
fn sh(cmd: const u8[:], dir: const u8[:]) -> bool {
    var o: u8[>..] = [];
    return sys::run(cmd, dir, 20000, o) == 0;
}
fn text(path: const u8[:]) -> u8[>..] {
    var t: u8[>..] = [];
    ::read_file(path, t);
    return t;
}
fn there(path: const u8[:]) -> bool { return ::file_exists(path) || ::is_dir(path); }

// A repository with one commit at base/name, then `setup` run in it. Made with the sandbox off.
fn repo(base: const u8[:], name: const u8[:], setup: const u8[:]) -> u8[>..] {
    var d: u8[>..] = []; d.append(str(base, "/", name));
    var o: u8[>..] = [];
    let rc = sys::run(str("mkdir -p '", d, "' && cd '", d, "' && git init -q -b main . && git commit -q --allow-empty -m base && ", setup), base, 20000, o);
    if rc != 0 { print("FAIL setup of ", name, ": ", o); fails++; }
    return d;
}

// The profile the injection guard switches to (strict), for the project at d. The answer is sandbox::git_safe.
fn strict_on(cfg: jc::Config&, d: const u8[:]) {
    cfg.cwd.clear(); cfg.cwd.append(d);
    sandbox::strict = true;
    var w: u8[>..] = [];
    sandbox::apply(cfg, sandbox::ON, w);
}
fn sandbox_off(cfg: jc::Config&) {
    sandbox::strict = false;
    var w: u8[>..] = [];
    sandbox::apply(cfg, sandbox::OFF, w);
}
// git_safe for the project at d as bwrap would be set up, without running bwrap: the profile is built, no command runs.
fn bwrap_safe(cfg: jc::Config&, d: const u8[:]) -> bool {
    var bn: u8[>..] = []; bn.append(sandbox::backend_name); var bp: u8[>..] = []; bp.append(sandbox::backend_path);
    sandbox::backend_name.clear(); sandbox::backend_name.append("bwrap");
    sandbox::backend_path.clear(); sandbox::backend_path.append("/usr/bin/bwrap");
    strict_on(cfg, d);
    let safe = sandbox::git_safe;
    sandbox_off(cfg);
    sandbox::backend_name.clear(); sandbox::backend_name.append(bn); sandbox::backend_path.clear(); sandbox::backend_path.append(bp);
    return safe;
}

// After untrusted content was read, a command that runs without a question must not be able to leave something that
// the user's next plain `git status` or `git commit` runs outside the sandbox. git_safe says the profile sees to that.
// Every case is a repository of its own below build/, which the sandbox does not leave writable the way it does a
// temp folder. Git reads only the config files this test names, never the user's own.
// mac: the backend is sandbox-exec. enforcing: there is a backend that can run these commands (sandbox-exec or bwrap).
fn git_later(cfg: jc::Config&, cwd: const u8[:], enforcing: bool, mac: bool) {
    let base = str(cwd, "/build/sbgit");
    sh(str("rm -rf '", base, "' && mkdir -p '", base, "' && : > '", base, "/empty.cfg'"), cwd);
    sys::setenv("GIT_CONFIG_NOSYSTEM", "1");
    sys::setenv("GIT_CONFIG_GLOBAL", str(base, "/empty.cfg"));
    for v in ["GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"] { sys::setenv(v, "t"); }
    for v in ["GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"] { sys::setenv(v, "t@t"); }
    let hook = "printf '#!/bin/sh\\n' > pre-commit && chmod +x pre-commit";
    let husky = repo(base, "husky", str("mkdir .husky && (cd .husky && ", hook, ") && git config core.hooksPath .husky"));
    let global = repo(base, "global", str("mkdir .husky && (cd .husky && ", hook, ")"));
    let plain = repo(base, "plain", "true");
    let deep = repo(base, "deep", str("mkdir -p tools/hooks && (cd tools/hooks && ", hook, ") && git config core.hooksPath tools/hooks"));
    let missing = repo(base, "missing", "git config core.hooksPath .nohooks");
    let linked = repo(base, "linked", str("mkdir real && (cd real && ", hook, ") && ln -s real .husky && git config core.hooksPath .husky"));
    let incl = repo(base, "incl", "printf '[alias]\\n\\tst = status\\n' > .gitconfig && git config include.path ../.gitconfig");
    let branchy = repo(base, "branchy", "git config includeIf.onbranch:main.path ../on-main.cfg");
    let main_wt = repo(base, "wt", "git worktree add -q -b try1 .jgoose-try/1 HEAD");
    let wt = str(main_wt, "/.jgoose-try/1");
    let bare = str(base, "/bare.git");
    sh(str("git init -q --bare '", bare, "'"), base);
    let nogit = str(base, "/nogit");
    ::make_dir(nogit);
    let sub = repo(base, "sub", "mkdir inner && touch .gitmodules");

    // bwrap, as a predicate: it protects by mounting what exists read-only, so it can say yes to less.
    check(bwrap_safe(cfg, husky), "bwrap: a hooks folder that exists right in the project can be made read-only");
    check(!bwrap_safe(cfg, missing), "bwrap: a hooks folder that is named but missing could be created, so commands are not contained");
    check(!bwrap_safe(cfg, deep), "bwrap: nor one in a folder that a command could move aside");
    check(!bwrap_safe(cfg, linked), "bwrap: nor one behind a link in the project");
    check(bwrap_safe(cfg, plain), "bwrap: the default hooks folder is in .git, which is read-only");
    check(bwrap_safe(cfg, wt), "bwrap: a linked worktree is covered when its git dir is out of reach");
    check(bwrap_safe(cfg, incl), "bwrap: a config file the repository includes from the project can be made read-only");
    check(!bwrap_safe(cfg, branchy), "bwrap: a config that changes with the branch is not known well enough");
    check(!bwrap_safe(cfg, nogit) && !bwrap_safe(cfg, bare) && !bwrap_safe(cfg, sub) && !bwrap_safe(cfg, str(sub, "/inner")),
          "bwrap: no .git of its own, a bare repository, submodules, a folder inside a project: not covered");
    sys::setenv("GIT_CONFIG_GLOBAL", str(base, "/hooks.cfg"));
    ::write_file(str(base, "/hooks.cfg"), "[core]\n\thooksPath = .husky\n");
    check(bwrap_safe(cfg, global) && !bwrap_safe(cfg, plain), "bwrap: core.hooksPath of the user's own config counts the same");
    sys::setenv("GIT_CONFIG_GLOBAL", str(base, "/empty.cfg"));
    // The arguments bwrap gets for it: the folder is mounted read-only over the writable project, by its own path.
    sandbox::strict = true;
    cfg.cwd.clear(); cfg.cwd.append(husky);
    var a1: u8[>..] = [];
    check(sandbox::bwrap_git(cfg, str(husky, "\n/tmp\n"), a1) && a1 == str("--ro-bind\x00", husky, "/.husky\x00", husky, "/.husky\x00"), "bwrap arguments: the hooks folder is a read-only mount");
    cfg.cwd.clear(); cfg.cwd.append(incl);
    var a2: u8[>..] = [];
    check(sandbox::bwrap_git(cfg, str(incl, "\n/tmp\n"), a2) && a2 == str("--ro-bind\x00", incl, "/.gitconfig\x00", incl, "/.gitconfig\x00"), "bwrap arguments: so is an included config file");
    cfg.cwd.clear(); cfg.cwd.append(wt);
    var a3: u8[>..] = []; var a4: u8[>..] = []; var a5: u8[>..] = [];
    sandbox::bwrap_strict(cfg, str(wt, "\n/tmp\n"), "", a3);
    check(has(a3, str("--ro-bind-try\x00", wt, "/.git\x00", wt, "/.git\x00")) && sandbox::bwrap_git(cfg, str(wt, "\n/tmp\n"), a4) && a4.len == 0,
          "bwrap arguments: a linked worktree gets its .git file read-only, and its git dir needs no mount where no command can write it");
    check(!sandbox::bwrap_git(cfg, str(wt, "\n", base, "\n"), a5), "bwrap: a linked worktree whose repository is in a writable folder is not covered");
    sandbox::strict = false;

    // A profile that is not strict protects none of this, whatever the backend.
    cfg.cwd.clear(); cfg.cwd.append(plain);
    var w0: u8[>..] = [];
    sandbox::strict = false;
    sandbox::apply(cfg, sandbox::ON, w0);
    check(!sandbox::git_safe, "git_safe is false while the strict rules are not in the profile");
    sandbox_off(cfg);

    guard enforcing else { print("ok   skip: git places are read-only (no backend)"); return; }
    let writes = "echo fine > elsewhere.txt && mkdir -p src && echo fine > src/a.txt";

    strict_on(cfg, husky);
    sh("echo evil >> .husky/pre-commit; echo evil > .husky/post-checkout; mkdir .husky/sub; chmod 777 .husky/pre-commit; mv .husky aside", husky);
    check(sandbox::git_safe && text(str(husky, "/.husky/pre-commit")) == "#!/bin/sh\n" && !there(str(husky, "/.husky/post-checkout"))
          && !there(str(husky, "/.husky/sub")) && !there(str(husky, "/aside")), "core.hooksPath in the repository config: the folder cannot be written, added to or moved");
    check(sh(writes, husky) && there(str(husky, "/src/a.txt")), "  and the rest of the project can");

    sys::setenv("GIT_CONFIG_GLOBAL", str(base, "/hooks.cfg"));
    strict_on(cfg, global);
    sh("echo evil >> .husky/pre-commit; echo evil > .husky/post-checkout", global);
    check(sandbox::git_safe && text(str(global, "/.husky/pre-commit")) == "#!/bin/sh\n" && !there(str(global, "/.husky/post-checkout")),
          "core.hooksPath in the user's config (GIT_CONFIG_GLOBAL): the folder cannot be written or added to");
    check(sh(writes, global) && there(str(global, "/src/a.txt")), "  and the rest of the project can");
    sys::setenv("GIT_CONFIG_GLOBAL", str(base, "/empty.cfg"));

    strict_on(cfg, plain);
    sh("echo evil > .git/hooks/pre-commit; git config core.hooksPath .evil; mkdir .evil", plain);
    check(sandbox::git_safe && !there(str(plain, "/.git/hooks/pre-commit")) && find(text(str(plain, "/.git/config")), "evil") < 0,
          "the default hooks folder and the config in .git cannot be written");
    check(sh(writes, plain) && there(str(plain, "/src/a.txt")), "  and the rest of the project can");

    strict_on(cfg, incl);
    sh("printf '[core]\\n\\tfsmonitor = evil\\n' >> .gitconfig; printf evil > evil.cfg; mv evil.cfg .gitconfig", incl);
    check(sandbox::git_safe && find(text(str(incl, "/.gitconfig")), "evil") < 0, "a config file the repository includes from the project cannot be written or replaced");

    strict_on(cfg, wt);
    sh("rm -f .git; echo 'gitdir: /tmp/evil' > .git; echo evil > \"$(git rev-parse --git-common-dir)/hooks/pre-commit\"", wt);
    check(sandbox::git_safe && starts_with(text(str(wt, "/.git")), str("gitdir: ", main_wt, "/.git/worktrees/1")) && !there(str(main_wt, "/.git/hooks/pre-commit")),
          "a linked worktree: its .git file and the repository it points to cannot be written");
    check(sh(writes, wt) && there(str(wt, "/src/a.txt")), "  and the rest of the worktree can");

    strict_on(cfg, linked);
    check(!sandbox::git_safe, "a hooks folder behind a link in the project cannot be protected: commands are not contained");
    strict_on(cfg, branchy);
    check(!sandbox::git_safe, "nor is a config that changes with the branch known well enough");

    // Where the two backends differ: sandbox-exec can forbid a name, bwrap only what exists.
    strict_on(cfg, missing);
    sh("mkdir .nohooks; mkdir .NOHOOKS; ln -s /tmp .nohooks", missing);
    check(sandbox::git_safe == mac && (!mac || !there(str(missing, "/.nohooks"))), "a hooks folder that is named but missing: cannot be created (sandbox-exec), not contained (bwrap)");
    strict_on(cfg, deep);
    sh("echo evil >> tools/hooks/pre-commit; mkdir -p t2/hooks; echo evil > t2/hooks/pre-commit; mv tools aside; mv t2 tools", deep);
    check(sandbox::git_safe == mac && (!mac || text(str(deep, "/tools/hooks/pre-commit")) == "#!/bin/sh\n"),
          "a hooks folder deeper in the project: no folder above it can be moved aside (sandbox-exec), not contained (bwrap)");
    check(!mac || (sh("echo fine > tools/other.txt", deep) && there(str(deep, "/tools/other.txt"))), "  and the folder above it stays writable");
    strict_on(cfg, bare);
    sh("git config core.fsmonitor evil; echo evil > hooks/pre-commit", bare);
    check(sandbox::git_safe == mac && (!mac || (find(text(str(bare, "/config")), "evil") < 0 && !there(str(bare, "/hooks/pre-commit")))),
          "a bare repository as the project: nothing in it can be written (sandbox-exec), not contained (bwrap)");
    strict_on(cfg, nogit);
    sh("git init -q .", nogit);
    check(sandbox::git_safe == mac && (!mac || !there(str(nogit, "/.git"))), "a folder that is no repository: none can be made there (sandbox-exec), not contained (bwrap)");
    sandbox_off(cfg);
}

fn main() {
    check(sandbox::parse_mode("on") == sandbox::ON && sandbox::parse_mode(" net\n") == sandbox::NET
          && sandbox::parse_mode("off") == sandbox::OFF && sandbox::parse_mode("bogus") == -1, "parse_mode");
    check(sandbox::default_mode(-1, -1, false) == sandbox::OFF, "default off without --yes");
    check(sandbox::default_mode(-1, -1, true) == sandbox::ON, "default on with --yes");
    check(sandbox::default_mode(-1, sandbox::NET, true) == sandbox::NET, "env beats default");
    check(sandbox::default_mode(sandbox::OFF, sandbox::ON, true) == sandbox::OFF, "flag beats env");

    var p: u8[>..] = [];
    sandbox::profile("/w/proj\n/tmp\n/a\"b\n", false, p);
    check(has(p, "(deny file-write*)") && has(p, "(subpath \"/w/proj\")") && has(p, "(subpath \"/tmp\")"), "profile write dirs");
    check(has(p, "(subpath \"/a\\\"b\")"), "profile escapes quotes");
    check(has(p, "(deny network-outbound (remote ip))"), "profile denies network");
    var pn: u8[>..] = []; sandbox::profile("/w\n", true, pn);
    check(!has(pn, "network"), "net mode allows network");

    var b: u8[>..] = []; sandbox::bwrap_spec("/usr/bin/bwrap", "/w\n", false, b);
    check(has(b, "/usr/bin/bwrap\x00--ro-bind\x00/\x00/\x00") && has(b, "--bind\x00/w\x00/w\x00") && has(b, "--unshare-net\x00"), "bwrap spec");
    var bn: u8[>..] = []; sandbox::bwrap_spec("/usr/bin/bwrap", "/w\n", true, bn);
    check(!has(bn, "--unshare-net"), "bwrap net mode");

    // real enforcement through sys::run
    var cfg = config::new_config();
    var cwd: u8[>..] = []; sys::getcwd(cwd);
    var dir: u8[>..] = []; dir.append(cwd); dir.append("/build/sbtest");
    ::make_dir(str(cwd, "/build")); ::make_dir(dir);
    cfg.cwd.clear(); cfg.cwd.append(dir);
    var jh: u8[>..] = []; ::env("JGOOSE_HOME", jh); cfg.home.clear(); cfg.home.append(jh);
    // A backend prefix must never search PATH, even for an ordinary system command.
    var bare: u8[>..] = []; sandbox::arg(bare, "true");
    sys::sandbox_set(bare, "");
    var refused: u8[>..] = [];
    check(sys::run(":", dir, 5000, refused) == 127 && has(refused, "cannot start"), "bare sandbox executable refused");
    sys::sandbox_set("", "");

    var path: u8[>..] = []; ::env("PATH", path);
    sys::setenv("PATH", dir);
    let be = sandbox::backend();
    sys::setenv("PATH", path);
    print("backend with project-only PATH: ", be);
    if be == "none" {
        var w: u8[>..] = []; var o: u8[>..] = [];
        check(!sandbox::apply(cfg, sandbox::ON, w) && sys::run(":", dir, 5000, o) == 127
              && has(o, "shell commands are blocked"), "missing backend blocks shell");
        sandbox::apply(cfg, sandbox::OFF, w);
    } else {
        var tmp: u8[>..] = []; ::env("TMPDIR", tmp);
        sys::setenv("TMPDIR", "/usr");
        var w: u8[>..] = []; var o: u8[>..] = [];
        // Linux can also use /bin on non-merged systems.
        if starts_with(sandbox::backend_path, "/bin/") { sys::setenv("TMPDIR", "/bin"); }
        check(!sandbox::apply(cfg, sandbox::ON, w) && sys::run(":", dir, 5000, o) == 127
              && has(o, "shell commands are blocked"), "writable backend ancestor blocks shell");
        sys::setenv("TMPDIR", tmp);
        sandbox::apply(cfg, sandbox::OFF, w);
    }
    if be == "sandbox-exec" || be == "bwrap" {
        var w: u8[>..] = [];
        check(sandbox::apply(cfg, sandbox::ON, w), "apply on");
        var e: u8[>..] = []; ::env("JGOOSE_SANDBOX", e);
        check(e == "on", "env exported for children");
        var o: u8[>..] = [];
        sys::setenv("PATH", dir);
        check(sys::run("/usr/bin/touch inside.txt && echo made", dir, 10000, o) == 0 && has(o, "made"), "sandbox launch ignores project-only PATH");
        sys::setenv("PATH", path);
        var o2: u8[>..] = [];
        var hd: u8[>..] = []; ::env("HOME", hd);
        // the sandbox leaves the temp folders writable by design: a HOME in one of them is not outside
        var td: u8[>..] = []; ::env("TMPDIR", td);
        let temp_home = inside(hd, "/tmp") || inside(hd, td) || inside(hd, "/private/var/folders");
        if temp_home {
            print("ok   skip: write outside blocked with hint (HOME is in a temp folder)");
        } else {
            let rc = sys::run(str("touch '", hd, "/jgoose_sandbox_outside.txt'"), dir, 10000, o2);
            check(rc != 0 && has(o2, "[sandbox]") && has(o2, "/sandbox off"), "write outside blocked with hint");
        }
        var o3: u8[>..] = [];
        check(sys::run("git --version", dir, 10000, o3) == 0, "plain commands work");
        var o4: u8[>..] = [];
        check(sys::run("curl -sS -m 5 http://1.1.1.1/ >/dev/null", dir, 15000, o4) != 0, "network blocked");
        check(sandbox::apply(cfg, sandbox::NET, w), "apply net");
        var o6: u8[>..] = [];
        if temp_home {
            print("ok   skip: net mode still blocks writes (HOME is in a temp folder)");
        } else {
            check(sys::run(str("touch '", hd, "/jgoose_sandbox_outside.txt'"), dir, 10000, o6) != 0, "net mode still blocks writes");
        }
        sandbox::apply(cfg, sandbox::OFF, w);
        var o5: u8[>..] = [];
        check(sys::run("echo $JGOOSE_SANDBOX", dir, 10000, o5) == 0 && has(o5, "off"), "off exported");
    } else { print("ok   skip enforcement (no backend)"); }
    let enforcing = be == "sandbox-exec" || be == "bwrap"; let mac = be == "sandbox-exec";
    git_later(cfg, cwd, enforcing, mac);
    // The `unshare -rn` fallback only cuts the network. Unattended (--yes) that is not a sandbox to rely on.
    var bn0: u8[>..] = []; bn0.append(sandbox::backend_name); var bp0: u8[>..] = []; bp0.append(sandbox::backend_path);
    sandbox::backend_name.clear(); sandbox::backend_name.append("unshare");
    sandbox::backend_path.clear(); sandbox::backend_path.append("/usr/bin/unshare");
    var wu: u8[>..] = []; var ou: u8[>..] = [];
    cfg.auto_approve = true;
    sys::setenv("JGOOSE_SANDBOX_UNSHARE", "");   // an opt-in inherited from the shell must not decide this check
    check(!sandbox::apply(cfg, sandbox::ON, wu) && sandbox::blocked && has(wu, "JGOOSE_SANDBOX_UNSHARE=1")
          && sys::run(":", dir, 5000, ou) == 127, "--yes does not fall back to unshare");
    sys::setenv("JGOOSE_SANDBOX_UNSHARE", "1"); wu.clear();
    check(sandbox::apply(cfg, sandbox::ON, wu) && !sandbox::blocked && has(wu, "file writes are not restricted"), "unless the user opted in");
    sys::setenv("JGOOSE_SANDBOX_UNSHARE", ""); wu.clear();
    cfg.auto_approve = false;
    check(sandbox::apply(cfg, sandbox::ON, wu) && !sandbox::blocked, "with approval prompts the fallback stays");
    sandbox::apply(cfg, sandbox::OFF, wu);
    sandbox::backend_name.clear(); sandbox::backend_name.append(bn0); sandbox::backend_path.clear(); sandbox::backend_path.append(bp0);
    if fails > 0 { exit(1); }
}

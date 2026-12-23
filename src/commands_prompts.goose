// Prompt-template texts for workflow slash commands, ported from the reference implementation
// (commands.rs, commands_improve.rs, commands_plan.rs). OWNER: slash-commands lane.
namespace cmdp;
import std;

// Text typed after /review, /commit, /commit-push or /fix. Appends nothing when there is none.
fn user_text(text: const u8[:], out: u8[>..]&) {
    guard text.len > 0 else { return; }
    out.append("\n\nThe user added this to the command: "); out.append(text);
    out.append("\nFollow it, and if it names files or a topic, limit the work to that. The rules above still apply.");
}

fn commit(out: u8[>..]&) {
    out.append("Make interactive, logical commits for the current uncommitted work. Inspect the git state first, including unstaged and staged changes. Group related changes into small coherent commits, staging only the files or hunks that belong together. Preserve unrelated user or agent work, do not discard changes, and do not amend existing commits unless clearly necessary. For each commit, use a concise conventional-style message when possible. Validate as appropriate for the changed files before committing, and report the commits created plus any remaining uncommitted changes.");
}

fn commit_push(out: u8[>..]&) {
    commit(out);
    out.append(" After creating the commits, push them to the remote tracking branch with git push (set the upstream with git push -u if the branch has no upstream yet). If the push fails, report the error instead of force-pushing, and never force-push or rewrite already-pushed history. Finally, report the commits created and the push result.");
}

fn merge(out: u8[>..]&) {
    out.append("Merge the current Git branch into the repository's main or master branch, then leave HEAD attached to that destination branch in the session's working directory. ");
    out.append("This is an explicit request to integrate this branch and switch to the destination, not merely to reset HEAD. ");
    out.append("First inspect the repository, current branch, git status (including staged, unstaged, and untracked files), worktrees, and any merge/rebase/cherry-pick/revert in progress. ");
    out.append("If there are uncommitted changes, an operation in progress, or a detached/unborn HEAD, stop and explain without changing anything. Do not auto-commit, stash, clean, or discard work. ");
    out.append("Select an existing local main or master branch. If both exist, use the configured remote default only when it unambiguously names one of them; otherwise ask which to use. If neither exists, stop rather than inventing a destination. ");
    out.append("If already on the destination branch, report that and do nothing. If the destination is checked out in another worktree, stop rather than forcing a checkout or modifying that worktree. ");
    out.append("Record the source branch and both commit IDs, inspect the commits and diff being integrated, and honor the repository's validation requirements before merging. Stop if validation fails. ");
    out.append("Recheck that the worktree is clean and both branch tips are unchanged before switching. Use git switch to the destination and a normal non-interactive git merge --no-edit of the recorded source commit, allowing a fast-forward when possible. ");
    out.append("Never reset, rebase, squash, force-update refs, bypass hooks, push, delete branches, or include unrelated branches. ");
    out.append("If this merge conflicts, do not resolve conflicts automatically: abort only the merge you just started and return to the original branch when safe. If recovery fails, stop and report the exact state without destructive cleanup. ");
    out.append("After a successful merge, rerun the appropriate validation against the combined result. If it fails, report the failure and leave the completed merge intact rather than resetting it or claiming success. ");
    out.append("Verify the final branch, clean status, and that the source commit is an ancestor of HEAD before claiming success. Report the source, destination, resulting commit, validation, and that nothing was pushed.");
}

fn plan(goal: const u8[:], out: u8[>..]&) {
    out.append("You are entering planning mode.\n\n");
    if goal.len > 0 { out.append("Goal: "); out.append(goal); out.append("\n\n"); }
    else { out.append("Goal: produce a plan for the task or request currently in focus in this session. If the goal is ambiguous, infer the most useful interpretation from the recent conversation and repo state, and state your assumption.\n\n"); }
    out.append("Your job is to produce a clear, concrete, actionable plan. Do NOT implement anything yet: do not edit files, write patches, or change git state. You may freely read, search, run read-only commands, and analyze the codebase so the plan is grounded in how things actually work.\n\n");
    out.append("When the plan is ready, present it directly in your reply inside a fenced code block whose language is `plan` (```plan ... ```). Structure the plan inside the block with these sections: a top-level `# <short plan title>` heading, then Goal, Scope / affected areas, Approach (concrete ordered steps), Validation (how each part will be verified), and Open questions / decisions.\n\n");
    out.append("Keep it tight and high-signal. Avoid speculative rewrites and busywork. After presenting the plan, stop and wait for the user. Do not start implementing.\n\n");
    out.append("Only once the user approves, use the `todo` tool to turn the plan into an executable todo list and then begin the work.");
}

fn focus_line(focus: const u8[:], out: u8[>..]&) {
    guard focus.len > 0 else { return; }
    out.append("\nFocus area: "); out.append(focus);
    out.append(". Prefer this area when leverage is comparable, but you may choose a different task if it is clearly higher leverage.");
}

fn improve(focus: const u8[:], out: u8[>..]&) {
    out.append("You are entering improvement mode for this repository.\n");
    out.append("Your job is to identify and implement the highest-leverage safe improvements to this project, then reassess and continue only while further work is clearly worthwhile.\n\n");
    out.append("First inspect the codebase and current repo state. Then write a concise ranked todo list using `todo` with the best 3-7 improvements to tackle next. Prefer work that is high-impact, low-risk, locally scoped, and easy to validate. Consider refactors, reliability issues, missing tests, UX papercuts, docs gaps, startup/runtime performance, and profiling opportunities.");
    focus_line(focus, out);
    out.append("\n\nExecute the strongest items, updating the todo list as you go. Validate meaningful changes with builds, tests, or measurements. If you make performance claims, measure before and after when possible.\n\n");
    out.append("After completing the batch, reassess. If strong opportunities remain, write a fresh todo list and continue. If remaining work has diminishing returns, stop and explain why the next ideas are not clearly worth the churn.\n\n");
    out.append("Avoid broad speculative rewrites, cosmetic churn, and busywork. Do not invent work just to stay busy.");
}

fn refactor(focus: const u8[:], out: u8[>..]&) {
    out.append("You are entering refactor mode for this repository.\n");
    out.append("Your job is to move the codebase closer to a practical 10/10 by making the highest-leverage safe refactors, validating them, and only continuing while the next batch is clearly worth the churn.\n\n");
    out.append("First inspect the codebase, current repo state, and any in-repo quality docs. Then write a concise ranked todo list using `todo` with the best 3-7 refactors to tackle next. Prefer behavior-preserving extraction, splitting oversized modules, dead-code deletion, warning reduction, test improvements, and boundary clarification.");
    focus_line(focus, out);
    out.append("\n\nKeep changes locally scoped and easy to validate. Validate each meaningful batch with relevant builds, tests, or repo verification scripts. After each batch, re-read the changed areas plus nearby tests critically for regressions, risks, and abstraction problems, and fix valid findings before continuing. ");
    out.append("If strong refactors remain, write a fresh todo list and continue. If remaining work has diminishing returns or becomes too risky, stop and explain why.\n\n");
    out.append("Avoid broad speculative rewrites, cosmetic churn, and busywork. Do not invent work just to stay busy.");
}

fn orchestrate(task: const u8[:], out: u8[>..]&) {
    out.append("You are the coordinator for this task. Split it across parallel subagents, then own the combined result.\n\n");
    out.append("Task: "); out.append(task); out.append("\n\n");
    out.append("(1) Inspect the repo and the current state first (structure, build and test commands, git status) so the split is grounded in the real code.\n");
    out.append("(2) Write a short plan with `todo`: the parts, which files each part owns, and what depends on what. Keep dependent steps sequential. Only parallelize parts that are independent.\n");
    out.append("(3) Give every parallel part a disjoint set of files. Two subagents must never edit the same file. Shared files (types, configs, entry points) stay with you and are changed before or after the parallel batch.\n");
    out.append("(4) Run each batch with one `subagent` call (up to 64 tasks; 12 run at once by default, the rest queue). Use only as many tasks as there are independent parts. Each prompt must be self-contained: the goal, the files it owns and may edit, the files it must not touch, the interfaces and conventions to follow, how to verify its part, and what to report back (files changed, commands run, results, open problems). Subagents only see their prompt.\n");
    out.append("Subagents inherit your permission mode and session allow-list. If they cannot edit files, use them for research, analysis and drafting, and make the edits yourself.\n");
    out.append("(5) Integrate: read every report, check the changed files yourself, resolve conflicts and gaps, and do the remaining work. Do not trust a report you have not checked.\n");
    out.append("(6) Verify the combined result end to end with the repo's builds and tests, fix what fails, and update the todo list as you go.\n");
    out.append("(7) Finish with a brief summary: what each part did, what you verified and how, and anything left undone.\n\n");
    out.append("If the task is small or cannot be split into independent parts, say so and do it directly without subagents.");
}

fn review(out: u8[>..]&) {
    out.append("Review the current uncommitted changes and the most recent work in this session as an independent, skeptical reviewer. Inspect git status and git diff (staged and unstaged). ");
    out.append("Do not edit files or change git state. Report concrete bugs, regressions, missing tests, risky assumptions, and simpler alternatives, each with file:line references and a severity, then a short verdict on whether the work is ready.");
}

fn fix(out: u8[>..]&) {
    out.append("The previous turn may have stopped or failed. Recover: re-read the recent conversation, check for tool calls that never got results or errors that interrupted the work, inspect the current repo state, ");
    out.append("then continue the task from where it left off. Briefly state what went wrong and what you are doing about it.");
}

fn triage(focus: const u8[:], out: u8[>..]&) {
    out.append("Triage the open GitHub issues for the repository in the current working directory, then autonomously fix the ones that are safe to fix. ");
    out.append("Hard rules: every public comment, issue reply, or PR description you post MUST end with a clear agent attribution line like '--- *— jgoose agent (automated triage), on behalf of @<repo-owner>*' so it can never be mistaken for the human. ");
    out.append("Never close an issue as wontfix/invalid without user confirmation (closing as completed is fine only after a verified fix). Be brief, friendly, and factual toward reporters. Prefer a branch + PR unless the repo's established norm is committing directly to the default branch. ");
    out.append("Workflow: (1) Collect: verify gh auth status, identify the repo with gh repo view, list open issues newest-first (gh issue list --state open --limit 50 --json number,title,labels,createdAt,author,comments,body), focus on untriaged ones (no labels or no maintainer/agent comment), and read each candidate fully with gh issue view <n> --comments. ");
    out.append("(2) Classify each into exactly one bucket and track them in a todo list: auto-fix (clear, reproducible, low-risk, verifiable), needs-info (comment asking for the specific missing details), needs-human (design decisions, breaking changes, security-sensitive, large refactors), duplicate (link the original, do not close without confirmation unless unambiguous), or question/support (answer directly if verifiable against the code or docs). Apply existing labels only (check gh label list first, never invent labels). ");
    out.append("(3) Fix the auto-fix bucket: locate the root cause first (demote to needs-human if you cannot pin it confidently), implement the smallest correct fix with a test when practical, verify with builds/tests before claiming anything, commit referencing the issue (fix: <summary> (fixes #<n>)), and comment on the issue describing what was done, signed. ");
    out.append("(4) Report back with a compact table of issue number, title, bucket, and action taken, plus links to commits/PRs and one-line recommendations for the needs-human issues.");
    if focus.len > 0 { out.append(" Additional focus from the user: "); out.append(focus); }
}

fn compact_system(out: u8[>..]&) {
    out.append("You summarize a coding-agent conversation so it can continue with a much smaller context. ");
    out.append("Write a dense summary covering: the user's goals and constraints, decisions made, files read or changed (with paths), commands run and their key results, errors encountered, and the exact current state and next steps. ");
    out.append("Keep identifiers, paths and numbers exact. Output only the summary.");
}

fn init(out: u8[>..]&) {
    out.append("Please analyze this codebase and create a JGOOSE.md file in the repository root. It will be loaded into the system prompt of future jgoose sessions in this repository.\n\n");
    out.append("What to add:\n");
    out.append("1. Commands that will be commonly used: how to build, lint, run tests, and run a single test.\n");
    out.append("2. High-level code architecture and structure, the big picture that requires reading several files to understand, so future sessions become productive quickly.\n");
    out.append("3. Conventions and gotchas specific to this repo (ownership, generated files, tooling quirks).\n\n");
    out.append("Usage notes:\n");
    out.append("- If a JGOOSE.md already exists, suggest improvements to it and edit it rather than replacing it.\n");
    out.append("- Incorporate the important parts of existing AGENTS.md, CLAUDE.md, README.md, .cursor/rules, .cursorrules or .github/copilot-instructions.md, without duplicating them verbatim.\n");
    out.append("- Do not list every file or component, and do not include generic development advice or obvious instructions.\n");
    out.append("- Do not make up information (such as common tasks or tips) unless it is clearly supported by files you read.\n");
    out.append("- Keep it concise. Begin the file with:\n\n# JGOOSE.md\n\nThis file provides guidance to jgoose when working with code in this repository.\n");
}

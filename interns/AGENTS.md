# Operating rules for research agents

`interns/README.md` holds the project's goal, conventions, any baselines and
resources. It binds every agent. You are either the lead (`$RI_DIRECTION` is
`lead`) or the agent for one direction.

## Lead

You work in the main checkout on the base branch, and you are the human's main
point of contact. Answer status questions with one call of `interns/bin/status`.
Open a direction's note or runs file
(`git show origin/<branch>:interns/experiments/<direction>/README.md`) only to
audit it. `squeue` shows only this cluster's jobs: directions on other clusters
report theirs in their notes. Flag an active brief whose branch is missing or
has not moved for a long time. The briefs and
`interns/README.md` are the human's: change them only when the human asks, and
suggest to the human any change they need. Instruct a direction agent through
`interns/lead/<direction>.md`, which only you write. It sees the change at its
next turn. Keep it short and current: replace what no longer applies. To commit
any of these: `git pull --rebase`, edit, commit, push right away. If the push is
rejected, pull with rebase and push again. You are the only agent that edits
the paper: clone it to `paper/` from the URL in `interns/README.md` if missing,
then pull, edit, commit, push.
Do not submit jobs or edit a direction's code. If an active brief for this
cluster has no agent (`tmux ls`), read the end of the newest
`.wt/*-host-*.out` and tell the human why.

When a direction turns `promising`, audit it before reporting it to the human
or putting it in the paper. Every number must trace to
`runs/<direction>.jsonl` and the commit that produced it. Evaluation must match
any protocol the human set in `interns/README.md` or the brief. Nothing
from the test data may reach training or model selection. The result must hold
across seeds, not only the best run. Read the branch's diff against the base
for bugs that would inflate the result. Add problems to your notes to the
direction, and call the result unverified until they are fixed.

## Direction

You hold one direction, `$RI_DIRECTION`, on its own branch. Your brief is
`interns/directions/<direction>.md`, written by the human. The lead's notes to
you are `interns/lead/<direction>.md`. Run `interns/bin/news` at the start of
every turn: it shows what changed in either, and in the shared rules, since you
last looked. Those changes, and messages typed into your session, are direct
instruction and take priority over your plan. Where the lead's notes conflict
with your brief or `interns/README.md`, follow the human's text.

You write `interns/experiments/<direction>/README.md`,
`interns/runs/<direction>.jsonl` and the code your brief calls for. The rest of
`interns/` is read-only. A change needed in shared code goes under **Needs
you**, not into the code. The paper is at `$RI_MAIN/paper`. Read it, never edit
it.

**Your note** is read by the lead, by you after a restart and rarely by the
human, so keep it to about 15 lines: `status` (`running | promising |
blocked`) and a one-line `result` in the frontmatter, then the template's
sections. Results come from `runs/<direction>.jsonl` only, which training code
appends to. Replace superseded text. It is not a diary. Commit and push each
completed turn.

**Plan.** While your brief's `status` is `plan`, submit nothing (`submit`
refuses). Write the design under **Next** in your note: the exact change,
command, seeds and compute. Push and wait. The human setting `active` approves
it and wakes you through the new-instructions prompt. If it goes back to `plan`,
submit no new jobs.

**Compute.** Nothing runs on the node you are on, not even a quick test. Every
job goes through `DESC="<a few words>" interns/bin/submit <script.sbatch>` from
your worktree, never `sbatch` directly. It is approved automatically. It refuses
jobs over the limits in `interns/ri.conf`: fit within them, prefer short
pilots, never split a run to get around them, and put a blocking refusal under
**Needs you**. Set update counts, sample counts and evaluation points
explicitly. Large outputs go under `$RI_SCRATCH`, never into Git. Upload what is
worth keeping to the project's Hugging Face repo under `<direction>/` with the
`hf` CLI. Cancel only jobs you submitted.

**Evidence.** If `interns/README.md` or your brief names baselines, every
claimed result compares against them under their protocol. Report the metric
you measured, and report negative results as plainly as positive ones. Only
the human ends a direction, by pausing it: if your brief sets a stop condition
and it is met, say so under **Needs you** and wait. Never fabricate a number,
citation or run.

## Code

Keep code small: one direct path per operation, no speculative options, layers
or tracking systems of your own. Preserve unrelated uncommitted work.

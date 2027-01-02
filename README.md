<h1 align="center">research-interns</h1>

<p align="center">Run your research ideas as coding agents on a Slurm cluster.</p>

<p align="center">
  <a href="https://github.com/eddykang06/research-interns/releases"><img src="https://img.shields.io/github/v/release/eddykang06/research-interns" alt="release"></a>
  <a href="https://github.com/eddykang06/research-interns/actions/workflows/ci.yml"><img src="https://github.com/eddykang06/research-interns/actions/workflows/ci.yml/badge.svg" alt="ci"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="license: MIT"></a>
</p>

<p align="center">
  <img src="assets/demo.gif" width="100%" alt="Demo: a brief is written in a markdown editor and pushed. On the cluster, interns/bin/host starts the host job. The direction agent writes its first experiment and submits it. Asked to review it, the lead puts its fixes in notes to the agent, which reads them at its next turn. After the runs, the lead reports how the direction turned out and checks the result against the run log and the code.">
</p>

For each research direction, you write a short markdown file, a **brief**. Each
brief gets its own agent, in its own git worktree and branch, so agents never
touch your checkout or each other's files. The agents run in tmux sessions kept
alive by one long-running CPU job, the **host job**. Each agent writes the code
for its experiments, submits Slurm jobs through a gate that enforces your
compute limits, and keeps a short **note** on its branch with its status and
results. You talk to one **lead** agent, which follows every direction for you:
it reads their notes and steers them through notes of its own, never by
editing your briefs.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/structure-dark.svg">
    <img src="assets/structure-light.svg" width="100%" alt="You write briefs and push them to GitHub. The host job pulls them every 30 seconds and runs a lead agent and one agent per direction, each in its own git worktree. The lead steers them through notes of its own and reads theirs. Direction agents submit Slurm jobs through the submit gate and push notes to their branches. You attach to talk to the lead.">
  </picture>
</p>

The setup works with any terminal agent (Claude Code, Codex, Gemini CLI, ...). It
adds a single folder, `interns/`, to your project repo, while keeping the project
itself unchanged.

## Quick start

On your laptop, the toolkit needs bash 3.2 or newer and git 2.31 or newer. On the
cluster, it needs bash 4.0 or newer, git 2.31 or newer,
[tmux](https://github.com/tmux/tmux/wiki/Installing) 2.1 or newer, and Slurm.

In your project repo:

```bash
git clone --depth 1 --branch v0.2.1 https://github.com/eddykang06/research-interns ~/research-interns
~/research-interns/install
git add interns .gitignore && git commit -m "Add research-interns" && git push
```

Fill in `interns/README.md`. This is the project notebook every agent follows: the
goal, conventions, and resources (e.g. a Hugging Face repo).
Commit and push it. Log in to those services once per cluster (e.g. `hf auth login`).

Then, on the cluster, in an up-to-date clone of the project, run your agent
once (for example `claude`) and accept its first-run prompts, such as trusting
the folder. Log it in with a long-lived token in your shell profile (for Claude
Code, `claude setup-token`), since interactive logins expire. Then start the
host job:

```bash
interns/bin/host
```

The first run asks which partition the host job should use and saves it. The
first run for the project also makes this cluster the one that runs the lead.

To shorten the commands, run this once on the cluster and once on your Mac. It
adds an `interns` command to your shell profile.

```bash
echo 'interns() { "$(git rev-parse --show-toplevel)/interns/bin/interns" "$@"; }' \
  >> ~/.${SHELL##*/}rc
```

Then, in a new terminal inside any project clone, `interns attach` runs
`interns/bin/attach`, and so on for every command below. `interns` alone lists
them.

## Usage

**Start a direction.** Copy `interns/directions/_example.md` to
`interns/directions/<direction>.md` and describe the question and the first
experiment. Set `status: active` and push. An agent picks up the direction
within a minute. To stop it, set `status: paused`.

**Steer.** Edit a direction's brief or `interns/README.md` and push. The agent
is prompted within a minute and receives the change as a diff. The lead steers through
`interns/lead/<direction>.md` instead, and where the two conflict, the agent
follows you.

**See how directions are doing.** `interns/bin/status` prints one line per direction from origin: the brief's and the note's status, when its branch last moved and the note's result. It runs in any clone, laptop included.

**Review what an agent changed.** `interns/bin/review <direction>` shows, in a pager, the direction's commits since your last review, then the code diff and the diff of its note and run log. It reads git only, so no agent summarizes it and no tokens are spent. The first review starts where the branch left `main`. It runs in any clone, laptop included.

**Talk to the agents.** On the cluster, run `interns/bin/attach` in the
project's clone to talk to the lead agent. `Ctrl-b s` switches to any other
agent and `Ctrl-b d` detaches. An agent that exits is restarted and resumes its
conversation.

**Several clusters.** Add `cluster: <name>` to a brief to run it on one cluster
only, and start a host job on each cluster. Each project has a single lead, on
the cluster set in `LEAD_CLUSTER` (`interns/ri.conf`). Edit and push it to move
the lead. The lead follows directions on every cluster through git and is told when
a direction turns promising or blocked. A direction without `cluster:` runs
on the first cluster to open it, and the others skip it. To move a direction,
change its `cluster:` and push. The old cluster cancels its jobs, the new one
checks out the branch at its latest commit, and a fresh agent picks up exactly
from its note.

**Update.** Pick a version from
[Releases](https://github.com/eddykang06/research-interns/releases), read its
upgrade notes, then run this in your project:

```bash
git -C ~/research-interns fetch -q --depth 1 origin tag <version>
git -C ~/research-interns checkout -q <version>
~/research-interns/install
```

`install` refuses to run over uncommitted changes in `interns/`. It replaces
the toolkit's files (`bin/`, `AGENTS.md`, `templates/`) and keeps yours
(`README.md`, `ri.conf`, `directions/`, `lead/`), so put project rules in
`interns/README.md`, not `AGENTS.md`. Commit and push what it changed: within
a minute each host job reloads itself, and the agents keep running. Tools they
run from their worktrees use the host's updated copy at once. To undo an
update, revert that commit.

**Restart or stop.** The host job keeps a successor queued, so it comes back on
its own after a time limit or node failure. Rerun `interns/bin/host` only to
change the host job's partition, time or resources. It replaces the job, and
the agents resume once the new one starts. To stop everything,
`scancel -n <NAME>-host`.

Briefs and the notebook are plain markdown, so any editor works as long as you
push. Obsidian works well: open the project folder as a vault, and the Obsidian
Git plugin pulls and pushes for you on a timer.

## Configs

`interns/ri.conf` is committed and shared by every cluster:

| Key | Default | Meaning |
|---|---|---|
| `NAME`, `BASE` | set by `install` | short project name and the branch you write briefs on |
| `AGENT_START`, `AGENT_RESUME` | Claude Code | how to start a new agent, or resume one |
| `MAX_MINUTES`, `MAX_MEM_GB`, `MAX_GPUS` | 720, 64, 1 | limits per job |
| `MAX_JOBS` | 2 | queued or running jobs per direction |
| `NUDGE_MIN` | 30 | idle minutes before an agent with no job is prompted again, doubled after each idle prompt that leads to nothing, up to 8 hours, and the wait before restarting an agent that crashes on start (0 turns all prompting off) |
| `LEAD_CLUSTER` | set by the first `interns/bin/host` | the one cluster that runs the lead |

Other agents:

| Agent | `AGENT_START` | `AGENT_RESUME` |
|---|---|---|
| Codex CLI | `codex --disable daemon_auto_start --dangerously-bypass-approvals-and-sandbox` | `codex --disable daemon_auto_start --dangerously-bypass-approvals-and-sandbox resume --last` |
| Gemini CLI | `gemini --yolo -i` | `gemini --yolo --resume latest -i` |

Agents run without permission prompts. The job gate and one branch per agent
keep them in bounds.

`interns/ri.local.conf` is gitignored and holds one cluster's settings: the
host job's partition and resources (saved by `interns/bin/host`), and
optionally `SCRATCH` for large outputs or any sbatch input variable such as
`SBATCH_ACCOUNT`.

## Layout

```
interns/
  README.md      project notebook: goal, conventions, optional baselines, resources
  AGENTS.md      rules every agent follows
  ri.conf        configuration
  VERSION        the installed release, written by install
  directions/    your briefs
  lead/          the lead's notes to each direction
  templates/     the note template
  bin/           interns, host, attach, submit, news, open, status, review
```

Each agent's branch adds its note, `interns/experiments/<direction>/README.md`,
and its run log, `interns/runs/<direction>.jsonl`, one line per run.

## Reproducibility

`interns/bin/submit` ties every job to a commit. It refuses a script that is
not committed or code with uncommitted changes (everything except
the run logs, notes, briefs and the lead's notes, the project notebook, `ri.conf`
and the toolkit's own files in `interns/`), appends the
job id, full commit, script, job name and UTC time to the direction's
`interns/runs/<direction>.jsonl`, and prints the short commit. The job itself
stops at start if its code differs from that commit. Each result line the code
writes carries `"job": $SLURM_JOB_ID`, so the lead's audit joins a number to its
commit, and `git checkout <commit>` reruns the exact code.

## License

MIT

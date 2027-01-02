<h1 align="center">research-interns</h1>

<p align="center">Run your research ideas as coding agents on a Slurm cluster.</p>

<p align="center">
  <a href="https://github.com/eddykang06/research-interns/releases"><img src="https://img.shields.io/github/v/release/eddykang06/research-interns" alt="release"></a>
  <a href="https://github.com/eddykang06/research-interns/actions/workflows/ci.yml"><img src="https://github.com/eddykang06/research-interns/actions/workflows/ci.yml/badge.svg" alt="ci"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="license: MIT"></a>
</p>

<p align="center">
  <img src="assets/demo.gif" width="100%" alt="Demo: a brief is written in a markdown editor and pushed. On the cluster, interns/bin/host starts the host job. The direction agent writes its first experiment, commits it and submits it. Asked to review it, the lead puts its fixes in notes to the agent, which reads them at its next turn. After the runs, the lead reports how the direction turned out and checks the result against the run log and the code.">
</p>

For each research direction, write a short markdown file, a **brief**. Each
brief gets its own agent, in its own git worktree and branch, so agents never
touch your checkout or each other's files. Agents run in tmux sessions kept
alive by one long-running CPU job, the **host job**. Each agent writes the code
for its experiments, submits Slurm jobs through a gate that enforces your
compute limits, and keeps a short **note** on its branch with its status and
results. You talk to one **lead** agent, which reads every note and steers the
directions through notes of its own. It never edits your briefs.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/structure-dark.svg">
    <img src="assets/structure-light.svg" width="100%" alt="You write briefs and push them to GitHub. The host job pulls them every 30 seconds and runs a lead agent and one agent per direction, each in its own git worktree. The lead steers them through notes of its own and reads theirs. Direction agents submit Slurm jobs through the submit gate and push notes to their branches. You attach to talk to the lead.">
  </picture>
</p>

The setup works with any terminal agent (Claude Code, Codex, Gemini CLI, ...). It
adds one folder, `interns/`, to your project repo and leaves the project itself
unchanged.

## Layout

```
interns/
  README.md       project notebook: goal, conventions, resources
  ri.conf         shared configuration
  directions/     your briefs
  lead/           the lead's notes to each direction
  bin/            commands, such as host and status
```

Each agent's branch adds its note, `interns/experiments/<direction>/README.md`,
and its run log, `interns/runs/<direction>.jsonl`, one line per run.

## Quick start

Requirements:

- **Laptop** (macOS, Linux or WSL): bash 3.2 or newer, git 2.31 or newer
- **Cluster**: bash 4.2 or newer, git 2.31 or newer, [tmux](https://github.com/tmux/tmux/wiki/Installing) 2.1 or newer, Slurm

1. On your laptop, in your project repo, install the toolkit:

   ```bash
   git clone --depth 1 --branch v0.3.0 https://github.com/eddykang06/research-interns ~/research-interns
   ~/research-interns/install
   ```

2. Fill in `interns/README.md` with the goal, conventions and resources, such as
   a Hugging Face repo. Then commit and push:

   ```bash
   git add interns .gitignore && git commit -m "Add research-interns" && git push
   ```

3. On the cluster, in an up-to-date clone of the project, run your agent once
   (for example `claude`) and accept its first-run prompts, such as trusting the
   folder. Log in with a long-lived token in your shell profile (for Claude Code,
   `claude setup-token`), since interactive logins expire. Log in to any services
   your notebook names, such as `hf auth login`.

4. Start the host job:

   ```bash
   interns/bin/host
   ```

   The first run asks for the partition the host job should use and saves it.
   The first host job for a project also makes that cluster the one that runs the
   lead.

`install` also adds an `interns` command to your shell profile. In a new terminal
inside any project clone, `interns` alone lists the commands, and `interns status`
runs `interns/bin/status`.

## Usage

**Start a direction.** Copy `interns/directions/_example.md` to
`interns/directions/<direction>.md`, describe the question and the first
experiment, set `status: active`, and push. An agent picks it up within a minute.
Set `status: paused` to stop it.

**Steer.** Edit a brief or `interns/README.md` and push. The agent is prompted
within a minute and receives the change as a diff. The lead steers through
`interns/lead/<direction>.md`. Where its notes and your brief conflict, the agent
follows your brief.

**Check progress.** `interns status` prints one line per direction from origin:
the brief's status, the note's status, when the branch last moved, and the note's
result. It works in any clone, laptop included.

**Review.** `interns review <direction>` pages through the direction's commits
since your last review, then the code diff and the diff of its note and run log.
It reads git only, so no tokens are spent. The first review starts where the
branch left `main`.

**Talk to the lead.** On the cluster, run `interns attach` in the project's clone.
`Ctrl-b s` switches to another agent and `Ctrl-b d` detaches. An agent that exits
restarts and resumes its conversation.

**Use several clusters.** Add `cluster: <name>` to a brief to run it on one
cluster only, and start a host job on each cluster. The lead runs on the cluster
named by `LEAD_CLUSTER` in `interns/ri.conf`, and follows every direction through
git. Change `LEAD_CLUSTER` and push to move the lead. A direction without
`cluster:` runs on the first cluster to open it. To move a direction, change its
`cluster:` and push. The old cluster cancels its jobs, and the new one resumes
from the note.

**Update.** Pick a version from
[Releases](https://github.com/eddykang06/research-interns/releases), read its
upgrade notes, then run:

```bash
git -C ~/research-interns fetch -q --depth 1 origin tag <version>
git -C ~/research-interns checkout -q <version>
~/research-interns/install
```

`install` refuses to run over uncommitted changes in `interns/`. It replaces the
toolkit's files (`bin/`, `AGENTS.md`, `templates/`, `VERSION`) and keeps yours
(`README.md`, `ri.conf`, `directions/`, `lead/`), so put project rules in
`interns/README.md`, not `AGENTS.md`. Commit and push the result. Each host job
reloads within a minute, and the agents keep running. To undo an update, revert
that commit.

**Restart or stop.** The host job queues a successor, so it comes back on its own
after its time limit or a node failure. Rerun `interns/bin/host` only to change
its partition, time or resources. That replaces the job, and the agents resume
when it starts. To stop everything, run `scancel -n <NAME>-host`, with `NAME` from
`interns/ri.conf`.

Briefs and the notebook are plain markdown, so any editor works as long as you
push.

## Configuration

`interns/ri.conf` is committed and shared by every cluster. These are the settings
you are most likely to change:

| Key | Default | Meaning |
|---|---|---|
| `NAME`, `BASE` | set by `install` | project name, and the branch you write briefs on |
| `AGENT_START`, `AGENT_RESUME` | Claude Code | command to start a new agent, or resume one |
| `MAX_MINUTES`, `MAX_MEM_GB`, `MAX_GPUS` | 720, 64, 1 | limits per job |
| `MAX_JOBS` | 2 | queued or running jobs per direction |
| `NUDGE_MIN` | 30 | idle minutes before an agent with no job is prompted again, doubling after each idle prompt that leads nowhere (0 turns prompting off) |
| `LEAD_CLUSTER` | set by the first `interns/bin/host` | the cluster that runs the lead |

To run another agent, set `AGENT_START` and `AGENT_RESUME` to:

| Agent | `AGENT_START` | `AGENT_RESUME` |
|---|---|---|
| Codex CLI | `codex --disable daemon_auto_start --dangerously-bypass-approvals-and-sandbox` | `codex --disable daemon_auto_start --dangerously-bypass-approvals-and-sandbox resume --last` |
| Gemini CLI | `gemini --yolo -i` | `gemini --yolo --resume latest -i` |

Agents run without permission prompts. The job gate and one branch per agent keep
them in bounds.

`interns/ri.local.conf` is gitignored and holds one cluster's settings: the host
job's partition and resources, saved by `interns/bin/host`, and optionally
`SCRATCH` for large outputs or any sbatch input such as `SBATCH_ACCOUNT`.

## Reproducibility

`interns/bin/submit` ties every job to a commit. It refuses to submit a script or
code with uncommitted changes, except files in `interns/`. It records the job id,
commit, script, job name and UTC time in the direction's
`interns/runs/<direction>.jsonl`, and prints the short commit. The job stops at
start if its code differs from that commit. Result lines carry
`"job": $SLURM_JOB_ID`, so each result maps to its commit, and
`git checkout <commit>` reruns the exact code.

## License

MIT

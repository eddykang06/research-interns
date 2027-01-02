#!/usr/bin/env bash
# tests/smoke.sh: installs into a scratch project with a fake Slurm and a dummy
# agent, and checks install, host's first-run setup, one cycle of the host job
# (lead, start, successor, pause), open, submit and news. Run from anywhere;
# exits non-zero on the first failure.
set -euo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
unset TMUX   # else tmux ignores TMUX_TMPDIR and uses the caller's server
export HOME=$T PATH="$T/fake:$PATH" TMUX_TMPDIR=$T SHELL=/bin/bash
# Host loops outlive the script that started them, so every exit kills them and
# waits for them to stop writing before $T is removed.
trap 'kill $(jobs -p) 2>/dev/null || :; wait 2>/dev/null || :; tmux -L my-project-v2 kill-server 2>/dev/null || :; rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir "$T/fake"
# shellcheck disable=SC2016  # expands in the fake, not here
printf '#!/bin/sh\necho "$@" "${SBATCH_TIMELIMIT:-}" >> "$HOME/sbatch.log"; case "$*" in *--wrap*) ;; *) cat > "$HOME/sbatch.in" ;; esac; echo 42\n' > "$T/fake/sbatch"
printf '#!/bin/sh\necho "ClusterName = test"\n' > "$T/fake/scontrol"
printf '#!/bin/sh\nprintf "short 12:00:00\\nlong* 7-00:00:00\\n"\n' > "$T/fake/sinfo"
printf '#!/bin/sh\n' > "$T/fake/squeue"
chmod +x "$T"/fake/*

git config --global user.name test; git config --global user.email test@example.com
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/My_Project.v2" 2>/dev/null
cd "$T/My_Project.v2"
git commit -q --allow-empty -m init && git push -q origin main

[[ -z $("$SRC/install" 2>&1 >/dev/null) ]] || fail "a fresh install printed on stderr"
grep -qx 'NAME=my-project-v2' interns/ri.conf || fail "install did not set a clean NAME"
grep -qx '.wt/' .gitignore || fail "install did not update .gitignore"
# install reads the branch of a repo with no commits yet, such as a new one or a
# fresh clone of an empty one, and on a detached HEAD refuses before writing anything.
git init -q -b main "$T/empty"
"$SRC/install" "$T/empty" > /dev/null || fail "install failed in a repo with no commits"
[[ $(grep -E '^(NAME|BASE)=' "$T/empty/interns/ri.conf" | xargs) == "NAME=empty BASE=main" ]] || fail "install in a repo with no commits did not set NAME and BASE"
git clone -q "$T/origin.git" "$T/detached" && git -C "$T/detached" checkout -q --detach
"$SRC/install" "$T/detached" > /dev/null 2>&1 && fail "install ran on a detached HEAD"
[[ -e $T/detached/interns ]] && fail "install on a detached HEAD left interns/"
rm -rf "$T/empty" "$T/detached"
git add -A && git commit -q -m install
# Reinstall replaces the toolkit's files and keeps the project's. ghost is the
# lead's notes to a direction with no brief, written like an active brief: it
# must never be treated as one.
mkdir interns/lead; sed 's/status: paused/status: active/' interns/directions/_example.md > interns/lead/ghost.md
for f in interns/AGENTS.md interns/templates/experiment.md interns/README.md interns/ri.conf interns/directions/_example.md interns/lead/ghost.md; do echo "# local edit" >> "$f"; done
git add -A && git commit -q -m "local edits"
err=$("$SRC/install" 2>&1 >/dev/null) || fail "reinstall failed: $err"
[[ -z $err ]] || fail "a reinstall printed on stderr: $err"
for f in AGENTS.md templates/experiment.md; do cmp -s "interns/$f" "$SRC/interns/$f" || fail "reinstall did not replace $f"; done
for f in README.md ri.conf directions/_example.md lead/ghost.md; do tail -n1 "interns/$f" | grep -qx '# local edit' || fail "reinstall overwrote $f"; done

# `interns <command> [args]` runs interns/bin/<command> with those arguments, and
# `interns` alone lists the commands, not the helpers. Copies of the scripts
# that print how they were run stand in for them.
cmds="attach host news open review status submit"
[[ $(interns/bin/interns | sed 1d | xargs) == "$cmds" ]] || fail "interns did not list the commands: $(interns/bin/interns)"
cp -R interns/bin "$T/bin"
for c in $cmds; do
  # shellcheck disable=SC2016  # expands in the copy, not here
  sed -i '1a echo "${0##*/} $# $*"; exit' "$T/bin/$c"
  out=$("$T/bin/interns" "$c" demo 'two words') || fail "interns $c failed: $out"
  [[ $out == "$c 2 demo two words" ]] || fail "interns $c did not run $c with its arguments: $out"
done
"$T/bin/interns" lib.sh 2>/dev/null && fail "interns ran a helper"
# install adds the interns command to the shell profile once (it has run twice),
# and the host's first run adds it on a cluster. It runs the current clone's commands.
[[ $(grep -c '^interns()' "$T/.bashrc") == 1 ]] || fail "install did not add the interns command once: $(cat "$T/.bashrc")"
[[ $(bash -c '. ~/.bashrc && interns') == "usage: interns "* ]] || fail "the interns command in ~/.bashrc did not run interns"
rm "$T/.bashrc"

brief() { sed "s/status: paused/status: $2/" interns/directions/_example.md > "interns/directions/$1.md"; }
brief demo active; brief two 'active  '; brief 'Not a name' active; brief typo Active
# demo--x's job names would start with demo's (my-project-v2-demo--), and lead
# is the lead's session: neither is a direction.
brief demo--x active; brief lead active
git add -A && git commit -q -m setup && git push -q origin main

echo | interns/bin/host > /dev/null
grep -qx 'HOST_PARTITION=long' interns/ri.local.conf || fail "host did not pick the longest partition"
[[ $(grep -c '^interns()' "$T/.bashrc") == 1 ]] || fail "host's first run did not add the interns command"
git show origin/main:interns/ri.conf | grep -qx 'LEAD_CLUSTER=test' || fail "host did not claim the lead for its cluster"

# Host cycles with a dummy agent: the lead and active briefs start and a
# successor is queued; pausing or deleting a brief stops its agent; an agent
# that exits starts fresh until it has been seen running, and resumes after.
# agents.log records each launch.
for a in START RESUME; do
  # shellcheck disable=SC2016  # expands in the agent's shell, not here
  printf 'AGENT_%s="echo %s \\$RI_DIRECTION >> %s/agents.log; sleep 600 #"\n' $a ${a,,} "$T"
done >> interns/ri.local.conf
cycle() {
  SLURM_JOB_ID=7 interns/bin/host.sbatch > "$T/host.log" 2>&1 & local pid=$!
  for _ in $(seq 50); do grep -q "$1" "$T/host.log" && break; sleep 0.2; done
  kill "$pid"
}
up() { tmux -L my-project-v2 has-session -t "=$1" 2>/dev/null; }
launches() {  # launches <n>: agents.log once it has n lines
  for _ in $(seq 50); do (( $(cat "$T/agents.log" 2>/dev/null | wc -l) >= $1 )) && break; sleep 0.2; done
  cat "$T/agents.log"
}
cycle "typo.md"   # the last brief listed
for s in lead demo two; do up $s || fail "host did not start $s"; done
up ghost && fail "host started an agent for the lead's notes"
grep -q ghost "$T/host.log" && fail "host read the lead's notes as a brief"
grep -q afterany:7 "$T/sbatch.log" || fail "host did not queue a successor"
grep -q "wrap exec bash $PWD/interns/bin/host.sbatch" "$T/sbatch.log" || fail "host job does not run host.sbatch from disk"
grep -q usage "$T/host.log" && fail "host tried to open a brief with an invalid name"
grep -q "ignoring interns/directions/Not a name.md" "$T/host.log" || fail "host did not report a brief with an invalid name"
grep -q "ignoring interns/directions/typo.md: status is 'Active'" "$T/host.log" || fail "host did not report an unknown status"
for s in demo--x lead; do grep -q "ignoring interns/directions/$s.md" "$T/host.log" || fail "host did not refuse a brief named $s"; done
up demo--x && fail "host started demo--x"
grep -q "ignoring.*_example" "$T/host.log" && fail "host reported the example brief"
[[ $(launches 3 | sort) == $'start demo\nstart lead\nstart two' ]] || fail "first launches were not fresh starts"
brief demo paused; git rm -q interns/directions/two.md
git commit -qam "pause demo, delete two" && git push -q origin main
tmux -L my-project-v2 send-keys -t =lead: C-c
cycle "stopped two"
if up demo || up two; then fail "pausing or deleting a brief did not stop its agent"; fi
grep -q "lead had exited" "$T/host.log" || fail "host did not notice the lead exit"
up lead || fail "host did not relaunch the lead"
[[ $(launches 4 | tail -n1) == "start lead" ]] || fail "a lead never seen running was not started fresh"

# An update pulled from origin reloads the running host in place: the lead keeps
# running, and the reloaded host acts on the same update (demo active again).
# An update with a syntax error is not loaded.
update() {  # update <shell command>: run it in a fresh clone, commit, push
  git clone -q "$T/origin.git" "$T/u" && (cd "$T/u" && eval "$1" && git commit -qam update && git push -q) && rm -rf "$T/u"
}
update 'echo "# updated" >> interns/bin/submit; sed -i "s/status: paused/status: active/" interns/directions/demo.md'
n=$(grep -c afterany "$T/sbatch.log")
pane() { tmux -L my-project-v2 list-panes -t "=$1:" -F '#{pane_pid}'; }
lead=$(pane lead)
cycle "started demo"
[[ $(pane lead) == "$lead" ]] || fail "reload restarted the lead's process"
grep -q "reloading" "$T/host.log" || fail "host did not reload after an update"
[[ $(grep -c afterany "$T/sbatch.log") == $((n+1)) ]] || fail "reload queued another successor"
[[ $(launches 5 | tail -n1) == "start demo" ]] || fail "reload relaunched an agent: $(tail -n2 "$T/agents.log")"
update 'echo "if" >> interns/bin/host.sbatch'
cycle "typo.md"
grep -q "not reloading" "$T/host.log" || fail "host loaded an update with a syntax error"
if ! up lead || ! up demo; then fail "a broken update stopped the agents"; fi
update "sed -i '\$d' interns/bin/host.sbatch"; git pull -q

# Both agents have now been seen running, so after an exit they resume.
for s in lead demo; do tmux -L my-project-v2 send-keys -t "=$s:" C-c; done
cycle "started demo"
[[ $(launches 7 | tail -n2 | sort) == $'resume demo\nresume lead' ]] || fail "agents seen running were not resumed: $(tail -n2 "$T/agents.log")"

# A brief whose branch already exists (opened on another cluster, or before a
# fresh clone) is not opened again unless it is pinned to this cluster; then its
# branch is checked out and its agent starts fresh, also after .wt/ is lost.
git push -q origin main:refs/heads/agent/taken
brief taken active; git add -A && git commit -q -m taken && git push -q origin main
cycle "taken runs on another cluster"
grep -q "taken runs on another cluster; to move it here, set cluster: test" "$T/host.log" || fail "host did not report a direction held elsewhere"
up taken && fail "host started a direction whose branch another cluster holds"
sed -i 's/^cluster:$/cluster: test/' interns/directions/taken.md; git commit -qam pin && git push -q origin main
cycle "started taken"
[[ $(git -C .wt/taken branch --show-current) == agent/taken ]] || fail "open did not check out the existing branch"
[[ $(launches 8 | tail -n1) == "start taken" ]] || fail "a reopened direction did not start fresh"
tmux -L my-project-v2 kill-session -t =taken; rm -rf .wt/taken
cycle "started taken"
up taken || fail "a direction whose worktree was lost was not reopened"
[[ $(launches 9 | wc -l) == 9 ]] || fail "a reopened direction launched more than once"
tmux -L my-project-v2 kill-session -t =taken
# Work pushed to the branch from another cluster reaches the existing worktree
# before its agent restarts.
git clone -q -b agent/taken "$T/origin.git" "$T/other" && (cd "$T/other" && echo x > moved.txt && git add moved.txt && git commit -q -m "work elsewhere" && git push -q)
rm -rf "$T/other"
cycle "started taken"
[[ -f .wt/taken/moved.txt ]] || fail "a restarted agent did not get the work pushed to its branch"
# Killing the session before the agent's shell runs its command loses this
# launch, and the launch count below comes up one short.
[[ $(launches 10 | wc -l) == 10 ]] || fail "the direction with work pushed elsewhere did not restart"
tmux -L my-project-v2 kill-session -t =taken
git rm -q interns/directions/taken.md && git commit -q -m untaken && git push -q origin main

# A local commit in the main checkout stops it taking updates: the host says so.
git commit -q --allow-empty -m stray; update 'echo "# x" >> interns/README.md'
cycle "cannot fast-forward"
grep -q "cannot fast-forward $PWD to origin/main" "$T/host.log" || fail "host did not report a main checkout that cannot update"
git reset -q --hard HEAD~1 && git pull -q

CLUSTER=elsewhere cycle "stopped lead"   # a second cluster runs no lead
up lead && fail "a cluster other than LEAD_CLUSTER kept the lead"
[[ $(launches 10 | wc -l) == 10 ]] || fail "a cluster other than LEAD_CLUSTER launched an agent"

# Two clusters opening one direction: the push that loses removes its worktree
# and branch and fails, and a win commits a message naming its cluster. A
# pre-receive hook stands in for the cluster that pushed first.
# shellcheck disable=SC2016  # expands in the fake or the watched command, not here
printf '#!/bin/sh\nwhile read o n r; do [ "$r" = refs/heads/agent/race ] && exit 1; done; exit 0\n' > "$T/origin.git/hooks/pre-receive"
chmod +x "$T/origin.git/hooks/pre-receive"
brief race active; git add -A && git commit -q -m race && git push -q origin main
out=$(interns/bin/open race 2>&1) && fail "open succeeded although its push lost"
grep -q "another cluster opened race first" <<< "$out" || fail "open did not say it lost the race: $out"
if [[ -d .wt/race ]] || git rev-parse -q --verify refs/heads/agent/race > /dev/null; then fail "a lost open left its worktree or branch"; fi
rm "$T/origin.git/hooks/pre-receive"
git rm -q interns/directions/race.md && git commit -q -m unrace && git push -q origin main
git log -1 --format=%s origin/agent/demo | grep -qx "demo: open direction on test" || fail "open's commit did not name its cluster"

cd .wt/demo
[[ -f interns/experiments/demo/README.md ]] || fail "open did not create the report"

job() { printf '#!/bin/bash\n'; tr '|' '\n' <<< "$1" | sed 's/^/#SBATCH /'; }   # | separates header lines
jobc() { job "$1" > "$2"; git add "$2"; git commit -q --allow-empty -m "$2"; }   # submit refuses a script that is not committed
jobc "--time=1:00:00|--mem=8G" ok.sbatch
DESC=ok interns/bin/submit ok.sbatch | grep -q 'submitted 42' || fail "submit refused a valid job"
# Trailing comments are not options; a GPU count is read from any gpu[:type][:count] entry.
for h in "--time=60  # not -t 13:00:00 nor --time=99999|--mem=8G # peak 5G" "--time=60|--mem=8G|--gres=gpu:1,vram:48G" \
         "--time=60|--mem=8G|--gres=gpu:l40s:1" "--time=60|--mem=8G|--gres=vram:48G,gpu:1" "--time=60|--mem=8G|--gres=gpu"; do
  jobc "$h" ok.sbatch; DESC=ok interns/bin/submit ok.sbatch > /dev/null 2>&1 || fail "submit refused: $h"
done
SBATCH_TIMELIMIT=13:00:00 DESC=ok interns/bin/submit ok.sbatch > /dev/null
grep -q 13:00:00 "$T/sbatch.log" && fail "submit passed SBATCH_TIMELIMIT through"
# A job is tied to a commit: submit refuses an untracked script and uncommitted
# code, records the commit, and the job stops if the code changed before it started.
job "--time=60|--mem=8G" > untracked.sbatch
out=$(DESC=x interns/bin/submit untracked.sbatch 2>&1) && fail "submit accepted an untracked script"
grep -q "not tracked" <<< "$out" || fail "submit did not say the script is untracked: $out"
printf '#!/bin/bash\n#SBATCH --time=60\n#SBATCH --mem=8G\necho ran\n' > run.sbatch
echo "v1" > train.py; git add run.sbatch train.py; git commit -q -m "run"
echo "v2" > train.py
out=$(DESC=x interns/bin/submit run.sbatch 2>&1) && fail "submit accepted uncommitted code"
grep -q "uncommitted" <<< "$out" || fail "submit did not say the code is uncommitted: $out"
git commit -q -am "train v2"
out=$(DESC=x interns/bin/submit run.sbatch) || fail "submit refused committed code"
grep -q " at $(git rev-parse --short=7 HEAD)\$" <<< "$out" || fail "submit did not print the short commit: $out"
line=$(tail -n1 interns/runs/demo.jsonl)
for f in '"job":42' "\"commit\":\"$(git rev-parse HEAD)\"" '"script":"run.sbatch"' '"name":"my-project-v2-demo--' '"submitted":"20'; do
  grep -qF "$f" <<< "$line" || fail "run line lacks $f: $line"
done
# The guard sits after the #SBATCH header, where Slurm still reads the limits, and before the first command.
cmp -s <(head -n3 "$T/sbatch.in") <(head -n3 run.sbatch) || fail "sbatch did not receive the header first"
grep -q 'diff --quiet' <(sed -n 4p "$T/sbatch.in") || fail "the guard is not the line after the header"
cmp -s <(sed -n '5,$p' "$T/sbatch.in") <(sed -n '4,$p' run.sbatch) || fail "the guard changed the script's commands"
[[ $(cd / && bash "$T/sbatch.in") == ran ]] || fail "the job did not run on the committed code"
echo "note" >> interns/experiments/demo/README.md; echo "rule" >> interns/README.md
[[ $(cd / && bash "$T/sbatch.in") == ran ]] || fail "a note edit stopped the job"
echo "v3" > train.py
out=$(cd / && bash "$T/sbatch.in" 2>&1) && fail "the job ran after a code edit"
grep -q "code changed since commit" <<< "$out" || fail "the job did not say why it stopped: $out"
git checkout -q -- train.py interns/experiments/demo/README.md interns/README.md
bad() { git add bad.sbatch; git commit -q --allow-empty -m bad; if DESC=x interns/bin/submit bad.sbatch > /dev/null 2>&1; then fail "submit accepted: $1"; fi; }
for h in "--mem=8G" "--time=13:00:00|--mem=8G" "--time=60|--mem=100G" "--time=60|--mem=8G|--array=1-2" \
         "--time=0|--mem=8G" "--time=60|--mem=0" "--time=60|--mem=8G --time=13:00:00" "--time=13:00:00 # 1 h|--mem=8G" \
         "--time=60|--mem=8G|--gres=gpu:2,vram:48G" "--time=60|--mem=8G|--gres=gpu:l40s:2" "--time=60|--mem=8G|--gres=vram:48G,gpu:2" \
         "--time=60|--mem=8G|--gres=gpu:1:x"; do
  job "$h" > bad.sbatch; bad "$h"
done
{ job "--time=13:00:00|--mem=8G"; echo hostname; echo "#SBATCH --time=60"; } > bad.sbatch; bad "#SBATCH after a command"
echo MAX_GPUS=0 >> "$T/My_Project.v2/interns/ri.local.conf"   # a gpu without a count is one GPU
for g in gpu gpu:l40s; do job "--time=60|--mem=8G|--gres=$g" > bad.sbatch; bad "--gres=$g with MAX_GPUS=0"; done
sed -i '$d' "$T/My_Project.v2/interns/ri.local.conf"
interns/bin/news | grep -q 'full text' || fail "news printed nothing on first run"
[[ -z $(interns/bin/news) ]] || fail "news repeated itself"

# The lead's notes reach the one direction they are for: in full the first
# time, then as diffs, alongside the human's brief edits; deleting them is
# silent, and notes written again come in full.
push() {  # push <message> <shell command>: run it in the main checkout, commit, push
  (cd "$T/My_Project.v2" && git pull -q --rebase && eval "$2" && git add -A interns && git commit -q -m "$1" && git push -q origin main)
}
note() { printf '%s\n' "$2" >> "interns/lead/$1.md"; }
news() { out=$(interns/bin/news); }
has() { grep -qF -- "$1" <<< "$out" || fail "$2: news printed: $out"; }
hasnt() { if grep -qF -- "$1" <<< "$out"; then fail "$2: news printed: $out"; fi; }
push "note two" 'note two "only for two"'
news; [[ -z $out ]] || fail "news showed another direction's notes: $out"
push "note demo" 'note demo "use 5 seeds"'
news; has "### interns/lead/demo.md (full text)" "the first notes were not shown in full"; has "use 5 seeds" "the notes' text was missing"
hasnt "only for two" "news leaked another direction's notes"; hasnt interns/directions "news showed an unchanged brief"
push "note and brief" 'note demo "drop alpha 10"; echo "Also try lasso." >> interns/directions/demo.md'
news; has "+drop alpha 10" "an edit to the notes was not shown as a diff"; hasnt "(full text)" "an edit was shown in full"
has "+Also try lasso." "a brief edit pushed with the notes was missing"
news; [[ -z $out ]] || fail "news repeated the notes: $out"
push "unnote" 'git rm -q interns/lead/demo.md'
news; [[ -z $out ]] || fail "news reported deleted notes: $out"
push "renote" 'note demo "start over"'
news; has "### interns/lead/demo.md (full text)" "notes written again were not shown in full"; hasnt "use 5 seeds" "old notes came back"

# Tools run from a worktree are the main checkout's copy.
echo 'echo main-copy-ran' >> "$T/My_Project.v2/interns/bin/status"
interns/bin/status 2>&1 | grep -qx main-copy-ran || fail "a worktree ran its own, possibly stale, copy of a tool"
git -C "$T/My_Project.v2" checkout -q interns/bin/status

# status prints one line per direction from origin: the brief's and the note's
# status, the note's result, and paused briefs as paused. Files starting with _
# are skipped. A failed fetch says so on stderr and still shows the last fetch.
push "nap" 'sed "s/status: active/status: paused/" interns/directions/demo.md > interns/directions/nap.md'
mkdir -p interns/experiments/demo
printf -- '---\nstatus: promising\nresult: 0.412 val loss vs 0.455 baseline\n---\n' > interns/experiments/demo/README.md
git add -A interns && git commit -q -m "note" && git push -q origin HEAD:agent/demo
out=$(interns/bin/status 2>&1) || fail "status failed: $out"
grep -qE '^demo +active +promising .*0.412 val loss vs 0.455 baseline$' <<< "$out" || fail "status did not show the promising note: $out"
grep -qE '^nap +paused' <<< "$out" || fail "status did not show a paused brief as paused: $out"
grep -q _example <<< "$out" && fail "status listed the example brief: $out"
# macOS has no timeout: status still fetches there. $T/nt holds every command but timeout.
mkdir "$T/nt"; for f in /usr/bin/* /bin/*; do [[ ${f##*/} == timeout ]] || ln -sf "$f" "$T/nt/"; done
update 'brief far paused && git add interns/directions/far.md'
out=$(PATH="$T/nt" interns/bin/status 2>&1) || fail "status failed without timeout: $out"
grep -qE '^far +paused' <<< "$out" || fail "status did not fetch without timeout: $out"
mv "$T/origin.git" "$T/gone.git"
out=$(interns/bin/status 2>&1) || fail "status failed without origin: $out"
grep -q "could not fetch" <<< "$out" || fail "status did not report a failed fetch: $out"
grep -qE '^demo +active +promising' <<< "$out" || fail "status did not show the last fetched state: $out"
mv "$T/gone.git" "$T/origin.git"

# review shows an agent's new code once, then says nothing is new.
echo "print('v2')" > train.py
git add train.py && git commit -q -m "agent change" && git push -q origin HEAD:agent/demo
out=$(interns/bin/review demo 2>&1) || fail "review failed: $out"
grep -q "+print('v2')" <<< "$out" || fail "review did not show the agent's new code: $out"
out=$(interns/bin/review demo 2>&1) || fail "second review failed: $out"
grep -q "nothing new" <<< "$out" || fail "a second review did not say nothing is new: $out"

# Wake-ups: an agent is prompted once its screen is still and a job of its ended
# or its instructions changed, not on a timer while a job is queued or running.
# The fake squeue lists a job of demo while $T/job exists and counts its calls.
# RI_CYCLE and RI_MINUTE shorten the loop: nudges come after 3 s, not 3 minutes.
cat > "$T/fake/squeue" <<'SQ'
#!/bin/sh
case "$*" in *%j*) echo x >> "$HOME/squeue.calls"; [ -f "$HOME/job" ] && { case "$*" in *%i*) printf '99 ';; esac; echo my-project-v2-demo--0101-0000--pilot; } ;; esac
exit 0
SQ
# shellcheck disable=SC2016  # expands in the fake or the watched command, not here
printf '#!/bin/sh\necho "$@" >> "$HOME/scancel.log"; rm -f "$HOME/job"\n' > "$T/fake/scancel"; chmod +x "$T/fake/scancel"
echo NUDGE_MIN=3 >> "$T/My_Project.v2/interns/ri.local.conf"
watch() {  # watch <seconds> <log pattern> [shell command]: run the host loop; the command runs once it has seen two cycles
  : > "$T/squeue.calls"
  (cd "$T/My_Project.v2" && RI_CYCLE=1 RI_MINUTE=1 SLURM_JOB_ID=7 exec interns/bin/host.sbatch > "$T/host.log" 2>&1) & local pid=$!
  for _ in $(seq 50); do (( $(wc -l < "$T/squeue.calls") >= 2 )) && break; sleep 0.2; done
  [[ -z ${3:-} ]] || eval "$3"
  for _ in $(seq $(( $1 * 5 ))); do grep -q "$2" "$T/host.log" && break; sleep 0.2; done
  kill "$pid"; grep -q "$2" "$T/host.log"
}
touch "$T/job"
watch 8 "nudged demo" && fail "a queued job did not hold back the idle nudge: $(grep nudged "$T/host.log")"
watch 8 "nudged demo: a job ended" "rm '$T/job'" || fail "a job's end did not wake the agent: $(tail -n3 "$T/host.log")"
grep -q "nudged demo: idle" "$T/host.log" && fail "the idle nudge fired before the job's end"
touch "$T/job"
watch 8 "nudged demo: new instructions" 'push "steer" "echo Try more. >> interns/directions/demo.md"' || fail "a pushed brief edit did not wake the agent: $(tail -n3 "$T/host.log")"
# A brief edit that arrives together with a toolkit update, which reloads the host, still wakes the agent.
watch 8 "nudged demo: new instructions" 'push "steer, update" "echo More. >> interns/directions/demo.md; echo \"# u\" >> interns/bin/submit"' || fail "a reload lost a pending wake-up: $(tail -n3 "$T/host.log")"
grep -q reloading "$T/host.log" || fail "the update did not reload the host"
rm "$T/job"
watch 8 "nudged demo: idle" || fail "an agent with no job was not nudged when idle: $(tail -n3 "$T/host.log")"

# The lead is told when a direction's note turns promising or blocked, whichever
# cluster it runs on, once its screen is still.
# shellcheck disable=SC2016  # expands in the fake or the watched command, not here
watch 10 "nudged lead: demo is now blocked. " 'git clone -q -b agent/demo "$T/origin.git" "$T/n" && (cd "$T/n" && sed -i "s/^status: promising/status: blocked/" interns/experiments/demo/README.md && git commit -qam blocked && git push -q); rm -rf "$T/n"' || fail "the lead was not told a direction turned blocked: $(tail -n3 "$T/host.log")"
tmux -L my-project-v2 capture-pane -p -t =lead: | grep -qF "demo is now blocked. Follow interns/AGENTS.md." || fail "the lead's session did not get the message"

# Idle nudges back off: with NUDGE_MIN 3 s the first idle nudge comes after 3 s
# and the next, whose count starts after the prompt echoes, not before 7 s.
nudges() { grep -c "nudged demo: idle" "$T/host.log" || :; }
: > "$T/squeue.calls"
(cd "$T/My_Project.v2" && RI_CYCLE=1 RI_MINUTE=1 SLURM_JOB_ID=7 exec interns/bin/host.sbatch > "$T/host.log" 2>&1) & pid=$!
for _ in $(seq 100); do (( $(nudges) >= 1 )) && break; sleep 0.2; done
(( $(nudges) == 1 )) || { kill "$pid"; fail "no first idle nudge"; }
sleep 6; (( $(nudges) == 1 )) || { kill "$pid"; fail "an idle nudge came again before the doubled wait"; }
for _ in $(seq 100); do (( $(nudges) >= 2 )) && break; sleep 0.2; done
kill "$pid"; (( $(nudges) == 2 )) || fail "no second idle nudge after the doubled wait"

# An agent that exits right after starting is held for NUDGE_MIN minutes (3 s here)
# before its next start, instead of relaunching every cycle.
for a in START RESUME; do
  # shellcheck disable=SC2016  # expands in the agent's shell, not here
  printf 'AGENT_%s="echo %s \$RI_DIRECTION >> %s/agents.log; if [ \$RI_DIRECTION = crashy ]; then true; else sleep 600; fi #"\n' $a ${a,,} "$T"
done >> "$T/My_Project.v2/interns/ri.local.conf"
push "crashy" 'brief crashy active'
starts() { grep -c "^[a-z]* crashy" "$T/agents.log" || :; }
(cd "$T/My_Project.v2" && RI_CYCLE=1 RI_MINUTE=1 SLURM_JOB_ID=7 exec interns/bin/host.sbatch > "$T/host.log" 2>&1) & pid=$!
for _ in $(seq 50); do grep -q "crashy exited right after starting" "$T/host.log" && break; sleep 0.2; done
sleep 1.5; [[ $(starts) == 1 ]] || fail "a crashing agent was restarted within its hold: $(grep crashy "$T/agents.log")"
for _ in $(seq 50); do (( $(starts) >= 2 )) && break; sleep 0.2; done
kill "$pid"; [[ $(starts) == 2 ]] || fail "a held agent was not started again after its hold: $(grep crashy "$T/agents.log")"

# A direction whose brief moved to another cluster has its jobs here cancelled.
touch "$T/job"
push "move demo" "sed -i 's/^cluster:.*/cluster: elsewhere/' interns/directions/demo.md"
watch 8 "cancelled demo's jobs here: it moved to elsewhere" || fail "a moved direction's jobs were not cancelled: $(tail -n3 "$T/host.log")"
[[ $(cat "$T/scancel.log") == 99 ]] || fail "scancel was not given the job: $(cat "$T/scancel.log")"

echo "smoke test passed"

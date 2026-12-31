#!/usr/bin/env bash
# host.sbatch: the host job. Submit it with interns/bin/host, which sets its
# name, partition, time and resources from the config.
#
# On the project's tmux server it keeps the lead agent in session `lead`, in the
# main checkout if this is the project's LEAD_CLUSTER (read from origin/$BASE
# each cycle), and relaunches any agent that has exited to its shell.
# Every 30 seconds it fast-forwards the main checkout to origin/$BASE, then for
# each brief interns/directions/<direction>.md with `status: active` or `plan` meant for
# this cluster, makes sure session <direction> runs the agent in .wt/<direction>
# (opening the direction first if needed). It retypes $PROMPT once the agent's
# screen is still and one of its jobs ended or AGENTS.md, README.md, its brief
# or its lead notes changed, or after NUDGE_MIN still minutes with no job queued
# or running, which doubles after each such nudge that leads to nothing (at
# most 16 times). On the lead's cluster it also tells the lead when a
# direction's note turns promising or blocked, on any cluster. An agent that
# exits right after starting waits NUDGE_MIN minutes for its next start. Any
# other agent is stopped: its brief was paused, deleted, renamed or moved to
# another cluster, in which case its jobs here are cancelled.
# When interns/bin/ or the config changes (an update pulled from origin), it
# reloads itself in place: the agents keep running.
# On start it queues its own successor, which runs once this job ends for any
# reason (time limit, node failure, cancellation); agents resume with
# $AGENT_RESUME. `scancel -n $NAME-host` stops both.
set -uo pipefail
unset TMUX
. interns/bin/lib.sh
CYCLE=${RI_CYCLE:-30}   # seconds; the smoke test shortens it

if [[ -z ${RI_RELOADED:-} ]]; then   # job start; a reload keeps the job as it is
  others=$(squeue -h -u "$USER" -n "$NAME-host" -t RUNNING -o %i | grep -vx "$SLURM_JOB_ID" || true)
  [[ -z $others ]] || die "another $NAME-host is already running: $others"
  mkdir -p "$(dirname "$HOSTFILE")" && hostname > "$HOSTFILE"
  [[ -n $(squeue -h -u "$USER" -n "$NAME-host" -t PENDING -o %i) ]] || host_job "$SLURM_JOB_ID" >/dev/null
fi

log() { echo "$(date -u +%FT%TZ) $*"; }
declare -A told
tell() { [[ -n ${told[$*]:-} ]] || { told[$*]=1; log "$*"; }; }   # log once per run

# launch <direction> <dir> <prompt> <START|RESUME>: run its agent in tmux session
# <direction>. A new agent starts fresh until it is seen running a cycle later;
# from then on it resumes its conversation and, if it cannot, stays down (logged
# each cycle) rather than lose it.
launch() {
  local env p cmd="AGENT_$4"
  env="export RI_DIRECTION=$1 RI_MAIN=$(printf %q "$MAIN") RI_SCRATCH=$(printf %q "${SCRATCH:+$SCRATCH/$1}")"
  p=$(printf %q "$3")
  tmux new-session -d -s "$1" -c "$2" || return
  tmux send-keys -t "=$1:" "$env; ${!cmd} $p" C-m
  log "started $1 (${4,,})"; up[$1]=0
}

# An agent that exits before it was seen running holds its next start back by
# NUDGE_MIN minutes, so a crash on start does not relaunch every cycle.
declare -A up hold   # per agent: seen running since its launch; no start before this many $SECONDS
alive() {  # alive <direction>: its agent runs; a session left at a bare shell is removed
  local cmd; cmd=$(tmux list-panes -t "=$1:" -F '#{pane_current_command}' 2>/dev/null) || return 1
  [[ $cmd != "$(basename "$(tmux show -gv default-shell)")" ]] && { up[$1]=1; return; }
  tmux kill-session -t "=$1"; log "$1 had exited"
  [[ ${up[$1]:-1} == 1 ]] || {
    hold[$1]=$(( SECONDS + NUDGE_MIN * ${RI_MINUTE:-60} )); log "$1 exited right after starting; next start in $NUDGE_MIN minutes"
  }
  return 1
}

NEW=$(git rev-parse --path-format=absolute --git-path ri-new)   # directions whose agent was never seen running
start() {
  local s=$1 wt="$WT/$1" how=RESUME out
  if alive "$s"; then rm -f "$NEW/$s"; return; fi
  (( SECONDS >= ${hold[$s]:-0} )) || return
  if [[ ! -d $wt ]]; then
    if git show-ref -q "refs/remotes/origin/$BRANCH_PREFIX$s" && [[ $c != "$CLUSTER" ]]; then
      tell "$s runs on another cluster; to move it here, set cluster: $CLUSTER in its brief"; return 1
    fi
    out=$("$RI_BIN/open" "$s" 2>&1) || { tell "cannot open $s: $out"; return 1; }
    mkdir -p "$NEW" && touch "$NEW/$s"
  fi
  [[ -f $NEW/$s ]] && how=START
  # a merge, not a fast-forward: the base merge below may already sit on this side
  for b in "$BRANCH_PREFIX$s" "$BASE"; do git -C "$wt" merge -q --no-edit "origin/$b" || git -C "$wt" merge --abort; done
  launch "$s" "$wt" "$PROMPT" "$how"
}

# The code and config this loop runs; a change makes it reload (exec) itself,
# unless the new version has a syntax error, which would end the job and its agents.
version() { cat "$RI_BIN"/* "$MAIN"/interns/ri*.conf | cksum; }
parses() { local f; for f in "$RI_BIN"/host.sbatch "$RI_BIN"/lib.sh "$MAIN"/interns/ri*.conf; do bash -n "$f" || return; done; }
VERSION=$(version)

STARTED=$(git rev-parse --path-format=absolute --git-path ri-lead-started)
# nudge <direction>: retype $PROMPT once its screen has been still for a cycle and
# one of its jobs ended or its instructions changed, or once it has been still
# NUDGE_MIN minutes with no job queued or running. Each idle nudge that brings no
# commit or job doubles that wait, up to 16 times NUDGE_MIN.
declare -A screen still jobs ins due idle head note   # per agent; idle: how many idle nudges in a row, head: its branch's last commit
STATE=$(git rev-parse --path-format=absolute --git-path ri-state)
# shellcheck source=/dev/null
[[ -z ${RI_RELOADED:-} ]] || . "$STATE"   # a reload keeps pending wake-ups: no change goes unseen across it
QUEUE='' TREE=''
nudge() {
  local s=$1 now n i t b
  (( NUDGE_MIN > 0 )) || return
  printf -v t '%(%s)T' -1
  now=$(tmux capture-pane -p -t "=$s:" | cksum)
  [[ $now == "${screen[$s]:-}" ]] || { screen[$s]=$now; still[$s]=$t; }
  n=$(grep -c "^$NAME-$s--" <<< "$QUEUE")
  i=$(grep -E $'\tinterns/(AGENTS|README|directions/'"$s"'|lead/'"$s"$')\.md$' <<< "$TREE")
  (( n < ${jobs[$s]:-0} )) && due[$s]="a job ended"
  [[ -n ${ins[$s]+x} && $i != "${ins[$s]}" ]] && due[$s]="new instructions"
  b=$(git rev-parse -q --verify "origin/$BRANCH_PREFIX$s")
  [[ $n == 0 && $b == "${head[$s]:-}" ]] || idle[$s]=0
  jobs[$s]=$n ins[$s]=$i head[$s]=$b
  (( t - still[$s] >= CYCLE )) || return
  (( n == 0 && t - still[$s] >= (NUDGE_MIN << ${idle[$s]:-0}) * ${RI_MINUTE:-60} )) && : "${due[$s]:=idle}"
  [[ -n ${due[$s]:-} ]] || return
  # type, pause, then Enter, as a person would: some agents read an instant Enter as part of a paste
  tmux send-keys -t "=$s:" -l "$PROMPT"; sleep 1; tmux send-keys -t "=$s:" Enter
  log "nudged $s: ${due[$s]}"
  if [[ ${due[$s]} == idle ]]; then (( idle[$s] += idle[$s] < 4 )); else idle[$s]=0; fi
  unset "due[$s]"; still[$s]=$t
}

lead_still() {  # the lead's screen is unchanged since the last cycle
  local now; now=$(tmux capture-pane -p -t "=lead:" | cksum)
  [[ $now == "${screen[lead]:-}" ]] && return
  screen[lead]=$now; return 1
}

while true; do
  timeout 60 git fetch -q origin   # a hung fetch must not stall the loop
  git merge -q --ff-only "origin/$BASE" 2>/dev/null || tell "cannot fast-forward $MAIN to origin/$BASE; updates wait until it can"
  if [[ $(version) != "$VERSION" ]]; then
    VERSION=$(version)
    parses && { log "reloading: interns/ changed"; declare -p screen still jobs ins due idle head note > "$STATE"; RI_RELOADED=1 exec bash "$RI_BIN/host.sbatch"; }
    log "not reloading: a syntax error in interns/bin or the config"
  fi
  active=" "
  q=$(squeue -h -u "$USER" -o %j) && QUEUE=$q   # keep the last answer if squeue fails
  TREE=$(git ls-tree -r "origin/$BASE" interns/)
  lead=$(git show "origin/$BASE:interns/ri.conf" | sed -n 's/^LEAD_CLUSTER=//p' | tr -d '\r')
  if [[ $lead == "$CLUSTER" ]]; then   # one lead per project
    active+="lead "
    if alive lead; then touch "$STARTED"   # until then it starts fresh, then resumes its own conversation
    elif (( SECONDS >= ${hold[lead]:-0} )); then
      how=RESUME; [[ -f $STARTED ]] || how=START
      launch lead "$MAIN" "You are the lead agent. Read interns/AGENTS.md and follow it." "$how"
    fi
  fi
  while read -r f; do
    s=$(basename "$f" .md)
    [[ $f == *.md && $s != _* ]] || continue
    [[ $s =~ ^[a-z0-9][a-z0-9-]*$ ]] || { tell "ignoring $f: use lowercase letters, digits and hyphens"; continue; }
    st=$(field "$s" status) c=$(field "$s" cluster)
    live=; [[ $st == active || $st == plan ]] && live=1   # plan: the agent designs and submits nothing
    if [[ $lead == "$CLUSTER" && -n $live ]]; then   # the lead follows every cluster's directions
      v=$(field_on "$BRANCH_PREFIX$s" "interns/experiments/$s/README.md" status)
      [[ -n ${note[$s]+x} && $v != "${note[$s]}" && $v =~ ^(promising|blocked)$ ]] && due[lead]+="$s is now $v. "
      note[$s]=$v
    fi
    [[ -n $live || $st == paused ]] || tell "ignoring $f: status is '$st', not active, plan or paused"
    if [[ -n $live && -n $c && $c != "$CLUSTER" && $QUEUE == *"$NAME-$s--"* ]]; then   # moved: its jobs here would be orphaned
      squeue -h -u "$USER" -o '%i %j' | awk -v p="$NAME-$s--" 'index($2, p) == 1 {print $1}' | xargs -r scancel
      log "cancelled $s's jobs here: it moved to $c"
    fi
    [[ (-z $c || $c == "$CLUSTER") && -n $live ]] || continue
    active+="$s "
    start "$s" && nudge "$s"
  done < <(git ls-tree --name-only "origin/$BASE" interns/directions/)
  if [[ -n ${due[lead]:-} ]] && alive lead && lead_still; then   # a direction turned promising or blocked
    tmux send-keys -t "=lead:" -l "${due[lead]}Follow interns/AGENTS.md."; sleep 1; tmux send-keys -t "=lead:" Enter
    log "nudged lead: ${due[lead]}"; unset "due[lead]"
  fi
  for s in $(tmux ls -F '#S' 2>/dev/null); do
    [[ $active == *" $s "* ]] || { tmux kill-session -t "=$s"; log "stopped $s"; }
  done
  sleep "$CYCLE" & wait $!
done

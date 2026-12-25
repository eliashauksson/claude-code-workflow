#!/usr/bin/env bash
# One heavy job at a time on this computer: waits until no other is running, in
# whichever session, project or folder, then runs the command. It belongs in
# ~/.claude/tools/, one copy for all projects, and works outside a project too.
#
# Usage: ~/.claude/tools/heavy.sh [--now] <command> [argument...]
#   ~/.claude/tools/heavy.sh cmake --build --preset release
#   ~/.claude/tools/heavy.sh bash -c 'make build && make test'
#
# It waits as long as it takes. What it waits for, and about how long, goes to
# stderr at once and again when another job is in the way; how long it waited, when
# the command starts. --now doesn't wait: if another job runs, it prints the same
# to stdout, runs nothing and exits 75.
# Exit status: the command's, or 75 as above, or 1 if there is no place to take.
# Never 2 for that: it makes a stop hook block.
#
# THE PLACE is a lock on a file in ~/.local/state/claude-heavy/. The system lets go
# of it when this script ends, however it ends, so a crash or a computer that stops
# leaves nothing to clean up. The file says in three lines which job has the place,
# when it began (empty while it waits itself) and its usual time in seconds (empty
# if not known).
#
# THE USUAL TIME of a command is the median of its last five runs in the same
# project (any worktree) that succeeded and took 5 seconds or more. They are kept
# beside the lock, as "<seconds> <project> <command>". A job started without this
# script has none.
#
# A JOB STARTED WITHOUT THIS SCRIPT, by a program, a terminal or another tool, holds
# no lock and can't be made to wait, but is waited for, unless it is stopped (Ctrl-Z):
# whoever has the place first looks for its process by name (outside_job). Twice, as no process is there for a
# moment between a build and its tests.
#
# A JOB INSIDE A JOB runs at once: CLAUDE_HEAVY_JOB=1 says that the place is taken.
# So does one that a job started without this script runs.
#
# Tests: heavy-test.sh, in the workflow's repository.
set -uo pipefail

# What counts as a heavy job when it was started without this script. Only what
# ends by itself: a server or a watcher would be waited for as long as it runs. So
# not make, node or java, which are often that. python -m pytest counts as pytest. The computer's own names go into
# heavy-names.sh beside this script, which a new version of it leaves alone:
#   programs+='|my_tests|my_solver'
#   scripts='study_[a-z_]+|speed_compare'
programs='cmake|ctest|ninja|cc1|cc1plus|rustc|pytest'   # process names, at most 15 letters each
scripts=''                                              # Python scripts, without .py
here=$(dirname "$(readlink -f "$0")")
[ ! -e "$here/heavy-names.sh" ] || . "$here/heavy-names.sh"

now=
[ "${1:-}" = "--now" ] && { now=yes; shift; }
[ $# -gt 0 ] || { echo "Usage: heavy.sh [--now] <command> [argument...]" >&2; exit 2; }
[ "${CLAUDE_HEAVY_JOB:-}" = 1 ] && exec "$@"

# The first word has to be python itself: the command line of a heavy.sh that
# waits with a script names python and the script too, and is no running job.
script_run="^[^ ]*python[0-9.]*( -[WX] [^ ]+| -[^ ]+)* (pytest|([^ ]*/)?($scripts)\.py)( |\$)"
outside_pids() {   # not dead or stopped ones (Ctrl-Z): they use nothing and may stay for ever
    pgrep -r R,S,D -f "$script_run" || pgrep -r R,S,D -x "$programs"
}
outside_job() {
    local pids pid name folder
    pids=$(outside_pids) || return
    pid=${pids%%$'\n'*}
    name=$(cat "/proc/$pid/comm" 2>/dev/null)
    [[ $(tr '\0' ' ' 2>/dev/null <"/proc/$pid/cmdline") =~ $script_run ]] && name=${BASH_REMATCH[2]##*/}
    folder=$(readlink "/proc/$pid/cwd")
    # Neither its number nor its arguments: a build starts one compiler after another.
    echo "${name:-a job} (in ${folder%%/build/*}, started without heavy.sh)"
}

# Started by such a job, this one is a part of it. To wait would be to wait for
# itself, for ever.
known=$'\n'$(pgrep -f "$script_run"; pgrep -x "$programs")$'\n'
parent=$PPID
while [ "${parent:-0}" -gt 1 ]; do
    if [[ $known == *$'\n'$parent$'\n'* ]]; then
        export CLAUDE_HEAVY_JOB=1
        exec "$@"
    fi
    parent=$(awk '/^PPid:/ { print $2 }' "/proc/$parent/status" 2>/dev/null)
done

minutes() { echo "$((($1 + 59) / 60)) min"; }

usual_s() {
    JOB="$project $job" awk '{ s = $1; sub(/^[^ ]+ /, ""); if ($0 == ENVIRON["JOB"]) print s }' "$times" 2>/dev/null \
        | tail -n 5 | sort -n | awk '{ s[NR] = $1 } END { if (NR) print s[int((NR + 1) / 2)] }'
}

estimate() {   # estimate <when it began> <usual seconds>
    local left
    if [ -z "$2" ]; then
        echo "no earlier run to estimate from"
    elif [ -z "$1" ]; then
        echo "then takes about $(minutes "$2")"
    else
        left=$(($1 + $2 - $(date +%s)))
        [ $left -gt 0 ] && echo "about $(minutes $left) left" || echo "already longer than its usual $(minutes "$2")"
    fi
}

told=
wait_for() {   # wait_for <job> <estimate>: a second, or not at all with --now
    [ -z "$now" ] || { echo "${1:-a job that just began}: $2"; exit 75; }
    if [ -n "$1" ] && [ "$1" != "$told" ]; then
        echo "heavy.sh, $(date +%H:%M): waiting for: $1: $2" >&2
        told=$1
    fi
    sleep 1
}

job=${*//$'\n'/ }
state=$HOME/.local/state/claude-heavy
place=$state/job
times=$state/times
# The git folder, which all worktrees share, or the folder itself outside git.
project=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || project=$PWD
no_place() {
    echo "heavy.sh: can't use the lock $place, did not run: $job" >&2
    exit 1
}
mkdir -p "$state" && exec 8<>"$place" || no_place

name_job() { printf '%s\n' "${job:0:200} (in $PWD, $1)" "$2" "$(usual_s)" >"$place"; }

while flock -n 8; status=$?; [ $status -ne 0 ]; do
    [ $status -eq 1 ] || no_place
    { read -r holder; read -r began; read -r usual; } <"$place"
    wait_for "$holder" "$(estimate "$began" "$usual")"
done
name_job "since $(date +%H:%M)" "$(date +%s)"   # before the looks, which take a moment
while other=$(outside_job || { sleep 0.2; outside_job; }); [ -n "$other" ]; do
    name_job "itself waiting for: $other" ""
    wait_for "$other" "no estimate"
done
[ -z "$told" ] || name_job "since $(date +%H:%M)" "$(date +%s)"
[ -z "$told" ] || echo "heavy.sh, $(date +%H:%M): starts after waiting $((SECONDS / 60)) min $((SECONDS % 60)) s" >&2

# 8: a program that the job leaves running must not keep the place.
began=$SECONDS
CLAUDE_HEAVY_JOB=1 "$@" 8>&-
status=$?
took=$((SECONDS - began))
if [ $status -eq 0 ] && [ $took -ge 5 ]; then
    recent=$(tail -n 999 "$times" 2>/dev/null)
    printf '%s\n' ${recent:+"$recent"} "$took $project $job" >"$times"
fi
: >"$place"   # or a job that just began would be taken for this one
exit $status

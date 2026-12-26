#!/usr/bin/env bash
# Runs a heavy job (a full build, tests, a long study, a timing). Jobs run side by
# side, in whichever session, project or folder, except a timing: that has the
# computer to itself, or its numbers would be wrong. This script belongs in
# ~/.claude/tools/, one copy for all projects, and works outside a project too.
#
# Usage: ~/.claude/tools/heavy.sh [--now] [--timing] <command> [argument...]
#   ~/.claude/tools/heavy.sh cmake --build --preset release
#   ~/.claude/tools/heavy.sh bash -c 'make build && make test'
#   ~/.claude/tools/heavy.sh --timing python3 speed_compare.py
#
# A TIMING waits until every other job has ended. From the moment it asks, no other
# job starts until it is done: else it might never find the computer quiet. A
# command that heavy-names.sh knows as a timing is one without --timing too.
#
# Whoever waits does so as long as it takes. What for, and about how long, goes to
# stderr at once and again when another job is in the way; how long it waited, when
# the command starts. --now doesn't wait: if it would have to, it prints the same
# to stdout, runs nothing and exits 75.
# Exit status: the command's, or 75 as above, or 1 if it can't run: no lock, or a
# timing inside another job. Never 2 for that: it makes a stop hook block.
#
# THE LOCKS are on files in ~/.local/state/claude-heavy/. Every timing shares "asks"
# from the moment it asks until it ends, and holds "job" once it is its turn among the
# timings. Any other job needs "asks" for itself, but only for the moment in which it
# takes a file of its own in "running". The system lets go of them when this script
# ends, however it ends, so a crash or a computer that stops leaves nothing in the
# way. "job" and the files in "running" say in three lines which job holds them, when
# that began (empty while it waits itself) and its usual time in seconds (empty if not
# known).
#
# THE USUAL TIME of a command is the median of its last five runs in the same
# project (any worktree) that succeeded and took 5 seconds or more, whatever ran
# beside them. They are kept beside the locks, as "<seconds> <project> <command>".
#
# A JOB STARTED WITHOUT THIS SCRIPT, by a program, a terminal or another tool, holds
# no lock and can't be made to wait. A timing waits for it, unless it is stopped
# (Ctrl-Z), and looks for its process by name (outside_job). Twice, as no process is
# there for a moment between a build and its tests.
#
# A JOB INSIDE A JOB runs at once, as a part of it: CLAUDE_HEAVY_JOB=1 says that there
# is one. So does one that a job started without this script runs. A timing is refused
# there, as other jobs may run beside it, unless the job around it is a timing
# (CLAUDE_HEAVY_TIMING=1).
#
# TWO JOBS IN ONE FOLDER are not kept apart: whoever starts them sees to it that they
# don't build in the same place. The stop hook looks whether anything else builds
# where it does.
#
# Tests: heavy-test.sh, in the workflow's repository.
set -uo pipefail

# What a timing waits for when it was started without this script. Only what
# ends by itself: a server or a watcher would be waited for as long as it runs. So
# not make, node or java, which are often that. python -m pytest counts as pytest.
# The computer's own names go into heavy-names.sh beside this script, which a new
# version of it leaves alone:
#   programs+='|my_tests|my_solver'
#   scripts='study_[a-z_]+|speed_compare'
#   timings='--frame-times|speed_compare\.py'
programs='cmake|ctest|ninja|cc1|cc1plus|rustc|pytest'   # process names, at most 15 letters each
scripts=''                                              # Python scripts, without .py
timings=''                                              # commands that are timings
here=$(dirname "$(readlink -f "$0")")
[ ! -e "$here/heavy-names.sh" ] || . "$here/heavy-names.sh"

now= timing=
while true; do
    case ${1:-} in
        --now) now=yes ;;
        --timing) timing=1 ;;
        *) break ;;
    esac
    shift
done
[ $# -gt 0 ] || { echo "Usage: heavy.sh [--now] [--timing] <command> [argument...]" >&2; exit 2; }
job=${*//$'\n'/ }
[ -n "$timings" ] && [[ $job =~ $timings ]] && timing=1

run_inside() {   # run_inside <command...>: as a part of the job around it
    if [ -n "$timing" ] && [ "${CLAUDE_HEAVY_TIMING:-}" != 1 ]; then
        echo "heavy.sh: a timing inside a job that is none, so others may run beside it; did not run: $job" >&2
        echo "Start the job around it with heavy.sh --timing, or the timing by itself." >&2
        exit 1
    fi
    export CLAUDE_HEAVY_JOB=1
    exec "$@"
}
[ "${CLAUDE_HEAVY_JOB:-}" = 1 ] && run_inside "$@"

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
    echo "no estimate"
}

# Started by such a job, this one is a part of it. To wait for a timing that waits
# for that job would be to wait for itself, for ever.
known=$'\n'$(pgrep -f "$script_run"; pgrep -x "$programs")$'\n'
parent=$PPID
while [ "${parent:-0}" -gt 1 ]; do
    [[ $known == *$'\n'$parent$'\n'* ]] && run_inside "$@"
    parent=$(awk '/^PPid:/ { print $2 }' "/proc/$parent/status" 2>/dev/null)
done

state=$HOME/.local/state/claude-heavy
asks=$state/asks
place=$state/job
running=$state/running
times=$state/times
# The git folder, which all worktrees share, or the folder itself outside git.
project=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || project=$PWD
no_place() {
    echo "heavy.sh: can't use the locks in $state, did not run: $job" >&2
    exit 1
}
mkdir -p "$running" && exec 6<>"$asks" 8<>"$place" || no_place

minutes() { echo "$((($1 + 59) / 60)) min"; }

usual_s() {
    flock "$times" cat "$times" \
        | JOB="$project $job" awk '{ s = $1; sub(/^[^ ]+ /, ""); if ($0 == ENVIRON["JOB"]) print s }' \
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

name_job() { printf '%s\n' "${job:0:200} (in $PWD, $1)" "$2" "$usual" >"$mine"; }

# The job that a timing waits for, and on a second line how long: of several the one
# that will take longest, as all have to end. One without an earlier run may be that.
job_in_the_way() {
    local file holder began usual end name= left= last=0 count=0
    for file in "$running"/*; do
        [ -e "$file" ] || continue
        # Its job was killed. None can begin in it now, as the timing shares "asks".
        if flock -n "$file" true; then rm -f "$file"; continue; fi
        if ! { read -r holder; read -r began; read -r usual; } 2>/dev/null <"$file"; then
            [ -e "$file" ] || continue   # has just ended
            holder="a job that could not write its name" began= usual=   # as on a full disk
        fi
        count=$((count + 1))
        end=$((began + ${usual:-10000000000}))
        [ $end -gt $last ] && last=$end name=$holder left=$(estimate "$began" "$usual")
    done
    [ $count -gt 0 ] || { outside_job; return; }
    [ $count -eq 1 ] || name+=" and $((count - 1)) more"
    printf '%s\n' "$name" "$left"
}

told=
wait_for() {   # wait_for <job> <estimate>: a second, or not at all with --now
    [ -z "$now" ] || { echo "${1:-a timing that just began}: $2"; exit 75; }
    if [ -n "$1" ] && [ "$1" != "$told" ]; then
        echo "heavy.sh, $(date +%H:%M): waiting for: $1: $2" >&2
        told=$1
    fi
    sleep 1 6>&- 8>&-   # it may outlive this script, if that is killed
}

usual=$(usual_s)
turn() {   # status 1 if a timing is in the way
    if [ -n "$timing" ]; then flock -n 8; else flock -w 0.2 6; fi   # others hold 6 for a moment only
}
[ -z "$timing" ] || flock --shared 6 || no_place
while turn; status=$?; [ $status -ne 0 ]; do
    [ $status -eq 1 ] || no_place
    { read -r holder; read -r began; read -r holder_usual; } <"$place"
    wait_for "$holder" "$(estimate "$began" "$holder_usual")"
done
if [ -n "$timing" ]; then
    mine=$place
    trap ': >"$place"' EXIT   # or a timing that just began would be taken for this one
    name_job "since $(date +%H:%M)" "$(date +%s)"   # before the looks, which take a moment
    while other=$(job_in_the_way || { sleep 0.2; job_in_the_way; }); [ -n "$other" ]; do
        name_job "itself waiting for: ${other%%$'\n'*}" ""
        wait_for "${other%%$'\n'*}" "${other##*$'\n'}"
    done
    [ -z "$told" ] || name_job "since $(date +%H:%M)" "$(date +%s)"
else
    mine=$(mktemp "$running/XXXXXX") && exec 9<>"$mine" && flock 9 || no_place
    trap 'rm -f "$mine"' EXIT
    name_job "since $(date +%H:%M)" "$(date +%s)"
    exec 6>&-
fi
[ -z "$told" ] || echo "heavy.sh, $(date +%H:%M): starts after waiting $((SECONDS / 60)) min $((SECONDS % 60)) s" >&2

# 6, 8 and 9: a program that the job leaves running must not keep the locks.
began=$SECONDS
CLAUDE_HEAVY_JOB=1 CLAUDE_HEAVY_TIMING=$timing "$@" 6>&- 8>&- 9>&-
status=$?
took=$((SECONDS - began))
if [ $status -eq 0 ] && [ $took -ge 5 ]; then
    # Jobs that end together write one after the other.
    exec 7<>"$times" && flock 7
    recent=$(tail -n 999 "$times")
    printf '%s\n' ${recent:+"$recent"} "$took $project $job" >"$times"
fi
exit $status

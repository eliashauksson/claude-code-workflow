#!/usr/bin/env bash
# Tests for heavy.sh and for how the stop hook in development-workflow.md waits, in
# a made-up home folder with a made-up project in two worktrees, another project and
# a folder outside git. Run it from the workflow's repository.
# The groups run side by side, about 15 seconds in all, mostly asleep. Needs
# bwrap: each group sees only its own processes, so neither a real build nor
# another group is waited for.
set -uo pipefail

here=$(dirname "$(readlink -f "$0")")
groups=(beside timing kill inside projects compilers names scripts now estimate waiting times hook folder failed)
workflow=$here/../../development-workflow.md
if [ $# -eq 0 ]; then
    results=$(mktemp -d)
    trap 'rm -rf "$results"' EXIT
    for group in "${groups[@]}"; do
        { timeout 60 bwrap --dev-bind / / --proc /proc --unshare-pid --die-with-parent -- "$here/heavy-test.sh" "$group" \
            >"$results/$group" 2>&1 && touch "$results/$group.passed"; } &
    done
    wait
    failed=0
    for group in "${groups[@]}"; do
        echo "--- $group"
        cat "$results/$group"
        [ -e "$results/$group.passed" ] || failed=1
    done
    [ $failed -eq 0 ] && echo "All passed." || echo "FAILED"
    exit $failed
fi

unset CLAUDE_HEAVY_JOB   # this test may run inside a heavy job
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
failed=0
check() {   # check <what> <command...>
    local what=$1
    shift
    if "$@"; then echo "ok    $what"; else echo "FAIL  $what"; failed=1; fi
}
has() { grep -qF -- "$2" "$1"; }
export calls=$root/calls   # what ran, a line each
start() { : >"$calls"; started=$(date +%s%N); }
order() { [ "$(tr '\n' ' ' <"$calls")" = "${1:+$1 }" ]; }
took_ms() { echo $((($(date +%s%N) - started) / 1000000)); }
say() { echo "echo $1 >>$calls; sleep ${2:-0}; echo $1-end >>$calls"; }

export HOME=$root/home
heavy=$HOME/.claude/tools/heavy.sh
state=$HOME/.local/state/claude-heavy
one="$root/one 1" two=$root/two other=$root/other outside=$root/outside
hook=.claude/hooks/test-on-stop.sh
mkdir -p "$HOME/.claude/tools" "$state" "$one/.claude/hooks" "$one/src" "$other" "$outside" "$root/bin"
cp "$here/heavy.sh" "$heavy"
cat >"$HOME/.claude/tools/heavy-names.sh" <<'END'
programs+='|my_solver'
scripts='study_[a-z_]+|speed_compare'
timings='--frame-times|speed_compare\.py times'
END
# The hook as the document has it, with a made-up build and tests as the project's part.
awk '/^### /{ here = /test-on-stop\.sh/ } !here { next } /^```$/ { exit } code; /^```bash$/ { code = 1 }' "$workflow" \
    | awk '/^# ---- From here on/ { print "build_dir=build; paths=(src)"
        print "build_and_test() { echo build >>$calls; sleep ${test_s:-0}; echo test >>$calls; return ${test_status:-0}; }"
        found = 1 } { print } END { exit !found }' >"$one/$hook"
check "the hook is in the document, with the line below its adapted part" [ "${PIPESTATUS[*]}" = "0 0" ]
chmod +x "$one/$hook"
echo build >"$one/.gitignore"
echo code >"$one/src/code.txt"
git -C "$one" init -q -b main
git -C "$one" add -A
git -C "$one" -c user.name=t -c user.email=t@example.com commit -qm start
git -C "$one" worktree add -q "$two"
git -C "$other" init -q
in_() { (cd "$1" && exec "$heavy" "${@:2}"); }   # in_ <folder> <heavy.sh's arguments>
cd "$one" || exit 1

test_beside() {
    start
    "$heavy" bash -c "$(say a 1.2)" 2>"$root/err" &
    sleep 0.3
    in_ "$two" bash -c "$(say b 0.4)" 2>>"$root/err" &
    in_ "$one" bash -c "$(say c)" 2>>"$root/err"
    wait
    check "jobs run side by side, in one folder and in two" \
        [ "$(sed 1q "$calls") $(tail -n 1 "$calls") $(wc -l <"$calls")" = "a a-end 6" ]
    check "and say nothing" [ ! -s "$root/err" ]

    cp "$(command -v sleep)" "$root/bin/ctest"
    start
    "$root/bin/ctest" 1.5 &
    sleep 0.2
    "$heavy" true
    check "nor do they wait for one started without heavy.sh" [ "$(took_ms)" -lt 1200 ]
    wait

    "$heavy" bash -c 'echo out; exit 7' >"$root/out" 2>"$root/err"
    check "the exit status is the command's" [ $? -eq 7 ]
    check "nothing but the command writes to stdout" [ "$(cat "$root/out")" = out ]
    check "a job that has ended leaves no file" [ -z "$(ls -A "$state/running")" ]
}

test_timing() {
    start
    "$heavy" bash -c "$(say a 1.5)" &
    "$heavy" bash -c "$(say b 0.8)" &
    sleep 0.4
    in_ "$two" --timing bash -c "$(say time 2)" 2>"$root/err" &
    sleep 0.3
    in_ "$other" bash -c "$(say late)" 2>"$root/late"
    wait
    check "a timing starts after every running job, and none runs beside it" \
        [ "$(tail -n +3 "$calls" | tr '\n' ' ')" = "b-end a-end time time-end late late-end " ]
    check "it says which job it waits for" has "$root/err" "waiting for: bash -c echo "
    check "and where that runs" has "$root/err" "(in $PWD, since "
    check "and how many more there are" has "$root/err" ") and 1 more: "
    check "and, in the end, how long it waited" has "$root/err" "starts after waiting 0 min "
    check "a job that asks while the timing waits says what for" has "$root/late" "(in $two, itself waiting for: bash -c echo "
    check "and says so again once the timing runs" has "$root/late" "(in $two, since "
    check "but not more often" [ "$(grep -c 'waiting for: bash -c echo time' "$root/late")" -le 3 ]

    start
    "$heavy" --timing bash -c "$(say one 0.8)" &
    sleep 0.3
    in_ "$two" --timing bash -c "$(say two)" 2>/dev/null
    wait
    check "two timings run one after the other" order "one one-end two two-end"

    # The late jobs ask after the second timing, which waits for the first.
    start
    "$heavy" --timing bash -c "$(say one 1.5)" &
    sleep 0.3
    in_ "$two" --timing bash -c "$(say two 0.3)" 2>/dev/null &
    sleep 0.3
    for job in 1 2 3 4 5 6; do "$heavy" bash -c "$(say late)" 2>/dev/null & done
    wait
    check "a timing that waits behind another one holds back new jobs too" \
        [ "$(head -n 4 "$calls" | tr '\n' ' ')" = "one one-end two two-end " ]
    check "and they run after it" [ "$(grep -c 'late-end' "$calls")" = 6 ]

    for command in "speed_compare.py times" "app --frame-times"; do
        start
        "$heavy" bash -c "$(say known 0.8); : $command" &
        sleep 0.3
        "$heavy" bash -c "$(say b)" 2>/dev/null
        wait
        check "$command is a timing without --timing" order "known known-end b b-end"
    done
    start
    "$heavy" bash -c "$(say bits 0.8); : speed_compare.py bits" &
    sleep 0.3
    "$heavy" bash -c "$(say b)"
    wait
    check "speed_compare.py bits is none" order "bits b b-end bits-end"

    # No list of timings must not make a timing of everything.
    mv "$HOME/.claude/tools/heavy-names.sh" "$root/names"
    start
    "$heavy" bash -c "$(say a 0.8)" &
    sleep 0.3
    "$heavy" bash -c "$(say b)"
    wait
    check "without heavy-names.sh jobs run side by side too" order "a b b-end a-end"
    mv "$root/names" "$HOME/.claude/tools/heavy-names.sh"

    "$heavy" --timing true 2>"$root/err"
    check "a timing that need not wait says nothing" [ $? -eq 0 -a ! -s "$root/err" ]
}

test_kill() {
    local signal
    for signal in KILL TERM; do
        "$heavy" sleep 60 &
        sleep 0.4
        kill -$signal $!
        wait 2>/dev/null
        start
        timeout 3 "$heavy" --timing bash -c "$(say next)"
        check "a job ended by $signal is not waited for, also with its command still running" order "next next-end"
        check "nor does its file stay" [ -z "$(ls -A "$state/running")" ]
        "$heavy" --timing sleep 60 &
        sleep 0.4
        kill -$signal $!
        wait 2>/dev/null
        start
        timeout 3 "$heavy" bash -c "$(say next)"
        check "nor is a timing" order "next next-end"
    done

    # A timing that is ended while it waits
    "$heavy" bash -c 'sleep 3; : holder' &
    sleep 0.3
    "$heavy" --timing true 2>/dev/null &
    sleep 0.4
    kill -KILL $!
    start
    timeout 0.7 "$heavy" bash -c "$(say next)"
    check "nor one that was still waiting itself" order "next next-end"
    wait 2>/dev/null

    start
    "$heavy" bash -c 'sleep 60 & disown'
    timeout 3 "$heavy" --timing bash -c "$(say next); sleep 60 & disown"
    check "a program that a job leaves running is not waited for" order "next next-end"
    start
    timeout 3 "$heavy" bash -c "$(say next)"
    check "nor one that a timing leaves" order "next next-end"
}

test_projects() {
    local folder
    for folder in "$other" "$outside"; do
        start
        "$heavy" bash -c "$(say a 0.8)" &
        sleep 0.4
        in_ "$folder" --timing bash -c "$(say b 1.5)" 2>"$root/err" &
        sleep 1.6
        "$heavy" bash -c "$(say c)" 2>"$root/err2"
        wait
        check "a timing in $(basename "$folder") waits for a job in a project, and the reverse" order "a a-end b b-end c c-end"
        check "and each names the other's folder" \
            [ "$(grep -c "(in $one, since" "$root/err") $(grep -c "(in $folder, since" "$root/err2")" = "1 1" ]
    done
}

test_compilers() { waits_for cc1 cc1plus rustc my_solver; }
test_names() { waits_for cmake ctest ninja pytest; }
waits_for() {   # waits_for <process name...>
    local name
    for name; do
        cp "$(command -v sleep)" "$root/bin/$name"
        start
        "$root/bin/$name" 1.5 &
        sleep 0.2
        "$heavy" --timing true 2>"$root/err"
        check "a $name started without heavy.sh is waited for" [ "$(took_ms)" -ge 1400 ]
        check "and named" has "$root/err" "waiting for: $name (in $PWD, started without heavy.sh): no estimate"
        wait
    done
}

test_inside() {
    local outer
    printf '#!/bin/bash\n"$@"\necho outer >>"$calls"\n' >"$root/bin/ctest"   # a script has its own name as process name
    chmod +x "$root/bin/ctest"
    echo 'import os, subprocess, sys; subprocess.run(sys.argv[1:]); print("outer", file=open(os.environ["calls"], "a"))' \
        | tee "$root/study_x.py" >"$root/pytest.py"
    export PYTHONPATH=$root
    # A timing waits for the outer job, which runs an inner one meanwhile.
    for outer in "$root/bin/ctest" "python3 -m pytest" "python3 $root/study_x.py"; do
        start
        $outer bash -c "sleep 0.8; '$heavy' bash -c 'echo inner >>\"$calls\"'" &
        sleep 0.3
        timeout 8 "$heavy" --timing bash -c "$(say next)" 2>/dev/null
        check "a job that ${outer##*/} runs, started without heavy.sh, doesn't wait for a timing that waits for it" \
            order "inner outer next next-end"
        pkill -f "^[^ ]*(bash|python3) .*(bin/ctest|pytest|study_x)"
        wait
    done
    start
    "$heavy" bash -c "sleep 0.8; '$heavy' bash -c 'echo inner >>\"$calls\"'; echo outer >>'$calls'" &
    sleep 0.3
    timeout 8 "$heavy" --timing bash -c "$(say next)" 2>/dev/null
    check "nor does one that heavy.sh runs" order "inner outer next next-end"
    wait
    start
    "$root/bin/ctest" bash -c "sleep 0.8; echo '{}' | '$one/$hook'" >/dev/null &
    sleep 0.3
    timeout 8 "$heavy" --timing bash -c "$(say next)" 2>/dev/null
    check "nor do the hook's tests" order "build test outer next next-end"
    pkill -f "$root/bin/ctest"
    wait

    start
    "$heavy" "$heavy" --timing bash -c "$(say inner)" 2>"$root/err"
    check "a timing inside another job is refused with status 1" [ $? -eq 1 ]
    check "and doesn't run" order ""
    check "and says why" has "$root/err" "a timing inside a job that is none"
    "$root/bin/ctest" "$heavy" --timing bash -c "$(say inner)" 2>/dev/null
    check "also inside one started without heavy.sh" order "outer"
    start
    timeout 3 "$heavy" --timing "$heavy" --timing bash -c "$(say inner)"
    check "inside a timing it runs" order "inner inner-end"

    cp "$(command -v sleep)" "$root/bin/ninja"
    "$root/bin/ninja" 60 &
    sleep 0.2   # until it is the ninja
    kill -STOP $!
    python3 -c 'import subprocess, sys, time; p = subprocess.Popen([sys.argv[1], "0"]); time.sleep(60)' "$root/bin/ninja" &
    sleep 0.4
    check "one is stopped, one is dead" [ "$(pgrep -c -r T -x ninja) $(pgrep -c -r Z -x ninja)" = "1 1" ]
    timeout 3 "$heavy" --timing true
    check "neither is waited for" [ $? -eq 0 ]
    pkill -KILL ninja
    pkill python3
    wait 2>/dev/null
}

test_scripts() {
    local script
    cp "$(command -v sleep)" "$root/bin/my_solver"
    cp "$(command -v sleep)" "$root/bin/ctest"
    echo 'import time; time.sleep(1.5)' | tee "$root/study_x.py" "$root/my_study_x.py" >"$root/speed_compare.py"
    for script in study_x speed_compare; do
        start
        python3 -I "$root/$script.py" &
        sleep 0.2
        "$heavy" --timing true 2>"$root/err"
        check "a $script.py started without heavy.sh is waited for" [ "$(took_ms)" -ge 1400 ]
        check "and named" has "$root/err" "waiting for: $script.py (in "
        wait
    done

    cp "$root/study_x.py" "$root/pytest.py"
    start
    PYTHONPATH=$root python3 -W ignore -m pytest &
    sleep 0.2
    "$heavy" --timing true 2>"$root/err"
    check "python -m pytest is waited for, also with options" [ "$(took_ms)" -ge 1400 ]
    check "and named" has "$root/err" "waiting for: pytest (in "
    wait

    start
    python3 -I "$root/my_study_x.py" &
    sleep 0.2
    "$heavy" --timing true
    check "a script with another name is not waited for" [ "$(took_ms)" -lt 1200 ]
    wait
    mv "$HOME/.claude/tools/heavy-names.sh" "$root/names"
    start
    "$root/bin/my_solver" 1.5 &
    python3 -I "$root/study_x.py" &
    sleep 0.2
    "$heavy" --timing true
    check "without heavy-names.sh the computer's own names are not waited for" [ "$(took_ms)" -lt 1200 ]
    wait
    mv "$root/names" "$HOME/.claude/tools/heavy-names.sh"

    start
    "$heavy" --timing sleep 1 &
    sleep 0.3
    timeout 7 "$heavy" --timing python3 -I "$root/study_x.py" 2>/dev/null &
    timeout 7 "$heavy" --timing python3 -I "$root/study_x.py" 2>/dev/null &
    wait
    check "studies that wait are not taken for running ones" [ "$(took_ms)" -lt 6500 ]

    # A pgrep that finds nothing in its first look, as between a build and its tests:
    # two calls for the jobs this one may be part of, and two for the look.
    printf '#!/bin/sh\necho >>"%s"\n[ $(wc -l <"%s") -le 4 ] && exit 1\nexec %s "$@"\n' \
        "$root/looks" "$root/looks" "$(command -v pgrep)" >"$root/bin/pgrep"
    chmod +x "$root/bin/pgrep"
    start
    "$root/bin/ctest" 1.5 &
    sleep 0.2
    PATH=$root/bin:$PATH "$heavy" --timing true 2>/dev/null
    check "a job that is between two programs is waited for" [ "$(took_ms)" -ge 1400 ]
    wait
}

test_now() {
    start
    "$heavy" --timing bash -c 'sleep 60; : holder' &
    sleep 0.3
    in_ "$two" --now bash -c "$(say late)" >"$root/out"
    check "--now ends with status 75 if a timing runs" [ $? -eq 75 ]
    check "at once" [ "$(took_ms)" -lt 900 ]
    check "without running the command" order ""
    check "and prints that timing" has "$root/out" ": holder (in $PWD, since "
    kill -9 $!
    wait 2>/dev/null

    "$heavy" bash -c 'sleep 1.5; : job' &
    sleep 0.3
    "$heavy" --now bash -c 'echo out; exit 7' >"$root/out"
    check "if another job runs, --now runs the command" [ $? -eq 7 -a "$(cat "$root/out")" = out ]
    timeout 5 "$heavy" --timing --now bash -c "$(say late)" >"$root/out"
    check "but not a timing" [ $? -eq 75 ]
    check "and prints the job, also with the options the other way round" has "$root/out" ": job (in $PWD, since "
    check "a timing that gives up leaves nothing in the way" [ ! -s "$state/job" ]
    wait
    cp "$(command -v sleep)" "$root/bin/ctest"
    "$root/bin/ctest" 1.5 &
    sleep 0.2
    timeout 5 "$heavy" --now --timing true >"$root/out"
    check "nor if the job was started without heavy.sh" [ $? -eq 75 ]
    check "and prints that one" has "$root/out" "ctest (in $PWD, started without heavy.sh): no estimate"
    wait
    "$heavy" --now --timing 2>/dev/null
    check "no command is refused" [ $? -eq 2 ]

    "$heavy" --timing true
    check "a timing that has ended is not in the file any more" [ ! -s "$state/job" ]
    flock --shared "$state/asks" sleep 1 &
    sleep 0.2
    "$heavy" --now true >"$root/out"
    check "one that has not written its name yet is called that" has "$root/out" "a timing that just began: "
    wait

    : >"$state/running/empty"
    flock "$state/running/empty" sleep 1 &
    sleep 0.2
    "$heavy" --now --timing true >"$root/out"
    check "a timing waits for a job that could not write its name" [ $? -eq 75 ]
    check "and says so" has "$root/out" "a job that could not write its name: no earlier run"
    wait

    # A study starts one my_solver after another: that is still one thing to wait for.
    cp "$(command -v sleep)" "$root/bin/my_solver"
    (for i in 0.51 0.52 0.53 0.54; do "$root/bin/my_solver" $i; done) &
    sleep 0.2
    "$heavy" --timing true 2>"$root/err"
    check "the same program again is not told again" [ "$(grep -c 'waiting for' "$root/err")" = 1 ]
    wait
}

# holder <command> <usual seconds...>: runs it as a job with these earlier times and
# prints what --now says about it: to a timing, or with holds=--timing about one.
holder() {
    local s
    for s in "${@:2}"; do echo "$s $one/.git bash -c $1"; done >"$state/times"
    "$heavy" ${holds:-} bash -c "$1" &
    sleep "${wait_s:-0.3}"
    if [ -n "${holds:-}" ]; then in_ "$two" --now true; else in_ "$two" --now --timing true; fi
    wait
}

test_estimate() {
    local times=$state/times holds
    for holds in "" --timing; do
        check "without an earlier run it says so ${holds:-(a job)}" \
            [ "$(holder 'sleep 1; : new' | sed 's/.*): //')" = "no earlier run to estimate from" ]
        # All seven: 120 s. The last five: 240 s.
        check "the estimate is the median of the last five runs, less the time gone" \
            [ "$(holder 'sleep 1; : known' 1 1 600 60 1200 240 120 | sed 's/.*): //')" = "about 4 min left" ]
        check "time gone counts" [ "$(wait_s=2.5 holder 'sleep 3; : gone' 61 | sed 's/.*): //')" = "about 1 min left" ]
        check "a job over its time says so" \
            [ "$(wait_s=2.2 holder 'sleep 3; : slow' 1 | sed 's/.*): //')" = "already longer than its usual 1 min" ]
    done
    # Of several jobs the one that ends last, in whatever order they lie in the folder.
    printf '%s\n' "240 $one/.git bash -c sleep 2; : short" "1200 $one/.git bash -c sleep 2; : long" \
        "600 $one/.git bash -c sleep 2; : middle" >"$times"
    for job in short long middle; do "$heavy" bash -c "sleep 2; : $job" & done
    sleep 0.5
    in_ "$two" --now --timing true >"$root/out"
    check "of several jobs the one that takes longest is named" has "$root/out" ": long (in $PWD, since "
    check "with its time" has "$root/out" " and 2 more: about 20 min left"
    "$heavy" bash -c "sleep 1; : unknown" &
    sleep 0.4
    in_ "$two" --now --timing true >"$root/out"
    check "or one whose time is not known, as that may be it" has "$root/out" ": unknown (in $PWD, since "
    wait
}

test_waiting() {
    local times=$state/times
    cp "$(command -v sleep)" "$root/bin/my_solver"
    echo "240 $one/.git true" >"$times"
    "$root/bin/my_solver" 2 &
    sleep 0.2
    "$heavy" --timing true 2>/dev/null &
    sleep 0.4
    in_ "$two" --now true >"$root/out"
    check "who waits behind a waiting timing learns what holds both up" \
        has "$root/out" "true (in $PWD, itself waiting for: my_solver (in $PWD, started without heavy.sh))"
    check "and how long the timing takes then" has "$root/out" ": then takes about 4 min"
    wait
    "$root/bin/my_solver" 1 &
    sleep 0.2
    "$heavy" --timing bash -c 'sleep 2.5; : after' 2>/dev/null &
    sleep 2.6
    in_ "$two" --now true >"$root/out"
    check "once it has begun, it says since when" has "$root/out" ": after (in $PWD, since "
    wait
}

test_times() {
    local folder times=$state/times
    "$heavy" bash -c $'sleep 5.1\n: long'
    in_ "$two" sleep 1
    "$heavy" bash -c 'sleep 5.1; exit 1'
    check "only runs of 5 s or more that succeed are kept, in one line each" \
        [ "$(sed 's/^[56] //' "$times")" = "$one/.git bash -c sleep 5.1 : long" ]

    printf '%s\n' "240 $one/.git sleep 1" "600 $other/.git sleep 1" "1200 $outside sleep 1" >"$times"
    for folder in "$two" "$other" "$outside"; do
        in_ "$folder" --timing sleep 1 &
        sleep 0.3
        "$heavy" --now true | sed 's/.*): //'
        wait
    done >"$root/out"
    check "each project, or folder outside git, has times of its own" \
        [ "$(cat "$root/out")" = $'about 4 min left\nabout 10 min left\nabout 20 min left' ]

    # A slow tail between reading the times and writing them: unlocked, some get lost.
    printf '#!/bin/sh\n%s "$@"\nsleep 0.2\n' "$(command -v tail)" >"$root/bin/tail"
    chmod +x "$root/bin/tail"
    : >"$times"
    for job in 1 2 3 4 5 6 7 8; do PATH=$root/bin:$PATH "$heavy" bash -c "sleep 5.1; : $job" & done
    wait
    check "of jobs that end together every time is kept" [ "$(sed 's/.* //' "$times" | sort | tr -d '\n')" = 12345678 ]
}

run_hook() { echo "$2" | "$1/$hook" "${@:3}" >"$root/out" 2>"$root/err"; }

by_hand='{}' automatic='{"hook_event_name": "Stop"}'
again='{"hook_event_name": "Stop", "stop_hook_active": true}' ran="build test"
test_hook() {
    start
    echo "240 $one/.git bash -c sleep 5; : study" >"$state/times"
    in_ "$two" --timing bash -c 'sleep 5; : study' &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "behind a timing, the automatic run hands back to Claude" [ $? -eq 2 ]
    check "at once" [ "$(took_ms)" -lt 1500 ]
    check "without testing" order ""
    jq -r 'select(.decision == "block") | .reason' "$root/out" >"$root/reason"
    check "it says what the tests wait for" has "$root/reason" ": study (in $two, since "
    check "and about how long" has "$root/reason" "about 4 min left"
    check "and asks Claude to tell the user" has "$root/reason" "tell the user"
    check "and to start the tests of this checkout" has "$root/reason" "echo '{}' | $(printf %q "$one/$hook")"
    run_hook "$one" "$again"
    check "the second time Claude may stop" [ $? -eq 0 ]
    check "and the user is told" [ "$(jq -r .systemMessage "$root/out" | grep -c 'not run yet.*: study (in')" = 1 ]
    (echo "$by_hand" | "$one/$hook" >/dev/null 2>"$root/hand") &
    sleep 0.4
    run_hook "$one" "$automatic"
    check "once a run by hand waits here, the automatic one says nothing" [ $? -eq 0 -a ! -s "$root/out" ]
    echo other >"$two/src/code.txt"
    run_hook "$two" "$automatic"
    check "in another worktree it still does" [ $? -eq 2 ]
    git -C "$two" checkout -q -- src
    wait
    check "a run by hand waits as long as it takes, then tests" [ "$(took_ms)" -ge 4900 ]
    check "once" order "$ran"
    check "and says what it waits for" has "$root/hand" ": study (in"

    "$heavy" --timing sleep 2 &
    sleep 0.3
    start
    run_hook "$two" "$automatic"
    check "code that has passed is not waited for" [ $? -eq 0 -a "$(took_ms)" -lt 1000 ]
    check "nor tested again" order ""
    wait

    echo changed >"$one/src/code.txt"
    start
    "$heavy" sleep 2 &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "beside another job the automatic run tests at once" [ $? -eq 0 -a "$(took_ms)" -lt 1500 ]
    check "all of it" order "$ran"
    wait

    echo slow >"$one/src/code.txt"
    (echo "$by_hand" | test_s=1.5 "$one/$hook" >/dev/null 2>&1) &
    sleep 1
    run_hook "$one" "$automatic"
    check "while a run by hand tests here, the automatic one says nothing" [ $? -eq 0 -a ! -s "$root/out" ]
    wait
}

test_folder() {
    echo changed >"$one/src/code.txt"
    start
    (echo "$by_hand" | test_s=1 "$one/$hook" >/dev/null 2>&1) &
    sleep 0.4
    run_hook "$one" "$by_hand"
    check "of two runs in one folder the second finds the first one's pass" [ $? -eq 0 ]
    check "and doesn't test again" order "$ran"
    check "it says what it waited for" has "$root/err" "another run of these tests, or a build that holds their lock, in $one"
    wait
    start
    (echo "$by_hand" | test_s=1 "$one/$hook" --always >/dev/null 2>&1) &
    sleep 0.4
    run_hook "$one" "$by_hand" --always
    check "with --always both test, one after the other" order "$ran $ran"
    wait

    echo before >"$one/src/code.txt"
    start
    (echo "$by_hand" | test_s=2 "$one/$hook" >/dev/null 2>&1) &
    sleep 0.4
    : >"$root/err"
    (until has "$root/err" "another run"; do sleep 0.05; done; echo after >"$one/src/code.txt") &
    run_hook "$one" "$by_hand"
    check "code edited while a run waits for the folder is tested as it is then" [ $? -eq 0 ]
    check "and passes" has "$root/out" "The tests pass."
    wait

    echo in one >"$one/src/code.txt"
    echo in two >"$two/src/code.txt"
    start
    (echo "$by_hand" | test_s=1 "$one/$hook" >/dev/null 2>&1) &
    sleep 0.4
    echo "$by_hand" | test_s=1 "$two/$hook" >/dev/null 2>&1
    wait
    check "in two worktrees they run side by side" order "build build test test"

    echo built >"$one/src/code.txt"
    cp "$(command -v sleep)" "$root/bin/ninja"
    start
    (cd "$one/build" && exec "$root/bin/ninja" 2.5) &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "while a build runs in the build folder, the automatic run hands back" [ $? -eq 2 ]
    check "and names it" has "$root/out" "ninja, which already builds or tests in $one"
    run_hook "$two" "$by_hand" --always
    check "a build in another worktree is not waited for" [ "$(took_ms)" -lt 2000 ]
    start
    run_hook "$one" "$by_hand"
    check "a run by hand waits for the build, then tests" [ $? -eq 0 -a "$(took_ms)" -ge 500 ]
    check "all of it" order "$ran"
    check "it says so once" [ "$(grep -c "Waiting for: ninja" "$root/err")" = 1 ]
    wait

    local name folder
    echo named >"$one/src/code.txt"
    for name in ctest make cmake; do
        cp "$(command -v sleep)" "$root/bin/$name"
        folder=$one/build
        [ $name != cmake ] || folder=$one   # as when it configures
        (cd "$folder" && exec "$root/bin/$name" 1) &
        sleep 0.3
        run_hook "$one" "$automatic"
        check "a $name in ${folder##*/} is one too" has "$root/out" "$name, which already builds or tests in $one"
        wait
    done
    "$root/bin/ctest" 1 &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "a ctest in the top folder is none" [ $? -eq 0 ]
    wait

    echo left >"$one/src/code.txt"
    sed -i 's/^build_and_test() {/& sleep 60 \& disown;/' "$two/$hook"
    start
    run_hook "$two" "$by_hand"
    timeout 3 bash -c "echo '{}' | '$two/$hook' --always" >/dev/null 2>&1
    check "a program that the tests leave running doesn't keep the folder" order "$ran $ran"
}

test_failed() {
    echo broken >"$one/src/code.txt"
    start
    test_status=8 run_hook "$one" "$automatic"
    check "failing tests block with status 2" [ $? -eq 2 ]
    check "and the reason on stdout" has "$root/out" '"decision": "block"'
    "$heavy" --timing sleep 2 &
    sleep 0.3
    start
    run_hook "$one" "$automatic"
    check "code that is known to fail is not waited for" [ $? -eq 2 -a "$(took_ms)" -lt 1000 ]
    check "but reported again" has "$root/out" "tests fail (code unchanged since that run)"
    (echo "$by_hand" | "$one/$hook" --always >/dev/null 2>&1) &
    sleep 0.4
    run_hook "$one" "$automatic"
    check "unless a run by hand already waits to try it again" [ $? -eq 0 -a ! -s "$root/out" ]
    wait
    echo wrapped >"$one/src/code.txt"
    "$heavy" --timing sleep 1 &
    sleep 0.3
    "$heavy" bash -c "echo '{}' | $hook --always" >/dev/null 2>&1 &
    sleep 0.4
    run_hook "$one" "$automatic"
    check "also one that is started through bash -c" [ $? -eq 0 -a ! -s "$root/out" ]
    wait
    echo mentioned >"$one/src/code.txt"
    "$heavy" --timing bash -c "sleep 1; : $hook" &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "but not a job that only names the hook" [ $? -eq 2 ]
    wait
    (echo "$automatic" | test_s=1.5 "$one/$hook" >/dev/null 2>&1) &
    sleep 0.6
    run_hook "$one" "$automatic"
    check "nor the automatic run of another session" [ $? -eq 2 ]
    check "which it names" has "$root/out" "another run of these tests, or a build that holds their lock, in $one"
    wait
    echo broken again >"$one/src/code.txt"
    test_status=8 run_hook "$one" "$by_hand"
    start
    run_hook "$one" "$by_hand" --always
    check "--always tests it again" order "$ran"

    rm "$state/asks"
    mkdir "$state/asks"   # can't be opened as a file
    echo new >"$one/src/code.txt"
    start
    run_hook "$one" "$automatic"
    check "without a place to take, the hook warns and doesn't block" [ $? -eq 1 ]
    check "says why" has "$root/err" "can't use the locks"
    check "and doesn't test" order ""
    mv "$heavy" "$root/gone"
    run_hook "$one" "$automatic"
    check "nor does it block without heavy.sh" [ $? -eq 1 ]
    check "but says that it is missing" has "$root/err" "heavy.sh is missing"
}

"test_$1"
exit $failed

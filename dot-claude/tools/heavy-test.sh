#!/usr/bin/env bash
# Tests for heavy.sh and for how the stop hook in development-workflow.md waits, in
# a made-up home folder with a made-up project in two worktrees, another project and
# a folder outside git. Run it from the workflow's repository.
# The groups run side by side, about 15 seconds in all, mostly asleep. Needs
# bwrap: each group sees only its own processes, so neither a real build nor
# another group is waited for.
set -uo pipefail

here=$(dirname "$(readlink -f "$0")")
groups=(place kill inside projects compilers names scripts now estimate waiting times hook failed)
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
END
# The hook as the document has it, with a made-up build and tests as the project's part.
awk '/^### /{ here = /test-on-stop\.sh/ } !here { next } /^```$/ { exit } code; /^```bash$/ { code = 1 }' "$workflow" \
    | awk '/^# ---- From here on/ { print "build_dir=build; paths=(src)"
        print "build_and_test() { echo build >>$calls; echo test >>$calls; sleep ${test_s:-0}; return ${test_status:-0}; }"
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

test_place() {
    start
    "$heavy" bash -c "$(say a 1.5)" &
    sleep 0.4
    in_ "$two" bash -c "$(say b)" 2>"$root/err"
    wait
    check "a second job, in another worktree, starts after the first has ended" order "a a-end b b-end"
    check "it says which job it waits for" has "$root/err" "waiting for: bash -c echo a"
    check "and where that runs" has "$root/err" "(in $PWD, since "
    check "and, in the end, how long it waited" has "$root/err" "starts after waiting 0 min "

    # Two wait at once, so one of them sees the other take the place.
    "$heavy" bash -c 'sleep 1.2; : first' &
    sleep 0.3
    "$heavy" bash -c 'sleep 2.5; : left' 2>"$root/left" &
    "$heavy" bash -c 'sleep 2.5; : right' 2>"$root/right" &
    wait
    check "it says so again when another job takes the place" \
        [ "$(cat "$root/left" "$root/right" | grep -c 'waiting for: .*: \(left\|right\) (in')" = 1 ]
    check "but only then" [ "$(cat "$root/left" "$root/right" | grep -c 'waiting for: ')" = 3 ]

    "$heavy" bash -c 'echo out; exit 7' >"$root/out" 2>"$root/err"
    check "the exit status is the command's" [ $? -eq 7 ]
    check "nothing but the command writes to stdout" [ "$(cat "$root/out")" = out ]
    check "a job that need not wait says nothing" [ ! -s "$root/err" ]

    start
    timeout 3 "$heavy" "$heavy" bash -c "$(say inner)"
    check "a job inside a job doesn't wait for itself" order "inner inner-end"
}

test_kill() {
    "$heavy" sleep 60 &
    sleep 0.4
    kill -9 $!
    wait 2>/dev/null
    start
    timeout 3 "$heavy" bash -c "$(say next)"
    check "a killed job frees its place, also with its command still running" order "next next-end"

    start
    "$heavy" bash -c 'sleep 60 & disown'
    timeout 3 "$heavy" bash -c "$(say next)"
    check "a program that a job leaves running doesn't keep the place" order "next next-end"
}

test_projects() {
    local folder
    for folder in "$other" "$outside"; do
        start
        "$heavy" bash -c "$(say a 0.8)" &
        sleep 0.4
        in_ "$folder" bash -c "$(say b 1.5)" 2>"$root/err" &
        sleep 1.6
        "$heavy" bash -c "$(say c)" 2>"$root/err2"
        wait
        check "a job in $(basename "$folder") waits for one in a project, and the reverse" order "a a-end b b-end c c-end"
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
        "$heavy" true 2>"$root/err"
        check "a $name started without heavy.sh is waited for" [ "$(took_ms)" -ge 1400 ]
        check "and named" has "$root/err" "waiting for: $name (in $PWD, started without heavy.sh): no estimate"
        wait
    done
}

test_inside() {
    local outer
    printf '#!/bin/bash\n"$@"\necho outer >>"$calls"\n' >"$root/bin/ctest"   # a script has its own name as process name
    chmod +x "$root/bin/ctest"
    start
    "$root/bin/ctest" bash -c "sleep 0.5; '$heavy' bash -c 'echo inner >>\"$calls\"'" &
    sleep 0.2
    timeout 8 "$heavy" bash -c "$(say next)" 2>/dev/null   # has the place, and waits for the ctest
    check "a job that a job started without heavy.sh runs doesn't wait for it" order "inner outer next next-end"
    pkill -f "$root/bin/ctest"
    start
    echo '{}' | timeout 4 "$root/bin/ctest" "$one/$hook" >/dev/null
    check "nor do the hook's tests" order "build test outer"

    echo 'import subprocess, sys; subprocess.run(sys.argv[1:])' | tee "$root/study_x.py" >"$root/pytest.py"
    for outer in "-m pytest" "$root/study_x.py"; do
        start
        PYTHONPATH=$root timeout 4 python3 $outer "$heavy" bash -c "$(say inner)" 2>/dev/null
        check "nor does one that python3 ${outer##*/} runs" order "inner inner-end"
    done

    cp "$(command -v sleep)" "$root/bin/ninja"
    "$root/bin/ninja" 60 &
    sleep 0.2   # until it is the ninja
    kill -STOP $!
    python3 -c 'import subprocess, sys, time; p = subprocess.Popen([sys.argv[1], "0"]); time.sleep(60)' "$root/bin/ninja" &
    sleep 0.4
    check "one is stopped, one is dead" [ "$(pgrep -c -r T -x ninja) $(pgrep -c -r Z -x ninja)" = "1 1" ]
    timeout 3 "$heavy" true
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
        "$heavy" true 2>"$root/err"
        check "a $script.py started without heavy.sh is waited for" [ "$(took_ms)" -ge 1400 ]
        check "and named" has "$root/err" "waiting for: $script.py (in "
        wait
    done

    cp "$root/study_x.py" "$root/pytest.py"
    start
    PYTHONPATH=$root python3 -W ignore -m pytest &
    sleep 0.2
    "$heavy" true 2>"$root/err"
    check "python -m pytest is waited for, also with options" [ "$(took_ms)" -ge 1400 ]
    check "and named" has "$root/err" "waiting for: pytest (in "
    wait

    start
    python3 -I "$root/my_study_x.py" &
    sleep 0.2
    "$heavy" true
    check "a script with another name is not waited for" [ "$(took_ms)" -lt 1200 ]
    wait
    mv "$HOME/.claude/tools/heavy-names.sh" "$root/names"
    start
    "$root/bin/my_solver" 1.5 &
    python3 -I "$root/study_x.py" &
    sleep 0.2
    "$heavy" true
    check "without heavy-names.sh the computer's own names are not waited for" [ "$(took_ms)" -lt 1200 ]
    wait
    mv "$root/names" "$HOME/.claude/tools/heavy-names.sh"

    start
    "$heavy" sleep 1 &
    sleep 0.3
    timeout 7 "$heavy" python3 -I "$root/study_x.py" 2>/dev/null &
    timeout 7 "$heavy" python3 -I "$root/study_x.py" 2>/dev/null &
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
    PATH=$root/bin:$PATH "$heavy" true 2>/dev/null
    check "a job that is between two programs is waited for" [ "$(took_ms)" -ge 1400 ]
    wait
}

test_now() {
    start
    "$heavy" bash -c 'sleep 60; : holder' &
    sleep 0.3
    in_ "$two" --now bash -c "$(say late)" >"$root/out"
    check "--now ends with status 75 if another job runs" [ $? -eq 75 ]
    check "at once" [ "$(took_ms)" -lt 900 ]
    check "without running the command" order ""
    check "and prints that job" has "$root/out" ": holder (in $PWD, since "
    kill -9 $!
    wait 2>/dev/null

    cp "$(command -v sleep)" "$root/bin/ctest"
    "$root/bin/ctest" 1.5 &
    sleep 0.2
    timeout 5 "$heavy" --now true >"$root/out"
    check "also if that was started without heavy.sh" [ $? -eq 75 ]
    check "and prints that one" has "$root/out" "ctest (in $PWD, started without heavy.sh)"
    wait
    "$heavy" --now bash -c 'echo out; exit 7' >"$root/out"
    check "if none runs, --now runs the command" [ $? -eq 7 -a "$(cat "$root/out")" = out ]
    "$heavy" --now 2>/dev/null
    check "no command is refused" [ $? -eq 2 ]

    check "a job that has ended is not in the file any more" [ ! -s "$state/job" ]
    flock "$state/job" sleep 1 &
    sleep 0.2
    "$heavy" --now true >"$root/out"
    check "a job that has not written its name yet is called that" has "$root/out" "a job that just began: "
    wait

    # A study starts one my_solver after another: that is still one thing to wait for.
    cp "$(command -v sleep)" "$root/bin/my_solver"
    (for i in 0.51 0.52 0.53 0.54; do "$root/bin/my_solver" $i; done) &
    sleep 0.2
    "$heavy" true 2>"$root/err"
    check "the same program again is not told again" [ "$(grep -c 'waiting for' "$root/err")" = 1 ]
    wait
}

# holder <command> <usual seconds...>: runs it as a job with these earlier times
# and prints what --now says about it.
holder() {
    local s
    for s in "${@:2}"; do echo "$s $one/.git bash -c $1"; done >"$state/times"
    "$heavy" bash -c "$1" &
    sleep "${wait_s:-0.3}"
    in_ "$two" --now true
    wait
}

test_estimate() {
    local times=$state/times
    check "without an earlier run it says so" [ "$(holder 'sleep 1; : new' | sed 's/.*): //')" = "no earlier run to estimate from" ]
    # All seven: 120 s. The last five: 240 s.
    check "the estimate is the median of the last five runs, less the time gone" \
        [ "$(holder 'sleep 1; : known' 1 1 600 60 1200 240 120 | sed 's/.*): //')" = "about 4 min left" ]
    check "time gone counts" [ "$(wait_s=2.5 holder 'sleep 3; : gone' 61 | sed 's/.*): //')" = "about 1 min left" ]
    check "a job over its time says so" \
        [ "$(wait_s=2.2 holder 'sleep 3; : slow' 1 | sed 's/.*): //')" = "already longer than its usual 1 min" ]
}

test_waiting() {
    local times=$state/times
    cp "$(command -v sleep)" "$root/bin/my_solver"
    echo "240 $one/.git true" >"$times"
    "$root/bin/my_solver" 2 &
    sleep 0.2
    "$heavy" true 2>/dev/null &
    sleep 0.4
    in_ "$two" --now true >"$root/out"
    check "who waits behind a waiting job learns what holds both up" \
        has "$root/out" "true (in $PWD, itself waiting for: my_solver (in $PWD, started without heavy.sh))"
    check "and how long that job takes then" has "$root/out" ": then takes about 4 min"
    wait
    "$root/bin/my_solver" 1 &
    sleep 0.2
    "$heavy" bash -c 'sleep 2.5; : after' 2>/dev/null &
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
        in_ "$folder" sleep 1 &
        sleep 0.3
        "$heavy" --now true | sed 's/.*): //'
        wait
    done >"$root/out"
    check "each project, or folder outside git, has times of its own" \
        [ "$(cat "$root/out")" = $'about 4 min left\nabout 10 min left\nabout 20 min left' ]
}

run_hook() { echo "$2" | "$1/$hook" "${@:3}" >"$root/out" 2>"$root/err"; }

by_hand='{}' automatic='{"hook_event_name": "Stop"}'
again='{"hook_event_name": "Stop", "stop_hook_active": true}' ran="build test"
test_hook() {
    start
    echo "240 $one/.git bash -c sleep 5; : study" >"$state/times"
    in_ "$two" bash -c 'sleep 5; : study' &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "behind another job, the automatic run hands back to Claude" [ $? -eq 2 ]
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

    "$heavy" sleep 2 &
    sleep 0.3
    start
    run_hook "$two" "$automatic"
    check "code that has passed is not waited for" [ $? -eq 0 -a "$(took_ms)" -lt 1000 ]
    check "nor tested again" order ""
    wait

    echo changed | tee "$one/src/code.txt" >"$two/src/code.txt"
    start
    "$heavy" sleep 1 &
    sleep 0.3
    run_hook "$one" "$by_hand" &
    run_hook "$two" "$by_hand"
    wait
    check "two worktrees that wait with the same code test it once" order "$ran"

    echo slow >"$one/src/code.txt"
    (echo "$by_hand" | test_s=1.5 "$one/$hook" >/dev/null 2>&1) &
    sleep 1
    run_hook "$one" "$automatic"
    check "while a run by hand tests here, the automatic one says nothing" [ $? -eq 0 -a ! -s "$root/out" ]
    wait
}

test_failed() {
    echo broken >"$one/src/code.txt"
    start
    test_status=8 run_hook "$one" "$automatic"
    check "failing tests block with status 2" [ $? -eq 2 ]
    check "and the reason on stdout" has "$root/out" '"decision": "block"'
    "$heavy" sleep 2 &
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
    "$heavy" sleep 1 &
    sleep 0.3
    "$heavy" bash -c "echo '{}' | $hook --always" >/dev/null 2>&1 &
    sleep 0.4
    run_hook "$one" "$automatic"
    check "also one that is started through bash -c" [ $? -eq 0 -a ! -s "$root/out" ]
    wait
    echo mentioned >"$one/src/code.txt"
    "$heavy" bash -c "sleep 1; : $hook" &
    sleep 0.3
    run_hook "$one" "$automatic"
    check "but not a job that only names the hook" [ $? -eq 2 ]
    wait
    (echo "$automatic" | test_s=1.5 "$one/$hook" >/dev/null 2>&1) &
    sleep 0.6
    run_hook "$one" "$automatic"
    check "nor the automatic run of another session" [ $? -eq 2 ]
    check "which it names" has "$root/out" "test-on-stop.sh (in $one, since "
    wait
    echo broken again >"$one/src/code.txt"
    test_status=8 run_hook "$one" "$by_hand"
    start
    run_hook "$one" "$by_hand" --always
    check "--always tests it again" order "$ran"

    rm "$state/job"
    mkdir "$state/job"   # can't be opened as a file
    echo new >"$one/src/code.txt"
    start
    run_hook "$one" "$automatic"
    check "without a place to take, the hook warns and doesn't block" [ $? -eq 1 ]
    check "says why" has "$root/err" "can't use the lock"
    check "and doesn't test" order ""
    mv "$heavy" "$root/gone"
    run_hook "$one" "$automatic"
    check "nor does it block without heavy.sh" [ $? -eq 1 ]
    check "but says that it is missing" has "$root/err" "heavy.sh is missing"
}

"test_$1"
exit $failed

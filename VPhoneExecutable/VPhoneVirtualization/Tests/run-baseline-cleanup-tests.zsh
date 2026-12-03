#!/bin/zsh
# Two like-named machine directories and ordinary processes. No VM or Launchpad.
set -euo pipefail
unsetopt BG_NICE
baseline="${0:a:h}/run-launchpad-baseline.sh"
tmp=$(mktemp -d)
tmp=${tmp:A}
typeset -a parents children
typeset -A launched_apps
# Only these two direct children were started by the fixture. Their pipe closes
# when they exit, so their VM stand-ins also exit without signalling a saved child PID.
finish() {
    local p
    for p in ${parents[@]}; do
        if [[ "$(ps -p "$p" -o ppid= | tr -d ' ')" == "$$" ]]; then kill "$p" 2>/dev/null || true; fi
        wait "$p" 2>/dev/null || true
    done
    /bin/rm -rf "$tmp"
}
trap finish EXIT
eval "$(sed -n '/^machine_pid() {/,/^}/p; /^vm_up()/p; /^vm_gone()/p; /^launchpad_pids() {/,/^}/p; /^record_app() {/,/^}/p;
    /^record_vm() {/,/^}/p; /^record_detached_vm() {/,/^}/p;
    /^owns_vm() {/,/^}/p; /^quit_app() {/,/^}/p; /^cleanup() (/,/^)/p' "$baseline")"
sed -n '/^#include <dlfcn.h>/,/^C$/p' "$baseline" | sed '$d' > "$tmp/rpid.c"
rpid_tool="$tmp/rpid"
/usr/bin/clang -Wall -Wextra -Werror "$tmp/rpid.c" -o "$rpid_tool"
cat > "$tmp/fixture.c" <<'C'
#include <stdio.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>

int main(int argc, char **argv) {
    if (argc == 1) {
        char c;
        signal(SIGINT, SIG_DFL);
        return read(STDIN_FILENO, &c, 1) < 0;
    }
    if (argc != 2) return 1;
    if (!strcmp(argv[1], "--idle")) { for (;;) pause(); }
    int ends[2];
    if (pipe(ends) < 0) return 1;
    pid_t child = fork();
    if (child == 0) {
        close(ends[1]);
        if (dup2(ends[0], STDIN_FILENO) < 0) _exit(1);
        close(ends[0]);
        execl(argv[1], argv[1], NULL);
        _exit(1);
    }
    if (child < 0) return 1;
    close(ends[0]);
    FILE *f = fopen("child.pid", "w");
    if (!f) return 1;
    fprintf(f, "%d\n", child);
    fclose(f);
    return waitpid(child, NULL, 0) == child ? 0 : 1;
}
C
/usr/bin/clang -Wall -Wextra -Werror "$tmp/fixture.c" -o "$tmp/vphone-cli"
cp "$tmp/vphone-cli" "$tmp/vphone-vm"
name=lab
for lib in 'one [a]' 'two [b]'; do
    mkdir -p "$tmp/$lib/$name"
    (cd "$tmp/$lib/$name" && exec "$tmp/vphone-cli" "$tmp/vphone-vm") &
    parents+=($!)
    for i in {1..250}; do [[ -s "$tmp/$lib/$name/child.pid" ]] && break; sleep 0.02; done
    [[ -s "$tmp/$lib/$name/child.pid" ]] || { print -u2 'fixture failed to start'; exit 1; }
    children+=("$(<"$tmp/$lib/$name/child.pid")")
done
library="$tmp/one [a]"
vmdir="$library/$name"
work="$tmp/scratch"
detach_output=""
[[ "$(machine_pid)" == "$children[1]" ]]
(
    machine_pid() { return 2; }
    vm_up && [[ "$(vm_gone)" == 0 ]]
)
owned_vm=$("$rpid_tool" identity "$children[2]")
cleanup
kill -0 "$children[1]" "$children[2]"
owned_vm="$children[1]:0:0"
cleanup
kill -0 "$children[1]" "$children[2]"
# A detached parent receipt from another library must not authorize stopping this VM.
owned_vm=""
detach_output="$tmp/detach.out"
print -r -- "pid $parents[2]" > "$detach_output"
cleanup
kill -0 "$children[1]" "$children[2]"
print -r -- "pid $parents[1]" > "$detach_output"
cleanup
for i in {1..150}; do kill -0 "$children[1]" 2>/dev/null || break; sleep .02; done
if kill -0 "$children[1]" 2>/dev/null; then print -u2 'owned child did not stop'; exit 1; fi
kill -0 "$parents[2]" "$children[2]"
wait "$parents[1]"
parents=("$parents[2]")
vmdir="$tmp/two [b]/$name"
[[ "$(machine_pid)" == "$children[2]" ]]
if "$rpid_tool" quit "$children[2]" "$children[2]:0:0"; then exit 1; fi
kill -0 "$children[2]"
detach_output=""
record_vm >/dev/null
owns_vm
cleanup
for i in {1..150}; do kill -0 "$children[2]" 2>/dev/null || break; sleep .02; done
if kill -0 "$children[2]" 2>/dev/null; then exit 1; fi
wait "$parents[1]"
parents=()
[[ "$(vm_gone)" == 1 ]]
app_exe="$tmp/one [a]/vphone-launchpad.app/Contents/MacOS/vphone-launchpad"
mkdir -p "${app_exe:h}"
cp "$tmp/vphone-cli" "$app_exe"
"$app_exe" --idle &
parents+=($!)
for i in {1..150}; do [[ "$(launchpad_pids "$app_exe")" == "$parents[1]" ]] && break; sleep .02; done
print 'starting vphone-launchpad…' > "$tmp/start.err"
record_app "$app_exe" "$tmp/start.err"
[[ -n "${launched_apps[$parents[1]]:-}" ]]
quit_app "$parents[1]"
wait "$parents[1]" || [[ $? == 143 ]]
parents=()
print "Baseline cleanup stopped only the recorded instance in its library."

# _sigint_run <marker> <cmd...>: start <cmd> in its own session, send SIGINT to its
# process group once <marker> exists, and set INT_RC (negative: died of that signal) and
# INT_ERR (its stderr). With INT_REPEAT=1 it sends one every ms until <cmd> ends:
# at 20 ms a gap of one fork was missed on an idle host and hit on a busy one. Python,
# because a bash background job starts with SIGINT ignored. Needs DEVAGENT_TMP (#1064).
# #338: every loaded setup layer sources the hermetic-env guard (pins / git config / TZ / locale).
. "$(dirname "${BASH_SOURCE[0]}")/../lib/hermetic-env.bash"

_sigint_run() {
    INT_RC="$(python3 - "$1" "$DEVAGENT_TMP/int.err" "${@:2}" <<'PY'
import os, signal, subprocess, sys, time
marker, err, cmd = sys.argv[1], sys.argv[2], sys.argv[3:]
with open(err, "wb") as e:
    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=e,
                         start_new_session=True,
                         preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
    end = time.time() + 120
    while not os.path.exists(marker) and p.poll() is None and time.time() < end:
        time.sleep(0.05)
    if not os.path.exists(marker):
        p.kill(); print("no-marker"); sys.exit(0)
    os.killpg(p.pid, signal.SIGINT)
    end = time.time() + 120
    while os.environ.get("INT_REPEAT") and p.poll() is None and time.time() < end:
        time.sleep(0.001)
        if p.poll() is None:
            os.killpg(p.pid, signal.SIGINT)
    try:
        print(p.wait(timeout=120))
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL); print("no-exit")
PY
)"
    INT_ERR="$(cat "$DEVAGENT_TMP/int.err")"
    echo "rc=$INT_RC"; echo "$INT_ERR"
}

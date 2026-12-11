# suite-timing fixture (#1268): run only through the profiler (suite-timing.sh profile --mem).
# Leaves one `setsid env -i` process (a new session and an empty environment, so no
# environment marker could find it); it is reparented to the watcher when the test's
# process exits. argv[0] starts st-leak-$ST_FX_TOKEN- (the test file's pkill backstop).
@test "leak: a cleared-environment setsid leftover" {
  setsid env -i /bin/bash -c "exec -a st-leak-$ST_FX_TOKEN-e sleep 8" </dev/null >/dev/null 2>&1 3>&- &
}

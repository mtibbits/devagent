# suite-timing fixture (#1268): run only through the profiler (suite-timing.sh profile --mem).
# One test holds 64 MiB of WRITTEN (resident) memory for 1 s; one writes an 8 MiB file
# under its test tmpdir and holds it 1.5 s (the scratch proxy's known amount).
@test "holder: 64 MiB resident for 1 s" {
  python3 -c 'import time; b = bytearray(b"\x01") * (64 << 20); time.sleep(1.0)'
}
@test "holder: an 8 MiB scratch file for 1.5 s" {
  head -c $((8 << 20)) /dev/zero >"$BATS_TEST_TMPDIR/scratch.bin"
  sleep 1.5
}

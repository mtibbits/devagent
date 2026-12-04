# suite-timing fixture: top-level code runs per test outside the timed span, and
# setup() is defined below the first @test.
sleep 0.02
@test "toplevel one" { true; }
setup() {
  sleep 0.05
}
@test "toplevel two" { true; }

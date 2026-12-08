# suite-timing fixture: a preamble whose setup() fails.
setup() { false; }
@test "failsetup one" { true; }

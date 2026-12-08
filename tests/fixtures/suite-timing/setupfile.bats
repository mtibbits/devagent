# suite-timing fixture: setup_file time is outside every test's --timing span.
setup_file() { sleep 0.3; }
@test "setupfile one" { true; }

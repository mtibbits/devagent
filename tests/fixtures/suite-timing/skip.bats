# suite-timing fixture: one pass, a skip with a reason, a bare skip.
@test "skip pass" { true; }
@test "skip with reason" { skip "fixture reason"; }
@test "skip bare" { skip; }

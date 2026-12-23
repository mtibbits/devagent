# example/repo#902 — export a project's records to other tools

- State: open
- Author: @someone
- Labels:

---

## Scope
Operators want to take a project's records out of the tool. Add an export
command that writes them in the common formats, keeps large projects fast, and
leaves out anything sensitive.

## Acceptance criteria
- [ ] `export` writes a project's records in the common formats
- [ ] a large project exports quickly
- [ ] sensitive fields are left out
- [ ] an interrupted export can be continued
- [ ] old exports are cleaned up

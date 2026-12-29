## Dispatch contract (#284 — thinking-class up-delegation)

Planning is the INVERSE of #151's checking dispatch: a checker wants
isolation (paths, no author context); a planner is better the more
operator INTENT it holds — packaged to disk, never "paste the
conversation".

1. **When to dispatch.** Resolve the tier AND READ THE EXIT CODE — do not
   collapse the codes with `|| true` (#561; see the rc table below):

   ```bash
   err="$(mktemp)"
   tier="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/step-model.sh" <project> 2 "$ISSUE_DIR" 2>"$err")"; rc=$?
   prov="$(cat "$err")"; rm -f "$err"
   ```
   <!-- This fenced snippet is byte-pinned to the checking-class contract's by
        tests/dispatch-contract.bats, which also executes it per exit code and
        requires exactly ONE bash fence per contract file: add no second bash
        example here, and reflow this snippet only together with its sibling. -->

   (canonical step number 2; the thinking class).
   Write the issue directory's absolute path for `$ISSUE_DIR`: nothing sets that
   variable for you, and an empty one exits 1 (#884).

   | rc | meaning | action |
   |----|---------|--------|
   | 0 | a tier resolved | dispatch a fresh-context planner with that model override |
   | 2 | the reserved `inherit` token | **stay INLINE** — FINAL (#583); see the note below |
   | 3 | nothing configured | stay INLINE |
   | 1 | **error: a bad/unreadable marker, or an empty issue directory** | **STOP.** Fix or remove the marker, or pass the directory; never silently fall inline |

   **rc 2 stays INLINE — decided and final (#583; ratifies the #561 review-F1
   choice, which had shipped as an open question).** `inherit` is the operator's
   escape from a project pin back to the class's DEFAULT shape, and this class's
   default shape is inline at the session model: inline drafting already runs
   there, so there is nothing to up-delegate. The checking class dispatches on
   rc 2 only because ITS default shape is a fresh-context fork; planning is the
   inverse (top of this file). Under the rejected alternative,
   dispatch-with-`model: inherit`, a project thinking pin plus
   `implementation-model: inherit` would produce a THIRD behavior — a
   fresh-context fork at the session model — and no marker value could express
   "plain inline on this issue". That fresh-context shape stays reachable on
   demand through the explicit operator instruction (rule 5's `model: inherit`
   case).

   Inline IS the fully-informed default here and dispatch exists for
   up-delegation — this deliberately differs from #151, where dispatch is
   unconditional. An explicit operator instruction ("dispatch the draft" /
   "plan inline") overrides either way. If the resolved tier is unavailable at
   dispatch, retry once with no override and record the fallback form (rule 5).

   **Every planner dispatch names the planner agent (#1221).** The rc-0 row,
   an operator-instructed dispatch and the retry after an unavailable tier all
   use the Agent tool with `subagent_type: devagent:plan-drafter`; they differ
   only in the `model:` override (the tier, or none). The agent pins no model,
   so a dispatch with no `model:` runs at the session model and both `inherit`
   records in rule 5 stay true. The Agent tool rejects an unknown agent type
   rather than substituting `general-purpose`, so a mistyped name would stop
   every dispatched draft; the name is test-pinned. If the Agent tool rejects
   the planner as an unknown agent type (a session that loaded its agents
   before this one existed), STOP and tell the operator to restart the session
   or to instruct "plan inline"; never retry as `general-purpose`, which
   silently restores the tool cost this agent removes.

   **Why rc 1 must STOP (#561).** Before #561 this rule resolved the tier with
   `$(… || true)`, which mapped rc 1, 2 and 3 alike to an empty string ⇒ "stay
   inline". #561 made `step_models_tier`'s structural marker faults apply to the
   THINKING class as well as the checking one, so rc 1 became reachable at step 2
   for the first time — and a broken keyed marker would have silently disabled
   draft dispatch instead of stopping. That is the same silent fallback the
   CHECKING-class dispatch contract forbids (its rc-1 row says STOP), at the one
   place `implementation-model` is enforced.
   <!-- The sibling contract is referenced by CLASS above, never by filename, on
        purpose: tests/dispatch-contract.bats treats any file that names a
        dispatch-contract doc as a POINTER STUB rather than a full-contract
        carrier, so writing that filename anywhere in this file silently drops
        THIS file out of the asserted carrier set. Do not "helpfully" add it --
        and note this comment cannot name it either, for exactly that reason.
        Nor may this file name the step-14 draft-MR command: the class-map sweep
        in tests/generic-templates.bats selects the homes it checks by that
        command's bare name, and this file would then count as a twelfth home. -->

   **Per-issue `.devagent-step-models` markers DO apply to this step (#561).**
   The KEYED marker form (`thinking: <token>`) covers the thinking class, so a
   per-issue marker can steer draft's planner. (The legacy BARE token form
   remains checking-class only, so it is still invisible here — the pre-#561
   claim that markers never apply to draft was true only of that form.)
2. **Package intent to disk, then dispatch paths.** Before dispatching,
   write `<issue-dir>/intent.md` from the resolved `intent_template`
   (§12 registry key) — sections: `## Goals`, `## Constraints`,
   `## Rejected alternatives`, `## Answers` (append-only across
   rounds) — distilled from `$NOTE`, the conversation's constraints,
   and any scope answers. The dispatch prompt carries NO
   conversation transcript; its content is: the absolute paths of
   `issue.md` and `intent.md`, the issue's tree (the `tree=` line of
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/issue-context.sh" <project> <Issue-N>`,
   `<Issue-N>` being the issue directory's basename),
   `$NOTE` verbatim, the output path `<issue-dir>/imPlan.md`, the
   contract duties the planner must honor (provenance header grammar,
   the question-return protocol, the house plan shape, the draft
   command's Plan budget, which overrides writing-plans' complete-code
   rule, and rule 8's register check) — and, when that call's
   `pending_comments_file=` line is not empty, that file's path as a
   REQUIRED input (the Phase-6 revision flow; a re-draft that omits
   it silently drops reviewer feedback). After improve's re-draft (while a `redraft:` Log entry follows improve's
   last `round:` entry, in every dispatch round, not only the first; spec
   §5.2), the report of the run that line names, `analysis/<date>-improve-run<R>.md`, is a REQUIRED input
   too: its findings are why the plan is drafted again. When the call exits
   non-zero, do not dispatch: print its stderr and stop. When the planner stops
   and has not written this round's plan (`imPlan.md` is missing, or unchanged
   since the dispatch), do not dispatch again: send it one message,
   `The matcher did not return.` After a second such stop, draft inline.
3. **Question-return protocol (ask-don't-guess, dispatched).** A
   dispatched planner cannot ask the operator anything. If packaged
   intent leaves a load-bearing gap, the planner writes the plan with
   an `## Open questions (dispatch round N)` section INSTEAD of
   guessed content for the affected parts. A discovery that FALSIFIES
   an intent.md premise is an open question too — correct the record,
   but route the decision the correction opens back to the operator
   rather than resolving it unilaterally (sourced from the #284
   dogfood, where a planner corrected a false "guard already exists"
   premise unilaterally — the behavior this rule now forbids). The main session answers
   into intent.md's `## Answers` and re-dispatches. Bounded: at most
   two rounds; if questions remain, fall back to INLINE drafting
   (the operator is one message away there), reading intent.md — the
   accumulated Answers are the inline draft's input, not dead state.
4. **Round overwrite exemption.** Within a round sequence, the round-N
   plan supersedes round N-1 WITHOUT triggering the existing-imPlan
   halt below; that halt applies only to a NEW `/devagent:draft`
   invocation. The round number is DERIVED, not remembered: count the
   `## Open questions (dispatch round N)` headings already answered in
   intent.md's `## Answers` — that makes the bound enforceable across
   sessions. A re-draft starts the count again: before its first dispatch
   the main session appends the line `Re-draft after improve run <R>.` to
   `## Answers`, and the count takes only the headings answered below the
   last such line.
5. **Provenance header.** A DISPATCHED imPlan.md carries the #151
   grammar as its first two lines, BEFORE the `# Issue-N:` title:
   `context: subagent` and `model: <tier>` (or
   `model: inherit (fallback from <tier>)` on the retry-once
   degradation; an operator-instructed dispatch with an EMPTY tier
   records `model: inherit`). Inline drafting writes NO header (no
   `context: inline` line — absence = inline, which keeps the
   historical plan corpus valid). The imPlan template does not define
   these lines; the planner prepends them.
6. **Finalization is the MAIN session's, once.** The marker files
   (draft command item 6), clearing `pending_comments_file` (item 7), the
   log entry (item 8), and the checklist mark happen ONLY after the
   FINAL accepted plan — questions resolved, or the bound exhausted
   and the inline fallback finished. A round plan still carrying
   UNRESOLVED `## Open questions` is never what `/devagent:scope`
   sees (an explicitly emptied/"None" section on the accepted plan is
   fine — it is the record that the protocol ran).
7. **Generalization note.** The other thinking-class steps (9/10/11/14)
   can adopt this contract later; draft is the payoff case and the
   only carrier today.
8. **The pothole register.** The planner finds the entries that fit itself, through
   `devagent:pothole-matcher`, the only agent it may start (#1358).
   `${CLAUDE_PLUGIN_ROOT}` is the directory that holds this file's `docs/`:
   write its path out. Do not read the register yourself. Run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" write <project> <Issue-N> --for draft`
   on its own. Start one agent with the Agent tool:
   `subagent_type: devagent:pothole-matcher`, the text after `prompt=` as its
   prompt, no `model`, and `run_in_background: false` when the tool offers it.
   Its reply may arrive later as a notification: until it has arrived, run
   nothing and end your turn. If anything else wakes you first (a notice that it
   stopped, a message that it did not return), that is a failure. After the
   reply run
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/pothole-pages.sh" check <run> '<line>'`,
   where `<line>` is the last line of the reply that starts with `matched ` or
   `FAILED `, copied as it stands but for any `'`, or nothing when there is
   none. On exit 0, Read every `read=` file whole, judge those entries, and copy
   the text after `line=` as the register line. If one of them cannot be read
   whole, do not start again: write
   `Pothole register: not read whole: a match file could not be read` instead,
   use no entry from the others, and go on as after a second failure. On any
   other exit, or after such a failure, start again from `write`, once. After a
   second failure write
   `Pothole register: not read whole: the matcher failed twice: <reason>`, with
   the refusal ids or `did not return` as the reason, and use no entry from
   either reply. After a second failure list no matches and finish the plan.
   When `write` itself fails, do not run it again: write the `not read whole`
   form with its message as the reason, list no matches and finish the plan.
   When no agent can be started, because you have no Agent tool or the call says
   that this agent type or nesting is not available, read the whole register
   yourself, as follows, and write the `read whole` form:
   `bash "${CLAUDE_PLUGIN_ROOT}/scripts/template.sh" --project <project> show potholes`.
   Read all of it. Run the command above on its own. When its output is too
   large for a command result, the result shows only a preview and names the
   file that holds the whole output: read that file with the Read tool and
   `allow_large: true`. If that is refused or comes back short, read consecutive
   pages with `offset` and `limit`, each starting at the line after the last
   one, to the final line. Never cut lines short, sample the file, or search it
   instead of reading it. `<N>` is what `grep -c '^- ' <that file>` prints, or,
   when the result showed all of it, the number of its lines that start `- `. If
   you could not read all of it, write the `not read whole` form with the
   reason, head the list of matches `Matches (incomplete):`, and finish the
   plan.
   The plan's `## Potholes considered` starts with one line, at the start of its
   line, in one of three forms (#1355):
   `Pothole register: matched, <M> of <N> entries, every page returned, sha256 <12 hex>`,
   `Pothole register: read whole, <N> entries` or
   `Pothole register: not read whole: <reason>`. After a match list no N/A ids:
   the register line stands for them. The improve step's own check is the
   backstop.

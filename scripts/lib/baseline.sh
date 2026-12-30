#!/usr/bin/env bash
# scripts/lib/baseline.sh — resolve an issue's baseline ref/SHA (#536).
#
# EXTRACTED VERBATIM-IN-BEHAVIOR from branch.sh, which was its sole home and where
# it was inseparable from issue-branch creation. spike.sh (#536) is the second
# consumer: it needs the SAME resolved baseline to cut a throwaway worktree, and a
# second copy of this four-outcome logic would drift (#82).
#
# SHAPE — SETTER-GLOBALS, deliberately NOT a `$(...)` function:
#   * it `die`s on several branches and `warn`s on others, and a die inside command
#     substitution dies only in the SUBSHELL, so the caller sails on (Issue-120);
#   * it returns FIVE values, and side-channel vars do not survive `$(...)` (Issue-282).
# Choose the shape before writing the code — that is the pothole both issues record.
#
# CONTRACT: `baseline_resolve <project> <issue_dir> [no-fallback]` sets
#   BASELINE_REF         the ref that was resolved (default_baseline or the #162 override)
#   BASELINE_SHA         its resolved commit SHA
#   BASELINE_OVERRIDE    1 when the per-issue .devagent-baseline override supplied the ref, else 0
#   BASELINE_SOURCE_DIR  the project's source_dir (callers use it AFTER this call)
#   BASELINE_NOT_REFRESHED  empty, or why the fetch failed when the ref was used as the clone
#                        has it and the remote did not confirm it as current (#843): the
#                        caller prints the remedy, which differs
# and leaves CWD at the source dir (branch.sh has always depended on that `cd`;
# preserved exactly rather than "cleaned up", so the extraction stays behavior-preserving).
# `no-fallback` (#944) changes one outcome: where the default mode falls back to source_dir's
# HEAD with a warning, it dies. For an issue whose recorded worktree is not source_dir, that
# HEAD is some other work's.
#
# `baseline_ref_name <project> <issue_dir>` (#1122) is the no-fetch half: it sets
#   BASELINE_REF and BASELINE_OVERRIDE (as above) and nothing else, with NO git call and
#   NO `cd`, and dies with the #162 messages on an empty or invalid marker. A read-only
#   caller (claims-check.sh) names the ref without fetching; baseline_resolve calls it.
#
# Requires the caller to have sourced: io.sh (die/warn), config.sh
# (config_get_project_field), conn-diag.sh (conn_diag_message), upstream.sh
# (upstream_remote_configured, fetch_timeout_resolve, net_capture, bounded_git,
# git_err_line; #843), and to have
# $DEVAGENT_GIT set. No lib self-sources its deps — that is the house convention.
# baseline_ref_name needs only io.sh and config.sh.
#
# Source-only file: do not execute directly.

baseline_ref_name() {
  local project="$1" issue_dir="$2"
  local baseline baseline_file baseline_override override_ref

  baseline="$(config_get_project_field "$project" default_baseline)"

  # Per-issue baseline override (#162). A .devagent-baseline marker in the issue
  # dir (mirroring .devagent-type/.devagent-title) cuts the branch from a
  # non-default base, for issues whose targets live only on an integration branch
  # (e.g. a fork-only harness on dev/all-prs). It is INTENTIONAL: unlike the
  # default-baseline path below it must not silently fall back to HEAD (cf. #72).
  baseline_file="$issue_dir/.devagent-baseline"
  baseline_override=0
  if [ -r "$baseline_file" ]; then
      # Strip all whitespace: a git ref carries none, and this collapses an
      # all-whitespace marker to empty so it is rejected rather than passed on.
      override_ref="$(tr -d '[:space:]' < "$baseline_file")"
      [ -n "$override_ref" ] || die "$baseline_file is empty (no baseline ref)"
      # Treat strictly as a git ref: reject anything outside the ref charset so a
      # marker can never inject shell metacharacters into the git invocations.
      case "$override_ref" in
      *[!A-Za-z0-9._/-]*) die "invalid baseline ref '$override_ref' in $baseline_file (allowed: A-Za-z0-9 . _ / -)" ;;
      esac
      baseline="$override_ref"
      baseline_override=1
  fi
  # shellcheck disable=SC2034  # return channel (see CONTRACT)
  BASELINE_REF="$baseline"
  # shellcheck disable=SC2034  # return channel (see CONTRACT)
  BASELINE_OVERRIDE="$baseline_override"
}

# _baseline_fetch_cause <exit code> <git's stderr> — set _BASELINE_CAUSE to why the baseline
# fetch failed, for a message: `<cause>[; git: <git's text>]` (#843). The class comes from the
# whole text (#269). For one it does not name, git's text is the diagnosis (a held ref lock is
# no network failure); only a fetch that said nothing gets the grouped wording.
_baseline_fetch_cause() {
  git_err_line "$2"
  case "$1" in
      124|137) _BASELINE_CAUSE="the fetch timed out after ${FETCH_TIMEOUT_SECS}s; raise DEVAGENT_FETCH_TIMEOUT if the remote is only slow, or load the ssh key or credential helper if it asks for one" ;;
      *)       _BASELINE_CAUSE="$(conn_diag_message "$2" || true)"
               if [ -z "$_BASELINE_CAUSE" ]; then
                   _BASELINE_CAUSE="the fetch failed"
                   [ -n "$GIT_ERR_LINE" ] || _BASELINE_CAUSE+=": offline, host down, auth, or transient network error"
               fi ;;
  esac
  _BASELINE_CAUSE+="${GIT_ERR_LINE:+; git: $GIT_ERR_LINE}"
}

# _baseline_is_current <remote> <full ref name> <sha> — rc 0 iff <remote> answers that the
# branch behind <full ref name> (refs/remotes/<remote>/<branch>) is at <sha>. One bounded
# question (#843): `git fetch` exits 1 when any one ref cannot be updated (a stale ref in the
# way, another session's lock), though it updated the others, the baseline maybe among them.
_baseline_is_current() {
  local branch="${2#"refs/remotes/$1/"}"
  [ "$branch" != "$2" ] || return 1
  net_capture bounded_git "$FETCH_TIMEOUT_SECS" ls-remote --exit-code "$1" "refs/heads/$branch" || return 1
  [ "${NET_OUT%%[[:space:]]*}" = "$3" ]
}

baseline_resolve() {
  local project="$1" issue_dir="$2" mode="${3:-}"
  local baseline source_dir baseline_override
  local base_remote remote_configured=0 fetch_rc=0 not_fetched="" hint baseline_sha
  case "$mode" in ''|no-fallback) ;; *) die "baseline_resolve: unknown mode '$mode'" ;; esac

  source_dir="$(config_get_project_field "$project" source_dir)"
  baseline_ref_name "$project" "$issue_dir"     # setter-globals; never $( … )
  baseline="$BASELINE_REF"
  baseline_override="$BASELINE_OVERRIDE"

  cd "$source_dir" || die "cannot enter source_dir '$source_dir'"
  # First path component of a remote/branch baseline names the remote to fetch; for
  # a purely local-branch baseline (e.g. dev/all-prs → "dev") it is not a configured
  # remote, so the fetch fails harmlessly and the baseline still resolves locally.
  base_remote="$(echo "$baseline" | cut -d/ -f1)"
  # Fetch that remote, but CAPTURE the outcome rather than uniformly absorbing it as
  # "already up to date" (#244). A failed fetch against a *configured* remote means
  # the remote was unreachable (offline, host down, auth, transient), not that the
  # ref is absent — the resolution block below uses not_fetched (why that fetch failed,
  # else empty) to tell those apart. git's stderr is only quoted there (#269).
  # #1016: a project on the local code backend has no remote to fetch; its
  # default_baseline is a local branch, resolved as it stands.
  local code_local=0
  config_code_is_local "$project" && code_local=1
  if [ "$code_local" = 0 ]; then
      # #843: the fetch is bounded and never asks for a credential, since this runs in
      # unattended chains.
      fetch_timeout_resolve
      upstream_remote_configured . "$base_remote" && remote_configured=1
      if command -v timeout >/dev/null 2>&1; then
          net_capture bounded_git "$FETCH_TIMEOUT_SECS" fetch --quiet "$base_remote" || fetch_rc=$?
          if [ "$remote_configured" = 1 ] && [ "$fetch_rc" -ne 0 ]; then
              _baseline_fetch_cause "$fetch_rc" "$NET_ERR"
              not_fetched="$_BASELINE_CAUSE"
          fi
      elif [ "$remote_configured" = 1 ]; then
          die "timeout(1) is not on PATH, so the fetch of '$base_remote' cannot be bounded, and an unbounded one can hang an unattended chain (#660, #843). No branch or worktree was created. Put coreutils' timeout on PATH (Linux, WSL and Git Bash ship it), then re-run"
      fi                                  # no such remote: a fetch could only have failed
  fi
  # Resolve baseline ref. #1016: a local project's default_baseline resolves only as
  # a local branch — a leftover origin/main would resolve to a ref nothing fetches.
  local ref="$baseline"
  [ "$code_local" = 1 ] && [ "$baseline_override" -eq 0 ] && ref="refs/heads/$baseline^{commit}"
  BASELINE_NOT_REFRESHED=""
  if baseline_sha="$("$DEVAGENT_GIT" rev-parse --verify "$ref" 2>/dev/null)"; then
      # #843: the ref is here but the fetch failed, so it may be behind. Usable offline, so
      # warn and go on. A local branch is not what the fetch refreshes: nothing is stale. Nor
      # is a ref that the remote confirms; one that timed out is not asked again.
      if [ -n "$not_fetched" ]; then
          local full_ref
          full_ref="$("$DEVAGENT_GIT" rev-parse --symbolic-full-name "$ref" 2>/dev/null)" || full_ref=""
          if [[ "$full_ref" == refs/heads/* ]]; then :
          elif [ "$fetch_rc" -ne 124 ] && [ "$fetch_rc" -ne 137 ] \
               && _baseline_is_current "$base_remote" "$full_ref" "$baseline_sha"; then :
          else
              # shellcheck disable=SC2034  # return channel (see CONTRACT)
              BASELINE_NOT_REFRESHED="$not_fetched"
              warn "could not refresh '$baseline' from remote '$base_remote' ($not_fetched); using the last-known commit ${baseline_sha:0:7} (committed $("$DEVAGENT_GIT" log -1 --date=short --format=%cd "$baseline_sha")), which may be behind"
          fi
      fi
  elif [ "$baseline_override" -eq 1 ]; then
      # An explicit per-issue override that does not resolve is a hard error —
      # NEVER silently fall back to HEAD or default_baseline (that is the #72
      # mis-base hazard). Fail before any branch is created.
      hint=""
      [ -z "$not_fetched" ] || hint=" — the fetch of '$base_remote' failed ($not_fetched), so the ref may exist there"
      die "per-issue baseline '$baseline' does not resolve as a git ref in $source_dir; refusing to fall back$hint"
  elif [ "$code_local" = 1 ]; then
      # #1016: no remote to blame and no fetch to retry — never fall back to HEAD.
      die "default_baseline '$baseline' does not resolve in $source_dir; a local project's default_baseline must be an existing local branch — refusing to fall back to HEAD (#72)"
  else
      # Default-baseline path. Three outcomes, not two (#244):
      #  (a) remote NOT configured (offline / no-remote fixture) → fall back to
      #      HEAD, but LOUDLY.
      #  (b) remote configured but the fetch FAILED → the remote was unreachable
      #      (offline, host down, auth, transient). The ref may legitimately exist
      #      remotely; we just never reached it. Do NOT call it pruned/typo'd, and
      #      do NOT fall back to HEAD (would wrong-base on a network blip).
      #  (c) remote configured and the fetch SUCCEEDED but the ref still does not
      #      resolve → genuinely pruned/typo'd/deleted ref.
      # (b) and (c) both refuse a silent HEAD fallback — that is the #72 mis-base
      # hazard: stacking the branch on whatever is checked out (often the previous
      # issue's branch) so ship later bases the PR on the wrong parent.
      if [ "$remote_configured" = 1 ]; then
          if [ -n "$not_fetched" ]; then
              die "default_baseline '$baseline' could not be confirmed — remote '$base_remote' is configured but unreachable ($not_fetched); refusing to fall back to HEAD (would wrong-base) — reconnect and retry, or fix default_baseline if the ref is gone (#72, #244, #269)"
          fi
          die "default_baseline '$baseline' does not resolve though remote '$base_remote' was reached and fetched (pruned, typo'd, or deleted ref?); refusing to fall back to HEAD — fix default_baseline or restore the ref (#72)"
      fi
      [ "$mode" != no-fallback ] \
          || die "default_baseline '$baseline' is unresolvable and remote '$base_remote' is not configured; refusing to fall back to the HEAD of $source_dir, whose checkout is not this issue's (#72, #944) — configure the remote, fix default_baseline, or name a ref in $issue_dir/.devagent-baseline"
      warn "default_baseline '$baseline' unresolvable and remote '$base_remote' is not configured; falling back to HEAD ($("$DEVAGENT_GIT" rev-parse --short HEAD)) — the new branch will stack on the current checkout (#72)"
      baseline_sha="$("$DEVAGENT_GIT" rev-parse HEAD)"
  fi

  # shellcheck disable=SC2034  # these five ARE the return channel (setter-globals,
  # see the CONTRACT above) — consumed by branch.sh and spike.sh, not by this file.
  BASELINE_REF="$baseline"
  # shellcheck disable=SC2034  # return channel (see CONTRACT)
  BASELINE_SHA="$baseline_sha"
  # shellcheck disable=SC2034  # return channel (see CONTRACT)
  BASELINE_OVERRIDE="$baseline_override"
  # shellcheck disable=SC2034  # return channel (see CONTRACT)
  BASELINE_SOURCE_DIR="$source_dir"
}

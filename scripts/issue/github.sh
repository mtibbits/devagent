#!/usr/bin/env bash
# scripts/issue/github.sh — GitHub issue backend.
# Backend contract: implements the required issue verbs of spec §9.1
# (fetch, create, transition, state, comment-list), plus the optional
# state-list that `wbs update` reads (#703), issue-list that
# `wbs init --from-tracker` reads (#706), state-exists that the transition
# pre-check and doctor's tracker check share (#710), state-class
# (`<class>\t<reason>` for one issue) that the merge step reads (#885), the
# read-only events, events --kinds, comment-records and whoami (#712; read by
# trust.sh, quarantine.sh and sow.sh under a trust policy, and whoami by the
# leak gate with trust off), issue-fields (#953; pull's structured header read
# under a trust policy), the leak gate's two verbs (#966): the read verb
# repo-owner and the gated write post-comment, and a body edit's two (#967): the
# raw read issue-body and the gated write edit-body; and the two that a filing's
# dependency links use (#1390): the read viewer-permission and the write
# link-blocked-by. Output shape conforms to spec §9.3 and §9.3.1.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/paths.sh
source "${SCRIPT_DIR}/../lib/paths.sh"
# shellcheck source=../lib/io.sh
source "${SCRIPT_DIR}/../lib/io.sh"
# shellcheck source=../lib/config.sh
source "${SCRIPT_DIR}/../lib/config.sh"
# shellcheck source=../lib/transition.sh
source "${SCRIPT_DIR}/../lib/transition.sh"
# shellcheck source=../lib/issue-events.sh
source "${SCRIPT_DIR}/../lib/issue-events.sh"

_die() { echo "$*" >&2; exit 1; }
_need() { command -v "$1" >/dev/null 2>&1 || _die "$1 not found on PATH"; }

# _gh_json <gh-args…>
# Runs `gh <gh-args…>` and prints ONLY its stdout (the JSON). gh writes notices
# (update nags, deprecation warnings) to stderr even on success; capturing them
# with 2>&1 would prefix the JSON and break the downstream jq (#86, same class as
# the #27 fix in cmd_create). Stderr is kept separate and surfaced only when gh
# exits non-zero, as `gh <cmd> <subcmd> failed: <stderr>`.
_gh_json() {
  local out err
  err="$(mktemp)"
  if ! out="$(gh "$@" 2>"$err")"; then
    echo "gh $1 $2 failed: $(cat "$err")" >&2
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  printf '%s' "$out"
}

# _gh_view <repo> <num> <json-fields>
_gh_view() { _gh_json issue view "$2" --repo "$1" --json "$3"; }

# cmd_fetch: the spec §9.3 issue shape. The title is rendered on ONE line: a CR
# or LF in it becomes a space (#715), since a multi-line title could otherwise
# forge the header lines below it — `- Labels:` is read from the header by
# issue_labels, under a trust policy by the floor too.
# The header values cmd_fetch prints and cmd_issue_fields returns (#953): one
# definition, so the two verbs cannot drift. Prepended to both jq programs.
_GH_HEADER_JQ='
  def gh_state: (.state // "unknown") | ascii_downcase;
  def gh_author: "@" + (.author.login // "unknown");
  def gh_date: (.createdAt // "") | split("T")[0];
'

cmd_fetch() {
  local repo="${1:?repo required}"
  local num="${2:?issue number required}"
  _need gh
  _need jq

  local json
  json="$(_gh_view "$repo" "$num" 'title,state,author,labels,url,body,comments,createdAt')" || return 1

  printf '%s' "$json" | jq -r --arg repo "$repo" --arg num "$num" "$_GH_HEADER_JQ"'
    def label_csv:
      if (.labels|length) == 0 then "" else
        (.labels | map(.name) | join(", "))
      end;
    def comment_block:
      .comments | map(
        "### @" + (.author.login // "unknown")
        + " · " + ((.createdAt // "") | split("T")[0])
        + "\n\n" + (.body // "")
      ) | join("\n\n");

    "# " + $repo + "#" + $num + " — " + ((.title // "(no title)") | gsub("[\r\n]"; " ")) + "\n\n"
    + "- State: " + gh_state + "\n"
    + "- Author: " + gh_author + "\n"
    + "- Labels: " + label_csv + "\n"
    + "- URL: " + (.url // "") + "\n"
    + "- Created: " + gh_date + "\n\n"
    + "---\n\n"
    + (.body // "") + "\n\n"
    + "---\n\n"
    + "## Comments (" + ((.comments | length) | tostring) + ")\n"
    + (if (.comments | length) > 0 then "\n" + comment_block + "\n" else "" end)
  '
}

# cmd_issue_fields <repo> <num> (#953): ONE JSON line of display-ready header
# fields plus the body, from one issue view. The five header keys carry the
# values cmd_fetch prints (`open`, `@alice`, `YYYY-MM-DD`), so a caller formats
# nothing per backend. The title is raw (a multi-line title stays multi-line):
# the composer, not this read, decides how to render it.
cmd_issue_fields() {
  local repo="${1:?repo required}"
  local num="${2:?issue number required}"
  _need gh
  _need jq
  local json
  json="$(_gh_view "$repo" "$num" 'title,state,author,labels,url,body,createdAt')" || return 1
  printf '%s' "$json" | jq -c "$_GH_HEADER_JQ"'{
    title: (.title // ""),
    body: (.body // ""),
    state: gh_state,
    author: gh_author,
    labels: [.labels[]?.name],
    url: (.url // ""),
    createdAt: (gh_date // "")
  }'
}

cmd_state() {
  local repo="${1:?repo required}"
  local num="${2:?issue number required}"
  _need gh
  _need jq
  local json
  json="$(_gh_view "$repo" "$num" 'state')" || return 1
  printf '%s' "$json" | jq -r '.state | ascii_downcase'
}

cmd_comment_list() {
  local repo="${1:?repo required}"
  local num="${2:?issue number required}"
  _need gh
  _need jq
  local json
  json="$(_gh_view "$repo" "$num" 'comments')" || return 1
  printf '%s' "$json" | jq -r '
    def comment_block:
      .comments | map(
        "### @" + (.author.login // "unknown")
        + " · " + ((.createdAt // "") | split("T")[0])
        + "\n\n" + (.body // "")
      ) | join("\n\n");
    "## Comments (" + ((.comments | length) | tostring) + ")\n"
    + (if (.comments | length) > 0 then "\n" + comment_block + "\n" else "" end)
  '
}

cmd_create() {
  local repo="${1:?repo required}"
  local title="${2:?title required}"
  local body_file="${3:-}"
  _need gh
  if [ "$#" -ge 3 ]; then shift 3; else shift "$#"; fi
  local args=(--repo "$repo" --title "$title")
  # #89: a non-empty body_file must exist — otherwise gh would file the literal
  # path string as the body. Empty body_file keeps github's inline-body leniency.
  if [ -n "${body_file}" ]; then
    [ -f "${body_file}" ] || { echo "github.sh: body file not found: ${body_file}" >&2; return 2; }
    args+=(--body-file "${body_file}")
  else
    args+=(--body "")
  fi
  # #89: honor repeatable --label (custom.sh contract; gitlab/jira parity) and
  # reject unknown args instead of silently dropping them.
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --label)
        [ -n "${2:-}" ] || { echo "github.sh: --label needs a value" >&2; return 2; }
        args+=(--label "$2"); shift 2 ;;
      *) echo "github.sh: unknown create arg: $1" >&2; return 2 ;;
    esac
  done
  local out
  # Capture gh's STDOUT only — do NOT add 2>&1 here (unlike the other verbs):
  # gh writes tips/notices/warnings to stderr, and they must not pollute the
  # URL we parse the issue number from below (#27).
  out="$(gh issue create "${args[@]}")" || return
  # gh prints the new issue's URL (…/issues/N); the backend contract (file.sh,
  # gitlab.sh, the mock) is a bare number. Emit the trailing path segment, but
  # fail loudly if it isn't numeric so a future gh output change surfaces
  # instead of silently corrupting filed.toml (the #27 bug class).
  local num="${out##*/}"
  case "$num" in
    ''|*[!0-9]*) echo "github.sh: could not parse issue number from gh output: $out" >&2; return 1 ;;
  esac
  printf '%s\n' "$num"
}

# _stage_label <stage> <project>: the GitHub label a semantic stage names for
# <project>, or empty when it has none — stage_map_target's precedence (env
# override, then github_labels, then issue_workflow; scripts/lib/transition.sh).
# The seam #703's in-progress signal and claim-at-pull read. There is no
# built-in default: #710 retired in_progress/done/blocked, which no caller
# passes. Returns 1 when the config cannot be read.
_stage_label() { stage_map_target github "${2:-}" "$1"; }

# _gh_label_exists <repo> <name>: 0 when <repo> has a label named exactly
# <name> (case-insensitively, as GitHub names labels), 4 when it has none, 1
# when the lookup itself failed — a failed lookup never answers 4. gh's
# --search is fuzzy and server-side (#710 U3, measured with gh 2.95.0), so the
# exact match is made here: a substring or a lookalike never counts.
_gh_label_exists() {
  local json n
  json="$(_gh_json label list --repo "$1" --search "$2" --json name --limit 100)" || return 1
  n="$(printf '%s' "$json" | jq -r --arg n "$2" \
    '[.[] | select((.name | ascii_downcase) == ($n | ascii_downcase))] | length' | tr -d '\r')" || return 1
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  if [ "$n" -gt 0 ]; then return 0; fi
  return 4
}

# transition <repo> <num> <semantic-stage> [--project <name>] (spec §9.1):
# write the label the stage maps to for <project> and remove the other mapped
# stage labels the issue carries, so it never holds in-progress, in-review and
# done together. Without --project only the env override is read (#710: never
# an ambient DEVAGENT_PROJECT). Reads the issue first; already labelled with
# the target and no other stage label is success with no write. A label absent
# from the repo is never created (#87): exit 4 naming it. Exit: 0 landed /
# already there / no mapping (one warning, no gh call); 2 usage; 4 the target
# label is not on the repo; 1 anything else — gh reports 401/403/network as
# its own exit 1, so GitHub never answers 3.
cmd_transition() {
  transition_args github.sh "$@" || return
  local repo="$TA_REPO" num="$TA_NUM" stage="$TA_STAGE" project="$TA_PROJECT"
  case "$stage" in
    quarantine|claim) _gh_transition_policy "$repo" "$num" "$stage"; return ;;
  esac
  # #1046: every stage's map fields in one start, cleared before it returns
  stage_map_prime github "$project"
  local rc
  _gh_transition_mapped "$repo" "$num" "$stage" "$project"
  rc=$?
  config_prime_clear
  return "$rc"
}

# _gh_transition_mapped <repo> <num> <stage> <project>: cmd_transition's
# write for a mapped stage, inside its prime window. Called bare, so set -e
# acts in it as it did in cmd_transition; a failure that exits the process
# drops the memo with it.
_gh_transition_mapped() {
  local repo="$1" num="$2" stage="$3" project="$4" target others
  target="$(stage_map_target github "$project" "$stage")" || return 1
  if [ -z "$target" ]; then
    transition_unmapped github "$stage" "$project"
    return 0
  fi
  others="$(stage_map_others github "$project" "$stage" "$target")" || return 1
  # gh's --add-label/--remove-label take comma-separated lists, so a label
  # holding a comma would reach GitHub as two labels — a wrong write. Refuse
  # it before any gh call (#710 review).
  if [[ "$target" == *,* ]]; then
    echo "github.sh: label '$target' ($stage) contains a comma, which gh splits into two labels; rename it or change the mapping" >&2
    return 1
  fi
  _need gh
  _need jq
  local json present o remove=()
  json="$(_gh_view "$repo" "$num" labels)" || return 1
  present="$(printf '%s' "$json" | jq -r '.labels[]?.name' | tr -d '\r')" || return 1
  # Only a stage label the issue carries is named for removal, by the name it
  # carries (an absent one is a no-op, never an argument), in stage order.
  mapfile -t remove < <(stage_map_carried github "$present" "$others")
  # A stale stage label is refused on the same grounds, but only one the issue
  # carries: a label that is never sent cannot be split.
  for o in "${remove[@]+"${remove[@]}"}"; do
    if [[ "$o" == *,* ]]; then
      echo "github.sh: stage label '$o' on the issue contains a comma, which gh splits into two labels; rename it or change the mapping" >&2
      return 1
    fi
  done
  if [ -n "$(stage_map_carried github "$present" "$target")" ] && [ "${#remove[@]}" -eq 0 ]; then
    return 0
  fi
  _gh_add_label "$repo" "$num" "$target" "$stage" "change the mapping" "${remove[@]+"${remove[@]}"}"
}

# _gh_add_label <repo> <num> <label> <what> <fix> [<remove>...]: a
# transition's write — exit 4 naming <label> (<what>, and <fix> as the remedy)
# when the repo lacks it, else one edit adding <label> and removing each
# <remove>.
_gh_add_label() {
  local repo="$1" num="$2" label="$3" what="$4" fix="$5" rc=0 o
  shift 5
  _gh_label_exists "$repo" "$label" || rc=$?
  case "$rc" in
    0) ;;
    4) echo "github.sh: label '$label' ($what) not found on $repo; devagent does not create labels — create it or $fix" >&2
       return 4 ;;
    *) return 1 ;;
  esac
  local args=(issue edit "$num" --repo "$repo" --add-label "$label")
  for o in "$@"; do args+=(--remove-label "$o"); done
  _gh_json "${args[@]}" >/dev/null || return 1
}

# _gh_transition_policy <repo> <num> <quarantine|claim> (#714, #719): add the
# trust policy's label of that stage and nothing else — no stage label is
# removed, and neither write touches the other's label. The name comes from
# the policy alone: never an env override or config, so a session cannot point
# the write at another label. GitHub records no second `labeled` event for a
# label the issue carries, so a carried one is not sent; a claimer reads the
# holder back from `events`. Exit 2 with no policy or no such key; a policy that will not load is 1 (this verb's
# set stays 0/2/4/1 — the entry point reports 9 itself); 4 the label is not on
# the repo; 0 written or already there.
_gh_transition_policy() {
  local repo="$1" num="$2" stage="$3" label json
  # shellcheck source=../lib/trust.sh
  declare -F trust_locate_host >/dev/null || source "${SCRIPT_DIR}/../lib/trust.sh"
  trust_locate_host || { echo "github.sh: transition $stage: trust policy location: $TRUST_DEFECT" >&2; return 1; }
  if [ "$TRUST_HOST" = 1 ]; then
    _trust_load_try || { echo "github.sh: transition $stage: policy $TRUST_DIR: $TRUST_LOAD_ERR" >&2; return 1; }
    _need jq
    label="$("trust_${stage}_label")" || return 1
  fi
  if [ -z "${label:-}" ]; then
    echo "github.sh: transition $stage needs a trust policy with a $stage label" >&2
    return 2
  fi
  if [[ "$label" == *,* ]]; then
    echo "github.sh: label '$label' ($stage) contains a comma, which gh splits into two labels; rename it in the trust policy" >&2
    return 1
  fi
  _need gh
  json="$(_gh_view "$repo" "$num" labels)" || return 1
  if [ -n "$(stage_map_carried github "$(printf '%s' "$json" | jq -r '.labels[]?.name' | tr -d '\r')" "$label")" ]; then
    return 0
  fi
  _gh_add_label "$repo" "$num" "$label" "$stage" "change the trust policy"
}

# state-exists <repo> <label> (#710, spec §9.1 MAY): 0 the label exists on
# <repo>, 4 it does not, 2 usage; any other code is undetermined (1: gh
# failed — auth, network, …). The transition pre-check and doctor's tracker
# check share _gh_label_exists, so they cannot disagree.
cmd_state_exists() {
  if [ "$#" -ne 2 ] || [ -z "$1" ] || [ -z "$2" ]; then
    echo "github.sh: usage: state-exists <repo> <label>" >&2
    return 2
  fi
  _need gh
  _need jq
  _gh_label_exists "$1" "$2"
}

# gh_class($ip): a gh issue record's state-list class (#703); state-list and
# issue-list both prepend it, so the two verbs cannot drift (#706).
_GH_CLASS_JQ='
  def gh_class($ip):
    if .state == "CLOSED" then
      (if .stateReason == "COMPLETED" then "done"
       elif .stateReason == "NOT_PLANNED" or .stateReason == "DUPLICATE" then "not_planned"
       else "other" end)
    elif .state == "OPEN" then
      (if $ip != "" and any(.labels[]?; (.name | ascii_downcase) == ($ip | ascii_downcase))
       then "in_progress" else "open" end)
    else error("unrecognised state \(.state) on #\(.number)") end;'

# state-list <repo> (#703, spec §9.1 MAY): every issue of <repo>, one
# `<number>` TAB `<class>` line each, for `wbs update`. One `gh issue list`
# call (gh pages internally). Classes:
#   CLOSED + COMPLETED                 -> done
#   CLOSED + NOT_PLANNED / DUPLICATE   -> not_planned
#   CLOSED + any other reason          -> other
#   OPEN + the on_draft_start label    -> in_progress (_stage_label above, for
#                                         the per-call DEVAGENT_PROJECT that
#                                         `wbs update` sets; matched
#                                         case-insensitively, as GitHub names
#                                         labels; no mapping, no in_progress)
#   OPEN                               -> open
# Exit: 0 ok; 1 gh failure, unreadable config or no repo arg; 5 a record with
# an unrecognised state or unreadable JSON (fail closed: a renamed field must
# not read as a class). Never 2, which means "unknown verb" to `wbs update`.
cmd_state_list() {
  local repo="${1:-}"
  [ -n "$repo" ] || _die "issue/github.sh state-list: repo required"
  _need gh
  _need jq
  local ip json out
  ip="$(_stage_label on_draft_start "${DEVAGENT_PROJECT:-}")" || return 1
  json="$(_gh_json issue list --repo "$repo" --state all --limit 5000 \
    --json number,state,stateReason,labels)" || return 1
  out="$(printf '%s' "$json" | jq -r --arg ip "$ip" "$_GH_CLASS_JQ"'
    .[] | "\(.number)\t\(gh_class($ip))"')" || return 5
  if [ "$(printf '%s\n' "$out" | grep -c .)" = 5000 ]; then
    echo "github.sh: state-list returned the --limit of 5000 issues; older issues are missing" >&2
  fi
  [ -z "$out" ] || printf '%s\n' "$out"
}

# state-class <repo> <num> (#885, spec §9.1 MAY): one issue's state-list class
# and why it closed, `<class>` TAB `<reason>`, for the merge step's dependency
# check. One `gh issue view --json number,state,stateReason,labels` call. The
# class is gh_class("") — the shared rule, with no in-progress label, so an open
# issue is `open`; the reason is stateReason lowercased with `_` as a space
# (`not planned`), or `-` when there is none.
# Exit: 0 ok; 1 gh failure or bad args; 5 an unrecognised state or unreadable
# JSON. Never 2, which means "unknown verb".
cmd_state_class() {
  if [ "$#" -ne 2 ] || [ -z "$1" ] || ! [[ "$2" =~ ^[0-9]+$ ]]; then
    echo "github.sh: usage: state-class <repo> <num>" >&2
    return 1
  fi
  _need gh
  _need jq
  local json out
  json="$(_gh_view "$1" "$2" number,state,stateReason,labels)" || return 1
  out="$(printf '%s' "$json" | jq -r "$_GH_CLASS_JQ"'
    gh_class("") + "\t"
    + ((.stateReason // "") | tostring | ascii_downcase | gsub("_"; " ")
       | gsub("[\t\r\n]"; " ") | if . == "" then "-" else . end)')" || return 5
  printf '%s\n' "${out//$'\r'/}"
}

# issue-list <repo> (#706, spec §9.1 MAY): every issue of <repo> as one
# JSON Lines record (the contract and its checker: scripts/lib/wbs-import.py),
# sorted by number, for `wbs init --from-tracker`. One `gh issue list` call
# (gh pages internally) asks for the record fields; a gh older than 2.95
# lacks issueType/parent/blockedBy and exits 1 with `Unknown JSON field`
# (measured with 2.60), and then the same fields come from GraphQL pages of
# 100 instead. Both paths feed one normalizer, so their output is identical.
# Mapping: id <- number; state OPEN/CLOSED -> open/closed; class <- gh_class;
# created/closed <- createdAt/closedAt (date part); milestone <- its title;
# labels <- names; type <- issueType.name; parent <- parent.url; blocked_by
# <- blockedBy node urls (a node without one gets
# https://github.com/<repo>/issues/<number>); url <- url.
# Exit: 0 ok; 1 gh failure or no repo arg; 5 a record with an unrecognised
# state, a missing parent/blockedBy/issueType key or unreadable JSON, a
# repeated GraphQL cursor, or a truncated list (the --limit of 5000, or the
# GraphQL cap of 100 pages, reached). Never 2, which means "unknown verb".
_GH_ISSUE_JQ='
  def need($k): if has($k) then . else error("record #\(.number) lacks \($k)") end;
  sort_by(.number) | .[] | need("parent") | need("blockedBy") | need("issueType")
  | gh_class($ip) as $cls
  | (if .state == "CLOSED" then "closed" else "open" end) as $st
  | {id: (.number | tostring), title: (.title // ""), body: (.body // ""),
     state: $st, class: $cls,
     created: ((.createdAt // "")[0:10]),
     closed: (if $st == "closed" then ((.closedAt // "")[0:10]) else null end),
     milestone: (.milestone.title // null),
     labels: [.labels[]?.name],
     type: (.issueType.name // null),
     parent: (.parent.url // null),
     blocked_by: [.blockedBy.nodes[]? | (.url // "https://github.com/\($repo)/issues/\(.number)")],
     url: .url}'

# The GraphQL page shape, mapped onto `gh issue list --json` records.
_GH_GQL_QUERY='query($owner: String!, $name: String!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    issues(first: 100, after: $cursor, orderBy: {field: CREATED_AT, direction: ASC}) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number title body state stateReason createdAt closedAt
        milestone { title }
        labels(first: 100) { nodes { name } }
        issueType { name }
        parent { url }
        blockedBy(first: 100) { nodes { number url } }
        url
      }
    }
  }
}'
_GH_GQL_ADAPT_JQ='
  .data.repository.issues
  | if (.nodes | type) != "array" then error("GraphQL page lacks issues.nodes") else . end
  | .nodes | map(
      {number, title, body, state, stateReason: (.stateReason // ""), createdAt,
       closedAt, milestone, labels: (.labels.nodes // []), issueType, parent,
       blockedBy: {nodes: (.blockedBy.nodes // [])},
       url})'
_GH_GQL_MAX_PAGES=100

# _gh_issue_list_graphql <repo>: every issue as a gh-shaped JSON array.
_gh_issue_list_graphql() {
  local repo="$1" owner="${1%%/*}" name="${1#*/}" cursor="" pages=0 acc="" resp meta more
  local -A seen=()
  while :; do
    if (( pages >= _GH_GQL_MAX_PAGES )); then
      echo "github.sh: issue-list truncated: the GraphQL fallback reached its cap of ${_GH_GQL_MAX_PAGES} pages" >&2
      return 5
    fi
    local args=(api graphql -f "query=${_GH_GQL_QUERY}" -f "owner=${owner}" -f "name=${name}")
    [ -z "$cursor" ] || args+=(-f "cursor=${cursor}")
    resp="$(_gh_json "${args[@]}")" || return 1
    pages=$((pages + 1))
    meta="$(printf '%s' "$resp" | jq -r '.data.repository.issues.pageInfo
      | "\(.hasNextPage)\t\(.endCursor // "")"' | tr -d '\r')" || return 5
    acc+="$(printf '%s' "$resp" | jq -c "$_GH_GQL_ADAPT_JQ")"$'\n' || return 5
    IFS=$'\t' read -r more cursor <<<"$meta"
    [ "$more" = true ] || break
    [ -n "$cursor" ] || { echo "github.sh: issue-list GraphQL page has a next page but no cursor" >&2; return 5; }
    if [ -n "${seen[$cursor]:-}" ]; then
      echo "github.sh: issue-list GraphQL cursor repeated ($cursor); stopping" >&2
      return 5
    fi
    seen[$cursor]=1
  done
  printf '%s' "$acc" | jq -cs 'add // []' || return 5
}

cmd_issue_list() {
  local repo="${1:-}"
  [ -n "$repo" ] || _die "issue/github.sh issue-list: repo required"
  _need gh
  _need jq
  local ip json err msg ok=1 n
  ip="$(_stage_label on_draft_start "${DEVAGENT_PROJECT:-}")" || return 1
  err="$(mktemp)"
  json="$(gh issue list --repo "$repo" --state all --limit 5000 \
    --json number,title,body,state,stateReason,createdAt,closedAt,milestone,labels,issueType,parent,blockedBy,url \
    2>"$err")" || ok=0
  msg="$(cat "$err")"
  rm -f "$err"
  if [ "$ok" = 1 ]; then
    n="$(printf '%s' "$json" | jq 'length' | tr -d '\r')" || return 5
    if [ "$n" = 5000 ]; then
      echo "github.sh: issue-list truncated: gh returned its --limit of 5000 issues" >&2
      return 5
    fi
  elif [[ "$msg" == *'Unknown JSON field'* ]]; then
    json="$(_gh_issue_list_graphql "$repo")" || return
  else
    echo "gh issue list failed: $msg" >&2
    return 1
  fi
  printf '%s' "$json" | jq -c --arg ip "$ip" --arg repo "$repo" "$_GH_CLASS_JQ$_GH_ISSUE_JQ" || return 5
}

# --- #712: events, events --kinds, comment-records, whoami (spec §9.1 MAY,
# record shapes §9.3.1). Read-only. Their callers: under a trust policy,
# trust_entry_check asks whoami (#713) and the quarantine guard reads events
# (#714), and pull's statement-of-work pass reads events and comment-records
# (#953, scripts/lib/sow.sh); with trust off the leak gate's tracker check asks
# whoami (#966, scripts/lib/post-gate.sh). tests/events-trust-off.bats holds
# that list. The host
# comes from <repo> (HOST/OWNER/REPO, bare OWNER/REPO = github.com) and every
# call runs with GH_HOST unset; a bare repo under a GH_HOST naming another
# host is refused. Output is all-or-nothing: printed only after every call,
# page and check succeeded.
# Exit: 0 ok; 1 bad arguments, the wrong-host refusal or a failed gh call
# (incl. a GraphQL `errors` answer, which gh exits 1 on); 5 a malformed page
# or record, a failed cross-check, a non-total REST/GraphQL join or a walk
# that does not end. Never 2, which means "unknown verb". whoami splits a
# failed call (#713): 3 definitive (gh not logged in, HTTP 401, any other 4xx
# but a rate-limited 403); 75 could not run (no HTTP status line, 5xx, 429,
# 403 with x-ratelimit-remaining: 0).

_GH_REPO_RE='^(([A-Za-z0-9.-]+)/)?([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$'
_GH_EV_MAX_PAGES=100

# _gh_repo_syntax <repo>: 0 iff <repo> is [HOST/]OWNER/REPO (D-b). Sets
# BASH_REMATCH.
_gh_repo_syntax() {
  [[ "$1" =~ $_GH_REPO_RE ]] || return 1
  case "${BASH_REMATCH[3]}/${BASH_REMATCH[4]}" in
    ./*|../*|*/.|*/..) return 1 ;;
  esac
}

# _gh_target <verb> <repo>: set GT_HOST, GT_OWNER, GT_NAME. Never call it
# inside $(…): it sets globals. 1 on bad syntax or the wrong-host refusal.
_gh_target() {
  local verb="$1" repo="$2" host
  if ! _gh_repo_syntax "$repo"; then
    echo "github.sh: $verb: malformed repo '$repo' (want [HOST/]OWNER/REPO)" >&2
    return 1
  fi
  host="${BASH_REMATCH[2],,}"
  GT_OWNER="${BASH_REMATCH[3]}"
  GT_NAME="${BASH_REMATCH[4]}"
  if [ -z "$host" ]; then
    if [ -n "${GH_HOST:-}" ] && [ "${GH_HOST,,}" != github.com ]; then
      echo "github.sh: $verb: GH_HOST is '$GH_HOST' but '$repo' names no host; host-qualify the repo as HOST/OWNER/REPO" >&2
      return 1
    fi
    host=github.com
  fi
  GT_HOST="$host"
}

# _gh_ev_call <gh-args…>: _gh_json with GH_HOST unset.
_gh_ev_call() ( unset GH_HOST; _gh_json "$@" )

# _gh_ev_rest <path>: every page of a REST list, merged into one array.
_gh_ev_rest() {
  local out
  out="$(_gh_ev_call api --hostname "$GT_HOST" --paginate "$1?per_page=100")" || return 1
  printf '%s' "$out" | jq -cs '
    if all(.[]; type == "array") then add // []
    else error("a page of \($p) is not an array") end' --arg p "$1" || return 5
}

# _gh_gql_walk <cap> <conn-path> <start-cursor> <query> [gh -f/-F args…]
# Pages the connection at jq path <conn-path> (e.g. .data.node.userContentEdits)
# by $cursor and prints {"first": <page-1 response>, "nodes": [all nodes]}.
# 5 on an `errors` body, a page without the connection, an empty cursor with
# hasNextPage, a repeated cursor, or <cap> pages (the cap is an argument so a
# test can lower it). The twin of _gh_issue_list_graphql's guards.
_gh_gql_walk() {
  local cap="$1" path="$2" cursor="$3" query="$4" pages=0 first="" acc="" resp page nodes more
  shift 4
  local -A seen=()
  [ -z "$cursor" ] || seen[$cursor]=1
  while :; do
    if (( pages >= cap )); then
      echo "github.sh: GraphQL walk of $path reached its cap of $cap pages" >&2
      return 5
    fi
    local args=(api graphql --hostname "$GT_HOST" -f "query=$query" "$@")
    [ -z "$cursor" ] || args+=(-f "cursor=$cursor")
    resp="$(_gh_ev_call "${args[@]}")" || return 1
    pages=$((pages + 1))
    if [ -z "$resp" ]; then
      echo "github.sh: GraphQL page $pages of $path is empty" >&2
      return 5
    fi
    # One jq per page: the pageInfo line, then the nodes line.
    page="$(printf '%s' "$resp" | jq -r '
      if has("errors") then error("GraphQL errors: \(.errors | tojson)") else . end
      | '"$path"'
      | if type != "object" or (.nodes | type) != "array" or (.pageInfo.hasNextPage | type) != "boolean"
        then error("page lacks the connection") else . end
      | "\(.pageInfo.hasNextPage)\t\(.pageInfo.endCursor // "")", (.nodes | tojson)' | tr -d '\r')" || {
        echo "github.sh: GraphQL page $pages of $path is malformed" >&2
        return 5
      }
    (( pages > 1 )) || first="$resp"
    { IFS=$'\t' read -r more cursor; IFS= read -r nodes; } <<<"$page"
    acc+="$nodes"$'\n'
    [ "$more" = true ] || break
    if [ -z "$cursor" ]; then
      echo "github.sh: GraphQL page of $path has a next page but no cursor" >&2
      return 5
    fi
    if [ -n "${seen[$cursor]:-}" ]; then
      echo "github.sh: GraphQL cursor of $path repeated ($cursor); stopping" >&2
      return 5
    fi
    seen[$cursor]=1
  done
  { printf '%s\n' "$first"; printf '%s' "$acc"; } \
    | jq -cs '{first: .[0], nodes: (.[1:] | add // [])}' | tr -d '\r'
}

_GH_EV_ACTOR='__typename ... on User { databaseId } ... on Bot { databaseId } ... on Mannequin { databaseId } ... on Organization { databaseId }'
_GH_EV_EDITS="pageInfo { hasNextPage endCursor } nodes { editedAt deletedAt editor { $_GH_EV_ACTOR } }"
_GH_EV_Q_ISSUE="query(\$owner: String!, \$name: String!, \$num: Int!, \$cursor: String) {
  repository(owner: \$owner, name: \$name) { issue(number: \$num) {
    createdAt lastEditedAt includesCreatedEdit author { $_GH_EV_ACTOR }
    userContentEdits(first: 100, after: \$cursor) { $_GH_EV_EDITS } } } }"
_GH_EV_Q_TIMELINE="query(\$owner: String!, \$name: String!, \$num: Int!, \$cursor: String) {
  repository(owner: \$owner, name: \$name) { issue(number: \$num) {
    timelineItems(first: 100, after: \$cursor, itemTypes: [LABELED_EVENT, UNLABELED_EVENT, COMMENT_DELETED_EVENT]) {
      pageInfo { hasNextPage endCursor }
      nodes { __typename
        ... on LabeledEvent { id createdAt label { id name } }
        ... on UnlabeledEvent { id createdAt label { id name } }
        ... on CommentDeletedEvent { id createdAt actor { $_GH_EV_ACTOR } deletedCommentAuthor { $_GH_EV_ACTOR } } } } } } }"
_GH_EV_Q_COMMENTS="query(\$owner: String!, \$name: String!, \$num: Int!, \$cursor: String) {
  repository(owner: \$owner, name: \$name) { issue(number: \$num) {
    comments(first: 100, after: \$cursor) {
      pageInfo { hasNextPage endCursor }
      nodes { id databaseId lastEditedAt includesCreatedEdit userContentEdits(first: 100) { $_GH_EV_EDITS } } } } } }"
_GH_EV_Q_NODE="query(\$id: ID!, \$cursor: String) {
  node(id: \$id) { ... on IssueComment { userContentEdits(first: 100, after: \$cursor) { $_GH_EV_EDITS } } } }"

# The collector: [REST events, REST comments, W1 walk, W2 walk, W3 walk,
# nested walks] → {records, crecs}, both checked and sorted.
# shellcheck disable=SC2016  # a jq program, not shell
_GH_EV_JQ='
def atype_of($t): if $t == "User" then "user" elif $t == "Bot" then "bot" else "?" end;
def g_actor: if . == null then {actor: "?", atype: "?"}
  else {actor: ((.databaseId // "?") | tostring), atype: atype_of(.__typename)} end;
def r_actor($who): if $who == null then {actor: "?", atype: "?"}
  else {actor: (($who.id // "?") | tostring),
        atype: (if .performed_via_github_app != null then "app" else atype_of($who.type) end)} end;
def edits($inc; $what):
  (if $inc == true then
     (if length == 0 then error("\($what): includesCreatedEdit with no edit nodes") else .[:-1] end)
   else . end)
  | map(if .editedAt == null then error("\($what): an edit node has no editedAt") else . end);
def cross($last; $what):
  if $last != null and $last > ((map(.editedAt) | max) // "")
  then error("\($what): lastEditedAt \($last) is later than its newest edit") else . end;
.[0] as $ev | .[1] as $cm | .[2] as $w1 | .[4] as $w3
| ($w1.first.data.repository.issue) as $iss
| if ($iss | type) != "object" then error("the GraphQL issue is missing") else . end
| (.[5] | map({key: .id, value: .nodes}) | from_entries) as $more
| (.[3].nodes | map(select(.__typename == "LabeledEvent" or .__typename == "UnlabeledEvent"))) as $gl
| (.[3].nodes | map(select(.__typename == "CommentDeletedEvent"))) as $gd
| ($gl | map({key: .id, value: .}) | from_entries) as $glby
| ($ev | map(select(.event == "labeled" or .event == "unlabeled"))) as $rl
| ($rl | map({key: (.node_id // ""), value: .}) | from_entries) as $rlby
| if any($rl[]; ($glby[.node_id // ""] // null) as $t
      | $t == null or (($t.__typename == "LabeledEvent") != (.event == "labeled")))
  then error("a REST label event has no GraphQL twin") else . end
| if any($gl[]; ($rlby[.id] // null) == null)
  then error("a GraphQL label event has no REST twin") else . end
| ($w3.nodes | map({key: (.databaseId | tostring), value: .}) | from_entries) as $wby
| ($cm | map({key: (.id | tostring), value: true}) | from_entries) as $cby
| if any($cm[]; ($wby[.id | tostring] // null) == null)
  then error("a REST comment has no GraphQL twin") else . end
| if any($w3.nodes[]; ($cby[.databaseId | tostring] // null) == null)
  then error("a GraphQL comment has no REST twin") else . end
| ($w3.nodes | map(. as $c
    | {id: .databaseId,
       edits: ((.userContentEdits.nodes + ($more[$c.id] // []))
               | edits($c.includesCreatedEdit; "comment \($c.databaseId)")
               # The events cross-check covers the body only; a comment
               # last-edited past its newest edit fails comment-records.
               | if $mode == "crecs" then cross($c.lastEditedAt; "comment \($c.databaseId)") else . end)})) as $cedits
| {records: ([
    ({time: $iss.createdAt, seq: "?", kind: "created", detail: []} + ($iss.author | g_actor)),
    ($w1.nodes | edits($iss.includesCreatedEdit; "issue body") | cross($iss.lastEditedAt; "issue body")
      | .[] | {time: .editedAt, seq: "?", kind: "edited-body", detail: []} + (.editor | g_actor)),
    ($cedits[] | .id as $id | .edits[]
      | {time: .editedAt, seq: "?", kind: "edited-comment", detail: [$id]} + (.editor | g_actor)),
    ($gd[] | {time: .createdAt, seq: "?", kind: "deleted-comment",
              detail: ["?", ((.deletedCommentAuthor.databaseId // "?") | tostring)]} + (.actor | g_actor)),
    ($ev[] | . as $e
      | if .event == "renamed" then {kind: "edited-title", detail: []}
        elif .event == "labeled" or .event == "unlabeled" then {kind: .event, detail: [$glby[.node_id].label.id, .label.name]}
        elif .event == "closed" then {kind: "transitioned", detail: ["?", "closed"]}
        elif .event == "reopened" then {kind: "transitioned", detail: ["?", "open"]}
        elif .event == "assigned" or .event == "unassigned" then {kind: .event, detail: [((.assignee.id // "?") | tostring)]}
        else empty end
      | . + {time: $e.created_at, seq: $e.id} + ($e | r_actor($e.actor))),
    ($cm[] | {time: .created_at, seq: .id, kind: "commented", detail: [.id]} + r_actor(.user))
  ] | map(bc_rec_check) | bc_rec_sort),
  crecs: ([$cm[] | . as $c
    | {id: .id, created: .created_at, last_edited: $wby[.id | tostring].lastEditedAt, body: (.body // "")}
      + (r_actor($c.user) | {author: .actor, atype})]
    | map(bc_crec_check) | sort_by([.created, .id]))}
| if $mode == "events" then .records[] | bc_rec else .crecs[] | bc_crec end'

# _gh_ev_collect <mode> <num> <cap>: every call in the fixed order (REST
# events, REST comments, W1 issue edits, W2 timeline, W3 comments, then one
# nested walk per comment whose edits page on), then the collector; prints
# the <mode> (events | crecs) lines. Needs _gh_target's globals.
_gh_ev_collect() {
  local mode="$1" num="$2" cap="$3" base ev cm w1 w2 w3 nested="" line id cur out
  local vars=(-f "owner=$GT_OWNER" -f "name=$GT_NAME" -F "num=$num")
  base="repos/$GT_OWNER/$GT_NAME/issues/$num"
  ev="$(_gh_ev_rest "$base/events")" || return
  cm="$(_gh_ev_rest "$base/comments")" || return
  w1="$(_gh_gql_walk "$cap" .data.repository.issue.userContentEdits "" "$_GH_EV_Q_ISSUE" "${vars[@]}")" || return
  w2="$(_gh_gql_walk "$cap" .data.repository.issue.timelineItems "" "$_GH_EV_Q_TIMELINE" "${vars[@]}")" || return
  w3="$(_gh_gql_walk "$cap" .data.repository.issue.comments "" "$_GH_EV_Q_COMMENTS" "${vars[@]}")" || return
  local todo
  todo="$(printf '%s' "$w3" | jq -r '.nodes[]
    | if (.userContentEdits | type) != "object" or (.userContentEdits.nodes | type) != "array"
         or (.userContentEdits.pageInfo.hasNextPage | type) != "boolean"
      then error("comment \(.id): edits lack the connection") else . end
    | select(.userContentEdits.pageInfo.hasNextPage == true)
    | "\(.id)\t\(.userContentEdits.pageInfo.endCursor // "")"' | tr -d '\r')" || return 5
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id="${line%%$'\t'*}"
    cur="${line#*$'\t'}"
    if [ -z "$cur" ]; then
      echo "github.sh: comment $id edits have a next page but no cursor" >&2
      return 5
    fi
    out="$(_gh_gql_walk "$cap" .data.node.userContentEdits "$cur" "$_GH_EV_Q_NODE" -f "id=$id")" || return
    nested+="$(printf '%s' "$out" | jq -c --arg id "$id" '{id: $id, nodes: .nodes}' | tr -d '\r')"$'\n' || return 5
  done <<<"$todo"
  {
    printf '%s\n' "$ev" "$cm" "$w1" "$w2" "$w3"
    printf '%s' "$nested" | jq -cs '.'
  } | jq -rs --arg mode "$mode" "$BC_EVENTS_JQ$_GH_EV_JQ" | tr -d '\r' || return 5
}

_gh_ev_usage() {
  echo "github.sh: usage: events <repo> <num> | events --kinds <repo> | comment-records <repo> <num> | whoami <repo>" >&2
  return 1
}

# _gh_ev_args_ok <arg…>: no empty argument and none starting with '-'.
_gh_ev_args_ok() {
  local a
  for a in "$@"; do
    [ -n "$a" ] || return 1
    [[ "$a" != -* ]] || return 1
  done
}

cmd_events_kinds() {
  _gh_repo_syntax "$1" || {
    echo "github.sh: events --kinds: malformed repo '$1' (want [HOST/]OWNER/REPO)" >&2
    return 1
  }
  printf '%s\t%s\n' created full edited-title full edited-body full \
    edited-comment full deleted-comment detail-unknown labeled full \
    unlabeled full transitioned full assigned full unassigned full commented full
}

# events <repo> <num> | events --kinds <repo>
cmd_events() {
  if [ "$#" -eq 2 ] && [ "$1" = --kinds ]; then
    _gh_ev_args_ok "$2" || _gh_ev_usage || return
    cmd_events_kinds "$2"
    return
  fi
  _gh_ev_issue_verb events events "$@"
}

# comment-records <repo> <num>: one bc_crec line per comment, sorted by
# created then id; last-edited is the GraphQL lastEditedAt (empty when never
# edited). The same collector and calls as events, so the two cannot disagree;
# an empty issue prints nothing.
cmd_comment_records() { _gh_ev_issue_verb comment-records crecs "$@"; }

# _gh_ev_issue_verb <verb> <mode> <repo> <num>: the shared body of events and
# comment-records.
_gh_ev_issue_verb() {
  local verb="$1" mode="$2" out
  shift 2
  if [ "$#" -ne 2 ] || ! _gh_ev_args_ok "$@" || ! [[ "$2" =~ ^[1-9][0-9]{0,9}$ ]]; then
    _gh_ev_usage
    return 1
  fi
  _gh_target "$verb" "$1" || return 1
  _need gh
  _need jq
  out="$(_gh_ev_collect "$mode" "$2" "$_GH_EV_MAX_PAGES")" || return
  [ -z "$out" ] || printf '%s\n' "$out"
}

# whoami <repo>: the credential's numeric account id on <repo>'s host, from
# one `/user` call. A token that cannot name a user (an App installation
# token or Actions GITHUB_TOKEN answer 403), an expired one or no network
# exits 1; a 200 without a positive integer .id exits 5. Never falls back to
# config, git identity or auth/github.sh.
cmd_whoami() {
  if [ "$#" -ne 1 ] || ! _gh_ev_args_ok "$@"; then
    _gh_ev_usage
    return 1
  fi
  _gh_target whoami "$1" || return 1
  _need gh
  _need jq
  local out err rc=0 code="" first body id
  err="$(mktemp)"
  out="$(unset GH_HOST; gh api -i --hostname "$GT_HOST" user 2>"$err")" || rc=$?
  # #713: the status line of `gh api -i` separates a definitive answer (3: the
  # credential is refused) from a call that could not run (75: retry later).
  # Parsed in-shell: an early-closing reader (head) under pipefail would kill
  # the writer with SIGPIPE (141) once the head outgrows a pipe buffer.
  first="${out%%$'\n'*}"
  first="${first%$'\r'}"
  if [[ "$first" =~ ^HTTP/[0-9.]+\ ([0-9]{3})(\ .*)?$ ]]; then code="${BASH_REMATCH[1]}"; fi
  if [ "$rc" -ne 0 ] || [ "$code" != 200 ]; then
    cat "$err" >&2
    rm -f "$err"
    if [ "$rc" -eq 4 ]; then
      echo "github.sh: whoami: gh is not logged in to $GT_HOST" >&2
      return 3
    fi
    case "$code" in
      '' | 5?? | 429)
        echo "github.sh: whoami: /user on $GT_HOST could not run (${code:+HTTP $code}${code:-no HTTP status}); retry later" >&2
        return 75 ;;
      403)
        if awk 'h == 0 && /^\r?$/ { h = 1 } h == 0 && tolower($0) ~ /^x-ratelimit-remaining: *0\r?$/ { f = 1 } END { exit !f }' <<<"$out"; then
          echo "github.sh: whoami: /user on $GT_HOST could not run (HTTP 403, rate limit exhausted); retry later" >&2
          return 75
        fi ;;
    esac
    echo "github.sh: whoami: /user on $GT_HOST refused the credential (HTTP $code)" >&2
    return 3
  fi
  rm -f "$err"
  body="$(printf '%s\n' "$out" | tr -d '\r' | sed '1,/^$/d')"
  id="$(printf '%s' "$body" | jq -r 'if type == "object" and (.id | type) == "number" then .id else empty end' \
    2>/dev/null | tr -d '\r')" || id=""
  if ! [[ "$id" =~ ^[1-9][0-9]*$ ]]; then
    echo "github.sh: whoami: /user on $GT_HOST names no numeric account id" >&2
    return 5
  fi
  printf '%s\n' "$id"
}

# repo-owner <repo>: "<owner-id>\t<owner-login>" from one repos/<owner>/<repo>
# call (#966) — the leak gate's tracker check compares the id with whoami's.
# The host comes from <repo> and the call runs with GH_HOST unset, as the
# other read verbs above. Exit 1 on bad arguments, the wrong-host refusal or a
# failed call; 5 when the answer names no positive integer owner.id or no
# login of the form [A-Za-z0-9][A-Za-z0-9_-]*. Never 2. Stdout stays empty on
# every failure.
cmd_repo_owner() {
  if [ "$#" -ne 1 ] || ! _gh_ev_args_ok "$@"; then
    echo "github.sh: usage: repo-owner <repo>" >&2
    return 1
  fi
  _gh_target repo-owner "$1" || return 1
  _need gh
  _need jq
  local out line id login
  out="$(_gh_ev_call api --hostname "$GT_HOST" "repos/$GT_OWNER/$GT_NAME")" || return 1
  line="$(printf '%s' "$out" | jq -r '
    if type == "object" and (.owner | type) == "object"
       and (.owner.id | type) == "number" and (.owner.login | type) == "string"
    then "\(.owner.id)\t\(.owner.login)" else empty end' 2>/dev/null | tr -d '\r')" || line=""
  id="${line%%$'\t'*}"
  login="${line#*$'\t'}"
  if ! [[ "$id" =~ ^[1-9][0-9]*$ ]] || ! [[ "$login" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
    echo "github.sh: repo-owner: repos/$GT_OWNER/$GT_NAME on $GT_HOST names no numeric owner id and login" >&2
    return 5
  fi
  printf '%s\t%s\n' "$id" "$login"
}

# _gh_issue_read <num> <out-file>: one `repos/<owner>/<repo>/issues/<num>` read on
# the target _gh_target set. The body goes to <out-file> byte for byte (a null
# body is 0 bytes): base64 carries it out of jq, which would add CRs on Git
# Bash, and it is never held in $( … ), which drops final newlines. SETTER-GLOBAL
# GH_ISSUE_URL, the answer's html_url: call it bare. 1 on a failed call; 5 on an
# answer that is not an object with a string or null `body` and an https://
# `html_url`.
_gh_issue_read() {
  local out pair
  GH_ISSUE_URL=""
  out="$(_gh_ev_call api --hostname "$GT_HOST" "repos/$GT_OWNER/$GT_NAME/issues/$1")" || return 1
  pair="$(printf '%s' "$out" | jq -r '
    if type == "object" and has("body") and (.body | type | . == "string" or . == "null")
       and (.html_url | type) == "string" and (.html_url | test("^https://[^[:space:]]+$"))
    then "\(.html_url) \(.body // "" | @base64)" else empty end' 2>/dev/null | tr -d '\r')" || pair=""
  if [[ "$pair" != https://*" "* ]] || ! printf '%s' "${pair#* }" | base64 -d > "$2"; then
    echo "github.sh: issue $1 of $GT_OWNER/$GT_NAME on $GT_HOST: the answer has no body and https html_url" >&2
    return 5
  fi
  GH_ISSUE_URL="${pair%% *}"
}

# _gh_raw_body_trust <repo>: refuse (exit 9) when a trust policy is on the host
# and any key <repo> can reach is one of its scopes, or <repo> cannot be keyed:
# a raw read would hand a session text that pull stages and screens first.
# It has no project to ask about, so it goes by the target alone. Call it bare.
_gh_raw_body_trust() {
  local keys
  trust_locate_host || refuse policy-defect "$TRUST_DIR" "$TRUST_DEFECT"
  [ "$TRUST_HOST" = 1 ] || return 0
  trust_load
  if ! keys="$(_trust_candidate_keys github "$1" 2>/dev/null)" || [ -z "$keys" ]; then refuse raw-body "$1"; fi
  if _pg_keys_in_scope "$keys"; then refuse raw-body "$1"; fi
}

# issue-body <repo> <num>: the issue's body on stdout, byte for byte as the
# tracker stores it (#967) — the base an edit is made from. fetch renders a
# document; this does not. Exit 1 on bad arguments, the wrong-host refusal or
# a failed call; 5 on a malformed answer; 9 under a trust policy in scope.
# Never 2. Stdout stays empty on every failure.
cmd_issue_body() {
  if [ "$#" -ne 2 ] || ! _gh_ev_args_ok "$@" || ! [[ "$2" =~ ^[1-9][0-9]{0,9}$ ]]; then
    echo "github.sh: usage: issue-body <repo> <num>" >&2
    return 1
  fi
  _gh_target issue-body "$1" || return 1
  _need gh
  _need jq
  # shellcheck source=../lib/post-gate.sh
  source "${SCRIPT_DIR}/../lib/post-gate.sh"
  trap pg_cleanup EXIT
  _gh_raw_body_trust "$1"
  pg_tmp || return 1
  _gh_issue_read "$2" "$PG_TMP" || return
  cat -- "$PG_TMP"
}

# The two gated writes share their grammar, host and answer checks.
declare -gA GH_OPT=()

# _gh_gate_flags <usage-fn> "<required keys>" "<other keys>" <args…>: `--key
# value` pairs, each key from the two lists, given once, with no empty value.
# SETTER-GLOBAL GH_OPT[]: call it bare. 2 after the usage line on any fault.
_gh_gate_flags() {
  local usage="$1" required="$2" keys=" $2 $3 " key
  shift 3
  GH_OPT=()
  while [ "$#" -gt 0 ]; do
    key="${1#--}"
    if ! [[ "$1" =~ ^--[a-z]+$ ]] || [[ "$keys" != *" $key "* ]]; then
      "$usage" "unexpected argument '$1'"
      return 2
    fi
    if [ -n "${GH_OPT[$key]+x}" ]; then
      "$usage" "--$key is given twice"
      return 2
    fi
    if [ "$#" -lt 2 ] || [ -z "$2" ]; then
      "$usage" "--$key needs a value"
      return 2
    fi
    GH_OPT[$key]="$2"
    shift 2
  done
  for key in $required; do
    if [ -z "${GH_OPT[$key]+x}" ]; then
      "$usage" "--$key is required"
      return 2
    fi
  done
}

# _gh_gate_target <verb> <usage-fn> <repo> <num> <tool>…: the issue number, the
# repo, its host and the tools on PATH. Sets GT_HOST, GT_OWNER, GT_NAME: call it
# bare. A wrong host and a missing tool exit 2, not 1: exit 1 is kept for a gh
# failure after the gate passed, the one exit whose write is unknown.
_gh_gate_target() {
  local verb="$1" usage="$2" repo="$3" num="$4" tool
  shift 4
  if ! [[ "$num" =~ ^[1-9][0-9]{0,9}$ ]]; then
    "$usage" "<num> is not an issue number"
    return 2
  fi
  if ! _gh_repo_syntax "$repo"; then
    "$usage" "malformed repo '$repo' (want [HOST/]OWNER/REPO)"
    return 2
  fi
  _gh_target "$verb" "$repo" || return 2
  for tool in "$@"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      echo "github.sh: $verb: $tool not found on PATH" >&2
      return 2
    fi
  done
}

# _gh_gated_write <verb> <method> <path> <snapshot> <what probably happened>: the
# one write, on the target's host, with the snapshot's bytes as the body. Prints
# the answer's html_url. 1 when gh failed (the write may have reached the
# tracker); 5 when the answer has no html_url that starts https://.
_gh_gated_write() {
  local out url
  out="$(_gh_ev_call api --hostname "$GT_HOST" --method "$2" "$3" -F body=@- < "$4")" || return 1
  url="$(printf '%s' "$out" | jq -r '
    if type == "object" and (.html_url | type) == "string" then .html_url else empty end' \
    2>/dev/null | tr -d '\r')" || url=""
  if [[ "$url" != https://* ]]; then
    echo "github.sh: $1: gh exited 0 but its answer has no https html_url; $5 — look at the issue before any retry" >&2
    return 5
  fi
  printf '%s\n' "$url"
}

_gh_post_usage() {
  echo "github.sh: usage: post-comment <repo> <num> --project <name> (--issue <issue-dir-name> | --capture <slug>) --file <post> --review <record>${1:+ ($1)}" >&2
}

# post-comment <repo> <num> --project <name> (--issue <issue-dir-name> |
#   --capture <slug>) --file <post> --review <record>   (#966)
# The one gated write: post <post> as a new comment on issue <num> and print
# the comment's URL. The leak gate (scripts/lib/post-gate.sh) runs INSIDE the
# verb, before any write, so a direct call meets the same gate as post.sh.
# In order:
#   1. the grammar (`--flag value`, each flag once, no empty value; <num>
#      matches ^[1-9][0-9]{0,9}$; <repo> is [HOST/]OWNER/REPO)        → exit 2
#   2. the host: a bare repo while GH_HOST names another host, and gh
#      and jq on PATH                                                 → exit 2
#   3. a private snapshot of a readable --file, removed on every exit;
#      a snapshot that cannot be made                                 → exit 2
#   4. the full gate on the SNAPSHOT (permission, tracker, names,
#      review), so the bytes gated are the bytes posted → a hold exits
#      `trust_exit_code leak-held`, a trust policy that fails to load 9,
#      a work item the gate refuses 2. An unreadable --file goes to the
#      gate as given, which holds names gate-error file-unreadable:
#      every fault before the write is a hold or a 2.
#   5. one `gh api --method POST …/issues/<num>/comments -F body=@-` with
#      the snapshot on stdin, on <repo>'s host with GH_HOST unset → a
#      failed call exits 1
#   6. the answer's html_url, which must start https:// → else exit 5
# A caller reads: 0 posted · leak-held, 9, 2 not posted · 1 unknown (gh
# failed after the gate passed; the POST may have reached the tracker) ·
# 5 probably posted: never retry without looking at the issue.
cmd_post_comment() {
  local repo="${1:-}" num="${2:-}" snap="" rc=0
  local -a item=()
  if [ "$#" -lt 2 ]; then
    _gh_post_usage
    return 2
  fi
  shift 2
  _gh_gate_flags _gh_post_usage "project file review" "issue capture" "$@" || return
  if [ -n "${GH_OPT[issue]+x}" ] && [ -z "${GH_OPT[capture]+x}" ]; then
    item=(--issue "${GH_OPT[issue]}")
  elif [ -n "${GH_OPT[capture]+x}" ] && [ -z "${GH_OPT[issue]+x}" ]; then
    item=(--capture "${GH_OPT[capture]}")
  else
    _gh_post_usage "give exactly one of --issue and --capture"
    return 2
  fi
  _gh_gate_target post-comment _gh_post_usage "$repo" "$num" gh jq || return
  # The gate, sourced in the verb (it sources every library it calls). This
  # verb owns the process's one EXIT trap; the gate's temp files and the
  # snapshot share one cleanup list.
  # shellcheck source=../lib/post-gate.sh
  source "${SCRIPT_DIR}/../lib/post-gate.sh"
  trap pg_cleanup EXIT
  if [ -f "${GH_OPT[file]}" ] && [ -r "${GH_OPT[file]}" ]; then
    if ! pg_tmp || ! cat -- "${GH_OPT[file]}" > "$PG_TMP"; then
      echo "github.sh: post-comment: cannot copy --file ${GH_OPT[file]} to a private snapshot; nothing was posted" >&2
      return 2
    fi
    snap="$PG_TMP"
  fi
  # Bare (never in $( … )): the gate sets globals and a refusal exits 9. With
  # no snapshot the gate reads --file as given and holds file-unreadable.
  post_gate_run --project "${GH_OPT[project]}" "${item[@]}" --file "${snap:-${GH_OPT[file]}}" \
    --repo "$repo" --backend github --backend-script "${SCRIPT_DIR}/github.sh" \
    --record "${GH_OPT[review]}" || rc=$?
  if [ "$rc" -ne 0 ]; then return "$rc"; fi
  if [ -z "$snap" ]; then
    # the gate passed a --file that was unreadable a moment before: it changed
    # under the call, and there is no snapshot to post.
    echo "github.sh: post-comment: --file ${GH_OPT[file]} changed under the call; nothing was posted" >&2
    return 2
  fi
  _gh_gated_write post-comment POST "repos/$GT_OWNER/$GT_NAME/issues/$num/comments" "$snap" \
    "the comment was probably posted"
}

# shellcheck disable=SC2120  # _gh_gate_flags passes the reason
_gh_edit_usage() {
  echo "github.sh: usage: edit-body <repo> <num> --project <name> --issue <issue-dir-name> --file <body> --base <base> --review <record>${1:+ ($1)}" >&2
}

# _gh_fold <in> <out>: a copy in which each byte pair CR LF became LF, once, left
# to right; a lone CR stays and CR CR LF becomes CR LF. <out> may be <in>.
# python3 on bytes: Git Bash's text tools and $( … ) mishandle a CR.
_gh_fold() {
  python3 -I -c 'import sys
with open(sys.argv[1], "rb") as f:
    data = f.read()
with open(sys.argv[2], "wb") as f:
    f.write(data.replace(b"\r\n", b"\n"))' "$1" "$2"
}

# _gh_added_lines <base> <new> <out>: the lines of <new> that <base> lacks, as the
# gate's --names-file records (`<line number in new><TAB><text>`), from folded
# copies. Each non-empty side first gets a final newline when it has none, or a
# last line both hold would read as added. The diff is read by its hunk counts,
# never by prefix, so a text line that starts ++, -- or @@ is content. Non-zero
# when diff cannot run, prints no file header, or prints a hunk that does not
# hold what its header says: never a shorter list.
_gh_added_lines() {
  local rc=0 a b diff
  pg_tmp || return 1; a="$PG_TMP"
  pg_tmp || return 1; b="$PG_TMP"
  pg_tmp || return 1; diff="$PG_TMP"
  python3 -I -c 'import sys
for src, dst in (sys.argv[1:3], sys.argv[3:5]):
    with open(src, "rb") as f:
        data = f.read()
    if data and not data.endswith(b"\n"):
        data += b"\n"
    with open(dst, "wb") as f:
        f.write(data)' "$1" "$a" "$2" "$b" || return 1
  LC_ALL=C diff -a -d -U0 -- "$a" "$b" > "$diff" || rc=$?
  [ "$rc" -le 1 ] || return 1
  python3 -I -c 'import re, sys
with open(sys.argv[1], "rb") as f:
    lines = f.read().split(b"\n")[:-1]
if lines and [t[:4] for t in lines[:2]] != [b"--- ", b"+++ "]:
    sys.exit(1)
head = re.compile(rb"@@ -[0-9]+(?:,([0-9]+))? \+([0-9]+)(?:,([0-9]+))? @@")
out, i = [], 2                          # past the two file lines
while i < len(lines):
    m = head.match(lines[i])
    if not m:
        sys.exit(1)
    gone, first, added = (int(g) if g else 1 for g in m.groups())
    old, new = lines[i + 1:i + 1 + gone], lines[i + 1 + gone:i + 1 + gone + added]
    if len(old) != gone or len(new) != added:
        sys.exit(1)
    if any(t[:1] != b"-" for t in old) or any(t[:1] != b"+" for t in new):
        sys.exit(1)
    out += [b"%d\t%s\n" % (first + k, t[1:]) for k, t in enumerate(new)]
    i += 1 + gone + added
with open(sys.argv[2], "wb") as f:
    f.write(b"".join(out))' "$diff" "$3"
}

# _gh_body_check <num> <folded new> <folded base>: read the issue's body and
# compare it, line endings folded. 0 when it is the new body already, with
# SETTER-GLOBAL GH_LANDED_URL its issue's URL, or the base, with that empty: call
# it bare. Anything else prints the base check's hold and returns its exit; 2
# when no private copy can be made.
_gh_body_check() {
  local cur
  GH_LANDED_URL=""
  if ! pg_tmp; then return 2; fi
  cur="$PG_TMP"
  if ! _gh_issue_read "$1" "$cur"; then
    _pg_hold base tracker-unavailable || return
  fi
  _gh_fold "$cur" "$cur" || return 2
  if cmp -s -- "$cur" "$2"; then
    GH_LANDED_URL="$GH_ISSUE_URL"
  elif ! cmp -s -- "$cur" "$3"; then
    _pg_hold base body-changed || return
  fi
}

# edit-body <repo> <num> --project <name> --issue <issue-dir-name> --file <body>
#   --base <base> --review <record>   (#967)
# The other gated write: replace issue <num>'s body with <body>, an edit of
# <base>, the body issue-body printed. It writes only over the base, or over
# nothing. In order:
#   1. the grammar, the repo, its host and the tools, as post-comment → exit 2
#   2. private snapshots of --file and --base; one that cannot be read, or a
#      --file with no text, which would clear the issue → exit 2
#   3. the gate's permission check on the new body's snapshot
#   4. the issue's body is read and compared, CR LF read as LF: the new body
#      already → `base pass`, the URL, exit 0, nothing written; the base →
#      `base pass`; else `base hold body-changed`, and a failed read
#      `base hold tracker-unavailable`
#   5. the rest of the full gate, with the names check on the added lines alone
#   6. a second read and compare, silent when the body is still the base
#   7. one `gh api --method PATCH …/issues/<num> -F body=@-` with the new body's
#      snapshot on stdin → a failed call exits 1
#   8. the answer's html_url, which must start https:// → else exit 5
# GitHub has no compare-and-swap for a body: an edit made between 6 and 7 is
# overwritten. A caller reads the exits as post-comment's: 0 the issue holds the
# new body · leak-held, 9, 2 not written · 1 unknown · 5 probably written.
cmd_edit_body() {
  local repo="${1:-}" num="${2:-}" key new base new_fold base_fold added
  local -a snap=() common=()
  if [ "$#" -lt 2 ]; then
    _gh_edit_usage
    return 2
  fi
  shift 2
  _gh_gate_flags _gh_edit_usage "project issue file base review" "" "$@" || return
  _gh_gate_target edit-body _gh_edit_usage "$repo" "$num" gh jq python3 diff cmp || return
  # shellcheck source=../lib/post-gate.sh
  source "${SCRIPT_DIR}/../lib/post-gate.sh"
  trap pg_cleanup EXIT
  # Everything after this reads the snapshots alone, so the bytes compared,
  # reviewed and sent are one text.
  for key in file base; do
    if [ ! -f "${GH_OPT[$key]}" ] || [ ! -r "${GH_OPT[$key]}" ]; then
      echo "github.sh: edit-body: --$key ${GH_OPT[$key]} is not a readable file; nothing was written" >&2
      return 2
    fi
    if ! pg_tmp || ! cat -- "${GH_OPT[$key]}" > "$PG_TMP"; then
      echo "github.sh: edit-body: cannot copy --$key ${GH_OPT[$key]} to a private snapshot; nothing was written" >&2
      return 2
    fi
    snap+=("$PG_TMP")
  done
  new="${snap[0]}" base="${snap[1]}"
  if ! LC_ALL=C grep -qa '[^[:space:]]' -- "$new"; then
    echo "github.sh: edit-body: --file ${GH_OPT[file]} has no text and would clear the issue; nothing was written" >&2
    return 2
  fi
  common=(--project "${GH_OPT[project]}" --issue "${GH_OPT[issue]}" --file "$new" --repo "$repo" --backend github)
  # Bare (never in $( … )): the gate sets globals and a refusal exits 9.
  post_gate_check permission "${common[@]}" || return
  if ! pg_tmp; then return 2; fi
  new_fold="$PG_TMP"
  if ! pg_tmp; then return 2; fi
  base_fold="$PG_TMP"
  if ! _gh_fold "$new" "$new_fold" || ! _gh_fold "$base" "$base_fold"; then return 2; fi
  _gh_body_check "$num" "$new_fold" "$base_fold" || return
  _pg_pass base
  if [ -n "$GH_LANDED_URL" ]; then
    printf '%s\n' "$GH_LANDED_URL"
    return 0
  fi
  if ! pg_tmp; then return 2; fi
  added="$PG_TMP"
  if ! _gh_added_lines "$base_fold" "$new_fold" "$added"; then
    echo "github.sh: edit-body: cannot list the added lines; nothing was written" >&2
    return 2
  fi
  _pg_run_rest "${common[@]}" --backend-script "${SCRIPT_DIR}/github.sh" \
    --record "${GH_OPT[review]}" --names-file "$added" || return
  _gh_body_check "$num" "$new_fold" "$base_fold" || return
  if [ -n "$GH_LANDED_URL" ]; then
    printf '%s\n' "$GH_LANDED_URL"
    return 0
  fi
  _gh_gated_write edit-body PATCH "repos/$GT_OWNER/$GT_NAME/issues/$num" "$new" \
    "the body was probably replaced"
}

# ---- dependency links (#1390) --------------------------------------------------

# viewer-permission <repo>: the account's permission on <repo> as GitHub words it
# (ADMIN, MAINTAIN, WRITE, TRIAGE or READ), from one read. Exit 1 on bad
# arguments, the wrong-host refusal, a failed call or an answer that is no such
# word. Never 2. Stdout stays empty on every failure.
cmd_viewer_permission() {
  if [ "$#" -ne 1 ] || ! _gh_ev_args_ok "$@"; then
    echo "github.sh: usage: viewer-permission <repo>" >&2
    return 1
  fi
  _gh_target viewer-permission "$1" || return 1
  _need gh
  _need jq
  local LC_ALL=C out word
  out="$(_gh_ev_call repo view "$GT_HOST/$GT_OWNER/$GT_NAME" --json viewerPermission)" || return 1
  word="$(printf '%s' "$out" | jq -r '.viewerPermission // ""' 2>/dev/null | tr -d '\r')" || word=""
  if ! [[ "$word" =~ ^[A-Z]{1,20}$ ]]; then
    echo "github.sh: viewer-permission: $GT_OWNER/$GT_NAME on $GT_HOST names no permission" >&2
    return 1
  fi
  printf '%s\n' "$word"
}

# _gh_link_gql <query> <jq-args…>: one GraphQL call whose variables are the jq
# arguments, sent as a request body, so no value is read as a flag or a type.
_gh_link_gql() {
  local query="$1"
  shift
  jq -n --arg query "$query" "$@" '{query: $query, variables: ($ARGS.named | del(.query))}' \
    | _gh_ev_call api graphql --hostname "$GT_HOST" --input -
}

# _gh_link_mutation <issue> <blocker>: the link through the API, for a gh older
# than the flag. Needs _gh_target's globals.
_gh_link_mutation() {
  local n out id ids=()
  for n in "$1" "$2"; do
    # shellcheck disable=SC2016  # GraphQL's variables
    out="$(_gh_link_gql 'query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { issue(number: $number) { id } } }' \
      --arg owner "$GT_OWNER" --arg name "$GT_NAME" --argjson number "$n")" || return 1
    id="$(printf '%s' "$out" | jq -r '.data.repository.issue.id // ""' 2>/dev/null | tr -d '\r')" || id=""
    if [ -z "$id" ]; then
      echo "github.sh: link-blocked-by: no id for issue $n" >&2
      return 1
    fi
    ids+=("$id")
  done
  # shellcheck disable=SC2016  # GraphQL's variables
  _gh_link_gql 'mutation($issue: ID!, $blocker: ID!) { addBlockedBy(input: {issueId: $issue, blockingIssueId: $blocker}) { issue { number } } }' \
    --arg issue "${ids[0]}" --arg blocker "${ids[1]}"
}

# _gh_link_exit <gh-stderr>: the exit a failed link call stands for. GitHub gives
# no code for these, only its words.
_gh_link_exit() {
  case "$1" in
    *"Target issue has already been taken"*) return 0 ;;
    *"Field 'addBlockedBy' doesn't exist on type 'Mutation'"* | *"AddBlockedByInput isn't a defined input type"*) return 2 ;;
    *"does not have the correct permissions to execute"* | *"Resource not accessible by"*) return 3 ;;
  esac
  return 1
}

# link-blocked-by <repo> <issue> <blocker>: record that <blocker> blocks <issue>,
# both in <repo>. The caller keeps the exit as the link's state:
#   0 linked, or already linked; 2 this GitHub has no such links; 3 the account
#   may not write them; 1 anything else, bad arguments and the wrong-host refusal
#   included (never 2: the caller would take that for a tracker without links).
# gh's stderr is relayed on every failure.
cmd_link_blocked_by() {
  local num='^[1-9][0-9]{0,9}$' err rc=0
  if [ "$#" -ne 3 ] || ! _gh_ev_args_ok "$@" || ! [[ "$2" =~ $num ]] || ! [[ "$3" =~ $num ]]; then
    echo "github.sh: usage: link-blocked-by <repo> <issue> <blocker>" >&2
    return 1
  fi
  _gh_target link-blocked-by "$1" || return 1
  _need gh
  _need jq
  err="$(_gh_ev_call issue edit "$2" --repo "$GT_HOST/$GT_OWNER/$GT_NAME" --add-blocked-by "$3" 2>&1 >/dev/null)" && return 0
  if [[ "$err" == *"unknown flag: --add-blocked-by"* ]]; then
    err="$(_gh_link_mutation "$2" "$3" 2>&1 >/dev/null)" && return 0
  fi
  _gh_link_exit "$err" || rc=$?
  [ "$rc" -eq 0 ] || printf '%s\n' "$err" >&2
  return "$rc"
}

main() {
  local verb="${1:-}"
  if [ -z "$verb" ]; then
    echo "issue/github.sh: verb required" >&2
    exit 2
  fi
  shift
  case "$verb" in
    fetch)         cmd_fetch        "$@" ;;
    issue-fields)  cmd_issue_fields "$@" ;;
    state)         cmd_state        "$@" ;;
    comment-list)  cmd_comment_list "$@" ;;
    create)        cmd_create       "$@" ;;
    transition)    cmd_transition   "$@" ;;
    state-exists)  cmd_state_exists "$@" ;;
    state-list)    cmd_state_list   "$@" ;;
    state-class)   cmd_state_class  "$@" ;;
    issue-list)    cmd_issue_list   "$@" ;;
    events)        cmd_events       "$@" ;;
    comment-records) cmd_comment_records "$@" ;;
    whoami)        cmd_whoami       "$@" ;;
    repo-owner)    cmd_repo_owner   "$@" ;;
    post-comment)  cmd_post_comment "$@" ;;
    issue-body)    cmd_issue_body   "$@" ;;
    edit-body)     cmd_edit_body    "$@" ;;
    viewer-permission) cmd_viewer_permission "$@" ;;
    link-blocked-by) cmd_link_blocked_by "$@" ;;
    *)
      echo "issue/github.sh: unknown verb '$verb'" >&2
      exit 2
      ;;
  esac
}

# Sourced (a test reaching a helper such as _gh_gql_walk's cap argument), only
# the definitions load.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi

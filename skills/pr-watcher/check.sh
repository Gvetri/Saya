#!/usr/bin/env bash
# pr-watcher check: read one pull request, print what needs action, one event per line.
# Usage: check.sh <pr-url> [state-dir]         print the events
#        check.sh --ack <pr-url> [state-dir]   mark the last printed events as taken
# Events: merged | closed | expired | conflict | ci-red | new-comment | green draft | green ready | quiet
# An event prints on every run until it is acked, then stays quiet: per head commit for
# conflict and green, per check and head commit for ci-red, per comment for new-comment.
# Needs gh and jq.
set -euo pipefail

ack=; if [[ ${1:-} == --ack ]]; then ack=1; shift; fi
url=${1:?usage: check.sh [--ack] <pr-url> [state-dir]}
state_dir=${2:-${PR_WATCHER_STATE:-$HOME/.local/state/pr-watcher}}
max_days=${PR_WATCHER_MAX_DAYS:-7}

[[ $url =~ github\.com/([^/]+)/([^/]+)/pull/([0-9]+) ]] || { echo "not a GitHub PR URL: $url" >&2; exit 2; }
owner=${BASH_REMATCH[1]} repo=${BASH_REMATCH[2]} num=${BASH_REMATCH[3]}

mkdir -p "$state_dir"
state="$state_dir/$owner-$repo-$num.json"
next="$state.next"
if [[ -n $ack ]]; then
  if [[ -f $next ]]; then mv "$next" "$state"; fi
  exit 0
fi
rm -f "$next"
now=$(date -u +%s)
[[ -f $state ]] || echo "{\"started\":$now,\"seen\":\"\",\"emitted\":[]}" >"$state"

err=$(mktemp); trap 'rm -f "$err"' EXIT
gh_quiet() { "$@" 2>"$err" || { cat "$err" >&2; exit 1; }; }
pr=$(gh_quiet gh pr view "$url" --json state,isDraft,mergeable,headRefOid,author,statusCheckRollup,comments)

case $(jq -r .state <<<"$pr") in
  MERGED) echo "merged"; exit 0 ;;
  CLOSED) echo "closed"; exit 0 ;;
esac
started=$(jq -r .started "$state")
if (( now - started > max_days * 86400 )); then echo "expired"; exit 0; fi

inline=$(gh_quiet gh api --paginate "repos/$owner/$repo/pulls/$num/comments" | jq -s 'add // []')
reviews=$(gh_quiet gh api --paginate "repos/$owner/$repo/pulls/$num/reviews" | jq -s 'add // []')

# One pass over the PR: {events: [lines to print], state: the state once those are acked}.
result=$(jq -n --argjson pr "$pr" --argjson inline "$inline" --argjson reviews "$reviews" --slurpfile st "$state" '
  $st[0] as $s | $pr.headRefOid as $sha | $pr.author.login as $me
  | def fresh: . as $k | $s.emitted | index($k) | not;
  # A newer run of a check replaces the older one.
  ($pr.statusCheckRollup | group_by([.workflowName, .name // .context]) | map(max_by(.startedAt // ""))) as $checks
  | ($checks | map({name: (.name // .context), result: (.conclusion // .state // ""),
      pending: ((.status // "COMPLETED") != "COMPLETED" or .state == "PENDING" or .state == "EXPECTED")})) as $c
  | [$c[] | select(.result | IN("FAILURE","TIMED_OUT","CANCELLED","ACTION_REQUIRED","ERROR","STARTUP_FAILURE")) | .name] as $failed
  | [$failed[] | select("ci-red@\($sha)@\(.)" | fresh)] as $red
  | [ ($pr.comments[] | {at: .createdAt, who: .author.login, url}),
      ($reviews[] | select(.submitted_at and (.body // "") != "") | {at: .submitted_at, who: .user.login, url: .html_url}),
      ($inline[] | {at: .created_at, who: .user.login, url: .html_url}) ]
  | (map(select(.who != $me and .at > $s.seen)) | sort_by(.at)) as $new
  | (if $pr.isDraft then "draft" else "ready" end) as $stage
  | ($pr.mergeable == "CONFLICTING" and ("conflict@\($sha)" | fresh)) as $conflict
  | ($pr.mergeable == "MERGEABLE" and $failed == [] and $new == []
      and all($c[]; .pending | not) and any($c[]; .result == "SUCCESS")
      and ("green@\($sha)@\($stage)" | fresh)) as $green
  | { events: [ (if $conflict then "conflict" else empty end),
                (if $red != [] then "ci-red " + ($red | unique | join(",")) else empty end),
                (if $new != [] then "new-comment " + ($new | map(.url) | join(" ")) else empty end),
                (if $green then "green \($stage)" else empty end) ],
      state: ($s | .seen = ($new[-1].at // .seen)
        | .emitted += [ (if $conflict then "conflict@\($sha)" else empty end),
                        ($red[] | "ci-red@\($sha)@\(.)"),
                        (if $green then "green@\($sha)@\($stage)" else empty end) ]) }')

if [[ $(jq '.events | length' <<<"$result") == 0 ]]; then echo "quiet"; exit 0; fi
jq .state <<<"$result" >"$next"
jq -r '.events[]' <<<"$result"

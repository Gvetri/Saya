#!/usr/bin/env bash
# pr-watcher check: read one pull request, print what needs action, one event per line.
# Usage: check.sh <pr-url> [state-dir]
# Events: merged | closed | expired | conflict | ci-red | new-comment | green | quiet
# Each event prints once per head commit (comments: once per comment). Needs gh and jq.
set -euo pipefail

url=${1:?usage: check.sh <pr-url> [state-dir]}
state_dir=${2:-${PR_WATCHER_STATE:-$HOME/.local/state/pr-watcher}}
max_days=${PR_WATCHER_MAX_DAYS:-7}

[[ $url =~ github\.com/([^/]+)/([^/]+)/pull/([0-9]+) ]] || { echo "not a GitHub PR URL: $url" >&2; exit 2; }
owner=${BASH_REMATCH[1]} repo=${BASH_REMATCH[2]} num=${BASH_REMATCH[3]}

mkdir -p "$state_dir"
state="$state_dir/$owner-$repo-$num.json"
now=$(date -u +%s)
[[ -f $state ]] || echo "{\"started\":$now,\"seen\":\"\",\"emitted\":[]}" >"$state"

err=$(mktemp); trap 'rm -f "$err"' EXIT
gh_quiet() { "$@" 2>"$err" || { cat "$err" >&2; exit 1; }; }
pr=$(gh_quiet gh pr view "$url" --json state,mergeable,headRefOid,author,statusCheckRollup,comments,reviews)
inline=$(gh_quiet gh api --paginate "repos/$owner/$repo/pulls/$num/comments" | jq -s 'add // []')

pr_state=$(jq -r .state <<<"$pr")
case $pr_state in
  MERGED) echo "merged"; exit 0 ;;
  CLOSED) echo "closed"; exit 0 ;;
esac

started=$(jq -r .started "$state")
if (( now - started > max_days * 86400 )); then echo "expired"; exit 0; fi

sha=$(jq -r .headRefOid <<<"$pr")
author=$(jq -r .author.login <<<"$pr")
seen=$(jq -r .seen "$state")
events=()

emitted() { jq -e --arg k "$1" '.emitted | index($k)' "$state" >/dev/null; }

if [[ $(jq -r .mergeable <<<"$pr") == CONFLICTING ]] && ! emitted "conflict@$sha"; then
  events+=("conflict@$sha|conflict")
fi

failed=$(jq -r '[.statusCheckRollup[]
  | select((.conclusion // .state) as $c | ["FAILURE","TIMED_OUT","CANCELLED","ACTION_REQUIRED","ERROR","STARTUP_FAILURE"] | index($c))
  | (.name // .context)] | unique | join(",")' <<<"$pr")
if [[ -n $failed ]] && ! emitted "ci-red@$sha"; then
  events+=("ci-red@$sha|ci-red $failed")
fi

new=$(jq -r --arg a "$author" --arg s "$seen" --argjson inline "$inline" '
  [ (.comments[] | {at: .createdAt, who: .author.login, url: .url}),
    (.reviews[] | select(.body != "") | {at: .submittedAt, who: .author.login, url: ""}),
    ($inline[] | {at: .created_at, who: .user.login, url: .html_url}) ]
  | map(select(.who != $a and .at > $s)) | sort_by(.at)' <<<"$pr")
if [[ $(jq length <<<"$new") -gt 0 ]]; then
  latest=$(jq -r 'last.at' <<<"$new")
  events+=("|new-comment $(jq -r 'map(.url | select(. != "")) | join(" ")' <<<"$new")")
  jq --arg l "$latest" '.seen = $l' "$state" >"$state.tmp" && mv "$state.tmp" "$state"
fi

pending=$(jq '[.statusCheckRollup[] | select((.status // "COMPLETED") != "COMPLETED" or .state == "PENDING" or .state == "EXPECTED")] | length' <<<"$pr")
if (( ${#events[@]} == 0 )) && [[ -z $failed && $pending == 0 && $(jq -r .mergeable <<<"$pr") == MERGEABLE ]] && ! emitted "green@$sha"; then
  events+=("green@$sha|green")
fi

if (( ${#events[@]} == 0 )); then echo "quiet"; exit 0; fi
for e in "${events[@]}"; do
  key=${e%%|*}
  [[ -n $key ]] && jq --arg k "$key" '.emitted += [$k]' "$state" >"$state.tmp" && mv "$state.tmp" "$state"
  echo "${e#*|}"
done

#!/usr/bin/env bash
# Publishes a directory of CI results as a NEW commit on the ref refs/ci-results/<name> (never a force push, so
# earlier results stay in its history). The ref is outside refs/heads, so it is not listed as a branch; read it with
# git fetch origin refs/ci-results/<name>. Usage: publish-results.sh <dir> <name> <message>
# Needs GH_TOKEN and GITHUB_REPOSITORY.
set -euo pipefail
DIR=$(cd "$1" && pwd); NAME=$2; REF="refs/ci-results/$NAME"; MSG=$3
URL="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
for attempt in 1 2 3 4 5; do
  W=$(mktemp -d); cd "$W"
  git init -q; git config user.name seemless-ci; git config user.email ci@users.noreply.github.com
  if git fetch -q --depth 1 "$URL" "$REF" 2>/dev/null; then
    git checkout -q -B results FETCH_HEAD
    git ls-files -z | xargs -0 -r git rm -q
  else
    git checkout -q --orphan results
  fi
  cp -a "$DIR"/. .
  git add -A
  git commit -q --allow-empty -m "$MSG"
  if git push -q "$URL" "HEAD:$REF"; then echo "published to $REF"; exit 0; fi
  echo "push rejected (another run published first); retrying"; sleep $((attempt * 5))
done
exit 1

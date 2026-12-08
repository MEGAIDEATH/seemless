#!/usr/bin/env bash
# Publishes a directory of CI results as a NEW commit on top of a results branch (never a force push, so
# earlier results stay in the branch history). Usage: publish-results.sh <dir> <branch> <message>
# Needs GH_TOKEN and GITHUB_REPOSITORY.
set -euo pipefail
DIR=$(cd "$1" && pwd); BR=$2; MSG=$3
URL="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
for attempt in 1 2 3 4 5; do
  W=$(mktemp -d); cd "$W"
  git init -q; git config user.name seemless-ci; git config user.email ci@users.noreply.github.com
  if git fetch -q --depth 1 "$URL" "refs/heads/$BR" 2>/dev/null; then
    git checkout -q -B "$BR" FETCH_HEAD
    git ls-files -z | xargs -0 -r git rm -q
  else
    git checkout -q --orphan "$BR"
  fi
  cp -a "$DIR"/. .
  git add -A
  git commit -q --allow-empty -m "$MSG"
  if git push -q "$URL" "HEAD:refs/heads/$BR"; then echo "published to $BR"; exit 0; fi
  echo "push rejected (another run published first); retrying"; sleep $((attempt * 5))
done
exit 1

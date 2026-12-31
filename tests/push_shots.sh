#!/bin/bash
# tests/push_shots.sh : ανεβάζει τα στιγμιότυπα των δοκιμών στον κλάδο shots-<όνομα>.
set -e; N=$1; D=$2; [ -d "$D" ] || exit 0
T=$(mktemp -d); cp -R "$D/." "$T/"; cd "$T"; git init -q -b "shots-$N"; git add -A
git -c user.name=ci -c user.email=ci@users.noreply.github.com commit -qm "Στιγμιότυπα $N"
git push -qf "https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git" "shots-$N"

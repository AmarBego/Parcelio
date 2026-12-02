#!/usr/bin/env bash
set -euo pipefail

# Read tags with an already published APK from standard input.
tag=${1:?Pass the release tag}
version_pattern='^v[0-9]+\.[0-9]+\.[0-9]+$'
[[ "$tag" =~ $version_pattern ]]
head=$(git rev-parse --verify "refs/tags/$tag^{commit}")
published_tags=$(sort -Vr)

base=
base_commit=
while IFS= read -r candidate; do
  [[ "$candidate" =~ $version_pattern && "$candidate" != "$tag" ]] || continue
  printf '%s\n' "$candidate" "$tag" | sort -VC || continue
  candidate_commit=$(git rev-parse --verify --quiet "refs/tags/$candidate^{commit}") || continue
  git merge-base --is-ancestor "$candidate_commit" "$head" || continue
  base=$candidate
  base_commit=$candidate_commit
  break
done <<< "$published_tags"

build_android=true
if [[ -n "$base_commit" ]]; then
  touched=$(git log --full-history -1 --format=%H "$base_commit..$head" -- parcelio_app/)
  if [[ -z "$touched" ]]; then
    build_android=false
  fi
fi

printf 'build_android=%s\nandroid_base=%s\n' "$build_android" "$base"

#!/bin/bash
# Release a tagged theme version to PRODUCTION. Run only from Matt's Mac.
# Usage: scripts/release-prod.sh v2026.12.24
# Needs: a "gz-prod" Host entry in ~/.ssh/config, and ~/bin/gz-theme-receive
# installed on the prod server with SITE_DIR set to the prod site folder.
set -euo pipefail
tag="${1:?Usage: scripts/release-prod.sh <tag>}"
host="${GZ_PROD_SSH_HOST:-gz-prod}"

cd "$(git rev-parse --show-toplevel)"
git fetch --quiet origin master --tags
git rev-parse -q --verify "refs/tags/$tag" >/dev/null || { echo "No tag $tag. Create it with: git tag -a $tag -m '...' && git push origin $tag" >&2; exit 1; }
sha=$(git rev-parse "$tag^{commit}")
git merge-base --is-ancestor "$sha" origin/master || { echo "$tag is not on origin/master; refusing." >&2; exit 1; }

echo "Releasing $tag ($sha) to $host:"
git log -1 --format='  %h %ad %s' --date=short "$sha"
git archive --format=tar.gz "$sha" | tar -tz | sed 's/^/  /'
read -r -p "Type the tag again to confirm: " confirm
[[ "$confirm" == "$tag" ]] || { echo "Cancelled." >&2; exit 1; }

git archive --format=tar.gz "$sha" | ssh "$host" "bin/gz-theme-receive $sha"

#!/bin/bash
# Release a tagged theme version to PRODUCTION. Run only from Matt's Mac.
# Usage: scripts/release-prod.sh v2026.12.24
# Needs: a "gz-prod" Host entry in ~/.ssh/config, and ~/bin/gz-theme-receive
# installed on the prod server with SITE_DIR set to the prod site folder.
set -euo pipefail
tag="${1:?Usage: scripts/release-prod.sh <tag>}"
if [[ ! "$tag" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$ || "$tag" == *..* ]]; then
  echo 'Use a release tag starting with a letter or digit, containing only letters, digits, dots, dashes and underscores, with no consecutive dots (maximum 200 characters).' >&2
  exit 1
fi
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

# The tag and commit are passed so the receiver can record them in the theme
# (deployed.txt). An older receiver ignores the tag and still installs.
git archive --format=tar.gz "$sha" | ssh "$host" "bin/gz-theme-receive '$tag' $sha"

#!/bin/zsh
# Publishes a new version. Everyone running Thruput is offered it the next time they check for updates.
# usage: scripts/release.sh 1.1.0 "What changed"
set -euo pipefail
cd "${0:A:h}/.."
V=${1:?usage: scripts/release.sh 1.1.0 \"What changed\"}; NOTES=${2:?describe what changed}
[[ $V =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "Version must look like 1.2.3"; exit 1; }
git rev-parse "v$V" >/dev/null 2>&1 && { echo "v$V already exists"; exit 1; }
echo "$V" > VERSION
scripts/test.sh -q
scripts/build-app.sh
codesign --verify --deep --strict build/Thruput.app
rm -f build/Thruput.zip; ditto -c -k --keepParent build/Thruput.app build/Thruput.zip
git add -A; git diff --cached --quiet || git commit -m "Thruput $V" -m "Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"
git tag "v$V"; git push origin HEAD "v$V"
gh release create "v$V" build/Thruput.zip --title "Thruput $V" --notes "$NOTES"

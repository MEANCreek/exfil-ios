#!/bin/bash
# Publish the app to the public repo (MEANCreek/exfil-ios, branch main).
#
# The public repo has its own short history. This script never pushes the
# private history: it takes the files of your committed `exfil` branch, leaves
# out the private paths below, and adds ONE commit on top of the public main.
# Run it any time; it does nothing if there's nothing new.
#
#   Tools/publish-public.sh                 # message: "Exfil build <N>"
#   Tools/publish-public.sh "Your message"
#   Tools/publish-public.sh --dry-run       # show what would change, push nothing
set -euo pipefail

PUBLIC_URL="https://github.com/MEANCreek/exfil-ios.git"
SOURCE_BRANCH="exfil"

# Never published
EXCLUDE=(
  .github
  ExfilPC                 # published separately, to MEANCreek/exfil-pc
  PCWorkspace
  Screenshots
  docs/BSG-TICKET.md
  docs/FEEDBACK.md
  docs/LAUNCH-POSTS.md
  docs/SECURITY-REVIEW.md
  docs/TESTFLIGHT.md
  docs/WHATS-NEW-BUILD-31.txt
  Tools/publish-public.sh
)
# Published, but the public copy is kept as is (the public README is Exfil's;
# the streaming library stays on the original Moonlight one, since the
# private fixes to it aren't published)
KEEP_PUBLIC=(
  README.md
  moonlight-common/moonlight-common-c
)

DRY=0; MSG=""
for a in "$@"; do
  if [ "$a" = "--dry-run" ]; then DRY=1; else MSG="$a"; fi
done

cd "$(git rev-parse --show-toplevel)"

if ! git remote get-url public >/dev/null 2>&1; then
  git remote add public "$PUBLIC_URL"
fi
git fetch -q public main

if ! git diff --quiet "$SOURCE_BRANCH" -- 2>/dev/null; then
  echo "Note: you have uncommitted changes. Only what's committed on '$SOURCE_BRANCH' is published."
fi

TMP_INDEX="$(mktemp -t exfil-publish-index)"
trap 'rm -f "$TMP_INDEX"' EXIT
export GIT_INDEX_FILE="$TMP_INDEX"

git read-tree "$SOURCE_BRANCH"
for p in "${EXCLUDE[@]}"; do git rm -r -q --cached --ignore-unmatch -- "$p"; done
for p in "${KEEP_PUBLIC[@]}"; do
  git rm -r -q --cached --ignore-unmatch -- "$p"
  entry="$(git ls-tree public/main -- "$p")"
  [ -n "$entry" ] && printf '%s\n' "$entry" | git update-index --index-info
done
TREE="$(git write-tree)"
unset GIT_INDEX_FILE

if [ "$TREE" = "$(git rev-parse 'public/main^{tree}')" ]; then
  echo "Public repo is already up to date. Nothing to publish."
  exit 0
fi

echo "Changes to publish:"
git diff --stat "public/main" "$TREE"
if [ "$DRY" = 1 ]; then echo "(dry run: nothing pushed)"; exit 0; fi

if [ -z "$MSG" ]; then
  BUILD="$(git show "$SOURCE_BRANCH:Moonlight.xcodeproj/project.pbxproj" | grep -m1 -o 'CURRENT_PROJECT_VERSION = [0-9]*' | grep -o '[0-9]*$' || true)"
  MSG="Exfil build ${BUILD:-update}"
fi
COMMIT="$(git commit-tree "$TREE" -p public/main -m "$MSG")"
git push public "$COMMIT:refs/heads/main"
git fetch -q public main
echo "Published $(git rev-parse --short "$COMMIT") to $PUBLIC_URL (main)."

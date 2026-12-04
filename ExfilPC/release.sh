#!/bin/bash
# Publish a new Exfil PC version. Every copy of Exfil PC already out there
# sees it within a few hours (or at its next start) and offers "Update to vX".
#
#   ./release.sh 0.2.1 "Fixes the graphics card name on AMD PCs"
#
# Needs Go, NSIS (brew install makensis) and the GitHub CLI signed in (gh auth login).
set -euo pipefail

VER=${1:?usage: ./release.sh <version, e.g. 0.2.1> ["what changed"]}
NOTES=${2:-"Fixes and improvements."}
VER=${VER#v}
cd "$(dirname "$0")"

REPO=$(sed -n 's/^var updateRepo = "\(.*\)"$/\1/p' update.go)
if [ -z "$REPO" ]; then
  echo "updateRepo isn't set in update.go" >&2
  exit 1
fi
if gh release view "v$VER" --repo "$REPO" >/dev/null 2>&1; then
  echo "v$VER is already published. Pick a higher version." >&2
  exit 1
fi

go test ./...
if ! ls rsrc_windows_*.syso >/dev/null 2>&1; then
  echo "Note: no rsrc_windows_*.syso, so the exe has no icon and doesn't ask for admin by itself." >&2
fi
LD="-H windowsgui -X main.version=$VER"
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "$LD" -o dist/ExfilPC.exe .

# The installer (makensis crashes under the C locale, so give it UTF-8)
LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8 makensis -V2 -DVERSION="$VER" installer/exfilpc.nsi

cd dist
rm -f ExfilPC.zip ExfilPC.exe.zip SHA256SUMS.txt
zip -q ExfilPC.zip ExfilPC.exe
rm -f ExfilPC-arm64.exe
shasum -a 256 ExfilPC.exe ExfilPC-Setup.exe > SHA256SUMS.txt

gh release create "v$VER" ExfilPC-Setup.exe ExfilPC.exe ExfilPC.zip SHA256SUMS.txt \
  --repo "$REPO" --title "Exfil PC $VER" --notes "$NOTES"

# Tell winget (Microsoft's app catalog) about the new version. Needs komac
# (brew install komac) and a fork of microsoft/winget-pkgs; Microsoft reviews it.
if command -v komac >/dev/null; then
  GITHUB_TOKEN=$(gh auth token) komac update MEANCreek.ExfilPC --version "$VER" \
    --urls "https://github.com/$REPO/releases/download/v$VER/ExfilPC-Setup.exe" --submit </dev/null \
    || echo "winget update didn't go through; the GitHub release is out either way." >&2
fi

echo
echo "Published v$VER. Download page for new people: https://meancreek.github.io/exfil-pc/"
echo "Direct download:"
echo "  https://github.com/$REPO/releases/latest/download/ExfilPC-Setup.exe"

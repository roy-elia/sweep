#!/bin/zsh
# Builds Sweep and installs it to ~/Applications/Sweep.app, but only from a checkout that contains the tip
# of `main`, the one current version of Sweep. An older branch or worktree is refused, so a stale build
# can never replace the current app again.
#   scripts/install.sh            build, install, relaunch
#   scripts/install.sh --no-open  build and install only
set -euo pipefail
cd "$(dirname "$0")/.."

git fetch -q origin main 2>/dev/null || true
main_tip=$(git rev-parse main)
if ! git merge-base --is-ancestor "$main_tip" HEAD; then
  echo "Refusing to install: this checkout ($(git rev-parse --abbrev-ref HEAD) @ $(git rev-parse --short HEAD)) does not contain main ($(git rev-parse --short "$main_tip"))." >&2
  echo "Run 'git merge main' here first, then try again." >&2
  exit 1
fi
if [ -n "$(git status --porcelain -- Sources Resources Package.swift)" ]; then
  echo "Note: installing with uncommitted changes in $(pwd)." >&2
fi

scripts/bundle.sh >/dev/null

# Full Disk Access and the System Helper both trust Sweep's signature (identifier + certificate). A build signed any
# other way (ad-hoc, a new certificate) would silently lose Full Disk Access and bring the password prompts back.
new_req=$(codesign -dr - dist/Sweep.app 2>&1 | sed -n 's/^designated => //p')
case "$new_req" in
  *'certificate leaf = H"'*) ;;
  *) echo "Refusing to install: dist/Sweep.app is not signed with Sweep's certificate (.signing missing?). It would lose Full Disk Access." >&2; exit 1 ;;
esac
if [ -d "$HOME/Applications/Sweep.app" ]; then
  old_req=$(codesign -dr - "$HOME/Applications/Sweep.app" 2>&1 | sed -n 's/^designated => //p')
  if [ -n "$old_req" ] && [ "$old_req" != "$new_req" ] && [ "${SWEEP_NEW_SIGNATURE:-}" != 1 ]; then
    echo "Refusing to install: the new build's signature differs from the installed one, so macOS would drop Full Disk Access." >&2
    echo "  installed: $old_req" >&2
    echo "  new:       $new_req" >&2
    echo "Set SWEEP_NEW_SIGNATURE=1 to install anyway (then turn Full Disk Access on again)." >&2
    exit 1
  fi
fi

osascript -e 'tell application id "local.sweep" to quit' 2>/dev/null || true
sleep 2
rsync -a --delete dist/Sweep.app/ "$HOME/Applications/Sweep.app/"
codesign --verify --deep "$HOME/Applications/Sweep.app"
echo "Installed Sweep from $(git rev-parse --abbrev-ref HEAD) @ $(git rev-parse --short HEAD) ($(pwd))"
[ "${1:-}" = "--no-open" ] || open "$HOME/Applications/Sweep.app"

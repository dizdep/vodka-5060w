#!/usr/bin/env bash
# Pulls new official VODKA releases and rebases our custom branch (opt/265k-rtx5060)
# cleanly onto the latest release tag (or --main / --tag vX.Y.Z).
set -euo pipefail

BRANCH="opt/265k-rtx5060"
TARGET_MODE="latest-tag"
EXPLICIT_TAG=""
REMOTE=""

usage() {
  cat <<'EOF'
Usage: ./scripts/sync-upstream.sh [options]

Options:
  --tag <vX.Y.Z>     Rebase onto a specific upstream release tag
  --main             Rebase onto latest upstream/main instead of latest tag
  --remote <name>    Upstream git remote name (default: 'upstream' if present, else 'origin')
  --branch <name>    Custom branch to update (default: opt/265k-rtx5060)
  -h, --help         Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag)
      TARGET_MODE="tag"
      EXPLICIT_TAG="${2:-}"
      [[ -n "$EXPLICIT_TAG" ]] || { echo "Error: --tag requires a value" >&2; exit 1; }
      shift 2
      ;;
    --main)
      TARGET_MODE="main"
      shift
      ;;
    --remote)
      REMOTE="${2:-}"
      [[ -n "$REMOTE" ]] || { echo "Error: --remote requires a value" >&2; exit 1; }
      shift 2
      ;;
    --branch)
      BRANCH="${2:-}"
      [[ -n "$BRANCH" ]] || { echo "Error: --branch requires a value" >&2; exit 1; }
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

REPO_ROOT="$(git rev-parse --show-toplevel)"
cd "$REPO_ROOT"

if [[ -z "$REMOTE" ]]; then
  if git remote get-url upstream >/dev/null 2>&1; then
    REMOTE="upstream"
  else
    REMOTE="origin"
  fi
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: working tree has uncommitted changes. Commit or stash them first." >&2
  exit 1
fi

echo "==> Fetching latest commits and tags from '$REMOTE'..."
git fetch "$REMOTE" --tags --prune

# Keep local main fast-forwarded to upstream/main if it exists.
if git show-ref --verify --quiet refs/heads/main && git show-ref --verify --quiet "refs/remotes/$REMOTE/main"; then
  git fetch "$REMOTE" "main:main" 2>/dev/null || true
fi

case "$TARGET_MODE" in
  tag)
    TARGET_REF="$EXPLICIT_TAG"
    git rev-parse --verify "${TARGET_REF}^{commit}" >/dev/null 2>&1 || {
      echo "Error: tag '$TARGET_REF' not found." >&2
      exit 1
    }
    ;;
  main)
    TARGET_REF="$REMOTE/main"
    ;;
  latest-tag)
    TARGET_REF="$(git tag -l 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)"
    if [[ -z "$TARGET_REF" ]]; then
      TARGET_REF="$REMOTE/main"
    fi
    ;;
esac

git checkout "$BRANCH"

OLD_HEAD="$(git rev-parse --short HEAD)"
TARGET_COMMIT="$(git rev-parse --short "${TARGET_REF}^{commit}")"

if git merge-base --is-ancestor "${TARGET_REF}^{commit}" HEAD; then
  echo "==> Branch '$BRANCH' ($OLD_HEAD) already includes $TARGET_REF ($TARGET_COMMIT). Nothing to do."
  exit 0
fi

BACKUP="backup/${BRANCH//\//-}-$(date +%Y%m%d-%H%M%S)"
git branch "$BACKUP" HEAD
echo "==> Created safety backup branch: $BACKUP ($OLD_HEAD)"
echo "==> Rebasing '$BRANCH' onto $TARGET_REF ($TARGET_COMMIT)..."

if git rebase "$TARGET_REF"; then
  NEW_HEAD="$(git rev-parse --short HEAD)"
  echo ""
  echo "Success! '$BRANCH' is now based on $TARGET_REF ($TARGET_COMMIT) -> HEAD $NEW_HEAD"
  echo "Backup kept at: $BACKUP (delete later with: git branch -D $BACKUP)"
  echo ""
  echo "Next step to build a fresh VODKA-5060W-Setup.exe:"
  echo "  - Cloud (GitHub Actions): git push --force-with-lease myfork $BRANCH && gh workflow run build-vodka-5060w.yml --ref $BRANCH"
  echo "  - Local (Windows 11):     .\\scripts\\build-my-pc.ps1 -Installer"
else
  echo ""
  echo "Rebase paused on conflict. Resolve the conflicted files, then run:"
  echo "  git add <files> && git rebase --continue"
  echo "Or abort and restore everything with:"
  echo "  git rebase --abort"
  exit 1
fi

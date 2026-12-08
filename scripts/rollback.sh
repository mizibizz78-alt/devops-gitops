#!/usr/bin/env bash
# ==============================================================================
# GitOps Rollback Script (via Git Revert)
# ==============================================================================
# Restores a previous environment release by reverting a GitOps commit cleanly
# (preserving full audit history) and validating Kustomize output before push.
#
# Usage:
#   ./scripts/rollback.sh <env: dev|qa|prd> [commit-sha] [--gitops-dir PATH] [--push]
# ==============================================================================

set -euo pipefail

usage() {
  echo "Usage: $0 <env: dev|qa|prd> [commit-sha] [--gitops-dir PATH] [--push]" >&2
  exit 1
}

[[ $# -lt 1 ]] && usage

TARGET_ENV="$1"
shift

COMMIT_SHA=""
if [[ $# -gt 0 && "$1" != --* ]]; then
  COMMIT_SHA="$1"
  shift
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GITOPS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DO_PUSH="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --gitops-dir) GITOPS_DIR="$2"; shift 2 ;;
    --push)       DO_PUSH="true"; shift ;;
    *)            usage ;;
  esac
done

case "$TARGET_ENV" in
  dev|qa|prd) ;;
  *) echo "ERROR: Invalid environment '${TARGET_ENV}'. Must be dev, qa, or prd." >&2; exit 1 ;;
esac

cd "$GITOPS_DIR"

if [[ -z "$COMMIT_SHA" ]]; then
  COMMIT_SHA="$(git log -n 1 --format='%H' -- "overlays/${TARGET_ENV}/kustomization.yaml")"
fi

if [[ -z "$COMMIT_SHA" ]]; then
  echo "ERROR: Could not find a Git commit modifying overlays/${TARGET_ENV}/kustomization.yaml." >&2
  exit 1
fi

echo "=== GitOps Rollback Plan ==="
echo "Environment : ${TARGET_ENV}"
echo "Revert SHA  : ${COMMIT_SHA}"
git show --stat --oneline "$COMMIT_SHA"
echo "============================"

read -r -p "Confirm GitOps rollback for '${TARGET_ENV}'? [y/N]: " confirm
if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
  echo "Rollback cancelled."
  exit 1
fi

git revert --no-edit "$COMMIT_SHA"

if command -v kubectl >/dev/null 2>&1; then
  kubectl kustomize "${GITOPS_DIR}/overlays/${TARGET_ENV}" >/dev/null
  echo "[OK] Kustomize build validated after revert."
fi

if [[ "$DO_PUSH" == "true" ]]; then
  git push origin HEAD
  echo "[OK] Pushed rollback commit. Argo CD will reconcile '${TARGET_ENV}' back to previous state."
else
  echo "[OK] Rollback commit created locally. Push when ready: git -C \"${GITOPS_DIR}\" push"
fi

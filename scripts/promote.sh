#!/usr/bin/env bash
# ==============================================================================
# GitOps Release Promotion Script (Build Once, Deploy Many)
# ==============================================================================
# Promotes the EXACT immutable image reference (newName, newTag, digest) and
# release metadata (APP_VERSION, GIT_SHA) between environments:
#   ./scripts/promote.sh dev qa  [--push]
#   ./scripts/promote.sh qa  prd [--push]
#
# Production promotions require explicit interactive confirmation.
# ==============================================================================

set -euo pipefail

usage() {
  echo "Usage: $0 <source-env: dev|qa> <target-env: qa|prd> [--gitops-dir PATH] [--push]" >&2
  exit 1
}

[[ $# -lt 2 ]] && usage

SRC_ENV="$1"
DST_ENV="$2"
shift 2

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

# Enforce valid promotion path: dev -> qa -> prd (never skip QA directly to PRD!)
if [[ ! ( ( "$SRC_ENV" == "dev" && "$DST_ENV" == "qa" ) || ( "$SRC_ENV" == "qa" && "$DST_ENV" == "prd" ) ) ]]; then
  echo "ERROR: Invalid promotion path '${SRC_ENV} -> ${DST_ENV}'. Allowed paths: dev -> qa, qa -> prd." >&2
  exit 1
fi

SRC_FILE="${GITOPS_DIR}/overlays/${SRC_ENV}/kustomization.yaml"
DST_FILE="${GITOPS_DIR}/overlays/${DST_ENV}/kustomization.yaml"

if [[ ! -f "$SRC_FILE" || ! -f "$DST_FILE" ]]; then
  echo "ERROR: Kustomization files not found in ${GITOPS_DIR}." >&2
  exit 1
fi

# Require clean GitOps working tree so unreviewed edits cannot sneak into a promotion
if [[ -n "$(git -C "$GITOPS_DIR" status --porcelain)" ]]; then
  echo "ERROR: GitOps repository (${GITOPS_DIR}) has uncommitted changes. Commit or stash them before promoting." >&2
  exit 1
fi

# Extract exact image & version metadata from source environment using Python
readarray -t META < <(python3 - "$SRC_FILE" <<'PYEOF'
import re, sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")

def extract(pattern, default=""):
    m = re.search(pattern, text, re.MULTILINE)
    return m.group(1).strip().strip('"').strip("'") if m else default

print(extract(r"^\s*newName:\s*(.+)$"))
print(extract(r"^\s*newTag:\s*(.+)$"))
print(extract(r"^\s*digest:\s*(sha256:[a-f0-9]+)$"))
print(extract(r"^\s*-\s*APP_VERSION=(.+)$"))
print(extract(r"^\s*-\s*GIT_SHA=(.+)$"))
PYEOF
)

NEW_NAME="${META[0]:-}"
NEW_TAG="${META[1]:-}"
DIGEST="${META[2]:-}"
APP_VERSION="${META[3]:-}"
GIT_SHA="${META[4]:-}"

# Strip trailing CR when running under Windows Git Bash with Windows Python
NEW_NAME="${NEW_NAME%$'\r'}"
NEW_TAG="${NEW_TAG%$'\r'}"
DIGEST="${DIGEST%$'\r'}"
APP_VERSION="${APP_VERSION%$'\r'}"
GIT_SHA="${GIT_SHA%$'\r'}"

echo "=== Release Promotion Summary ==="
echo "Source Env  : ${SRC_ENV}"
echo "Target Env  : ${DST_ENV}"
echo "Image Repo  : ${NEW_NAME}"
echo "Image Tag   : ${NEW_TAG}"
echo "Image Digest: ${DIGEST:-<none yet - tag only>}"
echo "App Version : ${APP_VERSION}"
echo "Git SHA     : ${GIT_SHA}"
echo "================================="

if [[ "$DST_ENV" == "prd" ]]; then
  # Enforce immutable sha256 digest in production (cannot promote untagged/unpushed placeholder)
  if [[ -z "$DIGEST" ]]; then
    echo "ERROR: Production promotion blocked — QA overlay does not contain an immutable sha256 image digest." >&2
    exit 1
  fi
  # Prevent non-interactive pipe bypass (e.g., echo PROMOTE-PRD | promote.sh qa prd)
  if [[ ! -t 0 ]]; then
    echo "ERROR: Production promotion requires an interactive TTY confirmation and cannot be bypassed via stdin piping." >&2
    exit 1
  fi
  read -r -p "Production promotion requires explicit approval. Type 'PROMOTE-PRD' to continue: " confirm
  if [[ "$confirm" != "PROMOTE-PRD" ]]; then
    echo "Aborted production promotion."
    exit 1
  fi
fi

python3 - "$DST_FILE" "$NEW_NAME" "$NEW_TAG" "$DIGEST" "$APP_VERSION" "$GIT_SHA" <<'PYEOF'
import re, sys
from pathlib import Path

dst_file, new_name, new_tag, digest, app_version, git_sha = sys.argv[1:]
path = Path(dst_file)
content = path.read_text(encoding="utf-8")

if new_name:
    content = re.sub(r'(?m)^(\s*newName:\s*).*$', rf'\g<1>{new_name}', content)
if new_tag:
    content = re.sub(r'(?m)^(\s*newTag:\s*).*$', rf'\g<1>"{new_tag}"', content)
if digest:
    content = re.sub(r'(?m)^(\s*)(?:#\s*)?digest:\s*.*$', rf'\g<1>digest: {digest}', content)
if app_version:
    content = re.sub(r'(?m)^(\s*-\s*APP_VERSION=).*$', rf'\g<1>{app_version}', content)
if git_sha:
    content = re.sub(r'(?m)^(\s*-\s*GIT_SHA=).*$', rf'\g<1>{git_sha}', content)

path.write_text(content, encoding="utf-8")
PYEOF

# Validate Kustomize build before committing
if command -v kubectl >/dev/null 2>&1; then
  kubectl kustomize "${GITOPS_DIR}/overlays/${DST_ENV}" >/dev/null
  echo "[OK] kubectl kustomize validation passed for overlays/${DST_ENV}."
fi

cd "$GITOPS_DIR"
git add "overlays/${DST_ENV}/kustomization.yaml"

if git diff --cached --quiet; then
  echo "No changes detected — ${DST_ENV} already matches ${SRC_ENV}."
  exit 0
fi

git commit -m "release(${DST_ENV}): promote ${APP_VERSION} (${GIT_SHA}) from ${SRC_ENV} [digest: ${DIGEST:-tag-only}]"
echo "[OK] Committed promotion to local GitOps repository."

if [[ "$DO_PUSH" == "true" ]]; then
  git push origin HEAD
  echo "[OK] Pushed promotion commit to remote. Argo CD will detect the change."
  if [[ "$DST_ENV" == "prd" ]]; then
    echo "REMINDER: PRD uses manual sync approval in Argo CD. Review diff and click Sync (or run 'argocd app sync devops-app-prd')."
  fi
else
  echo "Run 'git -C \"${GITOPS_DIR}\" push' when ready to trigger Argo CD."
fi

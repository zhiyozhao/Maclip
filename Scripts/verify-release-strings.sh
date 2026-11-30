#!/bin/sh
# Do not print private patterns or matching bytes.
set -eu
BINARY=${1:?usage: Scripts/verify-release-strings.sh BINARY}
[ -f "$BINARY" ] && [ -r "$BINARY" ] || {
    echo "error: release executable is missing or unreadable" >&2
    exit 1
}
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
MARKERS=${RELEASE_DENYLIST:-}
if [ -z "$MARKERS" ] && [ -f "$ROOT/.release-denylist" ]; then
    MARKERS=$(cat "$ROOT/.release-denylist")
fi
[ -n "$MARKERS" ] || {
    echo "error: set RELEASE_DENYLIST or create the ignored .release-denylist (one literal per line)" >&2
    exit 1
}
USER_ROOT='/''Users/'
PATH_HITS=$(strings "$BINARY" | grep -Fc "$USER_ROOT" || true)
BUILD_HITS=$(strings "$BINARY" | grep -Eic '/(private/)?tmp/[^ ]*(build|packages|\.bundle)|/var/folders/|(^|[ /])\.build/|DerivedData/|/Build/(Products|Intermediates)|maclip-release-' || true)
# Raw bytes cover non-ASCII private markers as well as ASCII strings.
PRIVATE_HITS=0
while IFS= read -r MARKER || [ -n "$MARKER" ]; do
    [ -n "$MARKER" ] || continue
    if LC_ALL=C grep -aFiq -- "$MARKER" "$BINARY"; then
        PRIVATE_HITS=$((PRIVATE_HITS + 1))
    fi
done <<EOF
$MARKERS
EOF
printf 'release strings check: user_paths=%s build_paths=%s private_markers=%s\n' "$PATH_HITS" "$BUILD_HITS" "$PRIVATE_HITS"
if [ "$PATH_HITS" -ne 0 ] || [ "$BUILD_HITS" -ne 0 ] || [ "$PRIVATE_HITS" -ne 0 ]; then
    echo "error: release executable contains a personal/build path or private marker" >&2
    exit 1
fi

#!/usr/bin/env sh
#
# strip-enterprise.sh <checkout-dir>
#
# De-proprietarizes an upstream checkout so the rest of the pipeline can build a
# libre artifact. Two kinds of edits, both deliberately NOT patches:
#
#   1. Bulk file/dir removals: the enterprise package tree, the symlink into it,
#      and the enterprise-only test trees. A diff deleting hundreds of files is
#      unreadable.
#   2. Packaging edits: drop the litellm-enterprise dependency, its uv workspace
#      source + member, its source-exclude entries, and every uv.lock reference.
#
# (2) used to be patch 0001, but that carried the exact dependency versions
# (litellm-enterprise==X.Y.Z, and the adjacent litellm-proxy-extras==X.Y.Z
# context line) which upstream bumps almost every weekly release, so the patch
# drifted and failed to apply constantly. The edits here match by PATTERN, not
# version, so they survive routine version bumps. They still fail loudly (see the
# assertions) if upstream restructures the files so an anchor disappears.
#
# Upstream restructured in the v1.97-v1.100 window: enterprise/ moved to
# litellm/enterprise/, and Dockerfiles moved to litellm/deploy/docker/. The
# patterns below match the NEW layout; the old paths are still removed as
# no-op-tolerant leftovers so one script keeps working across the restructure.
#
set -eu

root="${1:?usage: strip-enterprise.sh <checkout-dir>}"

if [ ! -d "$root" ]; then
    printf 'strip-enterprise: %s is not a directory\n' "$root" >&2
    exit 1
fi

fail() { printf 'strip-enterprise: FAIL: %s\n' "$1" >&2; exit 1; }

# --- 1. Bulk removals ------------------------------------------------------
# New layout (>= ~v1.97): the enterprise package lives inside the python pkg.
rm -rf "$root/litellm/enterprise"
rm -f  "$root/litellm/proxy/enterprise"          # dangling symlink into ../enterprise
rm -rf "$root/tests/unit/enterprise"             # enterprise-only unit tests
rm -rf "$root/tests/unit/proxy/enterprise_billing"
# Old layout (<= ~v1.96): kept so the script still works on pre-restructure tags.
rm -rf "$root/enterprise"
rm -rf "$root/tests/enterprise"

# --- 2. pyproject.toml packaging edits (version-independent) ---------------
pyproject="$root/pyproject.toml"
[ -f "$pyproject" ] || fail "$pyproject not found"

# Drop the runtime dependency line, e.g.  "litellm-enterprise==0.1.89",
sed -i -E '/^[[:space:]]*"litellm-enterprise[^"]*",?[[:space:]]*$/d' "$pyproject"
# Drop the uv workspace source:  litellm-enterprise = { workspace = true }
sed -i -E '/^[[:space:]]*litellm-enterprise[[:space:]]*=[[:space:]]*\{[^}]*workspace[^}]*\}[[:space:]]*$/d' "$pyproject"
# Drop the enterprise entry from the uv workspace members array, in either the
# old ("enterprise") or new ("litellm/enterprise") spelling, wherever it sits.
sed -i -E '/^[[:space:]]*members[[:space:]]*=/{ s/"litellm\/enterprise",[[:space:]]*//; s/,[[:space:]]*"litellm\/enterprise"//; s/"enterprise",[[:space:]]*//; s/,[[:space:]]*"enterprise"//; }' "$pyproject"
# Drop the source-exclude entries for the (now deleted) enterprise trees. The
# "/**" companion globs are left alone: excluding a nonexistent path is legal.
sed -i -E '/^[[:space:]]*"litellm\/(proxy\/)?enterprise",?[[:space:]]*$/d' "$pyproject"

# --- 3. uv.lock packaging edits (version-independent) -----------------------
# uv.lock hard-codes the enterprise version in four places (workspace member
# list, the litellm package's dependency + requires-dist entries, and its own
# [[package]] block), so it would drift every enterprise bump if it were a
# patch. Delete those references by pattern so --frozen installs work.
uvlock="$root/uv.lock"
[ -f "$uvlock" ] || fail "$uvlock not found"
python3 - "$uvlock" <<'PY'
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text()
# Whole [[package]] block for litellm-enterprise (up to the next block or EOF).
text = re.sub(r'\n\[\[package\]\]\nname = "litellm-enterprise".*?(?=\n\[\[package\]\]|\Z)',
              '', text, flags=re.S)
# Dependency/source references:  { name = "litellm-enterprise" ... },
text = re.sub(r'\n[ \t]*\{ name = "litellm-enterprise"[^\n]*\},(?=\n)', '', text)
# Manifest member entry:  "litellm-enterprise",
text = re.sub(r'\n[ \t]*"litellm-enterprise",(?=\n)', '', text)
path.write_text(text)
PY

# Assert the result, not that we changed something: if upstream ever ships
# without the enterprise bits these are no-ops and that's fine; what must never
# happen is an enterprise reference surviving into the libre build.
grep -q 'litellm-enterprise' "$pyproject" \
    && fail 'litellm-enterprise still referenced in pyproject.toml after edits (upstream layout changed?)'
grep -qE '^[[:space:]]*members[[:space:]]*=.*enterprise' "$pyproject" \
    && fail 'enterprise still listed as a uv workspace member in pyproject.toml'
grep -q 'litellm-enterprise' "$uvlock" \
    && fail 'litellm-enterprise still referenced in uv.lock after edits (lockfile format changed?)'

# Commit the changes so `git apply --3way` on the patch series has a clean
# working tree to operate against.
if [ -d "$root/.git" ]; then
    git -C "$root" add -A
    git -C "$root" -c user.email=libre@localhost -c user.name=libre \
        commit -q -m 'strip: remove enterprise/ tree, symlink, tests copy, and pyproject refs'
fi

printf 'strip-enterprise: removed enterprise tree + de-enterprised pyproject.toml\n'

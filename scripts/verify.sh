#!/usr/bin/env sh
#
# verify.sh <checkout-dir>
#
# Smoke-tests a stripped+patched checkout. Runs three checks:
#   1. The removed paths really are gone.
#   2. No unguarded top-level litellm_enterprise import survived in litellm/.
#   3. `python -c "import litellm"` and `python litellm/proxy/proxy_cli.py --help`
#      both exit 0 in a uv-managed environment.
#
# The proxy boot + curl smoke test is intentionally scoped to build-release.yml,
# which has real credentials.
#
set -eu

root="${1:?usage: verify.sh <checkout-dir>}"
cd "$root"

fail() { printf 'verify: FAIL: %s\n' "$1" >&2; exit 1; }

# Paths match the post-restructure layout (litellm/enterprise/, ~v1.97+); the
# old-layout paths are kept so the same checks work on pre-restructure tags.
for path in litellm/enterprise litellm/proxy/enterprise tests/unit/enterprise \
            enterprise tests/enterprise; do
    if [ -e "$path" ] || [ -L "$path" ]; then
        fail "$path still present after strip"
    fi
done

# strip-enterprise.sh de-enterprises pyproject.toml (formerly patch 0001);
# assert nothing enterprise survived into the packaging metadata.
if grep -q 'litellm-enterprise' pyproject.toml; then
    fail 'litellm-enterprise still referenced in pyproject.toml'
fi

# Imports spell the package two ways across layouts: litellm_enterprise (old)
# or litellm.enterprise (new). Both must only ever appear guarded.
if grep -rnE '^(from|import) litellm(_|\.)enterprise' litellm/ >/tmp/libre-unguarded.txt; then
    printf 'verify: unguarded litellm_enterprise imports found in litellm/:\n' >&2
    cat /tmp/libre-unguarded.txt >&2
    fail 'unguarded enterprise imports'
fi

# The SSO free-tier gate refused SSO past a user count. Upstream moved it twice:
# an inline count in ui_sso.py (old), then a capacity check behind
# free_sso_user_creation in repositories/user_repository.py (~v1.100+). Patch
# 0004 removes whichever form is present; assert no counted cap survives.
if grep -rnE '(billable_users|total_users).*>' litellm/proxy/management_endpoints/ui_sso.py; then
    fail 'SSO user-count gate is still present in ui_sso.py'
fi
if grep -nE '_count_billable_users\(.*\) >= [0-9]+' litellm/repositories/user_repository.py; then
    fail 'SSO free-tier user capacity check is still present in user_repository.py'
fi

# Runtime checks. Use uv if available; fall back to plain python.
# litellm does not expose litellm.__version__; the installed version lives in
# package metadata. Assert the module imports and report the metadata version.
ver_check='import litellm, importlib.metadata as m; print("litellm", m.version("litellm"))'
if command -v uv >/dev/null 2>&1; then
    uv sync --frozen --no-install-workspace --extra proxy --python python3
    uv run python -c "$ver_check"
    uv run python litellm/proxy/proxy_cli.py --help >/dev/null
else
    python -c "$ver_check"
    python litellm/proxy/proxy_cli.py --help >/dev/null
fi

printf 'verify: OK\n'

#!/usr/bin/env bash
# =============================================================================
# Training Manager API — Deployment script
#
# Run on the box as 'tm' (by GitHub Actions via OIDC→SSM, or manually):
#   /srv/tm/trainingmanager_server/deploy/deploy.sh
# =============================================================================
set -euo pipefail
umask 027   # new dirs 750 / files 640 from git/pip/collectstatic (OPERATIONS.md §3.1/§3.2)

APP_DIR="/srv/tm/trainingmanager_server"
VENV="$APP_DIR/.venv"
export DJANGO_SETTINGS_MODULE="django-trainingmanager.settings.prod"

export STATIC_ROOT=/srv/tm/static

cd "$APP_DIR"

echo ">>> Pulling latest code..."
# The CI passes the SHA that root checked is on main; a manual run follows main.
TARGET="${1:-origin/main}"
git fetch origin main
git cat-file -e "$TARGET^{commit}"
git reset --hard "$TARGET"

# The venv must run on $PYTHON (deadsnakes python3.14, root-owned in /usr/bin).
# A venv on another version is rebuilt at its final path — never built
# elsewhere and moved, since console-script shebangs (.venv/bin/gunicorn, used
# by the unit) hard-code the venv path. The old one is kept as .venv.prev and
# put back if the rebuild fails.
PYTHON=/usr/bin/python3.14
PY_WANT="$("$PYTHON" -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
PY_HAVE="$("$VENV/bin/python" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo none)"
if [ "$PY_HAVE" != "$PY_WANT" ]; then
    echo ">>> Rebuilding the venv: Python $PY_HAVE -> $PY_WANT..."
    rm -rf "$VENV.prev"
    if [ -e "$VENV" ]; then mv "$VENV" "$VENV.prev"; fi
    if ! { "$PYTHON" -m venv "$VENV" \
           && "$VENV/bin/pip" install --quiet --require-hashes --no-deps -r requirements.txt \
           && "$VENV/bin/pip" check; }; then
        echo "ERROR: venv rebuild failed; restoring the previous venv." >&2
        rm -rf "$VENV"
        if [ -e "$VENV.prev" ]; then mv "$VENV.prev" "$VENV"; fi
        exit 1
    fi
fi

echo ">>> Installing dependencies..."
# requirements.txt is the hash-pinned lock that CI tests (generated from
# requirements.in by the uv command in its header). A plain `pip install -r`
# kept any installed version still inside a range, so prod silently missed
# patch/security releases. --require-hashes installs exactly those versions and
# artifacts, nothing resolved on this host; pip check fails the deploy if the
# lock misses a dependency.
"$VENV/bin/pip" install --quiet --require-hashes --no-deps -r requirements.txt
"$VENV/bin/pip" check

# Load the SSM-fetched env so manage.py has SECRET_KEY, DB_*, etc. systemd
# injects this for the service via EnvironmentFile, but a manual command does
# not — source it here. tm-env-fetch.service writes it at boot from /tm/prod/*.
ENV_FILE="/run/tm/.env"
if [ -f "$ENV_FILE" ]; then
    echo ">>> Loading env from $ENV_FILE..."
    # Parse literally (key=value), NOT `source`: this is a systemd
    # EnvironmentFile, and values (e.g. SECRET_KEY) may contain shell-special
    # chars ($ ` ( ) …) that `.` would expand/mangle — which silently empties
    # SECRET_KEY and breaks `migrate`. Mirrors systemd's own parsing.
    while IFS='=' read -r _k _v || [ -n "$_k" ]; do
        case "$_k" in ''|\#*) continue ;; esac
        export "$_k=$_v"
    done < "$ENV_FILE"
    unset _k _v
else
    echo "WARNING: $ENV_FILE missing — has tm-env-fetch run? Trying without it." >&2
fi

echo ">>> Running migrations..."
"$VENV/bin/python" manage.py migrate --noinput

echo ">>> Compiling translation catalogs (.po -> .mo)..."
# .mo files are gitignored (binary build artifacts); compile them on each
# deploy so backend gettext strings (error messages, audit action labels,
# emails, model verbose names) localize to fr/nl/it/es. Requires msgfmt
# (gettext) on the box. Non-fatal: a missing toolchain must not abort a
# deploy — the app simply falls back to the English msgids.
"$VENV/bin/python" manage.py compilemessages || echo "WARN: compilemessages failed; continuing with English fallback."

echo ">>> Collecting static files..."
"$VENV/bin/python" manage.py collectstatic --noinput

echo ">>> Normalizing permissions (idempotent: dirs 750 / files 640, no o-rwx, no g-w)..."
# deploy.sh runs as the user which OWNS the whole tree,
# so this needs NO sudo. chown first (fixes any group drift), then chmod (drop
# group-write + all "other"). Owner bits untouched -> execute preserved.
chown -R tm:tm "$APP_DIR"
chmod -R g-w,o-rwx "$APP_DIR"

# No sudo: root restarts the service right after, then runs deploy/health-check.sh.
echo ">>> Code ready."

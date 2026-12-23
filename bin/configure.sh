#!/bin/zsh
# Render bin/*.tmpl and config/*.tmpl into runnable scripts/configs using
# values from site.conf at the repo root.
#
# Run this:
#   - once after cloning, before bin/schedule-install.sh;
#   - again any time site.conf is edited;
#   - again after a `git pull` that changes any .tmpl file.
#
# Rendered output paths are .gitignored — they're regenerated from templates.

set -euo pipefail

REPO="$HOME/backups"
CONF="$REPO/site.conf"
EX="$REPO/site.conf.example"

if [[ ! -f "$CONF" ]]; then
  echo "site.conf not found at $CONF"
  echo
  echo "Copy the example and edit:"
  echo "  cp '$EX' '$CONF'"
  echo "  \$EDITOR '$CONF'"
  exit 1
fi

source "$CONF"

required=(USERNAME BACKUP_HOST B2_REPO LABEL_PREFIX)
missing=()
for var in "${required[@]}"; do
  if [[ -z "${(P)var:-}" ]]; then
    missing+=("$var")
  fi
done
if (( ${#missing[@]} > 0 )); then
  echo "site.conf is missing values for: ${missing[*]}" >&2
  exit 1
fi

[[ "$B2_REPO" == b2:* ]] || { echo "B2_REPO must start with 'b2:' (got: $B2_REPO)" >&2; exit 1; }

# NOTIFY_ENDPOINT is optional. Empty value = notifications disabled:
# bin/restic-notify.sh isn't rendered, and the run-after hooks in
# profiles.toml (delimited by # NOTIFY:BEGIN/# NOTIFY:END markers) are
# stripped during rendering.
NOTIFY_ENABLED=0
if [[ -n "${NOTIFY_ENDPOINT:-}" ]]; then
  [[ "$NOTIFY_ENDPOINT" == http* ]] || { echo "NOTIFY_ENDPOINT must be a URL (got: $NOTIFY_ENDPOINT)" >&2; exit 1; }
  NOTIFY_ENABLED=1
fi
NOTIFY_AUTH="${NOTIFY_AUTH:-bearer}"
[[ "$NOTIFY_AUTH" == bearer || "$NOTIFY_AUTH" == hmac ]] || { echo "NOTIFY_AUTH must be bearer or hmac (got: $NOTIFY_AUTH)" >&2; exit 1; }
NOTIFY_KEYCHAIN_SERVICE="${NOTIFY_KEYCHAIN_SERVICE:-hermes-webhook-secret}"

# Escape sed-replacement specials so URLs with `&` etc. survive substitution.
sed_escape() {
  printf '%s' "$1" | /usr/bin/sed -e 's/[\\|&]/\\&/g'
}
USERNAME_ESC=$(sed_escape "$USERNAME")
BACKUP_HOST_ESC=$(sed_escape "$BACKUP_HOST")
B2_REPO_ESC=$(sed_escape "$B2_REPO")
LABEL_PREFIX_ESC=$(sed_escape "$LABEL_PREFIX")
NOTIFY_ENDPOINT_ESC=$(sed_escape "${NOTIFY_ENDPOINT:-}")
NOTIFY_AUTH_ESC=$(sed_escape "$NOTIFY_AUTH")
NOTIFY_KEYCHAIN_SERVICE_ESC=$(sed_escape "$NOTIFY_KEYCHAIN_SERVICE")

# Personal exclusions: create once, never overwrite. Must exist before
# profiles.toml refers to it, or restic aborts the backup.
LOCAL_EXCLUDES="$REPO/config/excludes.local.txt"
if [[ ! -e "$LOCAL_EXCLUDES" ]]; then
  cp "$LOCAL_EXCLUDES.example" "$LOCAL_EXCLUDES"
  echo "created: config/excludes.local.txt"
fi

templates=(
  "bin/restic-wrap.sh.tmpl:bin/restic-wrap.sh"
  "bin/schedule-install.sh.tmpl:bin/schedule-install.sh"
  "config/profiles.toml.tmpl:config/profiles.toml"
)
if (( NOTIFY_ENABLED )); then
  templates+=("bin/restic-notify.sh.tmpl:bin/restic-notify.sh")
elif [[ -f "$REPO/bin/restic-notify.sh" ]]; then
  rm -f "$REPO/bin/restic-notify.sh"
  echo "removed (stale): bin/restic-notify.sh"
fi

for entry in "${templates[@]}"; do
  src="$REPO/${entry%%:*}"
  dst="$REPO/${entry##*:}"
  if [[ ! -f "$src" ]]; then
    echo "missing template: $src" >&2
    exit 1
  fi
  /usr/bin/sed \
    -e "s|{{USERNAME}}|${USERNAME_ESC}|g" \
    -e "s|{{BACKUP_HOST}}|${BACKUP_HOST_ESC}|g" \
    -e "s|{{B2_REPO}}|${B2_REPO_ESC}|g" \
    -e "s|{{LABEL_PREFIX}}|${LABEL_PREFIX_ESC}|g" \
    -e "s|{{NOTIFY_ENDPOINT}}|${NOTIFY_ENDPOINT_ESC}|g" \
    -e "s|{{NOTIFY_AUTH}}|${NOTIFY_AUTH_ESC}|g" \
    -e "s|{{NOTIFY_KEYCHAIN_SERVICE}}|${NOTIFY_KEYCHAIN_SERVICE_ESC}|g" \
    "$src" > "$dst"

  # profiles.toml wraps each notify hook block with # NOTIFY:BEGIN/END.
  # Enabled → strip just the marker lines. Disabled → strip the whole block.
  if [[ "$dst" == */profiles.toml ]]; then
    if (( NOTIFY_ENABLED )); then
      /usr/bin/sed -i '' -e '/# NOTIFY:BEGIN/d' -e '/# NOTIFY:END/d' "$dst"
    else
      /usr/bin/sed -i '' -e '/# NOTIFY:BEGIN/,/# NOTIFY:END/d' "$dst"
    fi
  fi

  if [[ "$dst" == *.sh ]]; then
    chmod 700 "$dst"
  fi
  echo "rendered: ${entry##*:}"
done

echo
if (( NOTIFY_ENABLED )); then
  echo "Notifications: enabled (endpoint: $NOTIFY_ENDPOINT)."
else
  echo "Notifications: disabled (NOTIFY_ENDPOINT is empty in site.conf)."
fi
echo "Done. Next: bin/schedule-install.sh."

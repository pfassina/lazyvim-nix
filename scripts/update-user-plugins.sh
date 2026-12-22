#!/usr/bin/env bash
set -euo pipefail

# Update lazy-lock.json for user plugins in a lazyvim-nix configFiles directory.
#
# The Nix equivalent of lazy.nvim's `:Lazy update` for plugins that are not
# part of LazyVim core: for each plugin found in plugins/*.lua or
# lua/plugins/*.lua, fetch the latest commit of its branch and record it in
# <configDir>/lazy-lock.json (lazy.nvim's format, so the file stays usable
# outside Nix).
#
# Usage: update-user-plugins <configDir> [plugin...]
#   plugin  repo name (e.g. todo-comments.nvim) or owner/repo; when given,
#           only these plugins are updated. Plugins missing from the lock are
#           always added.
#
# Environment:
#   LAZYVIM_PLUGINS_JSON  path to data/plugins.json (LazyVim core plugins to skip)

usage() {
  echo "Usage: $(basename "$0") <configDir> [plugin...]" >&2
  exit 1
}

[[ $# -ge 1 ]] || usage
case "$1" in -h|--help) usage ;; esac

CONFIG_DIR="$1"
shift
SELECTED=("$@")

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGINS_JSON="${LAZYVIM_PLUGINS_JSON:-$SCRIPT_DIR/../data/plugins.json}"
LOCK_FILE="$CONFIG_DIR/lazy-lock.json"

# Scanned names are not always public GitHub repos (typos, private repos,
# strings like "Find/Replace" in a keymap desc). Fail those lookups instead
# of blocking on a git credential prompt.
export GIT_TERMINAL_PROMPT=0

[[ -d "$CONFIG_DIR" ]] || { echo "error: not a directory: $CONFIG_DIR" >&2; exit 1; }
[[ -f "$PLUGINS_JSON" ]] || { echo "error: plugins.json not found: $PLUGINS_JSON" >&2; exit 1; }

plugin_dirs=()
for d in "$CONFIG_DIR/plugins" "$CONFIG_DIR/lua/plugins"; do
  [[ -d "$d" ]] && plugin_dirs+=("$d")
done
if [[ ${#plugin_dirs[@]} -eq 0 ]]; then
  echo "No plugins/ or lua/plugins/ directory in $CONFIG_DIR" >&2
  exit 0
fi

# Same token pattern as scanUserPlugins in nix/lib/file-scanning.nix
mapfile -t scanned < <(
  find "${plugin_dirs[@]}" -type f -name '*.lua' -print0 \
    | xargs -0 grep -hoE '"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"' \
    | tr -d '"' | sort -u
)

# Only core plugins are skipped: which extras are enabled is not known here.
# A plugin of an unused extra can be locked; the module ignores lock entries
# of plugins that an enabled extra provides, which keep LazyVim's pin.
mapfile -t lazyvim_plugins < <(
  jq -r '.plugins[] | select(.is_core == true) | .name' "$PLUGINS_JSON" | sort -u
)
mapfile -t user_plugins < <(
  comm -23 <(printf '%s\n' "${scanned[@]}") <(printf '%s\n' "${lazyvim_plugins[@]}")
)

if [[ ${#user_plugins[@]} -eq 0 || -z "${user_plugins[0]}" ]]; then
  echo "No user plugins found outside LazyVim core"
  exit 0
fi

lock='{}'
[[ -f "$LOCK_FILE" ]] && lock="$(jq -c . "$LOCK_FILE")"

is_selected() {
  local name="$1" repo="$2" s
  [[ ${#SELECTED[@]} -eq 0 ]] && return 0
  for s in "${SELECTED[@]}"; do
    [[ "$s" == "$name" || "$s" == "$repo" ]] && return 0
  done
  return 1
}

for s in "${SELECTED[@]}"; do
  known=0
  for name in "${user_plugins[@]}"; do
    [[ "$s" == "$name" || "$s" == "${name#*/}" ]] && known=1 && break
  done
  [[ $known -eq 1 ]] || echo "warning: '$s' is not a user plugin in $CONFIG_DIR" >&2
done

updated=0
for name in "${user_plugins[@]}"; do
  repo="${name#*/}"
  existing_commit="$(jq -r --arg k "$repo" '.[$k].commit // empty' <<<"$lock")"

  if [[ -n "$existing_commit" ]] && ! is_selected "$name" "$repo"; then
    continue
  fi

  url="https://github.com/$name"
  branch="$(jq -r --arg k "$repo" '.[$k].branch // empty' <<<"$lock")"
  if [[ -z "$branch" ]]; then
    branch="$(git ls-remote --symref "$url" HEAD 2>/dev/null \
      | awk '/^ref:/ { sub("refs/heads/", "", $2); print $2; exit }' || true)"
  fi
  if [[ -z "$branch" ]]; then
    echo "warning: $name: cannot determine default branch, skipped" >&2
    continue
  fi

  commit="$(git ls-remote "$url" "refs/heads/$branch" 2>/dev/null | cut -f1 || true)"
  if [[ -z "$commit" ]]; then
    echo "warning: $name: branch '$branch' not found, skipped" >&2
    continue
  fi

  if [[ "$commit" != "$existing_commit" ]]; then
    echo "$repo: ${existing_commit:-(new)} -> $commit ($branch)"
    updated=$((updated + 1))
  fi
  lock="$(jq -c --arg k "$repo" --arg b "$branch" --arg c "$commit" \
    '.[$k] = { branch: $b, commit: $c }' <<<"$lock")"
done

# Write in lazy.nvim's layout: sorted keys, one entry per line
tmp="$(mktemp)"
{
  echo "{"
  jq -r 'to_entries | sort_by(.key) | map("  \(.key | tojson): \(.value | tojson | gsub(":"; ": ") | gsub(","; ", ") | gsub("^\\{"; "{ ") | gsub("\\}$"; " }"))") | join(",\n")' <<<"$lock"
  echo "}"
} >"$tmp"
mv "$tmp" "$LOCK_FILE"

echo "$updated plugin(s) updated in $LOCK_FILE"

#!/usr/bin/env bash
# Apply oh-my-hypr on top of a stock end-4 (illogical-impulse) install.
# Idempotent: files are overwritten only when they differ, no backups or other
# leftovers are created, and a second run changes nothing.
# Replaced files are the stock end-4 ones; restore them from dots-hyprland if needed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
CHANGED=0

# Packages the customizations need, as "package:minimum-version". The minimum is
# the version this setup is verified against. hyprland needs >= 0.57.2: the
# window.update_state hook in custom/keybinds.lua was added in 0.57 (verified
# against the 0.57.2 Lua stubs); on 0.56 the config fails to load with
# 'hl.on: unknown event "window.update_state"'.
#   idle/power profiles: power-profiles-daemon (service), hypridle, brightnessctl, jq
#   screensaver: kitty, cmatrix, genact (repo) and cbonsai, hollywood (AUR)
# Skip with: ./install.sh --skip-deps
REPO_DEPS=(
  "hyprland:0.57.2"
  "power-profiles-daemon:0.30"
  "hypridle:0.1.8"
  "brightnessctl:0.5.1"
  "jq:1.8"
  "kitty:0.49"
  "cmatrix:2.0"
  "genact:1.6.0"
)
# AUR packages are source builds with no version floor; installed when missing.
AUR_DEPS=(cbonsai hollywood)

install_deps() {
  command -v pacman >/dev/null || { echo "NOTE: not an Arch system; install manually (minimum versions):"; for d in "${REPO_DEPS[@]}"; do echo "  ${d%%:*} >= ${d#*:}"; done; echo "  ${AUR_DEPS[*]}"; return; }
  # Collect what is missing or older than its minimum, then install it all
  # after a single confirmation. vercmp prints -1 when the first version is older.
  local outdated=() repo_pkgs=() aur_missing=() d pkg min have p
  for d in "${REPO_DEPS[@]}"; do
    pkg="${d%%:*}"; min="${d#*:}"
    if have="$(pacman -Q "$pkg" 2>/dev/null)"; then
      have="${have##* }"
      if [ "$(vercmp "$have" "$min")" = "-1" ]; then
        outdated+=("$pkg (installed $have, need >= $min)")
        repo_pkgs+=("$pkg")
      fi
    else
      outdated+=("$pkg (not installed, need >= $min)")
      repo_pkgs+=("$pkg")
    fi
  done
  for p in "${AUR_DEPS[@]}"; do
    pacman -Qq "$p" >/dev/null 2>&1 || { aur_missing+=("$p"); outdated+=("$p (not installed, AUR)"); }
  done

  if [ "${#outdated[@]}" -eq 0 ]; then
    echo "All package dependencies satisfied."
  else
    printf 'Package dependencies to install/upgrade:\n'
    printf '  %s\n' "${outdated[@]}"
    local reply=""
    printf 'Proceed? [Y/n] '
    read -r reply || reply="n"
    case "$reply" in
      [nN]*) echo "Skipping package step; the config may not work without them." ;;
      *)
        if [ "${#repo_pkgs[@]}" -gt 0 ]; then
          sudo pacman -S --needed --noconfirm "${repo_pkgs[@]}" || echo "WARNING: could not install: ${repo_pkgs[*]}"
        fi
        if [ "${#aur_missing[@]}" -gt 0 ]; then
          local helper=""
          for p in yay paru; do command -v "$p" >/dev/null && { helper="$p"; break; }; done
          if [ -n "$helper" ]; then
            "$helper" -S --needed "${aur_missing[@]}" || echo "WARNING: could not install from AUR: ${aur_missing[*]}"
          else
            echo "WARNING: no AUR helper (yay/paru); install manually: ${aur_missing[*]}"
          fi
        fi
        ;;
    esac
  fi
  # The Idle settings follow the active power profile, which needs this service running
  if ! systemctl is-active --quiet power-profiles-daemon 2>/dev/null; then
    echo "Enabling power-profiles-daemon"
    sudo systemctl enable --now power-profiles-daemon || echo "WARNING: could not enable power-profiles-daemon"
  fi
}
if [ "${1:-}" != "--skip-deps" ]; then install_deps; fi

# sync SRC_FILE DST_FILE LABEL
sync() {
  if [ -e "$2" ] && cmp -s "$1" "$2"; then
    return
  fi
  mkdir -p "$(dirname "$2")"
  cp -a "$1" "$2"
  CHANGED=1
  echo "installed $3"
}

cd "$ROOT/config"
DST="${XDG_CONFIG_HOME:-$HOME/.config}"
while read -r f; do
  f="${f#./}"
  sync "$f" "$DST/$f" "$f"
done < <(find . -type f | sort)

# Terminal palette (kitty + fish) pinned to the reference look. end-4 regenerates
# these from the wallpaper, so a later wallpaper/theme change replaces them;
# rerunning this script puts them back.
TDST="${XDG_STATE_HOME:-$HOME/.local/state}/quickshell/user/generated/terminal"
for f in kitty-theme.conf sequences.txt; do
  sync "$ROOT/state/terminal/$f" "$TDST/$f" "terminal palette $f"
done

# Matrix Sans dot-matrix fonts (OFL) for the desktop clock's "Dot matrix"
# number style in Settings > Background.
FDST="${XDG_DATA_HOME:-$HOME/.local/share}/fonts/matrix-sans"
for f in "$ROOT"/state/fonts/*; do
  sync "$f" "$FDST/${f##*/}" "clock font ${f##*/}"
done
fc-cache -f >/dev/null 2>&1 || true

for c in kitty fish starship eza; do
  command -v "$c" >/dev/null || echo "WARNING: '$c' is not installed (needed for the kitty/fish look)"
done
fc-match "JetBrains Mono Nerd Font" | grep -qi "JetBrainsMono Nerd Font" || echo "WARNING: JetBrains Mono Nerd Font missing (pacman -S ttf-jetbrains-mono-nerd)"

if [ "$CHANGED" = 1 ]; then
  if command -v hyprctl >/dev/null && hyprctl reload >/dev/null 2>&1; then
    echo "Reloaded Hyprland."
  else
    echo "NOTE: Hyprland was not reloaded (no running session here). Log in to Hyprland, or run 'hyprctl reload' inside it, for the rules to take effect."
  fi
  echo "Done. Restart quickshell to load QML changes: killall qs quickshell; qs -c ii &"
else
  echo "Already up to date."
fi

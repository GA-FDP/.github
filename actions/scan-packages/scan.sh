#!/usr/bin/env bash
# Fail if any conda package contains a JWT or the literal value of a secret.
#
# Usage: scan.sh PATH...   (files: *.conda or *.tar.bz2; directories: searched recursively)
# Env:   SCAN_FORBIDDEN    newline-separated literal values that must not appear (may be empty)
#        SCAN_ALLOW_JWT    newline-separated path globs (relative to the package root) whose
#                          JWT-shaped strings are known fixtures. Never exempts SCAN_FORBIDDEN.
#
# Prints only package and file names, never the matched text.
set -euo pipefail
export LC_ALL=C

JWT_RE='eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}'

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pkgs=()
for p in "$@"; do
  if [ -d "$p" ]; then
    while IFS= read -r f; do pkgs+=("$f"); done < <(find "$p" -type f \( -name '*.conda' -o -name '*.tar.bz2' \) | sort)
  elif [ -f "$p" ]; then
    pkgs+=("$p")
  else
    echo "::error::scan-packages: no such file or directory: $p"
    exit 1
  fi
done

if [ ${#pkgs[@]} -eq 0 ]; then
  echo "::error::scan-packages: no packages found in: $*"
  exit 1
fi

values="$work/values"
( umask 077; printf '%s\n' "${SCAN_FORBIDDEN:-}" | grep -v '^[[:space:]]*$' > "$values" || true )
nvalues=$(wc -l < "$values" | tr -d ' ')

bad=0
for pkg in "${pkgs[@]}"; do
  name=$(basename "$pkg")
  dest="$work/x"
  rm -rf "$dest"; mkdir -p "$dest"
  case "$name" in
    *.conda)
      unzip -q "$pkg" -d "$dest/outer"
      shopt -s nullglob
      inner=("$dest"/outer/*.tar.zst)
      shopt -u nullglob
      if [ ${#inner[@]} -eq 0 ]; then
        echo "::error::$name: no inner .tar.zst archives; cannot scan"
        bad=1; continue
      fi
      for t in "${inner[@]}"; do
        zstd -qdc "$t" | tar -xf - -C "$dest"
      done
      rm -rf "$dest/outer"
      ;;
    *.tar.bz2)
      tar -xjf "$pkg" -C "$dest"
      ;;
    *)
      echo "::error::$name: not a conda package"
      bad=1; continue
      ;;
  esac

  nfiles=$(find "$dest" -type f | wc -l | tr -d ' ')
  if [ "$nfiles" -eq 0 ] || [ ! -f "$dest/info/index.json" ]; then
    echo "::error::$name: extracted $nfiles file(s) and no info/index.json; the scan would be empty"
    bad=1; continue
  fi

  hits=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    allowed=0
    while IFS= read -r pat; do
      [ -n "$pat" ] || continue
      # shellcheck disable=SC2053
      if [[ "$f" == $pat ]]; then allowed=1; break; fi
    done <<< "${SCAN_ALLOW_JWT:-}"
    if [ "$allowed" -eq 1 ]; then
      echo "allowed JWT fixture: $name: $f"
    else
      hits+="$f"$'\n'
    fi
  done < <( (cd "$dest" && grep -rlE "$JWT_RE" . || true) | sed 's#^\./##' | sort -u)
  if [ "$nvalues" -gt 0 ]; then
    hits+=$( (cd "$dest" && grep -rlF -f "$values" . || true) | sed 's#^\./##')
  fi
  hits=$(printf '%s\n' "$hits" | grep -v '^$' | sort -u || true)

  if [ -n "$hits" ]; then
    bad=1
    while IFS= read -r f; do
      echo "::error::$name: token found in $f"
    done <<< "$hits"
  else
    echo "clean: $name ($nfiles files, ${nvalues} secret value(s) checked)"
  fi
done

if [ "$bad" -ne 0 ]; then
  echo "::error::scan-packages: refusing to continue; do not upload these packages"
  exit 1
fi
echo "scan-packages: ${#pkgs[@]} package(s) clean"

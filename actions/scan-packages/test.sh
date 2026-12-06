#!/usr/bin/env bash
# Self-test for scan.sh: builds tiny fake .conda packages and checks every verdict,
# and that no matched value ever reaches the output.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

b64url() { printf '%s' "$1" | base64 | tr -d '\n=' | tr '+/' '-_'; }
FAKE_JWT="$(b64url '{"alg":"ES256","kid":"canary"}').$(b64url '{"sub":"canary","exp":1}').$(b64url 'not-a-signature-at-all')"
FAKE_SECRET="canary-secret-$$-not-jwt-shaped"

# mkpkg NAME INFO_EXTRA PKG_EXTRA: writes $t/NAME.conda
mkpkg() {
  local d="$t/build-$1"
  mkdir -p "$d/info" "$d/pkg/lib"
  echo '{"name":"'"$1"'","version":"0"}' > "$d/info/index.json"
  echo "$2" > "$d/info/tests.yaml"
  echo "$3" > "$d/pkg/lib/data.txt"
  (cd "$d/info/.." && tar -cf - info | zstd -q -o "$d/info-$1.tar.zst")
  (cd "$d/pkg" && tar -cf - lib | zstd -q -o "$d/pkg-$1.tar.zst")
  echo '{"conda_pkg_format_version": 2}' > "$d/metadata.json"
  (cd "$d" && zip -q "$t/$1.conda" metadata.json "info-$1.tar.zst" "pkg-$1.tar.zst")
}

mkpkg clean "env: {}" "hello"
mkpkg jwt-in-info "BEARER_TOKEN: $FAKE_JWT" "hello"
mkpkg jwt-in-pkg "env: {}" "$FAKE_JWT"
mkpkg secret-in-info "BEARER_TOKEN: $FAKE_SECRET" "hello"
mkpkg secret-in-pkg "env: {}" "x${FAKE_SECRET}x"
mkdir -p "$t/bad"; printf 'not a zip' > "$t/bad/broken.conda"
mkdir -p "$t/empty-dir" "$t/mixed"; cp "$t/clean.conda" "$t/jwt-in-pkg.conda" "$t/mixed/"

fails=0
# expect STATUS DESCRIPTION [env...] -- ARGS...
expect() {
  local want=$1 desc=$2; shift 2
  local envs=()
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  local out rc=0
  out=$(env "${envs[@]+"${envs[@]}"}" bash "$here/scan.sh" "$@" 2>&1) || rc=$?
  local got=pass; [ "$rc" -eq 0 ] || got=fail
  if [ "$got" != "$want" ]; then
    echo "FAIL: $desc (wanted $want, got $got)"; echo "$out" | sed 's/^/    /'; fails=$((fails+1)); return
  fi
  if printf '%s' "$out" | grep -qF -e "$FAKE_JWT" -e "$FAKE_SECRET"; then
    echo "FAIL: $desc printed a matched value"; fails=$((fails+1)); return
  fi
  echo "ok:   $desc"
}

expect pass "clean package" -- "$t/clean.conda"
expect fail "JWT in info/ fails" -- "$t/jwt-in-info.conda"
expect fail "JWT in the payload fails" -- "$t/jwt-in-pkg.conda"
expect pass "literal secret not checked without SCAN_FORBIDDEN" -- "$t/secret-in-info.conda"
expect fail "literal secret in info/ fails" "SCAN_FORBIDDEN=$FAKE_SECRET" -- "$t/secret-in-info.conda"
expect fail "literal secret in the payload fails" "SCAN_FORBIDDEN=$FAKE_SECRET" -- "$t/secret-in-pkg.conda"
expect pass "allow-listed JWT fixture passes" "SCAN_ALLOW_JWT=lib/*.txt" -- "$t/jwt-in-pkg.conda"
expect fail "allow-list never exempts a literal secret" "SCAN_FORBIDDEN=$FAKE_SECRET" "SCAN_ALLOW_JWT=lib/*" -- "$t/secret-in-pkg.conda"
expect fail "one bad package in a directory fails the scan" -- "$t/mixed"
expect fail "unreadable package fails" -- "$t/bad/broken.conda"
expect fail "no packages found fails" -- "$t/empty-dir"
expect fail "missing path fails" -- "$t/does-not-exist"

out=$(bash "$here/scan.sh" "$t/jwt-in-info.conda" 2>&1 || true)
if printf '%s' "$out" | grep -q 'jwt-in-info.conda: token found in info/tests.yaml'; then
  echo "ok:   log names the file"
else
  echo "FAIL: log does not name the file"; echo "$out" | sed 's/^/    /'; fails=$((fails+1))
fi

[ "$fails" -eq 0 ] && echo "all scan-packages tests passed" || { echo "$fails test(s) failed"; exit 1; }

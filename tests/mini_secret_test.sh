#!/usr/bin/env bash
# mini_secret_test.sh - pins mini_secret: one valid password, reused, in a
# 0600 file, and safe to call as a plain statement under `set -euo pipefail`.
#
# What it pins:
#   A) the first call exits 0, prints exactly 32 alphanumeric characters and
#      writes exactly those characters (plus the terminating newline) to
#      $MINI_HOME/secret, mode 0600;
#   B) a second call returns those bytes unchanged (a password is generated
#      once so a bookmarked login survives restarts);
#   C) every call is made as a SIMPLE COMMAND with stdout redirected to a file,
#      never inside $(), because that is how bin/mini:595 prints it. Under
#      strict mode the generator pipeline's SIGPIPE is visible there. A fresh
#      Bash process keeps parent status capture from suppressing errexit.
#   D) when generation fails (tr stubbed to emit nothing) the call exits
#      non-zero, names the failure on stderr and leaves no secret file.
#
# The credential is never printed: assertions report lengths, modes and
# byte-for-byte comparisons only. Offline by construction: no network, no
# ollama, no opencode, no framework. PATH stubs replace the generators.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MINI_BIN="${REPO_ROOT}/bin/mini"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok   %s\n' "$*"; }

[ -f "$MINI_BIN" ] || fail "no ${MINI_BIN}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# export MINI_HOME before sourcing bin/mini: the file reads it at load time.
# The BASH_SOURCE dispatch guard keeps sourcing from running the CLI.
MINI_HOME="${TMP}/mini"
export MINI_HOME
mkdir -p "$MINI_HOME"

# shellcheck source=bin/mini
source "$MINI_BIN"

# wc/stats output is trimmed of surrounding whitespace the way the other
# tests trim a byte count.
T=$(wc -c < "$MINI_BIN"); T=${T//[$'\n\r']/}
[ "$T" -gt 0 ] || fail 'the trimmed T helper did not count bytes'
unset T

secret_file="${MINI_HOME}/secret"
first="${TMP}/first.out"
second="${TMP}/second.out"

# Each invocation runs unguarded in a fresh strict shell. The parent may capture
# its status without suppressing errexit inside mini_secret.
run_secret() {
  bash -euo pipefail -c 'source "$1"; mini_secret' _ "$MINI_BIN"
}

# A) the simple-command call: its rc is the function's rc.
rc=0
run_secret > "$first" 2> "${TMP}/first.err" || rc=$?
if [ "$rc" -ne 0 ]; then
  fail "a simple-command call exited ${rc}: $(cat "${TMP}/first.err")"
fi

T=$(LC_ALL=C tr -dc 'A-Za-z0-9' < "$first" | wc -c); T=${T//[$'\n\r']/}
if [ "$T" -ne 32 ]; then
  fail "the password has ${T} alphanumeric characters; expected exactly 32 (exit ${rc})"
fi
T=$(wc -l < "$first"); T=${T//[$'\n\r']/}
if [ "$T" -ne 1 ]; then
  fail "stdout has ${T} lines; expected exactly one (password plus newline)"
fi
T=$(LC_ALL=C awk '{ print length($0) }' "$first"); T=${T//[$'\n\r']/}
if [ "$T" -ne 32 ]; then
  fail "the stdout line has ${T} characters; expected exactly 32"
fi
if ! LC_ALL=C grep -Eq '^[A-Za-z0-9]+$' "$first"; then
  fail 'the password is not a single line of alphanumerics'
fi
if [ ! -f "$secret_file" ]; then
  fail "the call wrote no ${secret_file}"
fi
T=$(stat -c %a "$secret_file"); T=${T//[$'\n\r']/}
if [ "$T" != 600 ]; then
  fail "the secret file mode is ${T}, expected 600"
fi
T=$(LC_ALL=C tr -dc 'A-Za-z0-9' < "$secret_file" | wc -c); T=${T//[$'\n\r']/}
if [ "$T" -ne 32 ]; then
  fail "the secret file holds ${T} alphanumeric characters; expected 32"
fi
T=$(wc -l < "$secret_file"); T=${T//[$'\n\r']/}
if [ "$T" -ne 1 ]; then
  fail "the secret file has ${T} lines; expected one (password plus newline)"
fi
T=$(LC_ALL=C awk '{ print length($0) }' "$secret_file"); T=${T//[$'\n\r']/}
if [ "$T" -ne 32 ]; then
  fail "the secret file line has ${T} characters; expected 32"
fi
if ! cmp -s "$first" "$secret_file"; then
  fail 'stdout and $MINI_HOME/secret differ'
fi
pass 'a simple-command call returns 0 and writes exactly 32 alphanumerics to a 0600 secret file'

# B) the second call reuses the same password, byte for byte.
rc=0
run_secret > "$second" 2> "${TMP}/second.err" || rc=$?
if [ "$rc" -ne 0 ]; then
  fail "the second call exited ${rc}: $(cat "${TMP}/second.err")"
fi
if ! cmp -s "$first" "$second"; then
  fail 'the second call returned a different password'
fi
pass 'a second call returns the identical password'

# D) generation failure: tr exits 0 but emits nothing, so the password is
# empty. mini must refuse explicitly and never publish an empty or short
# secret file. A PATH-stubbed tr replaces the /dev/urandom filter; the read
# still succeeds, so the emptiness check is the only guard that can fire.
# The stub is removed from PATH before the reuse and error checks above, so
# no other case sees it.
gen_bin="${TMP}/gen-bin"
mkdir -p "$gen_bin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "${gen_bin}/tr"
chmod 0755 "${gen_bin}/tr"

fail_home="${TMP}/fail-mini"
mkdir -p "$fail_home"
bad_out="${TMP}/bad.out"
bad_err="${TMP}/bad.err"
rc=0
MINI_HOME="$fail_home" PATH="${gen_bin}:${PATH}" run_secret > "$bad_out" 2> "$bad_err" || rc=$?
if [ "$rc" -eq 0 ]; then
  fail 'generation failure exited 0'
fi
if ! grep -qi 'could not generate' "$bad_err"; then
  fail "generation failure printed no explicit error: $(cat "$bad_err")"
fi
if [ -e "${fail_home}/secret" ]; then
  fail 'generation failure left a secret file behind'
fi
if [ -s "$bad_out" ]; then
  fail 'generation failure printed a password'
fi
pass 'generation failure exits non-zero, names the error and writes no secret file'

# A producer can fail after emitting enough valid output. Exercise both the
# urandom reader and the openssl fallback, under strict and conditional calls.
for generator in head openssl tr; do
  for mode in strict conditional; do
    rm -f "${gen_bin}/head" "${gen_bin}/openssl" "${gen_bin}/tr"
    printf '%s\n' '#!/usr/bin/env bash' 'printf 12345678901234567890123456789012' 'exit 1' > "${gen_bin}/${generator}"
    chmod 0755 "${gen_bin}/${generator}"
    fail_home="${TMP}/fail-${generator}-${mode}"
    rc=0
    MINI_HOME="$fail_home" PATH="${gen_bin}:${PATH}" bash -euo pipefail -c '
      source "$1"
      if [ "$2" = openssl ]; then
        function [ { if [[ "$*" == "-r /dev/urandom ]" ]]; then return 1; fi; builtin [ "$@"; }
      fi
      if [ "$3" = conditional ]; then
        mini_secret || exit $?
      else
        mini_secret
      fi
    ' _ "$MINI_BIN" "$generator" "$mode" > "$bad_out" 2> "$bad_err" || rc=$?
    [ "$rc" -ne 0 ] || fail "$generator $mode accepted output from a failed generator"
    grep -qi 'could not generate a password' "$bad_err" || fail "$generator $mode omitted the diagnostic"
    [ ! -e "${fail_home}/secret" ] || fail "$generator $mode wrote a secret file"
    [ ! -s "$bad_out" ] || fail "$generator $mode printed a password"
  done
done
pass 'failed generators with partial output are rejected in strict and conditional calls'

printf 'PASS: mini_secret\n'

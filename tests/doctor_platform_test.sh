#!/usr/bin/env bash
# doctor_platform_test.sh — pins where doctor's fix commands come from.
#
# The rule: distro-specific package commands belong in platforms/<id>.sh, never
# in lib/. lib/doctor.sh prints what a platform helper returns; it must not
# contain an apt/apt-get literal of its own. Moving the three fix lines (no
# sudo, missing dependency, missing python3) behind those helpers must not make
# them less actionable: each still prints the exact command a user can run,
# with the 'as root:' prefix and the group grant intact.
#
# Offline by construction: no network, no credentials, no model service. The
# doctor cases stub every probe and source the real platform module, so the
# printed fix lines are the real ones on any host.
#
#   bash tests/doctor_platform_test.sh

set -uo pipefail

REPO_ROOT="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MINI_BIN="${REPO_ROOT}/bin/mini"
DOCTOR="${REPO_ROOT}/lib/doctor.sh"
DEBIAN="${REPO_ROOT}/platforms/debian.sh"

PASS=0
FAIL=0

ok()  { printf '  ok    %s\n' "$1"; PASS=$(( PASS + 1 )); }
bad() { printf '  FAIL  %s\n' "$1"; FAIL=$(( FAIL + 1 )); }

expect() { # expect <description> <expected> <actual>
  if [ "$2" = "$3" ]; then
    ok "$1"
  else
    bad "$1 — expected [$2], got [$3]"
  fi
}

contains() { # contains <description> <needle> <haystack>
  case "$3" in
    *"$2"*) ok "$1" ;;
    *)      bad "$1 — missing [$2]" ;;
  esac
}

lacks() { # lacks <description> <needle> <haystack>
  case "$3" in
    *"$2"*) bad "$1 — unexpectedly found [$2]" ;;
    *)      ok "$1" ;;
  esac
}

put() { printf '%s\n' "$1"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/mini-doctor-platform-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
cat > "$TMP/bin/python3" <<'STUB'
#!/usr/bin/env bash
printf 'called\n' >> "$PYTHON_CALLS"
exit 1
STUB
chmod +x "$TMP/bin/python3"
export PYTHON_CALLS="$TMP/python-calls"
export PATH="$TMP/bin:$PATH"

# ------------------------------------------------------- ownership rule ----

printf 'package commands live in the platform module\n'

# Word-boundary grep: 'apt' and 'apt-get' anywhere in lib/doctor.sh is the bug,
# in a fix string, a comment or a variable name. Exclude a literal 'apt' in
# other words by matching a word boundary on both sides.
if grep -nE '(^|[^[:alnum:]_])apt(-get)?([^[:alnum:]_]|$)' "$DOCTOR" > "${TMP}/apt-hits"; then
  bad "lib/doctor.sh mentions a package manager — distro logic belongs in platforms/: $(cat "${TMP}/apt-hits")"
else
  ok "lib/doctor.sh contains no apt/apt-get literal"
fi

# The mirror side: remediation must have MOVED, not vanished. The platform
# module still owns actionable apt install commands, and installs by name.
contains "platform_install_cmd_for still installs a package by name" \
  'sudo apt install -y %s' "$(cat "$DEBIAN")"
contains "platform_sudo_fix_cmd is defined by the platform module" \
  'platform_sudo_fix_cmd()' "$(cat "$DEBIAN")"

# ------------------------------------------------------------- helpers ----

printf 'platform helper output\n'

helpers_out="$(
  (
    # Only common.sh is needed: the helpers use id -un and printf.
    # shellcheck disable=SC1090
    . "${REPO_ROOT}/lib/common.sh"
    # shellcheck disable=SC1091
    . "$DEBIAN"
    id() { [ "$1" = '-un' ] && printf 'test-login\n'; }
    put "$(platform_install_cmd_for curl)"
    put "$(platform_install_cmd_for python3)"
    put "$(platform_install_cmd_for ss)"
    put "$(platform_sudo_fix_cmd)"
  ) 2>&1
)"

helper_dep="$(put "$helpers_out" | sed -n '1p')"
helper_py="$(put "$helpers_out" | sed -n '2p')"
helper_ss="$(put "$helpers_out" | sed -n '3p')"
helper_sudo="$(put "$helpers_out" | sed -n '4p')"

expect "dependency fix installs the named package" \
  'sudo apt install -y curl' "$helper_dep"
expect "python3 fix installs python3" \
  'sudo apt install -y python3' "$helper_py"
expect "ss fix is unchanged (byte for byte)" \
  'sudo apt install -y iproute2' "$helper_ss"
expect "no-sudo fix installs sudo and grants access to the current user" \
  'apt-get install -y sudo && usermod -aG sudo test-login' "$helper_sudo"

# ------------------------------------------------------- doctor fix lines ----

# Run doctor against a stubbed host whose only problems are the three fix
# lines under test. Every unrelated probe is neutralised, so a failure or a
# missing fix in those sections is the only thing that can reach the verdict.
# The real platform module is sourced by doctor_run, so these are the exact
# commands a Debian user would see.
doctor_case() { # <sudo-mode> -> doctor output
  local mode="$1"
  local home="${TMP}/home-${mode}"
  mkdir -p "$home/memories"
  cat > "$home/config" <<'CFG'
MINI_PROVIDER=local
MINI_BASE_MODEL=stub-model:1b
MINI_MODEL=stub-model:1b
MINI_CTX=
CFG
  (
    export MINI_HOME="$home"
    export NO_COLOR=1
    # shellcheck disable=SC1090
    . "$MINI_BIN"
    id() { [ "$1" = '-un' ] && printf 'test-login\n'; }

    detect_all() {
      OS_ID='debian'; OS_LIKE='debian'; OS_NAME='Debian GNU/Linux 12'; OS_VERSION='12'
      OS_PLATFORM='debian'
      INIT_SYSTEM='systemd'; INIT_PID1='systemd'
      SUDO_MODE="$mode"
      CPU_CORES=4; RAM_MB=16384; DISK_FREE_GB=100
      GPU_VENDOR='nvidia'; GPU_NAME='stub-gpu'; VRAM_MB=8192
      BUDGET_MB=8192; ACCEL='gpu'
    }
    # All dependencies and host tools are missing, so each fix line prints.
    has() { return 1; }
    ollama() { printf 'ollama version is 0.0.0\n'; }
    ollama_up() { return 0; }
    ollama_version() { printf '0.0.0\n'; }
    ollama_listen_binds() { printf '127.0.0.1:11434\n'; }
    ollama_addr_is_loopback() { return 0; }
    ollama_has_model() { return 0; }
    models_recommend() { printf 'stub-model:1b\n'; }
    doctor_opencode_section() { :; }
    doctor_tools_section() { :; }
    cfg_get() {
      case "$1" in
        MINI_PROVIDER) printf 'local\n' ;;
        MINI_BASE_MODEL|MINI_MODEL) printf 'stub-model:1b\n' ;;
        MINI_CTX) printf '\n' ;;
        *) printf '\n' ;;
      esac
    }

    doctor_run
  ) 2>&1
}

section() { # <doctor output> <step title> -> that step's lines
  printf '%s\n' "$1" | awk -v t="$2" '$0 == t { f=1; next } f && $0 ~ /^[A-Za-z]/ { exit } f'
}

printf 'doctor fix lines when no sudo exists\n'
nosudo_out="$(doctor_case none)"
nosudo_section="$(section "$nosudo_out" 'Privileges')"
contains "no sudo -> fix is printed" 'fix:' "$nosudo_section"
expect "no sudo -> exact root fix targets the current user" \
  '      fix: as root: apt-get install -y sudo && usermod -aG sudo test-login' \
  "$(printf '%s\n' "$nosudo_section" | grep 'fix:')"
lacks "no sudo -> no bare sudo that would hang on a tty" \
  'fix: sudo ' "$nosudo_section"

printf 'doctor fix lines when dependencies are missing\n'
deps_out="$(doctor_case nopasswd)"
deps_section="$(section "$deps_out" 'Dependencies')"
expect "missing dependencies (curl/awk/sed/grep) + python3 -> five fix lines" '5' \
  "$(put "$deps_section" | grep -c 'fix:')"
expect "curl fix is actionable" \
  '      fix: sudo apt install -y curl' \
  "$(printf '%s\n' "$deps_section" | grep -m1 'fix:.*curl')"
expect "awk fix is actionable" \
  '      fix: sudo apt install -y awk' \
  "$(printf '%s\n' "$deps_section" | grep -m1 'fix:.*awk')"
expect "sed fix is actionable" \
  '      fix: sudo apt install -y sed' \
  "$(printf '%s\n' "$deps_section" | grep -m1 'fix:.*sed')"
expect "grep fix is actionable" \
  '      fix: sudo apt install -y grep' \
  "$(printf '%s\n' "$deps_section" | grep -m1 'fix:.*grep')"
contains "python3 fix is actionable" \
  'fix: sudo apt install -y python3' "$deps_section"
if [ -e "$PYTHON_CALLS" ]; then
  bad "doctor invoked Python while generating fixes"
else
  ok "doctor generates fixes without invoking Python"
fi

# The check set is unchanged: the three affected lines still exist in doctor,
# and each branch still prints exactly one fix.
expect "Privileges/no-sudo prints exactly one fix" '1' \
  "$(printf '%s\n' "$nosudo_section" | grep -c 'fix:')"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

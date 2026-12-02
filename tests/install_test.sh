#!/usr/bin/env bash
# install.sh 的测试：在临时 HOME 里跑真实的 install.sh，不碰真实目录。
# 用法：bash tests/install_test.sh [测试名前缀…]
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
if [ ! -f "$HERE/../install.sh" ]; then
  echo "FAIL: 找不到 install.sh"
  exit 1
fi
SCRIPT="$HERE/../install.sh"

TMP=$(mktemp -d)
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
TMP=$(cd "$TMP" && pwd -P)

HOME=""
OUT=""
RC=0
N=0
PASSED=0
FAILED=0

pass() { PASSED=$((PASSED + 1)); echo "  ok: $*"; }
fail() { FAILED=$((FAILED + 1)); echo "  FAIL: $*"; }
skip() { echo "  skip: $*"; }

new_home() { N=$((N + 1)); HOME="$TMP/h$N"; mkdir -p "$HOME"; }

mk_repo() {  # mk_repo <目录>：假 repo，含 install.sh、skill alpha 和 beta、非 skill 的 notes/ 和 NOTES.md
  mkdir -p "$1/alpha" "$1/beta" "$1/notes"
  cp "$SCRIPT" "$1/install.sh"
  echo "# alpha" > "$1/alpha/SKILL.md"
  echo "alpha" > "$1/alpha/alpha.txt"
  echo "# beta" > "$1/beta/SKILL.md"
  echo "not a skill" > "$1/notes/readme.md"
  echo "not a skill" > "$1/NOTES.md"
}

mk_agent() {  # mk_agent <相对路径>，如 .claude/skills；打印该目录
  mkdir -p "$HOME/$1"
  echo "$HOME/$1"
}

run() {  # run <repo> <install.sh 的参数…> → 结果放在 OUT 和 RC
  local repo=$1
  shift
  OUT=$(HOME="$HOME" bash "$repo/install.sh" "$@" 2>&1)
  RC=$?
}

assert_link() {  # assert_link <路径> <应指向的目录> <标签>
  if [ -L "$1" ] && [ -e "$1" ] && [ "$1" -ef "$2" ]; then
    pass "$3"
  else
    fail "$3：$1 不是指向 $2 的软链接"
  fi
}

assert_backup_has() {  # assert_backup_has <label/名字> <文件名> <标签>
  local found
  found=$(ls -d "$HOME"/.skills-backup/*/"$1" 2>/dev/null | head -n 1)
  if [ -n "$found" ] && [ -e "$found/$2" ]; then
    pass "$3"
  else
    fail "$3：备份里找不到 $1/$2"
  fi
}

# ---------------------------------------------------------------- tests

t01_discovers_only_skill_dirs() {
  new_home
  mk_agent .claude/skills >/dev/null
  REPO="$TMP/repo"
  mk_repo "$REPO"
  run "$REPO" --list claude
  [ "$RC" = 0 ] || fail "t01 退出码应为 0，实际 $RC"
  echo "$OUT" | grep -q "alpha" && echo "$OUT" | grep -q "beta" || fail "t01 没列出 alpha / beta"
  echo "$OUT" | grep -q "notes" && fail "t01 列出了非 skill 的 notes"
  echo "$OUT" | grep -q "NOTES.md" && fail "t01 列出了非 skill 的 NOTES.md"
  echo "$OUT" | grep -Eq '^[[:space:]]+alpha[[:space:]]+none' && echo "$OUT" | grep -Eq '^[[:space:]]+beta[[:space:]]+none' \
    || fail "t01 没装过的 skill 状态应为 none"
  [ -z "$(ls -A "$HOME/.claude/skills")" ] || fail "t01 --list 不该改动目标目录"
}

# ---------------------------------------------------------------- runner

TESTS="
t01_discovers_only_skill_dirs
"

selected() {  # selected <测试名> <前缀…>
  local t=$1
  shift
  [ $# = 0 ] && return 0
  local p
  for p in "$@"; do
    case "$t" in "$p"*) return 0 ;; esac
  done
  return 1
}

for t in $TESTS; do
  selected "$t" "$@" || continue
  echo "== $t"
  HOME=""; OUT=""; RC=0
  "$t"
done
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" = 0 ]

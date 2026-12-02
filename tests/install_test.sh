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
if [ ! -x "$SCRIPT" ]; then
  echo "FAIL: install.sh 没有可执行权限（README 里的 ./install.sh 会 Permission denied）"
  exit 1
fi

TMP=$(mktemp -d)
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
TMP=$(cd "$TMP" && pwd -P)

HOME=""
OUT=""
RC=0
N=0
RUN=0
PASSED=0
FAILED=0
FAILED_TESTS=0
TF=0

pass() { PASSED=$((PASSED + 1)); echo "  ok: $*"; }
fail() { FAILED=$((FAILED + 1)); TF=$((TF + 1)); echo "  FAIL: $*"; }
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

CWD=""  # run 的工作目录；每个测试开始时重设为 $TMP/cwd，免得测试往真实 repo 里写东西
run() {  # run <repo> <install.sh 的参数…> → 结果放在 OUT 和 RC
  local repo=$1
  shift
  mkdir -p "$CWD"
  # protocol.file.allow=always：测试里的 submodule 用本地路径当远端，git 只认命令行或环境里给的这项
  OUT=$(cd "$CWD" && HOME="$HOME" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always \
    bash "$repo/install.sh" "$@" 2>&1)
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

GIT_T() { git -c user.name=t -c user.email=t@example.com "$@"; }  # 测试里的 git：带上提交身份

mk_upstream() {  # mk_upstream <目录>：一个 skill 仓库，两个提交，alpha.txt 依次是 v1、v2；打印 v1 的提交号
  local v1
  mkdir -p "$1"
  GIT_T init -q -b main "$1"
  echo "# alpha" > "$1/SKILL.md"
  echo v1 > "$1/alpha.txt"
  GIT_T -C "$1" add SKILL.md alpha.txt
  GIT_T -C "$1" commit -q -m v1
  v1=$(GIT_T -C "$1" rev-parse HEAD)
  echo v2 > "$1/alpha.txt"
  GIT_T -C "$1" add alpha.txt
  GIT_T -C "$1" commit -q -m v2
  printf '%s\n' "$v1"
}

mk_submodule_repo() {  # mk_submodule_repo <目录> <上游路径> <停在的提交号>：假 repo，唯一的 skill alpha 是指向上游的 submodule
  mkdir -p "$1"
  GIT_T init -q -b main "$1"
  cp "$SCRIPT" "$1/install.sh"
  GIT_T -C "$1" add install.sh
  GIT_T -C "$1" commit -q -m init
  GIT_T -C "$1" -c protocol.file.allow=always submodule add -q "$2" alpha >/dev/null 2>&1
  GIT_T -C "$1/alpha" checkout -q "$3"
  GIT_T -C "$1" add alpha
  GIT_T -C "$1" commit -q -m "pin alpha"
}

break_submodule() {  # break_submodule <repo 目录>：让 submodule alpha 既没有工作区也没有本地对象，远端指向不存在的路径
  rm -rf "$1/alpha" "$1/.git/modules/alpha"
  GIT_T -C "$1" config -f .gitmodules submodule.alpha.url "$TMP/no-such-repo"
  GIT_T -C "$1" config submodule.alpha.url "$TMP/no-such-repo"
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

t02_installs_symlinks() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t02 退出码应为 0，实际 $RC"
  assert_link "$S/alpha" "$REPO/alpha" "t02 alpha 是指向 repo 的软链接"
  assert_link "$S/beta" "$REPO/beta" "t02 beta 是指向 repo 的软链接"
  [ ! -e "$S/notes" ] && [ ! -e "$S/NOTES.md" ] || fail "t02 非 skill 的东西不该被装"
}

t03_idempotent() {
  new_home
  mk_agent .claude/skills >/dev/null
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t03 第一次退出码应为 0，实际 $RC"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t03 第二次退出码应为 0，实际 $RC"
  [ ! -e "$HOME/.skills-backup" ] || fail "t03 重复运行不该产生备份"
  echo "$OUT" | grep -q "跳过" || fail "t03 第二次运行应提示跳过"
}

t04_backs_up_existing_dir() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  mkdir -p "$S/alpha"; echo old > "$S/alpha/old.txt"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t04 退出码应为 0，实际 $RC"
  assert_link "$S/alpha" "$REPO/alpha" "t04 alpha 被替换成软链接"
  assert_backup_has "claude/alpha" "old.txt" "t04 原目录被备份"
}

t05_backs_up_existing_file() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  echo x > "$S/beta"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t05 退出码应为 0，实际 $RC"
  assert_link "$S/beta" "$REPO/beta" "t05 普通文件被替换成软链接"
  f=$(ls -d "$HOME"/.skills-backup/*/claude/beta 2>/dev/null | head -n 1)
  [ -n "$f" ] && [ -f "$f" ] && [ "$(cat "$f")" = "x" ] || fail "t05 备份里应有内容为 x 的普通文件"
}

t06_replaces_foreign_link() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  mkdir -p "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$S/alpha"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t06 退出码应为 0，实际 $RC"
  assert_link "$S/alpha" "$REPO/alpha" "t06 指错位置的软链接被替换"
  echo "$OUT" | grep -q "elsewhere" || fail "t06 应说明原来的指向"
}

t07_replaces_dangling_link() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  ln -s "$TMP/missing-target" "$S/alpha"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t07 退出码应为 0，实际 $RC"
  assert_link "$S/alpha" "$REPO/alpha" "t07 悬空软链接被替换"
}

t08_dry_run_changes_nothing() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  mkdir -p "$S/alpha"; echo old > "$S/alpha/old.txt"
  run "$REPO" --dry-run claude
  [ "$RC" = 0 ] || fail "t08 退出码应为 0，实际 $RC"
  [ ! -L "$S/alpha" ] && [ -f "$S/alpha/old.txt" ] || fail "t08 dry-run 不该动已有的真目录"
  [ ! -e "$S/beta" ] && [ ! -L "$S/beta" ] || fail "t08 dry-run 不该建软链接"
  [ ! -e "$HOME/.skills-backup" ] || fail "t08 dry-run 不该产生备份"
  echo "$OUT" | grep -q "备份" || fail "t08 dry-run 应说明会备份"
}

t09_path_creates_dir() {
  new_home
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" --path "$HOME/.newagent/skills"
  [ "$RC" = 0 ] || fail "t09 退出码应为 0，实际 $RC"
  assert_link "$HOME/.newagent/skills/alpha" "$REPO/alpha" "t09 --path 不存在的目录会被创建并装上"
}

t10_unknown_agent() {
  new_home
  mk_agent .claude/skills >/dev/null
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" nope
  [ "$RC" = 1 ] || fail "t10 退出码应为 1，实际 $RC"
  echo "$OUT" | grep -q "nope" || fail "t10 应说明不认识 nope"
  [ -z "$(ls -A "$HOME/.claude/skills")" ] && [ ! -e "$HOME/.skills-backup" ] || fail "t10 不该有改动"
}

t11_unknown_skill_filter() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" --skill gamma claude
  [ "$RC" = 1 ] || fail "t11 退出码应为 1，实际 $RC"
  echo "$OUT" | grep -q "gamma" || fail "t11 应说明没有 gamma"
  [ -z "$(ls -A "$S")" ] || fail "t11 不该装任何东西"
}

t12_skill_filter() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" --skill alpha claude
  [ "$RC" = 0 ] || fail "t12 退出码应为 0，实际 $RC"
  assert_link "$S/alpha" "$REPO/alpha" "t12 只装点名的 skill"
  [ ! -e "$S/beta" ] && [ ! -L "$S/beta" ] || fail "t12 没点名的 beta 不该装"
}

t13_repo_path_with_spaces() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/My Repo"; mk_repo "$REPO"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t13 退出码应为 0，实际 $RC"
  assert_link "$S/alpha" "$REPO/alpha" "t13 repo 路径带空格也能装"
  [ "$(readlink "$S/alpha")" = "$REPO/alpha" ] || fail "t13 软链接目标应逐字等于 repo 里的目录"
}

t14_unwritable_target() {
  if [ "$(id -u)" = 0 ]; then skip "t14（root 下目录权限不生效）"; return; fi
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  chmod 500 "$S"
  run "$REPO" claude
  chmod 700 "$S"
  [ "$RC" = 2 ] || fail "t14 退出码应为 2，实际 $RC"
  [ -z "$(ls -A "$S")" ] || fail "t14 不该留下半成品"
  echo "$OUT" | grep -q "失败" || fail "t14 应说明失败原因"
}

t15_all_detected_only() {
  new_home
  A=$(mk_agent .claude/skills)
  C=$(mk_agent .codex/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" --all
  [ "$RC" = 0 ] || fail "t15 退出码应为 0，实际 $RC"
  assert_link "$A/alpha" "$REPO/alpha" "t15 --all 装到检测到的 claude"
  assert_link "$C/alpha" "$REPO/alpha" "t15 --all 装到检测到的 codex"
  [ ! -e "$HOME/.cursor" ] || fail "t15 --all 不该给没装的 agent 建目录"
}

t18_list_states() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  rm "$S/alpha" "$S/beta"
  mkdir -p "$S/alpha" "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$S/beta"
  mkdir -p "$REPO/gamma"; echo "# gamma" > "$REPO/gamma/SKILL.md"
  run "$REPO" --list claude
  [ "$RC" = 0 ] || fail "t18 退出码应为 0，实际 $RC"
  echo "$OUT" | grep -Eq '^[[:space:]]+alpha[[:space:]]+real' || fail "t18 alpha 应显示 real"
  echo "$OUT" | grep -Eq '^[[:space:]]+beta[[:space:]]+foreign-link' || fail "t18 beta 应显示 foreign-link"
  echo "$OUT" | grep -Eq '^[[:space:]]+gamma[[:space:]]+none' || fail "t18 gamma 应显示 none"
  echo "$OUT" | grep -q -- "$S" || fail "t18 应打印 skills 目录"
  [ -L "$S/beta" ] || fail "t18 --list 不该改动目标"
}

t19_non_tty_no_targets() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" </dev/null
  [ "$RC" = 1 ] || fail "t19 退出码应为 1，实际 $RC"
  echo "$OUT" | grep -q -- "--all" && echo "$OUT" | grep -q -- "--path" || fail "t19 应提示用 agent 名、--all 或 --path"
  [ -z "$(ls -A "$S")" ] || fail "t19 不该有改动"
}

t20_submodule_default_latest() {
  new_home
  S=$(mk_agent .claude/skills)
  UP="$TMP/up-t20"; V1=$(mk_upstream "$UP")
  REPO="$TMP/super-t20"; mk_submodule_repo "$REPO" "$UP" "$V1"
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t20 退出码应为 0，实际 $RC"
  [ "$(cat "$S/alpha/alpha.txt" 2>/dev/null)" = "v2" ] || fail "t20 默认应装上游最新版本（v2）"
  echo "$OUT" | grep -q "最新" || fail "t20 应提示上游有新版本"
}

t21_submodule_pinned() {
  new_home
  S=$(mk_agent .claude/skills)
  UP="$TMP/up-t21"; V1=$(mk_upstream "$UP")
  REPO="$TMP/super-t21"; mk_submodule_repo "$REPO" "$UP" "$V1"
  run "$REPO" claude
  run "$REPO" --pinned claude
  [ "$RC" = 0 ] || fail "t21 退出码应为 0，实际 $RC"
  [ "$(cat "$S/alpha/alpha.txt" 2>/dev/null)" = "v1" ] || fail "t21 --pinned 应用 repo 记录的版本（v1）"
  echo "$OUT" | grep -q "最新" && fail "t21 --pinned 不该提示最新"
  [ -L "$S/alpha" ] || fail "t21 --pinned 之后软链接应仍在"
}

t22_submodule_unavailable() {
  new_home
  S=$(mk_agent .claude/skills)
  UP="$TMP/up-t22"; V1=$(mk_upstream "$UP")
  REPO="$TMP/super-t22"; mk_submodule_repo "$REPO" "$UP" "$V1"
  break_submodule "$REPO"
  run "$REPO" claude
  [ "$RC" = 2 ] || fail "t22 退出码应为 2，实际 $RC"
  echo "$OUT" | grep -q "alpha" && echo "$OUT" | grep -q "缺失" || fail "t22 应列出缺失的 skill（alpha）"
  [ -z "$(ls -A "$S")" ] || fail "t22 缺 skill 时不该装任何东西"
}

t23_remove_keeps_indirect_link() {
  new_home
  S=$(mk_agent .claude/skills)
  S2=$(mk_agent .trae/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  ln -s "$S/alpha" "$S2/alpha"   # 不是本脚本建的：经另一个软链接间接指到 repo
  run "$REPO" --remove trae
  [ "$RC" = 0 ] || fail "t23 退出码应为 0，实际 $RC"
  [ -L "$S2/alpha" ] || fail "t23 不是本脚本建的、只是间接指到 repo 的软链接，--remove 不该删"
}

t24_remove_keeps_real_dir_named_like_skill() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  rm "$S/beta"
  mkdir -p "$S/beta"; echo mine > "$S/beta/mine.txt"
  run "$REPO" --remove claude
  [ "$RC" = 0 ] || fail "t24 退出码应为 0，实际 $RC"
  [ ! -L "$S/alpha" ] && [ ! -e "$S/alpha" ] || fail "t24 本脚本建的软链接应被删"
  [ -f "$S/beta/mine.txt" ] || fail "t24 和 skill 同名的真目录不该动"
}

t25_backup_location_reported_when_place_fails() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  mkdir -p "$S/alpha"; echo precious > "$S/alpha/precious.txt"
  mkdir -p "$TMP/bin-t25"
  printf '#!/bin/sh\necho "fake ln: boom" >&2\nexit 1\n' > "$TMP/bin-t25/ln"   # 让建软链接这一步失败
  chmod +x "$TMP/bin-t25/ln"
  OUT=$(HOME="$HOME" PATH="$TMP/bin-t25:$PATH" bash "$REPO/install.sh" claude 2>&1); RC=$?
  [ "$RC" = 2 ] || fail "t25 退出码应为 2，实际 $RC"
  assert_backup_has "claude/alpha" "precious.txt" "t25 原目录已在备份里"
  echo "$OUT" | grep -q -- "$HOME/.skills-backup/" || fail "t25 建链接失败时应说明原目录挪到了哪"
}

t26_rejects_bad_option_values() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  CWD="$TMP/cwd-t26"
  run "$REPO" --skill "" claude
  [ "$RC" = 1 ] && [ -z "$(ls -A "$S")" ] || fail "t26 --skill 空值应报错，且什么都不装"
  run "$REPO" --path ""
  [ "$RC" = 1 ] && [ ! -e "$CWD/alpha" ] || fail "t26 --path 空值应报错，不该往当前目录里装"
  run "$REPO" --path --all
  [ "$RC" = 1 ] && [ ! -e "$CWD/--all" ] || fail "t26 --path 后面跟着另一个选项时应报错"
  echo "$OUT" | grep -q "后面要跟一个值" || fail "t26 应说明 --path 后面要跟一个值"
}

t27_missing_submodule_only_blocks_itself() {
  new_home
  S=$(mk_agent .claude/skills)
  UP="$TMP/up-t27"; V1=$(mk_upstream "$UP")
  REPO="$TMP/super-t27"; mk_submodule_repo "$REPO" "$UP" "$V1"
  mkdir -p "$REPO/local"; echo "# local" > "$REPO/local/SKILL.md"
  break_submodule "$REPO"
  run "$REPO" --skill local claude
  [ "$RC" = 0 ] || fail "t27 只点名 local 时不该被别的 submodule 拖累，退出码应为 0，实际 $RC"
  assert_link "$S/local" "$REPO/local" "t27 local 照常装上"
  run "$REPO" --list claude
  [ "$RC" = 0 ] && echo "$OUT" | grep -q "缺失" || fail "t27 --list 遇到缺失的 submodule 应只警告"
  run "$REPO" claude
  [ "$RC" = 2 ] || fail "t27 不点名时装不全，退出码应为 2，实际 $RC"
  assert_link "$S/local" "$REPO/local" "t27 缺一个 submodule 时其余 skill 照常装上"
  echo "$OUT" | grep -q "alpha" && echo "$OUT" | grep -q "缺失" || fail "t27 应说明缺的是哪个"
}

t28_submodule_fallback_to_recorded() {
  new_home
  S=$(mk_agent .claude/skills)
  UP="$TMP/up-t28"; V1=$(mk_upstream "$UP")
  REPO="$TMP/super-t28"; mk_submodule_repo "$REPO" "$UP" "$V1"
  GIT_T -C "$REPO/.git/modules/alpha" remote set-url origin "$TMP/no-such-repo"   # 先改远端（工作区还在时才能进这个 git 目录）
  GIT_T -C "$REPO" config -f .gitmodules submodule.alpha.url "$TMP/no-such-repo"
  GIT_T -C "$REPO" config submodule.alpha.url "$TMP/no-such-repo"
  rm -rf "$REPO/alpha"   # 工作区没了，本地对象还在
  run "$REPO" claude
  [ "$RC" = 0 ] || fail "t28 联网更新失败后应退回记录的版本，退出码应为 0，实际 $RC"
  [ "$(cat "$S/alpha/alpha.txt" 2>/dev/null)" = "v1" ] || fail "t28 应用 repo 记录的版本（v1）"
  echo "$OUT" | grep -q "联网更新 submodule 失败" || fail "t28 应提示联网更新失败"
}

t29_copy_replaces_own_link() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  run "$REPO" --copy claude
  [ "$RC" = 0 ] || fail "t29 退出码应为 0，实际 $RC"
  [ ! -L "$S/alpha" ] && [ -f "$S/alpha/SKILL.md" ] || fail "t29 --copy 应把本脚本建的软链接换成拷贝"
  [ ! -e "$HOME/.skills-backup" ] || fail "t29 换掉软链接不需要备份"
}

t30_dry_run_does_not_touch_submodules() {
  new_home
  S=$(mk_agent .claude/skills)
  UP="$TMP/up-t30"; V1=$(mk_upstream "$UP")
  REPO="$TMP/super-t30"; mk_submodule_repo "$REPO" "$UP" "$V1"
  rm -rf "$REPO/alpha" "$REPO/.git/modules/alpha"
  run "$REPO" --dry-run claude
  [ "$RC" = 0 ] || fail "t30 退出码应为 0，实际 $RC"
  [ ! -e "$REPO/alpha" ] && [ ! -e "$REPO/.git/modules/alpha" ] || fail "t30 dry-run 不该拉取 submodule"
  [ -z "$(ls -A "$S")" ] || fail "t30 dry-run 不该建软链接"
  echo "$OUT" | grep -q "alpha" && echo "$OUT" | grep -q "会拉取" || fail "t30 dry-run 应说明会拉取 submodule"
}

t16_remove() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" claude
  rm "$S/beta"
  mkdir -p "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$S/beta"
  mkdir -p "$S/notes"
  run "$REPO" --remove claude
  [ "$RC" = 0 ] || fail "t16 退出码应为 0，实际 $RC"
  [ ! -e "$S/alpha" ] && [ ! -L "$S/alpha" ] || fail "t16 指向本 repo 的软链接应被删掉"
  [ -L "$S/beta" ] || fail "t16 指向别处的软链接不该动"
  [ -d "$S/notes" ] || fail "t16 真目录不该动"
  [ ! -e "$HOME/.skills-backup" ] || fail "t16 --remove 不该产生备份"
}

t17_copy_mode() {
  new_home
  S=$(mk_agent .claude/skills)
  REPO="$TMP/repo"; mk_repo "$REPO"
  run "$REPO" --copy claude
  [ "$RC" = 0 ] || fail "t17 第一次退出码应为 0，实际 $RC"
  [ ! -L "$S/alpha" ] && [ -f "$S/alpha/SKILL.md" ] && [ "$(cat "$S/alpha/alpha.txt")" = "alpha" ] \
    || fail "t17 --copy 应放下真目录和内容"
  run "$REPO" --copy claude
  [ "$RC" = 0 ] || fail "t17 第二次退出码应为 0，实际 $RC"
  [ ! -L "$S/alpha" ] && [ -f "$S/alpha/SKILL.md" ] || fail "t17 再跑一次仍是真目录"
  assert_backup_has "claude/alpha" "alpha.txt" "t17 旧的拷贝被备份"
}

# ---------------------------------------------------------------- runner

TESTS="
t01_discovers_only_skill_dirs
t02_installs_symlinks
t03_idempotent
t04_backs_up_existing_dir
t05_backs_up_existing_file
t06_replaces_foreign_link
t07_replaces_dangling_link
t08_dry_run_changes_nothing
t09_path_creates_dir
t10_unknown_agent
t11_unknown_skill_filter
t12_skill_filter
t13_repo_path_with_spaces
t14_unwritable_target
t15_all_detected_only
t16_remove
t17_copy_mode
t18_list_states
t19_non_tty_no_targets
t20_submodule_default_latest
t21_submodule_pinned
t22_submodule_unavailable
t23_remove_keeps_indirect_link
t24_remove_keeps_real_dir_named_like_skill
t25_backup_location_reported_when_place_fails
t26_rejects_bad_option_values
t27_missing_submodule_only_blocks_itself
t28_submodule_fallback_to_recorded
t29_copy_replaces_own_link
t30_dry_run_does_not_touch_submodules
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
  RUN=$((RUN + 1))
  echo "== $t"
  HOME=""; OUT=""; RC=0; TF=0
  CWD="$TMP/cwd"
  "$t"
  [ "$TF" = 0 ] || FAILED_TESTS=$((FAILED_TESTS + 1))
done
echo "$RUN tests, $FAILED_TESTS failed"
[ "$FAILED_TESTS" = 0 ]

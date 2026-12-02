#!/usr/bin/env bash
# 把这个 repo 里的 skill 装进各个 agent 的 skills 目录：每个 skill 一个软链接，指向本 repo 里的目录。
# 只依赖 bash 和 git。运行 ./install.sh --help 看用法。
set -u

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)

DRY_RUN=0
DO_ALL=0
ACTION=install   # install | list | remove
MODE=link        # link | copy
PINNED=0         # 1 = 用 repo 里记录的 submodule 版本，不拉上游最新
TARGETS=""
PATHS=()
SKILL_FILTER=()
STAMP=$(date +%Y%m%d-%H%M%S)
SELECTED=""
SUB_PATHS=""     # .gitmodules 里登记的 submodule 路径，一行一个
SUB_MISSING=""   # 目录里没有 SKILL.md 的 submodule 路径，空格分隔
DIRS=()
LABELS=()

usage() {
  cat <<'EOF'
用法：./install.sh [选项] [agent 名字…]

把这个 repo 里的 skill 装进各个 agent 的 skills 目录：每个 skill 一个软链接，指向本 repo 里的目录。

  ./install.sh                 列出本机检测到的 agent，选装到哪几个
  ./install.sh codex claude    装到指定的 agent（skills 目录不存在就创建）
  ./install.sh --path <目录>    装到表里没有的 skills 目录（可以重复）
  ./install.sh --all           装到所有检测到的 agent
  ./install.sh --skill <名字>   只处理这些 skill（可以重复）
  ./install.sh --list          只看检测到的 agent 和每个 skill 的状态
  ./install.sh --dry-run       只打印会做什么，不动文件，也不联网
  ./install.sh --pinned        用 repo 里记录的 submodule 版本，不拉上游最新
  ./install.sh --copy          用拷贝代替软链接（给不认软链接的 agent 用）
  ./install.sh --remove        只删掉本脚本建的软链接，别的东西不动
  ./install.sh --help          这段说明

目标里已有同名目录或文件时，会先挪到 ~/.skills-backup/<时间>/<agent>/ 再替换，不删东西。
重复运行是安全的：已经是指向本 repo 的软链接会跳过。--copy 每次都会把旧的拷贝备份后重新拷一份。
默认每次安装前会把 submodule 更新到上游最新版本（需要联网）；联网失败时退回 repo 里记录的版本，并提示。

认识的 agent（按 skills 目录是否存在来检测）：
  agents        ~/.agents/skills
  claude        ~/.claude/skills
  codex         ~/.codex/skills
  cursor        ~/.cursor/skills
  gemini        ~/.gemini/skills
  copilot       ~/.copilot/skills
  opencode      ~/.config/opencode/skills
  trae          ~/.trae/skills
  trae-cn       ~/.trae-cn/skills
  kiro          ~/.kiro/skills
  hermes        ~/.hermes/skills
  aiden         ~/.aiden/skills
  coco          ~/.coco/skills
  dsh           ~/.dsh/skills
  doubao-work   ~/DoubaoWork/skills
EOF
}

die() { printf '%s\n' "$*" >&2; exit 1; }
fail2() { printf '%s\n' "$*" >&2; exit 2; }
plan() { printf '[dry-run] %s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }

agent_dir() {  # agent_dir <名字>：打印该 agent 的 skills 目录；不认识则返回 1
  case "$1" in
    agents) printf '%s\n' "$HOME/.agents/skills" ;;
    claude) printf '%s\n' "$HOME/.claude/skills" ;;
    codex) printf '%s\n' "$HOME/.codex/skills" ;;
    cursor) printf '%s\n' "$HOME/.cursor/skills" ;;
    gemini) printf '%s\n' "$HOME/.gemini/skills" ;;
    copilot) printf '%s\n' "$HOME/.copilot/skills" ;;
    opencode) printf '%s\n' "$HOME/.config/opencode/skills" ;;
    trae) printf '%s\n' "$HOME/.trae/skills" ;;
    trae-cn) printf '%s\n' "$HOME/.trae-cn/skills" ;;
    kiro) printf '%s\n' "$HOME/.kiro/skills" ;;
    hermes) printf '%s\n' "$HOME/.hermes/skills" ;;
    aiden) printf '%s\n' "$HOME/.aiden/skills" ;;
    coco) printf '%s\n' "$HOME/.coco/skills" ;;
    dsh) printf '%s\n' "$HOME/.dsh/skills" ;;
    doubao-work) printf '%s\n' "$HOME/DoubaoWork/skills" ;;
    *) return 1 ;;
  esac
}

known_agent_names() { printf '%s\n' "agents claude codex cursor gemini copilot opencode trae trae-cn kiro hermes aiden coco dsh doubao-work"; }

detect_agents() {  # 打印 skills 目录存在的 agent 名字
  local name
  for name in $(known_agent_names); do
    if [ -d "$(agent_dir "$name")" ]; then
      printf '%s\n' "$name"
    fi
  done
}

sub_paths() {  # 读 .gitmodules 里登记的 submodule 路径，一行一个，放在 SUB_PATHS
  SUB_PATHS=$(sed -n 's/^[[:space:]]*path[[:space:]]*=[[:space:]]*//p' "$REPO_DIR/.gitmodules" | tr -d '\r')
}

sub_missing() {  # 登记了但目录里没有 SKILL.md 的 submodule 路径，空格分隔，放在 SUB_MISSING
  local p
  SUB_MISSING=""
  for p in $SUB_PATHS; do
    [ -f "$REPO_DIR/$p/SKILL.md" ] || SUB_MISSING="$SUB_MISSING $p"
  done
  SUB_MISSING=${SUB_MISSING# }
}

repair_submodule() {  # repair_submodule <路径>：联网更新失败会留下“只有 .git、没有文件”的半初始化目录，用记录的版本补上
  local p=$1 f
  [ -e "$REPO_DIR/$p/.git" ] || return 0
  for f in "$REPO_DIR/$p"/* "$REPO_DIR/$p"/.[!.]*; do
    [ -e "$f" ] || continue            # 没匹配到的通配符原样留着，跳过
    [ "$f" = "$REPO_DIR/$p/.git" ] && continue
    return 0                            # 除了 .git 还有别的文件，不去动它
  done
  git -C "$REPO_DIR" submodule update --init --force -- "$p" >/dev/null 2>&1 || true
}

prepare_submodules() {  # 决定 submodule 用上游最新还是 repo 里记录的版本；缺失的记在 SUB_MISSING
  [ -f "$REPO_DIR/.gitmodules" ] || return 0
  local p
  sub_paths
  sub_missing
  if [ "$DRY_RUN" = 1 ]; then
    for p in $SUB_MISSING; do plan "会拉取 submodule：$p（dry-run 不联网，版本以真跑时为准）"; done
    return 0
  fi
  if [ "$ACTION" = install ] && [ "$PINNED" = 0 ]; then
    if git -C "$REPO_DIR" submodule update --init --remote; then
      if git -C "$REPO_DIR" submodule status | grep -q '^+'; then
        warn "上游有新版本，这次装的是最新。repo 里记录的还是旧版本，要记下来就运行：git add -A && git commit -m \"Update submodules to latest\""
      fi
    else
      warn "联网更新 submodule 失败，改用 repo 里记录的版本。"
      git -C "$REPO_DIR" submodule update --init || warn "submodule 没能初始化，需要能访问它们的远端。"
      sub_missing
      for p in $SUB_MISSING; do
        repair_submodule "$p"
      done
    fi
  else
    git -C "$REPO_DIR" submodule update --init || warn "submodule 没能初始化，需要能访问它们的远端。"
  fi
  sub_missing
  [ -z "$SUB_MISSING" ] || warn "这些 submodule 目录里没有 SKILL.md，skill 缺失：$SUB_MISSING"
}

repo_skills() {  # 打印 repo 里的 skill 名字：顶层目录且含 SKILL.md，字母序
  local d
  for d in "$REPO_DIR"/*/; do
    [ -d "$d" ] || continue
    [ -f "${d}SKILL.md" ] || continue
    basename "$d"
  done | LC_ALL=C sort
}

selected_skills() {  # 这次要处理的 skill 名字，一行一个
  local all all_sp name filter extra
  extra=""
  if [ "$DRY_RUN" = 1 ]; then extra=$SUB_MISSING; fi   # dry-run 不拉 submodule，先把它们当 skill 列出来
  all=$(printf '%s\n' $(repo_skills) $extra | LC_ALL=C sort | tr '\n' ' ')
  all=${all% }
  if [ -z "$all" ]; then
    if [ -z "$SUB_MISSING" ]; then die "repo 里没有找到 skill（$REPO_DIR 下的顶层目录要有 SKILL.md）"; fi
    if [ "$ACTION" = install ]; then
      fail2 "这些 submodule 目录里没有 SKILL.md，skill 缺失：$SUB_MISSING 。手动运行 git submodule update --init 看具体报错。"
    fi
    return 0
  fi
  if [ ${#SKILL_FILTER[@]} -eq 0 ]; then
    printf '%s\n' $all
    return 0
  fi
  all_sp=" $all "
  filter=" ${SKILL_FILTER[*]} "
  for name in ${SKILL_FILTER[*]}; do
    case "$all_sp" in
      *" $name "*) ;;
      *)
        case " $SUB_MISSING " in
          *" $name "*) fail2 "skill $name 的 submodule 没能初始化，装不了。手动运行 git submodule update --init 看具体报错。" ;;
          *) die "repo 里没有这个 skill：$name（有：${all_sp# }）" ;;
        esac
        ;;
    esac
  done
  for name in $all; do
    case "$filter" in
      *" $name "*) printf '%s\n' "$name" ;;
    esac
  done
}

entry_state() {  # entry_state <目标路径> <repo 里的目录>：打印 none | ok | foreign-link | real
  if [ -L "$1" ]; then
    if [ -e "$1" ] && [ "$1" -ef "$2" ]; then printf 'ok\n'; else printf 'foreign-link\n'; fi
  elif [ -e "$1" ]; then
    printf 'real\n'
  else
    printf 'none\n'
  fi
}

backup_path() {  # backup_path <label> <名字>：打印这次运行的备份目标（已存在就加 -2、-3…）
  local dest n
  dest="$HOME/.skills-backup/$STAMP/$1/$2"
  n=2
  while [ -e "$dest" ] || [ -L "$dest" ]; do
    dest="$HOME/.skills-backup/$STAMP/$1/$2-$n"
    n=$((n + 1))
  done
  printf '%s\n' "$dest"
}

place_entry() {  # place_entry <repo 里的目录> <目标路径>：按 MODE 放软链接或拷贝
  if [ "$MODE" = copy ]; then
    cp -R "$1" "$2" || fail2 "拷贝失败：$2"
  else
    ln -s "$1" "$2" || fail2 "建软链接失败：$2"
  fi
}

install_one() {  # install_one <目录> <label> <skill>
  local dir=$1 label=$2 skill=$3 path src state old dest
  path="$dir/$skill"
  src="$REPO_DIR/$skill"
  state=$(entry_state "$path" "$src")
  if [ "$state" = ok ] && [ "$MODE" = link ]; then
    printf '已经是指向本 repo 的软链接，跳过：%s\n' "$path"
    return 0
  fi
  case "$state" in
    none)
      if [ "$DRY_RUN" = 1 ]; then plan "创建软链接：$path -> $src"; return 0; fi
      place_entry "$src" "$path"
      printf '已创建软链接：%s -> %s\n' "$path" "$src"
      ;;
    ok | foreign-link)
      old=$(readlink "$path")
      if [ "$DRY_RUN" = 1 ]; then plan "替换软链接：$path（原来指向 $old）"; return 0; fi
      rm "$path" || fail2 "删旧软链接失败：$path"
      place_entry "$src" "$path"
      printf '已替换软链接：%s（原来指向 %s）\n' "$path" "$old"
      ;;
    real)
      dest=$(backup_path "$label" "$skill")
      if [ "$DRY_RUN" = 1 ]; then plan "备份 $path 到 $dest，再创建软链接"; return 0; fi
      mkdir -p "$(dirname "$dest")" || fail2 "建备份目录失败：$(dirname "$dest")"
      mv "$path" "$dest" || fail2 "备份失败：$path"
      printf '已备份：%s -> %s\n' "$path" "$dest"   # 先说备份在哪，下一步万一失败也找得回
      place_entry "$src" "$path"
      printf '已创建软链接：%s -> %s\n' "$path" "$src"
      ;;
  esac
}

install_into() {  # install_into <目录> <label>
  local dir=$1 label=$2 skill
  for skill in $SELECTED; do
    install_one "$dir" "$label" "$skill"
  done
}

remove_one() {  # remove_one <目录> <skill>：只删本脚本建的软链接（目标逐字等于 repo 里的目录）
  local dir=$1 skill=$2 path src
  path="$dir/$skill"
  src="$REPO_DIR/$skill"
  case $(entry_state "$path" "$src") in
    ok)
      if [ "$(readlink "$path")" != "$src" ]; then
        printf '不是本脚本建的软链接（它经别的链接间接指到本 repo），不动：%s\n' "$path"
        return 0
      fi
      if [ "$DRY_RUN" = 1 ]; then plan "删除软链接：$path"; return 0; fi
      rm "$path" || fail2 "删软链接失败：$path"
      printf '已删除软链接：%s\n' "$path"
      ;;
    none) ;;
    *) printf '不是指向本 repo 的软链接，不动：%s\n' "$path" ;;
  esac
}

remove_into() {  # remove_into <目录>
  local dir=$1 skill
  for skill in $SELECTED; do
    remove_one "$dir" "$skill"
  done
}

list_target() {  # list_target <目录> <label>
  local dir=$1 label=$2 skill
  printf '%s\t%s\n' "$label" "$dir"
  for skill in $SELECTED; do
    printf '  %s %s\n' "$skill" "$(entry_state "$dir/$skill" "$REPO_DIR/$skill")"
  done
}

choose_targets() {  # 没给目标时：交互选择，填 TARGETS
  local detected name i=0 answer n found verb
  detected=$(detect_agents)
  [ -n "$detected" ] || die "没有检测到任何 agent。可以用 ./install.sh --path <目录> 指定 skills 目录。"
  if [ ! -t 0 ]; then
    printf '检测到这些 agent：\n' >&2
    for name in $detected; do
      printf '  %s\t%s\n' "$name" "$(agent_dir "$name")" >&2
    done
    die "没有指定要装到哪几个。用法：./install.sh codex claude（agent 名字），./install.sh --all，或 ./install.sh --path <目录>。"
  fi
  printf '检测到这些 agent：\n'
  for name in $detected; do
    i=$((i + 1))
    printf '  %d) %-12s %s\n' "$i" "$name" "$(agent_dir "$name")"
  done
  verb="装到哪些"
  if [ "$ACTION" = remove ]; then verb="从哪些 agent 删除"; fi
  printf '%s？输入编号（空格分隔），或 all，或 q 取消：' "$verb"
  read -r answer || die "已取消"
  [ "$answer" != "q" ] || die "已取消"
  if [ "$answer" = "all" ]; then
    TARGETS=$detected
  else
    for n in $answer; do
      case "$n" in '' | *[!0-9]*) die "看不懂输入：$n" ;; esac
      found=$(printf '%s\n' $detected | sed -n "${n}p")
      [ -n "$found" ] || die "没有这个编号：$n"
      TARGETS="$TARGETS $found"
    done
    TARGETS=${TARGETS# }
  fi
  [ -n "$TARGETS" ] || die "没有选择任何 agent"
}

resolve_targets() {  # 把 TARGETS 和 PATHS 变成 DIRS / LABELS；只认名字，不建目录
  local name dir
  DIRS=()
  LABELS=()
  for name in $TARGETS; do
    if dir=$(agent_dir "$name"); then
      DIRS+=("$dir")
      LABELS+=("$name")
    else
      die "不认识的 agent：$name（认识的：$(known_agent_names)；别的 agent 用 --path <目录>）"
    fi
  done
  if [ ${#PATHS[@]} -gt 0 ]; then
    for dir in "${PATHS[@]}"; do
      case "$dir" in
        '~'/*) dir="$HOME/${dir#\~/}" ;;
        /*) ;;
        *) dir="$PWD/$dir" ;;
      esac
      DIRS+=("$dir")
      LABELS+=("$(basename "$dir")")
    done
  fi
}

main() {
  local arg next i
  while [ $# -gt 0 ]; do
    arg=$1
    case "$arg" in
      -h | --help)
        usage
        exit 0
        ;;
      --list) ACTION=list ;;
      --remove) ACTION=remove ;;
      --copy) MODE=copy ;;
      --pinned) PINNED=1 ;;
      --dry-run) DRY_RUN=1 ;;
      --all) DO_ALL=1 ;;
      --path | --skill)
        [ $# -ge 2 ] || die "$arg 后面要跟一个值"
        next=$2
        [ -n "$next" ] || die "$arg 后面要跟一个值，不能是空字符串"
        case "$next" in
          -*) die "$arg 后面要跟一个值，不能是另一个选项（收到的是 $next）" ;;
        esac
        shift
        case "$arg" in
          --path) PATHS+=("$next") ;;
          --skill) SKILL_FILTER+=("$next") ;;
        esac
        ;;
      --)
        shift
        while [ $# -gt 0 ]; do
          TARGETS="$TARGETS $1"
          shift
        done
        break
        ;;
      -*) die "不认识的参数：$arg（运行 ./install.sh --help 看用法）" ;;
      *) TARGETS="$TARGETS $arg" ;;
    esac
    shift
  done
  TARGETS=${TARGETS# }

  if [ -z "$TARGETS" ] && [ ${#PATHS[@]} -eq 0 ]; then
    if [ "$ACTION" = list ]; then
      TARGETS=$(detect_agents)
    elif [ "$DO_ALL" = 1 ]; then
      TARGETS=$(detect_agents)
      [ -n "$TARGETS" ] || die "没有检测到任何 agent。可以用 ./install.sh --path <目录> 指定 skills 目录。"
    else
      choose_targets
    fi
  fi
  resolve_targets
  prepare_submodules
  SELECTED=$(selected_skills) || exit $?  # die / fail2 发生在子 shell 里，退出码要带出来
  printf 'repo 里的 skill：%s\n' "$(printf '%s ' $SELECTED)"

  if [ "$ACTION" = list ]; then
    for ((i = 0; i < ${#DIRS[@]}; i++)); do
      list_target "${DIRS[$i]}" "${LABELS[$i]}"
    done
    exit 0
  fi
  if [ "$ACTION" = remove ]; then
    for ((i = 0; i < ${#DIRS[@]}; i++)); do
      remove_into "${DIRS[$i]}"
    done
    exit 0
  fi

  for ((i = 0; i < ${#DIRS[@]}; i++)); do
    if [ ! -d "${DIRS[$i]}" ]; then
      if [ "$DRY_RUN" = 1 ]; then
        plan "创建目录：${DIRS[$i]}"
      else
        mkdir -p "${DIRS[$i]}" || fail2 "建目录失败：${DIRS[$i]}"
        printf '已创建目录：%s\n' "${DIRS[$i]}"
      fi
    fi
    install_into "${DIRS[$i]}" "${LABELS[$i]}"
  done
  # 没点名 skill 时，缺一个也算没装全；点名过的以点名的为准
  if [ "$DRY_RUN" = 0 ] && [ ${#SKILL_FILTER[@]} -eq 0 ] && [ -n "$SUB_MISSING" ]; then
    fail2 "有 skill 缺失，没有装：$SUB_MISSING 。手动运行 git submodule update --init 看具体报错。"
  fi
}

main "$@"

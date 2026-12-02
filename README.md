# skills

我常用的 agent skills 清单。每个 skill 是一个指向它自己仓库的 submodule，`install.sh` 负责把它们装进各个 agent 的 skills 目录。

## 里面有什么

| 目录 | 上游 | 用来做什么 |
|---|---|---|
| `frontend-slides` | [zarazhangrui/frontend-slides](https://github.com/zarazhangrui/frontend-slides) | 用 HTML 做动画丰富的幻灯片，或把 PPT 转成网页 |
| `humanizer-zh` | [op7418/Humanizer-zh](https://github.com/op7418/Humanizer-zh) | 去掉中文文本里的 AI 写作痕迹 |
| `cyber-ppt` | [crazyykhllc-bit/CyberPPT](https://github.com/crazyykhllc-bit/CyberPPT) | 把文档和数据做成可编辑的咨询风格 PPTX |

## 一键安装

新机器：

```bash
git clone --recurse-submodules https://github.com/Flyx7Kazami/skills.git ~/skills && ~/skills/install.sh
```

同一台机器上新装了 agent：

```bash
cd ~/skills && ./install.sh
```

`install.sh` 会列出本机检测到的 agent，选几个，就在它们的 skills 目录里给每个 skill 建一个软链接，指向 `~/skills/<skill>`。也可以直接点名：

```bash
./install.sh codex claude
```

目标里已经有同名目录或文件时，会先挪到 `~/.skills-backup/<时间>/<agent>/` 再替换，不删东西。重复运行是安全的。只依赖 bash 和 git。

## install.sh 的全部用法

| 命令 | 作用 |
|---|---|
| `./install.sh` | 列出本机检测到的 agent，选装到哪几个 |
| `./install.sh codex claude` | 装到指定的 agent（skills 目录不存在就创建） |
| `./install.sh --path <目录>` | 装到表里没有的 skills 目录，可以重复 |
| `./install.sh --all` | 装到所有检测到的 agent |
| `./install.sh --skill <名字>` | 只处理这些 skill，可以重复 |
| `./install.sh --list` | 只看检测到的 agent 和每个 skill 的状态 |
| `./install.sh --dry-run` | 只打印会做什么，不动文件，也不联网；还没下载的 submodule 会标成“会拉取” |
| `./install.sh --pinned` | 用 repo 里记录的 submodule 版本，不拉上游最新 |
| `./install.sh --copy` | 用拷贝代替软链接 |
| `./install.sh --remove` | 只删掉本脚本建的软链接，别的东西不动 |
| `./install.sh --help` | 用法说明 |

认识的 agent：`agents`（`~/.agents/skills`）、`claude`、`codex`、`cursor`、`gemini`、`copilot`、`opencode`、`trae`、`trae-cn`、`kiro`、`hermes`、`aiden`、`coco`、`dsh`、`doubao-work`。按 skills 目录是否存在来检测。

## 版本策略

默认每次安装前，`install.sh` 都会把 submodule 更新到上游最新版本，需要能访问 github.com。联网失败时退回 repo 里记录的版本，并提示。某个 submodule 拉不下来时，其余 skill 照常安装，最后以退出码 2 结束并说明缺的是哪个。

想用 repo 里记录的版本：`./install.sh --pinned`。

安装时如果提示“上游有新版本”，说明 submodule 已经比 repo 里记录的新。想把这个新版本记进 repo：

```bash
cd ~/skills
git add -A
git commit -m "Update submodules to latest"
git push
```

## 加一个 skill

有上游仓库的：

```bash
cd ~/skills
git submodule add --name <目录名> <仓库地址> <目录名>
git commit -m "Add <目录名>"
git push
```

目录名就是 agent 看到的 skill 名，要和 `SKILL.md` 里的 `name` 一致。本地的 skill 直接把目录放进 repo 根目录，里面有 `SKILL.md` 就会被 `install.sh` 认出来。注意这个 repo 是公开的。

## 卸载

```bash
./install.sh --remove codex
```

只删指向本 repo 的软链接，别的东西不动。

## 常见问题

- **某个 skill 目录是空的**：clone 时没带 submodule。直接跑 `./install.sh`，它会代劳；或者手动 `git submodule update --init`。
- **submodule 装不上**：submodule 都在 github.com 上，第一次下载必须联网。已经下载过的，用 `./install.sh --pinned` 可以跳过联网更新。不要用“Download ZIP”，压缩包里没有 submodule 的内容，要用 `git clone`。
- **一个 agent 都没检测到**：一键安装最后那步 `install.sh` 会以退出码 1 结束并给出提示。装好 agent 后再跑一次，或者用 `--path` 指定目录。
- **agent 不在表里**：`./install.sh --path ~/.你的agent/skills`。
- **某个 agent 不认软链接**：`./install.sh --copy <agent>` 改成拷贝。每次运行都会把旧的拷贝备份后重拷一份。
- **想固定在某个旧版本**：进到那个 submodule 目录执行 `git checkout <提交号>`，再在 repo 根目录提交。之后安装时记得带 `--pinned`，否则会回到上游最新。

## 测试

```bash
bash tests/install_test.sh
```

在临时目录里跑真实的 `install.sh`，不碰真实的 skills 目录。

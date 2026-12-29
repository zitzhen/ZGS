# ZGS — ZIT General Software Source

**ZGS**（ZIT General Software Source，通用软件源）是 ZIT Studio 维护的通用 Debian
软件源仓库。它把上游 GitHub 项目自动打包成 `amd64`（以及按需启用的 `arm64`）`.deb`，
签名后发布为可被 `apt` 直接使用的仓库，托管于 <https://apt.zitzhen.cn>。

> **迁移通知：** 旧域名 `apt-general.zitzhen.cn` 将被弃用，并**301 重定向**到
> `apt.zitzhen.cn`。已有的软件源配置仍可通过重定向继续使用，但每次
> `apt-get update` 都会多一次往返，建议把源地址改成新域名
> （见[添加本仓库](#添加本仓库)）。

## 与 zhento-Software-Source / kzhento-Software-Source 的关系

ZGS 出现在 [zhento-Software-Source](https://github.com/zitzhen/zhento-Software-Source)
与 [kzhento-Software-Source](https://github.com/zitzhen/kzhento-Software-Source) 之后，
并**复用了它们绝大多数的代码**（构建脚本、CI 工作流、发布流程与签名机制基本一致）。

> **签名密钥并不共用。** 每个仓库用自己的密钥签名：ZGS 使用
> `00FEFC3098FD95D5D83183E9B7E28BD3F2E434EF`，而 `zhento-Software-Source` 使用
> `3B310141DFDBDE77A802C0627DFBD414F81DC0BB`。密钥 ID 存放在仓库变量
> `APT_GPG_KEY_ID` 中；该变量缺失、或指向一把并未导入的密钥时，发布作业会直接失败。
> 因此工作流可以随意复用，但指纹不能一起抄过来。

与前两者专注于 ZhenTo（及其派生发行版）不同，ZGS 是**通用软件源**：

> **它不限于在 ZhenTo 中使用，而是适用于所有 Debian 系发行版**
> （Debian、Ubuntu、Linux Mint、Deepin、UOS、Kali 及各类 Debian/Ubuntu 衍生发行版）。

也就是说，任何基于 Debian 的系统，只要满足架构与依赖要求，都可以添加本仓库并安装其中的软件。

## 工作原理

仓库的核心是一个 `Software.list` 清单文件，每行列出一个包含 `debian/` 打包目录的上游
GitHub 仓库地址。手动触发的 GitHub Actions 工作流会：

1. 解析 `Software.list`，生成构建矩阵（可通过手动运行时的 `repositories` 输入
   只构建指定的仓库，见[只构建指定的仓库](#只构建指定的仓库)）；
2. 依次 clone 上游仓库，用 `mk-build-deps` 安装构建依赖，执行
   `dpkg-buildpackage -b -us -uc` 产出 `amd64` 二进制包（条目启用 `arm64=true`
   时同时在 `ubuntu-24.04-arm` 上构建 `arm64`）。清单条目可用 `#` 片段
   指定构建目标（`#tag=`、`#latest-tag`、`#branch=`），不写则跟随上游默认分支，
   见[固定上游版本](#固定上游版本)；
3. 用 `dpkg-scanpackages` / `apt-ftparchive` 生成 apt 索引与 `Release` 元数据；
4. 使用 GPG 私钥对 `InRelease` / `Release.gpg` 签名，并导出公钥；
5. 为仓库根目录和每一层子目录生成可浏览的 `index.html`，让
   <https://apt.zitzhen.cn> 能像 Apache 目录列表一样在浏览器里直接翻阅；
6. 把每个包的构建日志写到 `/log/<运行目录>/<owner>-<repo>-<arch>.log`，与软件包一起发布
   （详见[构建日志](#构建日志)）；
7. 通过 `aws s3 sync` 把仓库同步到 Cloudflare R2 供 `apt` 拉取。其中 `index.html`
   会单独上传并带上 `text/html` MIME 类型，日志带上 `text/plain`，两者都使用较短的
   `max-age`，确保浏览器渲染而不是直接下载，同时目录内容保持较新。构建日志按
   `log/<日期>-<runID>/` 归档，不会被自动清理。

## 仓库布局

```
ZGS/
├── Software.list                 # 上游软件清单（每行一个 GitHub 仓库 URL）
├── scripts/
│   ├── parse-software-list.sh   # 解析清单，输出仓库列表 JSON（含 ref 与 arm64 开关）
│   ├── expand-build-matrix.sh   # 将仓库列表展开为按架构分配 runner 的构建矩阵
│   ├── resolve-upstream-ref.sh  # 把 #tag=/#latest-tag/#branch= 解析成 commit
│   ├── select-software.sh       # 校验并应用可选的仓库过滤输入
│   ├── merge-artifacts.sh       # 按 Package+Arch 合并已发布的包，避免被挤掉
│   ├── diff-software-list.sh    # 计算相对基线需要验证的仓库与架构组合
│   ├── build-deb.sh             # 从上游仓库构建目标架构的 .deb
│   ├── publish-repo.sh          # 组装、签名并导出多架构 apt 元数据
│   ├── collect-logs.sh          # 把构建日志收进 /log/<运行目录>/
│   ├── log-file-name.sh         # 由仓库 URL 推导发布用的日志文件名
│   ├── log-run-dir.sh           # 推导单次运行的归档目录名
│   ├── stage-log-index.sh       # 汇总所有运行目录重建 /log/ 索引
│   ├── stage-log-repo.sh        # 把单次运行的日志放进日志仓库
│   ├── render-log-readme.sh     # 重建日志仓库 README 索引
│   ├── publish-log-release.sh   # 创建带日志与 .deb 附件的发行版
│   ├── github-app-token.sh      # 生成 GitHub App 安装令牌
│   ├── generate-index.sh        # 为目录树生成可浏览、跟随系统配色的 index.html
│   ├── test-workflow-build-step.sh  # 在 bash 下执行 workflow 的 run 块
│   └── test-repository-filter.sh    # 测试仓库过滤输入与产物合并
├── .github/workflows/           # 构建检查与发布 CI
├── .githooks/                   # DCO 签名的版本化 Git 钩子
├── CONTRIBUTING.md              # 贡献指南
└── LICENSE                      # AGPL-3.0-only
```

## 快速开始

### 添加本仓库

在任意 Debian 系发行版上，先导入签名公钥并添加源：

```bash
# 导入仓库签名公钥
sudo curl -fsSL https://apt.zitzhen.cn/apt-key.asc | sudo gpg --dearmor \
  -o /etc/apt/trusted.gpg.d/zgs.gpg

# 添加仓库源（Debian 系通用）
echo "deb https://apt.zitzhen.cn stable main" \
  | sudo tee /etc/apt/sources.list.d/zgs.list

# 更新并安装
sudo apt-get update
sudo apt-get install <package-name>
```

> 仓库发布 `stable` 套件、`main` 组件的包，支持 `amd64` 以及在 `Software.list`
> 中显式开启 `arm64=true` 的 `arm64` 架构包。

### 浏览仓库内容

用浏览器打开 <https://apt.zitzhen.cn>：根目录和每一层子目录
（`pool/`、`dists/stable/`、`log/` 等）都有生成的 `index.html`，列出文件名、大小和
修改时间，可以直接点进去下载 `.deb` 或查看构建日志。

### 本地构建与校验

在 Debian/Ubuntu 环境（CI 运行于 `ubuntu-latest`）安装依赖并试构建：

```bash
sudo apt-get update
sudo apt-get install -y git devscripts equivs dpkg-dev gnupg apt-utils

# 校验清单
./scripts/parse-software-list.sh Software.list

# 试构建某个上游仓库（日志路径可选）
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs /tmp/logs/patchsplit.log
```

## 构建日志

每次发布都会把各包的构建日志归档到独立目录，因此历史构建记录不会被覆盖：

```
https://apt.zitzhen.cn/log/                                              # 所有运行
https://apt.zitzhen.cn/log/2026-12-01-46640252167/                       # 单次运行
https://apt.zitzhen.cn/log/2026-12-01-46640252167/zitzhen-patchsplit.log
```

- 运行目录名为 `<日期>-<runID>`（如 `2026-12-01-46640252167`），由当前 UTC 日期
  与数字运行 ID 通过 `scripts/log-run-dir.sh` 生成。日期由脚本内部读取系统时钟，
  而不是从工作流传入——取自不存在的 `github` 上下文字段的时间戳会被静默替换为空
  字符串。每次运行都有独立目录，不会覆盖上一次。
- 目录内的文件名规则为 `<owner>-<repo>-<arch>.log`，由 `Software.list` 中的 URL
  与构建架构推导（`https://github.com/zitzhen/patchsplit` →
  `zitzhen-patchsplit-amd64.log` / `zitzhen-patchsplit-arm64.log`）。
- 日志开头记录上游地址、请求的引用、开始时间、runner 与工作流 commit，结尾记录
  实际打包的 commit（`source`）、结束时间与构建退出码，因此构建失败时无需打开
  Actions 页面即可定位原因；其中的 `run` 行可直接跳回对应的运行记录。
- `scripts/build-deb.sh` 的第三个参数是可选的日志路径；不传则不写日志，行为与之前
  完全一致。
- 日志在 `publish-repo.sh` 生成索引**之前**就被放进仓库目录树，因此 `log/` 会和
  `dists/`、`pool/` 一起出现在 <https://apt.zitzhen.cn> 的根目录列表里。
- `/log/` 的列表页按 bucket 中实际存在的运行目录重建，因此历史运行同样可以浏览。
  重建使用带 delimiter 的 `list-objects-v2`，即使运行次数很多，开销依然很小。
  重建只产出这一个 `index.html`：各运行目录的索引由 `publish-repo.sh` 生成，
  重建列表时绝不能覆盖它们。
- 同步**不使用** `--delete`，所以归档新日志不会删除旧日志；清理需要手动决定。
- 日志是公开内容，并以 `Cache-Control: no-cache` 提供。切勿让构建把密钥、令牌等
  敏感信息打进日志——工作流只会发布构建自己写出的内容。

### 日志仓库镜像

每次发布还会把相同的日志镜像到
[zitzhen/ZGS-build-log](https://github.com/zitzhen/ZGS-build-log)，目录结构一致
（`<日期>-<runID>/<owner>-<repo>.log`）：

- 该仓库的 README 在每次发布时重建，内含全部已归档运行的索引（按时间倒序），
  并链接到每次运行的目录与发行版。
- 会创建以运行目录命名的发行版（如 `2026-12-01-46640252167`），把该次运行的
  日志文件**以及本次构建出的 `.deb` 包**作为发行版附件上传，无需 clone 即可下载。
  软件包只作为发行版附件，**不会**进入日志仓库的 git 树，因此仓库历史里不会出现
  二进制文件，而包依然可以直接下载。发行版先以草稿创建、传完附件后再正式发布：
  该仓库启用了不可变发行版，GitHub 会拒绝向已发布的发行版追加附件。
- 只上传本次运行构建出的包，与日志的归档范围一致：部分重构建只发布它重建的包，
  不会把存储桶里未改动的旧包也复制一份。全部构建失败时仍会生成发行版，只是只有
  日志、没有 `.deb`。
- 提交者固定为 `zgs-software[bot]`
  （`363535165+zgs-software[bot]@users.noreply.github.com`），直接提交到 `main`。
- 认证使用 `scripts/github-app-token.sh` 由 `APP_KEY` secret 生成的 GitHub App
  安装令牌，不涉及长期个人令牌。该 job 与 R2 发布并行，即使失败也不影响 apt 发布。

## 添加软件

在 `Software.list` 中追加一个包含 `debian/` 目录的 GitHub 仓库 URL（每行一个），
提交 PR 即可。合并后由维护者手动触发 **Publish apt repository to R2** 工作流发布。
详见 [CONTRIBUTING.md](CONTRIBUTING.md)。

清单规则（由 `scripts/parse-software-list.sh` 强制执行）：

- 每行一个 HTTPS GitHub 仓库 URL，如 `https://github.com/zitzhen/patchsplit`；
- 允许末尾的 `.git` 或 `/`，会自动归一化；
- 可选 `#` 片段用于固定构建目标，而不是跟随默认分支：`#tag=v1.5.1`、
  `#latest-tag`、`#branch=dev`，见[固定上游版本](#固定上游版本)；
- 可选空白分隔的 `arm64=true` / `arm64=false` 开关控制是否同时构建 `arm64`
  （不写默认 `false`，即不支持 ARM64）；
- 空行与 `#` 开头的注释被忽略；紧跟 URL 的 `#` 是片段，空白之后的 `#` 才是注释；
- 重复 URL 会被忽略（并打印警告）；同一 URL 配不同片段或冲突的 `arm64` 开关会报错；
- 上游仓库**必须**包含有效的 `debian/` 目录，且能产出 `amd64`（开启 `arm64=true`
  时还需产出 `arm64`）`.deb`。

## 只构建指定的仓库

**Publish apt repository to R2** 工作流新增了一个可选的 `repositories` 输入，
维护者可以只重建一个或几个包，而不必重建整个清单。留空即构建清单中的全部条目，
与之前的行为完全一致。

该输入是单行的仓库地址列表，用逗号分隔，例如：

```
https://github.com/zitzhen/patchsplit,https://github.com/zitzhen/GitTune
```

`scripts/select-software.sh` 会做如下校验：

- 忽略首尾空格，末尾的 `.git` 或 `/` 会被归一化；因为是手工输入，也接受全角
  逗号（`，`、`、`）和整体外层方括号；
- 每个地址**必须已经在 `Software.list` 中列出**。清单里没有的地址（或根本不是
  GitHub 仓库地址的输入）会让 `prepare` job 直接失败，**该次运行不会构建任何包**，
  请先把仓库加入清单；
- 构建矩阵按清单顺序排列，重复的地址只构建一次。

发布行为不受过滤影响：`publish` job 会先从存储桶下载已发布的 `.deb`，与本次刚构建
的包一起重新生成索引，同一个包只保留最新版本并且始终以本次构建的版本为准。因此
只构建部分仓库**不会**把其它包从 apt 索引中挤掉。相关脚本为
`scripts/merge-artifacts.sh`。

## 固定上游版本

默认情况下条目跟随上游默认分支，这意味着上游任何一个新提交——哪怕没有改
`debian/changelog`——都会在下一次运行时改变已发布的包。若想构建固定的版本，在
`Software.list` 的 URL 后追加片段：

```
https://github.com/zitzhen/patchsplit#tag=v1.5.1     # 指定 tag
https://github.com/zitzhen/GitTune#latest-tag        # 最新的稳定 tag
https://github.com/zitzhen/kzhento-installer-prompt#branch=dev
https://github.com/win12-online/win12-desktop        # 默认分支，与之前一致
```

说明：

- `#tag=` 与 `#branch=` 在上游不存在时直接让构建失败，不会退回默认分支，
  因此写错名字不会悄悄发布成错误的内容；
- `#latest-tag` 在构建开始时才解析，因此无需修改清单即可跟随上游发版。
  看起来是预发布的 tag（`alpha`、`beta`、`rc`、`pre`、`preview`、`dev`、
  `devel`、`snapshot`、`canary`、`nightly`）会被跳过，避免把候选版当成稳定版
  发布出去；确实要发布预发布版时请显式写 `#tag=`；
- 实际解析到的 commit 会以 `source` 记录在 `/log/` 下的构建日志里，因此即使条目
  跟随的是会移动的引用，也能把 `.deb` 追溯回唯一的上游提交。

## 许可证与贡献

本项目以 [AGPL-3.0-only](LICENSE) 发布。所有提交需遵循 DCO
（`Signed-off-by` 签名），克隆后启用版本化钩子即可自动添加签名：

```bash
git config core.hooksPath .githooks
```

欢迎通过 Issue 和 PR 参与贡献，详见 [CONTRIBUTING.md](CONTRIBUTING.md)。

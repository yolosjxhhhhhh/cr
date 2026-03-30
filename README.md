# cr

`cr` 是一个给 Codex CLI 用的恢复历史小工具。

它解决的是这个问题: 平时你会用 `zcf` 切换不同的 Codex provider / 账号，但切换之后再用原生 `/resume`，同一个项目以前的历史不容易找，尤其是跨 provider 时更乱。

`cr` 的做法很直接:

- 从本机 `~/.codex/state_5.sqlite` 读取历史会话
- 默认按你当前所在项目目录筛选
- 选中后调用 `codex resume --all <session_id>`

这样就能做到: 不管之前那个会话是哪个 provider 建的，只要它属于当前项目目录，你都能继续接上。

## 特性

- 默认只看当前目录下的 Codex 历史
- 跨 provider 恢复会话
- 支持交互式编号选择
- 支持按关键词二次搜索
- 支持按 session id 前缀直接恢复
- 不依赖 `fzf`
- 适合在 WSL 终端里使用

## 适用场景

- 你经常在多个 Codex 账号之间切换
- 你希望历史按项目归类，而不是按 provider 归类
- 你希望进入某个目录后，直接看到这个目录下以前的会话

## 安装

前提:

- 已安装 `codex`
- 已有本地 Codex 历史，且 `~/.codex/state_5.sqlite` 存在
- 系统里有 `python3`

把脚本放到 `~/.local/bin`:

```bash
git clone https://github.com/yolosjxhhhhhh/cr.git
cd cr
install -m 755 ./cr ~/.local/bin/cr
```

如果你的 `PATH` 里还没有 `~/.local/bin`，加到 shell 配置里:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

## 最常用的用法

进入你的项目目录后直接运行:

```bash
cd /mnt/f/work/codexwork
cr
```

这时会默认只显示 `/mnt/f/work/codexwork` 下面的历史会话。

## 命令示例

列出当前项目的最近 10 条历史:

```bash
cr --list --limit 10
```

查看所有项目的历史:

```bash
cr --all
```

查看指定目录的历史:

```bash
cr --cwd /mnt/f/work/codexwork
```

按 provider 过滤:

```bash
cr --provider gmn
```

按关键词搜索:

```bash
cr FlowCache
```

按 session id 前缀直接恢复:

```bash
cr 019d3cc2
```

只列出结果，不进入恢复:

```bash
cr --list
```

## 交互模式

运行 `cr` 后，支持这些输入:

- 直接回车: 进入当前列表的第一条
- 输入数字: 选择对应编号
- 输入 session id 或前缀: 直接匹配
- 输入 `/关键词`: 在当前范围内二次搜索
- 输入 `q`: 退出

注意: 二次搜索会保持当前目录作用域，不会突然跳到其他项目。

## 目录筛选规则

默认情况下:

- 不传 `--cwd`
- 不传 `--all`

`cr` 会自动把当前工作目录当作作用域。

例如你在:

```bash
/mnt/f/work/codexwork
```

执行:

```bash
cr
```

它只会显示 `cwd` 为以下任意一种的会话:

- `/mnt/f/work/codexwork`
- `/mnt/f/work/codexwork/...` 的子目录

这就是为什么它适合按项目恢复历史。

## 工作原理

`cr` 读取 Codex 本地状态数据库中的 `threads` 表，取出这些字段:

- session id
- model provider
- cwd
- title / first user message
- created_at

筛选完成后，最终执行的是:

```bash
codex resume --all <session_id>
```

这里的 `--all` 很关键，因为它能避免恢复时再被当前 provider 限制住。

## 已支持的主要参数

- `--all`: 查看所有项目历史
- `--cwd`: 指定目录或关键字过滤
- `--provider`: 按 provider 过滤
- `--limit`: 限制展示数量
- `--list`: 只列出结果，不恢复
- `--include-archived`: 包含归档会话
- `--include-non-interactive`: 透传给 `codex resume`
- `--prompt`: 恢复后附加 prompt

## 已知限制

- 依赖本机 `~/.codex/state_5.sqlite`
- 只能恢复本机已有的 Codex 历史
- 项目归类依赖 Codex 当时记录下来的 `cwd`
- 当前版本使用纯终端编号菜单，没有 `fzf` 式模糊选择

## 适合放在哪执行

建议直接在 WSL 终端里执行，而不是在 Codex 对话界面里执行。

典型流程:

```bash
cd /mnt/f/work/codexwork
cr
```

这样最符合它“按当前项目目录恢复历史”的设计。

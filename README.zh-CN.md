<div align="center">

# GPU 集群监控面板

**面向共享多节点集群的免安装、零依赖 GPU 监控。**
一条 SSH 连接，一个 HTML 文件，集群端什么都不用装。

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Node](https://img.shields.io/badge/node-%E2%89%A518-brightgreen.svg)](https://nodejs.org/)
[![Dependencies](https://img.shields.io/badge/dependencies-0-success.svg)](package.json)
[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux-lightgrey.svg)](#环境要求)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-orange.svg)](#参与贡献)

[English](README.md) · **简体中文**

<img src="docs/screenshot-zh.png" alt="GPU 集群监控面板截图" width="100%">

<sub>截图来自 `--demo` 模式。不需要任何集群，30 秒就能自己跑起来看。</sub>

</div>

---

## 为什么做这个

在实验室或校园的共享 GPU 集群上，你要问的从来不是「这周平均利用率多少」，而是：

> **现在有没有空卡？如果没有——是谁在用、在跑什么、他是真在算还是占着不动？**

想知道答案，通常得挨个 `ssh` 上去盯 `nvidia-smi`，再拿 PID 去 `ps` 里对出人名。
另一条路是 Prometheus + DCGM exporter + Grafana，但那要求每个节点都装 agent，
也就要求有一个愿意给你装的管理员。

这个面板一眼就能回答上面那个问题，而且在集群上**什么都不装**。
只要你能 `ssh` 上集群，就能跑它。

## 功能特性

- **免安装（Agentless）。** 节点上不装任何东西。`collect.sh` 被 base64 编码后经 stdin
  灌进去，用 `bash` 现场执行。不需要 root，不需要常驻进程，不需要包管理器，
  也不需要找管理员审批。
- **全程只用一条 SSH 连接，而不是 N 条。** 到跳板机只建一条常驻管道，由跳板机
  在集群**内网**里去轮询各节点。握手成本只在启动时付一次，而不是每次轮询都付——
  当你的链路要经过中转时，这个差别非常明显。
- **零依赖。** 一个 `agent.js`，一个 `index.html`。不用 `npm install`，没有构建步骤，
  也没有会烂掉的 lockfile。
- **看的是「谁在跑什么」，不只是一个百分比。** 每张卡列出**全部**占用者、从命令行里
  提炼出的任务名、以及已经跑了多久。**你自己的任务会被置顶并高亮**——共享集群上
  你经常不是某张卡里吃显存最多的那个，而只显示「显存第一名」的面板根本回答不了
  「这张卡上有没有我」。
- **可用性是连续的，不是二元的。** 一张剩 25 GB、利用率 0% 的卡是最好用的卡之一，
  哪怕上面有别人。所以卡片分三档标注：**无人**（完全没进程）、**可共享**
  （还有余量可以挤，阈值由 `shareableFreeMB` / `shareableMaxUtil` 调节）、**满载**；
  并且显存行直接显示**剩余量**，不用你拿总量减已用。
- **区分常驻服务和真实任务。** 标着 `常驻` 的 vLLM / ComfyUI / Jupyter 是长期挂在
  那里待命的，**永远不会自己释放显卡**；这和一个终究会跑完的训练任务完全不同。
  等错了对象，一个下午就没了。
- **识别卡死任务。** 一个计算任务占着 >2 GB 显存、利用率**恒为** 0%、持续满 3 分钟，
  就会被打上红色 `空转` 标签。这是典型的「挂了但还占着卡」，在普通的利用率曲线上
  完全看不出来。
- **每张卡一条趋势线。** 约 3 分钟窗口，能分清「真的一直满载」和「只是在
  数据加载间隙掉下去的尖峰」。
- **休眠、换网都能自愈。** 监督器每 15 秒无条件检查一次并重建管道。合上盖子、
  切 Wi-Fi、几小时后再打开——它自己会连回来。
- **两条线路自动切换。** 在内网就走直连，不在就走中转。判断线路是否真通，靠的是
  读取真实的 `SSH-2.0-…` 横幅，而不是 TCP 握手是否成功——所以那种「什么连接都
  先接下来」的 VPN/TUN 客户端骗不过它。
- **中英双语界面。** 右上角一键切换，选择会被记住。首次访问按浏览器语言自动判断。

## 快速开始

### 没有集群也能先看（30 秒）

```bash
git clone https://github.com/zj-yzj/gpu-cluster-dashboard.git
cd gpu-cluster-dashboard
node agent.js --demo
```

浏览器会自动打开 `http://localhost:8722`，里面是一个数据完整的假集群。
不会连接任何东西。

### 接到你自己的集群

**1. 先确认前提条件。**

- 你的机器上有 Node.js **≥ 18**（集群端什么都不需要）。
- 能免密 `ssh` 到一台可以访问 GPU 节点的跳板机：
  ```bash
  ssh my-jump-host hostname     # 必须不弹密码提示
  ```
  如果要密码，先配好密钥认证——Windows 上可以直接用
  [`setup-relay-ssh.ps1`](setup-relay-ssh.ps1)。
- 跳板机能 `ssh` 到每个 GPU 节点，且那边 `nvidia-smi` 可用。

**2. 创建配置文件。**

```bash
cp config.example.json config.json          # Windows: copy config.example.json config.json
node -e "console.log(require('crypto').randomBytes(24).toString('hex'))"   # 输出填进 apiToken
```

编辑 `config.json`：

```jsonc
{
  "sshUser": "你在集群上的用户名",
  "routes": {
    // "jump" 是你 ~/.ssh/config 里的 ssh 别名
    "direct": { "probeHost": "10.0.0.10", "probePort": 22, "jump": "my-jump-host" }
  },
  "nodes": [
    // "ip" 必须是【跳板机】能访问到的地址，不是你本机能访问的地址
    { "name": "node1", "ip": "192.168.10.1", "gpuModel": "V100-32GB", "gpuCount": 8 },
    { "name": "node2", "ip": "192.168.10.2", "gpuModel": "A100-40GB", "gpuCount": 4 }
  ]
}
```

**3. 运行。**

| 平台 | 命令 |
|---|---|
| Windows | 双击 `start.bat`，或 `node agent.js` |
| macOS / Linux | `./start.sh`，或 `node agent.js` |

浏览器会自动打开。关掉那个终端窗口即停止。

## 工作原理

有意思的部分在采集器。最直白的写法是「每轮询一次、每个节点开一条 SSH」——
在 5 秒间隔又要经过中转的情况下，大部分时间都耗在 TCP 和 SSH 握手上。
这里的做法是：

```
   你的机器                                     集群跳板机                    GPU 节点
┌────────────────────────────┐            ┌───────────────────────┐
│                            │            │                       │   ssh   ┌──────────┐
│   浏览器  ⇄  agent.js      │            │  每个节点一个          │────────▶│  node1   │
│                  │         │            │  独立 bash 循环，      │         │ nvidia-  │
│                  │         │  仅一条 ssh│  并发执行              │         │   smi    │
│                  └─────────┼───────────▶│                       │         └──────────┘
│                            │            │  用 flock 串行化输出， │   ssh   ┌──────────┐
│  stdin  → collect.sh(b64)  │            │  保证帧不会交错        │────────▶│  node2   │
│  stdout ← @@@NODE 数据帧   │◀───────────│                       │         └──────────┘
└────────────────────────────┘            └───────────────────────┘
```

1. `agent.js` 只开 **一条** `ssh <跳板机> bash -s`，并保持 stdin 不关闭。
2. 往里写入一段生成的脚本，为**每个节点各起一个独立循环**。某个节点的
   `nvidia-smi` 卡上 30 秒（满载时经常这样）也不会拖住其他节点——
   而顺序执行的写法，整体速度只能等于最慢的那个节点。
3. 每个循环通过 base64 + stdin 在自己的节点上执行 `collect.sh`，然后打印一个带边界
   标记的数据块。`flock` 把写入串行化，避免并发的帧互相穿插。
4. `agent.js` 按 `@@@ENDNODE` 切分数据流，每帧独立解析。
5. **监督器**每 15 秒跑一次。它是唯一有权重启管道的地方，而且它是**按状态**判断
   （进程还在吗？最新一帧是不是超过 40 秒了？线路变了吗？），而不是依赖事件回调——
   这正是它能在机器休眠之后可靠恢复的原因。

`collect.sh` 每个节点每轮只调用两次 `nvidia-smi`（一次查卡，一次查计算进程），
进程列表直接复用已经拿到的 PID，尽量减少对共享机器的打扰。

## 配置说明

所有配置项都在 `config.json`（参见 [`config.example.json`](config.example.json)）。

| 键 | 默认值 | 含义 |
|---|---|---|
| `role` | `"client"` | `"client"` 绑定 `127.0.0.1`；`"relay"` 绑定 `0.0.0.0`。见[双机中转部署](#双机中转部署可选)。 |
| `port` | `8722` | 面板的 HTTP 端口。 |
| `openBrowser` | `true` | 启动时是否自动开浏览器。`--no-open` 可覆盖。 |
| `apiToken` | — | 非本机访问 API 所需的 Bearer 令牌。**`role: "relay"` 时必填。** |
| `peerName` | `""` | 对端机器的显示名。留空则隐藏对端卡片。 |
| `peerApiBase` | `""` | 例如 `http://100.x.y.z:8722`。留空即单机模式。 |
| `pollIntervalMs` | `5000` | 前端刷新间隔。线路由监督器每 15 秒重探一次。 |
| `sshConnectTimeout` | `10` | 秒，传给 `ssh -o ConnectTimeout`。 |
| `bannerTimeoutMs` | `4000` | 探测线路时等待 `SSH-2.0-…` 横幅的超时。 |
| `sshUser` | — | 跳板机 → 节点这一跳使用的用户名。同时用来判断**「我是谁」**：与它同名的占用者会被置顶并高亮。 |
| `nodePort` | `22` | GPU 节点上的 SSH 端口。 |
| `shareableFreeMB` | `8192` | 剩余显存达到这个值…… |
| `shareableMaxUtil` | `40` | ……**且**利用率低于这个百分比时，该卡标记为**可共享**。 |
| `forward.listenPort` | `8822` | 仅中转机：本地监听端口。 |
| `forward.target` / `.targetPort` | — | 仅中转机：端口转发的目标。 |
| `routes.direct` / `routes.relay` | — | `{ probeHost, probePort, jump, label? }`。`jump` 是 **ssh 别名**。`label` 可选，不填则由界面使用自带的翻译名称。 |
| `nodes[]` | — | `{ name, ip, gpuModel?, gpuCount?, user?, port? }`。`ip` 必须是**跳板机**能访问到的地址。`gpuCount` 只用于预先撑出骨架，真实数量以采集到的数据为准。 |

节点级的 `user` 和 `port` 会覆盖全局的 `sshUser` / `nodePort`。

### 命令行

```bash
node agent.js                      # 使用 config.json
node agent.js config.relay.json    # 使用其他配置文件
node agent.js --demo               # 假数据，不走 SSH
node agent.js --no-open            # 不自动打开浏览器
node agent.js --forward status     # 仅中转机：查看端口转发是否开启
node agent.js --forward off        # 仅中转机：关闭端口转发
```

## 双机中转部署（可选）

如果你能直接访问集群，整节可以跳过。

它解决的问题是：你人在外面，集群只有校园网内能访问，而你在任何一端都开不了入站端口。
办法是找一台本来就在那个网络里、并且长期开机的机器——比如实验室的台式机。

```
  笔记本（任何地方）  ──Tailscale──▶  中转台式机（校园网内）  ──▶  集群
  role: "client"                      role: "relay"
  绑定 127.0.0.1                      绑定 0.0.0.0，需要管理员
  零入站端口                          所有入站 + netsh 都在这边
```

在中转机上：

1. 安装 Node.js。
2. `copy config.relay.example.json config.relay.json`，把 `apiToken` 设成和客户端
   **完全一致**的值。
3. 运行 `setup-relay-ssh.ps1`——它会生成密钥、按你的配置写好 ssh 别名、修复
   Windows 的 ACL 权限，并打印出公钥交给集群管理员。
4. 等 `ssh <你的跳板别名> hostname` 能通之后，双击 `start-relay.bat`。它会自动提权，
   并把 API 端口限制为只允许 Tailscale 网段（`100.64.0.0/10`）访问。

在客户端把 `peerName` 和 `peerApiBase` 指向中转机即可。

之后界面上的 **转发** 按钮会去开关中转机上的 `netsh portproxy` 规则，也就是打开或
关闭「从你的 tailnet 到集群」这条路。两台机器还会在*本机资源*视图里互相显示
CPU / 内存。

> [!IMPORTANT]
> `netsh portproxy` 是 **Windows 的持久化系统设置，不属于本进程**。
> 关闭面板**不会**关掉转发，而且面板一关，那个按钮也就够不着了。
> 请用命令行关闭：
> ```
> node agent.js config.relay.json --forward off
> ```

## 配套 skill：`gpu-job-planner`

看见有卡空着只解决了一半问题。另一半是任务被扔上去时**没有按这张卡的容量去调**
——一张 40GB 的卡上跑着占 7GB、利用率 4% 的任务，比它满载还糟：别人用不了，而它
自己几乎什么也没干。

[`skills/gpu-job-planner/`](skills/gpu-job-planner/) 是一个
[Agent Skill](https://agentskills.io/specification)，给编码智能体（Claude Code
及兼容工具）用来闭合这个环：

- 从本面板的 `/api/cluster` 读实时状态，面板没开就退回 `ssh` + `nvidia-smi`
- 优先更快的硅（带安静租户的 A100 胜过完全空着的 V100），再按**剩余显存**
  排序，而不是按「上面有没有人」；多卡选择限定在同一节点，且设备号按升序给出
- 按实际拿到的显存反推 batch size / 精度，目标吃掉其中约 75%
- **启动后回查**利用率是否真的上去了，没上去就给出诊断清单
- 拿不准就停：读不到可用情况、或没有位置放得下时，脚本以非零退出码结束，
  并明确要求智能体报告「任务被阻塞」，而**不是编造实验结果**

两个脚本单独用也可以，不需要智能体：

```bash
python skills/gpu-job-planner/scripts/gpu_pick.py --need-gb 30 --gpus 4
python skills/gpu-job-planner/scripts/gpu_verify.py --node node3 --gpus 0,2,3,6
```

给 Claude Code 安装：把这个目录拷进 `~/.claude/skills/` 即可。

这个 skill 并不依赖本面板——设好 `$GPU_NODES`（或
`~/.config/gpu-job-planner/nodes`）后，它靠 `ssh` + `nvidia-smi` 就能在任何集群
上工作。它同时以独立仓库发布在
[zj-yzj/gpu-job-planner](https://github.com/zj-yzj/gpu-job-planner)，那边的
`scripts/` 和 `references/` 与本目录保持逐字节一致。

## API

| 接口 | 方法 | 返回 |
|---|---|---|
| `/api/cluster` | GET | 节点列表、每张卡的状态、当前线路、时间戳。 |
| `/api/local` | GET | 本机 CPU / 内存 / 角色。 |
| `/api/peer` | GET | 对端机器的指标（如已配置）。 |
| `/api/peer-push` | POST | 客户端 → 中转机的指标推送。 |
| `/api/forward` | GET | 端口转发状态。 |
| `/api/forward/start` \| `/stop` | POST | 开关端口转发（仅中转机）。 |

来自 `127.0.0.1` 的请求免令牌；其余请求都需要
`Authorization: Bearer <apiToken>`。

## 安全说明

这个工具握着一个共享集群的 SSH 访问权，所以有必要把威胁模型讲清楚。

- **本机免鉴权是有防护的。** 来自 `127.0.0.1` 的请求跳过令牌检查，这样你自己的
  浏览器才能直接用。这个豁免由两层检查守住：`Host` 头校验（防 DNS 重绑定——
  攻击者把自己的域名解析到 `127.0.0.1`，就能让他的网页读到你的数据），
  以及 `Sec-Fetch-Site` / `Origin` 校验（防 CSRF——跨站表单 POST 属于「简单请求」，
  不触发 CORS 预检，否则它能直接打到 `/api/forward/start`）。
- **令牌比较是常量时间的**（`crypto.timingSafeEqual`）。
- **中转机遇到占位符令牌会拒绝启动。** 它绑定的是 `0.0.0.0`，而
  `'Bearer ' + ''` 会让空令牌通过鉴权——那等于把这台机器变成一个无鉴权的
  远程控制端点。请生成一个真的。
- **限制中转机的入站端口。** `start-relay.bat` 只允许 `100.64.0.0/10` 访问 API 端口。
  如果你不用 Tailscale，请自行调整这条规则——否则这个端口对该机器所连的
  每一个网络都是可达的。
- **端口转发的生命周期长于面板本身。** 见上面的提示框。用
  `node agent.js config.relay.json --forward status` 随时核查。
- **无人值守自动化必须用空密码 SSH 密钥。** 这是本设计里真正的风险所在：
  谁控制了这台机器，谁就控制了那个集群账号。请开启全盘加密，
  不要把它跑在你不信任的机器上。
- **你的配置文件是机密。** `config.json` 里有令牌、用户名和集群地址。`.gitignore`
  已经把除示例外的所有 `config*.json` 挡在 git 之外——不要绕过它。
- **不向任何地方发送数据。** 无遥测、无第三方请求、无 CDN。集群数据只走你自己的
  SSH 连接，不会离开你的机器。

## 故障排查

| 现象 | 原因与处理 |
|---|---|
| 界面显示「连不上后端」 | Node 进程挂了或压根没启动。看那个终端窗口。 |
| 某个节点显示「节点离线」 | 跳板机到该节点的 `ssh` 不通。用 `ssh <跳板机> ssh <节点IP> hostname` 验证。其他节点不受影响。 |
| 全部节点离线 +「无可用线路」 | 两条线路都没回 SSH 横幅。检查 VPN，以及 `probeHost:probePort` 是否正确。 |
| 某节点「采集超时」 | 满载节点上属正常现象——`nvidia-smi` 可能要几十秒。它会自动重试。 |
| 启动时报配置错误 | 进程会明确打印哪里不对然后退出。Windows 上启动脚本会暂停，方便你看清。 |
| 占用者显示 `(unknown)` | 进程属主解析不出来，通常是容器命名空间里的 PID。 |
| ssh 报 `Bad owner or permissions` | Windows 上 `~/.ssh` 的 ACL 问题，`setup-relay-ssh.ps1` 会修。 |
| 转发开关点了没反应 | `netsh` 需要管理员权限。用会自动提权的 `start-relay.bat` 启动中转机。 |

## 环境要求

- **你的机器：** Node.js ≥ 18（用到了内置 `fetch`）。Windows、macOS 或 Linux 均可。
- **集群节点：** 有 `bash`、`nvidia-smi`、`ps`，以及 `nproc` / `free`。仅此而已——
  不需要安装任何东西。
- **中转机**（可选）：Windows，因为要用 `netsh portproxy`。

## 参与贡献

欢迎提 Issue 和 PR。这个项目刻意保持很小——一个后端文件、一个前端文件、没有构建
步骤——也请帮忙维持这一点：

- **不引入运行时依赖。** 如果一个功能需要装包，那它多半不属于这里。
- **加一种语言**只需要在 `public/index.html` 的 `I18N` 对象里加一个键，
  再加一个 `<button data-lang="…">`。仅此而已。
- 改完请用 `node agent.js --demo` 验证，它覆盖了所有卡片状态。

## 许可证

[MIT](LICENSE) © zj-yzj

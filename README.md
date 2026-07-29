<div align="center">

# GPU Cluster Dashboard

**Agentless, dependency-free GPU monitoring for shared multi-node clusters.**
One SSH connection. One HTML file. Nothing installed on the cluster.

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Node](https://img.shields.io/badge/node-%E2%89%A518-brightgreen.svg)](https://nodejs.org/)
[![Dependencies](https://img.shields.io/badge/dependencies-0-success.svg)](package.json)
[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20macOS%20%7C%20Linux-lightgrey.svg)](#requirements)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-orange.svg)](#contributing)

**English** · [简体中文](README.zh-CN.md)

<img src="docs/screenshot.png" alt="GPU Cluster Dashboard screenshot" width="100%">

<sub>Screenshot from `--demo` mode. Try it yourself in 30 seconds — no cluster required.</sub>

</div>

---

## Why this exists

On a shared lab or campus GPU cluster, the question is never "what is the average
utilisation this week". It is:

> **Is there a free GPU right now, and if not — who is on it, what are they running,
> and are they actually using it?**

Answering that usually means `ssh`-ing into each node and squinting at `nvidia-smi`,
cross-referencing PIDs against `ps` to find out who the owner is. The alternative —
Prometheus + DCGM exporter + Grafana — needs an agent installed on every node, which
needs an admin who is willing to install it.

This dashboard answers the question in one glance, and installs **nothing** on the
cluster. If you can `ssh` to the cluster, you can run it.

## Features

- **Agentless.** Nothing is installed on the nodes. `collect.sh` is base64-encoded,
  piped in over stdin and executed with `bash` on the fly. No root, no daemon, no
  package manager, no admin approval.
- **One SSH connection, not N.** A single persistent pipe to the jump host; the jump
  host loops over the nodes from *inside* the cluster network. The handshake cost is
  paid once at startup instead of on every poll — which matters a lot when your link
  to the cluster goes through a relay.
- **Zero dependencies.** One `agent.js`, one `index.html`. No `npm install`, no build
  step, no lockfile to rot.
- **Who and what, not just a percentage.** Each card shows **every** occupant, the task
  name derived from the command line, and how long it has been running. Your own jobs
  are pinned to the front and highlighted — on a shared cluster you are often not the
  largest VRAM holder on a card, and a dashboard that only names the biggest allocation
  cannot answer "am I running here?".
- **Availability is a spectrum, not a boolean.** A card with 25 GB free at 0%
  utilisation is one of the best cards to use, even though someone else is on it.
  Cards are labelled **Empty** (nobody at all), **Shareable** (room to join, tunable
  via `shareableFreeMB` / `shareableMaxUtil`) or **Full**, and every card leads with
  *free* VRAM rather than making you subtract used from total.
- **Tells resident services from real jobs.** A vLLM/ComfyUI/Jupyter server marked
  `resident` is parked there indefinitely and will never free the card on its own —
  very different from a training run that will eventually finish. Waiting for the
  wrong one wastes an afternoon.
- **Detects stalled jobs.** A compute job holding >2 GB of VRAM at *exactly* 0%
  utilisation for a full 3-minute window gets a red `stalled` badge. That is a hung
  job squatting on a card, and it is invisible on a plain utilisation graph.
- **Sparkline per GPU.** A ~3-minute trend, so you can tell a genuinely saturated card
  from one that merely spikes between data-loader stalls.
- **Survives sleep and network changes.** A supervisor loop checks unconditionally
  every 15 s and rebuilds the pipe. Close the lid, change Wi-Fi, come back hours
  later — it reconnects by itself.
- **Two routes, picked automatically.** LAN-direct when you are on-site, relay when
  you are not. Liveness is decided by reading the actual `SSH-2.0-…` banner, not by a
  TCP handshake, so a VPN/TUN client that accepts every connection cannot fool it.
- **Bilingual UI.** English / 简体中文, switchable in the top-right, remembered across
  sessions. Auto-detected from your browser on first visit.

## Quick start

### Try it with no cluster (30 seconds)

```bash
git clone https://github.com/zj-yzj/gpu-cluster-dashboard.git
cd gpu-cluster-dashboard
node agent.js --demo
```

Your browser opens on `http://localhost:8722` with a fully populated fake cluster.
Nothing connects to anything.

### Point it at your own cluster

**1. Check the prerequisites.**

- Node.js **≥ 18** on your machine (nothing on the cluster).
- Passwordless `ssh` to a jump host that can reach the GPU nodes:
  ```bash
  ssh my-jump-host hostname     # must work without a password prompt
  ```
  If it asks for a password, set up key auth first — on Windows,
  [`setup-relay-ssh.ps1`](setup-relay-ssh.ps1) does it for you.
- The jump host can `ssh` to each GPU node, and `nvidia-smi` works there.

**2. Create your config.**

```bash
cp config.example.json config.json          # Windows: copy config.example.json config.json
node -e "console.log(require('crypto').randomBytes(24).toString('hex'))"   # paste into apiToken
```

Edit `config.json`:

```jsonc
{
  "sshUser": "your-cluster-username",
  "routes": {
    // "jump" is an ssh alias from your ~/.ssh/config
    "direct": { "probeHost": "10.0.0.10", "probePort": 22, "jump": "my-jump-host" }
  },
  "nodes": [
    // "ip" must be reachable FROM THE JUMP HOST, not from your laptop
    { "name": "node1", "ip": "192.168.10.1", "gpuModel": "V100-32GB", "gpuCount": 8 },
    { "name": "node2", "ip": "192.168.10.2", "gpuModel": "A100-40GB", "gpuCount": 4 }
  ]
}
```

**3. Run it.**

| Platform | Command |
|---|---|
| Windows | double-click `start.bat`, or `node agent.js` |
| macOS / Linux | `./start.sh`, or `node agent.js` |

The browser opens automatically. Close the terminal window to stop.

## How it works

The interesting part is the collector. A naive implementation opens one SSH connection
per node per poll; at a 5-second interval through a relay, you spend most of your time
in TCP and SSH handshakes. Instead:

```
 your machine                              cluster jump host                GPU nodes
┌────────────────────────────┐            ┌───────────────────────┐
│                            │            │                       │   ssh   ┌──────────┐
│   browser  ⇄  agent.js     │            │  one bash loop        │────────▶│  node1   │
│                  │         │            │  PER NODE, running    │         │ nvidia-  │
│                  │         │  ONE ssh   │  concurrently         │         │   smi    │
│                  └─────────┼───────────▶│                       │         └──────────┘
│                            │            │  output serialised    │   ssh   ┌──────────┐
│  stdin  → collect.sh (b64) │            │  with flock so frames │────────▶│  node2   │
│  stdout ← @@@NODE frames   │◀───────────│  never interleave     │         └──────────┘
└────────────────────────────┘            └───────────────────────┘
```

1. `agent.js` opens **one** `ssh <jump-host> bash -s` and keeps stdin open.
2. It writes a generated script that spawns **one independent loop per node**. A node
   whose `nvidia-smi` takes 30 s (which happens when it is saturated) never holds back
   the others — the naive sequential version is only as fast as its slowest node.
3. Each loop runs `collect.sh` on its node via base64+stdin, then prints a framed
   block. `flock` serialises the writes so concurrent frames cannot interleave.
4. `agent.js` splits the stream on `@@@ENDNODE` and parses each frame independently.
5. A **supervisor** runs every 15 s. It is the only thing allowed to restart the pipe,
   and it decides from state (`is the process gone? is the newest frame older than
   40 s? did the route change?`) rather than from event callbacks — which is why it
   recovers reliably after the machine sleeps.

`collect.sh` calls `nvidia-smi` exactly twice per node per cycle (once for the GPUs,
once for the compute apps) and derives the process list from PIDs it already has, to
keep its footprint on a shared machine negligible.

## Configuration

All keys live in `config.json` (see [`config.example.json`](config.example.json)).

| Key | Default | Meaning |
|---|---|---|
| `role` | `"client"` | `"client"` binds `127.0.0.1`; `"relay"` binds `0.0.0.0`. See [two-machine setup](#two-machine-relay-setup-optional). |
| `port` | `8722` | HTTP port for the dashboard. |
| `openBrowser` | `true` | Open a browser on startup. `--no-open` overrides it. |
| `apiToken` | — | Bearer token for non-loopback API access. **Required for `role: "relay"`.** |
| `peerName` | `""` | Display name of the other machine. Empty ⇒ the peer card is hidden. |
| `peerApiBase` | `""` | e.g. `http://100.x.y.z:8722`. Empty ⇒ single-machine mode. |
| `pollIntervalMs` | `5000` | Browser refresh interval. Routes are re-probed by the supervisor every 15 s. |
| `sshConnectTimeout` | `10` | Seconds, passed to `ssh -o ConnectTimeout`. |
| `bannerTimeoutMs` | `4000` | How long to wait for the `SSH-2.0-…` banner when probing a route. |
| `sshUser` | — | Username used for the jump-host → node hops. Doubles as **"who am I"**: occupants matching it are pinned to the front of the card and highlighted. |
| `nodePort` | `22` | SSH port on the GPU nodes. |
| `shareableFreeMB` | `8192` | A card is labelled **Shareable** when at least this much VRAM is free… |
| `shareableMaxUtil` | `40` | …*and* its utilisation is below this percentage. |
| `forward.listenPort` | `8822` | Relay only: local port to listen on. |
| `forward.target` / `.targetPort` | — | Relay only: where the port proxy forwards to. |
| `routes.direct` / `routes.relay` | — | `{ probeHost, probePort, jump, label? }`. `jump` is an **ssh alias**. `label` is optional — omit it and the UI uses its own translated name. |
| `nodes[]` | — | `{ name, ip, gpuModel?, gpuCount?, user?, port? }`. `ip` must be reachable **from the jump host**. `gpuCount` only pre-sizes the skeleton; the real count comes from the data. |

Per-node `user` and `port` override the global `sshUser` / `nodePort`.

### Command line

```bash
node agent.js                      # use config.json
node agent.js config.relay.json    # use a different config
node agent.js --demo               # fake data, no SSH
node agent.js --no-open            # do not launch a browser
node agent.js --forward status     # relay only: is the port proxy on?
node agent.js --forward off        # relay only: turn it off
```

## Two-machine relay setup (optional)

Skip this section entirely if you can reach your cluster directly.

The problem it solves: you are off-site, the cluster is only reachable from the campus
network, and you cannot open an inbound port anywhere. The answer is a machine that is
already inside that network and stays on — a desktop in the lab.

```
  laptop (anywhere)  ──Tailscale──▶  relay desktop (on campus)  ──▶  cluster
  role: "client"                      role: "relay"
  binds 127.0.0.1                     binds 0.0.0.0, needs admin
  zero inbound ports                  all inbound + netsh lives here
```

On the relay:

1. Install Node.js.
2. `copy config.relay.example.json config.relay.json` and set `apiToken` to **exactly
   the same value** as the client's.
3. Run `setup-relay-ssh.ps1` — it generates a key, writes the ssh alias from your
   config, fixes the Windows ACLs, and prints the public key to hand to your cluster
   admin.
4. Once `ssh <your-jump-alias> hostname` works, double-click `start-relay.bat`. It
   self-elevates and restricts the API port to the Tailscale CGNAT range
   (`100.64.0.0/10`).

On the client, set `peerName` and `peerApiBase` to point at the relay.

The **Forward** button then toggles a `netsh portproxy` rule on the relay, opening or
closing the path from your tailnet to the cluster. Both machines show each other's
CPU/memory in the *This machine* view.

> [!IMPORTANT]
> `netsh portproxy` is a **persistent Windows setting, not a child of this process**.
> Closing the dashboard does **not** turn forwarding off, and once the dashboard is
> closed the button is no longer reachable. Turn it off from the command line:
> ```
> node agent.js config.relay.json --forward off
> ```

## Companion skill: `gpu-job-planner`

Seeing that a card is free is half the problem. The other half is that jobs get
launched onto it without being sized for it — a 40 GB card holding a 7 GB job at
4% utilisation is *worse* than a busy one, because it is unavailable to everyone
else and doing almost nothing.

[`skills/gpu-job-planner/`](skills/gpu-job-planner/) is an
[Agent Skill](https://agentskills.io/specification) that closes that loop for
coding agents (Claude Code and compatible tools):

- reads live state from this dashboard's `/api/cluster`, falling back to
  `ssh` + `nvidia-smi` when the dashboard is not running
- picks the fastest usable silicon first (an A100 holding a quiet co-tenant
  beats an empty V100), then ranks by **free VRAM** — not by "is anybody on
  it" — and keeps multi-GPU picks on one node with devices in ascending order
- sizes batch/precision to the memory actually allocated, targeting ~75% of it
- **verifies after launch** that utilisation really rose, and diagnoses it when
  it did not
- stops rather than guessing: if availability cannot be read, or nothing fits,
  it exits non-zero and the agent is instructed to report the task as blocked
  instead of inventing results

The two scripts are useful on their own, no agent required:

```bash
python skills/gpu-job-planner/scripts/gpu_pick.py --need-gb 30 --gpus 4
python skills/gpu-job-planner/scripts/gpu_verify.py --node node3 --gpus 0,2,3,6
```

To install it for Claude Code, copy the directory into `~/.claude/skills/`.

The skill does not require this dashboard — with `$GPU_NODES` (or
`~/.config/gpu-job-planner/nodes`) set it runs on plain `ssh` + `nvidia-smi`
against any cluster. It is also published standalone at
[zj-yzj/gpu-job-planner](https://github.com/zj-yzj/gpu-job-planner); the
`scripts/` and `references/` there are kept byte-identical to this directory.

## API

| Endpoint | Method | Returns |
|---|---|---|
| `/api/cluster` | GET | Node list, per-GPU state, current route, timestamp. |
| `/api/local` | GET | This machine's CPU / memory / role. |
| `/api/peer` | GET | The other machine's metrics, if configured. |
| `/api/peer-push` | POST | Client → relay metrics push. |
| `/api/forward` | GET | Port-proxy state. |
| `/api/forward/start` \| `/stop` | POST | Toggle the port proxy (relay only). |

Requests from `127.0.0.1` need no token; everything else needs
`Authorization: Bearer <apiToken>`.

## Security

This tool holds SSH access to a shared cluster, so the threat model is worth stating
plainly.

- **The loopback exemption is guarded.** Requests from `127.0.0.1` skip the token so
  your own browser just works. That exemption is protected by a `Host` header check
  (against DNS rebinding, where an attacker's page resolves their domain to
  `127.0.0.1` to read your data) and a `Sec-Fetch-Site` / `Origin` check (against
  CSRF, where a cross-site form POST would otherwise reach `/api/forward/start`,
  because a form POST is a "simple request" and triggers no CORS preflight).
- **Token comparison is constant-time** (`crypto.timingSafeEqual`).
- **A relay refuses to start with a placeholder token.** It binds `0.0.0.0`, and
  `'Bearer ' + ''` would otherwise authenticate an empty token — turning the machine
  into an unauthenticated remote control. Generate a real one.
- **Restrict the relay's inbound port.** `start-relay.bat` allows the API port only
  from `100.64.0.0/10`. If you are not on Tailscale, adjust that rule — otherwise the
  port is reachable from every network the machine is attached to.
- **Port forwarding outlives the dashboard.** See the note above. Audit it with
  `node agent.js config.relay.json --forward status`.
- **Unattended automation needs a passphrase-less SSH key.** That is the real risk in
  this design: whoever controls the machine controls the cluster account. Use full-disk
  encryption, and do not run this on a machine you do not trust.
- **Your config is secret.** `config.json` holds your token, username and cluster
  addresses. `.gitignore` keeps every `config*.json` except the examples out of git —
  do not defeat it.
- **Nothing is sent anywhere.** No telemetry, no third-party requests, no CDN. Cluster
  data travels over your SSH connection and never leaves your machines.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `Backend unreachable` in the UI | The Node process died or was never started. Check the terminal window. |
| One node shows *Node offline* | That node's `ssh` from the jump host is failing. Verify with `ssh <jump> ssh <node-ip> hostname`. Other nodes are unaffected. |
| Every node offline, *No route* | Neither route answered with an SSH banner. Check the VPN, and that `probeHost:probePort` is correct. |
| *Collection timed out* on one node | Normal on a saturated node — `nvidia-smi` can take tens of seconds. It retries by itself. |
| Config errors on startup | The process prints exactly what is wrong and exits. On Windows the launcher pauses so you can read it. |
| Occupant shows `(unknown)` | The process owner could not be resolved, usually a container-namespaced PID. |
| `Bad owner or permissions` from ssh | Windows ACLs on `~/.ssh`. `setup-relay-ssh.ps1` fixes them. |
| Port forwarding will not toggle | `netsh` needs Administrator. Start the relay with `start-relay.bat`, which self-elevates. |

## Requirements

- **Your machine:** Node.js ≥ 18 (uses the built-in `fetch`). Windows, macOS or Linux.
- **Cluster nodes:** `bash`, `nvidia-smi`, `ps`, and one of `nproc` / `free`. That is
  all — no installation.
- **Relay machine** (optional): Windows, for `netsh portproxy`.

## Contributing

Issues and PRs are welcome. The codebase is deliberately small — one backend file, one
frontend file, no build step — so please keep it that way:

- **No runtime dependencies.** If it needs a package, it probably does not belong here.
- **Adding a language** means adding one key to the `I18N` object in
  `public/index.html` and one `<button data-lang="…">`. Nothing else.
- Test your change against `node agent.js --demo`, which exercises every card state.

## License

[MIT](LICENSE) © zj-yzj

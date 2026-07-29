#!/usr/bin/env python3
"""Check whether a just-launched job is actually using the GPUs it was given.

"The job started" and "the job is using the card" are different claims, and only
the second one matters. A process can sit on 30 GB of VRAM at 3% utilisation for
hours because its dataloader is the bottleneck, its batch is far too small, or it
is silently running on CPU. Reporting such a run as working is the single most
common way a GPU ends up "used a little bit" and nobody notices.

Exit codes:
    0  the cards are being used (mean utilisation >= --min-util)
    1  a job is resident but the cards are underused -- diagnose before moving on
    2  nothing is running on those cards at all
    3  state could not be read

Examples
--------
    python gpu_verify.py --node node3 --gpus 0,1
    python gpu_verify.py --node node1 --gpus 7 --seconds 180 --min-util 50
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.request

DEFAULT_API = os.environ.get("GPU_DASHBOARD_API", "http://localhost:8722/api/cluster")


def read_api(api, node, want, timeout=6):
    """Use the dashboard's rolling utilisation history if it is available.

    The backend already keeps a ~2 minute sliding window per card, so this gives
    a windowed answer immediately instead of sampling for two more minutes.
    """
    with urllib.request.urlopen(api, timeout=timeout) as r:
        data = json.loads(r.read().decode("utf-8"))
    if data.get("demo"):
        raise RuntimeError("dashboard is in --demo mode; its numbers are fake")
    nd = (data.get("nodes") or {}).get(node)
    if not nd or not nd.get("online"):
        raise RuntimeError("node %r is not online in the dashboard" % node)
    out = {}
    for g in nd.get("gpus") or []:
        if g.get("index") in want:
            hist = [h for h in (g.get("hist") or []) if isinstance(h, (int, float))]
            out[g["index"]] = {
                "samples": hist or [g.get("util", 0)],
                "mem_used_mb": g.get("memUsed", 0),
                "mem_total_mb": g.get("memTotal", 0),
                "users": [u.get("user") for u in (g.get("users") or [])],
                "stalled": bool(g.get("stalled")),
            }
    missing = want - set(out)
    if missing:
        raise RuntimeError("dashboard has no GPU %s on %s"
                           % (",".join(str(m) for m in sorted(missing)), node))
    return out, "dashboard history (~2 min window)"


def read_ssh(node, want, seconds, interval=5):
    """Fallback: poll nvidia-smi over ssh for the requested window."""
    query = ("nvidia-smi --query-gpu=index,utilization.gpu,memory.used,memory.total "
             "--format=csv,noheader,nounits")
    out = {i: {"samples": [], "mem_used_mb": 0, "mem_total_mb": 0,
               "users": None, "stalled": False} for i in want}
    deadline = time.time() + seconds
    rounds = 0
    while time.time() < deadline:
        r = subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15",
                            node, query], capture_output=True, text=True, timeout=60)
        if r.returncode != 0:
            raise RuntimeError("ssh %s failed: %s" % (node, r.stderr.strip()[:150]))
        for line in r.stdout.splitlines():
            p = [x.strip() for x in line.split(",")]
            if len(p) < 4:
                continue
            try:
                idx, util, used, total = int(p[0]), int(p[1]), int(p[2]), int(p[3])
            except ValueError:
                continue
            if idx in out:
                out[idx]["samples"].append(util)
                out[idx]["mem_used_mb"] = used
                out[idx]["mem_total_mb"] = total
        rounds += 1
        if time.time() < deadline:
            time.sleep(interval)
    if not rounds:
        raise RuntimeError("no samples collected")
    return out, "ssh polling (%ds)" % seconds


DIAGNOSIS = """
Utilisation is low while memory is held. Work through these in order -- the
first two explain most cases:

1. Dataloader starvation (most common). The GPU finishes each batch before the
   next one is ready, so it idles between steps.
     - check: is host CPU pinned at 100% on a few cores while the GPU sawtooths?
     - fix:   num_workers=8..16, pin_memory=True, persistent_workers=True,
              prefetch_factor=4; move decode/augment off the hot path.

2. Batch too small. A card sized for 40 GB running a batch that needs 6 GB will
   never saturate, no matter how fast the input pipeline is.
     - check: torch.cuda.max_memory_allocated() vs the card's capacity
     - fix:   raise batch size (or seq length) until peak memory reaches roughly
              75% of what you were allocated; see references/sizing.md.

3. Synchronisation in the training loop. .item(), .cpu(), print(), or an
   assertion every step forces the GPU to drain its queue.
     - fix:   accumulate metrics on-device, log every N steps, not every step.

4. Evaluation or checkpointing inline with training, on CPU.

5. Small model + DDP: gradient all-reduce dominates, so ranks wait on each other.
     - fix:   fewer, larger ranks; gradient accumulation; bucket_cap_mb tuning.

6. Actually running on CPU. Verify the tensors are on cuda -- a silent
   fallback looks exactly like a very slow job.
"""


def main():
    ap = argparse.ArgumentParser(description="Verify a launched job is really using its GPUs.")
    ap.add_argument("--node", required=True)
    ap.add_argument("--gpus", required=True, help="comma-separated physical indices, e.g. 0,1")
    ap.add_argument("--min-util", type=int, default=30,
                    help="mean utilisation considered healthy (default 30)")
    ap.add_argument("--seconds", type=int, default=90,
                    help="sampling window for the ssh fallback (default 90)")
    ap.add_argument("--api", default=DEFAULT_API,
                    help="dashboard API URL (or set $GPU_DASHBOARD_API)")
    args = ap.parse_args()

    want = set()
    for tok in args.gpus.split(","):
        tok = tok.strip()
        if tok:
            want.add(int(tok))

    try:
        try:
            stats, source = read_api(args.api, args.node, want)
        except Exception as api_err:
            print("dashboard unusable (%s); falling back to ssh polling for %ds"
                  % (api_err, args.seconds), file=sys.stderr)
            stats, source = read_ssh(args.node, want, args.seconds)
    except Exception as e:
        print("CANNOT VERIFY: %s" % e, file=sys.stderr)
        print("\nSTOP. Do not claim the job is training. Report it as unverified.",
              file=sys.stderr)
        return 3

    print("source: %s\n" % source)
    worst_mean = None
    any_resident = False
    for idx in sorted(stats):
        s = stats[idx]
        samples = s["samples"] or [0]
        mean = sum(samples) / len(samples)
        peak = max(samples)
        mem_pct = (100.0 * s["mem_used_mb"] / s["mem_total_mb"]) if s["mem_total_mb"] else 0
        resident = s["mem_used_mb"] > 1024
        any_resident = any_resident or resident
        worst_mean = mean if worst_mean is None else min(worst_mean, mean)
        who = "" if s["users"] is None else "  users: %s" % (", ".join(s["users"]) or "none")
        print("  GPU%-2d  util mean %5.1f%%  peak %3d%%   VRAM %.1f/%.1f GB (%.0f%%)%s%s"
              % (idx, mean, peak, s["mem_used_mb"] / 1024, s["mem_total_mb"] / 1024,
                 mem_pct, who, "  [STALLED]" if s["stalled"] else ""))

    print()
    if not any_resident:
        print("NOTHING IS RUNNING on those cards (no meaningful VRAM held).")
        print("The launch did not take. Check the job's log before anything else;")
        print("do not report training as started.")
        return 2

    if worst_mean is not None and worst_mean < args.min_util:
        print("UNDERUSED: quietest card averages %.1f%%, below the %d%% bar."
              % (worst_mean, args.min_util))
        print(DIAGNOSIS)
        return 1

    print("HEALTHY: every card averages at least %d%% utilisation." % args.min_util)
    return 0


if __name__ == "__main__":
    sys.exit(main())

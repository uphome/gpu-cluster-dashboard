---
name: gpu-job-planner
description: Plan and launch GPU jobs on a shared multi-node cluster so they actually fill the cards they are given. Reads live availability (a gpu-cluster-dashboard API, or ssh + nvidia-smi), picks cards by free VRAM rather than by "is anyone on it", sizes batch and precision to the memory actually allocated, launches single- or multi-GPU correctly, and verifies after launch that utilisation really rose. Presents ranked candidate placements so the user can choose -- reserved capacity is a social convention the cluster state cannot show. Use when about to run training, fine-tuning, evaluation or inference on a remote GPU cluster; when deciding which GPU to use; when a job holds VRAM at low utilisation; or when a card looks busy but the work is not progressing.
license: MIT
compatibility: Requires python3 and ssh access to the cluster. Uses a gpu-cluster-dashboard API when one is reachable ($GPU_DASHBOARD_API, default http://localhost:8722/api/cluster), otherwise falls back to ssh + nvidia-smi against the nodes in --ssh, $GPU_NODES, or ~/.config/gpu-job-planner/nodes.
metadata:
  version: "2.0"
---

# Planning GPU jobs on a shared cluster

Two failures this skill exists to prevent:

1. **Guessing.** Launching on `cuda:0` without looking, landing on a card someone
   else is saturating, or reporting results from a job that never ran.
2. **Underfilling.** Putting a job that needs 7 GB on a 40 GB card and calling it
   done. The card is now unavailable to everyone else and mostly idle.

The second one is quiet and therefore common. A job that *runs* is not a job that
*uses the hardware*.

## Hard rules

- **Never launch without reading live cluster state first.** Not "usually GPU 3
  is free". Read it.
- **If availability cannot be determined, STOP.** `scripts/gpu_pick.py` exits 3.
  Report the task as blocked and say why. Do not launch anything, and never
  fabricate, estimate, or "illustrate" experiment results you did not produce.
- **If no placement fits, STOP.** Exit 2. Do not fall back to an arbitrary card.
  Report what is available and let the user decide to wait or shrink the job.
- **The user picks the card; the script only ranks.** Reserved capacity ("the
  A100s are promised to a labmate tonight") is a social convention no cluster
  state can show. Present the candidates with their trade-offs and let the
  user choose; take #1 without asking only when the user has already told you
  to just pick.
- **Never report a job as running until `scripts/gpu_verify.py` has confirmed it.**
  "Launched" and "training" are different claims.
- **Leave headroom on shared cards.** See [Sharing etiquette](#sharing-etiquette).

## Workflow

### 1. Estimate the footprint before looking for a card

You cannot ask for a placement without a number. Work out roughly how much VRAM
one process needs:

| Job | Rough VRAM |
|---|---|
| Full fine-tune, AdamW, mixed precision | **~16 bytes × params** + activations |
| LoRA / QLoRA fine-tune | ~2 bytes × params (frozen base) + activations |
| Inference, bf16 | ~2 bytes × params + KV cache |

So a 7B full fine-tune needs ~112 GB before activations and will not fit on one
40 GB card; the same model with LoRA needs ~14 GB and fits comfortably.

Details, including how activations scale and how to pick a batch size:
[references/sizing.md](references/sizing.md).

If you genuinely cannot estimate, measure: run one step at batch size 1, read
`torch.cuda.max_memory_allocated()`, then plan from that.

Or let the picker do this arithmetic for you: `--params 7B --task lora`
applies the table above (with a safety margin) and goes straight to the
candidate list. The estimate is still an estimate -- confirm with
`torch.cuda.max_memory_allocated()` once the job runs.

### 2. Get ranked candidates from live state

```bash
python scripts/gpu_pick.py --need-gb 20            # one card
python scripts/gpu_pick.py --params 7B --task lora # estimate the need for me
python scripts/gpu_pick.py --need-gb 30 --gpus 4   # four cards, same node
python scripts/gpu_pick.py --need-gb 20 --ssh node1,node2,node3   # no dashboard
```

It prints the top candidates (default 5, `--top N`), ranked: faster silicon
first (an A100 holding a quiet co-tenant outranks a completely empty V100 --
the same job finishes 2-3x sooner), then empty cards, then quiet ones, then
roomy ones; multi-GPU picks stay on a single node; devices come out in
ascending order; and it never plans into the reserve it keeps for existing
tenants. #1 is marked RECOMMENDED, with each candidate's own VRAM budget.

**Present the candidates to the user and let them choose.** The user may know
things the cluster cannot show -- a card promised to someone tonight, a job
about to start. Only take #1 silently when the user has already said to.

**A card with other people on it is often the right answer.** "Occupied" and
"unusable" are different: a card holding 6 GB at 0% utilisation has both the
memory and the compute you need. Do not filter to empty cards only — that habit
is why clusters look full while sitting idle.

Read the exit code:

| Code | Meaning | What to do |
|---|---|---|
| 0 | candidates found | continue to step 3 |
| 2 | cluster readable, nothing fits | STOP, report options |
| 3 | cluster state unknown | STOP, report blocked |

### 3. Size the job to what you were allocated

This is the step that is usually skipped, and it is the whole point.

`gpu_pick.py` prints a **budget** per candidate — the VRAM you may use on the
tightest card of the one the user chose.
Tune the job so peak memory lands at roughly **75% of that budget**:

- raise batch size (activations scale close to linearly with it)
- raise sequence length / resolution if the task allows
- switch to bf16/AMP if still in fp32 — halves weights and activations
- use gradient accumulation only to reach an effective batch you cannot fit;
  it does not increase utilisation on its own

Then verify the number rather than trusting it: `torch.cuda.max_memory_allocated()`
after a few steps.

Do not silently keep a default batch size from a tutorial. That default was
written for whatever card the author had.

### 4. Launch

Always pin the devices and always detach long jobs.

```bash
# single card
ssh node1 'cd ~/work && CUDA_VISIBLE_DEVICES=7 \
    nohup python train.py --batch-size 64 > train.log 2>&1 &'

# multi-GPU, same node
ssh node3 'cd ~/work && CUDA_VISIBLE_DEVICES=0,2,3,6 \
    nohup torchrun --standalone --nproc_per_node 4 train.py > train.log 2>&1 &'
```

- Write outputs to shared storage, not to a node-local path, so a network change
  or a different node does not lose them.
- `--nproc_per_node` must equal the number of devices listed.
- Multi-GPU only helps if the model or batch is large enough that compute
  dominates gradient synchronisation. For a small model, four ranks can be
  *slower* than one. If in doubt, one card filled properly beats four cards at
  20%.

### 5. Verify — not optional

```bash
python scripts/gpu_verify.py --node node3 --gpus 0,2,3,6
```

| Code | Meaning | What to do |
|---|---|---|
| 0 | cards are genuinely busy | report success, with the numbers |
| 1 | VRAM held but utilisation low | diagnose before reporting anything |
| 2 | nothing running | the launch failed; read `train.log` |
| 3 | could not verify | report as unverified, never as working |

Exit 1 is the case this skill was written for. The script prints an ordered
checklist; the first two entries — dataloader starvation and too-small batch —
explain most occurrences. Full diagnosis:
[references/low-utilization.md](references/low-utilization.md).

## Sharing etiquette

On a shared cluster the cost of a mistake lands on somebody else, hours later.

- **Leave headroom.** `gpu_pick.py` reserves 4 GB by default. PyTorch's caching
  allocator grows on demand, so a co-tenant that holds 6 GB today may need 16 GB
  when it hits a larger batch or an evaluation pass. If you have taken the space
  by then, **they** OOM, not you.
- **Cap yourself on a shared card** so a runaway allocation cannot do that:

  ```python
  # 0.6 => this process may never exceed 60% of the card
  torch.cuda.set_per_process_memory_fraction(0.6)
  ```

- **Prefer an empty card when one exists within the same silicon class**, even
  if a shared card ranks higher on raw free memory. Two jobs on one card
  time-slice; both run slower. Across classes the trade flips: time-slicing
  against a near-idle tenant on an A100 costs far less than the 2-3x you lose
  by taking an empty V100 instead.
- **Release when done.** A finished-but-not-exited process still holds its VRAM.
- **A `stalled` co-tenant is not an invitation.** A card pinned at 0% while
  holding memory is usually a hung job, and it may still wake up. Prefer another
  card, and tell the user rather than killing anything.

## When there is no dashboard

Everything still works. Tell the scripts which nodes exist, once, any of these
ways (checked in this order):

```bash
python scripts/gpu_pick.py --need-gb 20 --ssh node1,node2,node3   # per call
export GPU_NODES=node1,node2,node3                                # per shell
echo -e "node1\nnode2\nnode3" > ~/.config/gpu-job-planner/nodes   # permanent
```

A dashboard somewhere other than localhost works too:
`export GPU_DASHBOARD_API=http://head-node:8722/api/cluster`.

The only loss without a dashboard is occupant identity: `nvidia-smi` reports
PIDs, and PIDs from processes inside containers cannot be resolved to users
from the host, so occupants show as unknown.

Availability, free VRAM and utilisation are all still accurate — those come from
the driver, not from `/proc`.

## Files

- `scripts/gpu_pick.py` — read live state, rank cards, emit ranked candidate placements
- `scripts/gpu_verify.py` — confirm a launched job is using its cards
- `references/sizing.md` — VRAM arithmetic, batch-size tuning, LoRA/ZeRO choices
- `references/low-utilization.md` — why a job holds memory but does no work

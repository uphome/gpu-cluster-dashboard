# The job holds memory but the GPU is idle

`gpu_verify.py` exit 1. The card has VRAM allocated and utilisation is low. The
process is alive; something other than the GPU is the bottleneck.

Diagnose in this order. The first two cover most cases.

## 1. Dataloader starvation

The GPU finishes a batch faster than the next one can be prepared, so it waits.

**Signature.** Utilisation sawtooths — brief spikes to 90%+ separated by long
troughs near 0 — while a few host CPU cores sit pinned at 100%. In
`gpu_verify.py` output this shows as a low mean with a high peak.

**Fix.**

```python
DataLoader(ds,
    batch_size=...,
    num_workers=8,              # start at ~4 per GPU, raise until util stops improving
    pin_memory=True,            # enables async host->device copies
    persistent_workers=True,    # do not respawn workers every epoch
    prefetch_factor=4,
)
```

Beyond the knobs: move decoding and augmentation off the hot path. JPEG decode
and heavy CPU transforms are the usual culprits; pre-resize the dataset, cache
decoded tensors, or use a GPU decode path (DALI, `torchvision.io` on device).

Check whether storage is the real limit before adding workers — a shared network
filesystem serving many small files will not go faster with more readers, and may
go slower. Copy the dataset to node-local disk first if so.

## 2. Batch far too small for the card

A batch that needs 6 GB on a 40 GB card cannot saturate it no matter how fast the
input pipeline is.

**Signature.** Utilisation is *steadily* low — say a flat 20-40% with no
sawtooth — and `torch.cuda.max_memory_allocated()` is a small fraction of the
card.

**Fix.** Raise batch size until peak memory reaches ~75% of your budget. See
[sizing.md](sizing.md). If the batch cannot grow (small dataset, batch-size-
sensitive optimisation), then the card is oversized for the job — take a smaller
card and leave the big one for someone who needs it.

## 3. Synchronisation points in the loop

Every `.item()`, `.cpu()`, `.numpy()`, `print(loss)` or `assert` on a tensor
forces the GPU queue to drain, so the CPU and GPU stop overlapping.

**Signature.** Utilisation sits at a middling plateau; removing per-step logging
visibly changes it.

**Fix.** Accumulate metrics on-device and transfer every N steps:

```python
running += loss.detach()          # stays on GPU
if step % 50 == 0:
    log(running.item() / 50); running.zero_()
```

## 4. Evaluation or checkpointing inline

A validation pass on CPU, or a synchronous checkpoint write to network storage,
stops training entirely while it runs. Averaged over a window it looks like
chronic underuse.

**Fix.** Evaluate on GPU under `torch.no_grad()`, evaluate less often, and write
checkpoints from a background thread or to local disk first.

## 5. DDP overhead dominates

With a small model, gradient all-reduce can cost more than the backward pass, so
ranks spend their time waiting on each other.

**Signature.** Every rank shows the same mediocre utilisation, and one card alone
gives more throughput than four.

**Fix.** Fewer, larger ranks; larger per-rank batch; gradient accumulation to cut
sync frequency; tune `bucket_cap_mb`; ensure `find_unused_parameters=False`.

## 6. It is running on CPU

A silent device fallback looks exactly like a very slow job, and the VRAM you see
may be nothing but the CUDA context.

**Check.**

```python
print(next(model.parameters()).device)   # expect cuda:0
print(batch["input_ids"].device)
```

**Signature.** VRAM held is suspiciously round and small — roughly 300-600 MB is
a bare CUDA context, not a model.

## 7. Nothing is wrong

Some workloads are legitimately memory-bandwidth-bound or latency-bound and will
never show high SM utilisation — small-batch inference, sparse operations, graph
workloads. `nvidia-smi` utilisation means "at least one kernel was resident",
not "the card is working hard".

Before optimising, confirm there is a problem: measure samples/second and compare
against a known baseline for the same model and card. If throughput is where it
should be, low reported utilisation is not worth chasing.

## Profiling when the checklist runs out

```python
from torch.profiler import profile, ProfilerActivity, schedule

with profile(
    activities=[ProfilerActivity.CPU, ProfilerActivity.CUDA],
    schedule=schedule(wait=1, warmup=1, active=3),
    on_trace_ready=torch.profiler.tensorboard_trace_handler("./prof"),
) as p:
    for step, batch in enumerate(loader):
        train_step(batch)
        p.step()
        if step > 10:
            break
```

Look at the gaps between CUDA kernels in the trace. Wide gaps with CPU activity
in them is starvation (case 1); wide gaps with nothing is a sync stall (case 3);
dense kernels that are simply slow means you are compute-bound and the job is
fine.

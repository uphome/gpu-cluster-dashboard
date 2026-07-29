# Sizing a job to the card

The goal is peak memory at roughly **75% of the budget** `gpu_pick.py` gave you.
Below ~40% you are wasting a card that somebody else could be using; above ~90%
you will OOM on the first unusually long batch or on the evaluation pass.

## Where the memory goes

For **training**, per parameter, with AdamW in mixed precision:

| Component | Bytes/param | Notes |
|---|---|---|
| Weights (bf16/fp16) | 2 | what the forward pass uses |
| Master weights (fp32) | 4 | optimiser keeps a full-precision copy |
| Adam `m` | 4 | first moment |
| Adam `v` | 4 | second moment |
| Gradients (bf16) | 2 | |
| **Fixed subtotal** | **~16** | independent of batch size |

Plus **activations**, which are the only part you control with batch size, and
which scale roughly linearly with `batch × seq_len` (transformers) or
`batch × H × W` (vision).

Pure fp32 AdamW is ~20 bytes/param and buys nothing on modern cards — switch to
bf16/AMP first, before touching anything else.

For **inference**: ~2 bytes/param in bf16, plus KV cache, which is
`2 × layers × heads × head_dim × seq_len × batch × 2 bytes` and grows with
context. Long-context serving is usually KV-cache-bound, not weight-bound.

## Quick feasibility table

Fixed cost only (no activations), full fine-tune with AdamW mixed precision:

| Params | ~Fixed VRAM | 32 GB card | 40 GB card | 80 GB card |
|---|---|---|---|---|
| 0.5 B | 8 GB | fits | fits | fits |
| 1 B | 16 GB | tight | fits | fits |
| 3 B | 48 GB | no | no | tight |
| 7 B | 112 GB | no | no | no |
| 13 B | 208 GB | no | no | no |

When it does not fit, in order of how much they cost you:

1. **LoRA / QLoRA** — base frozen, only adapters get optimiser state. A 7B model
   drops from ~112 GB to ~14 GB (bf16 base) or ~5 GB (4-bit base). Cheapest win
   by far, and usually the right answer for fine-tuning.
2. **Gradient checkpointing** — recompute activations in the backward pass.
   Roughly 30-40% less activation memory for ~20-30% more time. Lets you raise
   the batch, which often nets out positive on utilisation.
3. **ZeRO stage 2/3** (DeepSpeed / FSDP) — shard optimiser state, gradients and
   finally parameters across ranks. Stage 3 makes a 7B full fine-tune feasible on
   4×40 GB, at the cost of a lot of communication.
4. **Gradient accumulation** — reaches a large *effective* batch without the
   memory. Does not raise utilisation by itself; it just repeats a small step.

## Choosing a batch size without trial-and-error OOMs

Activation memory is close to affine in batch size, so measure two points and
extrapolate rather than doubling until it crashes:

```python
import torch

def peak_gb(batch):
    torch.cuda.reset_peak_memory_stats()
    run_one_step(batch)                  # forward + backward + optimizer step
    torch.cuda.synchronize()
    return torch.cuda.max_memory_allocated() / 2**30

p1, p2 = peak_gb(1), peak_gb(8)
per_sample = (p2 - p1) / 7               # slope
fixed = p1 - per_sample                  # intercept: weights + optimiser state

budget = 28.0                            # from gpu_pick.py
target = 0.75 * budget
print("suggested batch:", int((target - fixed) / per_sample))
```

Then confirm with one real step at the suggested batch. Leave the margin — the
longest sequence in the dataset, not the average one, sets your peak.

## Fragmentation

A job can OOM with plenty of *free* memory if that memory is fragmented, which
happens with varying shapes (variable sequence lengths, dynamic batching):

```bash
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
```

Worth setting by default for anything with variable input shapes.

## Capping yourself on a shared card

```python
torch.cuda.set_per_process_memory_fraction(0.6)   # never exceed 60% of the card
```

Call it once at start-up. It converts "I silently grew and OOM'd my neighbour's
11-hour run" into "I OOM'd myself immediately", which is the failure you want.

## Sanity checks after the first steps

| Check | Healthy |
|---|---|
| `torch.cuda.max_memory_allocated()` | ~75% of budget |
| `nvidia-smi` utilisation | mostly > 60% for training |
| Step time | stable; a sawtooth means input starvation |
| `nvidia-smi` memory vs `max_memory_allocated` | a large gap is caching allocator reserve, not a leak |

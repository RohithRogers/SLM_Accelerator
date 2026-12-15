# LLM Accelerator v1

LLM Accelerator v1 is a standalone FPGA-first inference accelerator for small decoder-only language models. It implements a custom 128-bit instruction set and supports INT8 and INT4 weights, INT8 activations and KV caches, batch-1 decode, and chunked prefill.

The primary target is the AMD Kria KV260. The RTL is parameterized so it can also scale to HBM-based cards and larger FPGA platforms. A host processor only loads weights and an instruction program, starts the accelerator, and reads generated token IDs.

## Goals

- Run LLaMA-style models on a standalone accelerator without an embedded CPU core.
- Support W8A8 and W4A8 inference.
- Support GEMM for prompt prefill and GEMM-style attention.
- Support GEMV for token decode and KV attention.
- Use integer-only nonlinear operations.
- Reproduce golden-model outputs bit-for-bit.
- Provide a model-to-program compiler and cycle-approximate performance model.

## Scope

### Included

- Batch-1 decode
- Chunked prefill
- INT8 and INT4 weights
- INT8 activations
- INT8 KV cache with per-head scales
- RMSNorm and LayerNorm
- RoPE
- SiLU and GELU
- SwiGLU-style feed-forward blocks
- GQA/KV paging
- Dyadic requantization
- Argmax or top-k sampling
- PyTorch/NumPy golden model
- Cocotb or Verilator verification
- AMD Kria KV260 bring-up

### Not included in v1

- Training
- Sparsity
- Multi-batch serving
- Multi-chip scaling
- FP16 or BF16 compute paths

## Supported Model Families

| Stage | Models | Purpose |
|---|---|---|
| A | GPT-2 small, OPT-125M | LayerNorm and GELU |
| B | stories15M, stories110M | Tiny LLaMA-style RMSNorm, SiLU, and RoPE |
| C | SmolLM2-135M, SmolLM2-360M | GQA-based LLaMA structures |
| D | Qwen2.5-0.5B | Practical KV260 target |
| E | TinyLlama-1.1B, Llama-3.2-1B | Upper end for 4 GB DDR |
| Stretch | 7B INT4 | HBM-based target |

## System Overview

The offline toolchain converts a quantized model into a weight image, constants image, tensor descriptor table, and 128-bit instruction program.

The runtime flow is:

1. The host loads weights and constants into DDR or HBM.
2. The host loads the instruction program into instruction memory.
3. The host writes tensor metadata and rings the doorbell register.
4. The accelerator fetches and executes instructions autonomously.
5. The accelerator writes a token ID to the host.
6. The host supplies the token as the next input and starts the next decode step.

## Hardware Architecture

### Cooperating Engines

- **Load engine:** DMA reads weights, activations, constants, and KV pages from external memory.
- **MXU:** 32 x 32 INT8 multiply-accumulate array with INT32 accumulators.
- **VPU:** 32 lanes for nonlinear operations, normalization, elementwise operations, RoPE, requantization, and sampling.
- **Store engine:** DMA writes activations, KV entries, and logits back to external memory.

Instructions are distributed across load, MXU, VPU, and store queues. Dependency flags provide static synchronization without caches or hardware hazard prediction.

### KV260 Default Configuration

| Parameter | Value |
|---|---|
| Clock | 250 MHz, stretch to 300 MHz |
| MXU | 32 x 32 INT8 |
| DSP packing | 2 INT8 MACs per DSP48E2 |
| Accumulator | INT32 |
| VPU | 32 lanes |
| Weight formats | INT8, INT4 with group size 128 |
| KV format | INT8 with per-head scales |
| Instruction width | 128 bits |
| External memory | 2 read ports and 1 write port, 128-bit AXI4 |

The estimated on-chip memory allocation is:

| Buffer | Size | Memory |
|---|---|---|
| Weight ping-pong | 2 x 64 KB | BRAM |
| Activation buffer | 256 KB | URAM |
| Accumulator buffer | 128 KB | URAM |
| KV staging | 2 x 128 KB | URAM |
| Softmax row buffer | 32 KB | BRAM |
| Constants | 128 KB | BRAM/URAM |
| Instruction memory | 64 KB | BRAM |

## Dataflow Modes

### GEMM

GEMM is used for prefill and prompt attention.

- Weights are held stationary in 32 x 32 tiles.
- Activation rows stream through the MXU.
- Weight reuse makes the design compute-bound for sufficiently large prompt chunks.

### GEMV

GEMV is used for decode and attention against the KV cache.

- Weights stream from external memory.
- An activation vector is broadcast.
- Decode is generally memory-bandwidth-bound.
- INT4 weights approximately halve weight bytes per decoded token.

## Numerics

- Weights: symmetric per-output-channel INT8 or group-wise INT4.
- Activations: INT8.
- Accumulation: INT32.
- Nonlinear units: INT32 or INT16 internals with INT8 outputs.
- Scales: compile-time `(b, c)` dyadic pairs.
- Requantization: `clip((acc * b) >> c)`.
- Softmax: E2Softmax with 4-bit log intermediates.
- RMSNorm: compressed-square accumulation and reciprocal-square-root LUT.
- SiLU/GELU: 256-entry LUT for v1.
- Residual paths: dyadic rescaling before addition.

The golden model is the source of truth. Any rounding or numerical behavior change must first be implemented in the golden model and then matched by the RTL.

## Instruction Set

Every instruction is 128 bits:

- `[127:120]`: opcode
- `[119:116]`: dependency flags
- `[115:112]`: sub-opcode
- `[111:0]`: payload

| Opcode | Mnemonic | Queue |
|---|---|---|
| `0x01` | LD_W | Load |
| `0x02` | LD_A | Load |
| `0x03` | LD_KV | Load |
| `0x04` | ST_A | Store |
| `0x05` | ST_KV | Store |
| `0x10` | GEMM | MXU |
| `0x11` | GEMV | MXU |
| `0x20` | REQ | MXU |
| `0x30` | VOP | VPU |
| `0x40` | ATTN | VPU/MXU |
| `0x50` | LOOP | Control |
| `0x51` | SYNC | Control |
| `0x52` | IRQ | Control |
| `0x53` | HALT | Control |
| `0x60` | SETREG | Control |

VOP sub-opcodes include SOFTMAX, RMSNORM, LAYERNORM, SILU, GELU, MUL, ADD, ROPE, QUANT, SAMPLE, and EMBED.

## Repository Layout

```text
docs/       Specifications, ISA details, memory map, and design documentation
golden/     Bit-accurate PyTorch/NumPy model, quantization, and test vectors
compiler/   Weight converter, assembler, scheduler, and perf model
rtl/        SystemVerilog MXU, VPU, DMA, sequencer, and top-level RTL
tb/         Cocotb or Verilator testbenches
fpga/       Vivado projects, constraints, and block designs
host/       Host driver, tokenizer integration, and demo application
```

## Verification

- Unit-test each RTL block against golden-model vectors.
- Use random and corner-case test vectors.
- Verify MXU, requantization, VPU, and DMA behavior independently.
- Integrate and verify one complete transformer layer.
- Scale integration to a complete tiny model.
- Run the same program and expected outputs on the FPGA.
- Compare generated token IDs and intermediate dumps with golden outputs.
- Run golden-model and fast simulation checks in CI.

Acceptance targets:

- WikiText-2 perplexity within approximately 3% of FP16 for the target model.
- Matching greedy-decoded text on fixed prompts.
- Exact golden-model intermediate and final output matches.

## Implementation Plan

| Phase | Weeks | Exit Gate |
|---|---|---|
| 0. Specification | 1-3 | Board, model, tool flow, and repository decisions recorded |
| 1. Golden model | 3-9 | Perplexity target met and nonlinear fallback selected |
| 2. ISA and compiler | 7-13 | Compiler output runs on the golden simulator; ISA candidate frozen |
| 3. RTL blocks | 11-22 | Every RTL block is bit-exact against the golden model |
| 4. FPGA integration | 20-28 | KV260 output equals golden output exactly |
| 5. LLaMA and KV | 28-38 | Correct end-to-end text and measured throughput |
| 6. Scale-up | 38+ | INT4 tuning, DDR optimization, optional HBM support |

## FPGA Options

| Tier | Board | Notes |
|---|---|---|
| Simulation | Verilator, cocotb, Vivado | Primary verification environment |
| Bring-up | Arty/Nexys-class | Unit tests and very small models |
| Recommended v1 | AMD Kria KV260 | Practical target for 0.5B to 1B-class models |
| Mid | ZCU104/ZCU102 | More logic using the same architecture family |
| HBM | Alveo U50/U55C/U280 | 7B INT4 and higher throughput target |
| Used DDR | Alveo U200/U250 | DDR-based alternative |

## Major Risks

- Effective DDR bandwidth may be lower than theoretical peak.
- SOLE-style 4-bit log softmax has not yet been broadly validated on LLMs.
- Activation outliers may require per-token dynamic quantization.
- KV paging and attention tiling can introduce latency or synchronization issues.
- 250 MHz timing closure may require aggressive pipelining.
- Compiler scheduling and memory traffic may dominate software and verification effort.

The final README should be kept aligned with measured board performance and any specification revisions.

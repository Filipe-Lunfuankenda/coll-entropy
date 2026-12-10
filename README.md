# coll-entropy

[![CI](https://github.com/Filipe-Lunfuankenda/coll-entropy/actions/workflows/ci.yml/badge.svg)](https://github.com/Filipe-Lunfuankenda/coll-entropy/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Zig 0.15.1](https://img.shields.io/badge/Zig-0.15.1-orange.svg)](https://ziglang.org/download/)
[![No dependencies](https://img.shields.io/badge/dependencies-zero-brightgreen.svg)](#)

**Fast collision-entropy estimation for byte blocks — in Zig, with zero
dependencies, no allocation, and no floating point on the fast path.**

`coll-entropy` answers a single question, in about 300 ns per 256-byte
block:

> *Is this block worth trying to compress — or is it already compressed,
> encrypted, or random?*

It is a *compressibility filter* for compressors, backup engines,
ransomware detectors, and packet inspectors — not a general-purpose
entropy meter. The distinction matters, and this README states it
up front rather than burying it.

---

## Contents

- [What it estimates — read this first](#what-it-estimates--read-this-first)
- [The formula](#the-formula)
- [Measured accuracy](#measured-accuracy)
- [Performance](#performance)
- [Quick start](#quick-start)
- [CLI](#cli)
- [Zig API](#zig-api)
- [C / Python / other languages](#c--python--other-languages)
- [Design decisions](#design-decisions)
- [Limitations](#limitations)
- [Project layout](#project-layout)
- [Contributing](#contributing)
- [Security](#security)
- [License](#license)

---

## What it estimates — read this first

For a block of $N = 2^k$ bytes, let $c_i$ be the count of byte value
$i$ and $S = \sum_i c_i^2$. The **collision entropy** (Rényi entropy
of order 2) is exactly

$$H_2 = 2k - \log_2(S)$$

This library estimates **$H_2$ — not Shannon entropy $H_1$**.

$H_2 \le H_1$ always, with equality only for (near-)uniform data.
On skewed data the gap can be large:

| distribution (256 bytes) | $H_1$ (Shannon) | $H_2$ (collision) |
|---|---:|---:|
| one byte at 50%, rest uniform | ≈ 5.00 | ≈ 1.99 |
| uniform (each byte once) | 8.00 | 8.00 |
| all zeros | 0.00 | 0.00 |

So `coll-entropy` tells you whether a block *looks random at the byte
level*. That is exactly the right question for deciding whether to
spend CPU on compression — and exactly the wrong number to quote as
"the entropy" of a file in a paper. `shannonEntropy` is included
only as a slow reference, so the gap can be measured, never as the
fast path.

## The formula

For a block of $N = 2^k$ bytes (e.g. $N = 256 \Rightarrow k = 8$),
count the frequency $c_i$ of each of the 256 byte values
($i \in \{0, 1, \dots, 255\}$) and form the sum of squares

$$S = \sum_{i=0}^{255} c_i^2$$

From $S$, extract the integer binary exponent $m$ (the position of
the most significant bit) and the normalised fractional part $u$:

$$m = \lfloor\log_2(S)\rfloor, \qquad u = \frac{S - 2^m}{2^m} \in [0, 1)$$

so $S = 2^m(1+u)$ and $\log_2 S = m + \log_2(1+u)$, with $m$ coming
from a single `CLZ` instruction. On $[0, 1)$ the parabola pinned
at both ends,

$$\log_2(1+u) \approx u\,(1 + 0.34\,(1-u))$$

matches the midpoint exactly: $\log_2 1.5 \approx 0.58496 =
0.5 + 0.25a \Rightarrow a \approx 0.33985 \approx 0.34$. Hence the
closed form (A — continuous, in bits per byte, from 0 to 8):

$$\hat H(S) = 2k - m - u\,(1 + 0.34\,(1-u))$$

The fixed-point form (B — 100% integer, no `float`, for Zig /
eBPF / microcontrollers) scales the result by $1024$ ($2^{10}$),
returning an integer from $0$ (0.000 bits) to $8192$ (8.000 bits).
Defining $u_{10} = ((S - 2^m) \cdot 2^{10}) \div 2^m$, the formula
as originally written is:

$$\hat H_{\mathrm{int}} = \bigl((2k - m) \cdot 2^{10}\bigr) - u_{10} - \left\lfloor \frac{348 \cdot u_{10} \cdot (1024 - u_{10})}{2^{20}} \right\rfloor$$

with $348 = \mathrm{round}(0.34 \cdot 1024)$.

**One deliberate deviation, and only one:** this library
*rounds* instead of truncating — $u_{10}$ is rounded to nearest
rather than truncated, and the parabolic correction is rounded
to nearest rather than floored. The continuous formula (A) is
implemented exactly as written. The deviation is measured, not
assumed: truncation gives a worst-case error of 0.0108 bits,
rounding gives 0.0097 (see [Measured accuracy](#measured-accuracy)),
and both agree exactly on the worked examples (zeros, uniform,
$S = 384$). The code in `src/root.zig` (`entropyFixedFromSumSquares`)
and its tests pin this behaviour.

The derivation, step by step — Shannon → Rényi (one logarithm
instead of 256), $N = 2^k$ (no divisions), binary decomposition
(logarithm reduced to $[0,1)$), minimax parabola — is documented
in `src/root.zig`.

## Measured accuracy

Exhaustive sweep over **every** $S$ a 256-byte block can produce
($S \in [256, 65536]$), against exact $H_2$. Pinned by
`zig build test` (the `exhaustive S sweep` test), so the numbers
below cannot drift silently:

| version | max error vs exact $H_2$ |
|---|---:|
| float | **0.0087 bits** |
| fixed-point (×1024) | **0.0097 bits** |

**A correction to the original write-up.** It claims 0.009 bits for
the fixed-point version too. As written there (pure truncation) the
error is **0.0108 bits**. This implementation rounds instead of
truncating — both the mantissa and the parabolic correction — which
brings it to 0.0097. That is still marginally above 0.009, because
the parabola itself already errs by up to 0.0087 and one
fixed-point unit is $1/1024 \approx 0.001$. The test pins 0.0098
as the bound.

Worked examples (also tests):

| block | $S$ | $\hat H$ |
|---|---:|---:|
| all zeros | 65536 | 0.000 |
| each byte once | 256 | 8.000 |
| 64 values ×2, 128 values ×1 | 384 | 7.415 (exact $H_2$ 7.41504) |

## Performance

`coll-entropy --bench` — 200 000 × 256-byte blocks, `ReleaseFast`,
on the author's shared 1.5-CPU VM. Indicative only; rerun on the
target machine:

| block | ns/block | throughput |
|---|---:|---:|
| text-like | ~305 ns | ~840 MB/s |
| random | ~287 ns | ~890 MB/s |

There is no allocation, no I/O, and no floating point on the
fixed-point path: histogram → SIMD sum of squares → one `CLZ` →
shifts. The sum of squares compiles to AVX2 on x86-64 and NEON on
ARM with no per-architecture code (`@Vector` in `src/root.zig`).

## Quick start

Requires **Zig 0.15.1** (pinned in `build.zig.zon`).

```sh
git clone https://github.com/Filipe-Lunfuankenda/coll-entropy.git
cd coll-entropy

zig build test                           # tests, incl. the exhaustive S sweep
zig build -Doptimize=ReleaseFast         # zig-out/bin/coll-entropy
                                         # zig-out/lib/libcoll_entropy.a/.so
./zig-out/bin/coll-entropy --bench
```

WebAssembly also builds directly (verified, 5.8 KB):

```sh
zig build-lib src/root.zig -target wasm32-freestanding -O ReleaseSmall
```

## CLI

```sh
coll-entropy file.bin                    # per-256-byte-block report + summary
coll-entropy --threshold 7.0 file.bin    # custom compressibility threshold
cat file.bin | coll-entropy              # reads stdin
coll-entropy --bench                     # synthetic benchmark
coll-entropy --help
```

Each block is reported with its estimated entropy in bits/byte and
classified `compressible` ($\hat H < 6.5$, the default threshold) or
`incompressible`. A trailing partial block is measured only if its
length is a power of two; any other tail is reported and skipped,
because the closed form requires $N = 2^k$.

```
== firmware.bin (1024 bytes)
block      0 @        0: 3.495 bits/byte  compressible
block      1 @      256: 7.082 bits/byte  incompressible
...
summary: 4 blocks, mean 5.891 bits/byte, min 3.495, max 7.082, 2/4 compressible
```

## Zig API

```zig
const coll = @import("coll_entropy");

// Fixed point (no float): 0..8192, where 8192 == 8.000 bits/byte.
const fixed: u32 = try coll.entropyFixed(block);      // any power-of-two block
const fixed256: u32 = coll.entropy256Fixed(&blk256);  // 256-byte fast path

// Float, in bits/byte.
const h: f64 = try coll.entropyFloat(block);

// Classification at the 6.5-bit threshold (6656 fixed-point units).
const class = coll.classify(fixed); // .compressible / .incompressible
if (coll.isCompressible(fixed)) { /* try compressing */ }

// References (slow — for tests and calibration, not the hot path).
const h2 = try coll.collisionEntropyExact(block); // 2k - log2(S)
const h1 = try coll.shannonEntropy(block);        // -sum p_i log2(p_i)
```

Errors are values, not panics: `error.EmptyBlock`,
`error.NotPowerOfTwo`, `error.BlockTooLarge` (blocks are capped at
1 MiB, keeping $S$ far inside `u64`).

To use it as a dependency:

```sh
zig fetch --save https://github.com/Filipe-Lunfuankenda/coll-entropy
```

then `@import("coll_entropy")` (module name `coll_entropy`).

## C / Python / other languages

The library is exported via the C ABI (`export fn` in
`src/root.zig`; header in `include/coll_entropy.h`), so any
language with an FFI can call it — C, C++, Python (`ctypes`), Go
(`cgo`), Rust (`extern "C"`), C# (`DllImport`), and others.

```c
#include "coll_entropy.h"

uint32_t h = coll_entropy_256_fixed(block);  // 0..8192
double   f = coll_entropy_256(block);        // 0.0..8.0
uint32_t g = coll_entropy_fixed(block, len); // UINT32_MAX if invalid
double   e = coll_entropy_float(block, len); // -1.0 if invalid
```

```sh
cc app.c -Iinclude -Lzig-out/lib -lcoll_entropy
```

Python (ctypes, zero dependencies) — see `python/coll_entropy.py`:

```python
from coll_entropy import entropy, is_compressible

entropy(open("file.bin", "rb").read(256))            # 7.415
is_compressible(open("file.bin", "rb").read(256))    # True / False
```

## Design decisions

- **Collision entropy instead of Shannon.** One logarithm instead
  of 256, and the logarithm moves outside the sum. The price is
  $H_2 \le H_1$; the payoff is a branch-free, division-free hot
  path. For a compressibility *filter* that trade is correct.
- **Fixed point as the primary API.** The estimator's natural home
  is code without an FPU: microcontrollers, eBPF-style kernels,
  and the fast path of a compressor. Float is a convenience
  wrapper, not the core.
- **Rounding, not truncation.** The fixed-point mantissa and
  correction are rounded to nearest (see [Measured accuracy](#measured-accuracy)).
  It costs nothing and buys ~0.001 bits of worst-case error.
- **Power-of-two blocks only.** The closed form $H_2 = 2k -
  \log_2(S)$ is what kills the divisions. A general $N$ would
  reintroduce them; the API refuses it with an error instead of
  silently approximating.
- **No tables, no allocation, no `std` I/O in the library.**
  The whole estimator is one file, ~430 lines including tests.
  Anything that needs a lookup table or a heap does not belong
  here.
- **Zig, not C or Rust.** Native portable SIMD (`@Vector`),
  a one-instruction `CLZ` (`@clz`), a C ABI export with a
  single keyword, and a cross-compiler that emits `.so`, `.dll`,
  `.a`, and `.wasm` from the same source.

## Limitations

- **Byte-histogram only.** It cannot see repeated patterns:
  `"abababab…"` has low byte entropy, while `"0123456789ABCDEF…"`
  repeated has high byte entropy yet is perfectly compressible
  by LZ77. Use this to decide *whether to try* compressing,
  never as proof that data is incompressible.
- **$H_2$, not $H_1$.** See [What it estimates](#what-it-estimates--read-this-first).
- **256-byte blocks are the calibrated case.** Other powers of
  two work (64, 1024, 4096, …), but the accuracy sweep in the
  tests is exhaustive only for $N = 256$.
- **The 6.5-bit threshold is a heuristic**, not a theorem.
  Tune it per workload; `--threshold` exists for exactly that.

## Project layout

```
src/root.zig              library + C ABI exports + tests
src/main.zig              CLI (per-block report, summary, --bench)
include/coll_entropy.h    C header for the exported functions
python/coll_entropy.py    ctypes wrapper (zero dependencies)
build.zig / build.zig.zon Zig 0.15.1 build, module `coll_entropy`
.github/workflows/ci.yml  tests on Linux / macOS / Windows
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). In short: keep it zero
dependency, keep the fixed-point path float-free, keep every
accuracy claim pinned by a test, and do not "fix" $H_2$ into $H_1$
— that is a different library.

## Security

See [SECURITY.md](SECURITY.md). This library reads untrusted
bytes by design; the C ABI functions trust the caller's pointer
and length, exactly like `memcpy`. The Zig slice API is bounds
checked.

## License

MIT — see [LICENSE](LICENSE). Deliberately permissive: a small
utility library must be auditable and embeddable anywhere,
including commercial products, without viral obligations.

# Security policy

## Supported versions

Only the latest release on the `main` branch is supported. There
is no LTS branch for a library this size; fixes land on `main`
and are tagged promptly.

## Reporting a vulnerability

Please report security issues privately, not in a public issue:

- Open a private security advisory on GitHub
  (`Security` → `Report a vulnerability`), or
- email the maintainer via the address on their GitHub profile.

Please include a minimal reproducer and the impact you believe
it has. You will get an acknowledgement within a few days and a
fix (or a reasoned explanation of why it is not a vulnerability)
before any public disclosure.

## Threat model

This library reads untrusted bytes by design — that is its job.
The properties it is built to preserve:

- **Zig slice API is memory-safe.** `entropyFixed`,
  `entropyFloat`, and friends take slices; out-of-bounds access
  is a caught error/panic, never silent memory corruption.
  Arithmetic in the fixed-point path uses `u64`/`u128`
  intermediates sized for the 1 MiB block cap, and `u32`
  results are range-checked by construction (0..8192).
- **C ABI functions trust the caller**, exactly like `memcpy`:
  `coll_entropy_256_fixed(ptr)` requires `ptr` to point at
  at least 256 readable bytes, and `coll_entropy_fixed(ptr, len)`
  requires `len` readable bytes. Passing a shorter buffer or a
  wrong length is a caller bug, not a library bug — document it
  at the call site, and prefer the length-checked variants.
- **No I/O, no allocation, no network, no environment access**
  in the library itself. There is nothing to exfiltrate with
  and no parser to confuse beyond a 256-entry histogram.
- **No panics on adversarial input through the public Zig API.**
  Empty blocks, non-power-of-two lengths, and oversized blocks
  return errors. A fuzzer finding a panic on a valid slice is a
  bug — please report it.

## What this library is not

It is not a cryptographic primitive, not a randomness test, and
not a malware detector by itself. A high entropy estimate does
not prove data is encrypted, and a low estimate does not prove
it is safe. Downstream tools must treat the estimate as one
signal among others.

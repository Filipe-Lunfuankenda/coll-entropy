/* coll-entropy — fast collision-entropy estimator (C ABI header).
 *
 * The library is written in Zig (src/root.zig) and exported via the C ABI,
 * so any language with an FFI can call it. Build it with:
 *   zig build -Doptimize=ReleaseFast
 * which produces zig-out/lib/libcoll_entropy.so / .dylib / .dll
 * and zig-out/lib/libcoll_entropy.a.
 *
 * All entropy values are collision entropy H2, NOT Shannon entropy H1
 * (H2 <= H1). See README.md before using the numbers for anything else
 * than a compressibility filter.
 *
 * Fixed-point values are in units of 1/1024 bit: 0 == 0.000 bits/byte,
 * 8192 == 8.000 bits/byte. The usual compressibility threshold is
 * 6.5 bits/byte == 6656.
 */
#ifndef COLL_ENTROPY_H
#define COLL_ENTROPY_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Fixed-point entropy of a 256-byte block. `block` must point at >= 256
 * bytes. Returns 0..8192. */
uint32_t coll_entropy_256_fixed(const uint8_t *block);

/* Float entropy of a 256-byte block, in bits/byte. Returns 0.0..8.0. */
double coll_entropy_256(const uint8_t *block);

/* Fixed-point entropy of a power-of-two block of `len` bytes.
 * Returns UINT32_MAX for an invalid block (empty, not a power of two,
 * or over 1 MiB). Valid results are always <= 8192. */
uint32_t coll_entropy_fixed(const uint8_t *block, size_t len);

/* Float entropy of a power-of-two block of `len` bytes.
 * Returns -1.0 for an invalid block. Valid results are in [0, 8]. */
double coll_entropy_float(const uint8_t *block, size_t len);

/* Alias for coll_entropy_256_fixed, the name used in the original write-up. */
uint32_t fast_entropy_256(const uint8_t *block);

#ifdef __cplusplus
}
#endif

#endif /* COLL_ENTROPY_H */

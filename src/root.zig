//! coll-entropy — fast collision-entropy estimator for byte blocks.
//!
//! What this estimates, honestly:
//!   For a block of N = 2^k bytes, let c_i be the count of byte value i and
//!   S = sum_i c_i^2. The *collision entropy* (Rényi entropy of order 2) is
//!   exactly H2 = 2k - log2(S). This library estimates H2 — NOT the Shannon
//!   entropy H1 = -sum p_i log2(p_i).
//!
//!   H2 <= H1 always, with equality only for (near-)uniform distributions.
//!   On skewed data the gap can be large (e.g. one byte at 50% and the rest
//!   uniform: H1 ≈ 5.00 bits/byte but H2 ≈ 1.99). So this estimator is a
//!   *compressibility filter* (is this block worth trying to compress?),
//!   not a measurement of Shannon entropy. `shannonEntropy` is provided
//!   only as a slow reference, so the gap can be checked, never as the
//!   fast path.
//!
//! How the fast estimate works (no division, no log, no branches in the
//! hot path) — four steps, each killing one expensive operation:
//!   1. Shannon -> Renyi: pulling the logarithm outside the sum turns
//!      256 logarithms into one (H2 = -log2(sum p_i^2)).
//!   2. N = 2^k: substituting p_i = c_i / 2^k turns the probabilities
//!      into plain integer counts (H2 = 2k - log2(S)).
//!   3. Binary decomposition: S = 2^m (1 + u) reduces the remaining
//!      logarithm to the interval [0, 1).
//!   4. Minimax parabola: log2(1 + u) is approximated on [0, 1) by a
//!      parabola pinned at both ends (see below).
//!   Write S = 2^m * (1 + u) with m = floor(log2(S)) and u in [0, 1).
//!   Then log2(S) = m + log2(1 + u), and log2(1 + u) is approximated on
//!   [0, 1) by the parabola pinned at both ends,
//!       log2(1 + u) ≈ u * (1 + 0.34 * (1 - u)),
//!   where 0.34 comes from matching the midpoint exactly:
//!   log2(1.5) ≈ 0.58496 = 0.5 + 0.25*a  =>  a ≈ 0.33985 ≈ 0.34.
//!   Hence  Ĥ = 2k - m - u*(1 + 0.34*(1 - u)).
//!
//! The fixed-point form (B) scales by 1024 (2^10), returning an integer
//! from 0 (0.000 bits) to 8192 (8.000 bits). With
//! u10 = ((S - 2^m) * 2^10) / 2^m, the formula as originally written is
//!   Ĥ_int = ((2k - m) * 2^10) - u10 - floor(348 * u10 * (1024 - u10) / 2^20).
//! This library rounds both terms to nearest instead of truncating /
//! flooring them (see `entropyFixedFromSumSquares`); that is the ONLY
//! deviation from the original formula, and it is measured below.
//!
//! Measured accuracy (verified by exhaustive sweep over every S that a
//! 256-byte block can produce, S in [256, 65536], against exact H2):
//!   * float version:   max error 0.0087 bits  (the 0.009 claim holds)
//!   * fixed-point version (scale 1024): max error 0.0097 bits.
//!     The original write-up claimed 0.009 for the fixed-point version
//!     too, but that is not quite true for the formula as written:
//!     pure truncation gives 0.0108. This implementation rounds instead
//!     of truncating (u_scaled and the parabolic correction are both rounded
//!     to nearest), which brings it to 0.0097 — still marginally above
//!     0.009, because the parabola itself already errs by up to 0.0087
//!     and one fixed-point unit is 1/1024 ≈ 0.001. The tests pin both
//!     numbers, so a regression cannot silently re-introduce the claim.
//!
//! Fixed-point scale: results are u32 in units of 1/1024 bit, so
//! 0 = 0.000 bits/byte and 8192 = 8.000 bits/byte. The 6.5 bits/byte
//! compressibility threshold is therefore 6656.
//!
//! Zero dependencies, no allocation, no float in the fixed-point path:
//! the fixed-point path is pure integer ALU (histogram, SIMD sum of
//! squares, one CLZ, shifts), so it also runs where there is no FPU.
//!
//! Zig 0.15.1. Pinned in build.zig.zon (`minimum_zig_version`).

const std = @import("std");

/// Fixed-point scale: one unit = 1/1024 bit. 8192 == 8.000 bits/byte.
pub const scale: u32 = 1024;
/// Maximum entropy, in bits/byte, of any byte block.
pub const max_bits: u32 = 8;
/// Fixed-point value of the maximum: 8 * 1024.
pub const max_fixed: u32 = max_bits * scale;
/// Default compressibility threshold, 6.5 bits/byte, in fixed-point units.
/// Below it a block is worth compressing; at/above it, store it raw.
pub const compressible_threshold_fixed: u32 = 6656; // 6.5 * 1024
/// Largest block accepted by the generic API: 1 MiB (2^20 bytes).
/// Keeps S = sum c_i^2 far inside u64 (max S here is 2^40).
pub const max_block_len: usize = 1 << 20;

pub const Error = error{
    /// The block is empty; entropy of nothing is undefined.
    EmptyBlock,
    /// The block length is not a power of two. The closed form
    /// H2 = 2k - log2(S) needs N = 2^k to avoid divisions.
    NotPowerOfTwo,
    /// The block is larger than `max_block_len`.
    BlockTooLarge,
};

pub const Classification = enum {
    /// Ĥ < 6.5 bits/byte: worth trying to compress.
    compressible,
    /// Ĥ >= 6.5 bits/byte: already compressed / encrypted / random —
    /// store raw, do not waste CPU compressing.
    incompressible,

    pub fn toString(self: Classification) []const u8 {
        return switch (self) {
            .compressible => "compressible",
            .incompressible => "incompressible",
        };
    }
};

/// Classify a fixed-point entropy value (0..8192) at the 6.5-bit threshold.
pub fn classify(fixed: u32) Classification {
    return if (fixed < compressible_threshold_fixed) .compressible else .incompressible;
}

/// True when the fixed-point entropy is below the 6.5-bit threshold.
pub fn isCompressible(fixed: u32) bool {
    return classify(fixed) == .compressible;
}

// ---------------------------------------------------------------------------
// Histogram / sum of squares
// ---------------------------------------------------------------------------

/// Count of each byte value (0..255) in `block`. No allocation.
pub fn histogram(block: []const u8) [256]u64 {
    var counts = [_]u64{0} ** 256;
    for (block) |b| {
        counts[b] += 1;
    }
    return counts;
}

/// S = sum_i c_i^2 for a histogram. The vector multiply + horizontal
/// reduction compiles to AVX2 (x86_64) / NEON (ARM) where available,
/// with no per-architecture code.
pub fn sumSquaresFromHistogram(counts: [256]u64) u64 {
    const vec: @Vector(256, u64) = counts;
    return @reduce(.Add, vec * vec);
}

/// S = sum_i c_i^2 for a block. Pure integer arithmetic.
pub fn sumSquares(block: []const u8) u64 {
    return sumSquaresFromHistogram(histogram(block));
}

/// floor(log2(n)) for n > 0, in one CLZ instruction. n == 0 is undefined
/// (callers guarantee S > 0 for any non-empty block).
pub fn floorLog2(n: u64) u6 {
    std.debug.assert(n > 0);
    return @intCast(63 - @clz(n));
}

/// k such that len == 2^k, or null when len is not a power of two.
/// len == 0 returns null.
pub fn log2Len(len: usize) ?u6 {
    if (len == 0) return null;
    if (len & (len - 1) != 0) return null;
    return @intCast(63 - @clz(@as(u64, @intCast(len))));
}

fn checkBlock(block: []const u8) Error!u6 {
    if (block.len == 0) return Error.EmptyBlock;
    if (block.len > max_block_len) return Error.BlockTooLarge;
    return log2Len(block.len) orelse Error.NotPowerOfTwo;
}

// ---------------------------------------------------------------------------
// Fixed-point estimator (the fast path: no float at all)
// ---------------------------------------------------------------------------

/// Fixed-point estimate of H2 from S and k (block length N = 2^k).
/// Returns u32 in units of 1/1024 bit, in [0, 8192].
///
/// Two deliberate deviations from the formula as first written down,
/// both rounding instead of truncating, measured to cut the worst-case
/// error from 0.0108 to 0.0097 bits (see the module doc comment):
///   u_scaled        is rounded to nearest instead of truncated, and
///   correction   is rounded to nearest instead of truncated.
/// The constant 348 is round(0.34 * 1024).
pub fn entropyFixedFromSumSquares(s: u64, k: u6) u32 {
    std.debug.assert(s > 0);
    const m: u6 = floorLog2(s);
    const base: u64 = @as(u64, 1) << m;

    // u_scaled = round((s - base) * 1024 / base), in [0, 1023].
    // u128 intermediates keep this exact for every block up to max_block_len.
    const u_scaled: u64 = @intCast((((@as(u128, s - base) << 10) + @as(u128, base) / 2) >> m));

    // correction = round(348 * u_scaled * (1024 - u_scaled) / 2^20), the fixed-point
    // form of 1024 * u * 0.34 * (1 - u) with u = u_scaled / 1024.
    const correction: u64 = @intCast((@as(u128, 348) * u_scaled * (1024 - u_scaled) + (1 << 19)) >> 20);

    const whole: u32 = @intCast(@as(u32, 2 * @as(u32, k) - @as(u32, m)) << 10);
    // whole >= u_scaled + correction for every reachable (s, k): at u = 0 the
    // result is exactly (2k - m) * 1024, and the subtracted part is < 2048
    // while whole only reaches 0 when 2k == m and u == 0.
    return whole - @as(u32, @intCast(u_scaled)) - @as(u32, @intCast(correction));
}

/// Fixed-point collision-entropy estimate of a block whose length is a
/// power of two (64, 256, 1024, 4096, ... up to 1 MiB).
/// Returns u32 in units of 1/1024 bit: 0 == 0.000, 8192 == 8.000 bits/byte.
pub fn entropyFixed(block: []const u8) Error!u32 {
    const k = try checkBlock(block);
    return entropyFixedFromSumSquares(sumSquares(block), k);
}

/// Fast path for the canonical 256-byte block. No error possible:
/// the length is known at compile time.
pub fn entropy256Fixed(block: *const [256]u8) u32 {
    return entropyFixedFromSumSquares(sumSquares(block), 8);
}

/// Same as `entropy256Fixed`, for a slice that must be exactly 256 bytes.
pub fn entropy256FixedSlice(block: []const u8) Error!u32 {
    if (block.len != 256) {
        if (block.len == 0) return Error.EmptyBlock;
        return Error.NotPowerOfTwo;
    }
    return entropyFixedFromSumSquares(sumSquares(block), 8);
}

// ---------------------------------------------------------------------------
// Float estimator (same parabola, in f64 — for callers that want bits)
// ---------------------------------------------------------------------------

/// Float estimate of H2 from S and k, in bits/byte.
pub fn entropyFloatFromSumSquares(s: u64, k: u6) f64 {
    const m: u6 = floorLog2(s);
    const base: f64 = @floatFromInt(@as(u64, 1) << m);
    const u: f64 = (@as(f64, @floatFromInt(s)) - base) / base;
    const two_k: f64 = @floatFromInt(@as(u32, 2) * @as(u32, k));
    return two_k - @as(f64, @floatFromInt(m)) - u * (1.0 + 0.34 * (1.0 - u));
}

/// Float collision-entropy estimate of a power-of-two block, bits/byte.
pub fn entropyFloat(block: []const u8) Error!f64 {
    const k = try checkBlock(block);
    return entropyFloatFromSumSquares(sumSquares(block), k);
}

/// Float estimate for the canonical 256-byte block.
pub fn entropy256Float(block: *const [256]u8) f64 {
    return entropyFloatFromSumSquares(sumSquares(block), 8);
}

// ---------------------------------------------------------------------------
// Exact references (slow — for tests, benchmarks and calibration only)
// ---------------------------------------------------------------------------

/// Exact collision entropy H2 = 2k - log2(S), in bits/byte.
/// This is what the estimator approximates; the difference between the
/// two is the approximation error pinned by the tests below.
pub fn collisionEntropyExact(block: []const u8) Error!f64 {
    const k = try checkBlock(block);
    const s: f64 = @floatFromInt(sumSquares(block));
    const two_k: f64 = @floatFromInt(@as(u32, 2) * @as(u32, k));
    return two_k - std.math.log2(s);
}

/// Shannon entropy H1 = -sum p_i log2(p_i), in bits/byte.
/// Reference only: 256 divisions + 256 logs per block. Included so the
/// H2 <= H1 gap can be measured; it is NOT what the fast estimator returns.
pub fn shannonEntropy(block: []const u8) Error!f64 {
    const k = try checkBlock(block);
    _ = k;
    const counts = histogram(block);
    const n: f64 = @floatFromInt(block.len);
    var h: f64 = 0;
    for (counts) |c| {
        if (c == 0) continue;
        const p: f64 = @as(f64, @floatFromInt(c)) / n;
        h -= p * std.math.log2(p);
    }
    return h;
}

// ---------------------------------------------------------------------------
// C ABI exports (the same code, callable from C / Python / Go / C# / ...)
// ---------------------------------------------------------------------------

/// C ABI: fixed-point entropy of a 256-byte block. `ptr` must point at
/// at least 256 bytes. Returns 0..8192 (units of 1/1024 bit).
export fn coll_entropy_256_fixed(ptr: [*]const u8) u32 {
    return entropy256Fixed(ptr[0..256]);
}

/// C ABI: float entropy of a 256-byte block, in bits/byte.
export fn coll_entropy_256(ptr: [*]const u8) f64 {
    return entropy256Float(ptr[0..256]);
}

/// C ABI: fixed-point entropy of a power-of-two block of `len` bytes.
/// Returns 0xFFFFFFFF (UINT32_MAX) for an invalid block: empty, not a
/// power of two, or over 1 MiB. Never returns that value for a valid
/// block (valid results are <= 8192).
export fn coll_entropy_fixed(ptr: [*]const u8, len: usize) u32 {
    const block = ptr[0..len];
    return entropyFixed(block) catch 0xFFFF_FFFF;
}

/// C ABI: float entropy of a power-of-two block of `len` bytes.
/// Returns -1.0 for an invalid block (empty, not a power of two, or
/// over 1 MiB). Valid results are always in [0, 8].
export fn coll_entropy_float(ptr: [*]const u8, len: usize) f64 {
    const block = ptr[0..len];
    return entropyFloat(block) catch -1.0;
}

/// C ABI alias kept for the name used in the original write-up.
export fn fast_entropy_256(ptr: [*]const u8) u32 {
    return entropy256Fixed(ptr[0..256]);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "zeros block -> 0" {
    const block = [_]u8{0} ** 256;
    try std.testing.expectEqual(@as(u32, 0), entropy256Fixed(&block));
    try std.testing.expectEqual(@as(f64, 0.0), entropy256Float(&block));
    try std.testing.expectEqual(@as(u32, 0), try entropyFixed(&block));
}

test "uniform block (each byte once) -> 8.000" {
    var block: [256]u8 = undefined;
    for (0..256) |i| block[i] = @intCast(i);
    try std.testing.expectEqual(@as(u32, 8192), entropy256Fixed(&block));
    try std.testing.expectApproxEqAbs(@as(f64, 8.0), entropy256Float(&block), 1e-12);
}

test "worked example from the write-up: S = 384 -> 7.415" {
    // 64 byte values twice each + 128 values once each:
    // S = 64*4 + 128*1 = 384, N = 64*2 + 128 = 256.
    var block: [256]u8 = undefined;
    var i: usize = 0;
    for (0..64) |v| {
        block[i] = @intCast(v);
        i += 1;
        block[i] = @intCast(v);
        i += 1;
    }
    for (64..192) |v| {
        block[i] = @intCast(v);
        i += 1;
    }
    try std.testing.expectEqual(@as(usize, 256), i);
    try std.testing.expectEqual(@as(u64, 384), sumSquares(&block));
    // Exact H2 = 16 - log2(384) = 7.41504; float estimate 7.41500.
    try std.testing.expectApproxEqAbs(@as(f64, 7.41504), try collisionEntropyExact(&block), 1e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 7.415), entropy256Float(&block), 0.001);
    // Fixed point: 7593 / 1024 = 7.41504.
    try std.testing.expectEqual(@as(u32, 7593), entropy256Fixed(&block));
}

test "generic block sizes: endpoints" {
    // 64 bytes, all distinct -> max entropy for N=64 is log2(64) = 6.
    var b64: [64]u8 = undefined;
    for (0..64) |i| b64[i] = @intCast(i);
    try std.testing.expectEqual(@as(u32, 6 * 1024), try entropyFixed(&b64));
    // 64 bytes, all zero -> 0.
    const z64 = [_]u8{0} ** 64;
    try std.testing.expectEqual(@as(u32, 0), try entropyFixed(&z64));

    // 1024 bytes, each byte value 4 times -> uniform -> 8.000.
    var b1024: [1024]u8 = undefined;
    for (0..1024) |i| b1024[i] = @intCast(i % 256);
    try std.testing.expectEqual(@as(u32, 8192), try entropyFixed(&b1024));
    // 4096 bytes, each byte value 16 times -> uniform -> 8.000.
    var b4096: [4096]u8 = undefined;
    for (0..4096) |i| b4096[i] = @intCast(i % 256);
    try std.testing.expectEqual(@as(u32, 8192), try entropyFixed(&b4096));
    const z4096 = [_]u8{0} ** 4096;
    try std.testing.expectEqual(@as(u32, 0), try entropyFixed(&z4096));
}

test "invalid blocks are errors, not panics" {
    try std.testing.expectError(Error.EmptyBlock, entropyFixed(&[_]u8{}));
    try std.testing.expectError(Error.NotPowerOfTwo, entropyFixed(&[_]u8{0} ** 100));
    try std.testing.expectError(Error.NotPowerOfTwo, entropyFixed(&[_]u8{0} ** 255));
    try std.testing.expectError(Error.NotPowerOfTwo, entropyFixed(&[_]u8{0} ** 257));
    // C ABI sentinels for the same cases.
    var buf = [_]u8{0} ** 100;
    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), coll_entropy_fixed(&buf, 100));
    try std.testing.expectEqual(@as(f64, -1.0), coll_entropy_float(&buf, 100));
}

test "classification threshold" {
    try std.testing.expect(classify(6655) == .compressible);
    try std.testing.expect(classify(6656) == .incompressible);
    try std.testing.expect(isCompressible(0));
    try std.testing.expect(!isCompressible(8192));
    try std.testing.expectEqualStrings("compressible", Classification.compressible.toString());
}

// Exhaustive sweep over every S a 256-byte block can produce.
// Pins the measured accuracy quoted in the docs; if the parabola or
// the rounding ever changes, this test is what catches the drift.
test "exhaustive S sweep: error vs exact H2" {
    var max_float_err: f64 = 0;
    var max_fixed_err: f64 = 0;
    var s: u64 = 256; // smallest S for N=256 (uniform block)
    while (s <= 65536) : (s += 1) {
        const exact: f64 = 16.0 - std.math.log2(@as(f64, @floatFromInt(s)));
        const approx_f = entropyFloatFromSumSquares(s, 8);
        const err_f = @abs(approx_f - exact);
        if (err_f > max_float_err) max_float_err = err_f;

        const approx_fixed = entropyFixedFromSumSquares(s, 8);
        const err_fixed = @abs(@as(f64, @floatFromInt(approx_fixed)) / 1024.0 - exact);
        if (err_fixed > max_fixed_err) max_fixed_err = err_fixed;
    }
    // Float parabola: <= 0.009 bits (measured 0.0087).
    try std.testing.expect(max_float_err <= 0.009);
    // Fixed point with rounding: <= 0.010 bits (measured 0.0097).
    // Deliberately NOT 0.009: see the module doc comment.
    try std.testing.expect(max_fixed_err <= 0.010);
    // And it must actually be close to the measured value, not
    // silently much worse than claimed.
    try std.testing.expect(max_fixed_err <= 0.0098);
}

test "H2 <= H1, with a large gap on skewed data" {
    // One byte at 50%, the other 255 sharing the other 50%:
    // H1 ≈ 5.00 but H2 ≈ 1.99. The estimator reports H2 — this test
    // exists so nobody mistakes it for Shannon entropy.
    var block: [256]u8 = undefined;
    for (0..128) |i| block[i] = 0;
    for (128..256) |i| block[i] = @intCast(1 + (i - 128) % 255);
    const h1 = try shannonEntropy(&block);
    const h2 = try collisionEntropyExact(&block);
    try std.testing.expect(h2 <= h1);
    try std.testing.expect(h1 - h2 > 2.0);
    // The fast estimate tracks H2, not H1.
    const fast = try entropyFloat(&block);
    try std.testing.expect(@abs(fast - h2) < 0.01);
    try std.testing.expect(@abs(fast - h1) > 2.0);
}

test "sum of squares matches a scalar reference" {
    var prng = std.Random.DefaultPrng.init(0xC0FFEE);
    var block: [256]u8 = undefined;
    prng.random().bytes(&block);
    var ref: u64 = 0;
    const counts = histogram(&block);
    for (counts) |c| ref += c * c;
    try std.testing.expectEqual(ref, sumSquares(&block));
    // The estimate must agree with the exact H2 to within the parabola
    // error on real (pseudo-random) data too, not just the S sweep.
    const exact = try collisionEntropyExact(&block);
    const fast = try entropyFloat(&block);
    try std.testing.expect(@abs(fast - exact) <= 0.009);
}

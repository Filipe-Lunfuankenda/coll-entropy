//! coll-entropy CLI: measure the collision-entropy estimate of files,
//! in 256-byte blocks, and optionally benchmark the estimator.
//!
//! Usage:
//!   coll-entropy [--bench] [--threshold BITS] <file>...
//!   coll-entropy --help
//!
//! With no file it reads stdin. A trailing partial block is measured
//! too when its length is a power of two (e.g. 128 bytes); any other
//! remainder is reported and skipped, because the closed form needs
//! N = 2^k.

const std = @import("std");
const coll = @import("coll_entropy");

const usage =
    \\coll-entropy — fast collision-entropy estimator (Zig, zero dependencies)
    \\
    \\Usage: coll-entropy [--bench] [--threshold BITS] <file>...
    \\       coll-entropy                (reads stdin)
    \\
    \\Each file is split into 256-byte blocks. For every block it prints
    \\the estimated entropy in bits/byte and whether the block looks
    \\compressible (< threshold, default 6.5) or incompressible.
    \\
    \\This estimates collision entropy H2, not Shannon entropy H1
    \\(H2 <= H1; see README.md). It is a compressibility filter.
    \\
    \\Options:
    \\  --bench            time the estimator on synthetic text-like and
    \\                     random blocks instead of reading files
    \\  --threshold BITS   compressibility threshold (default 6.5)
    \\  --help             show this help
    \\
;

fn printUsage(out: anytype) !void {
    try out.print("{s}", .{usage});
}

fn formatFixed(out: anytype, fixed: u32) !void {
    // fixed is in units of 1/1024 bit; the fractional part must be
    // converted to thousandths (remainder * 1000 / 1024), not printed
    // raw — printing the remainder directly gave e.g. "6.1013" for
    // 7157/1024 = 6.989. Round to nearest thousandth, carrying over.
    var whole: u32 = fixed / 1024;
    const rem: u32 = fixed % 1024;
    var thousandths: u32 = (rem * 1000 + 512) / 1024;
    if (thousandths == 1000) {
        whole += 1;
        thousandths = 0;
    }
    try out.print("{d}.{d:0>3}", .{ whole, thousandths });
}

/// Measure one block and print one line. Returns the fixed value, or
/// null when the block cannot be measured.
fn reportBlock(out: anytype, index: usize, offset: usize, block: []const u8, threshold_fixed: u32) !?u32 {
    const fixed = coll.entropyFixed(block) catch |err| {
        try out.print("block {d:>6} @ {d:>8}: skipped ({s})\n", .{ index, offset, @errorName(err) });
        return null;
    };
    const class: coll.Classification = if (fixed < threshold_fixed) .compressible else .incompressible;
    try out.print("block {d:>6} @ {d:>8}: ", .{ index, offset });
    try formatFixed(out, fixed);
    try out.print(" bits/byte  {s}\n", .{class.toString()});
    return fixed;
}

fn reportData(out: anytype, name: []const u8, data: []const u8, threshold_fixed: u32) !void {
    try out.print("== {s} ({d} bytes)\n", .{ name, data.len });
    var index: usize = 0;
    var offset: usize = 0;
    var sum: u64 = 0;
    var count: usize = 0;
    var min: u32 = std.math.maxInt(u32);
    var max: u32 = 0;
    var compressible_count: usize = 0;

    while (offset < data.len) {
        const remaining = data.len - offset;
        const take = @min(remaining, 256);
        const block = data[offset .. offset + take];
        // A full 256-byte chunk is always measurable. A trailing chunk
        // is measurable only when its length is a power of two.
        if (take == 256 or coll.log2Len(take) != null) {
            if (try reportBlock(out, index, offset, block, threshold_fixed)) |fixed| {
                sum += fixed;
                count += 1;
                if (fixed < min) min = fixed;
                if (fixed > max) max = fixed;
                if (fixed < threshold_fixed) compressible_count += 1;
            }
        } else {
            try out.print("block {d:>6} @ {d:>8}: skipped ({d}-byte tail, not a power of two)\n", .{ index, offset, take });
        }
        index += 1;
        offset += take;
    }

    if (count == 0) {
        try out.print("no measurable blocks\n", .{});
        return;
    }
    const mean: u32 = @intCast(sum / count);
    try out.print("summary: {d} blocks, mean ", .{count});
    try formatFixed(out, mean);
    try out.print(" bits/byte, min ", .{});
    try formatFixed(out, min);
    try out.print(", max ", .{});
    try formatFixed(out, max);
    try out.print(", {d}/{d} compressible\n", .{ compressible_count, count });
}

fn bench(out: anytype) !void {
    // Deterministic synthetic data: no file I/O in the timed loop.
    var text_block: [256]u8 = undefined;
    const phrase = "the quick brown fox jumps over the lazy dog. ";
    for (0..256) |i| text_block[i] = phrase[i % phrase.len];
    var random_block: [256]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0xC0FFEE);
    prng.random().bytes(&random_block);

    const rounds = 200_000; // 200k blocks = 51.2 MB of block data
    var timer = try std.time.Timer.start();

    var sink: u32 = 0;
    timer.reset();
    for (0..rounds) |_| sink +%= coll.entropy256Fixed(&text_block);
    const text_ns = timer.read();
    timer.reset();
    for (0..rounds) |_| sink +%= coll.entropy256Fixed(&random_block);
    const random_ns = timer.read();
    // Reference: exact H2 with a real log2, same blocks, for scale.
    timer.reset();
    for (0..rounds) |_| sink +%= @intFromFloat(coll.entropyFloatFromSumSquares(coll.sumSquares(&text_block), 8) * 1024.0);
    // sink is printed below, which keeps the loops from being optimised away.

    const bytes: u64 = rounds * 256;
    try out.print("bench: {d} blocks x 256 bytes ({d} MB)\n", .{ rounds, bytes / (1024 * 1024) });
    try out.print("  text-like block: {d} ns/block, {d:.1} MB/s\n", .{ text_ns / rounds, @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(text_ns)) * 1e3 });
    try out.print("  random block:    {d} ns/block, {d:.1} MB/s\n", .{ random_ns / rounds, @as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(random_ns)) * 1e3 });
    try out.print("  text-like entropy: ", .{});
    try formatFixed(out, coll.entropy256Fixed(&text_block));
    try out.print(" bits/byte, random: ", .{});
    try formatFixed(out, coll.entropy256Fixed(&random_block));
    try out.print(" bits/byte\n", .{});
    try out.print("  (timings are indicative only — rerun on the target machine)\n", .{});
    try out.print("  checksum: {d}\n", .{sink});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    const out = &stdout_writer.interface;
    defer stdout_writer.interface.flush() catch {};

    var stderr_buffer: [1024]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buffer);
    const err_out = &stderr_writer.interface;
    defer stderr_writer.interface.flush() catch {};

    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    var do_bench = false;
    var threshold_fixed: u32 = coll.compressible_threshold_fixed;
    var files: std.ArrayList([]const u8) = .empty;
    defer files.deinit(allocator);

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            try printUsage(out);
            return;
        } else if (std.mem.eql(u8, arg, "--bench")) {
            do_bench = true;
        } else if (std.mem.eql(u8, arg, "--threshold")) {
            i += 1;
            if (i >= args.len) {
                try err_out.print("error: --threshold needs a value\n", .{});
                std.process.exit(2);
            }
            const bits = std.fmt.parseFloat(f64, args[i]) catch {
                try err_out.print("error: bad threshold '{s}'\n", .{args[i]});
                std.process.exit(2);
            };
            if (bits < 0 or bits > 8) {
                try err_out.print("error: threshold must be in [0, 8]\n", .{});
                std.process.exit(2);
            }
            threshold_fixed = @intFromFloat(bits * 1024.0);
        } else if (std.mem.startsWith(u8, arg, "--")) {
            try err_out.print("error: unknown option '{s}'\n", .{arg});
            try printUsage(err_out);
            std.process.exit(2);
        } else {
            try files.append(allocator, arg);
        }
    }

    if (do_bench) {
        try bench(out);
        return;
    }

    if (files.items.len == 0) {
        const data = try std.fs.File.stdin().readToEndAlloc(allocator, 64 * 1024 * 1024);
        defer allocator.free(data);
        try reportData(out, "<stdin>", data, threshold_fixed);
        return;
    }

    for (files.items) |path| {
        const data = std.fs.cwd().readFileAlloc(allocator, path, 64 * 1024 * 1024) catch |err| {
            try err_out.print("error: cannot read '{s}': {s}\n", .{ path, @errorName(err) });
            std.process.exit(1);
        };
        defer allocator.free(data);
        try reportData(out, path, data, threshold_fixed);
    }
}

test "cli threshold parsing is covered by library tests" {
    try std.testing.expect(coll.compressible_threshold_fixed == 6656);
}

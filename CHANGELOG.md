# Changelog

All notable changes to this project are documented here. The
format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the versioning follows [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-10

### Added

- Fixed-point collision-entropy estimator for power-of-two byte
  blocks (`entropyFixed`, `entropy256Fixed`), returning 0..8192
  in units of 1/1024 bit — pure integer arithmetic, no float.
- Float estimator (`entropyFloat`, `entropy256Float`) using the
  same parabola, for callers that want bits/byte directly.
- Exact references for calibration: `collisionEntropyExact`
  ($H_2 = 2k - \log_2 S$) and `shannonEntropy` ($H_1$).
- Classification at the 6.5-bit threshold (`classify`,
  `isCompressible`, threshold constant 6656).
- C ABI exports (`coll_entropy_256_fixed`, `coll_entropy_256`,
  `coll_entropy_fixed`, `coll_entropy_float`, `fast_entropy_256`)
  with `include/coll_entropy.h`.
- Python `ctypes` wrapper (`python/coll_entropy.py`).
- CLI (`coll-entropy`): per-256-byte-block report, summary,
  `--threshold`, stdin input, `--bench`.
- Tests, including an exhaustive sweep over every $S$ a 256-byte
  block can produce, pinning max error 0.0087 bits (float) and
  0.0097 bits (fixed-point) against exact $H_2$.
- CI on Linux, macOS, and Windows with Zig 0.15.1.

[Unreleased]: https://github.com/Filipe-Lunfuankenda/coll-entropy/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/Filipe-Lunfuankenda/coll-entropy/releases/tag/v0.1.0

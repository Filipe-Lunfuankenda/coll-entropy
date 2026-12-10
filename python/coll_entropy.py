"""Python wrapper for coll-entropy (ctypes, zero dependencies).

Build the shared library first:
    zig build -Doptimize=ReleaseFast
which produces zig-out/lib/libcoll_entropy.so (.dylib / .dll).

Example:
    from coll_entropy import entropy, is_compressible
    entropy(open("file.bin", "rb").read(256))   # -> 7.415 (bits/byte)
    is_compressible(open("file.bin", "rb").read(256))  # -> True / False

The numbers are collision entropy H2, not Shannon entropy H1
(H2 <= H1). See README.md.
"""

import ctypes
import os
from pathlib import Path

__all__ = ["entropy", "entropy_fixed", "is_compressible", "load"]

_DEFAULT_PATHS = (
    Path(__file__).resolve().parent.parent / "zig-out" / "lib" / "libcoll_entropy.so",
    Path(__file__).resolve().parent.parent / "zig-out" / "lib" / "libcoll_entropy.dylib",
    Path(__file__).resolve().parent.parent / "zig-out" / "lib" / "coll_entropy.dll",
)


def load(path=None):
    """Load the shared library and return the ctypes CDLL."""
    candidates = [Path(path)] if path else [Path(p) for p in _DEFAULT_PATHS]
    candidates += [Path(os.environ["COLL_ENTROPY_LIB"])] if "COLL_ENTROPY_LIB" in os.environ else []
    for candidate in candidates:
        if candidate.is_file():
            lib = ctypes.CDLL(str(candidate))
            lib.coll_entropy_256_fixed.argtypes = [ctypes.c_char_p]
            lib.coll_entropy_256_fixed.restype = ctypes.c_uint32
            lib.coll_entropy_256.argtypes = [ctypes.c_char_p]
            lib.coll_entropy_256.restype = ctypes.c_double
            lib.coll_entropy_fixed.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
            lib.coll_entropy_fixed.restype = ctypes.c_uint32
            lib.coll_entropy_float.argtypes = [ctypes.c_char_p, ctypes.c_size_t]
            lib.coll_entropy_float.restype = ctypes.c_double
            return lib
    raise FileNotFoundError(
        "libcoll_entropy not found — run `zig build -Doptimize=ReleaseFast` "
        "first, or set COLL_ENTROPY_LIB to the library path."
    )


_lib = None


def _get_lib():
    global _lib
    if _lib is None:
        _lib = load()
    return _lib


def _check_block(block):
    if not isinstance(block, (bytes, bytearray)):
        raise TypeError("block must be bytes")
    if len(block) == 0:
        raise ValueError("empty block")
    if len(block) & (len(block) - 1):
        raise ValueError("block length must be a power of two")


def entropy(block):
    """Estimated collision entropy of a power-of-two block, bits/byte."""
    _check_block(block)
    return _get_lib().coll_entropy_float(bytes(block), len(block))


def entropy_fixed(block):
    """Estimated collision entropy, fixed point: 0..8192 (8192 == 8.0)."""
    _check_block(block)
    value = _get_lib().coll_entropy_fixed(bytes(block), len(block))
    if value == 0xFFFFFFFF:
        raise ValueError("invalid block")
    return value


def is_compressible(block, threshold=6.5):
    """True when the block is worth trying to compress."""
    return entropy(block) < threshold


if __name__ == "__main__":
    print("zeros  :", entropy(bytes(256)))
    print("uniform:", entropy(bytes(range(256))))
    print("text   :", entropy((b"the quick brown fox jumps over the lazy dog. " * 6)[:256]))

# Contributing to coll-entropy

Thanks for considering a contribution. This library is deliberately
small, and staying small is part of its value — please read the
ground rules before opening a pull request.

## Ground rules

1. **Zero dependencies, always.** No new package, no vendored code,
   no build-time download beyond the Zig toolchain itself.
2. **The fixed-point path stays float-free.** It must keep working
   on targets without an FPU. Float is a convenience wrapper in
   `entropyFloat`, never a dependency of `entropyFixed`.
3. **Every accuracy claim is pinned by a test.** If you change the
   parabola, the rounding, or the constants, update the exhaustive
   `S` sweep test and the numbers in `README.md` and `src/root.zig`
   with the newly *measured* values — never with the values you
   hoped for.
4. **Do not "fix" H2 into H1.** This library estimates collision
   entropy by design (see the README). A Shannon estimator is a
   different library.
5. **Keep the public API boring.** New functions need a use case
   in the README's scenarios (compressor filter, ransomware
   detector, packet inspector, embedded). A clever function with
   no caller does not belong here.

## Development

Requires Zig **0.15.1** (pinned in `build.zig.zon`).

```sh
zig build test                          # all tests
zig build -Doptimize=ReleaseFast        # library + CLI
zig fmt src/ build.zig                  # format before committing
./zig-out/bin/coll-entropy --bench      # sanity-check performance
```

## Pull requests

- Keep the change focused; one idea per PR.
- Add or update tests for any behaviour change, including
  accuracy changes.
- Update `CHANGELOG.md` under `Unreleased`.
- Make sure `zig fmt --check src/ build.zig` passes and CI is
  green on all three operating systems.

## Reporting issues

Include: Zig version (`zig version`), OS and architecture, a
minimal block (or its histogram / $S$ value) that reproduces the
problem, and the expected vs. actual value. For accuracy reports,
state whether you are comparing against exact $H_2$ or against
Shannon $H_1$ — the two are different quantities, and a report
that mixes them up will be closed with a pointer to the README.

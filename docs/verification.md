# Verification

Validation is performed on an Apple Silicon Mac running macOS 27.3 with Swift 6.4.2, targeting macOS 14. The package uses Swift 5 language mode and zero external dependencies.

Initial implementation validation on 2026-12-10: all **68 XCTest tests passed**, warning-as-error debug and release builds passed, and the packaged application passed strict code-signature verification using the requested local Apple Development identity. The packaging script also detected and skipped a revoked older certificate. Its automatic ad-hoc fallback was verified separately with an intentionally unavailable signing identity before restoring the development-signed delivery build.

Native UI verification covered the preset editor without starting a copy, default ToolHub opt-out, editing deletion policy, empty-source deletion blocking, the two-file review table and explicit approval, resulting per-file history, the 380-point frosted menu panel, Escape dismissal and on-demand management-window reopening. Temporary UI rules, local files, history and test Trash items were removed after verification; real cloud contents were not synchronized.

The XCTest suite exercises:

- Identical/nested paths, symlink aliases with nonexistent children, overlapping destinations, cross-rule loops and invalid settings.
- All built-in ignore categories, filename/path globs, recursive wildcards, Unicode directory names and literal regular-expression characters.
- Adds, size updates, SHA-256 comparisons, time tolerance, unstable-file retries, placeholders, protected subtrees, external symlinks, missing sources and read errors.
- Empty-source and percentage-based circuit breakers, persisted baselines, exact-plan approval, stale reviews, and blocked-rule restoration after restart.
- Real APFS cloning, clone-failure fallback and explicitly selected streaming copy, atomic replacement, read-only file permissions, modification time, cancellation and progress.
- Actual macOS Trash recovery, archive collisions, additive-only behavior, safe empty-directory cleanup, stale inputs and substituted destination symlinks.
- Atomic configuration/snapshot/history round-trips, corrupt documents, history/detail caps and dynamic cloud-folder discovery.
- Per-rule serialization/coalescing, FSEvents debounce, stability follow-up, periodic reconcile, wake reconciliation, global pause and editor save behavior.

Run `swift test -Xswiftc -warnings-as-errors` and `bash scripts/build_app.sh`. The latter enforces warning-free release compilation, checks the Info.plist and runs `codesign --verify --deep --strict`. Development signing requires a usable local certificate and private key; ad-hoc fallback is supported. Signing does not mean notarization.

Placeholder detection uses an injected `lstat` inspector in tests to simulate `SF_DATALESS` without contacting or modifying a real cloud provider. Clone failure is injected to exercise the fallback without mounting a separate disk. The successful-clone test calls the real APFS syscall. Cloud upload completion and end-to-end multi-device behavior require the user's cloud clients and are outside the local filesystem test suite.

## Performance regression — 2026-12-10

The performance suite adds a 2,000-update burst/concurrent-producer test, 125ms interval checks, first/final delivery, finished/cancelled timer cleanup, off-main storage tracing (including startup, preview, failure and cancellation), deliberately blocked history IO with a responsive Pause action, concurrent-rule history ordering, progress observation isolation, single-decode history caching and a 10,000-row paginated preview. Total suite: **82 tests**.

For this change, `swift test -Xswiftc -warnings-as-errors` passed all 82 tests. `bash scripts/build_app.sh` completed with no compiler warnings/errors, and the delivery bundle passed `codesign --verify --deep --strict` using the requested development identity. Cloud-folder discovery is also cached from a utility task rather than repeated during view construction.

The comparison uses baseline commit `0ac0b51` and the optimized implementation on this same Mac. Both use Release builds, 3,200 small synthetic files in eight directories on local APFS, an empty destination for each clone run, and an immediate second run over unchanged files. Each version runs three iterations; the table reports medians. Setup/build time is excluded. Timed work includes planning, actual APFS clones or skips, snapshot merging/writing, history writing and UI completion. Every clone run verifies 3,200 actual clones; every unchanged run verifies 3,200 skips.

| Metric | Before | After |
| --- | ---: | ---: |
| Plan + clone + persistence | 1.1811 s | 1.0220 s |
| Clone: MainActor progress mutations | 6,421 | 9 |
| Clone: coordinator publications | 6,426 | 6 |
| Unchanged reconcile + persistence | 0.5422 s | 0.1185 s |
| Unchanged: MainActor progress mutations | 6,405 | 2 |
| Unchanged: coordinator publications | 6,410 | 6 |
| Clone: maximum 10ms UI heartbeat gap | 25.69 ms | 11.38 ms |
| Unchanged: maximum 10ms UI heartbeat gap | 44.46 ms | 11.19 ms |

Raw timings (seconds), clone / unchanged:

- Before: `1.2346 / 0.5422`, `1.1811 / 0.5718`, `1.1213 / 0.5232`.
- After: `1.1858 / 0.1185`, `0.9593 / 0.1238`, `1.0220 / 0.1120`.

This is a headless coordinator/Combine measurement with a MainActor heartbeat, not a rendered frame-rate benchmark or cloud-upload measurement. Local disk/cache/background activity affects elapsed time. The old API's `runtime.progress` publications and the new per-rule progress object's publications count the same UI progress mutations. The regression allows disk-dependent run length while bounding progress by elapsed time / 125ms plus first/final flushes, and caps coordinator publications independently of file count.

Reproduce the optimized benchmark:

```sh
SWIFTSYNC_PERFORMANCE_ITERATIONS=3 swift test -c release -Xswiftc -warnings-as-errors \
  --filter PerformanceTests.testSynthetic3200FileBenchmark
```

The baseline was checked out into an isolated temporary directory with the same benchmark harness adapted to its previous observer API. No real cloud files or user configuration were used.

Implementation changes include immutable compiled ignore expressions, ancestor-set lookups in place of whole-set searches, removal of redundant directory sorting, cached preview summaries/filter indices, reuse of a 1 MiB streaming buffer, best-effort uncached streaming IO and one final flush after metadata updates. `lstat` remains authoritative for identity, symlinks and `SF_DATALESS`; Foundation resource-value prefetch would duplicate those required reads. Every mutating executor operation retains its root/parent/file checks. Skip-only operations avoid per-file root reads, with a final root identity check before success. History and snapshot JSON are compact; configuration remains formatted for editing.

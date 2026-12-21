# PLAN

History is in [docs/PLAN_LOG.md](docs/PLAN_LOG.md); decisions and current build evidence are in [docs/plan_context/current-work.md](docs/plan_context/current-work.md).

## Web frontend

- [x] Convert the byte lab to Elm using the pinned LineEditor v1 at e847b17. Verify the real WASM result, mid-line submission, history, paste, deletion and painted cursor through a resize. (impact: 5, exposure: 10, upfront: 6, carrying: 4, id: 01a294e5fe8f79bd861671e2928ef2a0, done: 2026-12-21T13:22:09.067182390-05:00)
- [x] Convert the file converter to Elm with offline checks, preserve the JS codec, fix scrolled terminal selection and check both Pages routes locally. (impact: 5, exposure: 10, upfront: 5, carrying: 3, id: 01a294f3a5137d0aa447c46dd7e9f680, done: 2026-12-21T13:22:10.345969664-05:00)
- [x] Adopt the corrected shared Ghostty renderer at 9bc6368 and verify the focus-aware 500 ms pulse at five painted phases, blur, reduced motion and scrolled drag. (impact: 5, exposure: 10, upfront: 3, carrying: 2, id: 01a295bd159670cb87866454e41f0a33, done: 2026-12-21T13:22:09.704756396-05:00)

## Feature parity

- [x] Enforce shared textual v1, tags, strict validation and recovery across packaged CLI, browser, ABI and library surfaces, including reusable LuaJIT operations and omission controls. (impact: 10, exposure: 10, upfront: 9, carrying: 5, context: docs/plan_context/current-work.md, done: 2026-12-18T12:00:38.097616251-05:00, id: 01a28a0bbac176b18c886bca0531c791)
- [x] Audit public capabilities and close Rust file, mapping-report, formatting and container gaps, WASM file input and native ABI exports. Custom map scope is tracked separately. (impact: 5, exposure: 5, upfront: 8, carrying: 5, context: docs/plan_context/current-work.md, done: 2026-12-18T12:00:38.097616251-05:00, id: 01a28a0c15d573689b9f8df3852dd299)
- [ ] Should runtime map overrides be supported only for untagged bytewise data or also for tagged v1? Decide before extending overrides to compiled-table implementations; tags carry no map ID. (impact: 10, exposure: 1, upfront: 8, carrying: 5, blocker: owner map policy, id: 01a28a156ed573dab9835643ae0d9644)

## Rust 1.100 toolchain

- [x] Upgrade the shared Nix Rust bundle to 1.100.0 with only the Rust provider input refreshed, preserving Cargo.lock, edition, codec policy and canonical Zig selection; pushed e065b0c and verified all 28 exact-commit CI targets (done 2026-11-18 16:23 EST; context: docs/plan_context/current-work.md).
	- [x] Confirm the unchanged complete test entry point passes before changing the compiler; existing successful derivations were reused (done 2026-11-18 16:14 EST; context: docs/plan_context/current-work.md).
	- [x] Build the Rust package, pass all 98 host checks and 26 prepared runtime groups, and evaluate all three declared systems without claiming foreign native execution (done 2026-11-18 16:19 EST; context: docs/plan_context/current-work.md).
	- [x] Push e065b0c, independently match the remote ref and verify all 28 exact-commit CI targets in 52 seconds (done 2026-11-18 16:23 EST; context: docs/plan_context/current-work.md).

## Malformed-input parity

- [x] Add shared malformed-byte regressions and deterministic seeded coverage, align all implementations with automatic recovery and separate canonical validation, then push and verify CI at 29932c9 (done 2026-11-06 17:09 EST; context: docs/plan_context/current-work.md).
	- [x] How should recovered input errors be counted and returned? Answer: Count invalid-input events and invalid input bytes separately; a multi-byte error counts as one event, and CLI status saturates the event count at 255 while library/diagnostic totals remain exact (decided 2026-11-06 13:03 EST; context: docs/plan_context/current-work.md).
	- [x] Should diagnostics include input and output offsets? Answer: Yes, include both as zero-based byte offsets at the start of each event, with input measured in the original encoded stream and output in the decoded stream (decided 2026-11-06 15:33 EST; context: docs/plan_context/current-work.md).
	- [x] Establish failing library/CLI regressions for contiguous events, dual spans, exact counts/hex, NDJSON purity, sink failure and saturated exit status; missing APIs/flags and false-success I/O witnesses reproduced before fixes (done 2026-11-06 16:53 EST; context: docs/plan_context/current-work.md).
	- [x] Add Rust recovery/report APIs and structured CLI plus Zig core recovery, preserving strict validators; failing API/CLI controls and the complete local suite pass (done 2026-11-06 15:57 EST; context: docs/plan_context/current-work.md).
	- [x] Implement Rust and Zig recovery/report APIs and CLI adapters while retaining strict canonical validators and tag guards; complete local suite passes, including seeded mutation oracles and allocation/sink failures (done 2026-11-06 16:15 EST; context: docs/plan_context/current-work.md).
	- [x] Requalify cross-language recovery after fixing Node diagnostic backpressure; the complete gate passes with the paused-reader regression and all surface/profile checks (done 2026-11-06 17:05 EST; context: docs/plan_context/current-work.md).
	- [x] Add bounded seeded coverage and API/flag documentation, pass the complete and repeat gates, then push 29932c9 and verify all 28 exact-commit CI targets (done 2026-11-06 17:09 EST; context: docs/plan_context/current-work.md).

## Repository CI

- [x] Is the legacy CI acknowledgment still project-owned? Answer: No; the coordinator acknowledged the completed action and accepted the remaining remote relay obligation, without claiming receipt by the original requester; the workflow file and Pages remain unchanged (done 2026-11-18 16:14 EST; context: docs/plan_context/current-work.md).

## Optional stream tagging

- [x] Should the Latin-friendly candidate replace the high-byte alphabet? Answer: Keep the current tradeoff for its mostly two-byte UTF-8 glyphs and terminal monospace appearance; park replacement work unless explicitly resumed (done 2026-11-07 08:38 EST; context: docs/plan_context/current-work.md).
	- [x] Is font-distinction feedback on `𝐚 𝒂 𝖺 𝗮 𝚊` still needed before choosing a repertoire? Answer: No replacement is being selected; retain the experiment without claiming verified font coverage or terminal width (done 2026-11-07 08:38 EST; context: docs/plan_context/current-work.md).
- [ ] Specify optional `ρΒ_`/`ρΒ1_` v1 tagging with reserved-prefix errors, standard martini quoting, a leading-tag encoder guard/raw-input override, and single-pass excerpts before implementation (context: docs/plan_context/current-work.md).
	- [ ] Should mixed-excerpt decoding reject openers inside an active frame and closers outside any frame, or allow implicit switches/literal stray closers? Owner decision pending; EOF still permits an omitted final closer.
	- [ ] Reconcile textual payload quoting with single-pass mixed-region framing and test parser transitions before adding excerpt decoding.

## Deferred features

- [ ] Implement opt-in --suggest-on-error only when resumed: bounded, mode-aware candidates for byte substitutions/insertions/deletions and single-bit flips, never single-bit insertion/deletion or automatic repair (context: docs/plan_context/current-work.md).
- [ ] Implement approved container metadata injection only when that deferred feature is resumed (context: docs/plans/2026-07-21-container-metadata-injection-design.md).
- [ ] Measure reusable-output ownership only if a consumer needs it; retain the current owned-slice API until then (context: docs/plan_context/current-work.md).

## Explicit holds

- [ ] Keep the raw Rust GUI/Zig transport protocol on hold until its specification is supplied.
- [ ] Keep container-only table-driven CRC32 optimization parked until explicitly resumed; use the performance-profiling workflow if resumed.

## Final verification and shipping

- [ ] Measure complete-suite execution separately from compilation/setup/queue wait and meet the few-seconds budget without reducing coverage, using bounded concurrency where safe.
	- [ ] Prepare all remaining exact test artifacts and separate fresh complete-suite execution from compilation, including the tag-probe safety/mutant builds.
		- [ ] Should Roc unit checks remain explicitly mixed compile/test timing, or should test-artifact export be a separate compiler task? Its pinned compiler caches verdicts and publishes no test executable; owner decision pending.
	- [ ] Coordinate the approved quiet timing window, then perform one complete qualification retry with exact prepared artifacts and unchanged limits; await the infrastructure coordinator's verified admission control and cleared storage pressure before using the retry (context: docs/plan_context/current-work.md).
- [ ] Finish active authorized work, retain explicit holds, resolve remaining framing choices, run the complete gates to green, then push and verify the exact commit in CI.

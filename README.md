<div id="readme-top"></div>

<div align="center">

<a href="https://github.com/dev-centr/engram-logic/graphs/contributors"><img src="https://img.shields.io/github/contributors/dev-centr/engram-logic.svg?style=for-the-badge" alt="Contributors"></a>
<a href="https://github.com/dev-centr/engram-logic/network/members"><img src="https://img.shields.io/github/forks/dev-centr/engram-logic.svg?style=for-the-badge" alt="Forks"></a>
<a href="https://github.com/dev-centr/engram-logic/stargazers"><img src="https://img.shields.io/github/stars/dev-centr/engram-logic.svg?style=for-the-badge" alt="Stars"></a>
<a href="https://github.com/dev-centr/engram-logic/issues"><img src="https://img.shields.io/github/issues/dev-centr/engram-logic.svg?style=for-the-badge" alt="Issues"></a>
<a href="https://github.com/dev-centr/engram-logic/blob/main/LICENSE"><img src="https://img.shields.io/github/license/dev-centr/engram-logic.svg?style=for-the-badge" alt="License"></a>

<h3 align="center">engram-logic</h3>

<p align="center">
Self-updating codebase rules memory for AI agents that remembers past bug fixes, catches regressions, and avoids repeating the same mistakes.
<br /><br />
<a href="https://github.com/dev-centr/engram-logic/issues">Report Bug</a>
&middot;
<a href="https://github.com/dev-centr/engram-logic/issues">Request Feature</a>
</p>

</div>

<details>
<summary>Table of Contents</summary>

- [In Plain English](#in-plain-english)
- [How It Works (Technical)](#how-it-works-technical)
- [CLI Commands](#cli-commands)
- [Build & Test](#build--test)
- [50-Mutation Benchmark Results (Measured)](#50-mutation-benchmark-results-measured)
- [Built With](#built-with)
- [License](#license)

</details>

## In Plain English

Most AI coding agents start every fix with a blank slate. They can find a bug when tests point right at it, yet later overwrite an earlier fix, repeat the same mistake, or struggle when hidden state hides the real cause.

`engram-logic` acts like a **living engineering notebook** tied to your codebase and test suite. Whenever a fix passes real checks, it stores the lesson as a scoped rule—including exceptions (*"do X unless Y"*)—and cleans up cluttered rules over time. When something breaks later, it checks what it remembers first so old fixes stay protected.

**Scope:** It is built specifically for code and dependency graphs backed by real compiler/test assertions. It does not try to solve open-ended perception or general learning, and when intermediate checks are missing it honestly returns a ranked list of suspects instead of guessing with false certainty.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## How It Works (Technical)

`engram-logic` implements a self-revising neuro-symbolic code connectome in D (`tgc` thread-local GC) with a deterministic 50-mutation benchmark against stateless context slicing.

| Module | Responsibility |
| --- | --- |
| `source/engram_logic/graph.d` | Unified property graph holding Layer 1 AST/dependency edges (`calls`, `imports`, `inherits_from`, `implements`, `mutates`, `depends_on`), operational atoms (`is_a`, `instance_of`, `part_of`, `requires`, `causes`, `produces`, `inhibits`, `blocks`, `observed_in`, `derived_from`), anonymous `latent_concept` (`latent_state_N`) nodes, and a comment/string-stripping source indexer for D, TypeScript/JavaScript, and JSON fixtures. |
| `source/engram_logic/solver.d` | Cycle-safe defeasible inference (`normally X unless Y` via `inhibits`/`blocks` overrides and `abstract_guard_N` transitivity), weighted provenance semiring (`corroborations`, `contradictions`, scoped `ProvenanceCertificate`, `verified_rule` / `maybe_rule` / `contested_hypothesis` lifecycle), and backup-path counting for structural degeneracy. |
| `source/engram_logic/engram.d` | Re-playable episodic subgraph trace store (`Engram`, `IntermediateAssertion` with explicit `isObserved`), offline engram-to-rule consolidation retaining scoped provenance certificates, and macro-edge chunking (`A => D`) with lossless rollback (`rollbackMacroEdge`). |
| `source/engram_logic/revision.d` | Shapiro-style algorithmic-debugging fault localization (exact on observable intermediate probes; Ochiai/semiring spectrum ranking + midpoint probe recommendations under partial observability), pluggable `IHypothesisProposer` (`DeterministicFeatureProposer` offline + env-configured `OpenAICompatibleProposer`), conflict-triggered latent node splitting, and wake-sleep global refactoring preserving structural degeneracy. |
| `source/engram_logic/bench.d` | Deterministic 50-sequential-repo-mutation benchmark over a real-syntax multi-language fixture codebase (D + TS + JS + JSON), comparing `engram-logic` against a `stateless-context-slice` baseline. |
| `source/app.d` | FreeCLI-compliant CLI backed by `prohelp`, `prohelp.termout`, `help.kdl`, `VERSION`, and `tgc`. |

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## CLI Commands

```powershell
engram-logic index <dir> [--out FILE] [--json]
engram-logic query <graph> "<target>" [--from NODE] [--context k=v,...] [--json]
engram-logic verify <graph> --engram <file> [--json]
engram-logic revise <graph> --engrams <dir> [--out FILE] [--proposer offline|openai] [--min-support N] [--min-macro N] [--json]
engram-logic refactor <graph> [--out FILE] [--min-bloat N] [--json]
engram-logic bench [--mutations 50] [--seed N] [--json]
engram-logic --version
```

- `verify` exits `0` when assertions hold, `1` when divergence is detected, and `2` on usage errors.
- `--proposer openai` reads only `ENGRAM_LOGIC_API_BASE`, `ENGRAM_LOGIC_API_KEY`, and `ENGRAM_LOGIC_MODEL` from the environment. When unset, it reports `unavailable: true` without fabricating output.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Build & Test

```powershell
dub test --compiler=ldc2
dub build --compiler=ldc2
bin\engram-logic.exe bench --mutations 50 --json
```

Requires LDC 1.42+ (or DMD 2.112+) and fetches `tgc ~>0.2.1` and `prohelp ~>0.9.0`.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## 50-Mutation Benchmark Results (Measured)

Run: `engram-logic bench --mutations 50 --seed 20261230` (indexed fixture AST: `26` nodes, `43` edges; 10 breaking changes, 14 conditional edge cases, 8 hidden-state partial-observability invariants, 8 qualification-problem bloat bursts, and 10 recurring regressions; wake-sleep refactoring passes at mutations 20, 35, and 50).

| Metric | `engram-logic` | `stateless-context-slice` | Notes |
| --- | --- | --- | --- |
| Regression rate (lower is better) | `0.00%` (`0/984`) | `2.53%` (`26/1029`) | Scoped `inhibits` guards prevent overwriting earlier fixes on shared rules. |
| Fault localization Top-1 (all 50) | `90.00%` (`45/50`) | `84.00%` (`42/50`) | Includes 10 cached guard hits on recurring regressions. |
| Fault localization Top-3 (all 50) | `98.00%` (`49/50`) | `94.00%` (`47/50`) | Spectrum ranking improves multi-hop recall when probes are absent. |
| Observable Top-1 (excluding cache hits) | `32/32` (`100%`) | `42/42` (`100%`) | **Tie** when explicit intermediate probes exist. |
| Partial-observability Top-1 | `3/8` (`37.5%`) | `0/8` (`0.0%`) | Honest ceiling: missing probes remain a genuine bottleneck. |
| Mean edits to converge | `1.14` (`57` total) | `1.52` (`76` total) | Includes macro rollback edits and extra latent-split probe turns. |
| Mean nodes read / mutation | `5.12` | `11.44` | Active proof chain + cached guard vs full 2-hop AST slice. |
| Mean estimated tokens / mutation | `267.40` | `480.48` | Includes provenance certificate overhead on `engram-logic`. |

### Graph Health & Wake-Sleep Refactoring

| Metric | Measured Value |
| --- | --- |
| Bloated targets (`>= 3` inhibitors) before -> after | `3` -> `0` |
| Peak `inhibits` fan-in per target before -> after | `5` -> `2` (1 `abstract_guard_N` + 1 unmerged `latent_state_N`) |
| Total `inhibits` edges before -> after | `20` -> `19` (across 3 passes; 8 latent + 4 guards + 7 small rules) |
| Abstract guard nodes created | `4` |
| Anonymous `latent_state_N` nodes minted | `8` (1 per hidden-state conflict) |
| Macro shortcuts compiled / rolled back | `4` / `4` (all 4 rolled back cleanly when primitive edges broke) |
| Structural degeneracy pairs preserved | `126` |

### Honest Trade-Offs and Failure Modes

- **Missing intermediate probes hurt hard:** Under partial observability (`M15..M18`, `M33..M36`), Top-1 accuracy fell to `3/8`. Spectrum ranking beats blind terminal-hop guessing (`0/8`), but cannot substitute for real runtime assertions.
- **Cold-start & rollback overhead:** `engram-logic` paid certificate-reading overhead on `6` early breaking changes and had to roll back all `4` pre-compiled macro shortcuts (`+1` edit each) when subsequent breaking mutations invalidated edges inside those shortcuts.
- **Observable-case tie:** Whenever intermediate assertions are already present, a stateless 2-hop AST slicer localizes faults just as accurately (`100%` Top-1). `engram-logic` only pulls ahead on *cross-mutation memory*, *guard reuse*, and *partial observability*.
- **Guard folding boundary:** Anonymous `latent_state_N` edges are deliberately excluded from `abstract_guard_N` folding so unverified hypotheses are never conflated with confirmed observable conditions.

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## Built With

- **Runtime:** D (`ldc2`), `tgc` (`~>0.2.1`)
- **CLI & Help:** FreeCLI (`prohelp ~>0.9.0`, `help.kdl`)

<p align="right">(<a href="#readme-top">back to top</a>)</p>

## License

MIT — see [LICENSE](LICENSE).

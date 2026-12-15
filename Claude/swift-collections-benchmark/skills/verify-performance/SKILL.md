---
name: verify-performance
description: Verify whether a code change to Swift code actually makes it faster (or slower), using the swift-collections-benchmark package (`import CollectionsBenchmark`). Designed for runtime optimizations of code whose performance has a single degree of freedom, the size of its working set (typically data structures and algorithms). Use when the user wants to measure, benchmark, or confirm a performance improvement or regression; compare before/after timings of a data structure or algorithm across input sizes; write CollectionsBenchmark benchmark tasks; or interpret `results compare` output and benchmark charts.
---

# Verifying performance changes with CollectionsBenchmark

The goal is an **honest, reproducible answer** to "did this change make the code faster, and where?" Not a number that just happens to support the change. Treat every result as suspect until you've controlled for noise, and report regressions as plainly as improvements.

CollectionsBenchmark measures each *task* (a titled benchmark closure) across many *input sizes* (1 to 1M by default). It records the elapsed times in a JSON results file, and its `results compare` command summarizes the difference between two results files. Because it covers a whole size range, it shows *where* a change helps or hurts (small vs. large inputs, cache-size boundaries), not just a single average.

## Scope

CollectionsBenchmark is designed to validate **runtime optimizations** (changes in elapsed time) of code with a **single degree of freedom**, which is expected to be **the size of its working set**. A task takes a size *n*, operates on a working set of that size (a collection of *n* elements, *n* items to sort, and so on), and the results show how its running time varies with *n*. This fits data structures and algorithms well.

- If the code's performance also depends on **other parameters** (element type, key length, hit/miss ratio, load factor, and so on), don't try to sweep them. Fix each one to a representative value within a task, name that value in the task title (for example, `lookups, 50% hits`), and add a separate task for each value that matters. Never encode another parameter as the size: results across sizes are only meaningful if the size is the working set.
- If the question is **not about elapsed time as a function of working-set size**, this package is the wrong tool. Examples: memory footprint or allocation counts, latency distributions and tail latencies, throughput under concurrency, launch time, end-to-end app performance. Say so, and suggest a better fit instead, such as Instruments / `xctrace` or a purpose-built harness, rather than forcing it into this workflow.

Reference files (read when needed):
- `references/writing-benchmarks.md`: how to define tasks correctly (the API, inputs, timing setup, pitfalls).
- `references/cli-reference.md`: the full command-line interface of a benchmark executable.

## Workflow

### 1. Pin down the claim

Before touching anything, establish:
- **What changed**: which functions or types, and the commit/branch/working-tree state that contains the change.
- **Baseline**: the git ref to compare against. If the change is uncommitted, the baseline is `HEAD`. If it's on a branch, it's usually the merge base with the main branch (`git merge-base HEAD main`).
- **What should get faster**: the operations, and roughly which input sizes matter. Also note what *might* get slower (other operations on the same type, small sizes, memory-heavy cases). You should measure those too.
- **Whether it fits**: check that the claim is about elapsed time, and that the relevant code has a natural working-set size to vary (see [Scope](#scope)). If not, tell the user before going further.

### 2. Find or create a benchmark executable

Look for an existing one: search `Package.swift` files (including nested packages such as `Benchmarks/Package.swift`) for `swift-collections-benchmark` / `CollectionsBenchmark`, and for sources containing `benchmark.main()`.

- **If one exists**: list its tasks with `<exe> info --tasks`, and check whether any of them already exercise the changed code. Prefer existing tasks. Add new tasks only for coverage that's missing.
- **If none exists**: create a *separate* benchmark package rather than adding a dependency to the user's main package. For example, a `Benchmarks/` directory with its own `Package.swift` that depends on the parent package by path (`.package(path: "..")`) and on `https://github.com/apple/swift-collections-benchmark`. Ask the user before modifying their main `Package.swift`. See `references/writing-benchmarks.md` for a template.

Write tasks for the operations from step 1, following `references/writing-benchmarks.md`. Sanity-check them with a quick, tiny run (for example `--sizes 1 100 10k --cycles 1`) before starting real measurements.

### 3. Build the baseline and the candidate as two separate executables

The **benchmark definitions must be identical** in both builds. Only the code under test may differ. Use a git worktree for the baseline so the user's working tree is never disturbed:

```sh
SCRATCH=$(mktemp -d)                 # results and baseline checkout live here
git worktree add --detach "$SCRATCH/baseline" <baseline-ref>
```

If the benchmark tasks are new (not present at the baseline ref), copy the benchmark package or sources from the candidate tree into the worktree, so both sides run the exact same task code. If the baseline lacks an API that the new benchmark calls, the comparison isn't apples to apples. Tell the user, and benchmark only the operations that exist on both sides.

Always build in **release mode**, and build *before* measuring, so compilation doesn't overlap with the measurements:

```sh
swift build -c release --package-path <candidate-benchmark-package> --product <exe>
swift build -c release --package-path "$SCRATCH/baseline/<benchmark-package-subpath>" --product <exe>
BEFORE="$SCRATCH/baseline/<benchmark-package-subpath>/.build/release/<exe>"
AFTER="<candidate-benchmark-package>/.build/release/<exe>"
```

(Use `swift build -c release --show-bin-path` to locate the binaries if the layout differs.) Run the built executables directly, not through `swift run`.

### 4. Measure: interleaved, repeated, focused

Keep runs focused and short enough to repeat:
- Select only the relevant tasks with `--tasks "<title>" ...` or `--filter <regex>`. Always include a few tasks for operations that the change *shouldn't* affect. They act as a control: if they "improve" too, you're seeing noise or environmental drift, not your change.
- Limit sizes with `--max-size` (and possibly `--min-size`) if the full 1…1M range is unnecessary or too slow.
- Use `-n` / `--dry-run` to confirm the task selection before a long run.

**Interleave** the baseline and candidate runs instead of running all of one and then all of the other. That way thermal state, background load, and CPU frequency drift affect both sides equally. Results append to the output file by default, so alternating short runs works well. This loop also collects a second baseline (`before-b.json`) for the A/A comparison in step 5:

```sh
for round in 1 2 3; do
  "$BEFORE" run "$SCRATCH/before.json"   --cycles 2 --filter '<regex>'
  "$AFTER"  run "$SCRATCH/after.json"    --cycles 2 --filter '<regex>'
  "$BEFORE" run "$SCRATCH/before-b.json" --cycles 2 --filter '<regex>'
done
```

Give every file the same total number of cycles, and at least 3 (preferably 5 or more). `results compare` estimates the noise at each size from the spread across cycles, which needs several of them. Minimum times also keep decreasing as more cycles are measured, so a file with more cycles has an unfair advantage. (Newer versions of `results compare` print a note in both cases.)

Always write to **fresh** results files for a new comparison. Appending to a file left over from an older build silently mixes the two builds' data.

Measurement hygiene. Tell the user about these rather than silently ignoring them:
- The machine should be otherwise idle: no builds, indexing, or test runs in parallel. Don't run benchmarks concurrently with each other.
- Laptops should be on AC power. Thermal throttling distorts long runs.
- Benchmark runs can take minutes. Run them in the background if your environment supports it, and estimate the duration from a single cycle first.

### 5. Establish the noise floor (A/A comparison)

A difference only counts if it's clearly bigger than the run-to-run variation between two identical builds. Measure that variation directly by comparing the baseline against *itself*, using the second baseline collected in step 4:

```sh
"$BEFORE" results compare "$SCRATCH/before.json" "$SCRATCH/before-b.json" --list-cutoff 0
```

The A/A comparison shows how large a difference pure noise produces on this machine for these tasks. Typically that's an overall change of 1–5%, with individual sizes varying more, and it can be much higher for tiny sizes or allocation-heavy tasks. Treat any before/after change that's not comfortably above the A/A change for the same task as **no measurable change**.

Newer versions of `results compare` already ignore per-size changes that are within the noise measured across cycles in each file (see step 7). That removes most of the per-size noise, but not all of it. Some variation is fixed for the lifetime of a process. For example, hashed collections get a new random seed in every process, so their collision patterns differ from process to process. Newer versions of `run` start a new process for each cycle by default (`--isolate-cycles`), which turns this into variation between cycles that the noise estimate can see. In an A/A test, that cut the number of falsely flagged sizes by about 4×, without losing sensitivity. Older versions run all cycles in one process, so there, such variation only shows up between separate runs. Either way, the A/A comparison is the only direct measure of the noise floor, so don't skip it.

### 6. Compare

```sh
"$AFTER" results compare "$SCRATCH/before.json" "$SCRATCH/after.json" --list-cutoff 0
"$AFTER" results compare "$SCRATCH/before.json" "$SCRATCH/after.json" --list-cutoff 0 --per-size
"$AFTER" results compare "$SCRATCH/before.json" "$SCRATCH/after.json" \
    --output "$SCRATCH/diff.html" --chart-labels baseline candidate
"$AFTER" results compare "$SCRATCH/before.json" "$SCRATCH/after.json" \
    --output "$SCRATCH/charts" --multifile --chart-labels baseline candidate
```

The first prints a summary table for every task, followed by a text chart of the speedup at each size for each task whose change exceeds the chart cutoff (newer package versions; `--no-text-charts` turns them off). In newer versions, a row of markers below each chart's plot shows the sizes that got faster (`▲`, or `^` in ASCII) or slower (`▼`, or `v`) by more than the noise. Wiggles in the curve without markers are within the noise, and with colors on, those parts are dimmed. The second (`--per-size`) adds a breakdown for each task, with the minimum time in each file at every size and how much faster or slower the candidate is there. Newer versions also show the noise threshold at each size (`Noise`, e.g. `±8.0%`), and mark changes that don't exceed it as `(within noise)`, uncolored. Use it to see *where* a change helps or hurts without needing charts. The third renders a single self-contained HTML report with before/after charts, for the user. The fourth writes the same charts as one image file per task (named like `01 <task title>.png`) into the `charts` directory, for you to look at and to show in your report (see steps 7 and 8). Both chart commands only chart tasks whose overall change exceeds `--chart-cutoff` (default 1.10, i.e. 10%). Use `--chart-cutoff 0` to chart everything, together with `--filter` to limit charts to the tasks that matter.

Per-task images are PNG files on Apple platforms. Elsewhere (for example on Linux), the tool can only produce SVG and HTML: check with `<exe> info --image-formats`. Older package versions require the `--output` directory to exist already, so `mkdir -p` it first if you get a "must be a directory" error. Also read the warnings printed above the table: "Tasks missing from first/second file" and "Tasks with no overlapping measurements" mean that some data couldn't be compared at all.

For scripted processing, add `--table-format csv`. This prints one machine-readable table on stdout (status messages go to stderr), with times in seconds. Without `--per-size` it's the summary, with columns `task,score,overall_speedup,result,sizes,faster_sizes,slower_sizes,max_speedup,max_slowdown`. With `--per-size` it's the breakdown, with columns `task,size,before,after,speedup,threshold,result`. Here `threshold` is the factor (≥ 1) that the change must exceed to count, and `result` is `same` for changes within it. (Older versions lack the `threshold` column, and their `result` reflects any nonzero difference.) Similarly, `results show <file> [--table-format csv]` prints the raw per-size statistics of a single results file (sample count, min, mean, stddev, max). Use it to check the sample counts and spread.

### 7. Interpret the comparison correctly

The first file is the baseline and the second is the candidate. The comparison works on the **minimum** measured time at each size present in both files. A typical summary looks like this:

```
Comparing before.json (before) to after.json (after).
Tasks that changed by more than 5% overall, largest change first:
  Overall       Faster at              Slower at            Task
  54.3× faster  2 of 4, up to 104858×  2 of 4, up to 1.11×  kalimbaOrdered
  2.00× faster  4 of 4, up to 2.00×    none                 MyList<Int> append
  1.25× slower  none                   4 of 4, up to 1.25×  MyList<Int> contains
```

- **Overall**: the geometric mean of the per-size `before/after` speedup ratios, shown as a factor with its direction. Speedups and slowdowns of the same factor cancel out, but a single number still can't tell you where the change happened. Never quote it without also checking the per-size picture.
- **Faster at / Slower at**: how many sizes got faster or slower, and the largest change at any single size. In newer versions, a size only counts if its change exceeds both `--size-cutoff` (default 1.05, i.e. 5%) and the noise measured at that size: the spread across cycles (median over minimum) in each file, added together. With too few cycles to estimate noise, only the cutoff applies, and a note says so. In two runs of the same build, about 3% of sizes still counted as changed, so a few isolated "faster" or "slower" sizes are still likely noise. Compare against the A/A run. Older versions count *any* nonzero difference here, so there, a handful of "slower" sizes with a maximum of 1.02× is almost certainly noise.
- Tasks are sorted by the magnitude of their overall change, regardless of direction, so regressions and improvements are interleaved.

A result like the first row (dramatically faster at large sizes, yet slower at small ones) is common. It's an important part of the answer, and you must report it.

Older package versions (0.0.4 and earlier) print a different table: `Score Sum Improvements Regressions Name`. There, `Score` is the magnitude only (always ≥ 1 for both directions), `Sum` is the overall speedup as an *arithmetic* mean of the ratios (> 1 faster, < 1 slower; easily dominated by a few extreme sizes), and `Improvements`/`Regressions` are averages over *all* sizes that count unaffected sizes as 1.0. So they understate the per-size changes. In that format, read the direction from `Sum`, never from `Score`.

Then check *where* the change occurs, using the `--per-size` breakdown and the charts.

**Look at the charts** for every task you're going to report on: read the PNG files from step 6 as images. They show at a glance what the tables make you reconstruct: where the curves cross, whether one side stopped early, and how noisy each side is. Charts plot amortized time per element on log-log axes by default, with the baseline and candidate labeled in the legend. Each curve is drawn with a band showing the spread between the minimum and the mean + 2σ. Wide bands mean noisy data. In newer versions, both curves and their bands are drawn faded at sizes that didn't change by more than the noise, matching the summary's "Faster at" / "Slower at" counts. Full-strength parts show real changes. Read the direction from which curve is on top. If what you see contradicts your reading of the tables, trust neither: figure out why before reporting. (If only SVG is available, rely on the `--per-size` breakdown instead.)

Watch for these:
- **Curves that end early**: the task hit the amortized cutoff (10µs per element by default) and stopped measuring larger sizes. If one side stops earlier, those sizes are absent from the comparison, even though they may be where the biggest difference is.
- **Too-good-to-be-true speedups** (for example 1000×, or constant time where linear time is expected): the compiler has likely optimized the work away in one build. Re-check the task for missing `blackHole`/`identity` (see the writing guide).
- **Suspiciously slow results** (far slower than comparable standard library operations): generic code from another module that isn't `@inlinable` can't be specialized, so the benchmark measures unspecialized generic code. Check that both sides are specialized the same way (see the writing guide).
- **The control tasks moved**: environmental noise. Re-run with more interleaved rounds before drawing conclusions.
- **Unexpected scaling**: newer versions have `results complexity <file>`, which reports the apparent growth rate of each task's measured time (for example `O(n log n)`), or says why it can't judge one. Use it to confirm an algorithmic change (such as O(n²) becoming O(n)) or to catch work that was optimized away (O(1) where O(n) is expected). It measures the task as a whole, so a task doing n lookups is O(n) times the cost of one lookup. Cache effects make memory-bound work look worse than its theoretical complexity at large sizes, so report the result as measured, not as a proof. See the CLI reference for details.

### 8. Report

Give the user a concise, evidence-based summary:
- The verdict per relevant task: faster / slower / no measurable change, with the factor and the **size range** where it applies.
- The noise floor (A/A comparison), and how it compares to the observed differences.
- Any regressions, including in control or adjacent tasks. Never omit these.
- Charts: for each task you discuss, show its chart next to your analysis of it, as a Markdown image with the absolute path in angle brackets (the file names contain spaces), followed by the plain path. For example:

  ```markdown
  ![kalimbaOrdered: baseline vs. candidate](</tmp/tmp.X1y2/charts/01 kalimbaOrdered.png>)
  `/tmp/tmp.X1y2/charts/01 kalimbaOrdered.png`
  ```

  Some environments render the image inline, while terminals only show the path, so always include both. The text speedup charts from `results compare` display everywhere, terminals included: paste the chart for each key task into your report inside a fenced code block. Base your analysis on the numbers and image charts, though, not on reading the text chart. Also link the HTML report (`diff.html`), which contains every chart in one self-contained file. Offer to open it for the user (with `open` on macOS, `xdg-open` on Linux), but don't open it unasked.
- The exact setup: baseline ref, candidate state, build configuration, Swift toolchain (`swift --version`), machine, and the commands used. Point to the results files so the user can inspect them.
- Caveats: limited cycles, noisy sizes, missing data, tasks that couldn't be compared.

If the evidence is inconclusive, say so and suggest what would resolve it (more cycles, a quieter machine, a narrower size range, a better-isolated task). Don't round an inconclusive result up to an improvement.

Clean up afterwards: `git worktree remove "$SCRATCH/baseline"`. Keep the results files, the charts, and `diff.html`: your report links to them, and don't delete `$SCRATCH` unless the user asks. Ask whether new benchmark tasks should be kept in the project.

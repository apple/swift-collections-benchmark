# Benchmark executable CLI reference

Every executable that calls `benchmark.main()` provides this command-line interface. `<exe>` is the built executable (preferably `.build/release/<name>`, or `swift run -c release <name>`). Every command supports `--help`. Check it, since options can change between package versions.

## Task selection (shared by `run`, `render`, `results compare`, `results delete`)

| Option | Effect |
| --- | --- |
| `--tasks <title> ...` | Select tasks by exact title. Quote titles, since they contain spaces and `<>`. |
| `--tasks-file <path>` | Read additional task titles, one per line. |
| `-f`, `--filter <regex>` | Keep only the tasks matching the regex. Repeatable: all filters must match. |
| `-x`, `--exclude <regex>` | Drop the tasks matching the regex. Repeatable. |

With no selection, all tasks are used.

## `info`

- `<exe> info --tasks`: list all task titles defined by the executable.
- `<exe> info --image-formats`: the chart formats this platform can render. PNG/PDF need CoreGraphics (Apple platforms); SVG and HTML work everywhere.
- `<exe> info --themes`: list the built-in chart themes.

## `run <output-file>`

Measures the selected tasks and **appends** the measurements to the JSON results file (creating it if needed). Partial progress is saved, so it's safe to interrupt.

| Option | Default | Notes |
| --- | --- | --- |
| `--cycles <n>` | unlimited | Passes over all sizes. Without it, the run never stops on its own. **Always pass it in automated use.** |
| `--min-size`, `--max-size` | 1, 1M | Size range. Accepts suffixes such as `16k`, `2M`. |
| `--sizes <n> ...` | | Explicit sizes. Overrides the size range. |
| `--smoothness <n>` | 3 | Size subdivisions between powers of two (1–6). Lower is faster with fewer points. |
| `--iterations <n>` | 3 | Minimum repetitions per task/size measurement. The minimum time is kept. |
| `--min-duration <time>` | 10ms | Keep repeating each measurement for at least this long. |
| `--max-duration <time>` | none | Stop repeating each measurement after this long. |
| `--amortized-cutoff <time>` | 10µs | Stop measuring a task at larger sizes once its per-element time exceeds this (only after 1s of absolute time). |
| `--disable-cutoff` | | Disable the cutoff. Beware of quadratic tasks. |
| `--input-pool auto\|<n>` | auto | Number of different inputs to rotate through per task/size measurement (newer versions). `auto` uses up to 512 at small sizes and 1 from 256k up, so branch predictors can't memorize the input. `1` reuses a single input, as older versions did. Don't compare results collected with different settings. |
| `--isolate-cycles` / `--no-isolate-cycles` | on | Run each cycle in a new process (newer versions; macOS, Linux, and Windows). Variation that's fixed per process, such as hash seeds and memory layout, then shows up as noise between cycles, where `results compare` accounts for it. `--no-isolate-cycles` runs all cycles in one process, as older versions did. |
| `--mode append\|replace\|replace-all` | append | How to treat existing data in the output file. |
| `--label <label>` | none | Tag all task IDs with a label (lets several variants coexist in one file). |
| `-n`, `--dry-run` | | Print the selected tasks and exit. |
| `--format pretty\|compact` | compact | JSON formatting of the output file. |
| `--source-url <url>` | none | Base URL to record source links for the tasks. |
| `--charset unicode\|ascii` | unicode | Characters used in progress output (`ascii` prints `us` instead of `µs`). |

Time values accept units like `ns`, `us`/`µs`, `ms`, `s`.

## `render <results-file> <image-file>`

Draws one chart of the selected tasks. The format comes from the extension (`.png`, `.pdf`, `.svg`).

Chart options (also accepted by `results compare` and `library render`):

| Option | Default | Notes |
| --- | --- | --- |
| `--amortized true\|false` | true | Plot time per element (time ÷ size) instead of total time. |
| `--linear-size`, `--linear-time` | log scales | Switch an axis to a linear scale. |
| `--min-size`, `--max-size`, `--min-time`, `--max-time` | data range | Axis bounds. |
| `--bottom-statistic`, `--center-statistic`, `--top-statistic` | minimum, mean, sigma2 | The band drawn for each curve (`minimum\|mean\|sigma1\|sigma2\|maximum\|none`). |
| `--percentile <p>` | 100 | Discard samples above this percentile (outlier removal). |
| `--width`, `--height`, `--scale` | 1280, 480, 2 | Image geometry. |
| `--theme <name>`, `--theme-file <path>` | light | Appearance. |

## `results` subcommands

- `results compare <first> <second>`: summarize the differences between two results files (first = baseline, second = candidate). Prints a table of the overall change per task, with the number of faster and slower sizes, sorted by the magnitude of the change. See the interpretation section in `SKILL.md`.
  - `--list-cutoff <factor>` (default 1.05, i.e. 5%; 0 lists all tasks): hide tasks whose overall change is smaller, in either direction.
  - `--size-cutoff <factor>` (default 1.05; 0 means no minimum; in versions after 0.0.4): only count a size as faster or slower if its change exceeds this factor *and* the noise measured across cycles at that size in both files. Prints a note if some measurements have fewer than 3 cycles (so noise can't be estimated) or if the two files' cycle counts differ by 2× or more.
  - `--output <path>`: also render charts. A `.html` path gives one document. With `--multifile`, the path is a directory that receives one image per task (PNG on Apple platforms, SVG elsewhere), named `NN <task title>.<ext>`; missing directories are created (in versions after 0.0.4). Newer versions draw the curves and their bands faded at sizes that didn't change beyond the noise (see `--size-cutoff`).
  - `--chart-cutoff <factor>` (default 1.10, i.e. 10%; 0 charts all tasks), `--max-charts <n>`.
  - `--chart-labels <before> <after>`: legend labels (default `before after`).
  - `--first-label`, `--second-label`: compare labeled tasks (from `run --label`). This lets you compare two variants stored in one file.
  - `--per-size`: also print a per-size breakdown for each listed task (the minimum times before and after at each size, the noise threshold, and the change, marked `(within noise)` if it doesn't exceed the threshold).
  - `--table-format text|csv` (default text): in `csv`, print a single table on stdout (the per-size breakdown if `--per-size` is given, otherwise the summary), with times in seconds. Status messages go to stderr.
  - `--text-charts` / `--no-text-charts` (default on): after the summary, print a text chart of the speedup at each size for each task that passes `--chart-cutoff` / `--max-charts`. Never printed in `csv` format. Below the plot, `▲`/`▼` (`^`/`v` in ASCII) mark sizes that got faster/slower by more than the noise (see `--size-cutoff`). With colors on, only those parts of the curve are green or red; the rest is dimmed.
  - `--text-chart-width <n>` (default 76, including axis labels) and `--text-chart-height <n>` (default 12 lines): text chart dimensions. The default width fits an 80-column terminal and labels every other power of two from 1 to 1M.
  - `--charset unicode|ascii` (default unicode): characters used in text output. `ascii` prints factors as `2x` instead of `2×`, microseconds as `us` instead of `µs`, and draws text charts with ASCII characters only (task names are printed as is).
  - `--color auto|always|never` (default auto): color faster rows green and slower rows red. `auto` only colors output when stdout is a terminal that supports it and `NO_COLOR` is unset. Pass `--color never` if you capture output through a pseudo-terminal and the escape sequences get in the way.
  - Accepts the task selection and chart options too.
- `results complexity <file>` (newer versions): estimate the apparent growth rate of each task's measured time: O(1), O(log n), O(n), O(n log n), O(n²), or O(n³) (plus O(1/n) and O(log n/n) with `--amortized`). Works on the minimum time at each size, over the upper half of each task's size range on a log scale by default, to skip small-size overheads. A growth rate fits if the time divided by it drifts by no more than `--tolerance` (default 1.25) across the range, either directly or after subtracting lower-order terms (the next slower rate and a constant) that make up less than half the time at the largest size. The `Result` column is `clear` (one fits), `ambiguous` (several fit, listed as `O(n) or O(n log n)`), `unclear` (none fit; the neighbors are listed, as in `O(n log n)–O(n²)?`), `irregular` (too scattered to judge), or `insufficient` (fewer than 5 sizes, or a range narrower than 8×). `tentative` means the log-log slope is still changing within the range. `Exponent` is the slope of the log-log fit (e.g. `n^1.10` for O(n log n) over 1k–1M).
  - `--min-size`, `--max-size`: analyze this size range instead of the upper half.
  - `--amortized`: analyze the time per element.
  - `--details`: per task, show each growth rate's drift (with its noise uncertainty), its largest deviation from the trend, and the fit with lower-order terms subtracted.
  - `--table-format text|csv`: in `csv`, print one table: the per-growth-rate details with `--details`, otherwise a summary with columns `task,complexity,result,tentative,best_fit,exponent,min_size,max_size,sizes,drift,note`.
  - Also accepts task selection, `--charset`, and `--color`.
- `results show <file>`: print per-size statistics (`size`, `samples`, `min`, `mean`, `stddev`, `max`) for each task. Options: task selection, `--min-size`, `--max-size`, `--amortized` (divide times by size), `--percentile`, `--table-format text|csv`, `--charset unicode|ascii`. In CSV format, sizes are plain integers and times are in seconds.
- `results list-tasks <file> [--sizes] [--exclude-empty] [--urls]`: show the tasks in a results file and their size ranges.
- `results merge --input <file> ... --output <file>`: combine results files.
- `results delete <file>` with a task or size selection (`--all-sizes`, `-n` for a dry run): remove data.

## `library` subcommands

Libraries are JSON files describing a hierarchy of predefined charts (see `ChartLibrary` in the package sources, or the Getting Started guide).

- `library list <library.json> [--tasks] [--images]`
- `library run <results-file> --library <library.json> [run options]`: run every task used by the library. Also accepts `--charset`.
- `library render <results-file> --library <library.json> --output <path> [chart options]`: render all the charts (a directory, or a single `.html`).

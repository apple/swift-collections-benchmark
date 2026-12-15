# Writing CollectionsBenchmark tasks

## Package setup

A benchmark is an executable target that depends on the `CollectionsBenchmark` product. It's best kept in its own package, so the code under test doesn't gain a dependency:

```
MyPackage/
  Package.swift            # the code under test (unchanged)
  Sources/MyLibrary/...
  Benchmarks/
    Package.swift          # benchmark-only package
    Sources/my-benchmark/main.swift
```

`Benchmarks/Package.swift`:

```swift
// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "MyPackageBenchmarks",
  products: [
    .executable(name: "my-benchmark", targets: ["my-benchmark"]),
  ],
  dependencies: [
    .package(path: ".."),
    .package(url: "https://github.com/apple/swift-collections-benchmark", from: "0.0.4"),
  ],
  targets: [
    .executableTarget(
      name: "my-benchmark",
      dependencies: [
        .product(name: "MyLibrary", package: "MyPackage"),
        .product(name: "CollectionsBenchmark", package: "swift-collections-benchmark"),
      ]),
  ]
)
```

Match the package's existing `swift-tools-version` and platform requirements. (Note that newer versions of swift-collections-benchmark require a Swift 6.2 or later toolchain to build, whatever the tools version of the benchmark package. Check `swift --version` if resolution or building fails.) The package identity for a path dependency is the directory name of the parent package, so adjust `package:` accordingly.

Benchmarks can only call the **public** API of the library under test (`@testable import` requires building with testing enabled, which is normally only done for debug builds). If the change is to an internal function, benchmark it through the public operations that use it.

## Minimal benchmark

```swift
import CollectionsBenchmark
import MyLibrary

var benchmark = Benchmark(title: "MyLibrary")

benchmark.addSimple(
  title: "MyList<Int> init from array",
  input: [Int].self
) { input in
  blackHole(MyList(input))
}

benchmark.main()
```

`benchmark.main()` parses the command line and provides the full CLI (`run`, `render`, `results compare`, etc.).

## Inputs

**Make the size the working set.** The package varies a single parameter, the size *n*, and results are only meaningful if *n* is the size of the data the code under test works on: the number of elements in the collection, the number of items to sort, and so on. Choose input types and task bodies so that this holds. For example, to benchmark lookups in a set, build a set of *n* elements and look up *n* (or a fixed fraction of *n*) keys. Don't build a fixed-size set and vary the number of lookups. If the code has other parameters that affect performance, fix each one to a representative value per task and put it in the task title, instead of encoding it as the size.

Each task declares an input *type*. For every size, the framework generates input values for each type (newer versions generate a pool of several; see below) and shares them among all tasks with that input type. Built-in generators:

| Input type | Generated value for size *n* |
| --- | --- |
| `Int.self` | `n` itself |
| `[Int].self` | `(0 ..< n).shuffled()` |
| `([Int], [Int]).self` | two independent shuffles of `0 ..< n` (for example, contents and lookup order) |
| `Benchmark.Insertions.self` | `.values`: random `[Int]` where `values[i] <= i` (valid insertion indices) |

Register custom input types before adding the tasks that use them:

```swift
benchmark.registerInputGenerator(for: [String].self) { size in
  (0 ..< size).map { String($0) }.shuffled()
}
```

Inputs are random, but shared between tasks within a run. Across separate runs (baseline vs. candidate) the shuffles differ. That's fine, because results use the minimum of many measurements. But it's one reason to collect several cycles.

In newer versions, each task/size measurement rotates through a **pool of different inputs** instead of reusing a single one (`run --input-pool`, default `auto`: up to 512 inputs at small sizes, down to a single input from 256k up). Repeatedly processing the same input lets the processor's branch predictors memorize it: in tests on an M1 Pro, this made sorting and other code with data-dependent branches look ~1.3–1.7× faster at sizes between ~16 and ~4k. The flip side is that inputs are now warm rather than hot in the cache, which makes very cheap, branch-free loops (like summing an array) look up to ~1.8× slower at those sizes. Use `--input-pool 1` if you specifically want to measure the hot, memorized case, and never compare results collected with different input pool settings.

Newer versions also run each cycle in a separate process by default (`run --isolate-cycles`), so that per-process variation such as the random seed of hashed collections shows up as noise between cycles. So don't rely on global state (caches, counters, lazily initialized data) persisting from one cycle to the next.

## `addSimple` vs. `add`

`addSimple(title:input:) { input in ... }` times the entire closure. Use it when the whole closure *is* the operation being measured.

`add(title:input:) { input in ... return { timer in ... } }` separates **setup** from **measurement**:
- The outer closure runs untimed, once per input. Build the data structures here. (Newer versions call it once for each input in the input pool, up to 512 times per size, but stop preparing more instances once setup has taken `--min-duration`. So keep setup free of side effects, and don't rely on it running exactly once.)
- The returned closure (`(inout Timer) -> Void`) is the timed body. It is **called multiple times** on the same captured state (repetitions until `--iterations` and `--min-duration` are satisfied, and the minimum time is reported). With an input pool, the instances prepared for different inputs take turns, but each one still keeps its own captured state across its repetitions.
- Return `nil` from the outer closure to skip a size (for example, an unsupported size).

```swift
benchmark.add(
  title: "MyList<Int> contains",
  input: ([Int], [Int]).self
) { input, lookups in
  let list = MyList(input)          // setup: not timed
  return { timer in
    for value in lookups {          // timed
      precondition(list.contains(value))
    }
  }
}
```

### Mutating benchmarks: rebuild state inside the body, and time only the operation

Because the body runs repeatedly, a benchmark that mutates captured state measures a different workload on every repetition (for example, the second iteration inserts into an already-full set). Create fresh state inside the body, and use `timer.measure { }` to exclude that setup from the measurement:

```swift
benchmark.add(
  title: "MyList<Int> append",
  input: [Int].self
) { input in
  return { timer in
    var list = MyList<Int>()        // fresh state each repetition, not timed
    timer.measure {                 // only this block is timed
      for i in input {
        list.append(i)
      }
    }
    blackHole(list)
  }
}
```

Rules for `timer.measure`: call it at most once per body invocation, and either always or never within a given task.

Copy-on-write types: `var copy = capturedValue` followed by a mutation triggers a full copy inside the timed region. That's usually *not* what you want to measure. Build the copy before `timer.measure`, and force the uniqueness copy there too (for example, with a trivial mutation) if necessary.

### Bulk vs. nested timing: they measure slightly different things

Whether a task calls `timer.measure` changes *how* it's timed, and therefore what the result means. This is most visible for very short operations:

- **Bulk timing** (`addSimple`, or `add` without `timer.measure`): the package reads the clock once around a batch of up to 100 back-to-back calls of the body, and divides by the number of calls. The cost of reading the clock is spread across the batch, so it's negligible (about 0.4 ns per call on an M1 Pro). But consecutive calls can overlap in the processor, which executes independent instructions out of order. So for operations of a few nanoseconds, the result is closer to the *throughput* of back-to-back calls than to the time one call takes on its own. For example, a ~12 ns chain of dependent arithmetic measured ~4 ns per call when called back to back.
- **Nested timing** (`timer.measure`): every call is timed individually, with barriers that keep the timed code from overlapping with the code around it, so the result is the time of one *isolated* run. Each measurement includes a fixed overhead for reading the clock (about 40 ns on an M1 Pro), which the package calibrates and subtracts. The clock only ticks every ~42 ns on Apple silicon, so the package averages many runs to measure shorter durations.

Consequences:
- **Below ~10 ns, nested timing can't resolve differences.** Results there are dominated by the overhead and clock resolution: they read a few nanoseconds low, and anything that would come out below 1 ns is reported as 1 ns.
- **For longer operations, nested results read slightly higher than bulk results** for the same code: about 10–20 ns in our tests (about 1–2% at microsecond scale), because each run is measured in isolation.
- **Compare like with like.** Before/after comparisons of the same task are fine, since both sides are timed the same way. But don't compare a bulk task's numbers to a nested task's numbers, and don't compare nested results from package versions before these timing changes with newer ones.
- **Keep timed regions long.** If you need `timer.measure` (for example, for per-repetition setup) and the operation is short, time many operations in one `timer.measure` block, so that the timed region lasts at least a microsecond or so. Then the overhead and resolution of the clock don't matter. (The append example above does this: it times a whole loop of appends, not a single one.)

## Defeating the optimizer

Release builds aggressively remove unused work. Results that are suspiciously fast or flat usually mean the work was eliminated.

- `blackHole(x)`: pass every computed result that's otherwise unused, so it can't be dead-code eliminated.
- `identity(x)`: wrap constant or loop-invariant inputs, so the computation can't be hoisted out of the loop or constant-folded.
- `precondition(...)` on results (as in the `contains` example) both validates correctness and keeps the work alive.

Validate correctness in the benchmark too. A "faster" implementation that returns wrong answers isn't faster.

## Letting the optimizer specialize generic code

The opposite problem is just as common: the benchmark executable is a separate module, so it can only call *public* API of the code under test. A generic function in another module can't be specialized for the concrete types the benchmark uses unless it is `@inlinable`. Without that, the benchmark measures slow, unspecialized generic code (dynamic dispatch through witness tables, boxing), and the results can be off by an order of magnitude or more.

- Check that the public generic entry points being benchmarked (and the internal helpers they call) are `@inlinable` (helpers can be `@usableFromInline internal`). Do this for **both** the baseline and the candidate. Comparing a specialized build against an unspecialized one measures the annotations, not the change.
- If the user's code deliberately isn't `@inlinable` (for example, for ABI or resilience reasons), that's how real clients see it too. Benchmark it as is, but say so in the report.
- Results that are suspiciously slow (for example, far slower than an equivalent standard library operation, or than earlier measurements) are a hint that specialization isn't happening.

## Task titles and selection

- Titles are the task identity in results files and in comparisons. They must be **unique** and **identical** between the baseline and candidate builds. Don't rename tasks between the two builds.
- Use a consistent naming scheme so `--filter` regexes select useful groups. For example, `"<Type><Element> <operation>[, <variant>]"`: `"MyList<Int> append"`, `"MyList<Int> append, reserving capacity"`.
- Add comparison tasks for related types (for example, `Array<Int> append`) when they help put the numbers in context. They also act as control tasks, since their performance shouldn't change.
- `maxSize:` on `add`/`addSimple` caps the sizes a task runs at (useful for inherently quadratic operations).

## What to cover for a change

- The operation(s) the change targets, at both small and large sizes.
- Variants that hit different code paths: empty or tiny inputs, sorted vs. random order, unique vs. duplicate elements, reserved vs. unreserved capacity, value types vs. reference types, `Int` vs. a larger or non-trivial element type.
- Adjacent operations on the same type that could regress (for example, a faster insert that slows down lookups or iteration).

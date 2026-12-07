# zbtree

An fast B-tree written in Zig.

Requires Zig 0.17.1 or later.

## Features

- O(log n) inserts, lookups, deletes, and seeks.
- O(1) copy-on-write snapshots with `copy()`. Copies share reference-counted
  nodes.
- O(log n) access by position (`getAt`, `indexOf`, `insertAt`, `deleteAt`).
- Fast with strings using prefixes.
- Optimized for high performance and low memory.
- Extensively tested using unit tests and fuzzing.

## Example

```zig
const std = @import("std");
const zbtree = @import("zbtree");

fn printUser(_: void, key: []const u8, name: []const u8) !void {
    std.debug.print("{s} {s}\n", .{ key, name });
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    // Create a map
    const Users = zbtree.map.Map([]const u8, []const u8, .{});
    var users: Users = .init();
    defer users.deinit(gpa);

    // Add some users
    _ = try users.insert(gpa, "user:4", "Andrea");
    _ = try users.insert(gpa, "user:6", "Andy");
    _ = try users.insert(gpa, "user:2", "Andy");
    _ = try users.insert(gpa, "user:1", "Jane");
    _ = try users.insert(gpa, "user:5", "Janet");
    _ = try users.insert(gpa, "user:3", "Steve");

    // Iterate over the map in key order and print each user
    try users.ascent(void, {}, printUser);
    std.debug.print("\n", .{});

    // Delete a couple of users
    _ = try users.delete(gpa, "user:5");
    _ = try users.delete(gpa, "user:1");

    // Print the map again
    try users.ascent(void, {}, printUser);
}

// Output:
// user:1 Jane
// user:2 Andy
// user:3 Steve
// user:4 Andrea
// user:5 Janet
// user:6 Andy
//
// user:2 Andy
// user:3 Steve
// user:4 Andrea
// user:6 Andy
```

## Running the tests

```sh
zig build test
```

This runs the unit, iterative, and property tests.

To fuzz the property tests' operations and allocation failures, run
`zig build test --fuzz`.

For a bounded run, use `zig build test --fuzz=2K` (about 5 minutes) or
`zig build test --fuzz=10K` (about 20 minutes). Both run every fuzz test for
that many rounds, one after another, and show no progress until they finish.

## Running the benchmarks

The benchmarks need an explicit release mode: `-Doptimize=safe` or
`-Doptimize=fast`. By default each benchmark uses 1,000,000 items and reports
the median of 50 runs. Use `--items`/`-n` and `--runs`/`-r` after `--` to change
this, or set the `N` and `R` environment variables.

### zbtree against tidwall/btree

Requires Go.

```sh
zig build bench -Doptimize=safe
zig build bench -Doptimize=safe -- --items 100000 --runs 10
```

Runs every operation for `int32`, `uint64`, and string keys against the
[tidwall/btree](https://github.com/tidwall/btree).

To use linear search instead of the default node search, add
`-Dsearch-mode=linear`.

### zbtree against other B-trees

Requires Go and Cargo. The first run downloads [frozenca/BTree](https://github.com/frozenca/BTree).

```sh
zig build bench-all -Doptimize=safe
zig build bench-all -Doptimize=safe -- --items 100000 --runs 10
```

Compares zbtree with [tidwall/btree](https://github.com/tidwall/btree),
[google/btree](https://github.com/google/btree), Rust's [`BTreeSet`](https://github.com/rust-lang/rust/blob/main/library/alloc/src/collections/btree/set.rs),
and [frozenca/btree](https://github.com/frozenca/BTree) on `insert(seq)`, `insert(rand)`, `get(seq)`, and `get(rand)`,
using key-only collections.

### Filtering `zig build bench`

`zig build bench` also accepts these options after `--`:

- `--type=int32|uint64|string` runs one key type only.
- `--bench='get(rand),insert(seq)'` runs only the listed operations.

```sh
zig build bench -Doptimize=safe -- --type=uint64 --bench='get(rand),insert(seq)'
```

## Performance

All results below are from an Apple M3 Max (14 cores) with:

- Zig 0.17.1
- Go 1.27.4
- Rust 1.100.0 (release profile)
- C++: Clang 22.1.8 with `-std=c++20`, always built in ReleaseFast to match
  the `-O3` build in [tidwall/btree-bench](https://github.com/tidwall/btree-bench)

> [!NOTE]
> These benchmarks were run with `-Doptimize=safe`, which keeps Zig's runtime
> safety checks on. `-Doptimize=fast` gives faster results but turns those
> checks off.

### zbtree vs tidwall/btree

Results of `zig build bench`:

```text
❯ zig build bench -Doptimize=safe -- --items 200000 --runs 10
zbtree (Zig) vs tidwall/btree (Go)
200,000 items · median of 10 runs · 2 warmups
  Zig        ReleaseSafe · runtime safety ON · std.heap.smp_allocator · search mode auto
  Zig arena  same build · per-sample ArenaAllocator (reference only, not scored)
  Go         go1.27.4 · GOMAXPROCS=14 · bounds checks ON
ns/op = median time per operation, lower is better.
Result compares Zig vs Go; differences under 10% are ties.

int32 keys
operation             Zig ns/op     Go ns/op   result                Zig arena
insert(seq)                 9.5         14.7   Zig 1.55x faster           10.9
pushBack(seq)               6.3         14.4   Zig 2.31x faster            7.1
pushFront(seq)             19.1         26.2   Zig 1.37x faster           20.0
insert(rand)               65.2         64.5   tie (0.9%)                 64.8
get(seq)                   11.1         28.9   Zig 2.60x faster           11.4
get(rand)                  49.5         59.5   Zig 1.20x faster           47.5
getMut(rand)               52.4         62.8   Zig 1.20x faster           49.8
set(existing)              52.7         62.6   Zig 1.19x faster           50.5
replace                    53.8         60.6   Zig 1.13x faster           52.5
seek                       52.1         70.6   Zig 1.36x faster           49.3
seekNext                   52.1         77.5   Zig 1.49x faster           49.9
seekPrev                   51.7         88.3   Zig 1.71x faster           48.7
indexOf                    75.5         75.9   tie (0.4%)                 72.6
getAt                      46.9         58.5   Zig 1.25x faster           44.4
getAtMut                   48.3         60.8   Zig 1.26x faster           45.0
ascentMut                   0.9          2.1   Zig 2.39x faster            0.9
descentMut                  1.0          2.1   Zig 2.15x faster            1.0
delete(rand)               62.2         76.1   Zig 1.22x faster           60.3
deleteAt(front)            19.1         24.1   Zig 1.26x faster           19.0
popFront                   18.6         23.7   Zig 1.27x faster           19.2
popBack                     5.3         15.7   Zig 2.97x faster            5.2
deleteRangeAt(ret)          1.0          3.7   Zig 3.81x faster            1.0
deleteRange(ret)            1.0          4.0   Zig 4.00x faster            1.0
release                     1.8          4.0   Zig 2.20x faster            1.8
copy                        3.5          7.3   Zig 2.11x faster            3.7

uint64 keys
operation             Zig ns/op     Go ns/op   result                Zig arena
insert(seq)                 9.6         19.7   Zig 2.04x faster           11.1
pushBack(seq)               6.6         20.0   Zig 3.04x faster            7.6
pushFront(seq)             21.3         34.6   Zig 1.62x faster           22.4
insert(rand)               62.8         65.6   tie (4.5%)                 62.4
get(seq)                   19.1         30.7   Zig 1.61x faster           18.5
get(rand)                  47.9         59.8   Zig 1.25x faster           47.3
getMut(rand)               51.4         62.4   Zig 1.21x faster           50.4
set(existing)              53.3         60.1   Zig 1.13x faster           52.1
replace                    52.2         60.8   Zig 1.16x faster           51.2
seek                       52.4         68.0   Zig 1.30x faster           51.6
seekNext                   52.4         74.0   Zig 1.41x faster           52.1
seekPrev                   52.0         74.3   Zig 1.43x faster           51.0
indexOf                    71.4         76.7   tie (7.3%)                 71.1
getAt                      49.2         56.4   Zig 1.15x faster           46.1
getAtMut                   48.1         56.6   Zig 1.18x faster           46.0
ascentMut                   0.9          2.0   Zig 2.29x faster            0.9
descentMut                  0.9          2.0   Zig 2.27x faster            0.9
delete(rand)               63.5         74.2   Zig 1.17x faster           62.8
deleteAt(front)            19.2         25.9   Zig 1.35x faster           21.0
popFront                   20.0         24.8   Zig 1.24x faster           20.2
popBack                     5.0         15.7   Zig 3.13x faster            5.2
deleteRangeAt(ret)          1.0          4.3   Zig 4.44x faster            0.9
deleteRange(ret)            1.0          4.4   Zig 4.49x faster            0.9
release                     1.8          4.0   Zig 2.24x faster            1.9
copy                        3.5          7.0   Zig 2.04x faster            3.7

string keys
operation             Zig ns/op     Go ns/op   result                Zig arena
insert(seq)                19.4         36.2   Zig 1.87x faster           21.2
pushBack(seq)              10.7         28.2   Zig 2.63x faster           12.6
pushFront(seq)             29.0         48.4   Zig 1.67x faster           29.6
insert(rand)              132.0        168.1   Zig 1.27x faster          131.6
get(seq)                   43.9         68.2   Zig 1.55x faster           43.4
get(rand)                 104.8        142.9   Zig 1.36x faster          100.8
getMut(rand)              103.2        145.8   Zig 1.41x faster          100.5
set(existing)             106.0        146.4   Zig 1.38x faster          103.9
replace                   102.9        141.6   Zig 1.38x faster          100.9
seek                      103.3        266.2   Zig 2.58x faster          105.0
seekNext                  104.2        252.2   Zig 2.42x faster          101.7
seekPrev                  105.4        254.6   Zig 2.41x faster          102.4
indexOf                   118.2        250.4   Zig 2.12x faster          117.0
getAt                      62.5         68.6   tie (9.8%)                 56.3
getAtMut                   62.2         74.9   Zig 1.20x faster           55.4
ascentMut                   2.4          5.7   Zig 2.42x faster            2.3
descentMut                  2.5          5.9   Zig 2.33x faster            2.5
delete(rand)              130.5        167.5   Zig 1.28x faster          127.6
deleteAt(front)            28.1         36.7   Zig 1.31x faster           25.4
popFront                   28.4         38.0   Zig 1.34x faster           25.1
popBack                     7.4         19.5   Zig 2.61x faster            7.6
deleteRangeAt(ret)          3.2          8.2   Zig 2.58x faster            3.2
deleteRange(ret)            3.2          8.4   Zig 2.63x faster            3.2
release                     1.8          4.6   Zig 2.55x faster            1.9
copy                        3.5          7.5   Zig 2.17x faster            3.7

Summary (Zig vs Go; ties within 10%)
                 Zig faster   tie   Go faster
int32                    23     2           0
uint64                   23     2           0
string                   24     1           0
all                      70     5           0
```

### zbtree vs other B-trees

Results of `zig build bench-all`, using the operations and key-only collections
from the [tidwall/btree-bench](https://github.com/tidwall/btree-bench) comparison.

```text
❯ zig build bench-all -Doptimize=safe
Benchmarking 1,000,000 items, 50 runs, using the median

zbtree (Zig)
  optimize=ReleaseSafe safety=on allocator=smp search=auto values=void warmups=2
tidwall/btree/v2 (Go, btree.Map)
  go=go1.27.4 GOMAXPROCS=14 values=struct{} warmups=2
google/btree (Go, btree.BTreeG)
  go=go1.27.4 GOMAXPROCS=14 degree=32 warmups=2
rust/btree (Rust, std::collections::BTreeSet)
  rustc=1.100.0 profile=release warmups=2
frozenca/btree (C++, frozenca::BTreeSet)
  compiler=clang-22.1.8 std=c++20 fanout=64 warmups=2

### int32 keys

zbtree
insert(seq)        1,000,000 ops in   0.009 secs     8.7 ns/op   114,827,595 op/sec
insert(rand)       1,000,000 ops in   0.066 secs    65.7 ns/op    15,217,312 op/sec
get(seq)           1,000,000 ops in   0.012 secs    11.7 ns/op    85,117,857 op/sec
get(rand)          1,000,000 ops in   0.052 secs    52.3 ns/op    19,116,880 op/sec

tidwall/btree/v2
insert(seq)        1,000,000 ops in   0.012 secs    12.2 ns/op    81,915,176 op/sec
insert(rand)       1,000,000 ops in   0.066 secs    66.3 ns/op    15,075,935 op/sec
get(seq)           1,000,000 ops in   0.034 secs    33.6 ns/op    29,769,694 op/sec
get(rand)          1,000,000 ops in   0.066 secs    65.8 ns/op    15,199,618 op/sec

google/btree
insert(seq)        1,000,000 ops in   0.056 secs    55.6 ns/op    18,001,341 op/sec
insert(rand)       1,000,000 ops in   0.155 secs   155.2 ns/op     6,443,319 op/sec
get(seq)           1,000,000 ops in   0.071 secs    70.6 ns/op    14,165,802 op/sec
get(rand)          1,000,000 ops in   0.154 secs   154.3 ns/op     6,479,971 op/sec

rust/btree
insert(seq)        1,000,000 ops in   0.042 secs    41.9 ns/op    23,869,481 op/sec
insert(rand)       1,000,000 ops in   0.091 secs    91.0 ns/op    10,988,045 op/sec
get(seq)           1,000,000 ops in   0.032 secs    31.9 ns/op    31,351,239 op/sec
get(rand)          1,000,000 ops in   0.088 secs    88.3 ns/op    11,331,038 op/sec

frozenca/btree
insert(seq)        1,000,000 ops in   0.070 secs    69.6 ns/op    14,358,386 op/sec
insert(rand)       1,000,000 ops in   0.079 secs    78.8 ns/op    12,694,725 op/sec
get(seq)           1,000,000 ops in   0.034 secs    34.1 ns/op    29,285,292 op/sec
get(rand)          1,000,000 ops in   0.070 secs    70.4 ns/op    14,204,562 op/sec

### uint64 keys

zbtree
insert(seq)        1,000,000 ops in   0.009 secs     8.9 ns/op   112,038,014 op/sec
insert(rand)       1,000,000 ops in   0.065 secs    65.5 ns/op    15,274,015 op/sec
get(seq)           1,000,000 ops in   0.022 secs    21.5 ns/op    46,487,393 op/sec
get(rand)          1,000,000 ops in   0.059 secs    58.6 ns/op    17,054,066 op/sec

tidwall/btree/v2
insert(seq)        1,000,000 ops in   0.014 secs    13.5 ns/op    73,859,787 op/sec
insert(rand)       1,000,000 ops in   0.072 secs    72.2 ns/op    13,847,946 op/sec
get(seq)           1,000,000 ops in   0.035 secs    34.7 ns/op    28,848,546 op/sec
get(rand)          1,000,000 ops in   0.068 secs    68.5 ns/op    14,599,143 op/sec

google/btree
insert(seq)        1,000,000 ops in   0.057 secs    56.8 ns/op    17,595,333 op/sec
insert(rand)       1,000,000 ops in   0.164 secs   163.8 ns/op     6,106,615 op/sec
get(seq)           1,000,000 ops in   0.071 secs    70.5 ns/op    14,176,027 op/sec
get(rand)          1,000,000 ops in   0.163 secs   162.9 ns/op     6,139,137 op/sec

rust/btree
insert(seq)        1,000,000 ops in   0.042 secs    42.2 ns/op    23,686,298 op/sec
insert(rand)       1,000,000 ops in   0.093 secs    92.6 ns/op    10,796,843 op/sec
get(seq)           1,000,000 ops in   0.032 secs    31.9 ns/op    31,378,742 op/sec
get(rand)          1,000,000 ops in   0.092 secs    92.4 ns/op    10,828,213 op/sec

frozenca/btree
insert(seq)        1,000,000 ops in   0.073 secs    72.7 ns/op    13,761,901 op/sec
insert(rand)       1,000,000 ops in   0.086 secs    85.6 ns/op    11,678,604 op/sec
get(seq)           1,000,000 ops in   0.034 secs    34.2 ns/op    29,256,768 op/sec
get(rand)          1,000,000 ops in   0.076 secs    75.6 ns/op    13,229,489 op/sec

### string keys

zbtree
insert(seq)        1,000,000 ops in   0.020 secs    19.8 ns/op    50,468,516 op/sec
insert(rand)       1,000,000 ops in   0.162 secs   161.7 ns/op     6,183,973 op/sec
get(seq)           1,000,000 ops in   0.048 secs    47.7 ns/op    20,952,299 op/sec
get(rand)          1,000,000 ops in   0.153 secs   153.0 ns/op     6,534,084 op/sec

tidwall/btree/v2
insert(seq)        1,000,000 ops in   0.037 secs    36.6 ns/op    27,315,687 op/sec
insert(rand)       1,000,000 ops in   0.234 secs   234.0 ns/op     4,272,865 op/sec
get(seq)           1,000,000 ops in   0.074 secs    74.5 ns/op    13,431,367 op/sec
get(rand)          1,000,000 ops in   0.213 secs   212.9 ns/op     4,697,459 op/sec

google/btree
insert(seq)        1,000,000 ops in   0.116 secs   115.9 ns/op     8,625,262 op/sec
insert(rand)       1,000,000 ops in   0.326 secs   325.6 ns/op     3,071,161 op/sec
get(seq)           1,000,000 ops in   0.122 secs   121.7 ns/op     8,214,170 op/sec
get(rand)          1,000,000 ops in   0.302 secs   301.8 ns/op     3,313,523 op/sec

rust/btree
insert(seq)        1,000,000 ops in   0.138 secs   137.7 ns/op     7,259,903 op/sec
insert(rand)       1,000,000 ops in   0.253 secs   253.3 ns/op     3,948,393 op/sec
get(seq)           1,000,000 ops in   0.089 secs    89.0 ns/op    11,234,372 op/sec
get(rand)          1,000,000 ops in   0.348 secs   348.3 ns/op     2,871,100 op/sec

frozenca/btree
insert(seq)        1,000,000 ops in   0.134 secs   134.3 ns/op     7,447,513 op/sec
insert(rand)       1,000,000 ops in   0.288 secs   288.4 ns/op     3,467,774 op/sec
get(seq)           1,000,000 ops in   0.146 secs   146.0 ns/op     6,850,454 op/sec
get(rand)          1,000,000 ops in   0.302 secs   301.8 ns/op     3,313,618 op/sec

### ns/op by implementation (lower is better, * marks the fastest)

int32 keys
operation          zbtree    tidwall/btree/v2    google/btree    rust/btree    frozenca/btree
insert(seq)           8.7*               12.2            55.6          41.9              69.6
insert(rand)         65.7*               66.3           155.2          91.0              78.8
get(seq)             11.7*               33.6            70.6          31.9              34.1
get(rand)            52.3*               65.8           154.3          88.3              70.4

uint64 keys
operation          zbtree    tidwall/btree/v2    google/btree    rust/btree    frozenca/btree
insert(seq)           8.9*               13.5            56.8          42.2              72.7
insert(rand)         65.5*               72.2           163.8          92.6              85.6
get(seq)             21.5*               34.7            70.5          31.9              34.2
get(rand)            58.6*               68.5           162.9          92.4              75.6

string keys
operation          zbtree    tidwall/btree/v2    google/btree    rust/btree    frozenca/btree
insert(seq)          19.8*               36.6           115.9         137.7             134.3
insert(rand)        161.7*              234.0           325.6         253.3             288.4
get(seq)             47.7*               74.5           121.7          89.0             146.0
get(rand)           153.0*              212.9           301.8         348.3             301.8
```

### Why zbtree is fast

#### Data-oriented node layout

The node layout is built around what a lookup actually reads: keys, in order,
from as few cache lines as possible.

- **Keys and values in separate arrays.**
- **Leaves carry no branch data.** Leaves are the vast majority of nodes, and a
  leaf is only keys, values, a length, a reference count, and a null branch
  pointer.
- **One allocation per internal node.** An internal node and its branch data
  (children, counts, prefixes) are allocated together as one block, so they sit
  next to each other in memory and cost one allocator call.
- **Nodes sized for the allocator.** Power-of-two allocators round a node up to
  the next size class in Zig. Node capacity is tuned so a node fills its slot instead
  of wasting nearly half of it: 59 `i32` keys fit 256 bytes and 61 `u64` keys
  fit 512 bytes. More useful keys per cache line means fewer cache misses.
- **Cache-line aligned keys.**
- **Wide nodes.** Nodes hold up to 63 items, so a tree of 1M items is only
  about 4 levels deep, and most of a lookup happens in cache-friendly scans of
  one node.

#### Search

- **SIMD node search.** For integer keys, lookups compare a chunk of up to 16
  keys at once instead of one key at a time.
- **String prefixes.** Internal nodes keep the first 8 bytes of each string key
  as a number, stored inline in the branch. Most routing decisions are then one
  integer compare instead of a string compare.

#### Compile-time specialization with `comptime`

Decisions other libraries make at runtime, or pay for in every node, are
made once by the compiler:

- **Search strategy per key type and CPU.** SIMD, linear, binary, or prefix
  search is chosen at compile time, along with the SIMD chunk width for the
  target.
- **Inlined comparisons.** The built-in order and any custom `order.compare`
  are compile-time known functions, so they are inlined into the search loop.
- **Node capacity computed from the real types.** The compiler measures
  `@sizeOf` the node for each `K` and `V` and picks the item count that fills
  an allocator slot the best.
- **Unused features cost nothing.** The string prefix array is a zero-size
  `void` field for non-string keys.

#### Less work per operation

- **One walk per insert.** Inserts split full nodes on the way down and update
  the subtree counts during the same walk, instead of a second pass up the tree.
- **No recursion and no heap use for paths.**
- **Copy-on-write costs nothing until you copy.** Writes to a tree that was
  never copied skip the shared-node checks behind one predictable branch.
- **No garbage collector.** Unlike the two Go implementations, nodes are freed
  explicitly through the allocator you pass in, so there is no GC work during
  the benchmark.

## Acknowledgements

zbtree is heavily inspired by Josh Baker's [tidwall/btree](https://github.com/tidwall/btree)
for Go. Its API, design, and benchmarks follow [tidwall/btree](https://github.com/tidwall/btree)
and [tidwall/btree-bench](https://github.com/tidwall/btree-bench).

## License

Licensed under the [Apache License, Version 2.0](LICENSE), except for the
benchmark harnesses adapted from [tidwall/btree-bench](https://github.com/tidwall/btree-bench):
`benchmark/google_btree/main.go`, `benchmark/reference_btree/main.go`,
`benchmark/rust_btree/src/main.rs`, and `benchmark/frozenca_btree/bench.cpp`.
Each of those files credits its source.

`src/btree.zig` is derived from [tidwall/btype](https://github.com/tidwall/btype)
and also carries its MIT license notice.

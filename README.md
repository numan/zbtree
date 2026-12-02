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
insert(seq)                 9.4         15.4   Zig 1.63x faster           11.2
pushBack(seq)               6.3         16.0   Zig 2.55x faster            7.1
pushFront(seq)             19.7         29.7   Zig 1.51x faster           20.1
insert(rand)               65.8         68.2   tie (3.6%)                 64.5
get(seq)                   11.3         30.9   Zig 2.73x faster           11.4
get(rand)                  50.7         59.4   Zig 1.17x faster           47.3
getMut(rand)               52.2         62.6   Zig 1.20x faster           50.0
set(existing)              53.5         60.9   Zig 1.14x faster           50.9
replace                    52.5         61.6   Zig 1.17x faster           50.3
seek                       52.9         70.5   Zig 1.33x faster           49.8
seekNext                   52.3         77.4   Zig 1.48x faster           49.3
seekPrev                   52.7         76.7   Zig 1.46x faster           49.0
indexOf                    75.2         76.2   tie (1.3%)                 72.1
getAt                      46.7         59.0   Zig 1.26x faster           42.2
getAtMut                   49.0         59.6   Zig 1.22x faster           44.9
ascentMut                   0.9          2.0   Zig 2.33x faster            0.9
descentMut                  1.0          2.0   Zig 2.04x faster            1.0
delete(rand)               67.5         73.5   tie (8.8%)                 64.6
deleteAt(front)            26.2         23.0   Go  1.14x faster           28.4
popFront                   26.2         21.9   Go  1.20x faster           27.5
popBack                    13.4         13.1   tie (1.7%)                 13.4
deleteRangeAt(ret)          0.9          2.7   Zig 2.81x faster            1.0
deleteRange(ret)            1.0          3.1   Zig 3.25x faster            1.0
release                     1.9          3.2   Zig 1.66x faster            1.9
copy                        3.7          6.9   Zig 1.86x faster            3.7

uint64 keys
operation             Zig ns/op     Go ns/op   result                Zig arena
insert(seq)                 9.7         16.9   Zig 1.74x faster           11.5
pushBack(seq)               6.6         17.3   Zig 2.64x faster            7.5
pushFront(seq)             21.2         33.3   Zig 1.57x faster           22.3
insert(rand)               61.8         66.4   tie (7.2%)                 62.5
get(seq)                   19.5         30.1   Zig 1.54x faster           19.7
get(rand)                  49.4         59.4   Zig 1.20x faster           49.1
getMut(rand)               51.9         61.0   Zig 1.17x faster           50.5
set(existing)              54.1         58.5   tie (8.1%)                 53.2
replace                    51.3         59.5   Zig 1.16x faster           50.7
seek                       52.6         66.6   Zig 1.26x faster           51.9
seekNext                   52.8         73.5   Zig 1.39x faster           52.2
seekPrev                   52.4         73.9   Zig 1.41x faster           51.7
indexOf                    71.9         76.9   tie (6.8%)                 71.2
getAt                      49.1         57.6   Zig 1.17x faster           46.7
getAtMut                   48.8         57.4   Zig 1.18x faster           45.4
ascentMut                   0.9          2.0   Zig 2.29x faster            0.9
descentMut                  0.9          1.9   Zig 2.28x faster            0.9
delete(rand)               68.5         75.2   tie (9.7%)                 67.9
deleteAt(front)            26.6         28.0   tie (5.0%)                 27.6
popFront                   25.9         26.2   tie (1.3%)                 27.6
popBack                    13.4         15.8   Zig 1.18x faster           13.3
deleteRangeAt(ret)          1.0          6.4   Zig 6.29x faster            1.0
deleteRange(ret)            1.1          6.4   Zig 5.74x faster            0.9
release                     1.9          4.0   Zig 2.06x faster            1.9
copy                        3.7          7.3   Zig 1.97x faster            3.7

string keys
operation             Zig ns/op     Go ns/op   result                Zig arena
insert(seq)                20.2         38.5   Zig 1.90x faster           22.6
pushBack(seq)              10.7         27.1   Zig 2.53x faster           13.1
pushFront(seq)             28.9         43.1   Zig 1.49x faster           31.4
insert(rand)              138.7        164.2   Zig 1.18x faster          136.8
get(seq)                   47.9         65.3   Zig 1.36x faster           48.0
get(rand)                 103.7        134.6   Zig 1.30x faster          101.4
getMut(rand)              104.6        143.1   Zig 1.37x faster          101.4
set(existing)             111.9        145.9   Zig 1.30x faster          107.6
replace                   103.8        145.9   Zig 1.41x faster          101.5
seek                      106.8        266.3   Zig 2.49x faster          103.6
seekNext                  104.3        285.1   Zig 2.73x faster          101.5
seekPrev                  102.0        282.6   Zig 2.77x faster          102.0
indexOf                   128.0        263.5   Zig 2.06x faster          126.5
getAt                      62.5         71.7   Zig 1.15x faster           56.3
getAtMut                   61.2         70.7   Zig 1.15x faster           54.8
ascentMut                   2.4          4.5   Zig 1.88x faster            2.4
descentMut                  2.7          4.8   Zig 1.77x faster            2.5
delete(rand)              130.0        156.1   Zig 1.20x faster          127.7
deleteAt(front)            35.3         35.3   tie (0.0%)                 36.4
popFront                   36.2         36.9   tie (1.9%)                 36.2
popBack                    16.6         19.9   Zig 1.20x faster           16.3
deleteRangeAt(ret)          3.6          8.1   Zig 2.25x faster            3.2
deleteRange(ret)            3.5          9.5   Zig 2.72x faster            3.3
release                     1.9          4.9   Zig 2.55x faster            1.9
copy                        3.7          7.0   Zig 1.90x faster            3.7

Summary (Zig vs Go; ties within 10%)
                 Zig faster   tie   Go faster
int32                    19     4           2
uint64                   19     6           0
string                   23     2           0
all                      61    12           2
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
insert(seq)        1,000,000 ops in   0.009 secs     8.9 ns/op   112,637,448 op/sec
insert(rand)       1,000,000 ops in   0.071 secs    71.1 ns/op    14,073,563 op/sec
get(seq)           1,000,000 ops in   0.012 secs    12.3 ns/op    81,273,556 op/sec
get(rand)          1,000,000 ops in   0.056 secs    55.9 ns/op    17,892,995 op/sec

tidwall/btree/v2
insert(seq)        1,000,000 ops in   0.012 secs    12.4 ns/op    80,727,353 op/sec
insert(rand)       1,000,000 ops in   0.071 secs    71.5 ns/op    13,987,138 op/sec
get(seq)           1,000,000 ops in   0.035 secs    35.1 ns/op    28,488,777 op/sec
get(rand)          1,000,000 ops in   0.070 secs    69.7 ns/op    14,356,763 op/sec

google/btree
insert(seq)        1,000,000 ops in   0.056 secs    56.0 ns/op    17,869,441 op/sec
insert(rand)       1,000,000 ops in   0.156 secs   156.3 ns/op     6,399,988 op/sec
get(seq)           1,000,000 ops in   0.071 secs    71.3 ns/op    14,026,753 op/sec
get(rand)          1,000,000 ops in   0.155 secs   155.3 ns/op     6,440,572 op/sec

rust/btree
insert(seq)        1,000,000 ops in   0.042 secs    41.8 ns/op    23,912,337 op/sec
insert(rand)       1,000,000 ops in   0.091 secs    91.4 ns/op    10,940,724 op/sec
get(seq)           1,000,000 ops in   0.032 secs    32.0 ns/op    31,291,273 op/sec
get(rand)          1,000,000 ops in   0.088 secs    88.1 ns/op    11,355,850 op/sec

frozenca/btree
insert(seq)        1,000,000 ops in   0.069 secs    69.3 ns/op    14,435,664 op/sec
insert(rand)       1,000,000 ops in   0.079 secs    78.6 ns/op    12,716,040 op/sec
get(seq)           1,000,000 ops in   0.034 secs    34.1 ns/op    29,335,119 op/sec
get(rand)          1,000,000 ops in   0.070 secs    70.4 ns/op    14,195,992 op/sec

### uint64 keys

zbtree
insert(seq)        1,000,000 ops in   0.009 secs     9.0 ns/op   110,912,393 op/sec
insert(rand)       1,000,000 ops in   0.067 secs    67.3 ns/op    14,867,244 op/sec
get(seq)           1,000,000 ops in   0.022 secs    22.3 ns/op    44,847,240 op/sec
get(rand)          1,000,000 ops in   0.058 secs    58.5 ns/op    17,101,922 op/sec

tidwall/btree/v2
insert(seq)        1,000,000 ops in   0.013 secs    13.4 ns/op    74,568,896 op/sec
insert(rand)       1,000,000 ops in   0.078 secs    77.9 ns/op    12,845,091 op/sec
get(seq)           1,000,000 ops in   0.035 secs    35.2 ns/op    28,405,929 op/sec
get(rand)          1,000,000 ops in   0.078 secs    78.4 ns/op    12,749,694 op/sec

google/btree
insert(seq)        1,000,000 ops in   0.056 secs    56.0 ns/op    17,872,502 op/sec
insert(rand)       1,000,000 ops in   0.165 secs   165.5 ns/op     6,043,662 op/sec
get(seq)           1,000,000 ops in   0.071 secs    71.1 ns/op    14,068,531 op/sec
get(rand)          1,000,000 ops in   0.164 secs   163.8 ns/op     6,104,697 op/sec

rust/btree
insert(seq)        1,000,000 ops in   0.042 secs    42.4 ns/op    23,573,067 op/sec
insert(rand)       1,000,000 ops in   0.092 secs    92.4 ns/op    10,822,608 op/sec
get(seq)           1,000,000 ops in   0.032 secs    31.9 ns/op    31,345,628 op/sec
get(rand)          1,000,000 ops in   0.092 secs    92.3 ns/op    10,837,450 op/sec

frozenca/btree
insert(seq)        1,000,000 ops in   0.072 secs    72.3 ns/op    13,830,190 op/sec
insert(rand)       1,000,000 ops in   0.086 secs    86.1 ns/op    11,616,571 op/sec
get(seq)           1,000,000 ops in   0.034 secs    34.4 ns/op    29,089,498 op/sec
get(rand)          1,000,000 ops in   0.076 secs    76.0 ns/op    13,161,004 op/sec

### string keys

zbtree
insert(seq)        1,000,000 ops in   0.020 secs    20.5 ns/op    48,807,072 op/sec
insert(rand)       1,000,000 ops in   0.179 secs   179.1 ns/op     5,582,787 op/sec
get(seq)           1,000,000 ops in   0.059 secs    59.4 ns/op    16,825,869 op/sec
get(rand)          1,000,000 ops in   0.167 secs   166.6 ns/op     6,004,004 op/sec

tidwall/btree/v2
insert(seq)        1,000,000 ops in   0.038 secs    37.9 ns/op    26,383,396 op/sec
insert(rand)       1,000,000 ops in   0.254 secs   253.9 ns/op     3,938,696 op/sec
get(seq)           1,000,000 ops in   0.075 secs    75.4 ns/op    13,260,760 op/sec
get(rand)          1,000,000 ops in   0.219 secs   219.1 ns/op     4,563,727 op/sec

google/btree
insert(seq)        1,000,000 ops in   0.116 secs   115.7 ns/op     8,645,470 op/sec
insert(rand)       1,000,000 ops in   0.319 secs   318.8 ns/op     3,136,678 op/sec
get(seq)           1,000,000 ops in   0.121 secs   121.5 ns/op     8,232,129 op/sec
get(rand)          1,000,000 ops in   0.301 secs   301.4 ns/op     3,317,753 op/sec

rust/btree
insert(seq)        1,000,000 ops in   0.138 secs   137.7 ns/op     7,261,601 op/sec
insert(rand)       1,000,000 ops in   0.254 secs   253.8 ns/op     3,940,385 op/sec
get(seq)           1,000,000 ops in   0.088 secs    88.1 ns/op    11,347,136 op/sec
get(rand)          1,000,000 ops in   0.349 secs   349.0 ns/op     2,865,577 op/sec

frozenca/btree
insert(seq)        1,000,000 ops in   0.134 secs   134.3 ns/op     7,445,702 op/sec
insert(rand)       1,000,000 ops in   0.289 secs   289.4 ns/op     3,455,992 op/sec
get(seq)           1,000,000 ops in   0.146 secs   145.7 ns/op     6,863,021 op/sec
get(rand)          1,000,000 ops in   0.300 secs   299.6 ns/op     3,338,234 op/sec

### ns/op by implementation (lower is better, * marks the fastest)

int32 keys
operation          zbtree    tidwall/btree/v2    google/btree    rust/btree    frozenca/btree
insert(seq)           8.9*               12.4            56.0          41.8              69.3
insert(rand)         71.1*               71.5           156.3          91.4              78.6
get(seq)             12.3*               35.1            71.3          32.0              34.1
get(rand)            55.9*               69.7           155.3          88.1              70.4

uint64 keys
operation          zbtree    tidwall/btree/v2    google/btree    rust/btree    frozenca/btree
insert(seq)           9.0*               13.4            56.0          42.4              72.3
insert(rand)         67.3*               77.9           165.5          92.4              86.1
get(seq)             22.3*               35.2            71.1          31.9              34.4
get(rand)            58.5*               78.4           163.8          92.3              76.0

string keys
operation          zbtree    tidwall/btree/v2    google/btree    rust/btree    frozenca/btree
insert(seq)          20.5*               37.9           115.7         137.7             134.3
insert(rand)        179.1*              253.9           318.8         253.8             289.4
get(seq)             59.4*               75.4           121.5          88.1             145.7
get(rand)           166.6*              219.1           301.4         349.0             299.6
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

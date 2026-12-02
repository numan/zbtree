const std = @import("std");
const testing = std.testing;

pub fn BtreeNodeTypes(
    comptime K: type,
    comptime V: type,
    comptime use_prefix: bool,
    comptime max_node_items: ?u8,
) type {
    return struct {
        /// Maximum number of key/value items stored directly in one node.
        pub const max_items: usize = if (max_node_items != null) max_node_items.? else 63;
        /// Maximum number of child pointers in an internal node.
        pub const fanout: usize = max_items + 1;

        // A node stores sorted key/value items. If `branch` is null it is a
        // leaf; otherwise `branch` stores the child pointers between items.
        pub const Node = struct {
            const NodeSelf = @This();

            keys: [max_items]K align(64) = undefined,
            values: [max_items]V = undefined,
            len: u8 = 0,
            branch: ?*Branch = null,
            // This is used to do thread-safe, copy on write operations
            // Can be ignored, for the purposes of this blog post.
            rc: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

            pub fn init() NodeSelf {
                return .{};
            }

            pub fn isLeaf(node: *const Node) bool {
                return node.branch == null;
            }
        };

        // Extra data for internal nodes. `children[i]` contains items that sort
        // before `keys[i]`, and `children[len]` contains items after the last
        // key. `counts[i]` is the total number of items in `children[i]`.
        pub const Branch = struct {
            const BranchSelf = @This();

            children: [fanout]?*Node = @splat(null),
            counts: [fanout]usize = @splat(0),
            prefixes: if (use_prefix) [max_items]u64 else void = if (use_prefix) @splat(0) else {},

            pub fn init() BranchSelf {
                return .{};
            }
        };

        pub const SearchResult = enum {
            found,
            not_found,
        };

        inline fn searchPrimitiveOrderedKeyLinear(node: *const Node, key: K) SearchResult {
            if (node.len == 0) return .not_found;

            const last = node.len - 1;
            if (key > node.keys[last]) return .not_found;
            if (key == node.keys[last]) return .found;

            var i: usize = 0;
            while (key > node.keys[i]) : (i += 1) {}
            return if (key == node.keys[i]) .found else .not_found;
        }
    };
}

test "the size of a node for a u64 key and is 576 bytes" {
    const NodeTypes = BtreeNodeTypes(
        u64,
        void,
        false,
        63,
    );

    try testing.expectEqual(576, @sizeOf(NodeTypes.Node));
}

// Insert benchmark: builds a tree of `bench_keys` u64 keys in sequential and
// random order, with nodes of 63 and 61 items.
//
//   zig run -O ReleaseSafe --dep zbtree -Mroot=src/blog/size-does-matter.zig -Mzbtree=src/root.zig

const zbtree = @import("zbtree");

const bench_keys = 10_000_000;
const warmup_runs = 1;
const timed_runs = 7;

const InsertOrder = enum { seq, rand };

fn BenchTree(comptime items: usize) type {
    return zbtree.btree.Tree(u64, void, .{ .search_mode = .linear, .max_node_items = items });
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.smp_allocator;
    const keys = try gpa.alloc(u64, bench_keys);
    defer gpa.free(keys);

    std.debug.print("{d} keys, zbtree with linear search, std.heap.smp_allocator, median of {d} runs\n", .{
        bench_keys, timed_runs,
    });
    inline for (.{ InsertOrder.seq, InsertOrder.rand }) |order| {
        for (keys, 0..) |*k, i| k.* = i;
        if (order == .rand) {
            var prng = std.Random.DefaultPrng.init(0x5eed);
            prng.random().shuffle(u64, keys);
        }
        std.debug.print("\n{s} inserts\n", .{@tagName(order)});
        const memory_63 = try benchInserts(63, keys, init.io);
        const memory_61 = try benchInserts(61, keys, init.io);
        const saved = memory_63 - memory_61;
        std.debug.print("  61 items per node use {d:.1} MiB less memory ({d:.1}% less)\n", .{
            toMiB(saved), @as(f64, @floatFromInt(saved)) * 100 / @as(f64, @floatFromInt(memory_63)),
        });
    }
}

fn toMiB(bytes: usize) f64 {
    return @as(f64, @floatFromInt(bytes)) / (1024 * 1024);
}

/// Prints the insert time and returns the bytes of memory the tree's nodes use.
fn benchInserts(comptime items: usize, keys: []const u64, io: std.Io) !usize {
    const Tree = BenchTree(items);
    const gpa = std.heap.smp_allocator;

    var samples: [timed_runs]u64 = undefined;
    var memory: usize = 0;
    for (0..warmup_runs + timed_runs) |run| {
        var tree: Tree = .init();
        defer tree.deinit(gpa);

        const start = std.Io.Clock.awake.now(io).nanoseconds;
        for (keys) |k| {
            if (!try tree.insert(gpa, k, {})) return error.DuplicateKey;
        }
        const end = std.Io.Clock.awake.now(io).nanoseconds;

        if (tree.len != keys.len) return error.WrongLength;
        if (run >= warmup_runs) samples[run - warmup_runs] = @intCast(end - start);
        memory = treeMemory(Tree, tree.root.?);
    }

    std.sort.pdq(u64, &samples, {}, std.sort.asc(u64));
    const median: f64 = @floatFromInt(samples[timed_runs / 2]);
    std.debug.print("  {d} items per node: {d:>6.1} ns/insert, {d:>6.1} MiB of nodes\n", .{
        Tree.max_items, median / @as(f64, @floatFromInt(keys.len)), toMiB(memory),
    });
    return memory;
}

/// Bytes smp_allocator hands out for the tree's nodes. Each allocation takes
/// its size rounded up to a power of two. An internal node and its branch
/// are one allocation in the real tree.
fn treeMemory(comptime Tree: type, node: *const Tree.Node) usize {
    const branch = node.branch orelse return slotSize(Tree.Node);
    var bytes = slotSize(Tree.InternalNode);
    for (branch.children[0 .. node.len + 1]) |child| bytes += treeMemory(Tree, child.?);
    return bytes;
}

fn slotSize(comptime S: type) usize {
    return std.math.ceilPowerOfTwoAssert(usize, @sizeOf(S));
}

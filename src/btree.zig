// Copyright 2026 Numan (numan856@gmail.com)
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Derived from tidwall/btype (https://github.com/tidwall/btype), which is
// distributed under the following license:
//
// Copyright (c) 2026 Joshua J Baker
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

const std = @import("std");
const builtin = @import("builtin");
const mem = std.mem;
const node_storage = @import("node_storage.zig");
const testing = std.testing;

pub const SearchMode = enum {
    linear,
    auto,
};

pub const DeleteRangeOptions = struct {
    min_exclusive: bool = false,
    max_inclusive: bool = false,
};

/// How a tree orders its keys.
pub fn Order(comptime K: type) type {
    return struct {
        compare: fn (K, K) std.math.Order,
        /// A number made from each key that internal nodes route by, so that
        /// most comparisons there are one integer compare. Null routes by
        /// `compare` alone.
        ///
        /// It must never put two keys in the opposite order from `compare`:
        /// when `prefix(a) < prefix(b)`, `a` must sort before `b`. For
        /// example, the first 8 bytes lowercased for a case-insensitive
        /// order, or `~bytePrefix(key)` for a descending one.
        prefix: ?fn (K) u64 = null,
    };
}

/// The first 8 bytes of `key`, zero-padded, as a big-endian number. The
/// built-in order of string keys routes by it.
pub fn bytePrefix(key: []const u8) u64 {
    var bytes: [8]u8 = @splat(0);
    const n = @min(bytes.len, key.len);
    @memcpy(bytes[0..n], key[0..n]);
    return mem.readInt(u64, &bytes, .big);
}

/// Whether keys of type `K` have a built-in order, used when a tree's config
/// leaves `order` null.
pub fn orderedKeySupported(comptime K: type) bool {
    if (K == []const u8) return true;
    return switch (@typeInfo(K)) {
        .int, .comptime_int, .float, .comptime_float, .bool, .@"enum" => true,
        else => false,
    };
}

pub fn TreeConfig(comptime K: type, comptime V: type) type {
    return struct {
        /// Orders keys with a custom order, for example case-insensitive
        /// strings. Null uses the built-in order of the key type: numbers,
        /// bools, enums by their tags, and strings by their bytes.
        order: ?Order(K) = null,
        /// Orders items with equal keys by their values, so that the tree
        /// keeps one item per key and value. Null keeps one item per key,
        /// which also enables the key-only methods such as `getKey`.
        value_order: ?fn (V, V) std.math.Order = null,

        search_mode: SearchMode = .auto,

        /// How many items a node holds: an odd number from 3 to 255.
        /// Should be `null` in most cases.
        /// Mainly useful for tests.
        max_node_items: ?usize = null,

        copy_value: ?*const fn (mem.Allocator, V) anyerror!V = null,
        release_value: ?*const fn (mem.Allocator, V) void = null,
    };
}

/// Creates a B-tree type for the given key/value types.
///
/// Items are ordered by key: by `config.order` or, when it is null, by the
/// built-in order of the key type. `config.value_order` then orders items
/// with equal keys.
pub fn Tree(
    comptime K: type,
    comptime V: type,
    comptime config: TreeConfig(K, V),
) type {
    comptime {
        if (config.order == null and !orderedKeySupported(K)) {
            @compileError("key type " ++ @typeName(K) ++ " has no built-in order; set config.order");
        }
        if (config.max_node_items) |items| {
            if (items < 3 or items > std.math.maxInt(u8) or items % 2 == 0) {
                @compileError("config.max_node_items must be an odd number from 3 to 255");
            }
        }
        if (@sizeOf(K) == 0) {
            @compileError("key can not be zero sized");
        }
    }
    return struct {
        const Self = @This();

        /// Whether items are ordered by key alone, so that the key-only
        /// methods apply.
        const key_only = config.value_order == null;
        /// Whether keys are in the built-in order of the key type, which the
        /// fast searches rely on.
        const builtin_order = config.order == null;
        /// What internal nodes route keys by, if anything.
        const key_prefix: ?fn (K) u64 = if (config.order) |order|
            order.prefix
        else if (K == []const u8)
            bytePrefix
        else
            null;
        const use_prefix = key_prefix != null;
        /// The value a search compares against: nothing when items are
        /// ordered by key alone.
        const SearchValue = if (key_only) void else V;

        const storage = node_storage.NodeStorage(K, V, use_prefix, config.max_node_items);

        pub const fanout = storage.fanout;
        pub const max_items = storage.max_items;
        pub const min_items = storage.min_items;
        pub const max_height = storage.max_height;

        pub const Node = storage.Node;
        pub const Branch = storage.Branch;
        pub const InternalNode = storage.InternalNode;

        /// Used to define a the path ta get from root to leaf.
        /// `child` is the index of the child the walk entered.
        pub const PathEntry = struct {
            node: *Node,
            child: usize,
        };

        pub const Path = struct {
            entries: [max_height]PathEntry,
            len: usize,

            pub fn init() Path {
                return .{ .entries = undefined, .len = 0 };
            }

            pub fn push(path: *Path, node: *Node, child: usize) void {
                std.debug.assert(path.len < max_height);
                path.entries[path.len] = .{ .node = node, .child = child };
                path.len += 1;
            }

            pub fn slice(path: *const Path) []const PathEntry {
                return path.entries[0..path.len];
            }

            pub fn incrementCounts(path: *const Path) void {
                for (path.slice()) |entry| entry.node.branch.?.counts[entry.child] += 1;
            }

            pub fn decrementCounts(path: *const Path) void {
                for (path.slice()) |entry| entry.node.branch.?.counts[entry.child] -= 1;
            }
        };

        // Result of searching inside one node. `index` is either the matching
        // item index or the insertion/child-descent position.
        const SearchResult = struct {
            index: usize,
            found: bool,

            fn init(index: usize, found: bool) SearchResult {
                return .{ .index = index, .found = found };
            }
        };

        // Returned when a full node is split. The middle item moves up into the
        // parent, and `right` is the newly allocated right-hand sibling.
        const Split = struct {
            right: *Node,
            key: K,
            value: V,

            fn init(right: *Node, key: K, value: V) Split {
                return .{ .right = right, .key = key, .value = value };
            }
        };

        /// A key/value pair returned by ordered lookup and indexed access.
        const Bound = struct {
            key: K,
            value: V,

            fn init(key: K, value: V) @This() {
                return .{ .key = key, .value = value };
            }
        };

        pub const RankResult = struct {
            index: usize,
            found: bool,

            fn init(index: usize, found: bool) RankResult {
                return .{ .index = index, .found = found };
            }
        };

        pub const Entry = struct {
            key: K,
            value: V,

            fn init(key: K, value: V) @This() {
                return .{ .key = key, .value = value };
            }
        };

        pub const EntryMut = struct {
            key: K,
            value: *V,

            fn init(key: K, value: *V) @This() {
                return .{ .key = key, .value = value };
            }
        };

        /// Owned result returned by range deletion operations.
        ///
        /// Returned entries are stored lazily as detached tree chunks plus small
        /// boundary item slices. Iterate with `ascent`; call `deinit` to release
        /// removed values and detached nodes.
        pub const DeleteRangeResult = struct {
            removed_count: usize,
            chunks: []Chunk,
            chunk_count: usize,

            const Chunk = struct {
                node: ?*Node = null,
                items: []Entry = &.{},
            };

            pub fn len(result: @This()) usize {
                return result.removed_count;
            }

            pub fn ascent(
                result: @This(),
                comptime CtxType: type,
                context: CtxType,
                comptime yield: fn (CtxType, K, V) anyerror!void,
            ) !void {
                for (result.chunks[0..result.chunk_count]) |chunk| {
                    if (chunk.node) |node| try walkAsc(null, node, 0, context, Emitter(CtxType, yield).emit);
                    for (chunk.items) |item| try yield(context, item.key, item.value);
                }
            }

            pub fn deinit(result: @This(), gpa: mem.Allocator) void {
                var owner = Self{};
                for (result.chunks[0..result.chunk_count]) |chunk| {
                    if (chunk.node) |node| owner.releaseNode(gpa, node);
                    for (chunk.items) |item| releaseValue(gpa, item.value);
                    if (chunk.items.len != 0) gpa.free(chunk.items);
                }
                gpa.free(result.chunks);
            }
        };

        /// Optional predicate used by conditional edge-pop operations.
        const PopCond = ?*const fn (K, V) bool;

        const Slot = struct {
            node: *Node,
            index: usize,

            fn init(node: *Node, index: usize) Slot {
                assertUnique(node);
                return .{ .node = node, .index = index };
            }
        };

        root: ?*Node = null,
        len: usize = 0,
        copied: bool = false,

        fn releaseValue(gpa: mem.Allocator, value: V) void {
            if (config.release_value) |release| release(gpa, value);
        }

        fn copyValue(gpa: mem.Allocator, value: V) !V {
            if (config.copy_value) |copyFn| return try copyFn(gpa, value);
            return value;
        }

        fn orderedKeyCompare(a: K, b: K) std.math.Order {
            if (comptime config.order) |order| return order.compare(a, b);
            if (comptime K == []const u8) {
                return mem.order(u8, a, b);
            }

            return switch (@typeInfo(K)) {
                .bool => if (a == b) .eq else if (!a and b) .lt else .gt,
                .@"enum" => blk: {
                    const a_ = @backingInt(a);
                    const b_ = @backingInt(b);
                    break :blk if (a_ == b_) .eq else if (a_ < b_) .lt else .gt;
                },
                else => if (a < b) .lt else if (a > b) .gt else .eq,
            };
        }

        fn requireOrderedKeyMode() void {
            if (comptime !key_only) {
                @compileError("this method orders by key alone, so it needs TreeConfig.value_order to be null");
            }
        }

        fn keyCompare(a_key: K, a_value: V, b_key: K, b_value: V) std.math.Order {
            const by_key = orderedKeyCompare(a_key, b_key);
            if (comptime config.value_order) |value_order| {
                if (by_key == .eq) return value_order(a_value, b_value);
            }
            return by_key;
        }

        fn useBinarySearch() bool {
            return switch (config.search_mode) {
                .linear => false,
                .auto => K == []const u8 or @sizeOf(K) > @sizeOf(usize) * 2,
            };
        }

        fn useSimdReadSearch() bool {
            if (comptime !usePrimitiveOrderedKeyFastSearch()) return false;
            const native_lanes = std.simd.suggestVectorLength(K) orelse return false;
            if (config.search_mode != .auto) return false;
            return switch (@sizeOf(K)) {
                1...4 => native_lanes >= 4,
                8 => builtin.cpu.arch.isX86() and std.Target.x86.featureSetHas(builtin.cpu.features, .avx512f),
                else => false,
            };
        }

        // The fast searches compare keys with `<` and `==`.
        fn usePrimitiveOrderedKeyFastSearch() bool {
            if (!key_only or !builtin_order or K == []const u8) return false;
            return switch (@typeInfo(K)) {
                .int, .comptime_int, .float, .comptime_float => true,
                else => false,
            };
        }

        pub fn setPrefix(node: *Node, index: usize) void {
            if (use_prefix) {
                if (node.branch) |branch| branch.prefixes[index] = keyPrefix(node.keys[index]);
            }
        }

        /// Returns an empty tree. The allocator is passed to operations that
        /// allocate or free nodes instead of being stored in the tree itself.
        pub fn init() Self {
            return .{};
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.len == 0;
        }

        pub fn insertFirstItem(self: *Self, gpa: mem.Allocator, key: K, value: V) !void {
            std.debug.assert(self.root == null);
            self.root = try self.newNode(gpa, true);
            insertItemAt(self.root.?, 0, key, value);
            self.len = 1;
        }

        // Allocates one node. Internal nodes colocate Branch data in the same
        // allocation as the Node.
        pub fn newNode(self: *Self, gpa: mem.Allocator, leaf: bool) !*Node {
            _ = self;

            if (leaf) {
                const node = try gpa.create(Node);
                node.* = Node.init();
                return node;
            }

            const internal = try gpa.create(InternalNode);
            internal.* = .{ .node = Node.init(), .branch = Branch.init() };
            internal.node.branch = &internal.branch;
            return &internal.node;
        }

        // Frees a node and every descendant that no other tree still shares,
        // including their values and branch data.
        fn destroyNode(self: *Self, gpa: mem.Allocator, root: *Node) void {
            _ = self;
            const Frame = struct { node: *Node, next_child: usize };
            var stack: [max_height]Frame = undefined;
            releaseValues(gpa, root);
            stack[0] = .{ .node = root, .next_child = 0 };
            var depth: usize = 1;

            while (depth > 0) {
                const top = &stack[depth - 1];
                const node = top.node;
                if (node.branch) |branch| {
                    if (top.next_child <= node.len) {
                        const child = branch.children[top.next_child];
                        top.next_child += 1;
                        // Children may be null (collapseRootIfNeeded detaches
                        // children[0] first) or still shared with a copy.
                        const c = child orelse continue;
                        if (dropSharedRef(c)) continue;
                        std.debug.assert(depth < max_height);
                        releaseValues(gpa, c);
                        stack[depth] = .{ .node = c, .next_child = 0 };
                        depth += 1;
                        continue;
                    }
                    const internal: *InternalNode = @fieldParentPtr("node", node);
                    gpa.destroy(internal);
                } else {
                    gpa.destroy(node);
                }
                depth -= 1;
            }
        }

        // Nodes shared with a copy must be cloned before they are written to.
        fn assertUnique(node: *const Node) void {
            std.debug.assert(node.rc.load(.monotonic) == 0);
        }

        // A pointer through which the caller may write a value.
        fn writableValue(node: *Node, index: usize) *V {
            assertUnique(node);
            return &node.values[index];
        }

        fn releaseValues(gpa: mem.Allocator, node: *Node) void {
            for (0..node.len) |i| releaseValue(gpa, node.values[i]);
        }

        // Drops one owner's reference. Returns true when another owner still
        // holds the node, meaning the caller must not free it. When it returns
        // false the count has wrapped around, and the caller must free the
        // node.
        fn dropSharedRef(node: *Node) bool {
            return node.rc.fetchSub(1, .acq_rel) != 0;
        }

        // Splits a full node into left and right halves. The original node keeps
        // the left half; the returned Split contains the promoted middle item
        // and the new right half.
        fn splitNode(self: *Self, gpa: mem.Allocator, node: *Node) !Split {
            assertUnique(node);
            std.debug.assert(node.len == max_items);
            const median: usize = max_items - min_items - 1;
            const right = try self.newNode(gpa, node.isLeaf());

            const middle_key = node.keys[median];
            const middle_value = node.values[median];

            right.len = @intCast(max_items - median - 1);
            const right_items_start = median + 1;
            @memcpy(right.keys[0..right.len], node.keys[right_items_start..max_items]);
            @memcpy(right.values[0..right.len], node.values[right_items_start..max_items]);

            if (node.branch) |left_branch| {
                const right_branch = right.branch.?;
                if (comptime use_prefix) {
                    @memcpy(right_branch.prefixes[0..right.len], left_branch.prefixes[right_items_start..max_items]);
                }
                @memcpy(right_branch.children[0 .. right.len + 1], left_branch.children[right_items_start .. max_items + 1]);
                @memcpy(right_branch.counts[0 .. right.len + 1], left_branch.counts[right_items_start .. max_items + 1]);
                @memset(left_branch.children[right_items_start .. max_items + 1], null);
                @memset(left_branch.counts[right_items_start .. max_items + 1], 0);
            }

            node.len = @intCast(median);
            return Split.init(right, middle_key, middle_value);
        }

        // Splits a full root and creates a new root above it, increasing the
        // tree height by one.
        pub fn splitRoot(self: *Self, gpa: mem.Allocator) !void {
            const old_root = self.root.?;
            const new_root = try self.newNode(gpa, false);
            errdefer self.destroyNode(gpa, new_root);
            const split = try self.splitNode(gpa, old_root);

            new_root.keys[0] = split.key;
            new_root.values[0] = split.value;
            new_root.len = 1;
            setPrefix(new_root, 0);

            const branch = new_root.branch.?;
            branch.children[0] = old_root;
            branch.counts[0] = subtreeCount(old_root);
            branch.children[1] = split.right;
            branch.counts[1] = subtreeCount(split.right);

            self.root = new_root;
        }

        // Finds the first item in `node` that is greater than or equal to the
        // requested key/value pair.
        //TODO: Should we inline this?
        fn searchNode(node: *const Node, key: K, value: V) SearchResult {
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            return searchNodeWithPrefix(node, key, value, prefix);
        }

        inline fn searchNodeWithPrefix(node: *const Node, key: K, value: V, prefix: u64) SearchResult {
            if (comptime key_only) return searchKeyOnlyWithPrefix(node, key, prefix);
            return searchOrderedWithPrefix(node, key, value, prefix);
        }

        inline fn searchKeyOnlyWithPrefix(node: *const Node, key: K, prefix: u64) SearchResult {
            comptime requireOrderedKeyMode();
            if (comptime usePrimitiveOrderedKeyFastSearch() and !useBinarySearch()) return searchPrimitiveOrderedKeyLinear(node, key);
            return searchOrderedWithPrefix(node, key, {}, prefix);
        }

        // The search for every order that has no fast search of its own.
        inline fn searchOrderedWithPrefix(node: *const Node, key: K, value: SearchValue, prefix: u64) SearchResult {
            if (comptime use_prefix) {
                if (!node.isLeaf()) return searchBranchByPrefix(node, key, value, prefix);
            }

            if (comptime useBinarySearch()) return searchNodeBinary(node, key, value);
            return searchNodeLinear(node, key, value);
        }

        inline fn compareItemAt(node: *const Node, index: usize, key: K, value: SearchValue) std.math.Order {
            if (comptime key_only) return orderedKeyCompare(node.keys[index], key);
            return keyCompare(node.keys[index], node.values[index], key, value);
        }

        fn searchBranchByPrefix(node: *const Node, key: K, value: SearchValue, wanted: u64) SearchResult {
            const branch = node.branch.?;
            if (wanted > branch.prefixes[node.len - 1]) return SearchResult.init(node.len, false);

            var i: usize = 0;
            while (i < node.len) : (i += 1) {
                const prefix = branch.prefixes[i];
                if (prefix < wanted) continue;
                if (prefix > wanted) return SearchResult.init(i, false);

                const c = compareItemAt(node, i, key, value);
                if (c == .gt or c == .eq) return SearchResult.init(i, c == .eq);
            }

            return SearchResult.init(i, false);
        }

        fn searchNodeLinear(node: *const Node, key: K, value: SearchValue) SearchResult {
            if (node.len == 0) return SearchResult.init(0, false);

            const last = node.len - 1;
            switch (compareItemAt(node, last, key, value)) {
                .lt => return SearchResult.init(node.len, false),
                .eq => return SearchResult.init(last, true),
                .gt => {},
            }

            var i: usize = 0;
            while (true) : (i += 1) {
                switch (compareItemAt(node, i, key, value)) {
                    .lt => {},
                    .eq => return SearchResult.init(i, true),
                    .gt => return SearchResult.init(i, false),
                }
            }
        }

        fn searchNodeBinary(node: *const Node, key: K, value: SearchValue) SearchResult {
            if (node.len == 0) return SearchResult.init(0, false);

            const last = node.len - 1;
            switch (compareItemAt(node, last, key, value)) {
                .lt => return SearchResult.init(node.len, false),
                .eq => return SearchResult.init(last, true),
                .gt => {},
            }

            // The item at `high` is always greater than the requested one, so
            // the loop ends on an item that isn't equal to it.
            var low: usize = 0;
            var high: usize = last;
            while (low < high) {
                const mid = low + (high - low) / 2;
                switch (compareItemAt(node, mid, key, value)) {
                    .lt => low = mid + 1,
                    .eq => return SearchResult.init(mid, true),
                    .gt => high = mid,
                }
            }

            return SearchResult.init(low, false);
        }

        // Node search for lookups that leave the node's items in place
        inline fn searchKeyOnlyForRead(node: *const Node, key: K, prefix: u64) SearchResult {
            if (comptime useSimdReadSearch()) return searchPrimitiveOrderedKeySimd(node, key);
            return searchKeyOnlyWithPrefix(node, key, prefix);
        }

        const isAppleSilicone = builtin.cpu.arch.isAARCH64() and builtin.os.tag.isDarwin();

        const simd_chunk_bytes = if (isAppleSilicone) 128 else 64;

        const simd_chunk_lanes = @min(16, simd_chunk_bytes / @sizeOf(K), std.math.floorPowerOfTwo(usize, max_items));

        // The scan compares one chunk of keys per step and stops at the first
        // chunk holding a key that is not below the probe. Two costs decide
        // the chunk size:
        //
        // - Each step pays a vector compare, a lane reduction and a branch,
        //   which often mispredicts on random lookups. Wider chunks take
        //   fewer steps, so they pay these costs fewer times per node.
        //
        // So a chunk holds as many keys as fit in one 64-byte line, capped at
        // 16. `Node.keys` is 64-byte aligned, so chunks line up with cache lines.
        //
        // Apple cores use 128-byte chunks because they measured fastest.
        //
        // Measured with get(rand), random keys, 1k to 4M items:
        // - Apple M3 NEON: 16 x i32 and 16 x u64 were the fastest widths at
        //   every tree size. 32 lanes made LLVM emit a slow 32-lane
        //   reduction on NEON.
        // - Zen 2 AVX2 (64-byte lines): 16 x i32 was the fastest width at
        //   every tree size.
        inline fn searchPrimitiveOrderedKeySimd(node: *const Node, key: K) SearchResult {
            if (node.len == 0) return SearchResult.init(0, false);

            const last = node.len - 1;
            if (key > node.keys[last]) return SearchResult.init(node.len, false);
            if (key == node.keys[last]) return SearchResult.init(last, true);

            // The last key is not below `key`, so the scan stops at or before
            // it and never decides on the unused slots past `len`.
            const lanes = simd_chunk_lanes;
            const Chunk = @Vector(lanes, K);
            const needle: Chunk = @splat(key);
            var i: usize = 0;
            while (true) : (i += lanes) {
                // The final chunk ends at the last slot and overlaps keys
                // already found below `key`, whose lanes stay false.
                const start: usize = @min(i, max_items - lanes);
                const chunk: Chunk = node.keys[start..][0..lanes].*;
                if (std.simd.firstTrue(!(needle > chunk))) |lane| {
                    const index = start + lane;
                    return SearchResult.init(index, key == node.keys[index]);
                }
            }
        }

        inline fn searchPrimitiveOrderedKeyLinear(node: *const Node, key: K) SearchResult {
            if (node.len == 0) return SearchResult.init(0, false);

            const last = node.len - 1;
            if (key > node.keys[last]) return SearchResult.init(node.len, false);
            if (key == node.keys[last]) return SearchResult.init(last, true);

            var i: usize = 0;
            while (key > node.keys[i]) : (i += 1) {}
            return SearchResult.init(i, key == node.keys[i]);
        }

        // Inserts one item into a non-full node by shifting later items right.
        pub fn insertItemAt(node: *Node, index: usize, key: K, value: V) void {
            assertUnique(node);
            std.debug.assert(node.len < max_items);
            std.debug.assert(index <= node.len);

            if (index < node.len) {
                if (comptime @sizeOf(K) != 0) @memmove(node.keys[index + 1 .. node.len + 1], node.keys[index..node.len]);
                if (comptime @sizeOf(V) != 0) @memmove(node.values[index + 1 .. node.len + 1], node.values[index..node.len]);
                if (use_prefix) {
                    if (node.branch) |b| @memmove(b.prefixes[index + 1 .. node.len + 1], b.prefixes[index..node.len]);
                }
            }

            node.keys[index] = key;
            node.values[index] = value;
            node.len += 1;
            setPrefix(node, index);
        }

        // Inserts a child pointer into an internal node with a known subtree size.
        fn insertChildWithCountAt(node: *Node, index: usize, child: *Node, count: usize) void {
            assertUnique(node);
            const branch = node.branch.?;
            std.debug.assert(index <= node.len + 1);

            if (index < node.len + 1) {
                @memmove(branch.children[index + 1 .. node.len + 2], branch.children[index .. node.len + 1]);
                @memmove(branch.counts[index + 1 .. node.len + 2], branch.counts[index .. node.len + 1]);
            }

            branch.children[index] = child;
            branch.counts[index] = count;
        }

        // Counts all items reachable from a node. Hot insertion paths maintain
        // counts incrementally.
        fn subtreeCount(node: ?*const Node) usize {
            const n = node orelse return 0;
            var total: usize = n.len;
            if (n.branch) |branch| {
                for (0..n.len + 1) |i| total += branch.counts[i];
            }
            return total;
        }

        // Splits a full child before descending into it. This keeps insertion
        // simple because recursion always enters a non-full node.
        pub fn splitChild(self: *Self, gpa: mem.Allocator, parent: *Node, child_index: usize) !void {
            const branch = parent.branch.?;
            const split = try self.splitNode(gpa, branch.children[child_index].?);

            insertChildWithCountAt(parent, child_index + 1, split.right, subtreeCount(split.right));
            insertItemAt(parent, child_index, split.key, split.value);
            branch.counts[child_index] = subtreeCount(branch.children[child_index]);
        }

        // Inserts into a node that is known not to be full. Returns false when
        // the comparator says an equal item already exists.
        fn insertIntoNonFull(self: *Self, gpa: mem.Allocator, node: *Node, key: K, value: V) !bool {
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            return self.insertIntoNonFullWithPrefix(gpa, node, key, value, prefix);
        }

        fn insertIntoNonFullWithPrefix(
            self: *Self,
            gpa: mem.Allocator,
            root: *Node,
            key: K,
            value: V,
            prefix: u64,
        ) !bool {
            var path: Path = .init();
            var node = root;

            while (true) {
                const found = searchNodeWithPrefix(node, key, value, prefix);
                if (found.found) return false;

                if (node.isLeaf()) {
                    insertItemAt(node, found.index, key, value);
                    path.incrementCounts();
                    return true;
                }

                const branch = node.branch.?;

                var child_index = found.index;
                try self.makeUniqueChild(gpa, node, child_index);
                if (branch.children[child_index].?.len == max_items) {
                    try self.splitChild(gpa, node, child_index);
                    const cmp = keyCompare(node.keys[child_index], node.values[child_index], key, value);
                    switch (cmp) {
                        .eq => return false,
                        .lt => child_index += 1,
                        else => {},
                    }
                }
                path.push(node, child_index);
                node = branch.children[child_index].?;
            }
        }

        fn insertLeftEdgeIntoNonFull(self: *Self, gpa: mem.Allocator, root: *Node, key: K, value: V) !void {
            var path: Path = .init();
            var node = root;

            while (node.branch) |branch| {
                try self.makeUniqueChild(gpa, node, 0);
                if (branch.children[0].?.len == max_items) try self.splitChild(gpa, node, 0);
                path.push(node, 0);
                node = branch.children[0].?;
            }
            insertItemAt(node, 0, key, value);
            path.incrementCounts();
        }

        fn insertRightEdgeIntoNonFull(self: *Self, gpa: mem.Allocator, root: *Node, key: K, value: V) !void {
            var path: Path = .init();
            var node = root;

            while (node.branch) |branch| {
                var child_index = node.len;
                try self.makeUniqueChild(gpa, node, child_index);
                if (branch.children[child_index].?.len == max_items) {
                    try self.splitChild(gpa, node, child_index);
                    child_index += 1;
                }

                path.push(node, child_index);
                node = branch.children[child_index].?;
            }

            insertItemAt(node, node.len, key, value);
            path.incrementCounts();
        }

        fn insertKeyOnlyIntoNonFull(self: *Self, gpa: mem.Allocator, root: *Node, key: K, value: V, prefix: u64) !bool {
            var path: Path = .init();
            var node = root;
            // Counts go up on the way down, which saves a second walk of the
            // path after the insert. A duplicate or a failed split takes them
            // back.
            errdefer path.decrementCounts();

            while (true) {
                if (node.branch == null) {
                    const found = searchLeafForInsert(node, key, prefix);
                    if (found.found) {
                        path.decrementCounts();
                        return false;
                    }
                    insertItemAt(node, found.index, key, value);
                    return true;
                }

                const found = searchKeyOnlyWithPrefix(node, key, prefix);
                if (found.found) {
                    path.decrementCounts();
                    return false;
                }

                // An internal node and its branch are one allocation, so the
                // branch address needs no load of `node.branch`.
                const internal: *InternalNode = @fieldParentPtr("node", node);
                const branch = &internal.branch;
                std.debug.assert(node.branch == branch);

                var child_index = found.index;
                try self.makeUniqueChild(gpa, node, child_index);
                if (branch.children[child_index].?.len == max_items) {
                    try self.splitChild(gpa, node, child_index);
                    const cmp = orderedKeyCompare(node.keys[child_index], key);
                    switch (cmp) {
                        .eq => {
                            path.decrementCounts();
                            return false;
                        },
                        .lt => child_index += 1, // optimistically increment counts along the path
                        else => {},
                    }
                }

                branch.counts[child_index] += 1;
                path.push(node, child_index);
                node = branch.children[child_index].?;
            }
        }

        // Leaf search for inserts. Random inserts of 1M i32 keys measured
        // faster with SIMD search in the leaf.
        inline fn searchLeafForInsert(node: *const Node, key: K, prefix: u64) SearchResult {
            if (comptime @sizeOf(K) <= 4 and useSimdReadSearch()) return searchPrimitiveOrderedKeySimd(node, key);
            return searchKeyOnlyWithPrefix(node, key, prefix);
        }

        pub fn insert(self: *Self, gpa: mem.Allocator, key: K, value: V) !bool {
            try self.makeUniqueRoot(gpa);
            if (self.root == null) {
                self.root = try self.newNode(gpa, true);
                insertItemAt(self.root.?, 0, key, value);
                self.len = 1;
                return true;
            }

            if (self.root.?.len == max_items) try self.splitRoot(gpa);
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            const inserted = try self.insertIntoNonFullWithPrefix(gpa, self.root.?, key, value, prefix);
            if (inserted) self.len += 1;
            return inserted;
        }

        pub fn insertKey(self: *Self, gpa: mem.Allocator, key: K, value: V) !bool {
            requireOrderedKeyMode();
            try self.makeUniqueRoot(gpa);
            if (self.root == null) {
                self.root = try self.newNode(gpa, true);
                insertItemAt(self.root.?, 0, key, value);
                self.len = 1;
                return true;
            }

            if (self.root.?.len == max_items) try self.splitRoot(gpa);
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            const root = self.root.?;
            if (root.isLeaf()) {
                const found = searchKeyOnlyWithPrefix(root, key, prefix);
                if (found.found) return false;
                insertItemAt(root, found.index, key, value);
                self.len += 1;
                return true;
            }

            const inserted = try self.insertKeyOnlyIntoNonFull(gpa, root, key, value, prefix);
            if (inserted) self.len += 1;
            return inserted;
        }

        const SetResult = struct {
            old: ?V,
            inserted: bool,
        };

        // Replaces the value at `index` and keeps the stored key.
        fn replaceValueAt(node: *Node, index: usize, value: V) SetResult {
            assertUnique(node);
            const old = node.values[index];
            node.values[index] = value;
            return .{ .old = old, .inserted = false };
        }

        fn setKeyOnlyIntoNonFull(self: *Self, gpa: mem.Allocator, root: *Node, key: K, value: V, prefix: u64) !SetResult {
            var path: Path = .init();
            var node = root;

            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (found.found) return replaceValueAt(node, found.index, value);

                const branch = node.branch orelse {
                    insertItemAt(node, found.index, key, value);
                    path.incrementCounts();
                    return .{ .old = null, .inserted = true };
                };

                var child_index = found.index;
                try self.makeUniqueChild(gpa, node, child_index);
                if (branch.children[child_index].?.len == max_items) {
                    try self.splitChild(gpa, node, child_index);
                    const cmp = orderedKeyCompare(node.keys[child_index], key);
                    if (cmp == .eq) return replaceValueAt(node, child_index, value);
                    if (cmp == .lt) child_index += 1;
                }

                path.push(node, child_index);
                node = branch.children[child_index].?;
            }
        }

        /// Looks up an item equal to `key`/`value` and returns its stored value.
        /// Returns `null` when no equal item exists.
        pub fn get(self: *const Self, key: K, value: V) ?V {
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            while (true) {
                const found = searchNodeWithPrefix(node, key, value, prefix);
                if (found.found) return node.values[found.index];
                if (node.branch) |branch| node = branch.children[found.index].? else return null;
            }
        }

        pub fn getKey(self: *const Self, key: K) ?V {
            requireOrderedKeyMode();
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (found.found) return node.values[found.index];
                if (node.branch) |branch| node = branch.children[found.index].? else return null;
            }
        }

        /// Looks up an item and returns a mutable pointer to its stored value.
        ///
        /// Copy-on-write paths are cloned before the pointer is returned. The
        /// pointer is valid until the next structural mutation of this tree.
        pub fn getMut(self: *Self, gpa: mem.Allocator, key: K, value: V) !?*V {
            try self.makeUniqueRoot(gpa);
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            while (true) {
                const found = searchNodeWithPrefix(node, key, value, prefix);
                if (found.found) return writableValue(node, found.index);
                if (node.branch) |branch| {
                    try self.makeUniqueChild(gpa, node, found.index);
                    node = branch.children[found.index].?;
                } else return null;
            }
        }

        pub fn getKeyMut(self: *Self, gpa: mem.Allocator, key: K) !?*V {
            try self.makeUniqueRoot(gpa);
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (found.found) return writableValue(node, found.index);
                if (node.branch) |branch| {
                    try self.makeUniqueChild(gpa, node, found.index);
                    node = branch.children[found.index].?;
                } else return null;
            }
        }

        /// Visits every item in ascending sort order.
        ///
        /// The callback receives `(context, key, value)`. Any callback error is
        /// returned to the caller and stops traversal.
        pub fn ascent(
            self: *const Self,
            comptime CtxType: type,
            context: CtxType,
            comptime yield: fn (CtxType, K, V) anyerror!void,
        ) !void {
            if (self.root) |root| try walkAsc(
                null,
                root,
                0,
                context,
                Emitter(CtxType, yield).emit,
            );
        }

        const TraversalFrame = struct { node: *Node, next: usize };

        const TraversalStack = struct {
            frames: [max_height]TraversalFrame,
            len: usize,

            fn init() TraversalStack {
                return .{ .frames = undefined, .len = 0 };
            }

            fn push(stack: *TraversalStack, node: *Node, next: usize) void {
                std.debug.assert(stack.len < max_height);
                stack.frames[stack.len] = .{ .node = node, .next = next };
                stack.len += 1;
            }

            fn top(stack: *TraversalStack) ?*TraversalFrame {
                return if (stack.len == 0) null else &stack.frames[stack.len - 1];
            }

            fn pop(stack: *TraversalStack) void {
                stack.len -= 1;
            }
        };

        // Passed by `*Mut` traversals, which must clone shared children
        // before handing out pointers into them. Read-only traversals pass
        // `null` instead.
        const Cow = struct {
            tree: *Self,
            gpa: mem.Allocator,
        };

        // Returns child `child_index` of `parent`. `cow` is a `Cow` or `null`,
        // and its type is known at compile time: a `Cow` clones a child that
        // is still shared first, and `null` compiles to a plain pointer load.
        fn enterChild(cow: anytype, parent: *Node, child_index: usize) !*Node {
            comptime std.debug.assert(@TypeOf(cow) == Cow or @TypeOf(cow) == @TypeOf(null));
            if (comptime @TypeOf(cow) == Cow) try cow.tree.makeUniqueChild(cow.gpa, parent, child_index);
            return parent.branch.?.children[child_index].?;
        }

        // Adapts the public callback shapes, `(ctx, K, V)` or `(ctx, K, *V)`
        // returning `void` or `bool`, to `emit(ctx, node, index) !bool`.
        fn Emitter(comptime CtxType: type, comptime yield: anytype) type {
            return struct {
                fn emit(ctx: CtxType, node: *Node, i: usize) anyerror!bool {
                    const wants_ptr = comptime @typeInfo(@TypeOf(yield)).@"fn".param_types[2].? == *V;
                    const result = if (wants_ptr)
                        try yield(ctx, node.keys[i], writableValue(node, i))
                    else
                        try yield(ctx, node.keys[i], node.values[i]);
                    return if (@TypeOf(result) == bool) result else true;
                }
            };
        }

        // Yields the items of `root`'s subtree in ascending order, starting at
        // sorted position `index`. Stops early when `emit` returns false.
        fn walkAsc(
            cow: anytype,
            root: *Node,
            index: usize,
            ctx: anytype,
            comptime emit: fn (@TypeOf(ctx), *Node, usize) anyerror!bool,
        ) !void {
            var stack: TraversalStack = .init();

            // Seek: follow subtree counts so the top frame's next item is `index`.
            var node = root;
            var remaining = index;
            seek: while (node.branch) |branch| {
                const child_index = for (0..node.len) |i| {
                    if (remaining < branch.counts[i]) break i; // inside child i
                    remaining -= branch.counts[i];
                    if (remaining == 0) {
                        stack.push(node, i); // separator i comes next
                        break :seek;
                    }
                    remaining -= 1;
                } else node.len;
                stack.push(node, child_index); // after this child: separator child_index
                node = try enterChild(cow, node, child_index);
            } else stack.push(node, remaining);

            // Run: yield the top frame's next item, then push the left spine
            // of the child that follows it.
            while (stack.top()) |frame| {
                if (frame.node.isLeaf()) {
                    for (frame.next..frame.node.len) |i| {
                        if (!try emit(ctx, frame.node, i)) return;
                    }
                    stack.pop();
                    continue;
                }
                if (frame.next == frame.node.len) {
                    stack.pop();
                    continue;
                }

                const i = frame.next;
                frame.next += 1;
                if (!try emit(ctx, frame.node, i)) return;

                var child = try enterChild(cow, frame.node, i + 1);
                while (true) {
                    stack.push(child, 0);
                    if (child.isLeaf()) break;
                    child = try enterChild(cow, child, 0);
                }
            }
        }

        // Mirror image of walkAsc: yields in descending order starting at
        // sorted position `index`.
        fn walkDesc(
            cow: anytype,
            root: *Node,
            index: usize,
            ctx: anytype,
            comptime emit: fn (@TypeOf(ctx), *Node, usize) anyerror!bool,
        ) !void {
            var stack: TraversalStack = .init();

            var node = root;
            var remaining = index;
            seek: while (node.branch) |branch| {
                const child_index = for (0..node.len) |i| {
                    if (remaining < branch.counts[i]) break i; // inside child i
                    remaining -= branch.counts[i];
                    if (remaining == 0) {
                        stack.push(node, i + 1); // separator i comes next
                        break :seek;
                    }
                    remaining -= 1;
                } else node.len;
                stack.push(node, child_index); // after this child: separator child_index - 1
                node = try enterChild(cow, node, child_index);
            } else stack.push(node, remaining + 1);

            while (stack.top()) |frame| {
                if (frame.node.isLeaf()) {
                    // Written as a do-while on purpose. With `while (i > 0)`
                    // the optimizer reloads the callback's context from
                    // memory on every item, which about doubles the cost of
                    // long `descendAt` scans.
                    var i = frame.next;
                    if (i > 0) while (true) {
                        i -= 1;
                        if (!try emit(ctx, frame.node, i)) return;
                        if (i == 0) break;
                    };
                    stack.pop();
                    continue;
                }
                if (frame.next == 0) {
                    stack.pop();
                    continue;
                }

                frame.next -= 1;
                const i = frame.next;
                if (!try emit(ctx, frame.node, i)) return;

                var child = try enterChild(cow, frame.node, i);
                while (true) {
                    stack.push(child, child.len);
                    if (child.isLeaf()) break;
                    child = try enterChild(cow, child, child.len);
                }
            }
        }

        /// Visits every item in ascending sort order and yields mutable values.
        ///
        /// Copy-on-write paths are cloned before values are yielded. Callbacks
        /// must not structurally mutate the tree while iteration is active.
        pub fn ascentMut(
            self: *Self,
            gpa: mem.Allocator,
            comptime CtxType: type,
            context: CtxType,
            comptime yield: fn (CtxType, K, *V) anyerror!void,
        ) !void {
            try self.makeUniqueRoot(gpa);
            const cow: Cow = .{ .tree = self, .gpa = gpa };
            if (self.root) |root| try walkAsc(cow, root, 0, context, Emitter(CtxType, yield).emit);
        }

        /// Visits every item in descending sort order.
        ///
        /// The callback receives `(context, key, value)`. Any callback error is
        /// returned to the caller and stops traversal.
        pub fn descent(
            self: *const Self,
            comptime CtxType: type,
            context: CtxType,
            comptime yield: fn (CtxType, K, V) anyerror!void,
        ) !void {
            if (self.root) |root| try walkDesc(null, root, self.len - 1, context, Emitter(CtxType, yield).emit);
        }

        /// Visits every item in descending sort order and yields mutable values.
        ///
        /// Copy-on-write paths are cloned before values are yielded. Callbacks
        /// must not structurally mutate the tree while iteration is active.
        pub fn descentMut(
            self: *Self,
            gpa: mem.Allocator,
            comptime CtxType: type,
            context: CtxType,
            comptime yield: fn (CtxType, K, *V) anyerror!void,
        ) !void {
            try self.makeUniqueRoot(gpa);
            const cow: Cow = .{ .tree = self, .gpa = gpa };
            if (self.root) |root| try walkDesc(cow, root, self.len - 1, context, Emitter(CtxType, yield).emit);
        }

        /// Returns the first item greater than or equal to `key`/`val`.
        ///
        /// This is a lower-bound search: `seek(15)` returns `20` in a tree that
        /// contains `10, 20, 30`. Returns `null` if all items are smaller.
        pub fn seek(self: *const Self, key: K, val: V) ?Entry {
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var candidate: ?Entry = null;
            while (true) {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                if (found.index < node.len) {
                    candidate = Entry.init(node.keys[found.index], node.values[found.index]);
                }
                if (found.found) return candidate;
                if (node.branch) |branch| node = branch.children[found.index].? else return candidate;
            }
        }

        /// Returns the item immediately after `key`/`val` in sort order.
        ///
        /// If `key`/`val` is not present, this behaves like `seek` and returns
        /// the first greater item.
        pub fn seekNext(self: *const Self, key: K, val: V) ?Entry {
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var candidate: ?Entry = null;

            while (true) {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                if (!found.found and found.index < node.len) candidate = Entry.init(node.keys[found.index], node.values[found.index]);

                if (found.found) {
                    if (node.branch) |branch| return minEntry(branch.children[found.index + 1].?);
                    return if (found.index + 1 < node.len) Entry.init(node.keys[found.index + 1], node.values[found.index + 1]) else candidate;
                }

                if (node.branch) |branch| node = branch.children[found.index].? else return candidate;
            }
        }

        /// Returns the item immediately before `key`/`val` in sort order.
        ///
        /// If `key`/`val` is not present, this returns the greatest item smaller
        /// than it. Returns `null` when there is no smaller item.
        pub fn seekPrev(self: *const Self, key: K, val: V) ?Entry {
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var candidate: ?Entry = null;

            while (true) {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                if (found.found) {
                    if (node.branch) |branch| return maxEntry(branch.children[found.index].?);
                    return if (found.index == 0) candidate else Entry.init(node.keys[found.index - 1], node.values[found.index - 1]);
                }
                if (found.index > 0) {
                    const candidate_index = found.index - 1;
                    candidate = Entry.init(node.keys[candidate_index], node.values[candidate_index]);
                }
                if (node.branch) |branch| node = branch.children[found.index].? else return candidate;
            }
        }

        pub fn seekKey(self: *const Self, key: K) ?Entry {
            requireOrderedKeyMode();
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var candidate: ?Entry = null;
            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (found.index < node.len) candidate = Entry.init(node.keys[found.index], node.values[found.index]);
                if (found.found) return candidate;
                if (node.branch) |branch| node = branch.children[found.index].? else return candidate;
            }
        }

        pub fn seekNextKey(self: *const Self, key: K) ?Entry {
            requireOrderedKeyMode();
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var candidate: ?Entry = null;

            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (!found.found and found.index < node.len) candidate = Entry.init(node.keys[found.index], node.values[found.index]);

                if (found.found) {
                    if (node.branch) |branch| return minEntry(branch.children[found.index + 1].?);
                    return if (found.index + 1 < node.len) Entry.init(node.keys[found.index + 1], node.values[found.index + 1]) else candidate;
                }

                if (node.branch) |branch| node = branch.children[found.index].? else return candidate;
            }
        }

        pub fn seekPrevKey(self: *const Self, key: K) ?Entry {
            requireOrderedKeyMode();
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var candidate: ?Entry = null;

            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (found.found) {
                    if (node.branch) |branch| return maxEntry(branch.children[found.index].?);
                    return if (found.index == 0) candidate else Entry.init(node.keys[found.index - 1], node.values[found.index - 1]);
                }
                if (found.index > 0) {
                    const candidate_index = found.index - 1;
                    candidate = Entry.init(node.keys[candidate_index], node.values[candidate_index]);
                }
                if (node.branch) |branch| node = branch.children[found.index].? else return candidate;
            }
        }

        /// Returns the item at zero-based sorted position `index`.
        ///
        /// The per-child subtree counts let this skip whole child subtrees while
        /// descending, so access is logarithmic in the number of items. Returns
        /// `null` when `index` is out of range.
        pub fn getAt(self: *const Self, index: usize) ?Entry {
            if (index >= self.len) return null;

            var node = self.root.?;
            var remaining = index;

            while (true) {
                if (node.isLeaf()) return Entry.init(node.keys[remaining], node.values[remaining]);

                const branch = node.branch.?;
                for (0..node.len) |i| {
                    if (remaining < branch.counts[i]) {
                        node = branch.children[i].?;
                        break;
                    }
                    remaining -= branch.counts[i];
                    if (remaining == 0) return Entry.init(node.keys[i], node.values[i]);
                    remaining -= 1;
                } else {
                    node = branch.children[node.len].?;
                }
            }
        }

        /// Returns a mutable value pointer for the item at zero-based sorted position `index`.
        ///
        /// Copy-on-write paths are cloned before the pointer is returned. The
        /// pointer is valid until the next structural mutation of this tree.
        pub fn getAtMut(self: *Self, gpa: mem.Allocator, index: usize) !?EntryMut {
            if (index >= self.len) return null;
            try self.makeUniqueRoot(gpa);

            var node = self.root.?;
            var remaining = index;

            while (true) {
                if (node.isLeaf()) return EntryMut.init(node.keys[remaining], writableValue(node, remaining));

                const branch = node.branch.?;
                for (0..node.len) |i| {
                    if (remaining < branch.counts[i]) {
                        try self.makeUniqueChild(gpa, node, i);
                        node = branch.children[i].?;
                        break;
                    }
                    remaining -= branch.counts[i];
                    if (remaining == 0) return EntryMut.init(node.keys[i], writableValue(node, i));
                    remaining -= 1;
                } else {
                    try self.makeUniqueChild(gpa, node, node.len);
                    node = branch.children[node.len].?;
                }
            }
        }

        /// Returns the zero-based sorted position of `key`/`val`.
        ///
        /// When no equal item exists, `found` is false and `index` is the
        /// position at which the item would be inserted.
        pub fn indexOf(self: *const Self, key: K, val: V) RankResult {
            var node = self.root orelse return RankResult.init(0, false);
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var skipped: usize = 0;

            while (true) {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                if (node.isLeaf()) {
                    if (found.found) return RankResult.init(skipped + found.index, true);
                    return RankResult.init(skipped + found.index, false);
                }

                const branch = node.branch.?;
                skipped += found.index;
                for (0..found.index) |i| skipped += branch.counts[i];
                if (found.found) return RankResult.init(skipped + branch.counts[found.index], true);
                node = branch.children[found.index].?;
            }
        }

        pub fn indexOfKey(self: *const Self, key: K) RankResult {
            requireOrderedKeyMode();
            var node = self.root orelse return RankResult.init(0, false);
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            var skipped: usize = 0;

            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (node.isLeaf()) {
                    if (found.found) return RankResult.init(skipped + found.index, true);
                    return RankResult.init(skipped + found.index, false);
                }

                const branch = node.branch.?;
                skipped += found.index;
                for (0..found.index) |i| skipped += branch.counts[i];
                if (found.found) return RankResult.init(skipped + branch.counts[found.index], true);
                node = branch.children[found.index].?;
            }
        }

        /// Visits items in ascending order starting at sorted position `index`.
        ///
        /// The callback returns `true` to continue or `false` to stop early.
        /// Errors are returned to the caller.
        pub fn ascendAt(
            self: *const Self,
            comptime CtxType: type,
            index: usize,
            context: CtxType,
            comptime yield: fn (CtxType, K, V) anyerror!bool,
        ) !void {
            if (index >= self.len) return;
            try walkAsc(null, self.root.?, index, context, Emitter(CtxType, yield).emit);
        }

        /// Visits items in descending order starting at sorted position `index`.
        ///
        /// The callback returns `true` to continue or `false` to stop early.
        /// If the tree is empty, nothing is visited. If `index` is out of range,
        /// traversal starts from the last item.
        pub fn descendAt(
            self: *const Self,
            comptime CtxType: type,
            index: usize,
            context: CtxType,
            comptime yield: fn (CtxType, K, V) anyerror!bool,
        ) !void {
            if (self.len == 0) return;
            const start = if (index >= self.len) self.len - 1 else index;
            try walkDesc(null, self.root.?, start, context, Emitter(CtxType, yield).emit);
        }

        // Finds a slot that may be mutated by cloning each shared node on the
        // search path before reaching it.
        fn findSlotForWrite(self: *Self, gpa: mem.Allocator, key: K, val: V) !?Slot {
            try self.makeUniqueRoot(gpa);
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            while (true) {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                if (found.found) return Slot.init(node, found.index);
                if (node.branch) |branch| {
                    try self.makeUniqueChild(gpa, node, found.index);
                    node = branch.children[found.index].?;
                } else return null;
            }
        }

        fn findKeySlotForWrite(self: *Self, gpa: mem.Allocator, key: K) !?Slot {
            requireOrderedKeyMode();
            try self.makeUniqueRoot(gpa);
            var node = self.root orelse return null;
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            while (true) {
                const found = searchKeyOnlyForRead(node, key, prefix);
                if (found.found) return Slot.init(node, found.index);
                if (node.branch) |branch| {
                    try self.makeUniqueChild(gpa, node, found.index);
                    node = branch.children[found.index].?;
                } else return null;
            }
        }

        /// Replaces the stored value for an item equal to `key`/`val`.
        ///
        /// Returns the old value when an equal item exists, or `null` when no
        /// matching item is present. The tree length and sort position are
        /// unchanged.
        pub fn replace(self: *Self, gpa: mem.Allocator, key: K, val: V) !?V {
            const slot = (try self.findSlotForWrite(gpa, key, val)) orelse return null;
            const old = slot.node.values[slot.index];
            slot.node.values[slot.index] = val;
            return old;
        }

        /// Inserts `key`/`val` or replaces the value of an equal existing item.
        ///
        /// Returns the old value when an item was replaced, or `null` when a new
        /// item was inserted.
        pub fn set(self: *Self, gpa: mem.Allocator, key: K, val: V) !?V {
            if (try self.findSlotForWrite(gpa, key, val)) |slot| {
                const old = slot.node.values[slot.index];
                slot.node.keys[slot.index] = key;
                slot.node.values[slot.index] = val;
                setPrefix(slot.node, slot.index);
                return old;
            }

            _ = try self.insert(gpa, key, val);
            return null;
        }

        pub fn replaceKey(self: *Self, gpa: mem.Allocator, key: K, value: V) !?V {
            const slot = (try self.findKeySlotForWrite(gpa, key)) orelse return null;
            const old = slot.node.values[slot.index];
            slot.node.values[slot.index] = value;
            return old;
        }

        pub fn setKey(self: *Self, gpa: mem.Allocator, key: K, value: V) !?V {
            requireOrderedKeyMode();
            try self.makeUniqueRoot(gpa);
            if (self.root == null) {
                try self.insertFirstItem(gpa, key, value);
                return null;
            }

            if (self.root.?.len == max_items) try self.splitRoot(gpa);
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            const root = self.root.?;
            if (root.isLeaf()) {
                const found = searchKeyOnlyForRead(root, key, prefix);
                if (found.found) return replaceValueAt(root, found.index, value).old;

                insertItemAt(root, found.index, key, value);
                self.len += 1;
                return null;
            }

            const result = try self.setKeyOnlyIntoNonFull(gpa, root, key, value, prefix);
            if (result.inserted) self.len += 1;
            return result.old;
        }

        // Removes and returns the item at `index`, shifting later items left.
        pub fn removeItemAt(node: *Node, index: usize) Entry {
            assertUnique(node);
            const removed = Entry.init(node.keys[index], node.values[index]);

            if (index + 1 < node.len) {
                if (comptime @sizeOf(K) != 0) @memmove(node.keys[index .. node.len - 1], node.keys[index + 1 .. node.len]);
                if (comptime @sizeOf(V) != 0) @memmove(node.values[index .. node.len - 1], node.values[index + 1 .. node.len]);
                if (use_prefix) {
                    if (node.branch) |b| @memmove(b.prefixes[index .. node.len - 1], b.prefixes[index + 1 .. node.len]);
                }
            }
            node.len -= 1;
            return removed;
        }

        // Returns the smallest item reachable from `node` by following the
        // leftmost child pointers down to a leaf.
        fn minEntry(node: *const Node) Entry {
            var current = node;
            while (current.branch) |branch| current = branch.children[0].?;
            return Entry.init(current.keys[0], current.values[0]);
        }

        // Returns the greatest item reachable from `node` by following the
        // rightmost child pointers down to a leaf.
        fn maxEntry(node: *const Node) Entry {
            var current = node;
            while (current.branch) |branch| current = branch.children[current.len].?;
            return Entry.init(current.keys[current.len - 1], current.values[current.len - 1]);
        }

        /// Removes an item equal to `key`/`val` and returns its stored value.
        ///
        /// Returns `null` when no equal item exists. Deletion may free merged
        /// nodes and may collapse an empty internal root back to its only child.
        pub fn delete(self: *Self, gpa: mem.Allocator, key: K, val: V) !?V {
            try self.makeUniqueRoot(gpa);
            return self.deleteUnique(gpa, key, val);
        }

        pub fn deleteKey(self: *Self, gpa: mem.Allocator, key: K) !?V {
            requireOrderedKeyMode();
            return self.delete(gpa, key, undefined);
        }

        // Deletes from a tree whose root has already been made unique for a
        // copy-on-write mutation. Handles length updates and root collapse.
        fn deleteUnique(self: *Self, gpa: mem.Allocator, key: K, val: V) !?V {
            const old = if (self.root) |root| try self.deleteFromNode(gpa, root, key, val) else return null;
            if (old != null) {
                self.len -= 1;
                self.collapseEmptyRoot(gpa);
            }
            return old;
        }

        pub fn collapseEmptyRoot(self: *Self, gpa: mem.Allocator) void {
            if (self.root) |root| {
                if (root.len == 0) {
                    if (root.branch) |branch| {
                        self.root = branch.children[0];
                        branch.children[0] = null;
                        self.destroyNode(gpa, root);
                    } else {
                        self.destroyNode(gpa, root);
                        self.root = null;
                    }
                }
            }
        }

        // It removes directly from leaves, replaces internal matches
        // with their left-subtree predecessor, and rebalances any
        // child that drops below the minimum size.
        fn deleteFromNode(self: *Self, gpa: mem.Allocator, node: *Node, key: K, val: V) !?V {
            const prefix = if (comptime use_prefix) keyPrefix(key) else 0;
            return self.deleteFromNodeWithPrefix(gpa, node, key, val, prefix);
        }

        fn deleteFromNodeWithPrefix(self: *Self, gpa: mem.Allocator, root: *Node, key: K, val: V, prefix: u64) !?V {
            var path: Path = .init();
            var node = root;
            // Counts go down on the way down so the common non-rebalancing case
            // skips unwinding the path. A miss or CoW failure restores them.
            errdefer path.incrementCounts();

            const old, const leaf = while (node.branch) |branch| {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                try self.makeUniqueForDelete(gpa, node, found.index);
                branch.counts[found.index] -= 1;
                path.push(node, found.index);
                const child = branch.children[found.index].?;
                if (found.found) {
                    // Internal match: replace it with its predecessor, the
                    // largest item of the left subtree.
                    const previous = node.values[found.index];
                    const pred = try self.removeMaxAlongPathOptimistic(gpa, &path, child);
                    node.keys[found.index] = pred.entry.key;
                    node.values[found.index] = pred.entry.value;
                    setPrefix(node, found.index);
                    break .{ previous, pred.leaf };
                }
                node = child;
            } else leaf_blk: {
                const found = searchNodeWithPrefix(node, key, val, prefix);
                if (!found.found) {
                    path.incrementCounts();
                    return null;
                }
                break :leaf_blk .{ removeItemAt(node, found.index).value, node };
            };

            if (leaf.len < min_items and path.len > 0) self.rebalancePath(gpa, &path);
            return old;
        }

        const RemovedMax = struct {
            entry: Entry,
            leaf: *Node,
        };

        /// Walks the right spine from `start`, decrementing counts and recording
        /// each step in `path`, and removes the largest item from the final leaf.
        fn removeMaxAlongPathOptimistic(self: *Self, gpa: mem.Allocator, path: *Path, start: *Node) !RemovedMax {
            var node = start;
            while (node.branch) |branch| {
                const child_index = node.len;
                try self.makeUniqueForDelete(gpa, node, child_index);
                branch.counts[child_index] -= 1;
                path.push(node, child_index);
                node = branch.children[child_index].?;
            }
            assertUnique(node);
            node.len -= 1;
            return .{ .entry = Entry.init(node.keys[node.len], node.values[node.len]), .leaf = node };
        }

        /// Walks the right spine from `start` recording each step in `path`
        /// and removes the largest item from the final leaf. NOTE: you must
        /// call `unwindDelete` along the same path after.
        fn removeMaxAlongPath(self: *Self, gpa: mem.Allocator, path: *Path, start: *Node) !Entry {
            var node = start;
            while (node.branch) |branch| {
                const child_index = node.len;
                try self.makeUniqueForDelete(gpa, node, child_index);
                path.push(node, child_index);
                node = branch.children[child_index].?;
            }
            assertUnique(node);
            node.len -= 1;
            return Entry.init(node.keys[node.len], node.values[node.len]);
        }

        /// Rebalances bottom-up along a path whose counts were already updated.
        /// Stops as soon as a child stays at or above `min_items` or rebalances
        /// via rotation (which leaves the parent's length unchanged).
        noinline fn rebalancePath(self: *Self, gpa: mem.Allocator, path: *const Path) void {
            var i = path.len;
            while (i > 0) {
                i -= 1;
                const entry = path.entries[i];
                if (entry.node.branch.?.children[entry.child].?.len >= min_items) return;
                if (!self.rebalanceChildSlow(gpa, entry.node, entry.child)) return;
            }
        }

        noinline fn rebalanceLeftSpine(self: *Self, gpa: mem.Allocator, root: *Node) void {
            var path: Path = .init();
            var node = root;
            while (node.branch) |branch| {
                path.push(node, 0);
                node = branch.children[0].?;
            }
            self.rebalancePath(gpa, &path);
        }

        noinline fn rebalanceRightSpine(self: *Self, gpa: mem.Allocator, root: *Node) void {
            var path: Path = .init();
            var node = root;
            while (node.branch) |branch| {
                path.push(node, node.len);
                node = branch.children[node.len].?;
            }
            self.rebalancePath(gpa, &path);
        }

        /// Bottom up fix after `removeMaxAlongPath`. Need to fix the count, and
        /// let each parent repair underfull children. Every node it touches
        /// was made unique on the way down, so it can't fail: an item is
        /// already gone by the time it runs.
        fn unwindDelete(self: *Self, gpa: mem.Allocator, path: *const Path, removed: usize) void {
            var needs_rebalance = true;
            var i = path.len;
            while (i > 0) {
                i -= 1;
                const entry = path.entries[i];
                const branch = entry.node.branch.?;
                branch.counts[entry.child] -= removed;
                if (needs_rebalance) {
                    if (branch.children[entry.child].?.len < min_items) {
                        needs_rebalance = self.rebalanceChildSlow(gpa, entry.node, entry.child);
                    } else {
                        needs_rebalance = false;
                    }
                }
            }
        }

        // Restores the minimum size rule for `parent`'s child at `child_index`
        // by borrowing from a sibling when possible or merging siblings. The
        // child and the sibling it pairs with must already be unique.
        pub inline fn rebalanceChild(self: *Self, gpa: mem.Allocator, parent: *Node, child_index: usize) void {
            if (parent.branch.?.children[child_index].?.len < min_items) _ = self.rebalanceChildSlow(gpa, parent, child_index);
        }

        // Returns true when siblings were merged (shrinking `parent.len`),
        // meaning `parent` itself may now be underfull.
        fn rebalanceChildSlow(self: *Self, gpa: mem.Allocator, parent: *Node, child_index: usize) bool {
            if (parent.len == 0) return false;

            const branch = parent.branch.?;

            var i = child_index;
            if (i == parent.len) i -= 1;

            const left = branch.children[i].?;
            const right = branch.children[i + 1].?;
            assertUnique(parent);
            assertUnique(left);
            assertUnique(right);

            if (left.len + right.len < max_items) {
                self.mergeChildren(gpa, parent, i);
                return true;
            } else if (left.len > right.len) {
                rotateFromLeft(parent, i + 1);
                return false;
            } else {
                rotateFromRight(parent, i);
                return false;
            }
        }

        // Borrows the left sibling's maximum item by moving it through the
        // parent separator into the front of the underfull child.
        fn rotateFromLeft(parent: *Node, child_index: usize) void {
            const branch = parent.branch.?;
            const left = branch.children[child_index - 1].?;
            const child = branch.children[child_index].?;
            std.debug.assert(left.len > min_items);
            const left_index = left.len - 1;
            const promoted_key = left.keys[left_index];
            const promoted_value = left.values[left_index];

            var moved_count: usize = 0;
            if (child.branch != null) {
                const left_branch = left.branch.?;
                moved_count = left_branch.counts[left.len];
                insertChildWithCountAt(child, 0, left_branch.children[left.len].?, moved_count);
                left_branch.children[left.len] = null;
                left_branch.counts[left.len] = 0;
            }

            insertItemAt(child, 0, parent.keys[child_index - 1], parent.values[child_index - 1]);
            parent.keys[child_index - 1] = promoted_key;
            parent.values[child_index - 1] = promoted_value;
            setPrefix(parent, child_index - 1);
            left.len -= 1;
            branch.counts[child_index - 1] -= 1 + moved_count;
            branch.counts[child_index] += 1 + moved_count;
        }

        // Borrows the right sibling's minimum item by moving it through the
        // parent separator into the end of the underfull child.
        fn rotateFromRight(parent: *Node, child_index: usize) void {
            const branch = parent.branch.?;
            const child = branch.children[child_index].?;
            const right = branch.children[child_index + 1].?;
            std.debug.assert(right.len > min_items);

            var moved_count: usize = 0;
            if (child.branch) |child_branch| {
                const right_branch = right.branch.?;
                moved_count = right_branch.counts[0];
                child_branch.children[child.len + 1] = right_branch.children[0];
                child_branch.counts[child.len + 1] = moved_count;
                @memmove(right_branch.children[0..right.len], right_branch.children[1 .. right.len + 1]);
                @memmove(right_branch.counts[0..right.len], right_branch.counts[1 .. right.len + 1]);
                right_branch.children[right.len] = null;
                right_branch.counts[right.len] = 0;
            }

            insertItemAt(child, child.len, parent.keys[child_index], parent.values[child_index]);
            parent.keys[child_index] = right.keys[0];
            parent.values[child_index] = right.values[0];
            setPrefix(parent, child_index);
            _ = removeItemAt(right, 0);
            branch.counts[child_index] += 1 + moved_count;
            branch.counts[child_index + 1] -= 1 + moved_count;
        }

        // Merges the child at `left_index`, the parent separator, and the right
        // sibling into one left child, then removes the empty right sibling.
        fn mergeChildren(self: *Self, gpa: mem.Allocator, parent: *Node, left_index: usize) void {
            _ = self;
            const branch = parent.branch.?;
            const left = branch.children[left_index].?;
            const right = branch.children[left_index + 1].?;
            assertUnique(left);
            assertUnique(right);
            std.debug.assert(left.len + right.len < max_items);

            const old_left_len: usize = left.len;
            const right_len: usize = right.len;
            const dest_start = old_left_len + 1;

            left.keys[old_left_len] = parent.keys[left_index];
            left.values[old_left_len] = parent.values[left_index];
            if (right_len > 0) {
                @memcpy(left.keys[dest_start .. dest_start + right_len], right.keys[0..right_len]);
                if (comptime @sizeOf(V) != 0) @memcpy(left.values[dest_start .. dest_start + right_len], right.values[0..right_len]);
            }
            left.len = @intCast(dest_start + right_len);

            if (right.branch) |right_branch| {
                const left_branch = left.branch.?;
                if (comptime use_prefix) {
                    left_branch.prefixes[old_left_len] = branch.prefixes[left_index];
                    if (right_len > 0) {
                        @memcpy(left_branch.prefixes[dest_start .. dest_start + right_len], right_branch.prefixes[0..right_len]);
                    }
                }
                @memcpy(left_branch.children[dest_start .. dest_start + right_len + 1], right_branch.children[0 .. right_len + 1]);
                @memcpy(left_branch.counts[dest_start .. dest_start + right_len + 1], right_branch.counts[0 .. right_len + 1]);
            }

            const merged_count = branch.counts[left_index] + 1 + branch.counts[left_index + 1];
            _ = removeItemAt(parent, left_index);
            if (left_index + 1 <= parent.len) {
                @memmove(branch.children[left_index + 1 .. parent.len + 1], branch.children[left_index + 2 .. parent.len + 2]);
                @memmove(branch.counts[left_index + 1 .. parent.len + 1], branch.counts[left_index + 2 .. parent.len + 2]);
            }
            branch.children[parent.len + 1] = null;
            branch.counts[parent.len + 1] = 0;
            branch.counts[left_index] = merged_count;

            if (right.branch != null) {
                const internal: *InternalNode = @fieldParentPtr("node", right);
                gpa.destroy(internal);
            } else {
                gpa.destroy(right);
            }
        }

        /// Returns the smallest item in sort order.
        ///
        /// Returns `null` when the tree is empty.
        pub fn front(self: *const Self) ?Entry {
            var node = self.root orelse return null;
            while (node.branch) |branch| node = branch.children[0].?;
            return Entry.init(node.keys[0], node.values[0]);
        }

        /// Returns the greatest item in sort order.
        ///
        /// Returns `null` when the tree is empty.
        pub fn back(self: *const Self) ?Entry {
            var node = self.root orelse return null;
            while (node.branch) |branch| node = branch.children[node.len].?;
            return Entry.init(node.keys[node.len - 1], node.values[node.len - 1]);
        }

        /// Removes and returns the smallest item in sort order if accepted.
        ///
        /// Returns `null` when the tree is empty or when `cond` rejects the
        /// current first item. A `null` predicate pops unconditionally.
        pub fn popFrontIf(self: *Self, gpa: mem.Allocator, cond: PopCond) !?Entry {
            if (cond) |accept| {
                const item = self.front() orelse return null;
                if (!accept(item.key, item.value)) return null;
            } else if (self.root == null) return null;

            try self.makeUniqueRoot(gpa);
            const removed = try self.deleteMinFromNode(gpa, self.root.?);
            self.len -= 1;
            self.collapseRootIfNeeded(gpa);
            return removed;
        }

        /// Removes and returns the greatest item in sort order if accepted.
        ///
        /// Returns `null` when the tree is empty or when `cond` rejects the
        /// current last item. A `null` predicate pops unconditionally.
        pub fn popBackIf(self: *Self, gpa: mem.Allocator, cond: PopCond) !?Entry {
            if (cond) |accept| {
                const item = self.back() orelse return null;
                if (!accept(item.key, item.value)) return null;
            } else if (self.root == null) return null;

            try self.makeUniqueRoot(gpa);
            const removed = try self.deleteMaxFromNode(gpa, self.root.?);
            self.len -= 1;
            self.collapseRootIfNeeded(gpa);
            return removed;
        }

        /// Removes and returns the smallest item in sort order.
        ///
        /// Returns `null` when the tree is empty.
        pub fn popFront(self: *Self, gpa: mem.Allocator) !?Entry {
            return self.popFrontIf(gpa, null);
        }

        /// Removes and returns the greatest item in sort order.
        ///
        /// Returns `null` when the tree is empty.
        pub fn popBack(self: *Self, gpa: mem.Allocator) !?Entry {
            return self.popBackIf(gpa, null);
        }

        fn decrementLeftSpineCounts(root: *Node) void {
            var node = root;
            while (node.branch) |branch| {
                branch.counts[0] -= 1;
                node = branch.children[0].?;
            }
        }

        fn decrementRightSpineCounts(root: *Node) void {
            var node = root;
            while (node.branch) |branch| {
                branch.counts[node.len] -= 1;
                node = branch.children[node.len].?;
            }
        }

        /// Inserts `key`/`value` before the current first item.
        ///
        /// Returns `false` if the item does not sort strictly before the
        /// current first item or if an equal item already exists.
        pub fn pushFront(self: *Self, gpa: mem.Allocator, key: K, value: V) !bool {
            const root = self.root orelse {
                try self.insertFirstItem(gpa, key, value);
                return true;
            };

            if (!self.copied) {
                var node = root;
                while (node.branch) |branch| {
                    branch.counts[0] += 1;
                    node = branch.children[0].?;
                }
                if (keyCompare(key, value, node.keys[0], node.values[0]) != .lt) {
                    decrementLeftSpineCounts(root);
                    return false;
                }
                if (node.len < max_items) {
                    insertItemAt(node, 0, key, value);
                    self.len += 1;
                    return true;
                }
                decrementLeftSpineCounts(root);
            } else {
                const first = self.front().?;
                if (keyCompare(key, value, first.key, first.value) != .lt) return false;
                try self.makeUniqueRoot(gpa);
            }

            if (self.root.?.len == max_items) try self.splitRoot(gpa);
            try self.insertLeftEdgeIntoNonFull(gpa, self.root.?, key, value);
            self.len += 1;
            return true;
        }

        /// Inserts `key`/`value` after the current last item.
        ///
        /// Returns `false` if the item does not sort strictly after the
        /// current last item or if an equal item already exists.
        pub fn pushBack(self: *Self, gpa: mem.Allocator, key: K, value: V) !bool {
            const root = self.root orelse {
                try self.insertFirstItem(gpa, key, value);
                return true;
            };

            if (!self.copied) {
                var node = root;
                while (node.branch) |branch| {
                    branch.counts[node.len] += 1;
                    node = branch.children[node.len].?;
                }
                if (keyCompare(node.keys[node.len - 1], node.values[node.len - 1], key, value) != .lt) {
                    decrementRightSpineCounts(root);
                    return false;
                }
                if (node.len < max_items) {
                    insertItemAt(node, node.len, key, value);
                    self.len += 1;
                    return true;
                }
                decrementRightSpineCounts(root);
            } else {
                const last = self.back().?;
                if (keyCompare(last.key, last.value, key, value) != .lt) return false;
                try self.makeUniqueRoot(gpa);
            }

            if (self.root.?.len == max_items) try self.splitRoot(gpa);
            try self.insertRightEdgeIntoNonFull(gpa, self.root.?, key, value);
            self.len += 1;
            return true;
        }

        // Returns whether `key`/`value` can occupy sorted position `index`
        // without violating its neighboring items.
        fn fitsBetween(self: *const Self, index: usize, key: K, value: V) bool {
            if (index > 0) {
                const previous = self.getAt(index - 1).?;
                if (keyCompare(previous.key, previous.value, key, value) != .lt) return false;
            }
            if (index < self.len) {
                const next = self.getAt(index).?;
                if (keyCompare(key, value, next.key, next.value) != .lt) return false;
            }
            return true;
        }

        /// Inserts `key`/`value` at sorted position `index`.
        ///
        /// Returns `false` when `index` is out of range, when the item does not
        /// fit between its neighbors, or when an equal item already exists.
        pub fn insertAt(self: *Self, gpa: mem.Allocator, index: usize, key: K, value: V) !bool {
            if (index > self.len) return false;
            if (!self.fitsBetween(index, key, value)) return false;
            return self.insert(gpa, key, value);
        }

        fn fitsReplacementAt(self: *const Self, index: usize, key: K, value: V) bool {
            if (index > 0) {
                const previous = self.getAt(index - 1).?;
                const cmp = keyCompare(previous.key, previous.value, key, value);
                if (cmp == .eq or cmp == .gt) return false;
            }
            if (index + 1 < self.len) {
                const next = self.getAt(index + 1).?;
                const cmp = keyCompare(key, value, next.key, next.value);
                if (cmp == .eq or cmp == .gt) return false;
            }
            return true;
        }

        fn replaceAtInNode(self: *Self, gpa: mem.Allocator, root: *Node, index: usize, key: K, value: V) !Entry {
            var remaining = index;
            var node = root;
            decend: while (true) {
                if (node.isLeaf()) {
                    assertUnique(node);
                    const old: Entry = .init(node.keys[remaining], node.values[remaining]);
                    node.keys[remaining] = key;
                    node.values[remaining] = value;
                    return old;
                }

                const branch = node.branch.?;

                for (0..node.len) |i| {
                    const child_count = branch.counts[i];
                    if (remaining < child_count) {
                        try self.makeUniqueChild(gpa, node, i);
                        node = branch.children[i].?;
                        continue :decend;
                    }

                    remaining -= child_count;

                    if (remaining == 0) {
                        assertUnique(node);
                        const old: Entry = .init(node.keys[i], node.values[i]);
                        node.keys[i] = key;
                        node.values[i] = value;
                        setPrefix(node, i);
                        return old;
                    }

                    remaining -= 1;
                }

                try self.makeUniqueChild(gpa, node, node.len);
                node = branch.children[node.len].?;
            }
        }

        /// Replaces the item at sorted position `index`.
        ///
        /// Returns the old entry on success, or `null` if `index` is out of
        /// range or the replacement does not fit between its neighbors.
        pub fn replaceAt(self: *Self, gpa: mem.Allocator, index: usize, key: K, value: V) !?Entry {
            if (index >= self.len) return null;
            if (!self.fitsReplacementAt(index, key, value)) return null;
            try self.makeUniqueRoot(gpa);
            return try self.replaceAtInNode(gpa, self.root.?, index, key, value);
        }

        pub fn collapseRootIfNeeded(self: *Self, gpa: mem.Allocator) void {
            while (self.root) |root| {
                if (root.len != 0) return;

                if (root.branch) |branch| {
                    self.root = branch.children[0];
                    branch.children[0] = null;
                } else {
                    self.root = null;
                }
                self.destroyNode(gpa, root);
            }
        }

        fn deleteMinFromNode(self: *Self, gpa: mem.Allocator, root: *Node) !Entry {
            if (!self.copied) {
                var node = root;
                while (node.branch) |branch| {
                    branch.counts[0] -= 1;
                    node = branch.children[0].?;
                }
                assertUnique(node);
                const removed = Entry.init(node.keys[0], node.values[0]);
                const new_len = node.len - 1;
                if (new_len > 0) {
                    @memmove(node.keys[0..new_len], node.keys[1 .. new_len + 1]);
                    if (comptime @sizeOf(V) != 0) @memmove(node.values[0..new_len], node.values[1 .. new_len + 1]);
                }
                node.len = new_len;
                if (new_len < min_items and node != root) self.rebalanceLeftSpine(gpa, root);
                return removed;
            }

            var path: Path = .init();
            var node = root;
            while (node.branch) |branch| {
                try self.makeUniqueChildSlow(gpa, node, 0);
                try self.makeUniqueChildSlow(gpa, node, 1);
                path.push(node, 0);
                node = branch.children[0].?;
            }
            const removed = removeItemAt(node, 0);
            self.unwindDelete(gpa, &path, 1);
            return removed;
        }

        pub fn deleteMaxFromNode(self: *Self, gpa: mem.Allocator, root: *Node) !Entry {
            if (!self.copied) {
                var node = root;
                while (node.branch) |branch| {
                    branch.counts[node.len] -= 1;
                    node = branch.children[node.len].?;
                }
                assertUnique(node);
                node.len -= 1;
                const removed = Entry.init(node.keys[node.len], node.values[node.len]);
                if (node.len < min_items and node != root) self.rebalanceRightSpine(gpa, root);
                return removed;
            }

            var path: Path = .init();
            const removed = try self.removeMaxAlongPath(gpa, &path, root);
            self.unwindDelete(gpa, &path, 1);
            return removed;
        }

        fn deleteAtFromNode(self: *Self, gpa: mem.Allocator, root: *Node, index: usize) !Entry {
            var path: Path = .init();
            var node = root;
            var remaining = index;
            const removed = descend: while (node.branch) |branch| {
                const child_index = for (0..node.len) |i| {
                    const child_count = branch.counts[i];
                    if (remaining < child_count) break i;
                    remaining -= child_count;
                    if (remaining == 0) {
                        // The target is separator i: replace it with its predecessor.
                        try self.makeUniqueForDelete(gpa, node, i);
                        path.push(node, i);
                        const old = Entry.init(node.keys[i], node.values[i]);
                        const replacement = try self.removeMaxAlongPath(gpa, &path, branch.children[i].?);
                        node.keys[i] = replacement.key;
                        node.values[i] = replacement.value;
                        setPrefix(node, i);
                        break :descend old;
                    }
                    remaining -= 1;
                } else node.len;

                try self.makeUniqueForDelete(gpa, node, child_index);
                path.push(node, child_index);
                node = branch.children[child_index].?;
            } else removeItemAt(node, remaining);
            self.unwindDelete(gpa, &path, 1);
            return removed;
        }

        const RangeBuilder = struct {
            const Chunk = DeleteRangeResult.Chunk;

            chunks: std.ArrayList(Chunk),
            pending_items: std.ArrayList(Entry),

            fn init() @This() {
                return .{ .chunks = .empty, .pending_items = .empty };
            }

            fn appendEntry(builder: *@This(), gpa: mem.Allocator, entry: Entry) !void {
                try builder.pending_items.append(gpa, entry);
            }

            fn appendNode(builder: *@This(), gpa: mem.Allocator, node: *Node) !void {
                try builder.flushItems(gpa);
                try builder.chunks.append(gpa, .{ .node = node });
            }

            fn appendItems(builder: *@This(), gpa: mem.Allocator, items: []Entry) !void {
                if (items.len == 0) return;
                try builder.flushItems(gpa);
                try builder.chunks.append(gpa, .{ .items = items });
            }

            fn appendBuilder(builder: *@This(), gpa: mem.Allocator, other: *@This()) !void {
                try builder.flushItems(gpa);
                try other.flushItems(gpa);
                try builder.chunks.appendSlice(gpa, other.chunks.items);
                other.chunks.clearRetainingCapacity();
            }

            fn takePendingItems(builder: *@This(), gpa: mem.Allocator) ![]Entry {
                if (builder.pending_items.items.len == 0) return &.{};
                return try builder.pending_items.toOwnedSlice(gpa);
            }

            fn flushItems(builder: *@This(), gpa: mem.Allocator) !void {
                if (builder.pending_items.items.len == 0) return;
                // Reserve the chunk slots, so a failure can leave the pending
                // items where they are instead of freeing them.
                try builder.chunks.ensureUnusedCapacity(gpa, 1);
                const items = try builder.takePendingItems(gpa);
                builder.chunks.appendAssumeCapacity(.{ .items = items });
            }

            // Appends `node` then `entry`, or neither. All or nothing for detaches
            fn appendNodeThenEntry(
                builder: *@This(),
                gpa: mem.Allocator,
                node: *Node,
                entry: Entry,
            ) !void {
                try builder.flushItems(gpa);
                try builder.chunks.ensureUnusedCapacity(gpa, 1);
                try builder.pending_items.ensureUnusedCapacity(gpa, 1);
                builder.chunks.appendAssumeCapacity(.{ .node = node });
                builder.pending_items.appendAssumeCapacity(entry);
            }

            // Appends `entry` and then `node`, or neither.
            fn appendEntryThenNode(
                builder: *@This(),
                gpa: mem.Allocator,
                entry: Entry,
                node: *Node,
            ) !void {
                try builder.chunks.ensureUnusedCapacity(gpa, 2);
                try builder.pending_items.append(gpa, entry);
                builder.flushItems(gpa) catch |err| {
                    _ = builder.pending_items.pop();
                    return err;
                };
                builder.chunks.appendAssumeCapacity(.{ .node = node });
            }

            fn result(builder: *@This(), gpa: mem.Allocator, removed_count: usize) !DeleteRangeResult {
                try builder.flushItems(gpa);
                const chunks = try builder.chunks.toOwnedSlice(gpa);
                return .{ .removed_count = removed_count, .chunks = chunks, .chunk_count = chunks.len };
            }

            fn releaseOwned(builder: *@This(), tree: *Self, gpa: mem.Allocator) void {
                for (builder.chunks.items) |chunk| {
                    if (chunk.node) |node| tree.releaseNode(gpa, node);
                    for (chunk.items) |item| releaseValue(gpa, item.value);
                    if (chunk.items.len != 0) gpa.free(chunk.items);
                }
                for (builder.pending_items.items) |item| releaseValue(gpa, item.value);
                builder.deinit(gpa);
            }

            fn deinit(builder: *@This(), gpa: mem.Allocator) void {
                builder.pending_items.deinit(gpa);
                builder.chunks.deinit(gpa);
            }
        };

        const DeleteRangeChunk = struct {
            start: usize = 0,
            count: usize = 0,
        };

        fn allocEntryChunk(gpa: mem.Allocator, count: usize) ![]Entry {
            return try gpa.alloc(Entry, count);
        }

        fn deleteRangeFromLeafReturning(gpa: mem.Allocator, builder: *RangeBuilder, node: *Node, offset: usize, index: usize, count: usize, depth: usize) !DeleteRangeChunk {
            assertUnique(node);
            const floor = if (depth == 0) 0 else min_items - 1;
            const removable = if (node.len > floor) node.len - floor else 0;
            const removed = @min(count, node.len - index, removable);
            if (removed == 0) return .{ .start = offset + index, .count = 0 };

            const items = try allocEntryChunk(gpa, removed);
            errdefer gpa.free(items);
            for (items, 0..) |*item, i| item.* = Entry.init(node.keys[index + i], node.values[index + i]);
            try builder.appendItems(gpa, items);

            if (index + removed < node.len) {
                if (comptime @sizeOf(K) != 0) @memmove(node.keys[index .. node.len - removed], node.keys[index + removed .. node.len]);
                if (comptime @sizeOf(V) != 0) @memmove(node.values[index .. node.len - removed], node.values[index + removed .. node.len]);
            }
            node.len -= @intCast(removed);
            return .{ .start = offset + index, .count = removed };
        }

        fn detachChildAndItemAt(self: *Self, gpa: mem.Allocator, builder: *RangeBuilder, node: *Node, child_index: usize) !usize {
            _ = self;
            assertUnique(node);
            const branch = node.branch.?;
            const child = branch.children[child_index].?;
            const removed = branch.counts[child_index] + 1;

            try builder.appendNodeThenEntry(gpa, child, Entry.init(node.keys[child_index], node.values[child_index]));

            if (child_index + 1 < node.len) {
                if (comptime @sizeOf(K) != 0) @memmove(node.keys[child_index .. node.len - 1], node.keys[child_index + 1 .. node.len]);
                if (comptime @sizeOf(V) != 0) @memmove(node.values[child_index .. node.len - 1], node.values[child_index + 1 .. node.len]);
                if (use_prefix) {
                    @memmove(branch.prefixes[child_index .. node.len - 1], branch.prefixes[child_index + 1 .. node.len]);
                }
            }
            @memmove(branch.children[child_index..node.len], branch.children[child_index + 1 .. node.len + 1]);
            @memmove(branch.counts[child_index..node.len], branch.counts[child_index + 1 .. node.len + 1]);

            branch.children[node.len] = null;
            branch.counts[node.len] = 0;
            node.len -= 1;
            return removed;
        }

        fn detachItemAndRightChildAt(self: *Self, gpa: mem.Allocator, builder: *RangeBuilder, node: *Node, index: usize) !usize {
            _ = self;
            assertUnique(node);
            const branch = node.branch.?;
            const child_index = index + 1;
            const child = branch.children[child_index].?;
            const removed = branch.counts[child_index] + 1;

            try builder.appendEntryThenNode(gpa, Entry.init(node.keys[index], node.values[index]), child);

            if (index + 1 < node.len) {
                if (comptime @sizeOf(K) != 0) @memmove(node.keys[index .. node.len - 1], node.keys[index + 1 .. node.len]);
                if (comptime @sizeOf(V) != 0) @memmove(node.values[index .. node.len - 1], node.values[index + 1 .. node.len]);
                if (use_prefix) {
                    @memmove(branch.prefixes[index .. node.len - 1], branch.prefixes[index + 1 .. node.len]);
                }
            }
            @memmove(branch.children[child_index..node.len], branch.children[child_index + 1 .. node.len + 1]);
            @memmove(branch.counts[child_index..node.len], branch.counts[child_index + 1 .. node.len + 1]);

            branch.children[node.len] = null;
            branch.counts[node.len] = 0;
            node.len -= 1;
            return removed;
        }

        fn deleteRangeChunkFromNode(
            self: *Self,
            gpa: mem.Allocator,
            builder: *RangeBuilder,
            root: *Node,
            root_offset: usize,
            root_index: usize,
            count: usize,
        ) !DeleteRangeChunk {
            var path: Path = .init();
            var node = root;
            var offset = root_offset;
            var index = root_index;

            const deleted: DeleteRangeChunk = level: while (node.branch) |branch| {
                var i: usize = 0;
                var child_offset = offset;
                var child_index = index;
                var found_separator = false;

                while (i < node.len) : (i += 1) {
                    const child_count = branch.counts[i];
                    if (child_index <= child_count) {
                        if (child_index == child_count) {
                            child_offset += child_count;
                            found_separator = true;
                        }
                        break;
                    }
                    child_index -= child_count + 1;
                    child_offset += child_count + 1;
                }

                if (found_separator and node.len > min_items and count > branch.counts[i + 1]) {
                    break :level .{
                        .start = child_offset,
                        .count = try self.detachItemAndRightChildAt(
                            gpa,
                            builder,
                            node,
                            i,
                        ),
                    };
                }

                if (found_separator) {
                    // Reserve first: once the item is out of the tree,
                    // handing it to `builder` must not fail.
                    try builder.pending_items.ensureUnusedCapacity(gpa, 1);
                    const removed = try self.deleteAtFromNode(gpa, node, index);
                    builder.pending_items.appendAssumeCapacity(removed);
                    break :level .{
                        .start = child_offset,
                        .count = 1,
                    };
                }

                var taken: usize = 0;
                var remaining_count = count;
                var chunk: DeleteRangeChunk = .{};
                // Items detached before a failed detach are already owned by
                // `builder` so we must stop counting them.
                errdefer if (chunk.count > 0) {
                    for (path.slice()) |entry| entry.node.branch.?.counts[entry.child] -= chunk.count;
                    self.len -= chunk.count;
                };
                while (child_index == 0 and i < node.len and node.len > min_items and remaining_count > branch.counts[i]) {
                    if (taken == 0) chunk.start = child_offset;
                    const removed = try self.detachChildAndItemAt(gpa, builder, node, i);
                    chunk.count += removed;
                    remaining_count -= removed;
                    taken += 1;
                }

                if (taken > 0) break :level chunk;

                while (child_index > 0 and i < node.len and node.len > min_items and remaining_count > (branch.counts[i] - child_index) + branch.counts[i + 1] + 1) {
                    if (taken == 0) chunk.start = child_offset + branch.counts[i];
                    const removed = try self.detachItemAndRightChildAt(gpa, builder, node, i);
                    chunk.count += removed;
                    remaining_count -= removed;
                    taken += 1;
                }

                if (taken > 0) break :level chunk;

                // we couldn't remove anything at this level. move into child i
                try self.makeUniqueForDelete(gpa, node, i);
                path.push(node, i);
                node = branch.children[i].?;
                offset = child_offset;
                index = child_index;
            } else try deleteRangeFromLeafReturning(
                gpa,
                builder,
                node,
                offset,
                index,
                count,
                path.len,
            );

            self.unwindDelete(gpa, &path, deleted.count);
            return deleted;
        }

        fn deleteRangeChunkFromRoot(self: *Self, gpa: mem.Allocator, builder: *RangeBuilder, index: usize, count: usize) anyerror!DeleteRangeChunk {
            try self.makeUniqueRoot(gpa);
            const deleted = try self.deleteRangeChunkFromNode(
                gpa,
                builder,
                self.root.?,
                0,
                index,
                count,
            );
            self.len -= deleted.count;
            self.collapseRootIfNeeded(gpa);
            return deleted;
        }

        // Pending work for deleteRangePieces. Popped from a LIFO stack, so it
        // is pushed in reverse of the order it must run.
        const RangeWork = union(enum) {
            /// Delete `count` more items starting at the fixed start index.
            range: usize,
            /// A chunk that was already deleted, waiting to be appended to the
            /// output once everything to its left has been appended.
            emit: RangeBuilder,
        };

        // Removes `count` items starting at sorted position `index`, one chunk
        // at a time. A chunk may start after `index`, which leaves a left
        // remainder that must be emitted before it and a right remainder that
        // must be emitted after it. An explicit work stack keeps that order.
        fn deleteRangePieces(self: *Self, gpa: mem.Allocator, builder: *RangeBuilder, index: usize, count: usize) !usize {
            var work: std.ArrayList(RangeWork) = .empty;
            defer work.deinit(gpa);
            // On error, chunks still on the stack were never handed to `builder`.
            errdefer for (work.items) |*item| switch (item.*) {
                .emit => |*pending| pending.releaseOwned(self, gpa),
                .range => {},
            };

            try work.append(gpa, .{ .range = count });
            var removed: usize = 0;
            while (work.pop()) |item| switch (item) {
                .emit => |pending| {
                    var chunk = pending;
                    builder.appendBuilder(gpa, &chunk) catch |err| {
                        chunk.releaseOwned(self, gpa);
                        return err;
                    };
                    chunk.deinit(gpa);
                },
                .range => |range_count| {
                    // Reserve room for the three pushes below first, so that
                    // after the chunk exists nothing can fail and leave it
                    // owned by two places at once.
                    try work.ensureUnusedCapacity(gpa, 3);

                    var chunk = RangeBuilder.init();
                    const deleted = self.deleteRangeChunkFromRoot(gpa, &chunk, index, range_count) catch |err| {
                        chunk.releaseOwned(self, gpa);
                        return err;
                    };
                    // Every pending range lies inside the tree, so each
                    // chunk removes something. Dropping an empty one would
                    // silently shorten the result.
                    std.debug.assert(deleted.count > 0);
                    removed += deleted.count;

                    const end = index + range_count;
                    const deleted_end = deleted.start + deleted.count;
                    if (deleted_end < end) work.appendAssumeCapacity(.{ .range = end - deleted_end });
                    work.appendAssumeCapacity(.{ .emit = chunk });
                    if (deleted.start > index) work.appendAssumeCapacity(.{ .range = deleted.start - index });
                },
            };
            return removed;
        }

        /// Removes and returns the item at sorted position `index`.
        ///
        /// Returns `null` when `index` is out of range.
        pub fn deleteAt(self: *Self, gpa: mem.Allocator, index: usize) !?Entry {
            if (index >= self.len) return null;
            if (index == 0) return self.popFront(gpa);
            if (index == self.len - 1) return self.popBack(gpa);

            try self.makeUniqueRoot(gpa);
            const removed = try self.deleteAtFromNode(gpa, self.root.?, index);
            self.len -= 1;
            self.collapseRootIfNeeded(gpa);
            return removed;
        }

        /// Removes up to `count` items starting at sorted position `index`.
        ///
        /// Ranges past the end are clamped, and empty or out-of-range requests
        /// remove nothing. The returned result lazily owns the removed entries
        /// in sorted order; callers must call `DeleteRangeResult.deinit` unless
        /// they intentionally transfer ownership to a longer-lived allocator.
        pub fn deleteRangeAt(self: *Self, gpa: mem.Allocator, index: usize, count: usize, comptime opts: DeleteRangeOptions) !DeleteRangeResult {
            if (index >= self.len or count == 0) return .{ .removed_count = 0, .chunks = &.{}, .chunk_count = 0 };

            var start = index;
            // Clamp before adding: `index + count` can overflow.
            var end = index + @min(count, self.len - index);
            if (comptime opts.min_exclusive) start += 1;
            if (comptime opts.max_inclusive) end = @min(end + 1, self.len);
            if (end <= start) return .{ .removed_count = 0, .chunks = &.{}, .chunk_count = 0 };

            const limit = end - start;
            var builder = RangeBuilder.init();
            errdefer builder.releaseOwned(self, gpa);

            if (start == 0 and limit == self.len) {
                if (self.root) |root| try builder.appendNode(gpa, root);
                self.root = null;
                self.len = 0;
                return builder.result(gpa, limit);
            }

            const removed = try self.deleteRangePieces(gpa, &builder, start, limit);
            return builder.result(gpa, removed);
        }

        pub fn deleteRangeByRank(self: *Self, gpa: mem.Allocator, min_rank: RankResult, max_rank: RankResult, comptime opts: DeleteRangeOptions) !DeleteRangeResult {
            // Saturating, because a caller may pass any rank, and positions
            // past the end delete nothing.
            var start = min_rank.index;
            if (opts.min_exclusive and min_rank.found) start +|= 1;

            var end = max_rank.index;
            if (opts.max_inclusive and max_rank.found) end +|= 1;

            if (end <= start) return .{ .removed_count = 0, .chunks = &.{}, .chunk_count = 0 };
            return self.deleteRangeAt(gpa, start, end - start, .{});
        }

        pub fn deleteRange(
            self: *Self,
            gpa: mem.Allocator,
            min_key: K,
            min_value: V,
            max_key: K,
            max_value: V,
            comptime opts: DeleteRangeOptions,
        ) !DeleteRangeResult {
            return self.deleteRangeByRank(gpa, self.indexOf(min_key, min_value), self.indexOf(max_key, max_value), opts);
        }

        pub fn deleteRangeKey(
            self: *Self,
            gpa: mem.Allocator,
            min_key: K,
            max_key: K,
            comptime opts: DeleteRangeOptions,
        ) !DeleteRangeResult {
            requireOrderedKeyMode();
            return self.deleteRangeByRank(gpa, self.indexOfKey(min_key), self.indexOfKey(max_key), opts);
        }

        /// Removes every item and releases all nodes owned by this tree.
        pub fn clear(self: *Self, gpa: mem.Allocator) void {
            self.releaseNode(gpa, self.root);
            self.root = null;
            self.len = 0;
        }

        /// Removes every item from sorted position `index` through the end.
        ///
        /// Returns an owned range deletion result.
        pub fn deleteAllAt(self: *Self, gpa: mem.Allocator, index: usize, comptime opts: DeleteRangeOptions) !DeleteRangeResult {
            return self.deleteRangeAt(gpa, index, self.len - @min(index, self.len), opts);
        }

        // Converts a failed internal consistency check into a testable error.
        fn expectInvariant(ok: bool) !void {
            if (!ok) return error.InvariantViolation;
        }

        // Recursively validates ordering, node sizes, leaf depth, and cached
        // subtree counts. Returns the actual number of items under `node`.
        fn checkNode(
            self: *const Self,
            node: *const Node,
            is_root: bool,
            depth: usize,
            leaf_depth: *?usize,
            lower: ?Bound,
            upper: ?Bound,
        ) !usize {
            try expectInvariant(node.len <= max_items);
            try expectInvariant(is_root or node.len >= min_items);
            // The traversal stacks hold `max_height` frames.
            try expectInvariant(depth < max_height);
            // Only `copy` shares nodes, and it marks both trees as copied.
            if (!self.copied) try expectInvariant(node.rc.load(.monotonic) == 0);

            for (0..node.len) |i| {
                const item = Bound{ .key = node.keys[i], .value = node.values[i] };
                if (i > 0) {
                    try expectInvariant(keyCompare(node.keys[i - 1], node.values[i - 1], item.key, item.value) == .lt);
                }
                if (lower) |bound| try expectInvariant(keyCompare(bound.key, bound.value, item.key, item.value) == .lt);
                if (upper) |bound| try expectInvariant(keyCompare(item.key, item.value, bound.key, bound.value) == .lt);
            }

            const branch = node.branch orelse {
                if (leaf_depth.*) |expected| {
                    try expectInvariant(depth == expected);
                } else {
                    leaf_depth.* = depth;
                }
                return node.len;
            };

            // The branch is the one allocated with this node, not another
            // node's, which a whole-struct copy of a Node would leave behind.
            const internal: *const InternalNode = @fieldParentPtr("node", node);
            try expectInvariant(branch == &internal.branch);
            // Slots past the last child stay empty, because cloning and
            // shifting children copy them.
            for (branch.children[node.len + 1 ..], branch.counts[node.len + 1 ..]) |child, count| {
                try expectInvariant(child == null and count == 0);
            }

            var total: usize = node.len;
            for (0..node.len + 1) |i| {
                if (i < node.len and use_prefix) {
                    try expectInvariant(branch.prefixes[i] == keyPrefix(node.keys[i]));
                    // Sorted keys need prefixes that never decrease.
                    if (i > 0) try expectInvariant(branch.prefixes[i - 1] <= branch.prefixes[i]);
                }
                const child = branch.children[i] orelse return error.InvariantViolation;
                const child_lower = if (i == 0) lower else Bound{ .key = node.keys[i - 1], .value = node.values[i - 1] };
                const child_upper = if (i == node.len) upper else Bound{ .key = node.keys[i], .value = node.values[i] };
                const count = try self.checkNode(child, false, depth + 1, leaf_depth, child_lower, child_upper);
                try expectInvariant(branch.counts[i] == count);
                total += count;
            }
            return total;
        }

        // Adds one shared owner reference to a node for copy-on-write sharing.
        fn retainNode(node: ?*Node) void {
            const n = node orelse return;
            const shared = n.rc.fetchAdd(1, .monotonic);
            std.debug.assert(shared != std.math.maxInt(u32));
        }

        // Releases one owner reference. If no shared owner remains, destroys
        // the node and releases its children.
        fn releaseNode(self: *Self, gpa: mem.Allocator, node: ?*Node) void {
            const n = node orelse return;
            if (dropSharedRef(n)) return;
            self.destroyNode(gpa, n);
        }

        /// Returns an O(1) copy-on-write snapshot of this tree.
        ///
        /// The copy shares nodes until either tree mutates, at which point the
        /// mutating path is cloned lazily.
        pub fn copy(self: *Self) Self {
            retainNode(self.root);
            self.copied = true;
            return .{ .root = self.root, .len = self.len, .copied = true };
        }

        // Allocates a private copy of one node. Internal-node children remain
        // shared and have their reference counts incremented.
        fn cloneNode(self: *Self, gpa: mem.Allocator, node: *Node) !*Node {
            const clone = try self.newNode(gpa, node.isLeaf());
            errdefer self.destroyNode(gpa, clone);

            clone.len = 0;
            for (0..node.len) |i| {
                clone.values[i] = try copyValue(gpa, node.values[i]);
                clone.len += 1;
            }
            @memcpy(&clone.keys, &node.keys);

            if (node.branch) |branch| {
                const clone_branch = clone.branch.?;
                if (comptime use_prefix) @memcpy(&clone_branch.prefixes, &branch.prefixes);

                @memcpy(&clone_branch.counts, &branch.counts);
                @memcpy(&clone_branch.children, &branch.children);

                for (0..node.len + 1) |i| retainNode(branch.children[i]);
            }

            return clone;
        }

        // Clones the root when it is shared with another copy-on-write tree.
        pub inline fn makeUniqueRoot(self: *Self, gpa: mem.Allocator) !void {
            if (self.copied) try self.makeUniqueRootSlow(gpa);
        }

        inline fn makeUniqueRootSlow(self: *Self, gpa: mem.Allocator) !void {
            const root = self.root orelse return;
            if (root.rc.load(.monotonic) == 0) return;
            try self.cloneSharedRoot(gpa, root);
        }

        // `noinline` to improve performance of `getMut`
        noinline fn cloneSharedRoot(self: *Self, gpa: mem.Allocator, root: *Node) !void {
            const clone = try self.cloneNode(gpa, root);
            self.releaseNode(gpa, root);
            self.root = clone;
        }

        // Clones an internal child when it is shared with another
        // copy-on-write tree.
        pub inline fn makeUniqueChild(self: *Self, gpa: mem.Allocator, parent: *Node, child_index: usize) !void {
            if (self.copied) try self.makeUniqueChildSlow(gpa, parent, child_index);
        }

        // Clones the child a delete descends into, and the sibling that
        // rebalanceChild borrows from or merges with on the way back up.
        // Cloning both before anything is removed means unwindDelete never
        // allocates, so it can't fail halfway through.
        inline fn makeUniqueForDelete(self: *Self, gpa: mem.Allocator, node: *Node, child_index: usize) !void {
            if (!self.copied) return;
            try self.makeUniqueChildSlow(gpa, node, child_index);
            const sibling = if (child_index == node.len) child_index - 1 else child_index + 1;
            try self.makeUniqueChildSlow(gpa, node, sibling);
        }

        inline fn makeUniqueChildSlow(self: *Self, gpa: mem.Allocator, parent: *Node, child_index: usize) !void {
            const branch = parent.branch.?;
            const child = branch.children[child_index].?;
            if (child.rc.load(.monotonic) == 0) return;
            try self.cloneSharedChild(gpa, branch, child_index, child);
        }

        // `noinline` to improve performance of `getMut`
        noinline fn cloneSharedChild(self: *Self, gpa: mem.Allocator, branch: *Branch, child_index: usize, child: *Node) !void {
            const clone = try self.cloneNode(gpa, child);
            self.releaseNode(gpa, child);
            branch.children[child_index] = clone;
        }

        /// Verifies the tree's internal structure.
        ///
        /// Useful in tests and debug checks. It validates sorted order, B-tree
        /// node size rules, balanced leaf depth, and stored subtree counts.
        pub fn checkInvariants(self: *const Self) !void {
            const root = self.root orelse {
                try expectInvariant(self.len == 0);
                return;
            };

            // An empty tree has no root, and an internal root that loses its
            // last item collapses into its only child.
            try expectInvariant(root.len > 0);
            var leaf_depth: ?usize = null;
            const count = try self.checkNode(root, true, 0, &leaf_depth, null, null);
            try expectInvariant(count == self.len);
        }

        fn keyPrefix(key: K) u64 {
            return key_prefix.?(key);
        }

        /// Frees every node owned by the tree and resets it to empty.
        pub fn deinit(self: *Self, gpa: mem.Allocator) void {
            self.releaseNode(gpa, self.root);
            self.root = null;
            self.len = 0;
        }
    };
}

fn orderTestIntKey(a: isize, b: isize) std.math.Order {
    return std.math.order(a, b);
}

fn testKeyFromInt(comptime T: type, value: usize) T {
    return if (@typeInfo(T) == .float) @floatFromInt(value) else @intCast(value);
}

fn copyTestBytes(gpa: mem.Allocator, value: []const u8) ![]const u8 {
    return try gpa.dupe(u8, value);
}

fn releaseTestBytes(gpa: mem.Allocator, value: []const u8) void {
    gpa.free(value);
}

test "core nodes allocate and deallocate" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const leaf = try tree.newNode(std.testing.allocator, true);
    tree.destroyNode(testing.allocator, leaf);

    tree.root = try tree.newNode(std.testing.allocator, false);
}

test "internal nodes coallocate branch metadata" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();

    const node = try tree.newNode(testing.allocator, false);
    const internal: *IntTree.InternalNode = @fieldParentPtr("node", node);
    try testing.expectEqual(&internal.branch, node.branch.?);

    tree.destroyNode(testing.allocator, node);
}

test "destroyNode releases every value in a full leaf" {
    const ByteTree = Tree(isize, []const u8, .{
        .order = .{ .compare = orderTestIntKey },
        .copy_value = copyTestBytes,
        .release_value = releaseTestBytes,
    });
    var tree = ByteTree.init();

    const node = try tree.newNode(testing.allocator, true);
    for (0..ByteTree.max_items) |i| {
        node.keys[i] = @intCast(i);
        node.values[i] = try std.fmt.allocPrint(testing.allocator, "value-{d}", .{i});
    }
    node.len = ByteTree.max_items;

    tree.destroyNode(testing.allocator, node);
}

test "destroyNode releases the rightmost child of internal nodes" {
    const ByteTree = Tree(isize, []const u8, .{
        .order = .{ .compare = orderTestIntKey },
        .copy_value = copyTestBytes,
        .release_value = releaseTestBytes,
    });
    var tree = ByteTree.init();

    const parent = try tree.newNode(testing.allocator, false);
    const left = try tree.newNode(testing.allocator, true);
    const right = try tree.newNode(testing.allocator, true);

    left.keys[0] = 10;
    left.values[0] = try testing.allocator.dupe(u8, "left");
    left.len = 1;

    right.keys[0] = 30;
    right.values[0] = try testing.allocator.dupe(u8, "right");
    right.len = 1;

    parent.keys[0] = 20;
    parent.values[0] = try testing.allocator.dupe(u8, "parent");
    parent.len = 1;
    parent.branch.?.children[0] = left;
    parent.branch.?.children[1] = right;
    parent.branch.?.counts[0] = ByteTree.subtreeCount(left);
    parent.branch.?.counts[1] = ByteTree.subtreeCount(right);

    tree.destroyNode(testing.allocator, parent);
}

test "node local search returns lower bound" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(std.testing.allocator, true);
    defer tree.destroyNode(std.testing.allocator, node);

    node.keys[0] = 10;
    node.values[0] = -10;
    node.keys[1] = 20;
    node.values[1] = -20;
    node.keys[2] = 30;
    node.values[2] = -30;
    node.len = 3;

    try testing.expectEqual(0, IntTree.searchNode(node, 5, 0).index);
    try testing.expect(IntTree.searchNode(node, 10, 0).found);
    try testing.expectEqual(1, IntTree.searchNode(node, 15, 0).index);
    try testing.expectEqual(3, IntTree.searchNode(node, 40, 0).index);
}

test "linear and binary node searches return matching lower bounds" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(std.testing.allocator, true);
    defer tree.destroyNode(std.testing.allocator, node);

    for ([_]isize{ 10, 20, 30, 40 }, 0..) |key, i| {
        node.keys[i] = key;
        node.values[i] = -key;
    }
    node.len = 4;

    for ([_]struct { key: isize, index: usize, found: bool }{
        .{ .key = 5, .index = 0, .found = false },
        .{ .key = 10, .index = 0, .found = true },
        .{ .key = 15, .index = 1, .found = false },
        .{ .key = 20, .index = 1, .found = true },
        .{ .key = 35, .index = 3, .found = false },
        .{ .key = 40, .index = 3, .found = true },
        .{ .key = 45, .index = 4, .found = false },
    }) |case| {
        const linear = IntTree.searchNodeLinear(node, case.key, {});
        const binary = IntTree.searchNodeBinary(node, case.key, {});

        try testing.expectEqual(case.index, linear.index);
        try testing.expectEqual(case.found, linear.found);
        try testing.expectEqual(case.index, binary.index);
        try testing.expectEqual(case.found, binary.found);
    }
}

test "node searches handle empty nodes" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(std.testing.allocator, true);
    defer tree.destroyNode(std.testing.allocator, node);

    const linear = IntTree.searchNodeLinear(node, 10, {});
    const binary = IntTree.searchNodeBinary(node, 10, {});

    try testing.expectEqual(0, linear.index);
    try testing.expect(!linear.found);
    try testing.expectEqual(0, binary.index);
    try testing.expect(!binary.found);
}

test "auto search mode uses the SIMD read search for 32-bit keys, and for 64-bit keys only with AVX-512" {
    const Int32Tree = Tree(i32, usize, .{});
    const UInt64Tree = Tree(u64, usize, .{});
    const LinearTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey }, .search_mode = .linear });
    const StringTree = Tree([]const u8, usize, .{});

    const avx512 = builtin.cpu.arch.isX86() and std.Target.x86.featureSetHas(builtin.cpu.features, .avx512f);
    try testing.expectEqual((std.simd.suggestVectorLength(i32) orelse 0) >= 4, Int32Tree.useSimdReadSearch());
    try testing.expectEqual(avx512, UInt64Tree.useSimdReadSearch());
    try testing.expect(!LinearTree.useSimdReadSearch());
    try testing.expect(!StringTree.useSimdReadSearch());
}

test "SIMD chunks hold as many keys as fit in one cache line, up to 16" {
    const line: usize = if (builtin.cpu.arch.isAARCH64() and builtin.os.tag.isDarwin()) 128 else 64;
    try testing.expectEqual(16, Tree(u8, usize, .{}).simd_chunk_lanes);
    try testing.expectEqual(16, Tree(i32, usize, .{}).simd_chunk_lanes);
    try testing.expectEqual(line / 8, Tree(u64, usize, .{}).simd_chunk_lanes);
}

test "SIMD node search matches linear search at every node length" {
    inline for (.{ i32, u64, isize, f64, u8 }) |T| {
        const KeyTree = Tree(T, usize, .{});
        var tree = KeyTree.init();
        defer tree.deinit(testing.allocator);

        const node = try tree.newNode(testing.allocator, true);
        defer tree.destroyNode(testing.allocator, node);

        for (0..KeyTree.max_items + 1) |len| {
            // Slots past `len` hold a key below every probe, so a search that
            // counted them would return the wrong index.
            for (&node.keys, 0..) |*key, i| key.* = testKeyFromInt(T, if (i < len) 2 * (i + 1) else 0);
            node.len = @intCast(len);

            // Covers keys below, equal to, between and above the stored keys.
            for (1..2 * len + 4) |probe| {
                const key = testKeyFromInt(T, probe);
                const linear = KeyTree.searchPrimitiveOrderedKeyLinear(node, key);
                const simd = KeyTree.searchPrimitiveOrderedKeySimd(node, key);

                try testing.expectEqual(linear.index, simd.index);
                try testing.expectEqual(linear.found, simd.found);
            }
        }
    }
}

test "auto search mode uses binary search for string and large keys" {
    const LargeKey = [3]usize;
    const orderLargeKey = struct {
        fn order(a: LargeKey, b: LargeKey) std.math.Order {
            return mem.order(usize, &a, &b);
        }
    }.order;
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    const LargeKeyTree = Tree(LargeKey, usize, .{ .order = .{ .compare = orderLargeKey } });
    const StringTree = Tree([]const u8, usize, .{});
    const LinearStringTree = Tree([]const u8, usize, .{ .search_mode = .linear });

    try testing.expect(!IntTree.useBinarySearch());
    try testing.expect(LargeKeyTree.useBinarySearch());
    try testing.expect(StringTree.useBinarySearch());
    try testing.expect(!LinearStringTree.useBinarySearch());
}

test "prefix branch search uses prefixes before full string compare" {
    const StringTree = Tree([]const u8, usize, .{});
    var tree = StringTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(std.testing.allocator, false);
    defer tree.destroyNode(std.testing.allocator, node);

    node.keys[0] = "abcdefgh-010";
    node.values[0] = 10;
    node.keys[1] = "abcdefgh-020";
    node.values[1] = 20;
    node.keys[2] = "ijklmnop-000";
    node.values[2] = 30;
    node.len = 3;
    for (0..node.len) |i| StringTree.setPrefix(node, i);

    const before_collision = StringTree.searchNodeWithPrefix(node, "abcdefgh-005", 0, StringTree.keyPrefix("abcdefgh-005"));
    const collision_match = StringTree.searchNodeWithPrefix(node, "abcdefgh-020", 0, StringTree.keyPrefix("abcdefgh-020"));
    const between_prefixes = StringTree.searchNodeWithPrefix(node, "abcdefgi", 0, StringTree.keyPrefix("abcdefgi"));
    const after_all = StringTree.searchNodeWithPrefix(node, "zzzzzzzz", 0, StringTree.keyPrefix("zzzzzzzz"));

    try testing.expectEqual(0, before_collision.index);
    try testing.expect(!before_collision.found);
    try testing.expectEqual(1, collision_match.index);
    try testing.expect(collision_match.found);
    try testing.expectEqual(2, between_prefixes.index);
    try testing.expect(!between_prefixes.found);
    try testing.expectEqual(3, after_all.index);
    try testing.expect(!after_all.found);
}

test "insertItemAt shifts items inside a leaf" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(testing.allocator, true);
    defer tree.destroyNode(testing.allocator, node);

    IntTree.insertItemAt(node, 0, 20, -20);
    IntTree.insertItemAt(node, 0, 10, -10);
    IntTree.insertItemAt(node, 2, 30, -30);

    try std.testing.expectEqual(3, node.len);
    try std.testing.expectEqual(10, node.keys[0]);
    try std.testing.expectEqual(20, node.keys[1]);
    try std.testing.expectEqual(30, node.keys[2]);
}

test "removeItemAt shifts later items left and returns removed entry" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(testing.allocator, true);
    defer tree.destroyNode(testing.allocator, node);

    node.keys[0] = 10;
    node.values[0] = -10;
    node.keys[1] = 20;
    node.values[1] = -20;
    node.keys[2] = 30;
    node.values[2] = -30;
    node.keys[3] = 40;
    node.values[3] = -40;
    node.len = 4;

    const removed = IntTree.removeItemAt(node, 1);

    try testing.expectEqual(20, removed.key);
    try testing.expectEqual(-20, removed.value);
    try testing.expectEqual(3, node.len);
    try testing.expectEqual(10, node.keys[0]);
    try testing.expectEqual(30, node.keys[1]);
    try testing.expectEqual(40, node.keys[2]);

    const tail = IntTree.removeItemAt(node, 2);

    try testing.expectEqual(40, tail.key);
    try testing.expectEqual(-40, tail.value);
    try testing.expectEqual(2, node.len);
    try testing.expectEqual(10, node.keys[0]);
    try testing.expectEqual(30, node.keys[1]);
}

test "splitNode promotes the median" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(testing.allocator, true);
    tree.root = node;
    for (0..IntTree.max_items) |i| {
        node.keys[i] = @intCast(i);
        node.values[i] = -@as(isize, @intCast(i));
    }
    node.len = IntTree.max_items;

    const split = try tree.splitNode(testing.allocator, node);
    defer tree.destroyNode(testing.allocator, split.right);

    try std.testing.expectEqual(31, node.len);
    try std.testing.expectEqual(31, split.key);
    try std.testing.expectEqual(31, split.right.len);
    try std.testing.expectEqual(32, split.right.keys[0]);
}

test "splitRoot promotes the median into a new root" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(testing.allocator, true);
    tree.root = node;
    for (0..IntTree.max_items) |i| {
        node.keys[i] = @intCast(i);
        node.values[i] = -@as(isize, @intCast(i));
    }
    node.len = IntTree.max_items;

    try tree.splitRoot(testing.allocator);

    const root = tree.root.?;
    const branch = root.branch.?;
    try testing.expectEqual(1, root.len);
    try testing.expectEqual(31, root.keys[0]);
    try testing.expectEqual(node, branch.children[0].?);
    try testing.expectEqual(31, branch.counts[0]);
    try testing.expectEqual(32, branch.children[1].?.keys[0]);
    try testing.expectEqual(31, branch.counts[1]);
}

test "right edge insert splits a full root and updates child counts" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..IntTree.max_items + 1) |i| {
        const key: isize = @intCast(i);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    const root = tree.root.?;
    const branch = root.branch.?;
    try testing.expectEqual(1, root.len);
    try testing.expectEqual(31, root.keys[0]);
    try testing.expectEqual(31, branch.counts[0]);
    try testing.expectEqual(32, branch.counts[1]);
    try testing.expectEqual(IntTree.max_items + 1, tree.len);
    try testing.expectEqual(@as(isize, @intCast(IntTree.max_items)), tree.back().?.key);
    try tree.checkInvariants();
}

test "right edge insert splits a full rightmost child" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const parent = try tree.newNode(testing.allocator, false);
    const left = try tree.newNode(testing.allocator, true);
    const right = try tree.newNode(testing.allocator, true);
    tree.root = parent;

    for (0..31) |i| {
        left.keys[i] = @intCast(i);
        left.values[i] = -@as(isize, @intCast(i));
    }
    left.len = 31;

    for (0..IntTree.max_items) |i| {
        const key: isize = @intCast(32 + i);
        right.keys[i] = key;
        right.values[i] = -key;
    }
    right.len = IntTree.max_items;

    parent.keys[0] = 31;
    parent.values[0] = -31;
    parent.len = 1;
    parent.branch.?.children[0] = left;
    parent.branch.?.children[1] = right;
    parent.branch.?.counts[0] = IntTree.subtreeCount(left);
    parent.branch.?.counts[1] = IntTree.subtreeCount(right);
    tree.len = 95;

    try tree.insertRightEdgeIntoNonFull(testing.allocator, parent, 95, -95);
    tree.len += 1;

    const branch = parent.branch.?;
    try testing.expectEqual(2, parent.len);
    try testing.expectEqual(31, parent.keys[0]);
    try testing.expectEqual(63, parent.keys[1]);
    try testing.expectEqual(31, branch.counts[0]);
    try testing.expectEqual(31, branch.counts[1]);
    try testing.expectEqual(32, branch.counts[2]);
    try testing.expectEqual(95, branch.children[2].?.keys[31]);
    try tree.checkInvariants();
}

test "maxEntry returns greatest entry from leaf and internal nodes" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..150) |i| {
        const key: isize = @intCast(i);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    const root = tree.root.?;
    const max_from_root = IntTree.maxEntry(root);
    try testing.expect(!root.isLeaf());
    try testing.expectEqual(149, max_from_root.key);
    try testing.expectEqual(-149, max_from_root.value);

    const leaf = root.branch.?.children[0].?;
    const max_from_leaf = IntTree.maxEntry(leaf);
    try testing.expect(leaf.isLeaf());
    try testing.expectEqual(30, max_from_leaf.key);
    try testing.expectEqual(-30, max_from_leaf.value);
}

test "deleteFromNode removes matching leaf entries" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const node = try tree.newNode(testing.allocator, true);
    tree.root = node;
    for (0..4) |i| {
        node.keys[i] = @intCast((i + 1) * 10);
        node.values[i] = -@as(isize, @intCast((i + 1) * 10));
    }
    node.len = 4;

    try testing.expectEqual(-20, (try tree.deleteFromNode(testing.allocator, node, 20, 0)).?);
    try testing.expectEqual(3, node.len);
    try testing.expectEqual(10, node.keys[0]);
    try testing.expectEqual(30, node.keys[1]);
    try testing.expectEqual(40, node.keys[2]);
    try testing.expect(try tree.deleteFromNode(testing.allocator, node, 50, 0) == null);
}

test "rotateFromLeft borrows the left sibling maximum through the parent" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const parent = try tree.newNode(testing.allocator, false);
    const left = try tree.newNode(testing.allocator, true);
    const child = try tree.newNode(testing.allocator, true);
    tree.root = parent;

    for (0..32) |i| {
        left.keys[i] = @intCast(i);
        left.values[i] = -@as(isize, @intCast(i));
    }
    left.len = 32;
    for (0..30) |i| {
        child.keys[i] = @intCast(40 + i);
        child.values[i] = -@as(isize, @intCast(40 + i));
    }
    child.len = 30;
    parent.keys[0] = 32;
    parent.values[0] = -32;
    parent.len = 1;
    parent.branch.?.children[0] = left;
    parent.branch.?.children[1] = child;
    parent.branch.?.counts[0] = IntTree.subtreeCount(left);
    parent.branch.?.counts[1] = IntTree.subtreeCount(child);

    IntTree.rotateFromLeft(parent, 1);

    try testing.expectEqual(31, left.len);
    try testing.expectEqual(31, parent.keys[0]);
    try testing.expectEqual(31, child.len);
    try testing.expectEqual(32, child.keys[0]);
    try testing.expectEqual(40, child.keys[1]);
    try testing.expectEqual(IntTree.subtreeCount(left), parent.branch.?.counts[0]);
    try testing.expectEqual(IntTree.subtreeCount(child), parent.branch.?.counts[1]);
}

test "rotateFromRight borrows the right sibling minimum through the parent" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const parent = try tree.newNode(testing.allocator, false);
    const child = try tree.newNode(testing.allocator, true);
    const right = try tree.newNode(testing.allocator, true);
    tree.root = parent;

    for (0..30) |i| {
        child.keys[i] = @intCast(i);
        child.values[i] = -@as(isize, @intCast(i));
    }
    child.len = 30;
    for (0..32) |i| {
        right.keys[i] = @intCast(31 + i);
        right.values[i] = -@as(isize, @intCast(31 + i));
    }
    right.len = 32;
    parent.keys[0] = 30;
    parent.values[0] = -30;
    parent.len = 1;
    parent.branch.?.children[0] = child;
    parent.branch.?.children[1] = right;
    parent.branch.?.counts[0] = IntTree.subtreeCount(child);
    parent.branch.?.counts[1] = IntTree.subtreeCount(right);

    IntTree.rotateFromRight(parent, 0);

    try testing.expectEqual(31, child.len);
    try testing.expectEqual(30, child.keys[30]);
    try testing.expectEqual(31, parent.keys[0]);
    try testing.expectEqual(31, right.len);
    try testing.expectEqual(32, right.keys[0]);
    try testing.expectEqual(IntTree.subtreeCount(child), parent.branch.?.counts[0]);
    try testing.expectEqual(IntTree.subtreeCount(right), parent.branch.?.counts[1]);
}

test "mergeChildren joins adjacent leaves and removes the separator" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const parent = try tree.newNode(testing.allocator, false);
    const left = try tree.newNode(testing.allocator, true);
    const right = try tree.newNode(testing.allocator, true);
    tree.root = parent;

    for (0..31) |i| {
        left.keys[i] = @intCast(i);
        left.values[i] = -@as(isize, @intCast(i));
        right.keys[i] = @intCast(32 + i);
        right.values[i] = -@as(isize, @intCast(32 + i));
    }
    left.len = 31;
    right.len = 31;
    parent.keys[0] = 31;
    parent.values[0] = -31;
    parent.len = 1;
    parent.branch.?.children[0] = left;
    parent.branch.?.children[1] = right;
    parent.branch.?.counts[0] = IntTree.subtreeCount(left);
    parent.branch.?.counts[1] = IntTree.subtreeCount(right);

    tree.mergeChildren(testing.allocator, parent, 0);

    try testing.expectEqual(0, parent.len);
    try testing.expectEqual(left, parent.branch.?.children[0].?);
    try testing.expect(parent.branch.?.children[1] == null);
    try testing.expectEqual(63, left.len);
    for (0..63) |i| {
        try testing.expectEqual(@as(isize, @intCast(i)), left.keys[i]);
        try testing.expectEqual(-@as(isize, @intCast(i)), left.values[i]);
    }
    try testing.expectEqual(63, parent.branch.?.counts[0]);
}

test "rebalanceChild merges siblings when their items fit" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    const parent = try tree.newNode(testing.allocator, false);
    const left = try tree.newNode(testing.allocator, true);
    const child = try tree.newNode(testing.allocator, true);
    tree.root = parent;

    for (0..32) |i| {
        left.keys[i] = @intCast(i);
        left.values[i] = -@as(isize, @intCast(i));
    }
    left.len = 32;
    for (0..30) |i| {
        child.keys[i] = @intCast(33 + i);
        child.values[i] = -@as(isize, @intCast(33 + i));
    }
    child.len = 30;
    parent.keys[0] = 32;
    parent.values[0] = -32;
    parent.len = 1;
    parent.branch.?.children[0] = left;
    parent.branch.?.children[1] = child;
    parent.branch.?.counts[0] = IntTree.subtreeCount(left);
    parent.branch.?.counts[1] = IntTree.subtreeCount(child);
    tree.len = 63;

    tree.rebalanceChild(testing.allocator, parent, 1);

    try testing.expectEqual(0, parent.len);
    try testing.expectEqual(63, left.len);
    try testing.expect(parent.branch.?.children[1] == null);
    try testing.expectEqual(63, parent.branch.?.counts[0]);
}

test "fitsBetween validates index neighbors" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    try testing.expect(tree.fitsBetween(0, 10, 100));

    try testing.expect(try tree.insert(testing.allocator, 10, 100));
    try testing.expect(try tree.insert(testing.allocator, 20, 200));
    try testing.expect(try tree.insert(testing.allocator, 30, 300));

    try testing.expect(tree.fitsBetween(0, 5, 50));
    try testing.expect(!tree.fitsBetween(0, 10, 1000));
    try testing.expect(tree.fitsBetween(1, 15, 150));
    try testing.expect(!tree.fitsBetween(1, 5, 50));
    try testing.expect(!tree.fitsBetween(1, 30, 3000));
    try testing.expect(tree.fitsBetween(3, 40, 400));
    try testing.expect(!tree.fitsBetween(3, 25, 250));
}

test "replaceAt updates leaf and internal positions without reordering" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..150) |i| {
        const key: isize = @intCast(i * 10);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    const first = (try tree.replaceAt(testing.allocator, 0, -5, 5)).?;
    try testing.expectEqual(0, first.key);
    try testing.expectEqual(150, tree.len);
    try testing.expectEqual(-5, tree.getAt(0).?.key);

    const separator = (try tree.replaceAt(testing.allocator, 32, 315, -315)).?;
    try testing.expectEqual(320, separator.key);
    try testing.expectEqual(315, tree.getAt(32).?.key);
    try testing.expect(!tree.indexOf(320, 0).found);
    try testing.expectEqual(-315, tree.get(315, 0).?);

    const last_index = tree.len - 1;
    const last = (try tree.replaceAt(testing.allocator, last_index, 2000, -2000)).?;
    try testing.expectEqual(1490, last.key);
    try testing.expectEqual(2000, tree.getAt(last_index).?.key);

    try testing.expect((try tree.replaceAt(testing.allocator, 1, -5, 0)) == null);
    try testing.expect((try tree.replaceAt(testing.allocator, 1, 315, 0)) == null);
    try testing.expect((try tree.replaceAt(testing.allocator, tree.len, 3000, 0)) == null);
    try testing.expectEqual(150, tree.len);
    try tree.checkInvariants();
}

test "replaceAt refreshes prefixes for internal string keys" {
    const StringTree = Tree([]const u8, usize, .{});
    var tree = StringTree.init();
    defer tree.deinit(testing.allocator);

    var keys: [150][7]u8 = undefined;
    for (0..keys.len) |i| {
        const key = try std.fmt.bufPrint(&keys[i], "key-{d:0>3}", .{i});
        try testing.expect(try tree.insert(testing.allocator, key, i));
    }

    const replaced = (try tree.replaceAt(testing.allocator, 31, "key-031a", 3100)).?;
    try testing.expectEqualStrings("key-031", replaced.key);
    try testing.expectEqualStrings("key-031a", tree.getAt(31).?.key);
    try tree.checkInvariants();
}

test "deleteAt removes leaf separator and edge entries" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..200) |i| {
        const key: isize = @intCast(i);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    const separator = (try tree.deleteAt(testing.allocator, 31)).?;
    try testing.expectEqual(31, separator.key);
    try testing.expectEqual(-31, separator.value);
    try testing.expectEqual(199, tree.len);
    try testing.expect(!tree.indexOf(31, 0).found);
    try testing.expectEqual(32, tree.getAt(31).?.key);

    const first = (try tree.deleteAt(testing.allocator, 0)).?;
    try testing.expectEqual(0, first.key);
    try testing.expectEqual(1, tree.front().?.key);

    const last = (try tree.deleteAt(testing.allocator, tree.len - 1)).?;
    try testing.expectEqual(199, last.key);
    try testing.expectEqual(198, tree.back().?.key);

    var expected: isize = 1;
    for (0..tree.len) |i| {
        if (expected == 31) expected += 1;
        try testing.expectEqual(expected, tree.getAt(i).?.key);
        expected += 1;
    }
    try testing.expect((try tree.deleteAt(testing.allocator, tree.len)) == null);
    try tree.checkInvariants();
}

test "deleteAt collapses the root after removing every item" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..70) |i| {
        const key: isize = @intCast(i);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    for (0..70) |i| {
        const removed = (try tree.deleteAt(testing.allocator, 0)).?;
        try testing.expectEqual(@as(isize, @intCast(i)), removed.key);
        try tree.checkInvariants();
    }

    try testing.expectEqual(0, tree.len);
    try testing.expect(tree.root == null);
    try testing.expect((try tree.deleteAt(testing.allocator, 0)) == null);
}

test "replaceAt and deleteAt clone copy-on-write paths" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..150) |i| {
        const key: isize = @intCast(i * 10);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    var copy = tree.copy();
    defer copy.deinit(testing.allocator);

    const replaced = (try copy.replaceAt(testing.allocator, 40, 405, -405)).?;
    try testing.expectEqual(400, replaced.key);
    try testing.expectEqual(400, tree.getAt(40).?.key);
    try testing.expectEqual(405, copy.getAt(40).?.key);

    const removed = (try copy.deleteAt(testing.allocator, 40)).?;
    try testing.expectEqual(405, removed.key);
    try testing.expectEqual(150, tree.len);
    try testing.expectEqual(149, copy.len);
    try testing.expectEqual(400, tree.getAt(40).?.key);
    try testing.expectEqual(410, copy.getAt(40).?.key);

    try tree.checkInvariants();
    try copy.checkInvariants();
}

test "copy retains the root until both trees release it" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    try testing.expect(try tree.insert(testing.allocator, 10, 100));
    const root = tree.root.?;
    try testing.expectEqual(0, root.rc.load(.monotonic));

    var copy = tree.copy();
    defer copy.deinit(testing.allocator);

    try testing.expectEqual(root, copy.root.?);
    try testing.expectEqual(1, root.rc.load(.monotonic));

    copy.clear(testing.allocator);
    try testing.expectEqual(0, root.rc.load(.monotonic));
    try testing.expectEqual(100, tree.get(10, 0).?);
}

test "makeUniqueRoot clones a retained root" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    try testing.expect(try tree.insert(testing.allocator, 10, 100));
    const original_root = tree.root.?;

    var copy = tree.copy();
    defer copy.deinit(testing.allocator);

    try copy.makeUniqueRoot(testing.allocator);

    try testing.expectEqual(original_root, tree.root.?);
    try testing.expect(copy.root.? != original_root);
    try testing.expectEqual(0, original_root.rc.load(.monotonic));
    try testing.expectEqual(100, tree.get(10, 0).?);
    try testing.expectEqual(100, copy.get(10, 0).?);
}

test "makeUniqueRoot deep copies owned values" {
    const ByteTree = Tree(isize, []const u8, .{
        .order = .{ .compare = orderTestIntKey },
        .copy_value = copyTestBytes,
        .release_value = releaseTestBytes,
    });
    var tree = ByteTree.init();
    defer tree.deinit(testing.allocator);

    const value = try testing.allocator.dupe(u8, "owned value");
    try testing.expect(try tree.insert(testing.allocator, 10, value));

    var copy = tree.copy();
    defer copy.deinit(testing.allocator);

    try copy.makeUniqueRoot(testing.allocator);

    const original_value = tree.get(10, "").?;
    const copied_value = copy.get(10, "").?;
    try testing.expectEqualStrings("owned value", original_value);
    try testing.expectEqualStrings("owned value", copied_value);
    try testing.expect(original_value.ptr != copied_value.ptr);
}

test "makeUniqueRoot retains the rightmost child" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..150) |i| {
        const key: isize = @intCast(i);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    const original_root = tree.root.?;
    const rightmost_index = original_root.len;
    const original_rightmost = original_root.branch.?.children[rightmost_index].?;

    var copy = tree.copy();
    defer copy.deinit(testing.allocator);
    try copy.makeUniqueRoot(testing.allocator);

    try testing.expectEqual(original_rightmost, copy.root.?.branch.?.children[rightmost_index].?);
    try testing.expect(original_rightmost.rc.load(.monotonic) > 0);
}

test "makeUniqueChild clones a retained child" {
    const IntTree = Tree(isize, isize, .{ .order = .{ .compare = orderTestIntKey } });
    var tree = IntTree.init();
    defer tree.deinit(testing.allocator);

    for (0..150) |i| {
        const key: isize = @intCast(i);
        try testing.expect(try tree.insert(testing.allocator, key, -key));
    }

    const original_root = tree.root.?;
    const original_child = original_root.branch.?.children[0].?;

    var copy = tree.copy();
    defer copy.deinit(testing.allocator);
    try copy.makeUniqueRoot(testing.allocator);

    try testing.expectEqual(original_child, copy.root.?.branch.?.children[0].?);
    try testing.expect(original_child.rc.load(.monotonic) > 0);

    try copy.makeUniqueChild(testing.allocator, copy.root.?, 0);

    try testing.expectEqual(original_child, tree.root.?.branch.?.children[0].?);
    try testing.expect(copy.root.?.branch.?.children[0].? != original_child);
    try testing.expectEqual(0, original_child.rc.load(.monotonic));
}

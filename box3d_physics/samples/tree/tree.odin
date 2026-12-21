// Port of box3d/samples/sample_tree.cpp
//
// The tree files are read with core:os, so this package is not built for the web.
#+build !js
package box3d_sample_tree

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import b3 "vendor:box3d"
import b3o "../.."

TREE_FILE_COUNT :: 3
TEST_COUNT :: 1024
// Largest data file has 4221 boxes; a saved tree may have more leaves, those are not tracked for highlighting
MAX_PROXIES :: 8192
// The node pool of a tree of MAX_PROXIES leaves (two nodes per leaf pair, rounded up with the growth of the pool)
MAX_NODES :: 1 << 15
SAVE_FILE_NAME :: "tree.dt"
DATA_DIR :: #directory + "../../data/trees/"

FileConfig :: struct {
    scale: f32,
    z_up: bool,
}

Proxy :: struct {
    aabb: b3.AABB,
    proxy_id: i32,
    query_time_stamp: i32,
    ray_time_stamp: i32,
}

Ray :: struct {
    origin, translation: b3.Vec3,
}

QueueItem :: struct {
    pair: i32,
    depth: i32,
}

@(private = "file")
file_names: [TREE_FILE_COUNT]string = {"bounds01", "bounds02", "bounds03"}
@(private = "file")
config: [TREE_FILE_COUNT]FileConfig = {{1, false}, {1, false}, {0.01, false}}
@(private = "file")
file_index: i32

// The C++ keeps an unordered_map keyed by user data, which is the file order: an array does the same
@(private = "file")
proxies: [MAX_PROXIES]Proxy
@(private = "file")
proxy_count: int
@(private = "file")
depths: [MAX_NODES]u16
@(private = "file")
queue: [MAX_NODES]QueueItem
@(private = "file")
tree: b3.DynamicTree
@(private = "file")
rays: [TEST_COUNT]Ray
@(private = "file")
overlap_queries: [TEST_COUNT]b3.AABB
@(private = "file")
closest_point_queries: [TEST_COUNT]b3.Sphere
@(private = "file")
closest_point: b3.Vec3
@(private = "file")
area_ratio, ray_time, overlap_time, closest_time, build_time, draw_distance, load_scale: f32
@(private = "file")
test_index, time_stamp, draw_level, height: i32
@(private = "file")
have_closest, do_overlap, do_closest, do_ray: bool

@(init)
register_tree :: proc "contextless" () {
    // not ported: HasSolverControls() == false (the host always shows the world settings)
    b3o.RegisterSample({category = "Tree", name = "Benchmark", create = create, render = render, controls = controls, step = step, destroy = destroy})
}

// vendor: the tree of this Box3D keeps one node per box with child indices and flags (no sibling pairs, no flag index), so a node is
// live when it is allocated and the user data sits in the leaf itself.
@(private = "file")
tree_is_leaf :: proc(node: ^b3.TreeNode) -> bool {
    return .leafNode in node.flags
}

@(private = "file")
tree_is_empty :: proc(node: ^b3.TreeNode) -> bool {
    return .allocatedNode not_in node.flags
}

@(private = "file")
node_count :: proc() -> int {
    return min(int(tree.nodeCapacity), MAX_NODES)
}

create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 45, 250, b3.Vec3_zero)
    }

    file_index = 0
    closest_point = b3.Vec3_zero
    time_stamp = 1
    draw_level = -1
    do_overlap = false
    do_closest = false
    do_ray = false
    test_index = 0
    ray_time = 0
    overlap_time = 0
    closest_time = 0
    have_closest = false
    build_time = 0
    area_ratio = 0
    draw_distance = 1
    load_scale = 1
    height = 0
    tree = {}
    proxy_count = 0
    rays = {}
    overlap_queries = {}
    closest_point_queries = {}

    create_tree()
}

destroy :: proc(ctx: ^b3o.SampleContext) {
    if tree.nodeCapacity > 0 {
        b3.DynamicTree_Destroy(&tree)
        tree = {}
    }
}

// Breadth-first search to compute node depth values, 0 at the root. Nodes that are not reached keep the depth 0xFFFF.
@(private = "file")
compute_depths :: proc() -> i32 {
    if tree.nodes == nil || tree.proxyCount == 0 || tree.nodeCapacity > MAX_NODES {
        return 0
    }

    nodes: [^]b3.TreeNode = tree.nodes
    for i in 0 ..< node_count() {
        depths[i] = 0xFFFF
    }

    root: i32 = tree.root
    depths[root] = 0
    front: int = 0
    back: int = 0
    queue[back] = {root, 0}
    back += 1

    depth: i32 = 0
    for back > front {
        item: QueueItem = queue[front]
        front += 1
        depth = max(depth, item.depth)

        node: ^b3.TreeNode = &nodes[item.pair]
        if tree_is_leaf(node) {
            continue
        }

        children: [2]i32 = {node.children.child1, node.children.child2}
        for child in children {
            depths[child] = u16(item.depth + 1)
            assert(back < MAX_NODES)
            queue[back] = {child, item.depth + 1}
            back += 1
        }
    }

    return depth
}

@(private = "file")
reset_tree :: proc() {
    if tree.nodeCapacity > 0 {
        b3.DynamicTree_Destroy(&tree)
        tree = {}
    }
    proxy_count = 0
}

@(private = "file")
create_tree :: proc() {
    reset_tree()

    tree = b3.DynamicTree_Create(512)

    path_buffer: [256]byte
    file_path: string = fmt.bprintf(path_buffer[:], "%s%s.txt", DATA_DIR, file_names[file_index])
    scale: f32 = config[file_index].scale
    z_up: bool = config[file_index].z_up

    data, err := os.read_entire_file(file_path, context.temp_allocator)
    if err != nil {
        fmt.eprintfln("Failed to open '%s'", file_path)
        return
    }
    defer delete(data, context.temp_allocator)

    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        fields: [6]f32
        field_count: int = 0
        trimmed: string = strings.trim_left(line, " \t")
        if len(trimmed) == 0 || trimmed[0] == '#' {
            continue
        }
        rest: string = trimmed
        for field in strings.fields_iterator(&rest) {
            if field_count == 6 {
                break
            }
            value, ok := strconv.parse_f32(field)
            if !ok {
                break
            }
            fields[field_count] = value
            field_count += 1
        }
        if field_count != 6 {
            fmt.eprintfln("Skipping malformed line: %s", line)
            continue
        }
        if proxy_count == MAX_PROXIES {
            break
        }

        rec: Proxy
        if z_up {
            rec.aabb.lowerBound = {scale * fields[0], scale * fields[2], scale * fields[1]}
            rec.aabb.upperBound = {scale * fields[3], scale * fields[5], scale * fields[4]}
        } else {
            rec.aabb.lowerBound = {scale * fields[0], scale * fields[1], scale * fields[2]}
            rec.aabb.upperBound = {scale * fields[3], scale * fields[4], scale * fields[5]}
        }

        // not ported: the max area printf of the C++ (it is a debug print)
        proxies[proxy_count] = rec
        proxy_count += 1
    }

    if proxy_count == 0 {
        return
    }

    ticks: u64 = b3.GetTicks()
    for i in 0 ..< proxy_count {
        // Arbitrary category bits to ensure correctness
        proxies[i].proxy_id = b3.DynamicTree_CreateProxy(&tree, proxies[i].aabb, 1, u64(i))
        proxies[i].query_time_stamp = 0
        proxies[i].ray_time_stamp = 0
    }

    build_time = b3.GetMilliseconds(ticks)
    b3.DynamicTree_Validate(tree)
    area_ratio = b3.DynamicTree_GetAreaRatio(tree)

    height = compute_depths()
    draw_level = -1

    generate()
}

@(private = "file")
load_tree :: proc() {
    reset_tree()

    tree = b3.DynamicTree_Load(SAVE_FILE_NAME, load_scale)

    // A missing or stale save file loads as an empty tree, which has no root to walk
    if tree.nodes == nil || tree.proxyCount == 0 {
        fmt.eprintfln("Failed to load tree '%s'", SAVE_FILE_NAME)
        height = 0
        draw_level = -1
        build_time = 0
        area_ratio = 0
        return
    }

    for i in 0 ..< node_count() {
        node: ^b3.TreeNode = &tree.nodes[i]
        if !tree_is_leaf(node) || tree_is_empty(node) {
            continue
        }

        proxy: Proxy
        proxy.aabb = node.aabb
        proxy.proxy_id = i32(i)
        user_data: u64 = node.userData
        if user_data < MAX_PROXIES {
            proxies[user_data] = proxy
            proxy_count = max(proxy_count, int(user_data) + 1)
        }
    }

    build_time = 0
    b3.DynamicTree_Validate(tree)
    area_ratio = b3.DynamicTree_GetAreaRatio(tree)

    height = compute_depths()
    draw_level = -1

    generate()
}

@(private = "file")
proxy_of :: proc "contextless" (user_data: u64) -> ^Proxy {
    // a user data beyond the table (a saved tree with more leaves) goes to the last slot instead of crashing in a callback
    return &proxies[min(user_data, MAX_PROXIES - 1)]
}

@(private = "file")
ray_callback :: proc "c" (#by_ptr input: b3.RayCastInput, proxy_id: i32, user_data: u64, user_context: rawptr) -> f32 {
    proxy_of(user_data).ray_time_stamp = time_stamp
    return 1
}

@(private = "file")
query_callback :: proc "c" (proxy_id: i32, user_data: u64, user_context: rawptr) -> bool {
    proxy_of(user_data).query_time_stamp = time_stamp
    return true
}

@(private = "file")
closest_point_callback :: proc "c" (min_distance_squared: f32, proxy_id: i32, user_data: u64, user_context: rawptr) -> f32 {
    proxy: ^Proxy = proxy_of(user_data)
    proxy.query_time_stamp = time_stamp
    query_point: b3.Vec3 = closest_point_queries[test_index].center
    closest: b3.Vec3 = b3.ClosestPointToAABB(query_point, proxy.aabb)
    distance_squared: f32 = b3.DistanceSquared(query_point, closest)
    if distance_squared < min_distance_squared {
        closest_point = closest
        have_closest = true
    }
    return distance_squared
}

@(private = "file")
generate :: proc() {
    // the C++ seeds rand with 42; the framework generator is reset instead so the scene is the same each time
    b3o.RandomReset()

    bounds: b3.AABB = tree.nodes[0].aabb
    extents: b3.Vec3 = b3.AABB_Extents(bounds)
    radius: f32 = (extents.x + extents.y + extents.z) / 3

    for i in 0 ..< TEST_COUNT {
        rays[i].origin = b3o.RandomVec3(bounds.lowerBound, bounds.upperBound)

        end: b3.Vec3 = b3o.RandomVec3(bounds.lowerBound, bounds.upperBound)
        rays[i].translation = end - rays[i].origin

        s: f32 = b3o.RandomFloatRange(0.01, 0.2)
        c: b3.Vec3 = b3o.RandomVec3(bounds.lowerBound, bounds.upperBound)
        p1: b3.Vec3 = c - s * extents
        p2: b3.Vec3 = c + s * extents

        overlap_queries[i].lowerBound = {min(p1.x, p2.x), min(p1.y, p2.y), min(p1.z, p2.z)}
        overlap_queries[i].upperBound = {max(p1.x, p2.x), max(p1.y, p2.y), max(p1.z, p2.z)}

        closest_point_queries[i] = {center = c, radius = s * radius}
    }
}

@(private = "file")
run_closest_query :: proc() {
    point: b3.Vec3 = closest_point_queries[test_index].center
    radius: f32 = closest_point_queries[test_index].radius
    distance_squared: f32 = radius * radius
    closest_point = point
    have_closest = false
    _ = b3.DynamicTree_QueryClosest(tree, point, b3.DEFAULT_MASK_BITS, false, closest_point_callback, nil, &distance_squared)
}

@(private = "file")
profile :: proc() {
    ticks: u64 = b3.GetTicks()
    for i in 0 ..< TEST_COUNT {
        input: b3.RayCastInput = {rays[i].origin, rays[i].translation, 1}
        _ = b3.DynamicTree_RayCast(tree, input, b3.DEFAULT_MASK_BITS, false, ray_callback, nil)
    }
    ray_time = b3.GetMillisecondsAndReset(&ticks)

    for i in 0 ..< TEST_COUNT {
        _ = b3.DynamicTree_Query(tree, overlap_queries[i], b3.DEFAULT_MASK_BITS, false, query_callback, nil)
    }
    overlap_time = b3.GetMilliseconds(ticks)

    saved_index: i32 = test_index
    for i in 0 ..< TEST_COUNT {
        test_index = i32(i)
        run_closest_query()
    }
    test_index = saved_index

    closest_time = b3.GetMilliseconds(ticks)
}

controls :: proc(ctx: ^b3o.SampleContext) {
    if tree.proxyCount == 0 {
        return
    }
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiCombo(ui, "File", &file_index, file_names[:]) {
        create_tree()
    }

    if b3o.UiButton(ui, "Top Down") {
        ticks: u64 = b3.GetTicks()
        _ = b3.DynamicTree_Rebuild(&tree, true)
        build_time = b3.GetMilliseconds(ticks)
        area_ratio = b3.DynamicTree_GetAreaRatio(tree)
        height = compute_depths()
    }

    b3o.UiSpace(ui)

    _ = b3o.UiCheckbox(ui, "Ray Cast", &do_ray)
    _ = b3o.UiCheckbox(ui, "Overlap", &do_overlap)
    _ = b3o.UiCheckbox(ui, "Closet Point", &do_closest)

    if b3o.UiButton(ui, "Profile") {
        profile()
    }

    _ = b3o.UiSliderInt(ui, "Test", &test_index, 0, TEST_COUNT - 1)
    _ = b3o.UiSliderInt(ui, "Level", &draw_level, -1, height)
    _ = b3o.UiSlider(ui, "Kilometers", &draw_distance, 0.5, 20)

    if b3o.UiButton(ui, "Save") {
        b3.DynamicTree_Save(tree, SAVE_FILE_NAME)
    }

    if b3o.UiButton(ui, "Load") {
        load_tree()
    }

    _ = b3o.UiSlider(ui, "Load Scale", &load_scale, 0.01, 1)
}

step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if tree.proxyCount == 0 {
        return
    }

    time_stamp += 1

    if do_ray {
        ray: Ray = rays[test_index]
        input: b3.RayCastInput = {ray.origin, ray.translation, 1}
        _ = b3.DynamicTree_RayCast(tree, input, b3.DEFAULT_MASK_BITS, false, ray_callback, nil)
    }

    if do_overlap {
        _ = b3.DynamicTree_Query(tree, overlap_queries[test_index], b3.DEFAULT_MASK_BITS, false, query_callback, nil)
    }

    if do_closest {
        run_closest_query()
    }
}

render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes(b3.Transform_identity, 2)

    if tree.proxyCount == 0 {
        return
    }

    // The stats of DrawControls in the C++ are text lines of the view
    b3o.DrawTextLine(ctx, "leaves = %d, height = %d, area = %g", tree.proxyCount, height, area_ratio)
    b3o.DrawTextLine(ctx, "build time = %g ms", build_time)
    b3o.DrawTextLine(ctx, "total: ray = %g ms, overlap = %g ms, closest = %g ms", ray_time, overlap_time, closest_time)
    s: f32 = 1000.0 / TEST_COUNT
    b3o.DrawTextLine(ctx, "ave: ray = %g us, overlap = %g us, closest = %g us", s * ray_time, s * overlap_time, s * closest_time)

    cp: b3.Vec3 = ctx.camera.eye
    nodes: [^]b3.TreeNode = tree.nodes
    dist_squared: f32 = draw_distance * draw_distance * 1000 * 1000

    if draw_level >= 0 {
        level_colors: [20]b3.HexColor = {
            .AliceBlue, .AntiqueWhite, .Aqua, .Aquamarine, .Azure,
            .Beige, .Bisque, .BlanchedAlmond, .Blue, .BlueViolet,
            .Brown, .Burlywood, .CadetBlue, .Chartreuse, .Chocolate,
            .Coral, .CornflowerBlue, .Cornsilk, .Crimson, .Cyan,
        }

        for i in 0 ..< node_count() {
            node: ^b3.TreeNode = &nodes[i]
            if depths[i] == 0xFFFF || i32(depths[i]) != draw_level || tree_is_empty(node) {
                continue
            }

            c: b3.Vec3 = b3.AABB_Center(node.aabb)
            d: b3.Vec3 = cp - c
            if draw_level < 10 || b3.Dot(d, d) < dist_squared {
                b3o.DrawBounds(node.aabb, 0, b3o.MakeColor(level_colors[draw_level % 20]))
            }
        }
    } else {
        // Live leaves only. A mark on a leaf says its ancestors still need a refit, the leaf box itself is already current, so moved
        // leaves still draw.
        for i in 0 ..< node_count() {
            node: ^b3.TreeNode = &nodes[i]

            if tree_is_empty(node) || !tree_is_leaf(node) {
                continue
            }

            c: b3.Vec3 = b3.AABB_Center(node.aabb)
            d: b3.Vec3 = cp - c
            if b3.Dot(d, d) > dist_squared {
                continue
            }

            proxy: ^Proxy = proxy_of(node.userData)
            if proxy.query_time_stamp == time_stamp || proxy.ray_time_stamp == time_stamp {
                b3o.DrawBounds(node.aabb, 0, b3o.MakeColor(.LightGray))
            } else {
                b3o.DrawBounds(node.aabb, 0, b3o.MakeColor(.LightBlue))
            }
        }
    }

    if do_ray {
        ray: Ray = rays[test_index]
        b3o.DrawLine(ray.origin, ray.origin + ray.translation, b3o.MakeColor(.Red))
    }

    if do_overlap {
        b3o.DrawBounds(overlap_queries[test_index], 0, b3o.MakeColor(.Red))
    }

    if do_closest {
        b3o.DrawSolidSphere(b3.Transform_identity, closest_point_queries[test_index], b3o.MakeColor(.Cyan))
        if have_closest {
            b3o.DrawPoint(closest_point, 15, b3o.MakeColor(.Orange))
        }
    }
}

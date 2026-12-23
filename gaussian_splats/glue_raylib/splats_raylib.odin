package splats_raylib

// Draws splats with raylib the way null3D does (`packages/splats/src/splats.wgsl`): ONE instanced draw of a quad, the sorted splats are the
// instances (centre and the three axes of the factored covariance as the instance matrix, colour in its last row), and the vertex shader
// repeats `SplatProject` (EWA: camera rotation, perspective Jacobian, 0.3 low pass, closed form ellipse) to span the quad along the screen
// ellipse; the pixel shader is the falloff of `ProjectedAlpha`. The CPU only projects for the depth sort (SplatsProject + SplatsSort) and
// culling, then hands over `Splat`s in order. The picture goes into the current target in pixels of the `View` (y down), no raylib camera.
//
// Limits: one blend (alpha over, no depth test), the picture must be drawn into a target of the View's size; instance data is uploaded
// every frame (64 bytes a splat).

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import splats "../"

VERTEX :: `#version 330
in vec3 vertexPosition;
in vec2 vertexTexCoord;
in mat4 instanceTransform;
uniform vec3 rot0;
uniform vec3 rot1;
uniform vec3 rot2;
uniform vec3 shift;
uniform vec4 lens;   // focal x, focal y (negative: screen y is down), width, height
out vec2 corner;
flat out vec4 colour;
void main() {
    vec3 axis0 = instanceTransform[0].xyz;
    vec3 axis1 = instanceTransform[1].xyz;
    vec3 axis2 = instanceTransform[2].xyz;
    vec3 centre = instanceTransform[3].xyz;
    colour = vec4(instanceTransform[0].w, instanceTransform[1].w, instanceTransform[2].w, instanceTransform[3].w);
    corner = vertexTexCoord * 2.0 - 1.0;
    vec3 t = vec3(dot(rot0, centre), dot(rot1, centre), dot(rot2, centre)) + shift;
    if (t.z < 1e-4) {
        gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
        return;
    }
    vec2 focal = lens.xy;
    vec2 size = lens.zw;
    vec2 limit = 1.3 * size * 0.5 / abs(focal);
    float x = clamp(t.x / t.z, -limit.x, limit.x) * t.z;
    float y = clamp(t.y / t.z, -limit.y, limit.y) * t.z;
    float iz = 1.0 / t.z;
    vec3 row0 = vec3(focal.x * iz, 0.0, -focal.x * x * iz * iz);
    vec3 row1 = vec3(0.0, focal.y * iz, -focal.y * y * iz * iz);
    vec3 m0 = vec3(dot(rot0, axis0), dot(rot1, axis0), dot(rot2, axis0));
    vec3 m1 = vec3(dot(rot0, axis1), dot(rot1, axis1), dot(rot2, axis1));
    vec3 m2 = vec3(dot(rot0, axis2), dot(rot1, axis2), dot(rot2, axis2));
    vec3 u = vec3(dot(row0, m0), dot(row0, m1), dot(row0, m2));
    vec3 v = vec3(dot(row1, m0), dot(row1, m1), dot(row1, m2));
    float a = dot(u, u) + 0.3;
    float b = dot(u, v);
    float c = dot(v, v) + 0.3;
    float mid = 0.5 * (a + c);
    float radius = sqrt(0.25 * (a - c) * (a - c) + b * b);
    float l1 = mid + radius;
    float l2 = max(mid - radius, 1e-6);
    vec2 dir = abs(b) > 1e-12 ? normalize(vec2(b, l1 - a)) : (a >= c ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
    vec2 major = dir * 2.0 * sqrt(l1);
    vec2 minor = vec2(-dir.y, dir.x) * 2.0 * sqrt(l2);
    vec2 px = size * 0.5 + focal * t.xy * iz + corner.x * major + corner.y * minor;
    gl_Position = vec4(px.x / size.x * 2.0 - 1.0, 1.0 - px.y / size.y * 2.0, 0.0, 1.0);
}
`

// The falloff of ProjectedAlpha: 1 at the centre, exactly 0 at the quad's edge (EXTENT_SIGMAS 2: exp(-2 r2), edge exp(-2)).
FRAGMENT :: `#version 330
in vec2 corner;
flat in vec4 colour;
out vec4 finalColor;
const float EDGE = 0.1353352832366127;
void main() {
    float r2 = dot(corner, corner);
    if (r2 >= 1.0) discard;
    float alpha = colour.a * (exp(-2.0 * r2) - EDGE) / (1.0 - EDGE);
    if (alpha < 1.0 / 255.0) discard;
    finalColor = vec4(colour.rgb, alpha);
}
`

Drawer :: struct {
    shader:   rl.Shader,
    material: rl.Material,
    mesh:     rl.Mesh,
    rot:      [3]i32,
    shift:    i32,
    lens:     i32,
}

// Call after the window is open. False when the GPU refuses the shader.
DrawerInit :: proc(d: ^Drawer) -> bool {
    d^ = {}
    d.shader = rl.LoadShaderFromMemory(VERTEX, FRAGMENT)
    if d.shader.id == 0 {
        return false
    }
    d.shader.locs[rl.ShaderLocationIndex.MATRIX_MVP] = rl.GetShaderLocation(d.shader, "mvp")
    d.shader.locs[rl.ShaderLocationIndex.MATRIX_MODEL] = rl.GetShaderLocationAttrib(d.shader, "instanceTransform")
    d.rot = {rl.GetShaderLocation(d.shader, "rot0"), rl.GetShaderLocation(d.shader, "rot1"), rl.GetShaderLocation(d.shader, "rot2")}
    d.shift = rl.GetShaderLocation(d.shader, "shift")
    d.lens = rl.GetShaderLocation(d.shader, "lens")
    d.material = rl.LoadMaterialDefault()
    d.material.shader = d.shader
    mesh: rl.Mesh
    mesh.vertexCount = 4
    mesh.triangleCount = 2
    mesh.vertices = cast([^]f32)rl.MemAlloc(4 * 3 * size_of(f32))
    mesh.texcoords = cast([^]f32)rl.MemAlloc(4 * 2 * size_of(f32))
    mesh.indices = cast([^]u16)rl.MemAlloc(6 * size_of(u16))
    uvs: [4][2]f32 = {{0, 0}, {1, 0}, {1, 1}, {0, 1}}
    for i in 0 ..< 4 {
        mesh.vertices[i * 3], mesh.vertices[i * 3 + 1], mesh.vertices[i * 3 + 2] = uvs[i].x * 2 - 1, uvs[i].y * 2 - 1, 0
        mesh.texcoords[i * 2], mesh.texcoords[i * 2 + 1] = uvs[i].x, uvs[i].y
    }
    triangles: [6]u16 = {0, 1, 2, 0, 2, 3}
    for i in 0 ..< 6 {
        mesh.indices[i] = triangles[i]
    }
    rl.UploadMesh(&mesh, false)
    d.mesh = mesh
    return true
}

DrawerUnload :: proc(d: ^Drawer) {
    if d.shader.id != 0 {
        rl.UnloadMesh(d.mesh)
        // not UnloadMaterial: it would unload the shader a second time
        rl.MemFree(d.material.maps)
        rl.UnloadShader(d.shader)
    }
    d^ = {}
}

// The instance of a splat: memory is the rows of the matrix (see impostor_raylib `matrixOf`), the position in the last column. Row r holds
// the r components of the three axes (grown by `grow`) and the centre; the last row is the colour, the opacity in the corner.
@(private)
instanceOf :: proc(s: splats.Splat, color: [4]u8, grow: f32) -> rl.Matrix {
    m: [16]f32 = {
        s.axes[0].x * grow, s.axes[1].x * grow, s.axes[2].x * grow, s.position.x,
        s.axes[0].y * grow, s.axes[1].y * grow, s.axes[2].y * grow, s.position.y,
        s.axes[0].z * grow, s.axes[1].z * grow, s.axes[2].z * grow, s.position.z,
        f32(color.r) / 255, f32(color.g) / 255, f32(color.b) / 255, f32(color.a) / 255,
    }
    return transmute(rl.Matrix)m
}

// Draws `order` (indices into `projected`, back to front, from SplatsSort) with the splats they point at (`projected[i].source`) into the
// current render target, which is `view.size` pixels. `scratch` takes one matrix a splat.
DrawerDraw :: proc(d: Drawer, all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, scratch: []rl.Matrix) {
    if len(order) == 0 {
        return
    }
    assert(len(scratch) >= len(order))
    for index, k in order {
        p: splats.Projected = projected[index]
        scratch[k] = instanceOf(all[p.source], p.color, p.grow)
    }
    r: matrix[3, 3]f32 = view.rotation
    rows: [3][3]f32 = {{r[0, 0], r[0, 1], r[0, 2]}, {r[1, 0], r[1, 1], r[1, 2]}, {r[2, 0], r[2, 1], r[2, 2]}}
    shift: [3]f32 = -(view.rotation * view.eye)
    lens: [4]f32 = {view.focal.x, view.focal.y, view.size.x, view.size.y}
    for i in 0 ..< 3 {
        rl.SetShaderValue(d.shader, d.rot[i], &rows[i], .VEC3)
    }
    rl.SetShaderValue(d.shader, d.shift, &shift, .VEC3)
    rl.SetShaderValue(d.shader, d.lens, &lens, .VEC4)
    rlgl.DisableBackfaceCulling()
    rlgl.DisableDepthTest()
    rl.BeginBlendMode(.ALPHA)
    rl.DrawMeshInstanced(d.mesh, d.material, raw_data(scratch), i32(len(order)))
    rl.EndBlendMode()
    rlgl.EnableDepthTest()
    rlgl.EnableBackfaceCulling()
}

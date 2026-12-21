# box3d_physics: notes for agents

What is not obvious from the code. Rules for every library and the map: [../AGENTS.md](../AGENTS.md); user facing description: README.md.

- Layout: the bindings are Odin's own `vendor:box3d`, `import b3 "vendor:box3d"`: the Odin install builds and ships the library); the framework in this folder (package `box3d_odin`, imported as `b3o`): `camera.odin`, `draw.odin` (software projected draw list), `debug_draw.odin` (Box3D debug draw into the draw list), `sample.odin` (registry + host), `ui.odin`, `input.odin`, `random.odin`, `smoke.odin`; `kit/` draws the draw list through demo_kit; `shared/` (package `box3d_shared`) ports of `box3d/shared/*.c` and the helpers of `box3d/samples/`; `samples/<name>/` one package per `sample_<name>.cpp` (registers itself with `@(init)`); `demo_common` + thin `demo_raylib` / `demo_karl2d`; `data/` the meshes and hulls of the samples.
- Names in vendor:box3d have no `b3` prefix (`b3CreateWorld` -> `b3.CreateWorld`, `b3_dynamicBody` -> `.dynamicBody`, `b3Vec3_zero` -> `b3.Vec3_zero`).
- Rendering is software projected on purpose: it is the same on every backend and in the headless tests. `DrawTriangleSolid` cuts big faces so painter's sorting keeps a floor behind what stands on it. Lines, points and labels are drawn over the triangles. The cost is the fill rate of the framework's triangle call, so a scene of ten thousand boxes is slow in the debug build.

## Vendor API (vendor:box3d) instead of own bindings
The samples were first ported against the master of Box3D (December 2026) with hand written bindings; since then everything uses Odin's `vendor:box3d`, which is the Box3D of 29 July 2026 (commit 3fc20f5, source in `$(odin root)/vendor/box3d/src`, headers `src/include/box3d`). The C++ in `references/box3d` is newer: when it disagrees with the vendor header, the vendor header decides what is possible.
- `Quat` is Odin's `quaternion128` (`quaternion(x=, y=, z=, w=)`, fields `q.x q.y q.z q.w`, `q * r`, `conj(q)`), `Matrix3` is `matrix[3, 3]f32` (`m * v`, `m[0, 1]`), `Vec3 :: [3]f32`, so `a + b`, `a * 2` replace `b3.Add`, `b3.MulSV` (no helper procs for them).
- `Pos`/`WorldTransform` are their own types (`WorldTransform{p: Pos, q}`; single precision build): `b3o.Tf(world_transform)` gives a `b3.Transform`, `b3o.WorldTf` the other way, `b3o.PosToVec3`. Body_GetTransform returns a `WorldTransform`.
- Shapes are created from pointers: `b3.CreateSphereShape(body, def, &sphere)`, `CreateCapsuleShape(body, def, &capsule)`, `CreateHullShape(body, def, hull)` (a `^HullData`, for a box `&box.base`). Getters of hull, mesh and compound data return `Maybe(^T)`: `b3.GetHullPoints(hull).?` gives the pointer (cast to `[^]T`). Procs declared `#by_ptr x: HullData/MeshData/CompoundData/HeightFieldData` get a COPY of the header when called with `x^` and lose the arrays behind it (an assert or garbage): use the pointer taking wrappers of `compat.odin` (`b3o.GetCompoundSphere(compound, i)`, `b3o.ComputeHullMass`, `b3o.ComputeHullAABB`, `b3o.CloneAndTransformHull` ...) or cast the proc to a `^T` signature like them (`cast(proc "c" (^b3.HullData, f32) -> b3.MassData)b3.ComputeHullMass`).
- No motion lock joint: `b3o.LockMotion`/`CreateMotionLock` set the body `MotionLocks` (`Body_SetMotionLocks`). No `World_SetRestitutionIterations`, `World_EnableRestitutionPropagation`, mover, pogo and tire joints, `CreateComplexHull`, `CollideMeshAndHull`, `Hull2D`, `Shape_ApplyBuoyancy`, `Body_TimeOfImpactMover` ... : check with `grep -n Name $(odin root)/vendor/box3d/*.odin` first.
- Not in the vendor version means: use the nearest vendor equivalent when one exists (say which in a `// vendor:` comment), else the sample cannot run: do NOT leave it uncompiled or broken. Remove its `RegisterSample` line, keep its Odin code out of the build (delete it), and write its category, name and the missing proc into `box3d_physics/NEEDS_NEWER_BOX3D.md` (append one line per sample: `Category / Name: missing proc, file of the C++`). A sample that only loses a detail (a draw, a slider) stays with a `// not ported: why` comment.
- Struct fields and enum names may differ from the newer headers (`ShapeDef`, `WorldDef`, joint defs, `SurfaceMaterial`): the compiler tells; read the vendor `box3d_types.odin`.

## Porting a sample (conventions)
Each `samples/<name>/` package ports one `box3d/samples/sample_<name>.cpp` completely: every class that registers with `RegisterSample` becomes a registered sample with the same category and name, in the same order. The C++ class becomes a set of callbacks (`create`, `step`, `render`, `controls`, `keyboard`, `mouse_*`, `destroy`, see `Sample` in `sample.odin`) and file private globals named after the sample (`@(private="file")`) for the members: **the create proc sets every global again** (a sample is created many times, a restart creates it again). Compare `samples/stacking/stacking.odin`.

| C++ | Odin |
|---|---|
| `m_worldId` | `ctx.world` |
| `m_camera->SetView( yaw, pitch, radius, pivot )` inside `if ( context->restart == false )` | `if !ctx.restart { b3o.SetView(ctx, yaw, pitch, radius, pivot) }` |
| `AddGroundBox( e )`, `LockMotion`, `CreateMotionLock`, `MeasureEnergy`, `GetMoverInput`, `ToggleThirdPerson`, `CastClosestCallback` | same names in `b3o` (`b3o.AddGroundBox(ctx, e)`) |
| `CreateWorld( &capacity )` | `b3o.SampleCreateWorld(ctx, &capacity)` |
| `Sample::Step()` override: code before `Sample::Step()` | `step` callback (`dt` is the step of the frame, 0 when paused); code after it | `render` callback |
| an override of `Step()` that does not call `Sample::Step()` or steps the world itself | `custom_step = true` and call `b3o.SampleStep(ctx)` (the base step and the draw) yourself |
| `DrawTextLine( fmt, ... )` | `b3o.DrawTextLine(ctx, "fmt %d", ...)` (Odin format verbs) |
| `Keyboard( key, action, mods )` | `keyboard(ctx, key)` on press; modifiers from `ctx.input` (`b3o.InputShift(ctx.input)`); `IsKeyDown( KEY_W )` is `ctx.input.key_down[.W]`; `KEY_X` is `.X`, `KEY_SPACE` `.SPACE` |
| `MouseDown / MouseUp / MouseMove` | `mouse_down` ... (screen pixels); `ctx.camera` + `b3o.CameraPickRay(&ctx.camera, pixel)` gives the ray |
| ImGui in `DrawControls` | `ctx.ui`: `SliderFloat` -> `b3o.UiSlider(ctx.ui, label, &v, lo, hi)`, `SliderInt` -> `UiSliderInt` (`^i32`), `Checkbox` -> `UiCheckbox`, `Button` -> `UiButton` (returns pressed), `RadioButton` -> `UiRadio(ui, label, &value, option)`, `Combo` -> `UiCombo(ui, label, &value, items)`, `Text` -> `UiLabelf`, `TextColored` -> `UiText`, `Separator` -> `UiSpace`, `InputInt` -> `UiInputInt`; `PushItemWidth`, `SameLine`, tooltips, `GetFontSize`: drop |
| `DrawLine( a, b, MakeColor( b3_colorRed ) )`, `DrawPoint`, `DrawArrow`, `DrawAxes`, `DrawSolidSphere`, `DrawSolidCapsule`, `DrawHull`, `DrawBounds`, `DrawGrid`, `DrawString3D` ... | same names in `b3o` (draw.odin; `b3o.MakeColor(.Red)`); a missing one is added by the lead: report it, do not work around it silently |
| `RandomFloat()` ... `RandomIntRange` | `b3o.RandomFloat()` ... (random.odin, same generator) |
| `b3Foo` | `b3.Foo`; enum values drop the prefix (`b3_dynamicBody` -> `.dynamicBody`); `b3_nullBodyId` -> `b3.nullBodyId`; `B3_IS_NON_NULL( id )` -> `b3.IS_NON_NULL(id)`; `B3_PI` -> `b3.PI` |
| `new` / `std::vector` / `malloc` | fixed arrays sized by a constant (the memory rules of the repository: no hidden allocation, the caller or the file owns the storage); `[dynamic]` only where the C++ really is unbounded, freed in `destroy` |
| meshes and hulls in `data/` | `shared` (mesh_loader): paths are made from `#directory` there |

- Procs may be snake_case in samples (demo code), PascalCase stays for the library. Four spaces, typed locals `name: Type = value`, comments say why. Keep the numbers of the C++ exactly (tests compare nothing, but the samples are the reference).
- Something a sample needs that the framework lacks (selection highlight, a profile panel, replay file dialogs, shadows, material colors by slot): port what has an effect on the physics or the picture, drop the rest with a one line comment `// not ported: why` and list it in the final report. Never drop a sample.
- Every package has `<name>_test.odin` (`#+build !js`) that calls `b3o.SmokeTest()` (see stacking). `odin test samples/<name> -strict-style -vet` and `odin check samples/<name> -no-entry-point -strict-style -vet` must pass.

## Bugs of vendor:box3d found while porting (work around, do not trust the binding)
- `LocalManifold.points` is a single struct in the Odin binding but a pointer in C: use `b3o.ManifoldLocal` and the `b3o.ManifoldCollide*` wrappers (`ext_manifold.odin`).
- `b3.InvMulQuat` returns an unnormalized quaternion: use `conj(a) * b`.
- Procs declared `#by_ptr` on hull, mesh, compound and height field data get a truncated copy with `x^` (see Vendor API above).
- `libbox3d` for Linux ARM64 is not shipped (the vendor path names `lib/linux-arm64/libbox3d.a`): build it with `vendor/box3d/src/build.sh` on that machine.

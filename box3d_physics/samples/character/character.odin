// Port of box3d/samples/sample_character.cpp: the registration, in the order of the C++ file
package box3d_sample_character

import b3o "../.."

@(init)
register_character :: proc "contextless" () {
    b3o.RegisterSample({
        category = "Character", name = "CapsulePlane", custom_mouse = true, create = capsule_plane_create, step = capsule_plane_step,
        render = capsule_plane_render, controls = capsule_plane_controls, mouse_down = capsule_plane_mouse_down,
        mouse_up = capsule_plane_mouse_up, mouse_move = capsule_plane_mouse_move,
    })
    b3o.RegisterSample({
        category = "Character", name = "MoverOverlap", custom_mouse = true, create = mover_overlap_create, step = mover_overlap_step,
        render = mover_overlap_render, controls = mover_overlap_controls, mouse_down = mover_overlap_mouse_down,
        mouse_up = mover_overlap_mouse_up, mouse_move = mover_overlap_mouse_move,
    })
    b3o.RegisterSample({
        category = "Character", name = "Geometric Mover", create = geometric_mover_create, step = geometric_mover_step,
        render = geometric_mover_render, controls = geometric_mover_controls, keyboard = geometric_mover_keyboard,
        destroy = geometric_mover_destroy, custom_step = true,
    })
    b3o.RegisterSample({
        category = "Character", name = "Dynamic Mover", create = dynamic_mover_create, step = dynamic_mover_step,
        controls = dynamic_mover_controls, keyboard = dynamic_mover_keyboard, destroy = dynamic_mover_destroy, custom_step = true,
    })
    b3o.RegisterSample({
        category = "Character", name = "Rigid Body", create = rigid_body_create, step = rigid_body_step,
        render = rigid_body_render, controls = rigid_body_controls, keyboard = rigid_body_keyboard,
        destroy = rigid_body_destroy, custom_step = true,
    })
}

#+build !js
package render_samples

import "core:testing"
import rmesh "../mesh"
import rtex "../texture"

@(test)
SamplesTest :: proc(t: ^testing.T) {
    for kind in SampleKind {
        sample: Sample = SampleMake(kind, context.allocator)
        defer SampleDestroy(&sample)
        testing.expectf(t, len(sample.vertices) == TORUS_MAJOR * TORUS_MINOR && len(sample.indices) == TORUS_MAJOR * TORUS_MINOR * 6, "%v: a torus", kind)
        for index in sample.indices { testing.expect(t, int(index) < len(sample.vertices)) }
        // every image is a PNG that the texture decoder reads, and the parts only point to images that exist
        for data in sample.images {
            texture, ok := rtex.TextureDecode(data, context.temp_allocator)
            testing.expectf(t, ok && texture.width == CELLS, "%v: a decodable image", kind)
        }
        for part in sample.parts {
            testing.expect(t, part.image <= len(sample.images))
            for image in part.maps { testing.expect(t, image <= len(sample.images)) }
        }
    }
}

@(test)
SamplesHaveTheirMaterialsTest :: proc(t: ^testing.T) {
    check :: proc(t: ^testing.T, kind: SampleKind) -> rmesh.Part {
        sample: Sample = SampleMake(kind, context.temp_allocator)
        return sample.parts[0] if len(sample.parts) > 0 else {}
    }
    testing.expect(t, check(t, .Checker).image == 1)
    testing.expect(t, check(t, .Bumpy).maps[.Normal] == 2)
    testing.expect(t, check(t, .Leafy).alpha_mode == .Mask)
    testing.expect(t, check(t, .Glassy).alpha_mode == .Blend && check(t, .Glassy).color.a == 0.5)
    glowing := check(t, .Glowing)
    testing.expect(t, glowing.maps[.Emissive] > 0 && glowing.maps[.Occlusion] > 0 && glowing.emissive != {})
    testing.expect(t, check(t, .Metal).metallic == 1 && check(t, .Metal).roughness > 0)
    testing.expect(t, len(SampleMake(.Torus, context.temp_allocator).parts) == 0)
}

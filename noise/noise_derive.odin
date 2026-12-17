package noise

import "core:math"

// Values of a node worked out when a variable changes: derived[0] is 1 / feature scale, derived[1] and [2] the output range (minimum and width) of the kinds that have one.
noiseDerive :: proc(node: ^Node) {
    switch node.kind {
    case .White: deriveRange(node, 1, 2)
    case .Checkerboard, .SineWave: deriveScale(node, 0); deriveRange(node, 1, 2)
    case .Simplex, .SuperSimplex, .Perlin, .Value: deriveScale(node, 0); deriveRange(node, 2, 3)
    case .CellularValue, .CellularDistance: deriveScale(node, 0); deriveRange(node, 2, 3)
    case .CellularLookup: deriveScale(node, 0)
    case .DomainWarpSimplex, .DomainWarpSuperSimplex, .DomainWarpGradient: deriveScale(node, 0)
    case .DomainRotate: deriveRotation(node)
    case .Terrace: deriveTerrace(node)
    case .Constant, .Gradient, .DistanceToPoint, .FractalFBm, .PingPong, .FractalRidged, .DomainWarpFractalProgressive, .DomainWarpFractalIndependent, .Add, .Subtract,
         .Multiply, .Divide, .Abs, .Min, .Max, .MinSmooth, .MaxSmooth, .SignedSquareRoot, .PowFloat, .PowInt, .DomainScale, .DomainOffset, .DomainAxisScale, .SeedOffset,
         .ConvertRGBA8, .GeneratorCache, .Fade, .Remap, .AddDimension, .RemoveDimension, .Modulus, .DomainRotatePlane:
    }
}

deriveScale :: proc(node: ^Node, variable: int) {
    node.derived[0] = 1 / node.vars[variable].f
}

deriveRange :: proc(node: ^Node, min_variable, max_variable: int) {
    node.derived[1] = node.vars[min_variable].f
    node.derived[2] = node.vars[max_variable].f - node.vars[min_variable].f
}

// derived[0..8] the rotation matrix by rows, [9] the cosine and [10] the sine of the yaw, [11] 1 when the pitch or the roll turns (a 2D input then needs the 3D rotation)
deriveRotation :: proc(node: ^Node) {
    yaw_cos, yaw_sin := math.cos(node.vars[0].f), math.sin(node.vars[0].f)
    pitch_cos, pitch_sin := math.cos(node.vars[1].f), math.sin(node.vars[1].f)
    roll_cos, roll_sin := math.cos(node.vars[2].f), math.sin(node.vars[2].f)
    node.derived[0] = yaw_cos * pitch_cos
    node.derived[1] = yaw_cos * pitch_sin * roll_sin - yaw_sin * roll_cos
    node.derived[2] = yaw_cos * pitch_sin * roll_cos + yaw_sin * roll_sin
    node.derived[3] = yaw_sin * pitch_cos
    node.derived[4] = yaw_sin * pitch_sin * roll_sin + yaw_cos * roll_cos
    node.derived[5] = yaw_sin * pitch_sin * roll_cos - yaw_cos * roll_sin
    node.derived[6] = -pitch_sin
    node.derived[7] = pitch_cos * roll_sin
    node.derived[8] = pitch_cos * roll_cos
    node.derived[9], node.derived[10] = yaw_cos, yaw_sin
    node.derived[11] = 1 if pitch_sin != 0 || roll_sin != 0 else 0
}

// derived[0] 1 / step count, [1] 1 + 1 / smoothness for a constant smoothness
deriveTerrace :: proc(node: ^Node) {
    node.derived[0] = 1 / node.vars[0].f
    smoothness: f32 = node.hybrids[0].value
    if node.hybrids[0].node == NONE && smoothness != 0 { node.derived[1] = 1 + 1 / smoothness }
}

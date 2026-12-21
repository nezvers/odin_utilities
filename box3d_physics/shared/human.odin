// Port of box3d/shared/human.c and human.h (a ragdoll of 12 bones).
package box3d_shared

import "core:sync"
import b3 "vendor:box3d"
import b3o ".."
import "core:testing"

BoneId :: enum i32 {
    pelvis,
    spine_01,
    spine_03,
    neck,
    thigh_l,
    calf_l,
    thigh_r,
    calf_r,
    upper_arm_l,
    lower_arm_l,
    upper_arm_r,
    lower_arm_r,
}

BONE_COUNT :: len(BoneId)
FILTER_JOINT_COUNT :: 9

Bone :: struct {
    bodyId:          b3.BodyId,
    jointId:         b3.JointId,
    anchorId:        b3.BodyId,
    anchorJointId:   b3.JointId,
    localFrameA:     b3.Transform,
    localFrameB:     b3.Transform,
    referenceFrame:  b3.Transform,
    jointType:       b3.JointType,
    swingLimit:      f32,
    twistLimit:      b3.Vec2,
    jointFriction:   f32,
    parentIndex:     i32,
}

// Zero initialized (like the C struct) before CreateHuman.
Human :: struct {
    bones:            [BONE_COUNT]Bone,
    filterJoints:     [FILTER_JOINT_COUNT]b3.JointId,
    filterJointCount: i32,
    frictionTorque:   f32,
    isSpawned:        bool,
}

@(private = "file")
ColorKind :: enum {
    Pant,
    Shirt,
    Skin,
}

@(private = "file")
BoneDef :: struct {
    name:        cstring,
    parent:      BoneId,
    ref:         b3.Transform,
    // C: groupIndex of the filter, true means -groupIndex (the pelvis and spine_01/thighs differ)
    negGroup:    bool,
    color:       ColorKind,
    friction:    f32,
    rolling:     f32,
    capsule:     b3.Capsule,
    capsule2:    b3.Capsule, // second capsule (the foot) at half density when radius > 0
    jointType:   b3.JointType,
    frameA:      b3.Transform,
    frameB:      b3.Transform,
    swing:       f32,
    twistDeg:    f32,
    jointFric:   f32,
}

@(private = "file")
BONE_DEFS := [BONE_COUNT]BoneDef {
    BoneId.pelvis = {
        name = "pelvis", parent = .pelvis,
        ref = b3.Transform{{0.000000, 0.996219, -0.023868}, quaternion(x = 1.000000, y = 0.000000, z = 0.000000, w = 0.000000)},
        negGroup = false, color = .Pant, friction = 0.6, rolling = 0.1,
        capsule = {{0.040000, 0.000001, 0.000000}, {-0.040000, -0.000001, 0.000000}, 0.150000},
    },
    BoneId.spine_01 = {
        name = "spine_01", parent = .pelvis,
        ref = b3.Transform{{0.000000, 1.017288, -0.024882}, quaternion(x = 1.000000, y = 0.000000, z = 0.000000, w = 0.000000)},
        negGroup = true, color = .Shirt, friction = 0.5, rolling = 0.1,
        capsule = {{0.029876, -0.146581, 0.006260}, {-0.029876, -0.146574, 0.006260}, 0.145663},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{0.000000, -0.021069, 0.001014}, quaternion(x = -0.642737, y = 0.000000, z = 0.000000, w = -0.766087)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.707107, y = 0.000000, z = 0.000000, w = -0.707107)},
        swing = 35, twistDeg = 17.5, jointFric = 1,
    },
    BoneId.spine_03 = {
        name = "spine_03", parent = .spine_01,
        ref = b3.Transform{{0.000000, 1.267766, -0.022320}, quaternion(x = 1.000000, y = 0.000000, z = 0.000000, w = 0.000000)},
        negGroup = false, color = .Shirt, friction = 0.5, rolling = 0.1,
        capsule = {{0.063996, -0.117434, -0.040199}, {-0.063996, -0.117432, -0.040199}, 0.165004},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{0.000000, -0.250478, -0.002562}, quaternion(x = -0.642766, y = 0.000000, z = 0.000000, w = -0.766063)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.707107, y = 0.000000, z = 0.000000, w = -0.707107)},
        swing = 35, twistDeg = 17.5, jointFric = 1,
    },
    BoneId.neck = {
        name = "neck_01", parent = .spine_03,
        ref = b3.Transform{{0.000000, 1.498783, 0.024462}, quaternion(x = 0.987879, y = 0.000000, z = 0.000000, w = 0.155228)},
        negGroup = false, color = .Skin, friction = 0.2, rolling = 0.05,
        capsule = {{0.000000, -0.212340, 0.000000}, {0.000000, -0.087340, 0.000000}, 0.110000},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{0.000000, -0.231017, -0.046781}, quaternion(x = -0.516157, y = -0.000002, z = 0.000003, w = -0.856494)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.707108, y = -0.000002, z = 0.000002, w = -0.707106)},
        swing = 30, twistDeg = 17.5, jointFric = 1,
    },
    BoneId.thigh_l = {
        name = "thigh_l", parent = .pelvis,
        ref = b3.Transform{{0.092175, 0.971562, -0.011177}, quaternion(x = 0.471412, y = 0.529510, z = -0.499888, w = -0.497495)},
        negGroup = true, color = .Pant, friction = 0.6, rolling = 0.1,
        capsule = {{-0.047269, 0.000001, 0.000000}, {-0.379769, 0.000005, 0.000000}, 0.091539},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{0.092175, 0.024656, -0.012691}, quaternion(x = -0.460186, y = -0.365368, z = -0.637662, w = 0.498118)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.499997, y = -0.500003, z = 0.500002, w = 0.499998)},
        swing = 30, twistDeg = 10, jointFric = 1,
    },
    BoneId.calf_l = {
        name = "calf_l", parent = .thigh_l,
        ref = b3.Transform{{0.118720, 0.534541, -0.035362}, quaternion(x = 0.521188, y = 0.480597, z = -0.546380, w = -0.445935)},
        negGroup = false, color = .Pant, friction = 0.1, rolling = 0,
        capsule = {{-0.445000, 0.000001, 0.000000}, {0.005000, -0.000001, 0.000000}, 0.080000},
        capsule2 = {{-0.456371, 0.129321, 0.000013}, {-0.359977, 0.014394, 0.000013}, 0.070000},
        jointType = .revoluteJoint,
        frameA = b3.Transform{{-0.438494, -0.000175, 0.000000}, quaternion(x = 0.344866, y = -0.938652, z = 0.000002, w = -0.000008)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.008182, y = -0.999967, z = 0.000001, w = -0.000007)},
        twistDeg = 30, jointFric = 1,
    },
    BoneId.thigh_r = {
        name = "thigh_r", parent = .pelvis,
        ref = b3.Transform{{-0.092175, 0.971562, -0.011177}, quaternion(x = -0.497495, y = 0.499888, z = 0.529510, w = -0.471412)},
        negGroup = true, color = .Pant, friction = 0.6, rolling = 0.1,
        capsule = {{0.047269, -0.000001, 0.000000}, {0.379769, -0.000005, 0.000000}, 0.092587},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{-0.092175, 0.024656, -0.012691}, quaternion(x = 0.380666, y = 0.491846, z = 0.488644, w = -0.611889)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.500002, y = 0.499998, z = -0.499998, w = 0.500002)},
        swing = 30, twistDeg = 10, jointFric = 1,
    },
    BoneId.calf_r = {
        name = "calf_r", parent = .thigh_r,
        ref = b3.Transform{{-0.118720, 0.534541, -0.035362}, quaternion(x = -0.445935, y = 0.546380, z = 0.480597, w = -0.521188)},
        negGroup = false, color = .Pant, friction = 0.1, rolling = 0,
        capsule = {{0.445000, -0.000002, 0.000003}, {-0.005000, 0.000000, 0.000003}, 0.080000},
        capsule2 = {{0.369113, -0.006830, 0.000017}, {0.465507, -0.121757, 0.000017}, 0.070000},
        jointType = .revoluteJoint,
        frameA = b3.Transform{{0.438494, 0.000175, 0.000000}, quaternion(x = 0.000007, y = 0.000005, z = -0.344860, w = -0.938654)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = 0.000006, y = 0.000005, z = 0.008188, w = -0.999966)},
        twistDeg = 30, jointFric = 1,
    },
    BoneId.upper_arm_l = {
        name = "upperarm_l", parent = .spine_03,
        ref = b3.Transform{{0.185817, 1.443630, 0.031306}, quaternion(x = 0.560220, y = -0.307179, z = 0.366233, w = -0.676512)},
        negGroup = false, color = .Shirt, friction = 0.6, rolling = 0.1,
        capsule = {{0.296038, 0.004386, -0.000794}, {-0.016086, 0.004384, -0.016127}, 0.065000},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{0.185817, -0.175865, -0.053625}, quaternion(x = -0.559466, y = -0.213784, z = -0.670199, w = 0.438323)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.500953, y = -0.502617, z = -0.509318, w = -0.486844)},
        swing = 45, twistDeg = 20, jointFric = 0.8,
    },
    BoneId.lower_arm_l = {
        name = "lowerarm_l", parent = .upper_arm_l,
        ref = b3.Transform{{0.347683, 1.193455, 0.029378}, quaternion(x = 0.406736, y = -0.493012, z = 0.089135, w = -0.763911)},
        negGroup = false, color = .Skin, friction = 0.3, rolling = 0.1,
        capsule = {{0.312329, -0.008256, -0.016454}, {0.033153, 0.008259, -0.002741}, 0.060000},
        jointType = .revoluteJoint,
        frameA = b3.Transform{{0.297979, 0.000361, 0.000000}, quaternion(x = 0.916726, y = 0.399352, z = 0.000839, w = -0.011456)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = 0.999922, y = -0.003857, z = 0.004659, w = -0.010908)},
        twistDeg = 35, jointFric = 0.06,
    },
    BoneId.upper_arm_r = {
        name = "upperarm_r", parent = .spine_03,
        ref = b3.Transform{{-0.185817, 1.443630, 0.031306}, quaternion(x = 0.676512, y = 0.366233, z = 0.307179, w = 0.560220)},
        negGroup = false, color = .Shirt, friction = 0.6, rolling = 0.1,
        capsule = {{-0.300237, -0.000001, -0.000319}, {0.011887, 0.000001, 0.015013}, 0.065000},
        jointType = .sphericalJoint,
        frameA = b3.Transform{{-0.185817, -0.175865, -0.053625}, quaternion(x = 0.213793, y = 0.559449, z = 0.438334, w = -0.670204)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.509319, y = 0.486843, z = 0.500954, w = -0.502617)},
        swing = 45, twistDeg = 20, jointFric = 0.8,
    },
    BoneId.lower_arm_r = {
        name = "lowerarm_r", parent = .upper_arm_r,
        ref = b3.Transform{{-0.347683, 1.193455, 0.029378}, quaternion(x = 0.763911, y = 0.089135, z = 0.493012, w = 0.406736)},
        negGroup = false, color = .Skin, friction = 0.3, rolling = 0.1,
        capsule = {{-0.312649, -0.000003, 0.016471}, {-0.032986, 0.000000, 0.002732}, 0.060000},
        jointType = .revoluteJoint,
        frameA = b3.Transform{{-0.297979, -0.000361, 0.000000}, quaternion(x = -0.405444, y = 0.914059, z = 0.010541, w = 0.000852)},
        frameB = b3.Transform{{0, 0, 0}, quaternion(x = -0.002794, y = 0.999936, z = 0.010042, w = 0.004364)},
        twistDeg = 35, jointFric = 0.06,
    },
}

CreateHuman :: proc(human: ^Human, worldId: b3.WorldId, position: b3.Pos, frictionTorque: f32, hertz: f32,
                    dampingRatio: f32, groupIndex: i32, userData: rawptr, colorize: bool) {
    assert(!human.isSpawned)

    for i in 0 ..< BONE_COUNT {
        human.bones[i].bodyId = b3.nullBodyId
        human.bones[i].anchorId = b3.nullBodyId
        human.bones[i].jointId = b3.nullJointId
        human.bones[i].jointFriction = 1
        human.bones[i].parentIndex = -1
    }
    for i in 0 ..< FILTER_JOINT_COUNT {
        human.filterJoints[i] = b3.nullJointId
    }
    human.frictionTorque = frictionTorque

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    bodyDef.userData = userData

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    defaultDensity: f32 = shapeDef.density

    shirtColor: u32 = u32(b3.HexColor.MediumTurquoise)
    pantColor: u32 = u32(b3.HexColor.DodgerBlue)
    skinColors: [4]u32 = {
        u32(b3.HexColor.NavajoWhite), u32(b3.HexColor.LightYellow), u32(b3.HexColor.Peru), u32(b3.HexColor.Tan),
    }
    skinColor: u32 = skinColors[groupIndex % 4]

    for i in 0 ..< BONE_COUNT {
        d: ^BoneDef = &BONE_DEFS[i]
        bone: ^Bone = &human.bones[i]
        bone.parentIndex = i == 0 ? -1 : i32(d.parent)

        bodyDef.name = d.name
        bone.referenceFrame = d.ref
        bodyDef.rotation = bone.referenceFrame.q
        bodyDef.position = b3.OffsetPos(position, bone.referenceFrame.p)
        bone.bodyId = b3.CreateBody(worldId, bodyDef)

        shapeDef.filter.groupIndex = d.negGroup ? -groupIndex : 0
        color: u32 = 0
        if colorize {
            switch d.color {
            case .Pant:  color = pantColor
            case .Shirt: color = shirtColor
            case .Skin:  color = skinColor
            }
        }
        shapeDef.baseMaterial.customColor = color
        shapeDef.baseMaterial.friction = d.friction
        shapeDef.baseMaterial.rollingResistance = d.rolling
        capsule: b3.Capsule = d.capsule
        _ = b3.CreateCapsuleShape(bone.bodyId, shapeDef, &capsule)

        if d.capsule2.radius > 0 {
            shapeDef.density = 0.5 * defaultDensity
            foot: b3.Capsule = d.capsule2
            _ = b3.CreateCapsuleShape(bone.bodyId, shapeDef, &foot)
            shapeDef.density = defaultDensity
        }

        if i != 0 {
            bone.jointType = d.jointType
            bone.localFrameA = d.frameA
            bone.localFrameB = d.frameB
            bone.swingLimit = d.swing * b3.DEG_TO_RAD
            bone.twistLimit = {-d.twistDeg * b3.DEG_TO_RAD, d.twistDeg * b3.DEG_TO_RAD}
            bone.jointFriction = d.jointFric
        }
    }

    for i in 1 ..< BONE_COUNT {
        bone: ^Bone = &human.bones[i]
        parent: ^Bone = &human.bones[bone.parentIndex]

        bone.localFrameA.q = b3.NormalizeQuat(bone.localFrameA.q)
        bone.localFrameB.q = b3.NormalizeQuat(bone.localFrameB.q)

        if bone.jointType == .revoluteJoint {
            jointDef: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
            jointDef.base.bodyIdA = parent.bodyId
            jointDef.base.bodyIdB = bone.bodyId
            jointDef.base.localFrameA = bone.localFrameA
            jointDef.base.localFrameB = bone.localFrameB
            jointDef.enableLimit = true
            jointDef.lowerAngle = bone.twistLimit.x
            jointDef.upperAngle = bone.twistLimit.y
            jointDef.enableSpring = hertz > 0
            jointDef.hertz = hertz
            jointDef.dampingRatio = dampingRatio
            jointDef.enableMotor = true
            jointDef.maxMotorTorque = bone.jointFriction * frictionTorque
            bone.jointId = b3.CreateRevoluteJoint(worldId, jointDef)
        } else if bone.jointType == .sphericalJoint {
            jointDef: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
            jointDef.base.bodyIdA = parent.bodyId
            jointDef.base.bodyIdB = bone.bodyId
            jointDef.base.localFrameA = bone.localFrameA
            jointDef.base.localFrameB = bone.localFrameB
            jointDef.enableConeLimit = true
            jointDef.coneAngle = bone.swingLimit
            jointDef.enableTwistLimit = true
            jointDef.lowerTwistAngle = bone.twistLimit.x
            jointDef.upperTwistAngle = bone.twistLimit.y
            jointDef.enableSpring = hertz > 0
            jointDef.hertz = hertz
            jointDef.dampingRatio = dampingRatio
            jointDef.enableMotor = true
            jointDef.maxMotorTorque = bone.jointFriction * frictionTorque
            bone.jointId = b3.CreateSphericalJoint(worldId, jointDef)
        }
    }

    // Disable some collisions
    human.filterJointCount = 0
    filterDef: b3.FilterJointDef = b3.DefaultFilterJointDef()
    pairs: [3][2]BoneId = {{.thigh_l, .thigh_r}, {.neck, .upper_arm_l}, {.neck, .upper_arm_r}}
    for pair in pairs {
        filterDef.base.bodyIdA = human.bones[pair[0]].bodyId
        filterDef.base.bodyIdB = human.bones[pair[1]].bodyId
        human.filterJoints[human.filterJointCount] = b3.CreateFilterJoint(worldId, filterDef)
        human.filterJointCount += 1
    }

    human.isSpawned = true
}

// There are no allocations so this does not need to be called when the world is destroyed.
DestroyHuman :: proc(human: ^Human) {
    assert(human.isSpawned)

    for i in 0 ..< human.filterJointCount {
        b3.DestroyJoint(human.filterJoints[i], false)
        human.filterJoints[i] = b3.nullJointId
    }
    for i in 0 ..< BONE_COUNT {
        if b3.IS_NULL(human.bones[i].jointId) {
            continue
        }
        b3.DestroyJoint(human.bones[i].jointId, false)
        human.bones[i].jointId = b3.nullJointId
    }
    for i in 0 ..< BONE_COUNT {
        if b3.IS_NULL(human.bones[i].bodyId) {
            continue
        }
        b3.DestroyBody(human.bones[i].bodyId)
        human.bones[i].bodyId = b3.nullBodyId
    }
    human.isSpawned = false
}

Human_SetVelocity :: proc(human: ^Human, velocity: b3.Vec3) {
    for i in 0 ..< BONE_COUNT {
        bodyId: b3.BodyId = human.bones[i].bodyId
        if b3.IS_NULL(bodyId) {
            continue
        }
        b3.Body_SetLinearVelocity(bodyId, velocity)
    }
}

Human_ApplyRandomAngularImpulse :: proc(human: ^Human, magnitude: f32) {
    assert(human.isSpawned)
    rng: b3.Vec3 = {magnitude, magnitude, magnitude}
    impulse: b3.Vec3 = b3o.RandomVec3(-rng, rng)
    b3.Body_ApplyAngularImpulse(human.bones[BoneId.spine_01].bodyId, impulse, true)
}

Human_SetJointFrictionTorque :: proc(human: ^Human, torque: f32) {
    assert(human.isSpawned)
    human.frictionTorque = torque
    for i in 1 ..< BONE_COUNT {
        bone: ^Bone = &human.bones[i]
        if bone.jointType == .revoluteJoint {
            b3.RevoluteJoint_SetMaxMotorTorque(bone.jointId, bone.jointFriction * torque)
        } else {
            b3.SphericalJoint_SetMaxMotorTorque(bone.jointId, bone.jointFriction * torque)
        }
    }
}

Human_SetJointSpringHertz :: proc(human: ^Human, hertz: f32) {
    assert(human.isSpawned)
    for i in 1 ..< BONE_COUNT {
        bone: ^Bone = &human.bones[i]
        if bone.jointType == .revoluteJoint {
            b3.RevoluteJoint_SetSpringHertz(bone.jointId, hertz)
        } else {
            b3.SphericalJoint_SetSpringHertz(bone.jointId, hertz)
        }
    }
}

Human_SetJointDampingRatio :: proc(human: ^Human, dampingRatio: f32) {
    assert(human.isSpawned)
    for i in 1 ..< BONE_COUNT {
        bone: ^Bone = &human.bones[i]
        if bone.jointType == .revoluteJoint {
            b3.RevoluteJoint_SetSpringDampingRatio(bone.jointId, dampingRatio)
        } else {
            b3.SphericalJoint_SetSpringDampingRatio(bone.jointId, dampingRatio)
        }
    }
}

Human_AlignSpring :: proc(human: ^Human, worldId: b3.WorldId, groundId: b3.BodyId, hertz: f32, dampingRatio: f32) {
    assert(human.isSpawned)

    bone: ^Bone = &human.bones[BoneId.pelvis]
    assert(b3.IS_NULL(bone.jointId))
    q: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
    qb: b3.Quat = b3.Body_GetRotation(bone.bodyId)

    jointDef: b3.ParallelJointDef = b3.DefaultParallelJointDef()
    jointDef.base.bodyIdA = groundId
    jointDef.base.bodyIdB = bone.bodyId
    jointDef.base.localFrameA.q = q
    jointDef.base.localFrameB.q = conj(qb) * q
    jointDef.base.drawScale = 2
    jointDef.base.collideConnected = true
    jointDef.hertz = hertz
    jointDef.dampingRatio = dampingRatio

    bone.jointId = b3.CreateParallelJoint(worldId, jointDef)
}

Human_CreateMotorAnchors :: proc(human: ^Human, worldId: b3.WorldId) {
    anchorDef: b3.BodyDef = b3.DefaultBodyDef()
    anchorDef.type = .kinematicBody

    motorDef: b3.MotorJointDef = b3.DefaultMotorJointDef()
    motorDef.angularHertz = 5
    motorDef.angularDampingRatio = 1
    motorDef.linearHertz = 5
    motorDef.linearDampingRatio = 1
    motorDef.maxSpringForce = max(f32)
    motorDef.maxSpringTorque = max(f32)

    for i in 0 ..< BONE_COUNT {
        bone: ^Bone = &human.bones[i]

        bodyTransform: b3.WorldTransform = b3.Body_GetTransform(bone.bodyId)
        anchorDef.position = bodyTransform.p
        anchorDef.rotation = bodyTransform.q
        bone.anchorId = b3.CreateBody(worldId, anchorDef)

        motorDef.base.bodyIdA = bone.anchorId
        motorDef.base.bodyIdB = bone.bodyId

        bone.anchorJointId = b3.CreateMotorJoint(worldId, motorDef)
    }
}

Human_CreateParallelAnchors :: proc(human: ^Human, worldId: b3.WorldId) {
    anchorDef: b3.BodyDef = b3.DefaultBodyDef()
    anchorDef.type = .kinematicBody

    qFrameWorld: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
    jointDef: b3.ParallelJointDef = b3.DefaultParallelJointDef()
    jointDef.hertz = 8
    jointDef.dampingRatio = 1
    jointDef.maxTorque = 800

    for i in 0 ..< BONE_COUNT {
        bone: ^Bone = &human.bones[i]

        bodyTransform: b3.WorldTransform = b3.Body_GetTransform(bone.bodyId)
        anchorDef.position = bodyTransform.p
        anchorDef.rotation = bodyTransform.q
        bone.anchorId = b3.CreateBody(worldId, anchorDef)

        jointDef.base.bodyIdA = bone.anchorId
        jointDef.base.bodyIdB = bone.bodyId

        frameQuat: b3.Quat = conj(bodyTransform.q) * qFrameWorld
        jointDef.base.localFrameA.q = frameQuat
        jointDef.base.localFrameB.q = frameQuat

        bone.anchorJointId = b3.CreateParallelJoint(worldId, jointDef)
    }
}

Human_SetBullet :: proc(human: ^Human, flag: bool) {
    for i in 0 ..< BONE_COUNT {
        b3.Body_SetBullet(human.bones[i].bodyId, flag)
    }
}
// not ported: the #if 0 pose control block of human.c (dead code in C).

@(test)
HumanStepTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    worldDef: b3.WorldDef = b3.DefaultWorldDef()
    world: b3.WorldId = b3.CreateWorld(worldDef)
    defer b3.DestroyWorld(world)

    human: Human
    CreateHuman(&human, world, {0, 1, 0}, 0.05, 5, 0.5, 1, nil, true)
    testing.expect(t, human.isSpawned)
    Human_SetJointFrictionTorque(&human, 0.1)
    Human_SetJointSpringHertz(&human, 2)
    Human_SetJointDampingRatio(&human, 0.7)
    Human_SetVelocity(&human, {0, 0, 1})
    for _ in 0 ..< 10 {
        b3.World_Step(world, 1.0 / 60.0, 4)
    }
    p: b3.Vec3 = b3.Body_GetPosition(human.bones[BoneId.pelvis].bodyId)
    testing.expect(t, p.y < 1.99 && p.z > 0)
    DestroyHuman(&human)
    testing.expect(t, !human.isSpawned)
}

// Forward and Backward Reach Inverse Kinematics
package game_math

// point_list - set of points that are moved. 0th point is kept in place.
// length_buffer - used to populate magnitude between points, need to be at least _point_count - 1
Fabrik::proc(point_list:[][2]f32, length_buffer:[]f32, target_pos:[2]f32, max_itterations:int, error_treshold:f32){
    _point_count:int = len(point_list)
    assert(_point_count > 1)
    assert(len(length_buffer) >= _point_count - 1)
    
    _total_length:f32 = FabrikLengths(point_list, length_buffer)
    _length_to_target:f32 = Vec2Mag(target_pos - point_list[0])
    
    if _total_length < _length_to_target{
        // Too far, just straighten
        _dir:[2]f32 = Vec2Norm(target_pos - point_list[0])
        FabrikStretch(point_list, length_buffer, _dir)
        return
    }
    
    for _ in 0..<max_itterations{
        FabrikIteration(point_list, length_buffer, target_pos, point_list[0])
        _error_length:f32 = Vec2Mag(target_pos - point_list[0])
        if _error_length < error_treshold{
            break
        }
    }
}

// give a list of points to populate buffer with length between points
FabrikLengths::proc(point_list:[][2]f32, length_buffer:[]f32)->(total_length:f32){
    _point_count:int = len(point_list)
    assert(_point_count > 1)
    assert(len(length_buffer) >= _point_count - 1)
    
    for i in 0..<_point_count-1{
        _distance:[2]f32 = {point_list[i+1].x - point_list[i].x, point_list[i+1].y - point_list[i].y}
        _length:f32 = Vec2Mag(_distance)
        total_length += _length
        length_buffer[i] = _length
    }
    return
}

// Stretch points in direction_normal starting from 0 as root
FabrikStretch::proc(point_list:[][2]f32, length_buffer:[]f32, direction_normal:[2]f32){
    _point_count:int = len(point_list)
    assert(_point_count > 1)
    assert(len(length_buffer) >= _point_count - 1)
        
    for i in 1..<_point_count{
        _length:f32 = length_buffer[i -1]
        _offset:[2]f32 = {direction_normal.x * _length, direction_normal.y * _length}
        point_list[i] = {point_list[i - 1].x + _offset.x, point_list[i - 1].y + _offset.y}
    }
    return
}

// One itteration of Forward and Backward Reach Inverse Kinematics
FabrikIteration::proc(point_list:[][2]f32, length_buffer:[]f32, target_pos:[2]f32, end_position:[2]f32){
    FabrikPullFront(point_list, length_buffer, target_pos)
    FabrikPullBack(point_list, length_buffer, end_position)
    return
}

// Pull Back end 0th point as rope segments
FabrikPullBack::proc(point_list:[][2]f32, length_buffer:[]f32, pos:[2]f32){
    _point_count:int = len(point_list)
    assert(_point_count > 1)
    assert(len(length_buffer) >= _point_count - 1)
    
    _p:[2]f32 = pos
    for i in 0..<_point_count-1{
        _length:f32 = length_buffer[i]
        
        _distance_target:[2]f32 = {point_list[i+1].x - _p.x, point_list[i+1].y - _p.y}
        _dir:[2]f32 = fabrikDirection(_distance_target)
        
        point_list[i] = _p
        _p = {_p.x + _dir.x * _length, _p.y + _dir.y * _length}
    }
    point_list[_point_count-1] = _p
    return
}

// Pull front end (len-1)-th point as rope segments
FabrikPullFront::proc(point_list:[][2]f32, length_buffer:[]f32, pos:[2]f32){
    _point_count:int = len(point_list)
    assert(_point_count > 1)
    assert(len(length_buffer) >= _point_count - 1)

    _last:int = _point_count-1
    _p:[2]f32 = pos
    for i in 0..<_point_count-1{
        _length:f32 = length_buffer[_last - i - 1]

        _distance_target:[2]f32 = {point_list[_last - i - 1].x - _p.x, point_list[_last - i - 1].y - _p.y}
        _dir:[2]f32 = fabrikDirection(_distance_target)

        point_list[_last - i] = _p
        _p = {_p.x + _dir.x * _length, _p.y + _dir.y * _length}
    }
    point_list[0] = _p
    return
}

// The direction of a bone. Two points in one place have none, any one keeps the bone at its length
@(private="file")
fabrikDirection::proc(offset:[2]f32)->[2]f32{
    if offset == {} { return {1, 0} }
    return Vec2Norm(offset)
}

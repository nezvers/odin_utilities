#+build !js
#+build !freestanding
package bsatn

// A file of its own: the package builds for the web and into modules (freestanding), where `core:testing` does not compile

import "core:testing"

@(private = "file")
Team :: enum i32 {
    RED = 5,
    BLUE = 9,
}

@(private = "file")
Position :: struct {
    x, y: f32,
}

@(private = "file")
Everything :: struct {
    flag: bool,
    small: i8,
    number: u32,
    big: u128,
    real: f64,
    name: string,
    identity: Identity,
    connection: ConnectionId,
    wide: [32]u8,
    at: Timestamp,
    every: ScheduleAt,
    team: Team,
    position: Position,
    path: []Position,
    names: []string,
    target: Maybe(Position),
    score: Maybe(u32),
}

@(test)
test_a_struct_goes_to_bytes_and_back :: proc(t: ^testing.T) {
    path: []Position = {{1, 2}, {3, 4}}
    names: []string = {"a", "bc"}
    value: Everything = {
        flag = true, small = -3, number = 7, big = 1 << 100, real = 2.5, name = "Ada", at = 123, every = {time = true, micros = 9},
        team = .BLUE, position = {5, 6}, path = path, names = names, target = Position{7, 8},
    }
    value.identity[0], value.connection[15], value.wide[31] = 1, 2, 3
    buffer: []u8 = make([]u8, 512, context.temp_allocator)
    writer: Writer = WriterMake(buffer)
    WriteValue(&writer, value)
    testing.expect(t, !WriterFailed(&writer))

    reader: Reader = ReaderMake(WriterBytes(&writer))
    read: Everything
    context.allocator = context.temp_allocator
    testing.expect(t, ReadValue(&reader, &read))
    testing.expect_value(t, ReaderLeft(&reader), 0)
    testing.expect(t, read.flag && read.small == -3 && read.number == 7 && read.big == 1 << 100 && read.real == 2.5)
    testing.expect_value(t, read.name, "Ada")
    testing.expect(t, read.identity == value.identity && read.connection == value.connection && read.wide == value.wide)
    testing.expect(t, read.at == 123 && read.every.time && read.every.micros == 9)
    testing.expect_value(t, read.team, Team.BLUE)
    testing.expect_value(t, read.position, Position{5, 6})
    testing.expect(t, len(read.path) == 2 && read.path[1] == {3, 4})
    testing.expect(t, len(read.names) == 2 && read.names[1] == "bc")
    target, has_target := read.target.?
    testing.expect(t, has_target && target == {7, 8})
    _, has_score := read.score.?
    testing.expect(t, !has_score)
}

// The bytes are those of the writers field by field, which the generated code and the server use
@(test)
test_a_value_is_written_as_its_parts :: proc(t: ^testing.T) {
    Row :: struct {
        team: Team,
        name: string,
        score: Maybe(u32),
    }
    by_type, by_hand: [64]u8
    writer: Writer = WriterMake(by_type[:])
    WriteValue(&writer, Row{team = .BLUE, name = "x", score = 4})
    other: Writer = WriterMake(by_hand[:])
    WriteTag(&other, 1)          // the second declared value, not its number
    WriteString(&other, "x")
    WriteTag(&other, 0)
    WriteU32(&other, 4)
    testing.expect_value(t, string(WriterBytes(&writer)), string(WriterBytes(&other)))
}

@(private = "file")
Empty :: struct {}

@(private = "file")
Label :: distinct string

@(private = "file")
Shape :: union #no_nil {
    Empty,
    Position,
    Label,
}

@(test)
test_a_union_is_the_place_of_its_variant_and_the_value :: proc(t: ^testing.T) {
    shapes: []Shape = {Empty{}, Position{1, 2}, Label("hi")}
    by_type, by_hand: [64]u8
    writer: Writer = WriterMake(by_type[:])
    WriteValue(&writer, shapes)
    other: Writer = WriterMake(by_hand[:])
    WriteLength(&other, 3)
    WriteTag(&other, 0)
    WriteTag(&other, 1)
    WriteF32(&other, 1)
    WriteF32(&other, 2)
    WriteTag(&other, 2)
    WriteString(&other, "hi")
    testing.expect_value(t, string(WriterBytes(&writer)), string(WriterBytes(&other)))

    reader: Reader = ReaderMake(WriterBytes(&writer))
    read: []Shape
    context.allocator = context.temp_allocator
    testing.expect(t, ReadValue(&reader, &read) && ReaderLeft(&reader) == 0)
    testing.expect(t, len(read) == 3)
    _, is_empty := read[0].(Empty)
    position, is_position := read[1].(Position)
    label, is_label := read[2].(Label)
    testing.expect(t, is_empty && is_position && position == {1, 2} && is_label && label == "hi")

    bad: [1]u8 = {3}
    reader = ReaderMake(bad[:])
    shape: Shape
    testing.expect(t, !ReadValue(&reader, &shape), "a tag that the union does not have")

    // a union that may be nil has no tag for it
    Nillable :: union { Empty, Label }
    writer = WriterMake(by_type[:])
    nothing: Nillable
    WriteValue(&writer, nothing)
    testing.expect(t, WriterFailed(&writer))
}

@(test)
test_values_without_a_form_on_the_wire_fail :: proc(t: ^testing.T) {
    buffer: [64]u8
    writer: Writer = WriterMake(buffer[:])
    platform: int = 1
    WriteValue(&writer, platform)
    testing.expect(t, WriterFailed(&writer), "int has no size of its own")

    writer = WriterMake(buffer[:])
    WriteValue(&writer, Team(1))
    testing.expect(t, WriterFailed(&writer), "a number that is no declared value")

    tags: [1]u8 = {2}
    reader: Reader = ReaderMake(tags[:])
    team: Team
    testing.expect(t, !ReadValue(&reader, &team), "a tag that the enum does not have")

    reader = ReaderMake(tags[:])
    option: Maybe(u8)
    testing.expect(t, !ReadValue(&reader, &option), "an option has the tags 0 and 1")

    short: [3]u8
    reader = ReaderMake(short[:])
    number: u64
    testing.expect(t, !ReadValue(&reader, &number), "the bytes end too early")
}

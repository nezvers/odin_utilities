package main

// Writes a typed GDScript API for a database: `odin run tool/generate -- --server 127.0.0.1:3000 --database chat --out ../game/db.gd` (from godot_spacetimedb),
// or from a saved schema (`/v1/database/<name>/schema?version=9`): `-- --schema chat.schema.json --out db.gd`. `--class Db` gives the script a `class_name`.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import spacetimedb "../../../../spacetimedb"
import "../../gdscript"

main :: proc() {
    schema_path, schema_v10_path, server, database, out, class_name: string
    for i := 1; i < len(os.args); i += 2 {
        value: string = os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--schema": schema_path = value
        case "--schema-v10": schema_v10_path = value
        case "--server": server = value
        case "--database": database = value
        case "--out": out = value
        case "--class": class_name = value
        case:
            fmt.eprintln("unknown argument", os.args[i])
            os.exit(2)
        }
    }
    schema, schema_v10: string
    if schema_v10_path != "" {
        bytes, error := os.read_entire_file(schema_v10_path, context.allocator)
        if error != nil {
            fmt.eprintln("cannot read", schema_v10_path)
            os.exit(1)
        }
        schema_v10 = string(bytes)
    }
    if schema_path != "" {
        bytes, error := os.read_entire_file(schema_path, context.allocator)
        if error != nil {
            fmt.eprintln("cannot read", schema_path)
            os.exit(1)
        }
        schema = string(bytes)
    } else if server != "" && database != "" {
        secure: bool = strings.has_prefix(server, "https://")
        server = strings.trim_prefix(strings.trim_prefix(server, "https://"), "http://")
        port: int = 443 if secure else 3000
        if colon := strings.last_index_byte(server, ':'); colon >= 0 {
            port = strconv.parse_int(server[colon + 1:]) or_else port
            server = server[:colon]
        }
        response := make([]u8, 1 << 20)
        result: spacetimedb.HttpResult = spacetimedb.DatabaseSchema({host = server, port = port, secure = secure}, database, "", response)
        if !result.ok || result.status != 200 {
            fmt.eprintln("could not read the schema of", database, "from", server)
            os.exit(1)
        }
        schema = string(result.body)
        keys_response := make([]u8, 1 << 20)
        keys: spacetimedb.HttpResult = spacetimedb.DatabaseSchema({host = server, port = port, secure = secure}, database, "", keys_response, 10)
        if keys.ok && keys.status == 200 { schema_v10 = string(keys.body) }      // an older server has none: views stay without keys
    } else {
        fmt.eprintln("usage: generate (--schema file.json | --server [https://]host[:port] --database name) [--schema-v10 file.json] [--out db.gd] [--class Name]")
        os.exit(2)
    }
    source, problem := gdscript.Generate(schema, {class_name = class_name, schema_v10 = schema_v10})
    if problem != "" {
        fmt.eprintln(problem)
        os.exit(1)
    }
    if out == "" {
        fmt.print(source)
        return
    }
    if error := os.write_entire_file(out, source); error != nil {
        fmt.eprintln("cannot write", out)
        os.exit(1)
    }
    fmt.println("wrote", out)
}

package main

import "core:fmt"
import "core:os"

main :: proc() {
    data := make([]byte, 545832)
    for &b, i in data { b = byte(i * 7) }
    fmt.println("write src:", os.write_entire_file("/tmp/zz_src.bin", data))
    st, _ := os.stat("/tmp/zz_src.bin", context.allocator)
    fmt.println("src size:", st.size)
    back, err := os.read_entire_file("/tmp/zz_src.bin", context.allocator)
    fmt.println("read back:", len(back), err)
    fmt.println("write copy:", os.write_entire_file("/tmp/zz_dst.bin", back))
    st2, _ := os.stat("/tmp/zz_dst.bin", context.allocator)
    fmt.println("dst size:", st2.size)
    os.remove("/tmp/zz_dst2.bin")
    fmt.println("rename:", os.rename("/tmp/zz_dst.bin", "/tmp/zz_dst2.bin"))
    st3, _ := os.stat("/tmp/zz_dst2.bin", context.allocator)
    fmt.println("renamed size:", st3.size)
}

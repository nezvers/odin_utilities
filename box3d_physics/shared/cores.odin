#+build !js
package box3d_shared

import "core:os"

GetNumberOfCores :: proc() -> int {
    return max(1, os.get_processor_core_count())
}

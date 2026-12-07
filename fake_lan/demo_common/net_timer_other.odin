#+build !windows
package demo_common

import "core:time"

NetTimer :: struct {}

net_timer_open :: proc() -> NetTimer { return {} }
net_timer_wait :: proc(timer: NetTimer, period: time.Duration) { time.sleep(period) }
net_timer_close :: proc(timer: NetTimer) {}

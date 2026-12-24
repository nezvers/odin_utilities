# thread_lanes

## Build and run

Run from this folder (`cd thread_lanes`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet  # tests
```

SPMD fan out for non realtime work (the lane model of the RAD Debugger): `thread_lanes.Run(count, Work, user)` runs the same `Work` on `count` lanes (the caller is lane 0), and a lane divides
the work with `LaneRange(lane, n)`, waits for the others with `LaneSync`, and shares a small value with `LaneBroadcast(lane, &value, source)`. No task queue, no allocation while it runs.
`PoolInit(pool, size)` / `PoolRun(pool, count, Work, user)` / `PoolFinit` do the same on threads that stay alive (the workers sleep on a semaphore: a run costs a wake up, not a thread start; one caller at a time, the pool must not move). Not for the audio thread (it takes locks and waits). Not for the web (`#+build !js`). Test: `odin test . -strict-style -vet`. No demos: nothing is drawn.

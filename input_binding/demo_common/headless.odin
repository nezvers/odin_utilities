package demo_common

// What a run without a framework needs: the adapter that works on the keys of the kit (the framework demos set their own). demo_kit/tool/random calls it.
HeadlessSetup :: proc() {
    adapter = KitAdapter()
}

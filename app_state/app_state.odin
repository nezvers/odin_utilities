package AppState

AppState :: struct {
    enter: proc(),
    exit: proc(),
    update: proc(),
    draw: proc(),
    name: string,
}

AppStatePtr :: ^AppState

AppStateChange :: proc(current: ^AppStatePtr, new_state: ^AppState){
    if new_state == current^ {
        return
    }
    // the state that is being left exits, not the one that is entered
    if current^ != nil && current^.exit != nil {
        current^.exit()
    }

    current^ = new_state

    if current^.enter != nil {
        current^.enter()
    }
}

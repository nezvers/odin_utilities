package ui_editor

// The source files of a project that hold layout functions and styles. A name is looked for in the file that uses it first, then in the others.

Project :: struct {
    documents: [dynamic]^Document,      // on the heap one by one: a pointer to one stays good
    draft: ThemeDraft,                  // changes of a theme that are not in its source yet
    library: [dynamic]^Document,        // the layouts of the library's own widgets, to read only (holds.odin)
}

// Adds a source; the document is kept also when it does not parse (`failed`), so the editor can say so
ProjectAdd :: proc(project: ^Project, path: string, source: string) -> ^Document {
    document: ^Document = new(Document)
    DocumentRead(document, path, source)
    append(&project.documents, document)
    return document
}

ProjectFree :: proc(project: ^Project) {
    for document in project.documents {
        DocumentFree(document)
        free(document)
    }
    LibraryFree(project)
    delete(project.documents)
    DraftFree(&project.draft)
    project^ = {}
}

@(private)
LibraryFree :: proc(project: ^Project) {
    for document in project.library {
        DocumentFree(document)
        free(document)
    }
    delete(project.library)
    project.library = {}
}

@(private)
inProject :: proc(project: ^Project, near: ^Document, name: string, find: proc(document: ^Document, name: string) -> ^$T) -> (^Document, ^T) {
    if near != nil {
        if found := find(near, name); found != nil { return near, found }
    }
    for document in project.documents {
        if document == near { continue }
        if found := find(document, name); found != nil { return document, found }
    }
    return nil, nil
}

LayoutIn :: proc(project: ^Project, near: ^Document, name: string) -> (^Document, ^LayoutFunction) { return inProject(project, near, name, LayoutFind) }
StyleIn :: proc(project: ^Project, near: ^Document, name: string) -> (^Document, ^StyleValue) { return inProject(project, near, name, StyleFind) }
StructIn :: proc(project: ^Project, near: ^Document, name: string) -> (^Document, ^StructType) { return inProject(project, near, name, StructFind) }

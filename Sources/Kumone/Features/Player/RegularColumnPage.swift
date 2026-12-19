/// The regular now-playing page's right column (switched by `RegularColumnSwitch`).
enum RegularColumnPage: Hashable {
    case lyrics, comments
    #if os(macOS)
    case queue
    #endif
}

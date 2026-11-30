import Foundation

/// Window navigation is supplied by the desktop host; execution and data stay in the kit.
@MainActor
public enum ModelCraftNavigation {
    public enum Destination {
        case newThread(Project?)
        case thread(Thread)
        case modelStore
        case downloadedModels
        case connectors
        case schedules
    }

    public static var open: ((Destination) -> Void)?
    public static var willDeleteThread: ((Thread) -> Void)?

    static func show(_ destination: Destination) throws {
        guard let open else {
            throw RuntimeError("Window navigation is unavailable in this host.")
        }
        open(destination)
    }
}

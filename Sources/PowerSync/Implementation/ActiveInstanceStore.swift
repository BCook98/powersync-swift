final class DatabaseGroupCollection: Sendable {
    private struct Entry {
        let data: ActiveDatabaseGroupData
        var references: Int
    }

    private let groups: Mutex<[Entry]> = Mutex([])

    /// Drops one instance's reference to `data`. The group is forgotten only when its last
    /// instance lets go, and only that exact group: a newer group registered under the same
    /// identifier is never removed by an older instance.
    fileprivate func release(data: ActiveDatabaseGroupData) {
        groups.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.data === data }) else { return }
            entries[index].references -= 1
            if entries[index].references <= 0 {
                entries.remove(at: index)
            }
        }
    }

    func referenceGroup(identifier: String, logger: LoggerProtocol) -> ActiveDatabaseGroup {
        groups.withLock { entries in
            let data: ActiveDatabaseGroupData
            if let index = entries.firstIndex(where: { $0.data.identifier == identifier }) {
                logger.warning("""
Multiple PowerSync instances for the same database have been detected.
This can cause unexpected results.
Please check your PowerSync client instantiation logic if this is not intentional.
""", tag: "DatabaseGroupCollection")
                entries[index].references += 1
                data = entries[index].data
            } else {
                data = ActiveDatabaseGroupData(identifier: identifier)
                entries.append(Entry(data: data, references: 1))
            }

            return ActiveDatabaseGroup(data: data, collection: self)
        }
    }
    
    static let shared = DatabaseGroupCollection()
}

private final class ActiveDatabaseGroupData: Sendable {
    let identifier: String
    let syncCoordinator = SyncCoordinator()

    init(identifier: String) {
        self.identifier = identifier
    }
}

/// A collection  of PowerSync databases with the same path / identifier.
///
/// We expect that each group will only ever have one database because we encourage users to write their databases as
/// singletons. We print a warning when two databases are part of the same group.
/// Additionally, we want to avoid two databases in the same group having a sync stream open at the same time to avoid
/// duplicate resources being used. For this reason, each active database group has a single sync coordinator actor
/// responsible for initializing the sync process for all databases in the group.
///
/// Every instance owns exactly one reference to its group. The reference is released when that
/// instance is closed or deallocated, whichever comes first, and never twice. The group stays
/// registered while any instance still holds a reference, so an instance that is still open keeps
/// every later instance for the same database on its sync coordinator, whatever order the older
/// instances are closed or deallocated in.
final class ActiveDatabaseGroup: Sendable {
    fileprivate let data: ActiveDatabaseGroupData
    private let collection: DatabaseGroupCollection
    private let released = Mutex(false)

    fileprivate init(data: ActiveDatabaseGroupData, collection: DatabaseGroupCollection) {
        self.data = data
        self.collection = collection
    }

    var syncCoordinator: SyncCoordinator {
        data.syncCoordinator
    }

    /// Gives up this instance's reference. Safe to call more than once.
    func release() {
        let alreadyReleased = released.withLock { released in
            defer { released = true }
            return released
        }
        if !alreadyReleased {
            collection.release(data: data)
        }
    }

    deinit {
        release()
    }
}

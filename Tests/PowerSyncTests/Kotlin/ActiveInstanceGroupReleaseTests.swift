import Foundation
@testable import PowerSync
import Testing

/// Each instance holds one reference to its database group. The reference is released when that
/// instance closes or deallocates, never twice and never by name, so a live instance keeps every
/// later instance for the same database on one sync coordinator, whatever order the older
/// instances go away in.
@Suite
struct ActiveInstanceGroupReleaseTests {
    private static let multipleInstancesWarning = "Multiple PowerSync instances for the same database have been detected."

    private struct Opened {
        let database: PowerSyncDatabaseImpl
        let warnings: TestLogWriterAdapter

        var warned: Bool {
            warnings.getLogs().contains { $0.contains(ActiveInstanceGroupReleaseTests.multipleInstancesWarning) }
        }
    }

    private func open(_ collection: DatabaseGroupCollection, identifier: String = "shared") -> Opened {
        let warnings = TestLogWriterAdapter()
        let logger = DefaultLogger(minSeverity: .warning, writers: [warnings])
        let database = PowerSyncDatabaseImpl(
            identifier: identifier,
            activeInstanceStore: collection,
            logger: logger,
            pool: AsyncConnectionPool(location: .inMemory, logger: DefaultLogger()),
            customHttpClient: nil,
            schema: Schema()
        )
        return Opened(database: database, warnings: warnings)
    }

    @Test func olderInstanceDeallocationKeepsTheGroupOfALiveNewerInstance() async throws {
        let collection = DatabaseGroupCollection()
        var older: Opened? = open(collection)
        let newer = open(collection)
        #expect(newer.warned)
        let coordinator = newer.database.group.syncCoordinator

        older = nil

        let third = open(collection)
        #expect(third.warned)
        #expect(third.database.group.syncCoordinator === coordinator)
        withExtendedLifetime((newer, third)) {}
        _ = older
    }

    @Test func closingAnInstanceReleasesItsReferenceButNotTheOthers() async throws {
        let collection = DatabaseGroupCollection()
        let first = open(collection)
        let second = open(collection)
        #expect(second.warned)
        let coordinator = second.database.group.syncCoordinator

        try await first.database.close()

        let third = open(collection)
        #expect(third.warned)
        #expect(third.database.group.syncCoordinator === coordinator)
        withExtendedLifetime((first, second, third)) {}
    }

    @Test func closingThenDeallocatingOneInstanceReleasesItOnce() async throws {
        let collection = DatabaseGroupCollection()
        var first: Opened? = open(collection)
        let second = open(collection)
        let coordinator = second.database.group.syncCoordinator

        try await first?.database.close()
        first = nil

        let third = open(collection)
        #expect(third.warned)
        #expect(third.database.group.syncCoordinator === coordinator)
        withExtendedLifetime((second, third)) {}
        _ = first
    }

    @Test func aReleasedInstanceDoesNotRemoveALaterGroupWhenItDeallocates() async throws {
        let collection = DatabaseGroupCollection()
        var first: Opened? = open(collection)
        try await first?.database.close()

        // The only instance of the first group was closed, so this opens a new group.
        let second = open(collection)
        #expect(!second.warned)
        let coordinator = second.database.group.syncCoordinator
        #expect(coordinator !== first?.database.group.syncCoordinator)

        first = nil

        let third = open(collection)
        #expect(third.warned)
        #expect(third.database.group.syncCoordinator === coordinator)
        withExtendedLifetime((second, third)) {}
        _ = first
    }

    @Test func theLastReleaseForgetsTheGroup() async throws {
        let collection = DatabaseGroupCollection()
        let first = open(collection)
        let second = open(collection)
        let coordinator = first.database.group.syncCoordinator
        try await first.database.close()
        try await second.database.close()

        let third = open(collection)
        #expect(!third.warned)
        #expect(third.database.group.syncCoordinator !== coordinator)
        withExtendedLifetime((first, second, third)) {}
    }

    @Test func newerInstanceDeallocatingFirstLeavesTheOlderOneInTheGroup() async throws {
        let collection = DatabaseGroupCollection()
        let older = open(collection)
        var newer: Opened? = open(collection)
        newer = nil

        let third = open(collection)
        #expect(third.warned)
        #expect(third.database.group.syncCoordinator === older.database.group.syncCoordinator)
        withExtendedLifetime((older, third)) {}
        _ = newer
    }

    @Test func differentDatabasesNeverShareAGroup() async throws {
        let collection = DatabaseGroupCollection()
        let one = open(collection, identifier: "one")
        let two = open(collection, identifier: "two")
        #expect(!two.warned)
        #expect(one.database.group.syncCoordinator !== two.database.group.syncCoordinator)
        try await one.database.close()
        let again = open(collection, identifier: "two")
        #expect(again.database.group.syncCoordinator === two.database.group.syncCoordinator)
        withExtendedLifetime((one, two, again)) {}
    }
}

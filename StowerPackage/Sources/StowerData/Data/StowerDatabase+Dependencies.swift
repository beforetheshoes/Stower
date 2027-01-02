import Dependencies
import SQLiteData

private enum CloudSyncClientKey: DependencyKey {
    static let liveValue: CloudSyncClient = .noop
    static let testValue: CloudSyncClient = .noop
}

private enum SyncDiagnosticsClientKey: DependencyKey {
    static let liveValue: SyncDiagnosticsClient = .noop
    static let testValue: SyncDiagnosticsClient = .noop
}

extension DependencyValues {
    public var cloudSyncClient: CloudSyncClient {
        get { self[CloudSyncClientKey.self] }
        set { self[CloudSyncClientKey.self] = newValue }
    }

    public var syncDiagnosticsClient: SyncDiagnosticsClient {
        get { self[SyncDiagnosticsClientKey.self] }
        set { self[SyncDiagnosticsClientKey.self] = newValue }
    }

    public mutating func bootstrapStowerDatabase(
        enableSync: Bool = true,
        syncEngineDelegate: (any SyncEngineDelegate)? = nil
    ) throws {
        let database = try StowerDatabase.makeDatabase()
        defaultDatabase = database
        @Dependency(\.context)
        var context

        if enableSync {
            let (client, engine) = StowerDatabase.makeCloudSyncClient(
                database: database,
                syncEngineDelegate: syncEngineDelegate,
                recordSource: context == .live
                    ? .live(containerIdentifier: StowerDatabase.cloudKitContainerID)
                    : nil
            )
            cloudSyncClient = client
            if let engine { defaultSyncEngine = engine }
        } else {
            cloudSyncClient = .noop
        }

        syncDiagnosticsClient = SyncDiagnosticsClient(
            load: StowerDatabase.makeDiagnosticsLoad(database: database)
        )
        storageMaintenanceClient = .live(database: database)
        itemStorageClient = .live(database: database)
        if context == .live {
            cloudAssetClient = .live(containerIdentifier: StowerDatabase.cloudKitContainerID)
        }
        stowerRepository = .live(database: database, cloudSyncClient: cloudSyncClient)
    }
}

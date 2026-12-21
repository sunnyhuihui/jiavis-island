import CloudKit
import Foundation

/// A private database shared by the two signed app IDs. The ordinary local build has no container.
public final class WristCloudStore {
    public static let type = "JarvisSignal"
    public static let category = "JARVIS_REQUEST_V1"
    public static var containerID: String? {
        guard let name = Bundle.main.object(forInfoDictionaryKey:"JarvisCloudContainer") as? String,
              name.hasPrefix("iCloud."), name.count > 7 else { return nil }
        return name
    }
    public static var configured: Bool { containerID != nil }

    private let container: CKContainer
    private let database: CKDatabase

    public init?() {
        guard let containerID = Self.containerID else { return nil }
        container = CKContainer(identifier:containerID)
        database = container.privateCloudDatabase
    }

    public func check() async throws {
        guard try await container.accountStatus() == .available else { throw CKError(.notAuthenticated) }
    }

    public static func record(_ item: WristEvent, source: String) throws -> CKRecord {
        let row = CKRecord(recordType:type,recordID:.init(recordName:item.id.uuidString))
        row["kind"] = item.kind.rawValue
        row["source"] = source
        row["sentAt"] = item.created
        row.encryptedValues["payload"] = try JSONEncoder().encode(item)
        return row
    }

    public static func event(_ row: CKRecord) -> WristEvent? {
        guard row.recordType == type, let data = row.encryptedValues["payload"] as? Data, data.count <= 2048,
              var item = try? JSONDecoder().decode(WristEvent.self,from:data),
              item.id.uuidString == row.recordID.recordName, item.kind.rawValue == row["kind"] as? String,
              item.result == nil else { return nil }
        if let result = row.encryptedValues["outcome"] as? String {
            item.result = WristEvent.Result(rawValue:result) ?? .closed
        }
        return item
    }

    public static func choice(_ row: CKRecord, for event: WristEvent, now: Date = Date()) -> WristChoice? {
        guard event.canRespond(at:now), Self.event(row) == event,
              let data = row.encryptedValues["choice"] as? Data, data.count <= 256,
              let response = try? JSONDecoder().decode(WristChoice.self,from:data),
              response.id == event.id else { return nil }
        return response
    }

    public func publish(_ event: WristEvent, source: String) async throws {
        try Task.checkCancellation()
        _ = try await database.save(Self.record(event,source:source))
    }

    public func fetch(_ ids: [UUID]) async throws -> [CKRecord] {
        guard !ids.isEmpty else { return [] }
        let result = try await database.records(for:ids.map { CKRecord.ID(recordName:$0.uuidString) })
        return try result.values.compactMap {
            do { return try $0.get() }
            catch let error as CKError where error.code == .unknownItem { return nil }
        }
    }

    public func resolve(_ id: UUID, result: WristEvent.Result) async throws {
        let row = try await database.record(for:.init(recordName:id.uuidString))
        row.encryptedValues["outcome"] = result.rawValue
        _ = try await database.save(row)
    }

    public func delete(_ ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        let result = try await database.modifyRecords(saving:[],deleting:ids.map { .init(recordName:$0.uuidString) },
                                                       atomically:false)
        for outcome in result.deleteResults.values {
            do { _ = try outcome.get() }
            catch let error as CKError where error.code == .unknownItem { continue }
        }
    }

    public func clearPrevious(source: String) async throws {
        let query = CKQuery(recordType:Self.type,predicate:NSPredicate(format:"source == %@",source))
        // No other Mac's rows. The owner ID is per installation.
        while !Task.isCancelled {
            let records = try await database.records(matching:query,desiredKeys:[],resultsLimit:100)
            let ids = records.matchResults.compactMap { UUID(uuidString:$0.0.recordName) }
            guard !ids.isEmpty else { return }
            try await delete(ids)
            if records.queryCursor == nil { return }
        }
    }

    /// A restarted Watch can see an outstanding choice before the Mac posts its receipt.
    /// These cards stay visible, but must not offer another action.
    public static func awaitingReceipt(_ row: CKRecord, for event: WristEvent, now: Date = Date()) -> Bool {
        event.canRespond(at:now) && row.encryptedValues["choice"] != nil
    }

    public func recent() async throws -> [CKRecord] {
        let query = CKQuery(recordType:Self.type,predicate:NSPredicate(format:"sentAt > %@", (Date()-3600) as NSDate))
        query.sortDescriptors = [NSSortDescriptor(key:"sentAt",ascending:false)]
        let records = try await database.records(matching:query,resultsLimit:100)
        return try records.matchResults.map { try $0.1.get() }
    }

    /// Optimistic write using the original record change tag. Competing answers can't overwrite one another.
    public func submit(_ choice: WristChoice, event: WristEvent) async throws {
        let row = try await database.record(for:.init(recordName:choice.id.uuidString))
        guard event.id == choice.id, Self.event(row) == event, event.canRespond(at:Date()),
              row.encryptedValues["choice"] == nil else { throw CKError(.serverRecordChanged) }
        row.encryptedValues["choice"] = try JSONEncoder().encode(choice)
        try Task.checkCancellation()
        _ = try await database.save(row)
    }

    public static func subscription(_ kind: WristEvent.Kind) -> CKQuerySubscription {
        let sub = CKQuerySubscription(recordType:type,predicate:NSPredicate(format:"kind == %@",kind.rawValue),
                                      subscriptionID:"jarvis-v1-" + kind.rawValue,options:.firesOnRecordCreation)
        let info = CKSubscription.NotificationInfo()
        // No project, content, file name or command on the lock screen.
        info.alertBody = kind == .approval ? "有一项操作等你确认。打开后可查看详情。" : "Jarvis · " + kind.title
        info.soundName = "default"
        if kind == .approval { info.category = category }
        sub.notificationInfo = info
        return sub
    }

    public func subscribe(_ enabled: Bool) async throws {
        let all = WristEvent.Kind.allCases.map(Self.subscription)
        let ids = Set(all.map(\.subscriptionID))
        let existing = try await database.allSubscriptions().map(\.subscriptionID).filter { ids.contains($0) }
        let create = enabled ? all.filter { !existing.contains($0.subscriptionID) } : []
        let remove = enabled ? [] : existing
        guard !create.isEmpty || !remove.isEmpty else { return }
        let result = try await database.modifySubscriptions(saving:create,deleting:remove)
        for value in result.saveResults.values { _ = try value.get() }
        for value in result.deleteResults.values { _ = try value.get() }
    }
}

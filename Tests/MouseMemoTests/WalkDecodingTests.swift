import XCTest
@testable import MouseMemo

/// 遛狗相关的备份解码：当前格式、旧版没有这些字段的格式、里面混着坏记录的格式都要能读。
/// 样例是冻结在用例里的虚构数据
final class WalkDecodingTests: XCTestCase {

    private var isoDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func decode(_ json: String) throws -> PetFeedingBackupPayload {
        try isoDecoder.decode(PetFeedingBackupPayload.self, from: Data(json.utf8))
    }

    private func iso(_ text: String) -> Date? {
        ISO8601DateFormatter().date(from: text)
    }

    /// 当前格式：一条完好的手表记录、一条缺编号的坏记录、一条来源和标记里有不认识值的记录
    private static let currentBackup = """
    {
      "formatVersion": 1,
      "exportedAt": "2026-06-10T08:00:00Z",
      "pets": [],
      "foods": [],
      "logs": [],
      "walkSessions": [
        {
          "id": "10000000-0000-4000-8000-000000000011",
          "petID": "10000000-0000-4000-8000-000000000001",
          "startedAt": "2026-06-09T08:10:00Z",
          "dayKey": "2026-06-09",
          "endedAt": "2026-06-09T08:42:00Z",
          "distanceM": 1620,
          "movingSeconds": 1680,
          "stopSeconds": 240,
          "stopCount": 2,
          "speedHistogram": [0, 120, 300, 0, 0, 0, 60],
          "speedByMinute": [1.2, 1.3, 0],
          "vehicleMinutes": [],
          "excludedDistanceM": 0,
          "source": "appleWatch",
          "healthWorkoutUUID": "20000000-0000-4000-8000-000000000001",
          "flags": ["suspectedVehicle", "someFutureFlag"],
          "note": "去了公园",
          "createdAt": "2026-06-09T08:42:10Z"
        },
        {
          "petID": "10000000-0000-4000-8000-000000000001",
          "startedAt": "2026-06-09T09:00:00Z"
        },
        "不是一条记录",
        {
          "id": "10000000-0000-4000-8000-000000000013",
          "petID": "10000000-0000-4000-8000-000000000001",
          "startedAt": "2026-06-09T20:00:00Z",
          "distanceM": "abc",
          "stopCount": 1e300,
          "source": "gpsCollar",
          "flags": ["poorAccuracy", "anotherFutureFlag"],
          "speedHistogram": [2, 3]
        }
      ],
      "restDayMarks": [
        {"id": "10000000-0000-4000-8000-000000000019", "petID": "10000000-0000-4000-8000-000000000001", "dayKey": "2026-06-08", "note": "下雨"},
        {"dayKey": "2026-06-07"}
      ],
      "dismissedHealthWorkoutIDs": ["not-a-uuid", "20000000-0000-4000-8000-000000000002"],
      "walkRoutes": [
        {"sessionID": "10000000-0000-4000-8000-000000000011", "route": {"latitude": [31.2, 31.2001], "longitude": [121.4, 121.4001], "secondOffsets": [0, 60], "breaks": [1]}}
      ]
    }
    """

    /// 坏的那一条被跳过，其余照常；不认识的值按约定处理，不拖垮整份备份
    func testCurrentBackupSkipsBrokenSessionsAndToleratesUnknownValues() throws {
        let payload = try decode(Self.currentBackup)

        let sessions = try XCTUnwrap(payload.walkSessions)
        XCTAssertEqual(sessions.count, 2)

        let watch = try XCTUnwrap(sessions.first { $0.id.uuidString == "10000000-0000-4000-8000-000000000011" })
        XCTAssertEqual(watch.source, .appleWatch)
        XCTAssertEqual(watch.dayKey, "2026-06-09")
        XCTAssertEqual(watch.distanceM, 1620, accuracy: 0.001)
        XCTAssertEqual(watch.stopCount, 2)
        XCTAssertEqual(watch.speedHistogram, [0, 120, 300, 0, 0, 0, 60])
        XCTAssertEqual(watch.lowSpeedSeconds, 420, accuracy: 0.001)
        XCTAssertEqual(watch.moderatePlusSeconds, 60, accuracy: 0.001)
        // 标记里不认识的值丢掉
        XCTAssertEqual(watch.flags, [.suspectedVehicle])
        XCTAssertNil(watch.manualDistanceM)
        XCTAssertEqual(watch.healthWorkoutUUID, UUID(uuidString: "20000000-0000-4000-8000-000000000001"))
        let expectedStart = try XCTUnwrap(iso("2026-06-09T08:10:00Z"))
        XCTAssertEqual(watch.startedAt.timeIntervalSince(expectedStart), 0, accuracy: 1)

        let odd = try XCTUnwrap(sessions.first { $0.id.uuidString == "10000000-0000-4000-8000-000000000013" })
        // 不认识的来源按补录
        XCTAssertEqual(odd.source, .manual)
        XCTAssertEqual(odd.flags, [.poorAccuracy])
        // 类型不对或超出范围的数值给 0，缺的字符串给空
        XCTAssertEqual(odd.distanceM, 0)
        XCTAssertEqual(odd.stopCount, 0)
        XCTAssertEqual(odd.speedHistogram, [2, 3])
        XCTAssertEqual(odd.dayKey, "")
        XCTAssertNil(odd.endedAt)

        let marks = try XCTUnwrap(payload.restDayMarks)
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks.first?.note, "下雨")
        XCTAssertEqual(payload.dismissedHealthWorkoutIDs?.count, 1)
        XCTAssertEqual(payload.dismissedHealthWorkoutIDs?.first, UUID(uuidString: "20000000-0000-4000-8000-000000000002"))
        let routes = try XCTUnwrap(payload.walkRoutes)
        XCTAssertEqual(routes.count, 1)
        XCTAssertEqual(routes.first?.route.latitude, [31.2, 31.2001])
        XCTAssertEqual(routes.first?.route.secondOffsets, [0, 60])
        XCTAssertEqual(routes.first?.route.breaks, [1])
    }

    /// 没有断点字段的旧路线照常能读
    func testRouteWithoutBreaksField() throws {
        let route = try JSONDecoder().decode(WalkRoute.self, from: Data(#"{"latitude":[31.2,31.3],"longitude":[121.4,121.5],"secondOffsets":[0,30]}"#.utf8))
        XCTAssertEqual(route.pointCount, 2)
        XCTAssertEqual(route.breaks, [])
    }

    /// 旧版备份没有遛狗相关的字段：解出来都是 nil，别的照常
    func testLegacyBackupWithoutWalkFields() throws {
        let payload = try decode("""
        {"formatVersion":1,"exportedAt":"2026-06-10T08:00:00Z","pets":[],"foods":[],"logs":[]}
        """)
        XCTAssertNil(payload.walkSessions)
        XCTAssertNil(payload.restDayMarks)
        XCTAssertNil(payload.dismissedHealthWorkoutIDs)
        XCTAssertNil(payload.walkRoutes)
        XCTAssertNil(payload.weightLogs)
    }

    /// 原有字段仍然是严格解码：缺了关键字段的文件照样判为无法识别
    func testMalformedBackupStillFails() {
        XCTAssertThrowsError(try decode("{\"formatVersion\":1}"))
        XCTAssertThrowsError(try decode("{\"formatVersion\":\"x\",\"exportedAt\":\"2026-06-10T08:00:00Z\",\"pets\":[],\"foods\":[],\"logs\":[]}"))
    }

    /// 手表心率字段：有就解出来，缺字段或类型不对当没有；配速按有效距离和时长算，格式化按 分'秒"/公里
    func testHeartRateFieldsAndPace() throws {
        let json = """
        {
          "formatVersion": 1,
          "exportedAt": "2026-12-16T08:00:00Z",
          "pets": [],
          "foods": [],
          "logs": [],
          "walkSessions": [
            {
              "id": "10000000-0000-4000-8000-000000000021",
              "petID": "10000000-0000-4000-8000-000000000001",
              "startedAt": "2026-12-15T13:41:00Z",
              "dayKey": "2026-12-15",
              "endedAt": "2026-12-15T13:47:35Z",
              "distanceM": 429,
              "source": "appleWatch",
              "flags": ["noRoute"],
              "averageHeartRate": 103,
              "maxHeartRate": 122
            },
            {
              "id": "10000000-0000-4000-8000-000000000022",
              "petID": "10000000-0000-4000-8000-000000000001",
              "startedAt": "2026-12-15T14:00:00Z",
              "dayKey": "2026-12-15",
              "endedAt": "2026-12-15T14:10:00Z",
              "distanceM": 1000,
              "source": "tracked",
              "averageHeartRate": "bad",
              "maxHeartRate": null
            }
          ]
        }
        """
        let payload = try decode(json)
        let sessions = try XCTUnwrap(payload.walkSessions)
        XCTAssertEqual(sessions.count, 2)

        let watch = try XCTUnwrap(sessions.first { $0.id.uuidString == "10000000-0000-4000-8000-000000000021" })
        XCTAssertEqual(watch.averageHeartRate, 103)
        XCTAssertEqual(watch.maxHeartRate, 122)
        // 6 分 35 秒（395 秒）走 429 米 ≈ 15'21"/公里，和手表上显示的配速一致
        let pace = try XCTUnwrap(watch.averagePaceSecondsPerKm)
        XCTAssertEqual(pace, 395 / 0.429, accuracy: 0.01)
        XCTAssertEqual(WalkFormat.pace(pace), "15'21\"/公里")
        XCTAssertEqual(WalkFormat.heartRate(103.4), "103 次/分")
        XCTAssertEqual(WalkFormat.pace(0), "—")
        XCTAssertEqual(WalkFormat.heartRate(0), "—")

        // 编码再解码心率不丢
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let roundTripped = try isoDecoder.decode(WalkSession.self, from: encoder.encode(watch))
        XCTAssertEqual(roundTripped.averageHeartRate, 103)
        XCTAssertEqual(roundTripped.maxHeartRate, 122)

        // 类型不对或为 null 的心率当没有；手机记录配速同样按距离和时长算（10 分钟 1 公里 = 10'00"）
        let tracked = try XCTUnwrap(sessions.first { $0.id.uuidString == "10000000-0000-4000-8000-000000000022" })
        XCTAssertNil(tracked.averageHeartRate)
        XCTAssertNil(tracked.maxHeartRate)
        XCTAssertEqual(try XCTUnwrap(tracked.averagePaceSecondsPerKm), 600, accuracy: 0.001)
        XCTAssertEqual(WalkFormat.pace(600), "10'00\"/公里")

        // 没有距离算不出配速
        var noDistance = tracked
        noDistance.distanceM = 0
        XCTAssertNil(noDistance.averagePaceSecondsPerKm)
    }

    /// 分段配速字段：旧备份缺字段为空数组，坏段丢掉，编码回环不丢
    func testPaceSplitsDecoding() throws {
        let json = """
        {
          "formatVersion": 1,
          "exportedAt": "2026-12-16T08:00:00Z",
          "pets": [],
          "foods": [],
          "logs": [],
          "walkSessions": [
            {
              "id": "10000000-0000-4000-8000-000000000031",
              "petID": "10000000-0000-4000-8000-000000000001",
              "startedAt": "2026-12-15T13:41:00Z",
              "dayKey": "2026-12-15",
              "endedAt": "2026-12-15T13:47:35Z",
              "distanceM": 429,
              "source": "appleWatch",
              "flags": ["noRoute"],
              "paceSplitsVersion": 2,
              "paceSplits": [
                { "distanceM": 250, "durationSeconds": 217, "averageHeartRate": 90 },
                { "distanceM": 179, "durationSeconds": 178, "averageHeartRate": 116 },
                { "distanceM": 0, "durationSeconds": 10 },
                { "distanceM": "bad" }
              ]
            },
            {
              "id": "10000000-0000-4000-8000-000000000032",
              "petID": "10000000-0000-4000-8000-000000000001",
              "startedAt": "2026-12-15T14:00:00Z",
              "dayKey": "2026-12-15",
              "distanceM": 1000,
              "source": "tracked"
            }
          ]
        }
        """
        let payload = try decode(json)
        let sessions = try XCTUnwrap(payload.walkSessions)
        let watch = try XCTUnwrap(sessions.first { $0.id.uuidString == "10000000-0000-4000-8000-000000000031" })
        // 两条有效分段；距离为 0 或类型不对的坏段被丢掉
        XCTAssertEqual(watch.paceSplits.count, 2)
        XCTAssertEqual(watch.paceSplits[0].distanceM, 250)
        XCTAssertEqual(watch.paceSplits[0].durationSeconds, 217)
        XCTAssertEqual(watch.paceSplits[0].averageHeartRate, 90)
        XCTAssertEqual(try XCTUnwrap(watch.paceSplits[0].paceSecondsPerKm), 217 / 0.25, accuracy: 0.001)
        XCTAssertEqual(watch.paceSplits[1].distanceM, 179)
        XCTAssertEqual(watch.paceSplits[1].averageHeartRate, 116)
        XCTAssertEqual(watch.paceSplitsVersion, 2)

        // 旧备份没有 paceSplits 字段和版本号：空数组、版本 0（刷新时会按新算法重算）
        let tracked = try XCTUnwrap(sessions.first { $0.id.uuidString == "10000000-0000-4000-8000-000000000032" })
        XCTAssertTrue(tracked.paceSplits.isEmpty)
        XCTAssertEqual(tracked.paceSplitsVersion, 0)

        // 编码再解码分段和版本不丢
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let roundTripped = try isoDecoder.decode(WalkSession.self, from: encoder.encode(watch))
        XCTAssertEqual(roundTripped.paceSplits, watch.paceSplits)
        XCTAssertEqual(roundTripped.paceSplitsVersion, 2)
    }

    /// 编码后再解码，记录、标记和路线不变
    func testRoundTrip() throws {
        let first = try decode(Self.currentBackup)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let second = try isoDecoder.decode(PetFeedingBackupPayload.self, from: encoder.encode(first))
        XCTAssertEqual(first.walkSessions, second.walkSessions)
        XCTAssertEqual(first.restDayMarks, second.restDayMarks)
        XCTAssertEqual(first.dismissedHealthWorkoutIDs, second.dismissedHealthWorkoutIDs)
        XCTAssertEqual(first.walkRoutes, second.walkRoutes)
    }

    /// 派生值：手动改过的距离优先，中高强度只数 1.5 m/s 以上的格子
    func testDerivedValues() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var session = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-06-09",
            endedAt: nil,
            distanceM: 1000,
            speedHistogram: [0, 100, 100, 100, 100, 100, 60, 0, 0, 0, 0, 0, 30],
            source: .tracked
        )
        XCTAssertEqual(session.effectiveDistanceM, 1000, accuracy: 0.001)
        XCTAssertEqual(session.moderatePlusSeconds, 90, accuracy: 0.001)
        XCTAssertEqual(session.lowSpeedSeconds, 500, accuracy: 0.001)
        XCTAssertEqual(session.durationSeconds(now: now.addingTimeInterval(600)), 600, accuracy: 0.001)
        XCTAssertTrue(session.hasSpeedZones)

        session.manualDistanceM = 1200
        XCTAssertEqual(session.effectiveDistanceM, 1200, accuracy: 0.001)
    }

    /// 排便性状字段：旧记录缺字段当未标，未知字符串当未标，尿事件强制为 nil，回环编码不丢
    func testPoopConsistencyDecoding() throws {
        let json = """
        [
          {"kind": "poop", "timestamp": "2026-12-30T08:00:00Z", "consistency": "hard"},
          {"kind": "poop", "timestamp": "2026-12-30T08:05:00Z", "consistency": "soft"},
          {"kind": "poop", "timestamp": "2026-12-30T08:10:00Z", "consistency": "watery"},
          {"kind": "poop", "timestamp": "2026-12-30T08:15:00Z"},
          {"kind": "poop", "timestamp": "2026-12-30T08:20:00Z", "consistency": "unknown"},
          {"kind": "pee",  "timestamp": "2026-12-30T08:25:00Z", "consistency": "soft"}
        ]
        """
        let events = try isoDecoder.decode([WalkEvent].self, from: Data(json.utf8))
        XCTAssertEqual(events.count, 6)
        XCTAssertEqual(events[0].consistency, .hard)
        XCTAssertEqual(events[1].consistency, .soft)
        XCTAssertEqual(events[2].consistency, .watery)
        XCTAssertNil(events[3].consistency)
        XCTAssertNil(events[4].consistency)
        XCTAssertNil(events[5].consistency)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let roundTripped = try isoDecoder.decode([WalkEvent].self, from: encoder.encode(events))
        XCTAssertEqual(roundTripped.map(\.consistency), events.map(\.consistency))
    }

    /// 照片关联字段：旧记录缺 photoID 解码为 nil，非法值降级为 nil，合法 UUID 回环不丢
    func testWalkEventPhotoIDDecoding() throws {
        let photoID = try XCTUnwrap(UUID(uuidString: "30000000-0000-4000-8000-000000000099"))
        let json = """
        [
          {"kind": "poop", "timestamp": "2026-12-30T08:00:00Z", "consistency": "soft", "photoID": "\(photoID.uuidString)"},
          {"kind": "poop", "timestamp": "2026-12-30T08:05:00Z", "consistency": "hard"},
          {"kind": "pee",  "timestamp": "2026-12-30T08:10:00Z", "photoID": "not-a-uuid"}
        ]
        """
        let events = try isoDecoder.decode([WalkEvent].self, from: Data(json.utf8))
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0].photoID, photoID)
        XCTAssertNil(events[1].photoID)
        XCTAssertNil(events[2].photoID)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let roundTripped = try isoDecoder.decode([WalkEvent].self, from: encoder.encode(events))
        XCTAssertEqual(roundTripped.map(\.photoID), events.map(\.photoID))
    }
}

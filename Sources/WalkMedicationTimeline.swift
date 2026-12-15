import Foundation

// 遛狗页签要用到的病史查询，放在单独的扩展里，不挤进 PetMedicalStore 本体

extension PetMedicalStore {
    /// 这只狗的用药时间线（方案 §10.3）：每条用药的开始和结束。
    /// 结束日期：优先用停药日期（stoppedAt）；没有时，不再用药的按「开始日 + 疗程天数」；
    /// 仍在用（或没有疗程天数）的没有结束日期。同名的多条用药各自算各自的
    func walkMedicationPeriods(petID: UUID, now: Date = Date()) -> [WalkMedicationPeriod] {
        visits(for: petID)
            .flatMap(\.medications)
            .map { medication -> WalkMedicationPeriod in
                let endedAt: Date?
                if medication.isOngoing {
                    endedAt = nil
                } else if let stoppedAt = medication.stoppedAt {
                    endedAt = stoppedAt
                } else if let durationDays = medication.durationDays, durationDays > 0 {
                    endedAt = medication.startDate.addingTimeInterval(Double(durationDays) * 24 * 3600)
                } else {
                    // 旧数据没有停药日期，什么时候停的说不清：按开始算，不列进「停用」
                    endedAt = medication.startDate
                }
                return WalkMedicationPeriod(name: medication.name, startedAt: medication.startDate, endedAt: endedAt)
            }
            .filter { $0.startedAt <= now }
    }
}

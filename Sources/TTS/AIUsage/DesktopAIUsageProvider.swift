import Foundation

struct DesktopAIUsageProvider: AIUsageProvider {
    let id: AIUsageProviderID
    var client: any AIUsageHTTPClient = URLSessionAIUsageHTTPClient()

    var tokenReader: @Sendable (AIUsageProviderID) throws -> String = { try DesktopAIUsageCredentials.accessToken(for: $0) }

    func fetchUsage() async throws -> AIUsageSnapshot {
        let token = try await Task.detached(priority: .utility) {
            try tokenReader(id)
        }.value
        let method = id == .grokBot ? "GetSandUsageStatus" : "GetCurrentPeriodUsage"
        var request = URLRequest(url: URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/\(method)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.httpBody = Data("{}".utf8)
        do {
            let (data, response) = try await client.data(for: request)
            switch response.statusCode {
            case 200: return try Self.parse(data: data, id: id, now: .now)
            case 401, 403: throw AIUsageFailure.authentication("\(id.displayName) 登录已失效或无权读取额度，请在原应用重新登录。")
            case 429: throw AIUsageFailure.unavailable("请求过于频繁，请稍后刷新。")
            default: throw AIUsageFailure.network("暂时无法读取 \(id.displayName) 额度。")
            }
        } catch let failure as AIUsageFailure {
            throw failure
        } catch {
            throw AIUsageFailure.network("暂时无法连接 \(id.displayName) 用量服务。")
        }
    }

    static func parse(data: Data, id: AIUsageProviderID, now: Date) throws -> AIUsageSnapshot {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIUsageFailure.malformed()
        }
        var metrics: [AIUsageMetric] = []
        if id == .grokBot {
            if object["usesPooledEnterpriseAllowance"] as? Bool == true {
                throw AIUsageFailure.unavailable("当前为企业共享额度，未提供个人周额度。")
            }
            guard let used = number(object["usagePercent"]) ?? (object["usagePercent"] == nil && object["hasNonZeroIncludedLimit"] as? Bool == true ? 0 : nil), used >= 0 else {
                throw AIUsageFailure.unavailable("Grok Bot 暂未返回个人周额度。")
            }
            metrics.append(.quotaWindow(label: "周额度", remainingFraction: max(0, 1 - used / 100),
                                        resetsAt: timestamp(object["nextResetTimestampUtc"])))
        } else {
            if let plan = object["planUsage"] as? [String: Any] {
                let reset = timestamp(object["billingCycleEnd"])
                // Current Cursor plans expose separate model pools. The legacy dollar
                // allowance may be exhausted while both model pools still have capacity.
                for (field, label) in [("autoPercentUsed", "Cursor 模型"), ("apiPercentUsed", "其他模型")] {
                    if let used = number(plan[field]), used >= 0 {
                        metrics.append(.quotaWindow(label: label,
                            remainingFraction: max(0, 1 - used / 100), resetsAt: reset))
                    }
                }
                if metrics.isEmpty {
                    if let used = number(plan["totalPercentUsed"]), used >= 0 {
                        metrics.append(.quotaWindow(label: "总额度", remainingFraction: max(0, 1 - used / 100), resetsAt: reset))
                    } else if let limit = number(plan["limit"]), limit > 0,
                              let used = number(plan["includedSpend"]) ?? (plan["includedSpend"] == nil ? 0 : nil), used >= 0 {
                        metrics.append(.amount(label: "内含金额余额", remaining: max(0, limit - used) / 100, limit: limit / 100,
                                               unit: "USD", resetsAt: reset, isUnlimited: false, warnsWhenLow: true))
                    }
                }
            }
            if let spend = object["spendLimitUsage"] as? [String: Any],
               let limit = number(spend["individualLimit"]), limit > 0,
               let used = number(spend["individualUsed"]) ?? (spend["individualUsed"] == nil ? 0 : nil), used >= 0 {
                metrics.append(.amount(label: "按量付费上限剩余", remaining: max(0, limit - used) / 100, limit: limit / 100,
                                       unit: "USD", resetsAt: timestamp(object["billingCycleEnd"]),
                                       isUnlimited: false, warnsWhenLow: false))
            }
            guard !metrics.isEmpty else {
                throw AIUsageFailure.unavailable("Cursor 暂未返回可显示的套餐额度，请查看原应用的用量页面。")
            }
        }
        return AIUsageSnapshot(providerID: id, metrics: metrics,
                               planName: object["grokPlanLabel"] as? String,
                               source: "\(id.displayName) 当前登录账号 · 官方用量接口", updatedAt: now)
    }

    private static func number(_ value: Any?) -> Double? {
        let number: Double?
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { number = value.doubleValue }
        else if let value = value as? String { number = Double(value) }
        else { number = nil }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    private static func timestamp(_ value: Any?) -> Date? {
        if let value = value as? String, let date = ISO8601DateFormatter().date(from: value) { return date }
        if let value = value as? [String: Any], let seconds = number(value["seconds"]) { return Date(timeIntervalSince1970: seconds) }
        guard let number = number(value), number > 0 else { return nil }
        return Date(timeIntervalSince1970: number > 1e12 ? number / 1000 : number)
    }
}

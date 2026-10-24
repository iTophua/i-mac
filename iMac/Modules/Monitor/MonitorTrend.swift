import Foundation

/// 趋势图的时间范围选项。
///
/// 为什么需要显式的范围口径：`MetricsCollector` 的历史环形缓冲保留约 24h
/// （前台 2s / 后台 15s 混合采样，上限 8640 点），而图表此前写死取最后
/// 48/60 个点——2s 采样下只有 2 分钟，标题写"1 小时"却画 2 分钟的数据是
/// 明显的错。范围自带窗口与点数上限，保证"标题 = 实际口径"。
enum MonitorTrendRange: String, CaseIterable, Identifiable {
    case fiveMinutes = "5 分钟"
    case oneHour = "1 小时"
    case sixHours = "6 小时"
    case twentyFourHours = "24 小时"

    var id: String { rawValue }

    /// 时间窗口长度（秒）
    var window: TimeInterval {
        switch self {
        case .fiveMinutes: return 300
        case .oneHour: return 3600
        case .sixHours: return 21600
        case .twentyFourHours: return 86400
        }
    }

    /// 抽稀后的目标点数上限。60 是折线图横向像素密度与人眼可读拐点的折中：
    /// 更密的点数在 ~600pt 宽的卡片上会糊成一条带，且 Swift Charts 的
    /// 描边与 symbol 数量会拖慢重绘（每 2s 刷新一次）。
    var maxPoints: Int { 60 }
}

/// 趋势序列的时间切片与峰值计算（纯数据层，无 View）。
///
/// 对外只暴露**下标**级别的切片：面板一次刷新要同时画内存/CPU 用户/CPU 系统/
/// 上行/下行好几条线，若每条线各自 map 一遍全量历史再截尾，等于把同一份环形
/// 缓冲翻好几遍。先算下标、调用方再按下标取值，工作量降到「一份 + 几个数组」，
/// 且天然保证传给图表的 values 与 dates 平行等长（刻度不会错位）。
enum MonitorTrend {

    /// 峰值：返回值与发生时间；空数组返回 nil。
    /// 传进来的通常已是切片结果，因此峰值 = "当前所选范围内的峰值"，
    /// 而不是全天的历史最高。
    static func peak(values: [Double], dates: [Date]) -> (value: Double, date: Date)? {
        var best: (value: Double, date: Date)?
        for pair in zip(values, dates) {
            if let current = best {
                // 相等时保留更早的点：平稳曲线上标出首次到达峰值的时间更符合直觉
                if pair.0 > current.value { best = pair }
            } else {
                best = pair
            }
        }
        return best
    }

    // MARK: - 下标切片

    /// 只返回抽稀后的**下标**，调用方按需取值——面板一次刷新要同时画
    /// 内存 CPU 用户 CPU 系统 上行 下行 六条曲线，若每个指标都先 map 一遍
    /// 全量历史（8640 点）再切片，等于把整份缓冲翻六遍。先算下标、再按
    /// 下标取值，工作量降到「一份 + 六个数组」。
    ///
    /// 返回的下标可直接用于与其平行的时间轴数组；用于其它等长数组前请先
    /// 越界校验（history / historyDates 理论上等长，但残缺数据下不敢假设）。
    static func thinnedIndices(dates: [Date], range: MonitorTrendRange, now: Date = Date()) -> [Int] {
        thinned(windowIndices(dates: dates, range: range, now: now), maxPoints: range.maxPoints)
    }

    // MARK: - 内部实现

    /// 落在时间窗口内的下标。日期数组可能比数值数组长或短（调用方偶尔只传
    /// 部分数据），取两者交集长度避免越界。
    private static func windowIndices(dates: [Date], range: MonitorTrendRange, now: Date) -> [Int] {
        let cutoff = now.addingTimeInterval(-range.window)
        return dates.indices.filter { dates[$0] >= cutoff }
    }

    /// 等距抽稀：步长 = ceil(count / maxPoints)，且强制包含最后一个下标。
    /// 为什么必须补尾点：单纯 stride 会丢掉末尾不足一步的那截，曲线右端
    /// 比实际时间早几分钟到一个采样间隔，看起来像"数据停了"。
    /// 不足 2 点时原样返回窗口内的点（此时无稀可抽）——注意这里返回的是
    /// **窗口内**的点而非整个输入数组，否则 5 分钟窗口只有 1 个采样时
    /// 会把 24 小时的数据全画出来。
    private static func thinned(_ indices: [Int], maxPoints: Int) -> [Int] {
        guard indices.count >= 2 else { return indices }
        let step = max(1, Int(ceil(Double(indices.count) / Double(maxPoints))))
        var result: [Int] = []
        var offset = 0
        while offset < indices.count {
            result.append(indices[offset])
            offset += step
        }
        if result.last != indices.last, let last = indices.last { result.append(last) }
        return result
    }
}

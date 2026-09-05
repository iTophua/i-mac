import Foundation

/// 内存释放（CleanMyMac 式一键直清）：
/// 短暂分配大量缓冲占住空闲物理内存，迫使系统把非活跃页压缩/换出，
/// 释放缓冲后可用内存增加。不需要 root，无权限弹窗。
/// 诚实实现：不做"魔法清内存"，效果依赖系统压缩器，数值取自释放前后差值。
enum MemoryReleaser {
    /// 单块 64MB
    private static let chunkSize = 64 << 20

    /// 执行释放；progress 0–1（分配阶段），返回释放出的可用字节数（≥0）。
    @discardableResult
    static func purge(progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> Int64 {
        let before = availableBytes()
        let target = Int64(Double(max(0, before)) * 0.8)
        guard target > 0 else { return 0 }

        var buffers: [UnsafeMutableRawPointer] = []
        var allocated = 0
        while allocated < target {
            guard let buffer = malloc(chunkSize) else { break }
            memset(buffer, 0x5A, chunkSize) // 触碰全部页，真正占住物理内存
            buffers.append(buffer)
            allocated += chunkSize
            progress(Double(allocated) / Double(target))
            // 分块间让路：UI 与系统压缩器都需要 CPU
            try? await Task.sleep(for: .milliseconds(30))
        }

        // 保持片刻，给压缩器工作窗口
        try? await Task.sleep(for: .milliseconds(800))

        for buffer in buffers {
            free(buffer)
        }
        buffers.removeAll()

        // 等系统统计反映压缩结果
        try? await Task.sleep(for: .milliseconds(600))
        let after = availableBytes()
        return max(0, after - before)
    }

    /// 当前可用物理内存（free + 非活跃，可被立即回收的部分）
    private static func availableBytes() -> Int64 {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pageSize = UInt64(vm_kernel_page_size)
        // free -speculative + inactive：均可立即回收
        let free = UInt64(stats.free_count) &- UInt64(stats.speculative_count)
        let inactive = UInt64(max(0, stats.inactive_count))
        return Int64((free + inactive) * pageSize)
    }
}

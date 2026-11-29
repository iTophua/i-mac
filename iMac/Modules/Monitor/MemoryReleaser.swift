import Foundation

/// 内存释放（CleanMyMac 式一键直清）：
/// 短暂分配大量缓冲占住空闲物理内存，迫使系统把非活跃页压缩/换出，
/// 释放缓冲后可用内存增加。不需要 root，无权限弹窗。
/// 诚实实现：不做"魔法清内存"，效果依赖系统压缩器，数值取自释放前后差值。
enum MemoryReleaser {
    /// 单块 64MB
    private static let chunkSize = 64 << 20
    /// 进程占用峰值上限：系统（macOS 26+）对单进程内存有看门狗，超过
    /// ~4GB 弹"Restart now to free memory?"。固定占位 3GB 不够——自身
    /// 基线有 1GB+ 时总占用仍会过线。按实时 footprint 算余量，把总占用
    /// （基线 + 占位）钉在 3GB 内
    private static let footprintCeiling: Int64 = 3 << 30
    /// 余量低于该值就不值得动手（也接近危险区），直接返回 0
    private static let minSqueezeBytes: Int64 = 512 << 20

    /// 执行释放；progress 0–1（分配阶段），返回释放出的可用字节数（≥0）。
    ///
    /// 占位缓冲走匿名 mmap 而不是 malloc：释放时 munmap 把整块直接归还
    /// 系统。此前 malloc 的 64MB 大块 free 后滞留在 malloc zone 空闲表里
    /// （phys_footprint 照算）——清完内存 iMac 自己顶着数 GB"已用"，
    /// 清内存的工具反成最大内存占用，观感完全颠倒。
    /// 分配期间的瞬时高占用是机制本身（占住空闲内存才能逼压缩器工作），
    /// 结束后立即回落到基线。
    @discardableResult
    static func purge(progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> Int64 {
        let before = availableBytes()
        let headroom = footprintCeiling - currentFootprint()
        let target = min(Int64(Double(max(0, before)) * 0.8), headroom - (128 << 20))
        guard target >= minSqueezeBytes else { return 0 }

        var buffers: [UnsafeMutableRawPointer] = []
        var allocated: Int64 = 0
        while allocated < target {
            // 保险丝：占用逼近看门狗线立即收手（分配/压缩期间基线会波动）
            if currentFootprint() + Int64(chunkSize) > footprintCeiling { break }
            guard let buffer = allocateChunk() else { break }
            memset(buffer, 0x5A, chunkSize) // 触碰全部页，真正占住物理内存
            buffers.append(buffer)
            allocated += Int64(chunkSize)
            progress(Double(allocated) / Double(target))
            // 分块间让路：UI 与系统压缩器都需要 CPU
            try? await Task.sleep(for: .milliseconds(30))
        }

        // 保持片刻，给压缩器工作窗口
        try? await Task.sleep(for: .milliseconds(800))

        for buffer in buffers {
            freeChunk(buffer)
        }
        buffers.removeAll()

        // 等系统统计反映压缩结果
        try? await Task.sleep(for: .milliseconds(600))
        let after = availableBytes()
        return max(0, after - before)
    }

    /// 本进程 phys_footprint（活动监视器/系统看门狗同口径）
    private static func currentFootprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int64(info.phys_footprint)
    }

    // MARK: - 占位缓冲（匿名 mmap：释放即归还，不在堆里留 64MB 空闲块）

    private static func allocateChunk() -> UnsafeMutableRawPointer? {
        let raw: UnsafeMutableRawPointer? = mmap(
            nil, chunkSize,
            PROT_READ | PROT_WRITE,
            MAP_PRIVATE | MAP_ANON,
            -1, 0
        )
        // Swift overlay 下失败返回 nil 或 MAP_FAILED(-1)，两种都防
        guard let pointer = raw, pointer != UnsafeMutableRawPointer(bitPattern: -1) else {
            return nil
        }
        return pointer
    }

    private static func freeChunk(_ pointer: UnsafeMutableRawPointer) {
        munmap(pointer, chunkSize)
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
        return availableBytes(
            free: UInt64(stats.free_count),
            speculative: UInt64(stats.speculative_count),
            inactive: UInt64(stats.inactive_count),
            pageSize: UInt64(vm_kernel_page_size)
        )
    }

    /// free + speculative + inactive，与采样器算「已用」的口径互补
    /// （used = total − free − speculative − inactive）。
    /// 全程饱和运算：speculative 大于 free 是真实会出现的（预读页多、空闲页被压到底），
    /// 原来先 `free &- speculative` 再做普通加法，一遇到就整数溢出崩溃
    static func availableBytes(free: UInt64, speculative: UInt64, inactive: UInt64, pageSize: UInt64) -> Int64 {
        let (pages, pagesOverflow) = free.addingReportingOverflow(speculative)
        guard !pagesOverflow else { return .max }
        let (all, allOverflow) = pages.addingReportingOverflow(inactive)
        guard !allOverflow else { return .max }
        let (bytes, bytesOverflow) = all.multipliedReportingOverflow(by: max(1, pageSize))
        guard !bytesOverflow, bytes <= UInt64(Int64.max) else { return .max }
        return Int64(bytes)
    }
}

//
//  AppConfig.swift
//  LightStatsCore
//

import Foundation

/// 标 `nonisolated`：纯常量，供采集 actor / 服务直接读取（如电池缓存 TTL）。
public nonisolated enum AppConfig {
    public static let topCPUProcessCount: Int = 5
    public static let topMemoryProcessCount: Int = 300
    /// 进程榜仅在弹窗内展示；CPU 使用系统 ps，内存使用原生 footprint 采样。
    /// 单独节流，避免跟随主采样周期高频遍历全进程表。
    public static let topProcessRefreshInterval: TimeInterval = 5.0
    public static let appMemoryRefreshInterval: TimeInterval = 5.0
    /// 出口节点探测缓存有效期：TTL 内不重复发外部请求。
    public static let exitNodeCacheTTL: TimeInterval = 60
    /// 电池慢变量（循环/健康/功耗/温度）缓存有效期：TTL 内不重复读 IORegistry。
    public static let batteryHealthCacheTTL: TimeInterval = 30
    /// 系统报告的健康度（system_profiler）缓存有效期：它以天计变化，别跟着 30s 的采样周期反复起进程。
    public static let batterySystemHealthCacheTTL: TimeInterval = 3_600
    /// AI 用量刷新间隔固定为 2 分钟，降低令牌长时间闲置后失效的概率。
    public static let aiUsageRefreshInterval: TimeInterval = 120
    /// 正式收费前保持开启：每个启动过本版本的用户都会永久获赠 Pro。
    /// 首个正式收费版本改为 false；已写入的赠送资格仍永久有效。
    public static let proGiftEnabled = true
}

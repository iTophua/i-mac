/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation
import Defaults
import CoreLocation
import Combine

@MainActor
final class LockScreenWeatherManager: ObservableObject {
    static let shared = LockScreenWeatherManager()

    @Published private(set) var snapshot: LockScreenWeatherSnapshot?

    private let provider = LockScreenWeatherProvider()
    private let locationProvider = LockScreenWeatherLocationProvider()
    private var lastFetchDate: Date?
    private var latestWeatherPayload: LockScreenWeatherSnapshot?
    private var cancellables = Set<AnyCancellable>()

    #if DEBUG
    /// iMac 自测：这一回运行里天气这条线各做过几次（`notch.weather` 命令写出去）。
    /// 「闸门关着不发请求」「日历卡片要的刷新不带锁屏的连带动作」靠它证——
    /// NSLog 在这台机器上进不了统一日志，只能自己数。它是静态的，读它不会把管理器建出来
    struct DebugCounters {
        /// 管理器被建出来几次
        var instantiations = 0
        /// `refresh` 被调了几次，其中日历卡片要的（不带锁屏连带动作）几次
        var refreshRequests = 0
        var cardRefreshRequests = 0
        /// 真的发出去的网络请求几次
        var fetches = 0
        /// 刷了几次蓝牙耳机电量（锁屏那一套的连带动作）
        var bluetoothRefreshes = 0
    }
    static var debugCounters = DebugCounters()
    #endif

    private init() {
        #if DEBUG
        Self.debugCounters.instantiations += 1
        #endif
        observeAccessoryChanges()
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.locationProvider.prepareAuthorization()
            // iMac：管理器第一次被建出来可能是因为主页的日历天气卡片或常驻图标（不只是锁屏天气），
            // 锁屏那一套的连带动作只在锁屏天气自己开着时才带上
            _ = await self.refresh(force: true, includesLockScreenAccessories: Defaults[.enableLockScreenWeatherWidget])
        }
    }

    func prepareLocationAccess() {
        guard !Self.usesCustomLocation else { return }
        locationProvider.prepareAuthorization()
    }

    // MARK: - Custom location (#934)

    struct CustomLocation: Equatable {
        let name: String
        let latitude: Double
        let longitude: Double
    }

    /// A city set in settings, used instead of Location Services (for example on
    /// a Mac with no Wi-Fi, where Core Location can't find a position).
    static var customLocation: CustomLocation? {
        guard Defaults[.lockScreenWeatherUsesCustomLocation],
              let latitude = Defaults[.lockScreenWeatherCustomLatitude],
              let longitude = Defaults[.lockScreenWeatherCustomLongitude]
        else { return nil }
        return CustomLocation(name: Defaults[.lockScreenWeatherCustomLocationName], latitude: latitude, longitude: longitude)
    }

    private static var usesCustomLocation: Bool {
        Defaults[.lockScreenWeatherUsesCustomLocation]
    }

    /// Looks the city up with Open-Meteo's geocoding service and stores the first
    /// match. Only called when the user submits a city in settings.
    func setCustomLocation(named query: String) async -> CustomLocation? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let location = try? await provider.geocode(city: trimmed)
        else { return nil }

        Defaults[.lockScreenWeatherCustomLocationName] = location.name
        Defaults[.lockScreenWeatherCustomLatitude] = location.latitude
        Defaults[.lockScreenWeatherCustomLongitude] = location.longitude
        latestWeatherPayload = nil
        _ = await refresh(force: true)
        return location
    }

    private func weatherLocation() async -> CLLocation? {
        if Self.usesCustomLocation {
            guard let custom = Self.customLocation else { return nil }
            return CLLocation(latitude: custom.latitude, longitude: custom.longitude)
        }
        return await locationProvider.currentLocation()
    }

    /// iMac：要不要天气数据。锁屏天气开着、主页的天气卡片开着、收起态的常驻图标选了天气，
    /// 或者天气提醒（降雨 / 恶劣天气 / 日落倒计时）开着——都要取。锁屏天气关着不等于不要天气。
    /// 主页的日历天气卡片不在这个条件里：它默认就在主页上，不能替用户做联网的决定
    private var weatherWanted: Bool {
        Self.isWantedElsewhere || Self.isWeatherReminderEnabled
    }

    /// 天气提醒要不要用天气数据（键定义在 `IslandWeatherMonitor`）
    static var isWeatherReminderEnabled: Bool {
        IslandWeatherPreferences.isAnyEnabled
    }

    /// 和上面同一个条件，但不碰 `shared`（一碰管理器就起来了、就可能联网）。
    /// 主页的日历天气卡片靠它决定显不显示那一行天气：只有锁屏天气开着、天气卡片开着、常驻图标选了天气
    ///——也就是用户已经在别处把天气打开了——才显示、才取；否则只显示日期和时钟，不发任何请求
    static var isWantedElsewhere: Bool {
        Defaults[.enableLockScreenWeatherWidget]
            || IslandWidgets.weather.isEnabled(in: IslandWidgetRegistry.shared)
            || IslandWings.shared.leadingIcon == .weather
            || IslandWings.shared.trailingIcon == .weather
    }

    /// iMac：主页日历天气卡片要的一次刷新。只取天气、更新快照；锁屏天气那一套的连带动作不做
    ///（不刷蓝牙耳机的电量、不往锁屏面板上投）。节流和正常的刷新一样。卡片是观察管理器的快照来画的，
    /// 调用方用不上返回值
    @discardableResult
    func refreshForCard() async -> LockScreenWeatherSnapshot? {
        await refresh(force: false, includesLockScreenAccessories: false)
    }

    func showWeatherWidget() {
        guard Defaults[.enableLockScreenWeatherWidget] else {
            // iMac：主页的天气卡片开着时 snapshot 里是给卡片看的天气，锁屏面板要的配件快照
            // 只投给面板，不覆盖它
            if let accessorySnapshot = makeSnapshotWithoutWeather() {
                if !weatherWanted { snapshot = accessorySnapshot }
                deliver(accessorySnapshot, forceShow: true)
            } else {
                LockScreenWeatherPanelManager.shared.hide()
            }
            return
        }

        prepareLocationAccess()
        let existingSnapshot = snapshot
        let hadSnapshot = existingSnapshot != nil
        var cachedSnapshot = existingSnapshot

        if cachedSnapshot == nil, let payload = latestWeatherPayload {
            let derivedSnapshot = makeSnapshot(from: payload)
            snapshot = derivedSnapshot
            cachedSnapshot = derivedSnapshot
        }

        if let cachedSnapshot {
            deliver(cachedSnapshot, forceShow: true)
        }

        let needsForceShowOnRefresh = cachedSnapshot == nil
        let shouldForceRefresh = !hadSnapshot

        Task { @MainActor [weak self] in
            guard let self else { return }
            let refreshedSnapshot = await self.refresh(force: shouldForceRefresh)

            guard LockScreenManager.shared.currentLockStatus else { return }

            if let refreshedSnapshot {
                self.deliver(refreshedSnapshot, forceShow: needsForceShowOnRefresh)
            } else if needsForceShowOnRefresh {
                LockScreenWeatherPanelManager.shared.hide()
            }
        }
    }

    func hideWeatherWidget() {
        LockScreenWeatherPanelManager.shared.hide()
    }

    @discardableResult
    /// `includesLockScreenAccessories` 为 false 时只取天气、更新快照：锁屏面板那一套的连带动作
    ///（刷蓝牙耳机电量、把快照投到锁屏面板上）都不做——主页的日历天气卡片走这一条，别把它带起来
    func refresh(force: Bool = false, includesLockScreenAccessories: Bool = true) async -> LockScreenWeatherSnapshot? {
        NSLog("LockScreenWeatherManager: refresh requested (force=%@, lockScreenAccessories=%@)",
              force ? "true" : "false", includesLockScreenAccessories ? "true" : "false")
        #if DEBUG
        Self.debugCounters.refreshRequests += 1
        if !includesLockScreenAccessories {
            Self.debugCounters.cardRefreshRequests += 1
        }
        #endif

        // iMac：主页的天气卡片开着时也要取——锁屏天气关着不等于不要天气
        //（卡片由用户主动添加，添加即同意联网和定位）
        guard weatherWanted else {
            // No location or network access while weather is off.
            let accessorySnapshot = makeSnapshotWithoutWeather()
            snapshot = accessorySnapshot
            if let accessorySnapshot, includesLockScreenAccessories {
                deliver(accessorySnapshot, forceShow: false)
            }
            return accessorySnapshot
        }
        let interval = Defaults[.lockScreenWeatherRefreshInterval]
        if !force, let lastFetchDate, Date().timeIntervalSince(lastFetchDate) < interval {
            let remaining = interval - Date().timeIntervalSince(lastFetchDate)
            NSLog("LockScreenWeatherManager: skipping refresh (%.0f s remaining until next fetch)", max(remaining, 0))
            if let payload = latestWeatherPayload {
                // iMac：主页的天气卡片也会走到这里，每次展开岛调一遍会去跑 system_profiler；
                // 蓝牙电量只是锁屏组件的一部分，锁屏天气关着就不用刷
                if includesLockScreenAccessories,
                   Defaults[.enableLockScreenWeatherWidget], Defaults[.lockScreenBatteryShowsBluetooth] {
                    #if DEBUG
                    Self.debugCounters.bluetoothRefreshes += 1
                    #endif
                    BluetoothAudioManager.shared.refreshConnectedDeviceBatteries()
                }
                let snapshot = makeSnapshot(from: payload)
                self.snapshot = snapshot
                if includesLockScreenAccessories {
                    deliver(snapshot, forceShow: false)
                }
                return snapshot
            } else if let snapshot = snapshot {
                if includesLockScreenAccessories {
                    deliver(snapshot, forceShow: false)
                }
                return snapshot
            }
            return snapshot
        }

        do {
            let location = await weatherLocation()
            let provider = Defaults[.lockScreenWeatherProviderSource]
            NSLog(
                "LockScreenWeatherManager: fetching weather from %@ (location %@)",
                provider.displayName,
                location != nil ? "available" : "missing"
            )
            #if DEBUG
            Self.debugCounters.fetches += 1
            #endif
            let payload = try await fetchWeatherPayload(location: location)
            latestWeatherPayload = payload
            // iMac：主页的天气卡片也会走到这里，每次展开岛调一遍会去跑 system_profiler；
            // 蓝牙电量只是锁屏组件的一部分，锁屏天气关着就不用刷；日历天气卡片要的那一次干脆不带连带动作
            if includesLockScreenAccessories,
               Defaults[.enableLockScreenWeatherWidget], Defaults[.lockScreenBatteryShowsBluetooth] {
                #if DEBUG
                Self.debugCounters.bluetoothRefreshes += 1
                #endif
                BluetoothAudioManager.shared.refreshConnectedDeviceBatteries()
            }
            let snapshot = makeSnapshot(from: payload)
            self.snapshot = snapshot
            lastFetchDate = Date()
            if includesLockScreenAccessories {
                deliver(snapshot, forceShow: false)
            }
            NSLog("LockScreenWeatherManager: weather refresh succeeded")
            return snapshot
        } catch is CancellationError {
            // iMac：主页的卡片随岛收起会被取消，不算失败，手里有什么就给什么
            return snapshot
        } catch {
            NSLog("LockScreenWeatherManager: failed to fetch weather - \(error.localizedDescription)")

            let providerSource = Defaults[.lockScreenWeatherProviderSource]
            let showsCharging = Defaults[.lockScreenBatteryShowsCharging]
            let chargingInfo = showsCharging ? makeChargingInfo() : nil
            let showsBatteryGauge = Defaults[.lockScreenBatteryShowsBatteryGauge]
            let widgetStyle = Defaults[.lockScreenWeatherWidgetStyle]
            let batteryInfo = showsBatteryGauge ? makeBatteryGaugeInfo(isCharging: chargingInfo != nil, widgetStyle: widgetStyle) : nil
            let showsSunriseSetting = Defaults[.lockScreenWeatherShowsSunrise]
            let sunCycle = snapshot?.sunCycle
            let shouldShowSunrise = showsSunriseSetting && widgetStyle == .inline && sunCycle?.sunrise != nil
            let fallback = LockScreenWeatherSnapshot(
                temperatureText: snapshot?.temperatureText ?? "--",
                symbolName: snapshot?.symbolName ?? "cloud.fill",
                description: snapshot?.description ?? "",
                locationName: snapshot?.locationName,
                charging: chargingInfo,
                bluetooth: Defaults[.lockScreenBatteryShowsBluetooth] ? makeBluetoothInfo() : nil,
                battery: batteryInfo,
                showsLocation: snapshot?.showsLocation ?? false,
                airQuality: (providerSource.supportsAirQuality && Defaults[.lockScreenWeatherShowsAQI]) ? snapshot?.airQuality : nil,
                widgetStyle: widgetStyle,
                showsChargingPercentage: Defaults[.lockScreenBatteryShowsChargingPercentage],
                temperatureInfo: snapshot?.temperatureInfo,
                usesGaugeTint: Defaults[.lockScreenWeatherUsesGaugeTint],
                sunCycle: sunCycle,
                showsSunrise: shouldShowSunrise,
                forecast: snapshot?.forecast
            )

            self.snapshot = fallback
            if includesLockScreenAccessories {
                deliver(fallback, forceShow: false)
            }
            return fallback
        }
    }

    private func fetchWeatherPayload(location: CLLocation?) async throws -> LockScreenWeatherSnapshot {
        let primarySource = Defaults[.lockScreenWeatherProviderSource]

        do {
            return try await provider.fetchSnapshot(location: location, source: primarySource)
        } catch {
            if primarySource == .openMeteo {
                NSLog("LockScreenWeatherManager: Open Meteo fetch failed - %@. Falling back to wttr.in", error.localizedDescription)
                do {
                    return try await provider.fetchSnapshot(location: location, source: .wttr)
                } catch {
                    NSLog("LockScreenWeatherManager: wttr.in fallback also failed - %@", error.localizedDescription)
                    throw error
                }
            }
            throw error
        }
    }

    private func observeAccessoryChanges() {
        let bluetoothManager = BluetoothAudioManager.shared

        bluetoothManager.$connectedDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: false)
            }
            .store(in: &cancellables)

        bluetoothManager.$lastConnectedDevice
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: false)
            }
            .store(in: &cancellables)

        let battery = BatteryStatusViewModel.shared
        let batteryPublishers: [AnyPublisher<Void, Never>] = [
            battery.$isCharging.map { _ in () }.eraseToAnyPublisher(),
            battery.$isPluggedIn.map { _ in () }.eraseToAnyPublisher(),
            battery.$timeToFullCharge.map { _ in () }.eraseToAnyPublisher()
        ]

        Publishers.MergeMany(batteryPublishers)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: false)
            }
            .store(in: &cancellables)

        let defaultsPublishers: [AnyPublisher<Void, Never>] = [
            Defaults.publisher(.lockScreenWeatherShowsLocation, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsCharging, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsChargingPercentage, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsBluetooth, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryShowsBatteryGauge, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenBatteryUsesLaptopSymbol, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherShowsSunrise, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherWidgetStyle, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherTemperatureUnit, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherShowsAQI, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherUsesGaugeTint, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherProviderSource, options: [])
                .map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.lockScreenWeatherAQIScale, options: [])
                .map { _ in () }.eraseToAnyPublisher()
        ]

        Publishers.MergeMany(defaultsPublishers)
            .sink { [weak self] in
                self?.handleAccessoryUpdate(triggerBluetoothRefresh: true)
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherProviderSource, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    NSLog("LockScreenWeatherManager: provider changed, forcing refresh")
                    _ = await self.refresh(force: true)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherTemperatureUnit, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    NSLog("LockScreenWeatherManager: temperature unit changed, forcing refresh")
                    _ = await self.refresh(force: true)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherUsesCustomLocation, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    self.prepareLocationAccess()
                    _ = await self.refresh(force: true)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.lockScreenWeatherAQIScale, options: [])
            .sink { [weak self] _ in
                guard let self else { return }
                self.latestWeatherPayload = nil
                Task { @MainActor in
                    NSLog("LockScreenWeatherManager: AQI scale changed, forcing refresh")
                    _ = await self.refresh(force: true)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.enableLockScreenWeatherWidget, options: [])
            .sink { [weak self] change in
                guard let self else { return }
                Task { @MainActor in
                    if change.newValue {
                        NSLog("LockScreenWeatherManager: widget enabled, triggering refresh")
                        self.prepareLocationAccess()
                        _ = await self.refresh(force: true)
                    } else if LockScreenManager.shared.currentLockStatus {
                        self.showWeatherWidget()
                    } else {
                        LockScreenWeatherPanelManager.shared.hide()
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func handleAccessoryUpdate(triggerBluetoothRefresh: Bool) {
        guard Defaults[.enableLockScreenWeatherWidget] else {
            // iMac：主页的天气卡片开着时不动 snapshot（配件变化只影响锁屏面板，见 deliver）
            if weatherWanted { return }
            if let accessorySnapshot = makeSnapshotWithoutWeather() {
                snapshot = accessorySnapshot
                deliver(accessorySnapshot, forceShow: false)
            }
            return
        }
        guard let payload = latestWeatherPayload else { return }

        if triggerBluetoothRefresh {
            BluetoothAudioManager.shared.refreshConnectedDeviceBatteries()
        }

        let snapshot = makeSnapshot(from: payload)
        self.snapshot = snapshot
        deliver(snapshot, forceShow: false)
    }

    private func deliver(_ snapshot: LockScreenWeatherSnapshot, forceShow: Bool) {
        guard LockScreenManager.shared.currentLockStatus else { return }

        // iMac：锁屏天气关着时不把天气数据送到锁屏面板上（主页的天气卡片会带着天气走到这里），
        // 面板只认配件那部分
        guard Defaults[.enableLockScreenWeatherWidget] else {
            if let accessorySnapshot = makeSnapshotWithoutWeather() {
                if forceShow {
                    LockScreenWeatherPanelManager.shared.show(with: accessorySnapshot)
                } else {
                    LockScreenWeatherPanelManager.shared.update(with: accessorySnapshot)
                }
            } else {
                LockScreenWeatherPanelManager.shared.hide()
            }
            return
        }

        if forceShow {
            LockScreenWeatherPanelManager.shared.show(with: snapshot)
        } else {
            LockScreenWeatherPanelManager.shared.update(with: snapshot)
        }
    }

    /// The battery, charging, Bluetooth, calendar and Focus parts of the status
    /// widget work without weather, so they stay visible when weather is off (#523).
    static func hasContentWithoutWeather() -> Bool {
        Defaults[.lockScreenBatteryShowsCharging]
            || Defaults[.lockScreenBatteryShowsBatteryGauge]
            || Defaults[.lockScreenBatteryShowsBluetooth]
            || Defaults[.lockScreenShowCalendarEvent]
            || Defaults[.enableLockScreenFocusWidget]
    }

    private func makeSnapshotWithoutWeather() -> LockScreenWeatherSnapshot? {
        guard Self.hasContentWithoutWeather() else { return nil }
        let placeholder = LockScreenWeatherSnapshot(
            temperatureText: "--",
            symbolName: "cloud.fill",
            description: "",
            locationName: nil,
            charging: nil,
            bluetooth: nil,
            battery: nil,
            showsLocation: false,
            airQuality: nil,
            widgetStyle: Defaults[.lockScreenWeatherWidgetStyle],
            showsChargingPercentage: false,
            temperatureInfo: nil,
            usesGaugeTint: false,
            sunCycle: nil,
            showsSunrise: false
        )
        var accessorySnapshot = makeSnapshot(from: placeholder)
        accessorySnapshot.showsWeather = false
        return accessorySnapshot
    }

    private func makeSnapshot(from payload: LockScreenWeatherSnapshot) -> LockScreenWeatherSnapshot {
        let customName = Self.customLocation?.name
        let locationName = (customName?.isEmpty == false) ? customName : payload.locationName
        let chargingInfo = Defaults[.lockScreenBatteryShowsCharging] ? makeChargingInfo() : nil
        let bluetoothInfo = Defaults[.lockScreenBatteryShowsBluetooth] ? makeBluetoothInfo() : nil
        let widgetStyle = Defaults[.lockScreenWeatherWidgetStyle]
        let shouldShowLocation = widgetStyle == .inline && Defaults[.lockScreenWeatherShowsLocation] && !(locationName?.isEmpty ?? true)
        let showsChargingPercentage = Defaults[.lockScreenBatteryShowsChargingPercentage]
        let providerSource = Defaults[.lockScreenWeatherProviderSource]
        let airQualityInfo = (Defaults[.lockScreenWeatherShowsAQI] && providerSource.supportsAirQuality) ? payload.airQuality : nil
        let batteryInfo = Defaults[.lockScreenBatteryShowsBatteryGauge] ? makeBatteryGaugeInfo(isCharging: chargingInfo != nil, widgetStyle: widgetStyle) : nil
        let usesGaugeTint = Defaults[.lockScreenWeatherUsesGaugeTint]
        let showsSunriseSetting = Defaults[.lockScreenWeatherShowsSunrise]
        let shouldShowSunrise = showsSunriseSetting && widgetStyle == .inline && payload.sunCycle?.sunrise != nil

        return LockScreenWeatherSnapshot(
            temperatureText: payload.temperatureText,
            symbolName: payload.symbolName,
            description: payload.description,
            locationName: locationName,
            charging: chargingInfo,
            bluetooth: bluetoothInfo,
            battery: batteryInfo,
            showsLocation: shouldShowLocation,
            airQuality: airQualityInfo,
            widgetStyle: widgetStyle,
            showsChargingPercentage: showsChargingPercentage,
            temperatureInfo: payload.temperatureInfo,
            usesGaugeTint: usesGaugeTint,
            sunCycle: payload.sunCycle,
            showsSunrise: shouldShowSunrise,
            forecast: payload.forecast
        )
    }

    private func makeChargingInfo() -> LockScreenWeatherSnapshot.ChargingInfo? {
        let battery = BatteryStatusViewModel.shared
        let macStatus = MacBatteryManager.shared.currentStatus()

        let isPluggedIn = battery.isPluggedIn || battery.isCharging
        let isCharging = macStatus.isCharging || battery.isCharging

        guard isPluggedIn || isCharging else {
            return nil
        }

        let rawMinutes = macStatus.timeRemainingMinutes ?? (battery.timeToFullCharge > 0 ? battery.timeToFullCharge : nil)
        let remaining = (rawMinutes ?? 0) > 0 ? rawMinutes : nil

        let rawLevel = Int(round(Double(battery.levelBattery)))
        let clampedLevel = min(max(rawLevel, 0), 100)

        return LockScreenWeatherSnapshot.ChargingInfo(
            minutesRemaining: remaining,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            batteryLevel: isPluggedIn || isCharging ? clampedLevel : nil
        )
    }

    private func makeBatteryGaugeInfo(isCharging: Bool, widgetStyle: LockScreenWeatherWidgetStyle) -> LockScreenWeatherSnapshot.BatteryInfo? {
        guard !isCharging else { return nil }

        let battery = BatteryStatusViewModel.shared
        let rawLevel = Int(round(Double(battery.levelBattery)))
        let clampedLevel = min(max(rawLevel, 0), 100)

        guard clampedLevel >= 0 else { return nil }

        let usesLaptopSymbol = Defaults[.lockScreenBatteryUsesLaptopSymbol]

        return LockScreenWeatherSnapshot.BatteryInfo(
            batteryLevel: clampedLevel,
            usesLaptopSymbol: usesLaptopSymbol
        )
    }

    private func makeBluetoothInfo() -> LockScreenWeatherSnapshot.BluetoothInfo? {
        let manager = BluetoothAudioManager.shared

        guard manager.isBluetoothAudioConnected else {
            return nil
        }

        let device = manager.connectedDevices.last ?? manager.lastConnectedDevice

        guard let device else {
            return nil
        }

        guard let batteryLevel = device.batteryLevel else {
            return nil
        }

        return LockScreenWeatherSnapshot.BluetoothInfo(
            deviceName: device.name,
            batteryLevel: clampBluetoothBatteryLevel(batteryLevel),
            iconName: device.deviceType.sfSymbol
        )
    }

    private func clampBluetoothBatteryLevel(_ level: Int) -> Int {
        min(max(level, 0), 100)
    }
}

struct LockScreenWeatherSnapshot: Equatable {
    struct SunCycleInfo: Equatable {
        let sunrise: Date?
        let sunset: Date?
    }

    /// 逐小时预报里天气提醒要用的那一份（iMac：和主天气请求同一趟取回来，不另发请求）
    struct HourlyForecast: Equatable {
        let date: Date
        /// 0–100
        let precipitationProbability: Int?
        /// WMO 天气代码（Open-Meteo）
        let weatherCode: Int?
        /// 统一成摄氏度
        let temperatureCelsius: Double?
        /// km/h
        let windSpeed: Double?
        /// km/h
        let windGusts: Double?
        /// mm
        let precipitation: Double?
    }

    struct ForecastInfo: Equatable {
        let hourly: [HourlyForecast]
        /// 地点时区：Open-Meteo 的逐小时时间按地点当地时区给的，算「今天」和 12 小时窗口要用它
        let timezoneIdentifier: String?
        let utcOffsetSeconds: Int?
    }

    struct TemperatureInfo: Equatable {
        let current: Double
        let minimum: Double?
        let maximum: Double?
        let unitSymbol: String

        var displayMinimum: String? {
            guard let minimum else { return nil }
            return Self.formatted(value: minimum)
        }

        var displayMaximum: String? {
            guard let maximum else { return nil }
            return Self.formatted(value: maximum)
        }

        var displayCurrent: String {
            Self.formatted(value: current)
        }

        private static func formatted(value: Double) -> String {
            let rounded = Int(round(value))
            return "\(rounded)"
        }
    }

    struct ChargingInfo: Equatable {
        let minutesRemaining: Int?
        let isCharging: Bool
        let isPluggedIn: Bool
        let batteryLevel: Int?

        var iconName: String {
            if isCharging {
                return "bolt.fill"
            }
            if isPluggedIn {
                return "powerplug.portrait.fill"
            }
            return ""
        }
    }

    struct BluetoothInfo: Equatable {
        let deviceName: String
        let batteryLevel: Int
        let iconName: String
    }

    struct BatteryInfo: Equatable {
        let batteryLevel: Int
        let usesLaptopSymbol: Bool
    }

    struct AirQualityInfo: Equatable {
        enum Category: String, Equatable {
            case good
            case fair
            case moderate
            case unhealthyForSensitive
            case unhealthy
            case poor
            case veryPoor
            case veryUnhealthy
            case extremelyPoor
            case hazardous
            case unknown

            var displayName: String {
                switch self {
                case .good: return String(localized: "Good")
                case .fair: return String(localized: "Fair")
                case .moderate: return String(localized: "Moderate")
                case .unhealthyForSensitive: return String(localized: "Sensitive")
                case .unhealthy: return String(localized: "Unhealthy")
                case .poor: return String(localized: "Poor")
                case .veryPoor: return String(localized: "Very Poor")
                case .veryUnhealthy: return String(localized: "Very Unhealthy")
                case .extremelyPoor: return String(localized: "Extremely Poor")
                case .hazardous: return String(localized: "Hazardous")
                case .unknown: return String(localized: "Unknown")
                }
            }
        }

        let index: Int
        let category: Category
        let scale: LockScreenWeatherAirQualityScale
    }

    let temperatureText: String
    let symbolName: String
    let description: String
    let locationName: String?
    let charging: ChargingInfo?
    let bluetooth: BluetoothInfo?
    let battery: BatteryInfo?
    let showsLocation: Bool
    let airQuality: AirQualityInfo?
    let widgetStyle: LockScreenWeatherWidgetStyle
    let showsChargingPercentage: Bool
    let temperatureInfo: TemperatureInfo?
    let usesGaugeTint: Bool
    let sunCycle: SunCycleInfo?
    let showsSunrise: Bool
    /// False when only the battery/Bluetooth/calendar parts of the widget are
    /// enabled; the panel then hides the weather segments (#523).
    var showsWeather: Bool = true
    /// 天气提醒用的逐小时预报；wttr.in 回落或还没取到时是 nil
    var forecast: ForecastInfo? = nil
}

extension LockScreenWeatherSnapshot.AirQualityInfo.Category {
    init(index: Int, scale: LockScreenWeatherAirQualityScale) {
        switch scale {
        case .us:
            switch index {
            case ..<0:
                self = .unknown
            case 0...50:
                self = .good
            case 51...100:
                self = .moderate
            case 101...150:
                self = .unhealthyForSensitive
            case 151...200:
                self = .unhealthy
            case 201...300:
                self = .veryUnhealthy
            case 301...:
                self = .hazardous
            default:
                self = .unknown
            }
        case .european:
            switch index {
            case ..<0:
                self = .unknown
            case 0...20:
                self = .good
            case 21...40:
                self = .fair
            case 41...60:
                self = .moderate
            case 61...80:
                self = .poor
            case 81...100:
                self = .veryPoor
            case 101...:
                self = .extremelyPoor
            default:
                self = .unknown
            }
        }
    }
}

private actor LockScreenWeatherProvider {
    private let session: URLSession
    private let decoder: JSONDecoder

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration)
        decoder = JSONDecoder()
    }

    func fetchSnapshot(location: CLLocation?) async throws -> LockScreenWeatherSnapshot {
        let source = Defaults[.lockScreenWeatherProviderSource]
        return try await fetchSnapshot(location: location, source: source)
    }

    func fetchSnapshot(location: CLLocation?, source: LockScreenWeatherProviderSource) async throws -> LockScreenWeatherSnapshot {
        switch source {
        case .wttr:
            return try await fetchWttrSnapshot(location: location)
        case .openMeteo:
            guard let location else {
                return try await fetchWttrSnapshot(location: nil)
            }
            return try await fetchOpenMeteoSnapshot(location: location)
        }
    }

    func geocode(city: String) async throws -> LockScreenWeatherManager.CustomLocation? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        components?.queryItems = [
            URLQueryItem(name: "name", value: city),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { throw WeatherProviderError.invalidURL }

        let (data, response) = try await session.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        guard let match = try decoder.decode(OpenMeteoGeocodingResponse.self, from: data).results?.first else {
            return nil
        }
        return LockScreenWeatherManager.CustomLocation(
            name: match.name,
            latitude: match.latitude,
            longitude: match.longitude
        )
    }

    private func fetchWttrSnapshot(location: CLLocation?) async throws -> LockScreenWeatherSnapshot {
        let locationSuffix: String
        if let coordinate = location?.coordinate {
            let lat = String(format: "%.4f", coordinate.latitude)
            let lon = String(format: "%.4f", coordinate.longitude)
            locationSuffix = "\(lat),\(lon)"
        } else {
            locationSuffix = ""
        }

        let query = "?format=j1&aqi=yes"
        let urlString = locationSuffix.isEmpty ? "https://wttr.in/\(query)" : "https://wttr.in/\(locationSuffix)\(query)"

        guard let url = URL(string: urlString) else {
            throw WeatherProviderError.invalidURL
        }

        let (data, response) = try await session.data(from: url)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        let payload = try decoder.decode(WTTRResponse.self, from: data)
        guard let condition = payload.currentCondition.first else {
            throw WeatherProviderError.noData
        }

        let unit = Defaults[.lockScreenWeatherTemperatureUnit]
        let usesMetric = unit.usesMetricSystem
        let rawTemperature = usesMetric ? condition.tempC : condition.tempF
        let temperatureValue = Double(rawTemperature) ?? 0
        let temperatureText = "\(Int(round(temperatureValue)))°"
        let unitSymbol = unit.symbol

        let forecast = payload.dailyWeather.first
        let minTempValue = forecast.flatMap { daily in
            let value = usesMetric ? daily.mintempC : daily.mintempF
            return value.flatMap(Double.init)
        }
        let maxTempValue = forecast.flatMap { daily in
            let value = usesMetric ? daily.maxtempC : daily.maxtempF
            return value.flatMap(Double.init)
        }

        let temperatureInfo = LockScreenWeatherSnapshot.TemperatureInfo(
            current: temperatureValue,
            minimum: minTempValue,
            maximum: maxTempValue,
            unitSymbol: unitSymbol
        )

        let code = Int(condition.weatherCode) ?? 113
        let isDaytime = condition.isDaytime ?? true
        let baseSymbol = WeatherSymbolMapper.symbol(for: code)
        let symbol = symbolAdjustedForDaylight(baseSymbol, isDaytime: isDaytime)
        let description = condition.localizedDescription

        let nearest = payload.nearestArea.first
        let locationName = nearest?.preferredName

        let airQualityInfo: LockScreenWeatherSnapshot.AirQualityInfo?
        if let index = condition.airQuality?.usIndexValue {
            let scale: LockScreenWeatherAirQualityScale = .us
            airQualityInfo = LockScreenWeatherSnapshot.AirQualityInfo(
                index: index,
                category: LockScreenWeatherSnapshot.AirQualityInfo.Category(index: index, scale: scale),
                scale: scale
            )
        } else {
            airQualityInfo = nil
        }

        return LockScreenWeatherSnapshot(
            temperatureText: temperatureText,
            symbolName: symbol,
            description: description,
            locationName: locationName,
            charging: nil,
            bluetooth: nil,
            battery: nil,
            showsLocation: true,
            airQuality: airQualityInfo,
            widgetStyle: .inline,
            showsChargingPercentage: true,
            temperatureInfo: temperatureInfo,
            usesGaugeTint: true,
            sunCycle: nil,
            showsSunrise: false
        )
    }

    private func fetchOpenMeteoSnapshot(location: CLLocation) async throws -> LockScreenWeatherSnapshot {
        let latitude = String(format: "%.4f", location.coordinate.latitude)
        let longitude = String(format: "%.4f", location.coordinate.longitude)

        let unit = Defaults[.lockScreenWeatherTemperatureUnit]
        let usesMetric = unit.usesMetricSystem
        var weatherComponents = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        var weatherQueryItems: [URLQueryItem] = [
            URLQueryItem(name: "latitude", value: latitude),
            URLQueryItem(name: "longitude", value: longitude),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day,pressure_msl"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset"),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "timezone", value: "auto")
        ]

        // 天气提醒（降雨 / 恶劣天气）开着才带逐小时字段：只开日落倒计时用不着它们，
        // 三项都关时请求和原来一模一样
        if Defaults[.islandWeatherRainEnabled] || Defaults[.islandWeatherSevereEnabled] {
            weatherQueryItems.append(URLQueryItem(
                name: "hourly",
                value: "precipitation_probability,weather_code,temperature_2m,wind_speed_10m,wind_gusts_10m,precipitation"
            ))
        }

        if let temperatureUnitParameter = unit.openMeteoTemperatureParameter {
            weatherQueryItems.append(URLQueryItem(name: "temperature_unit", value: temperatureUnitParameter))
        }

        weatherComponents?.queryItems = weatherQueryItems

        guard let weatherURL = weatherComponents?.url else {
            throw WeatherProviderError.invalidURL
        }

        let (weatherData, weatherResponse) = try await session.data(from: weatherURL)
        guard let weatherHTTP = weatherResponse as? HTTPURLResponse, (200..<300).contains(weatherHTTP.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        let weatherDecoder = JSONDecoder()
        weatherDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let weatherPayload = try weatherDecoder.decode(OpenMeteoForecastResponse.self, from: weatherData)
        guard let current = weatherPayload.current else {
            throw WeatherProviderError.noData
        }

        let temperatureValue = current.temperature2M ?? 0
        let temperatureText = "\(Int(round(temperatureValue)))°"
        let code = current.weatherCode ?? 0
        let mapping = OpenMeteoSymbolMapper.mapping(for: code)
        let isDaytime = (current.isDay ?? 1) == 1
        let symbolName = symbolAdjustedForDaylight(mapping.symbol, isDaytime: isDaytime)
        let unitSymbol = unit.symbol
        let minTempValue = weatherPayload.daily?.temperature2MMin?.first
        let maxTempValue = weatherPayload.daily?.temperature2MMax?.first
        let timezoneIdentifier = weatherPayload.timezone
        let utcOffsetSeconds = weatherPayload.utcOffsetSeconds
        let sunriseDate = nextSunEvent(from: weatherPayload.daily?.sunrise, timezoneIdentifier: timezoneIdentifier, offsetSeconds: utcOffsetSeconds)
        let sunsetDate = nextSunEvent(from: weatherPayload.daily?.sunset, timezoneIdentifier: timezoneIdentifier, offsetSeconds: utcOffsetSeconds)
        let sunCycle: LockScreenWeatherSnapshot.SunCycleInfo?
        if sunriseDate != nil || sunsetDate != nil {
            sunCycle = LockScreenWeatherSnapshot.SunCycleInfo(sunrise: sunriseDate, sunset: sunsetDate)
        } else {
            sunCycle = nil
        }

        let temperatureInfo = LockScreenWeatherSnapshot.TemperatureInfo(
            current: temperatureValue,
            minimum: minTempValue,
            maximum: maxTempValue,
            unitSymbol: unitSymbol
        )

        let selectedScale = Defaults[.lockScreenWeatherAQIScale]

        var airQualityInfo: LockScreenWeatherSnapshot.AirQualityInfo?
        if Defaults[.lockScreenWeatherShowsAQI] {
            airQualityInfo = try? await fetchOpenMeteoAirQuality(latitude: latitude, longitude: longitude, scale: selectedScale)
        }

        let hourlyForecast = makeHourlyForecast(
            from: weatherPayload.hourly,
            timezoneIdentifier: timezoneIdentifier,
            offsetSeconds: utcOffsetSeconds,
            usesMetric: usesMetric
        )
        let forecast = hourlyForecast.isEmpty ? nil : LockScreenWeatherSnapshot.ForecastInfo(
            hourly: hourlyForecast,
            timezoneIdentifier: timezoneIdentifier,
            utcOffsetSeconds: utcOffsetSeconds
        )

        return LockScreenWeatherSnapshot(
            temperatureText: temperatureText,
            symbolName: symbolName,
            description: mapping.description,
            locationName: nil,
            charging: nil,
            bluetooth: nil,
            battery: nil,
            showsLocation: true,
            airQuality: airQualityInfo,
            widgetStyle: .inline,
            showsChargingPercentage: true,
            temperatureInfo: temperatureInfo,
            usesGaugeTint: true,
            sunCycle: sunCycle,
            showsSunrise: false,
            forecast: forecast
        )
    }

    /// 逐小时预报 → 天气提醒要的那份。时间按地点时区解析（和日出日落用同一个解析）；
    /// 气温统一折算成摄氏度（请求按用户单位取回来），概率钳在 0–100
    private func makeHourlyForecast(
        from payload: OpenMeteoForecastResponse.Hourly?,
        timezoneIdentifier: String?,
        offsetSeconds: Int?,
        usesMetric: Bool
    ) -> [LockScreenWeatherSnapshot.HourlyForecast] {
        guard let payload, let times = payload.time else { return [] }
        func element<T>(_ values: [T?]?, at index: Int) -> T? {
            guard let values, values.indices.contains(index) else { return nil }
            return values[index]
        }
        var result: [LockScreenWeatherSnapshot.HourlyForecast] = []
        result.reserveCapacity(times.count)
        for (index, raw) in times.enumerated() {
            guard let date = parseLocalSunTime(raw, timezoneIdentifier: timezoneIdentifier, offsetSeconds: offsetSeconds) else {
                continue
            }
            let celsius = element(payload.temperature2M, at: index).map { usesMetric ? $0 : ($0 - 32) * 5 / 9 }
            let probability = element(payload.precipitationProbability, at: index).map { min(max($0, 0), 100) }
            result.append(LockScreenWeatherSnapshot.HourlyForecast(
                date: date,
                precipitationProbability: probability,
                weatherCode: element(payload.weatherCode, at: index),
                temperatureCelsius: celsius,
                windSpeed: element(payload.windSpeed10M, at: index),
                windGusts: element(payload.windGusts10M, at: index),
                precipitation: element(payload.precipitation, at: index)
            ))
        }
        return result
    }

    private func fetchOpenMeteoAirQuality(latitude: String, longitude: String, scale: LockScreenWeatherAirQualityScale) async throws -> LockScreenWeatherSnapshot.AirQualityInfo? {
        var airComponents = URLComponents(string: "https://air-quality-api.open-meteo.com/v1/air-quality")
        airComponents?.queryItems = [
            URLQueryItem(name: "latitude", value: latitude),
            URLQueryItem(name: "longitude", value: longitude),
            URLQueryItem(name: "current", value: scale.queryParameter),
            URLQueryItem(name: "timezone", value: "auto")
        ]

        guard let airURL = airComponents?.url else {
            throw WeatherProviderError.invalidURL
        }

        let (airData, airResponse) = try await session.data(from: airURL)
        guard let airHTTP = airResponse as? HTTPURLResponse, (200..<300).contains(airHTTP.statusCode) else {
            throw WeatherProviderError.invalidResponse
        }

        let airDecoder = JSONDecoder()
        airDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let airPayload = try airDecoder.decode(OpenMeteoAirQualityResponse.self, from: airData)
        guard let airCurrent = airPayload.current else {
            return nil
        }

        let rawValue: Double?
        switch scale {
        case .us:
            rawValue = airCurrent.usAqi
        case .european:
            rawValue = airCurrent.europeanAqi
        }

        guard let indexValue = rawValue else {
            return nil
        }

        let index = Int(round(indexValue))
        return LockScreenWeatherSnapshot.AirQualityInfo(
            index: index,
            category: LockScreenWeatherSnapshot.AirQualityInfo.Category(index: index, scale: scale),
            scale: scale
        )
    }

    private func nextSunEvent(from values: [String]?, timezoneIdentifier: String?, offsetSeconds: Int?) -> Date? {
        guard let values else { return nil }
        let now = Date()
        for value in values {
            if let date = parseLocalSunTime(value, timezoneIdentifier: timezoneIdentifier, offsetSeconds: offsetSeconds), date >= now {
                return date
            }
        }
        guard let fallbackValue = values.last else { return nil }
        return parseLocalSunTime(fallbackValue, timezoneIdentifier: timezoneIdentifier, offsetSeconds: offsetSeconds)
    }

    private func parseLocalSunTime(_ value: String, timezoneIdentifier: String?, offsetSeconds: Int?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        if let identifier = timezoneIdentifier, let timeZone = TimeZone(identifier: identifier) {
            formatter.timeZone = timeZone
        } else if let offset = offsetSeconds, let timeZone = TimeZone(secondsFromGMT: offset) {
            formatter.timeZone = timeZone
        }
        return formatter.date(from: value)
    }
}

private struct OpenMeteoGeocodingResponse: Decodable {
    struct Result: Decodable {
        let name: String
        let latitude: Double
        let longitude: Double
    }

    let results: [Result]?
}

enum WeatherProviderError: Error {
    case invalidURL
    case invalidResponse
    case noData
}

private struct WTTRResponse: Decodable {
    let current_condition: [WTTRCurrentCondition]
    let nearest_area: [WTTRNearestArea]?
    let weather: [WTTRDailyWeather]?

    var currentCondition: [WTTRCurrentCondition] { current_condition }
    var nearestArea: [WTTRNearestArea] { nearest_area ?? [] }
    var dailyWeather: [WTTRDailyWeather] { weather ?? [] }
}

private struct WTTRCurrentCondition: Decodable {
    private enum CodingKeys: String, CodingKey {
        case tempC = "temp_C"
        case tempF = "temp_F"
        case weatherCode
        case weatherDesc
        case langEn = "lang_en"
        case pressure = "pressure"
        case pressureInches = "pressureInches"
        case airQuality = "air_quality"
        case isday = "isday"
    }

    let tempC: String
    let tempF: String
    let weatherCode: String
    let weatherDesc: [WTTRTextValue]?
    let langEn: [WTTRTextValue]?
    let pressure: String?
    let pressureInches: String?
    let airQuality: WTTRAirQuality?
    let isday: String?

    var localizedDescription: String {
        if let english = langEn?.first?.value, !english.isEmpty {
            return english
        }
        if let desc = weatherDesc?.first?.value, !desc.isEmpty {
            return desc
        }
        return ""
    }

    var isDaytime: Bool? {
        guard let isday else { return nil }
        let normalized = isday.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "1" || normalized == "yes"
    }
}

private struct WTTRTextValue: Decodable {
    let value: String
}

private struct WTTRAirQuality: Decodable {
    private enum CodingKeys: String, CodingKey {
        case usEpaIndex = "us-epa-index"
        case gbDefraIndex = "gb-defra-index"
    }

    let usEpaIndex: String?
    let gbDefraIndex: String?

    var usIndexValue: Int? {
        guard let value = usEpaIndex else { return nil }
        return Int(value)
    }
}

private struct WTTRDailyWeather: Decodable {
    private enum CodingKeys: String, CodingKey {
        case maxtempC = "maxtempC"
        case maxtempF = "maxtempF"
        case mintempC = "mintempC"
        case mintempF = "mintempF"
    }

    let maxtempC: String?
    let maxtempF: String?
    let mintempC: String?
    let mintempF: String?
}

private struct WTTRNearestArea: Decodable {
    let areaName: [WTTRTextValue]?
    let region: [WTTRTextValue]?
    let country: [WTTRTextValue]?

    private enum CodingKeys: String, CodingKey {
        case areaName = "areaName"
        case region
        case country
    }

    var preferredName: String? {
        if let name = areaName?.first?.value, !name.isEmpty {
            return name
        }
        if let regionName = region?.first?.value, !regionName.isEmpty {
            return regionName
        }
        if let countryName = country?.first?.value, !countryName.isEmpty {
            return countryName
        }
        return nil
    }
}

private struct OpenMeteoForecastResponse: Decodable {
    struct Current: Decodable {
        let time: String?
        let temperature2M: Double?
        let weatherCode: Int?
        let pressureMsl: Double?
        let isDay: Int?
    }

    struct Hourly: Decodable {
        let time: [String]?
        let precipitationProbability: [Int?]?
        let weatherCode: [Int?]?
        let temperature2M: [Double?]?
        let windSpeed10M: [Double?]?
        let windGusts10M: [Double?]?
        let precipitation: [Double?]?
    }

    let current: Current?
    let hourly: Hourly?
    let daily: Daily?
    let timezone: String?
    let utcOffsetSeconds: Int?

    struct Daily: Decodable {
        let temperature2MMax: [Double]?
        let temperature2MMin: [Double]?
        let sunrise: [String]?
        let sunset: [String]?
    }
}

private struct OpenMeteoAirQualityResponse: Decodable {
    struct Current: Decodable {
        let time: String?
        let usAqi: Double?
        let europeanAqi: Double?
    }

    let current: Current?
}

private enum OpenMeteoSymbolMapper {
    static func mapping(for code: Int) -> (symbol: String, description: String) {
        switch code {
        case 0:
            return ("sun.max.fill", "Clear sky")
        case 1:
            return ("cloud.sun.fill", "Mainly clear")
        case 2:
            return ("cloud.sun.fill", "Partly cloudy")
        case 3:
            return ("cloud.fill", "Overcast")
        case 45, 48:
            return ("cloud.fog.fill", "Fog")
        case 51, 53, 55:
            return ("cloud.drizzle.fill", "Drizzle")
        case 56, 57:
            return ("cloud.sleet.fill", "Freezing drizzle")
        case 61, 63, 65:
            return ("cloud.rain.fill", "Rain")
        case 66, 67:
            return ("cloud.sleet.fill", "Freezing rain")
        case 71, 73, 75, 77:
            return ("cloud.snow.fill", "Snow")
        case 80, 81, 82:
            return ("cloud.heavyrain.fill", "Rain showers")
        case 85, 86:
            return ("cloud.snow.fill", "Snow showers")
        case 95:
            return ("cloud.bolt.rain.fill", "Thunderstorm")
        case 96, 99:
            return ("cloud.bolt.rain.fill", "Thunderstorm with hail")
        default:
            return ("cloud.sun.fill", "Cloudy")
        }
    }
}

private enum WeatherSymbolMapper {
    static func symbol(for code: Int) -> String {
        switch code {
        case 113:
            return "sun.max.fill"
        case 116:
            return "cloud.sun.fill"
        case 119, 122:
            return "cloud.fill"
        case 143, 248, 260:
            return "cloud.fog.fill"
        case 176, 263, 266, 293, 296, 299, 302, 353, 356, 359:
            return "cloud.rain.fill"
        case 179, 182, 185, 311, 314, 317, 320, 362, 365:
            return "cloud.sleet.fill"
        case 227, 230, 281, 284, 323, 326, 329, 332, 335, 338, 368, 371, 374, 377:
            return "cloud.snow.fill"
        case 200, 386, 389, 392, 395:
            return "cloud.bolt.rain.fill"
        default:
            return "cloud.sun.fill"
        }
    }
}

private func symbolAdjustedForDaylight(_ symbol: String, isDaytime: Bool) -> String {
    guard !isDaytime else { return symbol }
    switch symbol {
    case "sun.max.fill":
        return "moon.stars.fill"
    case "cloud.sun.fill":
        return "cloud.moon.fill"
    case "cloud.sun.rain.fill":
        return "cloud.moon.rain.fill"
    case "cloud.sun.bolt.fill":
        return "cloud.moon.bolt.fill"
    default:
        return symbol
    }
}

@MainActor
private final class LockScreenWeatherLocationProvider: NSObject, CLLocationManagerDelegate {
    private let manager: CLLocationManager
    private var pendingContinuations: [CheckedContinuation<CLLocation?, Never>] = []
    private var lastLocation: CLLocation?

    override init() {
        manager = CLLocationManager()
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func prepareAuthorization() {
        let status = CLLocationManager.authorizationStatus()
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func currentLocation() async -> CLLocation? {
        let status = CLLocationManager.authorizationStatus()
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            if let lastLocation, abs(lastLocation.timestamp.timeIntervalSinceNow) < 1800 {
                return lastLocation
            }
            manager.requestLocation()
            return await withCheckedContinuation { continuation in
                self.pendingContinuations.append(continuation)
            }
        default:
            return nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            self.lastLocation = locations.last
            self.flushContinuations(with: self.lastLocation)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.flushContinuations(with: nil)
        }
    }

    private func flushContinuations(with location: CLLocation?) {
        guard !pendingContinuations.isEmpty else { return }
        let continuations = pendingContinuations
        pendingContinuations.removeAll()
        continuations.forEach { $0.resume(returning: location) }
    }
}

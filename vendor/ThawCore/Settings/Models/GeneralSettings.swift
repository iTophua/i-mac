//
//  GeneralSettings.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import SwiftUI

// MARK: - GeneralSettings

/// Model for the app's General settings.
@MainActor
@Observable
final class GeneralSettings {
    private let diagLog = DiagLog(category: "GeneralSettings")
    /// A Boolean value that indicates whether the Ice icon
    /// should be shown.
    var showIceIcon = ThawDefaults.DefaultValue.showIceIcon {
        didSet {
            guard oldValue != showIceIcon else { return }
            ThawDefaults.set(showIceIcon, forKey: .showIceIcon)
        }
    }

    /// An icon to show in the menu bar, with a different image
    /// for when items are visible or hidden.
    var iceIcon = ThawDefaults.DefaultValue.iceIcon {
        didSet {
            guard oldValue != iceIcon else { return }
            if case .custom = iceIcon.name {
                lastCustomIceIcon = iceIcon
            }
            do {
                let data = try encoder.encode(iceIcon)
                ThawDefaults.set(data, forKey: .iceIcon)
            } catch {
                diagLog.error("Error encoding \(Constants.displayName) icon: \(error)")
            }
        }
    }

    /// The last user-selected custom Ice icon.
    var lastCustomIceIcon: ControlItemImageSet?

    /// A Boolean value that indicates whether custom Ice icons
    /// should be rendered as template images.
    var customIceIconIsTemplate = ThawDefaults.DefaultValue.customIceIconIsTemplate {
        didSet {
            guard oldValue != customIceIconIsTemplate else { return }
            ThawDefaults.set(customIceIconIsTemplate, forKey: .customIceIconIsTemplate)
        }
    }

    // MARK: - Deprecated (Per-Display Migration)

    // These properties are kept for one release cycle for downgrade safety.
    // New code should use `AppSettings.displaySettings` instead.

    /// A Boolean value that indicates whether to show hidden items
    /// in a separate bar below the menu bar.
    var useIceBar = ThawDefaults.DefaultValue.useIceBar {
        didSet {
            guard oldValue != useIceBar else { return }
            ThawDefaults.set(useIceBar, forKey: .useIceBar)
        }
    }

    /// A Boolean value that indicates whether to use the Thaw Bar
    /// only on displays with a notch.
    var useIceBarOnlyOnNotchedDisplay = ThawDefaults.DefaultValue.useIceBarOnlyOnNotchedDisplay {
        didSet {
            guard oldValue != useIceBarOnlyOnNotchedDisplay else { return }
            ThawDefaults.set(useIceBarOnlyOnNotchedDisplay, forKey: .useIceBarOnlyOnNotchedDisplay)
        }
    }

    /// The location where the Thaw Bar appears.
    var iceBarLocation = ThawDefaults.DefaultValue.iceBarLocation {
        didSet {
            guard oldValue != iceBarLocation else { return }
            ThawDefaults.set(iceBarLocation.rawValue, forKey: .iceBarLocation)
        }
    }

    /// A Boolean value that indicates whether the Thaw Bar should
    /// appear at the mouse pointer's location when shown by a hotkey.
    var iceBarLocationOnHotkey = ThawDefaults.DefaultValue.iceBarLocationOnHotkey {
        didSet {
            guard oldValue != iceBarLocationOnHotkey else { return }
            ThawDefaults.set(iceBarLocationOnHotkey, forKey: .iceBarLocationOnHotkey)
        }
    }

    /// A Boolean value that indicates whether the hidden section
    /// should be shown when the mouse pointer clicks in an empty
    /// area of the menu bar.
    var showOnClick = ThawDefaults.DefaultValue.showOnClick {
        didSet {
            guard oldValue != showOnClick else { return }
            ThawDefaults.set(showOnClick, forKey: .showOnClick)
        }
    }

    /// A Boolean value that indicates whether the always-hidden section
    /// should be shown when the mouse pointer double-clicks in an
    /// empty area of the menu bar.
    var showOnDoubleClick = ThawDefaults.DefaultValue.showOnDoubleClick {
        didSet {
            guard oldValue != showOnDoubleClick else { return }
            ThawDefaults.set(showOnDoubleClick, forKey: .showOnDoubleClick)
        }
    }

    /// A Boolean value that indicates whether the hidden section
    /// should be shown when the mouse pointer hovers over an
    /// empty area of the menu bar.
    var showOnHover = ThawDefaults.DefaultValue.showOnHover {
        didSet {
            guard oldValue != showOnHover else { return }
            ThawDefaults.set(showOnHover, forKey: .showOnHover)
        }
    }

    /// A Boolean value that indicates whether the hidden section
    /// should be shown or hidden when the user scrolls in the
    /// menu bar.
    var showOnScroll = ThawDefaults.DefaultValue.showOnScroll {
        didSet {
            guard oldValue != showOnScroll else { return }
            ThawDefaults.set(showOnScroll, forKey: .showOnScroll)
        }
    }

    // The offset to apply to the menu bar item spacing and padding.

    /// A Boolean value that indicates whether the hidden section
    /// should automatically rehide.
    var autoRehide = ThawDefaults.DefaultValue.autoRehide {
        didSet {
            guard oldValue != autoRehide else { return }
            ThawDefaults.set(autoRehide, forKey: .autoRehide)
        }
    }

    /// A strategy that determines how the auto-rehide feature works.
    var rehideStrategy = ThawDefaults.DefaultValue.rehideStrategy {
        didSet {
            guard oldValue != rehideStrategy else { return }
            ThawDefaults.set(rehideStrategy.rawValue, forKey: .rehideStrategy)
        }
    }

    /// A time interval for the auto-rehide feature when its rule
    /// is ``RehideStrategy/timed``.
    var rehideInterval = ThawDefaults.DefaultValue.rehideInterval {
        didSet {
            guard oldValue != rehideInterval else { return }
            ThawDefaults.set(rehideInterval, forKey: .rehideInterval)
        }
    }

    /// Encoder for properties.
    @ObservationIgnored
    private let encoder = JSONEncoder()

    /// Decoder for properties.
    @ObservationIgnored
    private let decoder = JSONDecoder()

    /// Storage for internal observers.
    @ObservationIgnored
    private var cancellables = Set<AnyCancellable>()

    /// The shared app state.
    @ObservationIgnored
    private(set) weak var appState: AppState?

    /// Performs the initial setup of the model.
    ///
    /// The app state is only stored, never read, by this model: the setup it
    /// performs is reading `ThawDefaults` and subscribing to the Settings-URI
    /// notification. The parameter is optional so that setup can be driven
    /// without standing up an ``AppState``; the app always passes one.
    func performSetup(with appState: AppState? = nil) {
        self.appState = appState
        loadInitialState()
        configureObservers()
    }

    /// Loads the model's initial state.
    private func loadInitialState() {
        ThawDefaults.ifPresent(key: .showIceIcon, assign: &showIceIcon)
        ThawDefaults.ifPresent(key: .customIceIconIsTemplate, assign: &customIceIconIsTemplate)
        ThawDefaults.ifPresent(key: .useIceBar, assign: &useIceBar)
        ThawDefaults.ifPresent(key: .useIceBarOnlyOnNotchedDisplay, assign: &useIceBarOnlyOnNotchedDisplay)
        ThawDefaults.ifPresent(key: .iceBarLocationOnHotkey, assign: &iceBarLocationOnHotkey)
        ThawDefaults.ifPresent(key: .showOnClick, assign: &showOnClick)
        ThawDefaults.ifPresent(key: .showOnDoubleClick, assign: &showOnDoubleClick)
        ThawDefaults.ifPresent(key: .showOnHover, assign: &showOnHover)
        ThawDefaults.ifPresent(key: .showOnScroll, assign: &showOnScroll)
        ThawDefaults.ifPresent(key: .autoRehide, assign: &autoRehide)
        ThawDefaults.ifPresent(key: .rehideInterval, assign: &rehideInterval)

        ThawDefaults.ifPresent(key: .iceBarLocation) { rawValue in
            if let location = IceBarLocation(rawValue: rawValue) {
                iceBarLocation = location
            }
        }
        ThawDefaults.ifPresent(key: .rehideStrategy) { rawValue in
            if let strategy = RehideStrategy(rawValue: rawValue) {
                rehideStrategy = strategy
            }
        }

        if let data = ThawDefaults.data(forKey: .iceIcon) {
            do {
                iceIcon = try decoder.decode(ControlItemImageSet.self, from: data)
            } catch {
                diagLog.error("Error decoding \(Constants.displayName) icon: \(error)")
            }
            if case .custom = iceIcon.name {
                lastCustomIceIcon = iceIcon
            }
        }
    }

    /// Configures the internal observers for the model.
    ///
    /// Persistence for most properties is now driven by `didSet` on each
    /// property (see above), replacing the previous `$property.persistToDefaults`
    /// Combine pipelines. Only the Settings-URI notification subscription
    /// remains Combine-based here.
    private func configureObservers() {
        cancellables = [
            NotificationCenter.observeSettingsChangesViaURI { [weak self] change in
                self?.handleExternalSettingsChange(change)
            },
        ]
    }

    /// Handles settings changed externally via Settings URI scheme.
    private func handleExternalSettingsChange(_ change: ExternalSettingsChange) {
        let key = change.key

        // Handle boolean values
        if let boolValue = change.boolValue {
            diagLog.debug("GeneralSettings: Received external change for \(key) = \(boolValue)")

            switch key {
            case "showIceIcon" where showIceIcon != boolValue:
                showIceIcon = boolValue
            case "customIceIconIsTemplate" where customIceIconIsTemplate != boolValue:
                customIceIconIsTemplate = boolValue
            case "useIceBar" where useIceBar != boolValue:
                useIceBar = boolValue
            case "useIceBarOnlyOnNotchedDisplay" where useIceBarOnlyOnNotchedDisplay != boolValue:
                useIceBarOnlyOnNotchedDisplay = boolValue
            case "iceBarLocationOnHotkey" where iceBarLocationOnHotkey != boolValue:
                iceBarLocationOnHotkey = boolValue
            case "showOnClick" where showOnClick != boolValue:
                showOnClick = boolValue
            case "showOnDoubleClick" where showOnDoubleClick != boolValue:
                showOnDoubleClick = boolValue
            case "showOnHover" where showOnHover != boolValue:
                showOnHover = boolValue
            case "showOnScroll" where showOnScroll != boolValue:
                showOnScroll = boolValue
            case "autoRehide" where autoRehide != boolValue:
                autoRehide = boolValue
            default:
                // Key not handled by GeneralSettings or value unchanged
                break
            }
        }

        // Handle double values
        if let doubleValue = change.doubleValue {
            diagLog.debug("GeneralSettings: Received external change for \(key) = \(doubleValue)")

            if key == "rehideInterval", rehideInterval != doubleValue {
                rehideInterval = doubleValue
            }
        }

        // Handle enum values (raw integers)
        if let rawEnumValue = change.rawEnumValue {
            diagLog.debug("GeneralSettings: Received external change for \(key) = \(rawEnumValue)")

            if key == "rehideStrategy",
               let strategy = RehideStrategy(rawValue: rawEnumValue),
               rehideStrategy != strategy
            {
                rehideStrategy = strategy
            }
        }
    }
}

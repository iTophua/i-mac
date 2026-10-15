//
//  SettingsResetter.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

extension AppSettings {
    /// Resets all settings to their default values.
    func resetAllSettingsToDefaults() {
        resetGeneral()
        resetAdvanced()
        resetHotkeys()
        resetDisplay()
        resetAppearance()
        // Not a setting, but a learned verdict about the user's other apps.
        // A reset is the one moment they explicitly ask for a clean slate,
        // and it is the only way to clear a record from the UI.
        appState?.itemManager.failureLedger.removeAll()
    }

    /// Resets Appearance settings to their default values.
    func resetAppearance() {
        // AppSettings doesn't have direct access to appearanceManager,
        // but it is available on AppState.
        // If we want to reset it from here, we need to go through appState.
        appState?.appearanceManager.configuration = ThawDefaults.DefaultValue.menuBarAppearanceConfigurationV2
    }

    /// Resets General settings to their default values.
    func resetGeneral() {
        general.showIceIcon = ThawDefaults.DefaultValue.showIceIcon
        general.iceIcon = ThawDefaults.DefaultValue.iceIcon
        general.lastCustomIceIcon = nil
        general.customIceIconIsTemplate = ThawDefaults.DefaultValue.customIceIconIsTemplate
        general.useIceBar = ThawDefaults.DefaultValue.useIceBar
        general.useIceBarOnlyOnNotchedDisplay = ThawDefaults.DefaultValue.useIceBarOnlyOnNotchedDisplay
        general.iceBarLocation = ThawDefaults.DefaultValue.iceBarLocation
        general.iceBarLocationOnHotkey = ThawDefaults.DefaultValue.iceBarLocationOnHotkey
        general.showOnClick = ThawDefaults.DefaultValue.showOnClick
        general.showOnDoubleClick = ThawDefaults.DefaultValue.showOnDoubleClick
        general.showOnHover = ThawDefaults.DefaultValue.showOnHover
        general.showOnScroll = ThawDefaults.DefaultValue.showOnScroll
        general.autoRehide = ThawDefaults.DefaultValue.autoRehide
        general.rehideStrategy = ThawDefaults.DefaultValue.rehideStrategy
        general.rehideInterval = ThawDefaults.DefaultValue.rehideInterval
    }

    /// Resets Advanced settings to their default values.
    func resetAdvanced() {
        advanced.enableAlwaysHiddenSection = ThawDefaults.DefaultValue.enableAlwaysHiddenSection
        advanced.useOptionClickToShowAlwaysHiddenSection = ThawDefaults.DefaultValue.useOptionClickToShowAlwaysHiddenSection
        advanced.useDoubleClickToShowAlwaysHiddenSection = ThawDefaults.DefaultValue.useDoubleClickToShowAlwaysHiddenSection
        advanced.showAllSectionsOnUserDrag = ThawDefaults.DefaultValue.showAllSectionsOnUserDrag
        appState?.itemManager.updateNewItemsPlacement(section: .hidden, arrangedViews: [])
        advanced.sectionDividerStyle = ThawDefaults.DefaultValue.sectionDividerStyle
        advanced.hideApplicationMenus = ThawDefaults.DefaultValue.hideApplicationMenus
        advanced.enableSecondaryContextMenu = ThawDefaults.DefaultValue.enableSecondaryContextMenu
        advanced.enableSecondaryContextMenuQuit = ThawDefaults.DefaultValue.enableSecondaryContextMenuQuit
        advanced.showOnHoverDelay = ThawDefaults.DefaultValue.showOnHoverDelay
        advanced.tooltipDelay = ThawDefaults.DefaultValue.tooltipDelay
        advanced.showMenuBarTooltips = ThawDefaults.DefaultValue.showMenuBarTooltips
        advanced.iconRefreshInterval = ThawDefaults.DefaultValue.iconRefreshInterval
        advanced.enableDiagnosticLogging = ThawDefaults.DefaultValue.enableDiagnosticLogging
        advanced.enableMenuBarItemOverflow = ThawDefaults.DefaultValue.enableMenuBarItemOverflow
        advanced.useThawBarOnNotchOverflow = ThawDefaults.DefaultValue.useThawBarOnNotchOverflow
        advanced.automaticArrangementEnabled = ThawDefaults.DefaultValue.automaticArrangementEnabled
        advanced.useAXClickDelivery = ThawDefaults.DefaultValue.useAXClickDelivery
        advanced.searchSectionOrder = AdvancedSettings.sanitizedSearchSectionOrder(
            from: ThawDefaults.DefaultValue.searchSectionOrder
        )
        advanced.searchIncludeVisible = ThawDefaults.DefaultValue.searchIncludeVisible
        advanced.searchIncludeHidden = ThawDefaults.DefaultValue.searchIncludeHidden
        advanced.searchIncludeAlwaysHidden = ThawDefaults.DefaultValue.searchIncludeAlwaysHidden
        advanced.moveCursorToRevealedItem = ThawDefaults.DefaultValue.moveCursorToRevealedItem
    }

    /// Resets Hotkeys settings to their default values.
    func resetHotkeys() {
        ThawDefaults.set(ThawDefaults.DefaultValue.hotkeys, forKey: .hotkeys)
        for hotkey in hotkeys.hotkeys {
            hotkey.keyCombination = nil
        }
    }

    /// Resets Display settings to their default values.
    func resetDisplay() {
        displaySettings.configurations = ThawDefaults.DefaultValue.displayIceBarConfigurations
        displaySettings.globalConfiguration = ThawDefaults.DefaultValue.globalDisplayConfiguration
        displaySettings.confirmSpacingRelaunch = ThawDefaults.DefaultValue.confirmSpacingRelaunch
        displaySettings.unconfirmedSpacingProfileScope = ThawDefaults.DefaultValue.unconfirmedSpacingProfileScope
    }
}

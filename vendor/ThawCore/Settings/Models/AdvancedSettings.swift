//
//  AdvancedSettings.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Algorithms
import Combine
import SwiftUI

// MARK: - AdvancedSettings

/// Model for the app's Advanced settings.
@MainActor
@Observable
final class AdvancedSettings {
    /// A Boolean value that indicates whether the always-hidden section
    /// is enabled.
    var enableAlwaysHiddenSection = ThawDefaults.DefaultValue.enableAlwaysHiddenSection {
        didSet {
            guard oldValue != enableAlwaysHiddenSection else { return }
            ThawDefaults.set(enableAlwaysHiddenSection, forKey: .enableAlwaysHiddenSection)
        }
    }

    var useOptionClickToShowAlwaysHiddenSection = ThawDefaults.DefaultValue.useOptionClickToShowAlwaysHiddenSection {
        didSet {
            guard oldValue != useOptionClickToShowAlwaysHiddenSection else { return }
            ThawDefaults.set(useOptionClickToShowAlwaysHiddenSection, forKey: .useOptionClickToShowAlwaysHiddenSection)
        }
    }

    var useDoubleClickToShowAlwaysHiddenSection = ThawDefaults.DefaultValue.useDoubleClickToShowAlwaysHiddenSection {
        didSet {
            guard oldValue != useDoubleClickToShowAlwaysHiddenSection else { return }
            ThawDefaults.set(useDoubleClickToShowAlwaysHiddenSection, forKey: .useDoubleClickToShowAlwaysHiddenSection)
        }
    }

    /// A Boolean value that indicates whether to show all sections when
    /// the user is dragging items in the menu bar.
    var showAllSectionsOnUserDrag = ThawDefaults.DefaultValue.showAllSectionsOnUserDrag {
        didSet {
            guard oldValue != showAllSectionsOnUserDrag else { return }
            ThawDefaults.set(showAllSectionsOnUserDrag, forKey: .showAllSectionsOnUserDrag)
        }
    }

    /// The display style for section divider control items.
    var sectionDividerStyle = ThawDefaults.DefaultValue.sectionDividerStyle {
        didSet {
            guard oldValue != sectionDividerStyle else { return }
            ThawDefaults.set(sectionDividerStyle.rawValue, forKey: .sectionDividerStyle)
        }
    }

    /// A Boolean value that indicates whether the application menus
    /// should be hidden if needed to show all menu bar items.
    var hideApplicationMenus = ThawDefaults.DefaultValue.hideApplicationMenus {
        didSet {
            guard oldValue != hideApplicationMenus else { return }
            ThawDefaults.set(hideApplicationMenus, forKey: .hideApplicationMenus)
        }
    }

    /// A Boolean value that indicates whether to show a context menu
    /// when the user right-clicks the menu bar.
    var enableSecondaryContextMenu = ThawDefaults.DefaultValue.enableSecondaryContextMenu {
        didSet {
            guard oldValue != enableSecondaryContextMenu else { return }
            ThawDefaults.set(enableSecondaryContextMenu, forKey: .enableSecondaryContextMenu)
        }
    }

    /// A Boolean value that indicates whether the secondary context menu
    /// includes a Quit item.
    var enableSecondaryContextMenuQuit = ThawDefaults.DefaultValue.enableSecondaryContextMenuQuit {
        didSet {
            guard oldValue != enableSecondaryContextMenuQuit else { return }
            ThawDefaults.set(enableSecondaryContextMenuQuit, forKey: .enableSecondaryContextMenuQuit)
        }
    }

    /// The delay before showing on hover.
    var showOnHoverDelay = ThawDefaults.DefaultValue.showOnHoverDelay {
        didSet {
            guard oldValue != showOnHoverDelay else { return }
            ThawDefaults.set(showOnHoverDelay, forKey: .showOnHoverDelay)
        }
    }

    /// The delay before showing a tooltip when hovering over a menu bar item.
    var tooltipDelay = ThawDefaults.DefaultValue.tooltipDelay {
        didSet {
            guard oldValue != tooltipDelay else { return }
            ThawDefaults.set(tooltipDelay, forKey: .tooltipDelay)
        }
    }

    /// A Boolean value that indicates whether tooltips are shown when hovering
    /// over menu bar items in the actual menu bar (not just in the IceBar or settings).
    var showMenuBarTooltips = ThawDefaults.DefaultValue.showMenuBarTooltips {
        didSet {
            guard oldValue != showMenuBarTooltips else { return }
            ThawDefaults.set(showMenuBarTooltips, forKey: .showMenuBarTooltips)
        }
    }

    /// The interval between icon image refreshes in panels (Thaw Bar, search, layout).
    ///
    /// Always held on the discrete grid the "Icon refresh rate" slider can
    /// express: `0` (Off) or `1/n` for `n` in `1...maxIconRefreshRate`. Writes
    /// from the slider, URI, profiles, and ThawDefaults load are all snapped here
    /// so the UI and the live-refresh loop never disagree.
    var iconRefreshInterval = ThawDefaults.DefaultValue.iconRefreshInterval {
        didSet {
            let normalized = Self.normalizedIconRefreshInterval(iconRefreshInterval)
            let didNormalize = iconRefreshInterval != normalized
            if didNormalize {
                iconRefreshInterval = normalized
            }
            guard didNormalize || oldValue != iconRefreshInterval else { return }
            ThawDefaults.set(iconRefreshInterval, forKey: .iconRefreshInterval)
        }
    }

    /// Snaps an icon-refresh interval onto the values the slider can express.
    ///
    /// - `<= 0` stays Off (`0`).
    /// - Otherwise snaps to `1 / clamp(round(1 / interval), 1, ceiling)`,
    ///   where the ceiling is ``MenuBarItemImageCache/maxIconRefreshRate``.
    /// - Idempotent: already-on-grid values round-trip unchanged.
    nonisolated static func normalizedIconRefreshInterval(_ interval: TimeInterval) -> TimeInterval {
        guard interval > 0 else { return 0 }
        let ceiling = MenuBarItemImageCache.maxIconRefreshRate
        let fps = min(max((1.0 / interval).rounded(), 1), ceiling)
        return 1.0 / fps
    }

    /// A Boolean value that indicates whether diagnostic logging to file is enabled.
    var enableDiagnosticLogging = ThawDefaults.DefaultValue.enableDiagnosticLogging {
        didSet {
            guard oldValue != enableDiagnosticLogging else { return }
            ThawDefaults.set(enableDiagnosticLogging, forKey: .enableDiagnosticLogging)
            #if DEBUG
                // Debug builds keep logging on regardless of profile swaps
                // or user toggles so we never miss capture during dev.
                DiagnosticLogger.shared.isEnabled = true
            #else
                DiagnosticLogger.shared.isEnabled = enableDiagnosticLogging
            #endif
        }
    }

    /// A Boolean value that controls whether profile-apply overflows menu bar
    /// items from visible to hidden when they don't fit on a notched display.
    /// Only affects notched displays; non-notched displays never use this path.
    var enableMenuBarItemOverflow = ThawDefaults.DefaultValue.enableMenuBarItemOverflow {
        didSet {
            guard oldValue != enableMenuBarItemOverflow else { return }
            ThawDefaults.set(enableMenuBarItemOverflow, forKey: .enableMenuBarItemOverflow)
        }
    }

    /// A Boolean value that controls whether Thaw rearranges the menu bar on
    /// its own initiative.
    ///
    /// The escape hatch for bars where the automatic paths misbehave. When
    /// off, the late-arrival re-sort and the saved-layout restore both stand
    /// down; applying a profile still works, and items can still be arranged
    /// by ⌘ Command + dragging them in the menu bar. Read at the single
    /// choke point in `MenuBarItemManager.applyProfileLayout`, which is also
    /// where the graduated responses (the idle gate, concealed-order
    /// relaxation, unfinished-batch rationing) live.
    var automaticArrangementEnabled = ThawDefaults.DefaultValue.automaticArrangementEnabled {
        didSet {
            guard oldValue != automaticArrangementEnabled else { return }
            ThawDefaults.set(automaticArrangementEnabled, forKey: .automaticArrangementEnabled)
        }
    }

    /// A Boolean value that controls whether the Thaw Bar is used to reveal
    /// hidden items while notch overflow has items ejected.
    ///
    /// Expanding the hidden section inline cannot show items that overflow
    /// ejected: they were ejected precisely because the visible row had no room
    /// left beside the notch. When this is on, a display with ejected items
    /// reveals through the Thaw Bar regardless of its per-display Thaw Bar
    /// setting. Only affects displays that currently have ejected items.
    var useThawBarOnNotchOverflow = ThawDefaults.DefaultValue.useThawBarOnNotchOverflow {
        didSet {
            guard oldValue != useThawBarOnNotchOverflow else { return }
            ThawDefaults.set(useThawBarOnNotchOverflow, forKey: .useThawBarOnNotchOverflow)
        }
    }

    /// A Boolean value that controls whether left-clicks on menu bar items
    /// from the IceBar are delivered via an accessibility action (AXShowMenu,
    /// falling back to AXPress) instead of a synthetic mouse click.
    /// Default on and no longer surfaced in Settings; automatically falls
    /// back to the synthetic click on any failure. Moves and right-clicks
    /// are unaffected.
    var useAXClickDelivery = ThawDefaults.DefaultValue.useAXClickDelivery {
        didSet {
            guard oldValue != useAXClickDelivery else { return }
            ThawDefaults.set(useAXClickDelivery, forKey: .useAXClickDelivery)
        }
    }

    /// The order in which menu bar sections appear in the search panel.
    var searchSectionOrder: [MenuBarSection.Name] = ThawDefaults.DefaultValue.searchSectionOrder
        .compactMap(MenuBarSection.Name.init(rawValue:))
    {
        didSet {
            guard oldValue != searchSectionOrder else { return }
            ThawDefaults.set(searchSectionOrder.map(\.rawValue), forKey: .searchSectionOrder)
        }
    }

    /// A Boolean value that indicates whether items from the visible section
    /// are included in the menu bar search panel.
    var searchIncludeVisible = ThawDefaults.DefaultValue.searchIncludeVisible {
        didSet {
            guard oldValue != searchIncludeVisible else { return }
            ThawDefaults.set(searchIncludeVisible, forKey: .searchIncludeVisible)
        }
    }

    /// A Boolean value that indicates whether items from the hidden section
    /// are included in the menu bar search panel.
    var searchIncludeHidden = ThawDefaults.DefaultValue.searchIncludeHidden {
        didSet {
            guard oldValue != searchIncludeHidden else { return }
            ThawDefaults.set(searchIncludeHidden, forKey: .searchIncludeHidden)
        }
    }

    /// A Boolean value that indicates whether items from the always-hidden section
    /// are included in the menu bar search panel.
    var searchIncludeAlwaysHidden = ThawDefaults.DefaultValue.searchIncludeAlwaysHidden {
        didSet {
            guard oldValue != searchIncludeAlwaysHidden else { return }
            ThawDefaults.set(searchIncludeAlwaysHidden, forKey: .searchIncludeAlwaysHidden)
        }
    }

    /// A Boolean value that indicates whether the mouse pointer is moved to a
    /// menu bar item that was opened from the search panel.
    ///
    /// Only the search panel warps the pointer. Opening an item from the Thaw
    /// Bar means the pointer is already there, so moving it would only take it
    /// somewhere the user did not put it.
    var moveCursorToRevealedItem = ThawDefaults.DefaultValue.moveCursorToRevealedItem {
        didSet {
            guard oldValue != moveCursorToRevealedItem else { return }
            ThawDefaults.set(moveCursorToRevealedItem, forKey: .moveCursorToRevealedItem)
        }
    }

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
        ThawDefaults.ifPresent(key: .enableAlwaysHiddenSection, assign: &enableAlwaysHiddenSection)
        ThawDefaults.ifPresent(key: .useOptionClickToShowAlwaysHiddenSection, assign: &useOptionClickToShowAlwaysHiddenSection)
        ThawDefaults.ifPresent(key: .useDoubleClickToShowAlwaysHiddenSection, assign: &useDoubleClickToShowAlwaysHiddenSection)
        ThawDefaults.ifPresent(key: .showAllSectionsOnUserDrag, assign: &showAllSectionsOnUserDrag)
        ThawDefaults.ifPresent(key: .hideApplicationMenus, assign: &hideApplicationMenus)
        ThawDefaults.ifPresent(key: .enableSecondaryContextMenu, assign: &enableSecondaryContextMenu)
        ThawDefaults.ifPresent(key: .enableSecondaryContextMenuQuit, assign: &enableSecondaryContextMenuQuit)
        ThawDefaults.ifPresent(key: .showOnHoverDelay, assign: &showOnHoverDelay)
        ThawDefaults.ifPresent(key: .tooltipDelay, assign: &tooltipDelay)
        ThawDefaults.ifPresent(key: .showMenuBarTooltips, assign: &showMenuBarTooltips)
        ThawDefaults.ifPresent(key: .iconRefreshInterval, assign: &iconRefreshInterval)
        ThawDefaults.ifPresent(key: .enableDiagnosticLogging, assign: &enableDiagnosticLogging)
        ThawDefaults.ifPresent(key: .enableMenuBarItemOverflow, assign: &enableMenuBarItemOverflow)
        ThawDefaults.ifPresent(key: .automaticArrangementEnabled, assign: &automaticArrangementEnabled)
        ThawDefaults.ifPresent(key: .useThawBarOnNotchOverflow, assign: &useThawBarOnNotchOverflow)
        ThawDefaults.ifPresent(key: .useAXClickDelivery, assign: &useAXClickDelivery)
        ThawDefaults.ifPresent(key: .searchIncludeVisible, assign: &searchIncludeVisible)
        ThawDefaults.ifPresent(key: .searchIncludeHidden, assign: &searchIncludeHidden)
        ThawDefaults.ifPresent(key: .searchIncludeAlwaysHidden, assign: &searchIncludeAlwaysHidden)
        ThawDefaults.ifPresent(key: .moveCursorToRevealedItem, assign: &moveCursorToRevealedItem)

        ThawDefaults.ifPresent(key: .sectionDividerStyle) { rawValue in
            if let style = SectionDividerStyle(rawValue: rawValue) {
                sectionDividerStyle = style
            }
        }

        ThawDefaults.ifPresent(key: .searchSectionOrder) { (rawValues: [String]) in
            searchSectionOrder = Self.sanitizedSearchSectionOrder(from: rawValues)
        }
    }

    /// Returns a search-section order that contains each `MenuBarSection.Name`
    /// case exactly once, using the supplied raw values as the preferred order
    /// and filling any missing cases at the end. Returns the default order if
    /// the input is unusable.
    static func sanitizedSearchSectionOrder(from rawValues: [String]) -> [MenuBarSection.Name] {
        let preferred = Array(
            rawValues.compactMap(MenuBarSection.Name.init(rawValue:)).uniqued()
        )
        return preferred + MenuBarSection.Name.allCases.filter { !preferred.contains($0) }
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
        // Handle boolean values
        if let boolValue = change.boolValue {
            switch change.key {
            case "enableAlwaysHiddenSection":
                enableAlwaysHiddenSection = boolValue
            case "useOptionClickToShowAlwaysHiddenSection":
                useOptionClickToShowAlwaysHiddenSection = boolValue
            case "useDoubleClickToShowAlwaysHiddenSection":
                useDoubleClickToShowAlwaysHiddenSection = boolValue
            case "showAllSectionsOnUserDrag":
                showAllSectionsOnUserDrag = boolValue
            case "hideApplicationMenus":
                hideApplicationMenus = boolValue
            case "enableSecondaryContextMenu":
                enableSecondaryContextMenu = boolValue
            case "enableSecondaryContextMenuQuit":
                enableSecondaryContextMenuQuit = boolValue
            case "showMenuBarTooltips":
                showMenuBarTooltips = boolValue
            case "enableDiagnosticLogging":
                enableDiagnosticLogging = boolValue
            case "enableMenuBarItemOverflow":
                enableMenuBarItemOverflow = boolValue
            case "automaticArrangementEnabled":
                automaticArrangementEnabled = boolValue
            case "useThawBarOnNotchOverflow":
                useThawBarOnNotchOverflow = boolValue
            case "useAXClickDelivery":
                useAXClickDelivery = boolValue
            case "searchIncludeVisible":
                searchIncludeVisible = boolValue
            case "searchIncludeHidden":
                searchIncludeHidden = boolValue
            case "searchIncludeAlwaysHidden":
                searchIncludeAlwaysHidden = boolValue
            case "moveCursorToRevealedItem":
                moveCursorToRevealedItem = boolValue
            default:
                // Key not handled by AdvancedSettings
                break
            }
        }

        // Handle double values
        if let doubleValue = change.doubleValue {
            switch change.key {
            case "showOnHoverDelay":
                showOnHoverDelay = doubleValue
            case "tooltipDelay":
                tooltipDelay = doubleValue
            case "iconRefreshInterval":
                iconRefreshInterval = doubleValue
            default:
                // Key not handled by AdvancedSettings
                break
            }
        }
    }
}

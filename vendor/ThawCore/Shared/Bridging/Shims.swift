//
//  Shims.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics

// MARK: - Bridged Types

typealias ThawCGSConnectionID = Int32
typealias ThawCGSSpaceID = Int

nonisolated enum CGSSpaceType: UInt32 {
    case user = 0
    case system = 2
    case fullscreen = 4
}

nonisolated struct CGSSpaceMask: OptionSet {
    let rawValue: UInt32

    static let includesCurrent = CGSSpaceMask(rawValue: 1 << 0)
    static let includesOthers = CGSSpaceMask(rawValue: 1 << 1)
    static let includesUser = CGSSpaceMask(rawValue: 1 << 2)

    static let visible = CGSSpaceMask(rawValue: 1 << 16)

    static let currentSpaceMask: CGSSpaceMask = [.includesUser, .includesCurrent]
    static let otherSpacesMask: CGSSpaceMask = [.includesOthers, .includesCurrent]
    static let allSpacesMask: CGSSpaceMask = [.includesUser, .includesOthers, .includesCurrent]
    static let allVisibleSpacesMask: CGSSpaceMask = [.visible, .allSpacesMask]
}

// MARK: - CGSConnection

@_silgen_name("CGSMainConnectionID")
nonisolated func cgsMainConnectionID() -> ThawCGSConnectionID

@_silgen_name("CGSDefaultConnectionForThread")
nonisolated func cgsDefaultConnectionForThread() -> ThawCGSConnectionID

@_silgen_name("CGSCopyConnectionProperty")
nonisolated func cgsCopyConnectionProperty(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ key: CFString,
    _ outValue: inout Unmanaged<CFTypeRef>?
) -> CGError

@_silgen_name("CGSSetConnectionProperty")
nonisolated func cgsSetConnectionProperty(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ key: CFString,
    _ value: CFTypeRef
) -> CGError

// MARK: - CGSDisplay

@_silgen_name("CGSCopyActiveMenuBarDisplayIdentifier")
nonisolated func cgsCopyActiveMenuBarDisplayIdentifier(_ cid: ThawCGSConnectionID) -> Unmanaged<CFString>?

// MARK: - CGSEvent

@_silgen_name("CGSEventIsAppUnresponsive")
nonisolated func cgsEventIsAppUnresponsive(
    _ cid: ThawCGSConnectionID,
    _ psn: inout ProcessSerialNumber
) -> Bool

@_silgen_name("CGSEventSetAppIsUnresponsiveNotificationTimeout")
nonisolated func cgsEventSetAppIsUnresponsiveNotificationTimeout(
    _ cid: ThawCGSConnectionID,
    _ timeout: Double
) -> CGError

// MARK: - CGSSpace

@_silgen_name("CGSGetActiveSpace")
nonisolated func cgsGetActiveSpace(_ cid: ThawCGSConnectionID) -> ThawCGSSpaceID

@_silgen_name("CGSCopySpacesForWindows")
nonisolated func cgsCopySpacesForWindows(
    _ cid: ThawCGSConnectionID,
    _ mask: CGSSpaceMask,
    _ windowIDs: CFArray
) -> Unmanaged<CFArray>?

@_silgen_name("CGSManagedDisplayGetCurrentSpace")
nonisolated func cgsManagedDisplayGetCurrentSpace(
    _ cid: ThawCGSConnectionID,
    _ displayUUID: CFString
) -> ThawCGSSpaceID

@_silgen_name("CGSSpaceGetType")
nonisolated func cgsSpaceGetType(
    _ cid: ThawCGSConnectionID,
    _ sid: ThawCGSSpaceID
) -> CGSSpaceType

// MARK: - CGSWindow

@_silgen_name("CGSGetWindowCount")
nonisolated func cgsGetWindowCount(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetOnScreenWindowCount")
nonisolated func cgsGetOnScreenWindowCount(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetWindowList")
nonisolated func cgsGetWindowList(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetOnScreenWindowList")
nonisolated func cgsGetOnScreenWindowList(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetProcessMenuBarWindowList")
nonisolated func cgsGetProcessMenuBarWindowList(
    _ cid: ThawCGSConnectionID,
    _ targetCID: ThawCGSConnectionID,
    _ count: Int32,
    _ list: UnsafeMutablePointer<CGWindowID>,
    _ outCount: inout Int32
) -> CGError

@_silgen_name("CGSGetScreenRectForWindow")
nonisolated func cgsGetScreenRectForWindow(
    _ cid: ThawCGSConnectionID,
    _ wid: CGWindowID,
    _ outRect: inout CGRect
) -> CGError

@_silgen_name("CGSGetWindowLevel")
nonisolated func cgsGetWindowLevel(
    _ cid: ThawCGSConnectionID,
    _ wid: CGWindowID,
    _ outLevel: inout CGWindowLevel
) -> CGError

// MARK: - ProcessSerialNumber

@_silgen_name("GetProcessForPID")
nonisolated func getProcessForPID(
    _ pid: pid_t,
    _ psn: inout ProcessSerialNumber
) -> OSStatus

// MARK: - SkyLight (Private)

/// Returns a safe error message from dlerror(), handling NULL returns.
private nonisolated func dlerrorMessage() -> String {
    guard let errorPtr = dlerror() else {
        return "unknown dynamic loader error"
    }
    return String(cString: errorPtr)
}

/// Dynamic loader for SkyLight private APIs.
/// Uses dlsym to avoid link-time dependencies on private symbols.
nonisolated enum SkyLightAPI {
    private static nonisolated let diagLog = DiagLog(category: "SkyLightAPI")

    private static nonisolated(unsafe) let handle: UnsafeMutableRawPointer? = {
        let handle = dlopen(SharedConstants.skyLightFrameworkPath, RTLD_NOW)
        if handle == nil {
            diagLog.error("Failed to open SkyLight framework: \(dlerrorMessage())")
        } else {
            diagLog.debug("Successfully opened SkyLight framework")
        }
        return handle
    }()

    /// Type alias for SLWindowListCreateImageFromArray function
    typealias SLWindowListCreateImageFromArrayFn = @convention(c) (
        CGRect,
        CFArray,
        CGWindowImageOption
    ) -> Unmanaged<CGImage>?

    /// Cached function pointer
    static let createImageFromArray: SLWindowListCreateImageFromArrayFn? = {
        guard let handle else {
            diagLog.error("Cannot load SLWindowListCreateImageFromArray: SkyLight framework handle is nil")
            return nil
        }
        guard let sym = dlsym(handle, "SLWindowListCreateImageFromArray") else {
            diagLog.error("Failed to load SLWindowListCreateImageFromArray symbol: \(dlerrorMessage())")
            return nil
        }
        diagLog.debug("Successfully loaded SLWindowListCreateImageFromArray symbol")
        return unsafeBitCast(sym, to: SLWindowListCreateImageFromArrayFn.self)
    }()
}

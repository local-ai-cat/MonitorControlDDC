//  Private-symbol shim for the vendored MonitorControl DDC engine.
//
//  MonitorControl's Arm64DDC.swift / IntelDDC.swift normally see these private
//  IOKit / CoreDisplay / SkyLight symbols through the app's Bridging-Header.h.
//  Inside this SPM module there is no bridging header, so we declare the exact
//  subset they reference here — matching the proven approach from our former
//  hand-port (IOAVService*/CGS* via @_silgen_name, CoreDisplay via dlopen).
//
//  The `@_exported import`s below also make the full IOKit / CoreGraphics / os
//  umbrellas visible module-wide, so the vendored files (which only `import
//  IOKit.i2c`) still resolve IOGraphics symbols like kDisplayVendorID,
//  IODisplayCreateInfoDictionary and IOFRAMEBUFFER_CONFORMSTO without edits.

#if os(macOS)
@_exported import Foundation
@_exported import IOKit
@_exported import IOKit.i2c
@_exported import CoreGraphics
@_exported import os

typealias IOAVService = CFTypeRef

@_silgen_name("IOAVServiceCreateWithService")
func IOAVServiceCreateWithService(
    _ allocator: CFAllocator?,
    _ service: io_service_t
) -> Unmanaged<IOAVService>?

@_silgen_name("IOAVServiceReadI2C")
func IOAVServiceReadI2C(
    _ service: IOAVService!,
    _ chipAddress: UInt32,
    _ offset: UInt32,
    _ outputBuffer: UnsafeMutableRawPointer?,
    _ outputBufferSize: UInt32
) -> IOReturn

@_silgen_name("IOAVServiceWriteI2C")
func IOAVServiceWriteI2C(
    _ service: IOAVService!,
    _ chipAddress: UInt32,
    _ dataAddress: UInt32,
    _ inputBuffer: UnsafeMutableRawPointer?,
    _ inputBufferSize: UInt32
) -> IOReturn

@_silgen_name("CGSServiceForDisplayNumber")
func CGSServiceForDisplayNumber(
    _ display: CGDirectDisplayID,
    _ service: UnsafeMutablePointer<io_service_t>
)

// Resolve CoreDisplay's info-dictionary function at runtime rather than linking
// it (graceful nil-degradation if the symbol ever moves, vs a load-time crash).
// On macOS 15+ CoreDisplay lives in /System/Library/Frameworks; older systems
// kept it under PrivateFrameworks — try both. (Our former hand-port dlopen'd only
// the private path, which no longer exists on macOS 15, silently killing display
// scoring — the root cause behind the score-0 matching fallback we used to need.)
private let coreDisplayInfoFunction: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?)? = {
    let paths = [
        "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay",
        "/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay"
    ]
    for path in paths {
        guard let handle = dlopen(path, RTLD_LAZY),
              let symbol = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary") else {
            continue
        }
        return unsafeBitCast(symbol, to: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?).self)
    }
    return nil
}()

func CoreDisplay_DisplayCreateInfoDictionary(_ displayID: CGDirectDisplayID) -> Unmanaged<CFDictionary>? {
    coreDisplayInfoFunction?(displayID)
}
#endif

#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Resolve a friendly privacy alias ("camera", "microphone", "photos", "location", ...) or
/// raw `kTCCService*` identifier. Returns nil for unknown/invalid names.
NSString * _Nullable vp_tcc_canonical_service(NSString *service);

/// Grant, deny, or set limited privacy authorization for `bundleID` and `service`.
/// When `dbPath` is nil, uses the live guest path `/var/mobile/Library/TCC/TCC.db` and
/// tries `TCC.framework` / `CoreLocation` before SQLite fallback. When `dbPath` is non-nil
/// (unit tests), operates directly on the given SQLite database file.
NSDictionary *vp_tcc_grant_at_path(
    NSString *bundleID,
    NSString *service,
    NSString *status,
    NSString * _Nullable dbPath);

/// Reset privacy authorization for `bundleID` (all services when `service` is nil).
NSDictionary *vp_tcc_reset_at_path(
    NSString *bundleID,
    NSString * _Nullable service,
    NSString * _Nullable dbPath);

/// List TCC authorization rows from `dbPath` (or the live guest `TCC.db` when nil),
/// optionally filtered by `bundleID` and/or `service`.
NSDictionary *vp_tcc_list_at_path(
    NSString * _Nullable bundleID,
    NSString * _Nullable service,
    NSString * _Nullable dbPath);

NSDictionary *vp_tcc_grant(NSString *bundleID, NSString *service, NSString *status);
NSDictionary *vp_tcc_reset(NSString *bundleID, NSString * _Nullable service);
NSDictionary *vp_tcc_list(NSString * _Nullable bundleID, NSString * _Nullable service);

NS_ASSUME_NONNULL_END

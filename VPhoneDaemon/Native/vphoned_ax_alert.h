#pragma once
#import "vphoned_ax_element.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    pid_t pid;
    const char *bundleID;
} VPAxAlertCandidate;

/// Inspect or act on a visible system alert across `candidates` using injected AX functions.
/// `action` is one of "inspect", "tap", "accept", or "dismiss".
/// `foregroundPID` distinguishes an overlay over an app from SpringBoard's own Home Screen.
NSDictionary *vp_ax_system_alert_run(
    VPAxElementFunctions functions,
    const VPAxAlertCandidate *candidates,
    size_t candidateCount,
    pid_t foregroundPID,
    NSString *action,
    NSString * _Nullable button);

/// Returns YES when `pid` currently presents a visible system alert overlay.
BOOL vp_ax_has_active_alert_for_functions(
    VPAxElementFunctions functions,
    pid_t pid,
    NSString *bundleID,
    pid_t foregroundPID);

/// Live guest entry point: inspect or tap/accept/dismiss a visible SpringBoard /
/// UserNotificationCenter system alert.
NSDictionary *vp_ax_system_alert(int foregroundPID, NSString *action, NSString * _Nullable button);

NS_ASSUME_NONNULL_END

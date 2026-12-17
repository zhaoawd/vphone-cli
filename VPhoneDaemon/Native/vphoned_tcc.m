#import "vphoned_tcc.h"
#import <dlfcn.h>
#import <time.h>

// Minimal sqlite3 ABI loaded dynamically via libsqlite3.dylib so VphonedNative links cleanly
// across iOS, tvOS, and macOS host unit tests without extra linker flags.
typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;

enum {
    VP_SQLITE_OK = 0,
    VP_SQLITE_ROW = 100,
    VP_SQLITE_DONE = 101,
    VP_SQLITE_OPEN_READONLY = 0x00000001,
    VP_SQLITE_OPEN_READWRITE = 0x00000002,
};

#define VP_SQLITE_TRANSIENT ((void (*)(void *))-1)

typedef struct {
    int (*open_v2)(const char *, sqlite3 **, int, const char *);
    int (*close_v2)(sqlite3 *);
    int (*busy_timeout)(sqlite3 *, int);
    int (*prepare_v2)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    int (*bind_text)(sqlite3_stmt *, int, const char *, int, void (*)(void *));
    int (*bind_int)(sqlite3_stmt *, int, int);
    int (*bind_int64)(sqlite3_stmt *, int, int64_t);
    int (*step)(sqlite3_stmt *);
    int (*finalize)(sqlite3_stmt *);
    const unsigned char *(*column_text)(sqlite3_stmt *, int);
    int (*column_int)(sqlite3_stmt *, int);
    int64_t (*column_int64)(sqlite3_stmt *, int);
    int (*column_type)(sqlite3_stmt *, int);
    int (*changes)(sqlite3 *);
    const char *(*errmsg)(sqlite3 *);
} VPSqliteAPI;

static BOOL loadSqlite(VPSqliteAPI *api) {
    static VPSqliteAPI cached;
    static BOOL loaded = NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("/usr/lib/libsqlite3.dylib", RTLD_NOW);
        if (!lib) return;
        cached.open_v2 = dlsym(lib, "sqlite3_open_v2");
        cached.close_v2 = dlsym(lib, "sqlite3_close_v2");
        cached.busy_timeout = dlsym(lib, "sqlite3_busy_timeout");
        cached.prepare_v2 = dlsym(lib, "sqlite3_prepare_v2");
        cached.bind_text = dlsym(lib, "sqlite3_bind_text");
        cached.bind_int = dlsym(lib, "sqlite3_bind_int");
        cached.bind_int64 = dlsym(lib, "sqlite3_bind_int64");
        cached.step = dlsym(lib, "sqlite3_step");
        cached.finalize = dlsym(lib, "sqlite3_finalize");
        cached.column_text = dlsym(lib, "sqlite3_column_text");
        cached.column_int = dlsym(lib, "sqlite3_column_int");
        cached.column_int64 = dlsym(lib, "sqlite3_column_int64");
        cached.column_type = dlsym(lib, "sqlite3_column_type");
        cached.changes = dlsym(lib, "sqlite3_changes");
        cached.errmsg = dlsym(lib, "sqlite3_errmsg");
        loaded = cached.open_v2 && cached.close_v2 && cached.prepare_v2 && cached.bind_text
            && cached.bind_int && cached.bind_int64 && cached.step && cached.finalize
            && cached.column_text && cached.column_int && cached.column_int64
            && cached.changes && cached.errmsg;
    });
    if (loaded) *api = cached;
    return loaded;
}

static NSString *const kDefaultTCCDatabasePath = @"/var/mobile/Library/TCC/TCC.db";

static NSDictionary *tccError(NSString *code, NSString *message) {
    return @{@"error": code, @"message": message};
}

static NSDictionary *tccGrantReport(
    NSString *bundleID,
    NSString *service,
    NSString *tccService,
    NSString *status,
    NSString *backend
) {
    return @{
        @"bundle_id": bundleID,
        @"service": service,
        @"tcc_service": tccService,
        @"status": status,
        @"backend": backend,
    };
}

static NSDictionary *tccResetReport(
    NSString *bundleID,
    NSString *service,
    NSString *tccService,
    NSInteger removed,
    NSString *backend
) {
    NSMutableDictionary *report = [@{
        @"bundle_id": bundleID,
        @"removed": @(removed),
        @"backend": backend,
    } mutableCopy];
    if (service) report[@"service"] = service;
    if (tccService) report[@"tcc_service"] = tccService;
    return report.copy;
}

static NSDictionary *tccListReport(NSArray *entries, NSString *database) {
    return @{
        @"entries": entries,
        @"count": @(entries.count),
        @"database": database,
    };
}

static BOOL isValidBundleID(NSString *bundleID) {
    if (!bundleID.length || bundleID.length > 255) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    return [bundleID rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

NSString * _Nullable vp_tcc_canonical_service(NSString *service) {
    if (!service.length) return nil;
    static NSDictionary<NSString *, NSString *> *aliases;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        aliases = @{
            @"camera": @"kTCCServiceCamera",
            @"microphone": @"kTCCServiceMicrophone",
            @"photos": @"kTCCServicePhotos",
            @"photos_add": @"kTCCServicePhotosAdd",
            @"contacts": @"kTCCServiceAddressBook",
            @"calendar": @"kTCCServiceCalendar",
            @"reminders": @"kTCCServiceReminders",
            @"bluetooth": @"kTCCServiceBluetoothAlways",
            @"local_network": @"kTCCServiceLocalNetwork",
            @"speech": @"kTCCServiceSpeechRecognition",
            @"media_library": @"kTCCServiceMediaLibrary",
            @"motion": @"kTCCServiceMotion",
            @"face_id": @"kTCCServiceFaceID",
            @"pasteboard": @"kTCCServicePasteboard",
            @"user_tracking": @"kTCCServiceUserTracking",
            @"location": @"location",
        };
    });
    NSString *lower = service.lowercaseString;
    if (aliases[lower]) return aliases[lower];
    if ([service hasPrefix:@"kTCCService"] && service.length > @"kTCCService".length && service.length <= 128) {
        NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"];
        if ([service rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound) {
            return service;
        }
    }
    return nil;
}

static NSSet<NSString *> *readAccessColumns(const VPSqliteAPI *sql, sqlite3 *db) {
    NSMutableSet<NSString *> *cols = [NSMutableSet set];
    sqlite3_stmt *stmt = NULL;
    if (sql->prepare_v2(db, "PRAGMA table_info(access)", -1, &stmt, NULL) != VP_SQLITE_OK) return cols;
    while (sql->step(stmt) == VP_SQLITE_ROW) {
        const unsigned char *name = sql->column_text(stmt, 1);
        if (name) [cols addObject:@((const char *)name)];
    }
    sql->finalize(stmt);
    return cols;
}

static NSString *authStatusName(int authValue) {
    switch (authValue) {
        case 0: return @"deny";
        case 2: return @"allow";
        case 3: return @"limited";
        default: return @"unknown";
    }
}

static BOOL tryLocationAuthorization(NSString *bundleID, int clStatus) {
    void *cl = dlopen("/System/Library/Frameworks/CoreLocation.framework/CoreLocation", RTLD_NOW);
    if (!cl) return NO;
    // Private CoreLocation SPI (requires com.apple.locationd.authorizeapplications):
    // void CLSetAuthorizationStatusByTypeForIdentifier(int status, CFStringRef bundleID, int clientType);
    // void CLSetAuthorizationStatusForIdentifier(int status, CFStringRef bundleID);
    void (*setByType)(int, CFStringRef, int) = dlsym(cl, "CLSetAuthorizationStatusByTypeForIdentifier");
    if (setByType) {
        setByType(clStatus, (__bridge CFStringRef)bundleID, 0);
        return YES;
    }
    void (*setLegacy)(int, CFStringRef) = dlsym(cl, "CLSetAuthorizationStatusForIdentifier");
    if (setLegacy) {
        setLegacy(clStatus, (__bridge CFStringRef)bundleID);
        return YES;
    }
    return NO;
}

static BOOL tryTCCFrameworkGrant(NSString *tccService, NSString *bundleID, BOOL granted) {
    void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW);
    if (!tcc) return NO;
    Boolean (*setForBundle)(CFStringRef, CFStringRef, Boolean) = dlsym(tcc, "TCCAccessSetForBundleId");
    if (!setForBundle) return NO;
    return setForBundle((__bridge CFStringRef)tccService, (__bridge CFStringRef)bundleID, granted ? true : false) != 0;
}

static BOOL tryTCCFrameworkReset(NSString * _Nullable tccService, NSString *bundleID) {
    void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW);
    if (!tcc) return NO;
    Boolean (*resetForBundle)(CFStringRef, CFStringRef) = dlsym(tcc, "TCCAccessResetForBundleId");
    if (!resetForBundle) return NO;
    if (tccService) {
        return resetForBundle((__bridge CFStringRef)tccService, (__bridge CFStringRef)bundleID) != 0;
    }
    return resetForBundle(NULL, (__bridge CFStringRef)bundleID) != 0;
}

NSDictionary *vp_tcc_grant_at_path(
    NSString *bundleID,
    NSString *service,
    NSString *status,
    NSString * _Nullable dbPath
) {
    if (!isValidBundleID(bundleID)) {
        return tccError(@"invalid_request", @"bundle_id must be a valid bundle identifier");
    }
    NSString *canonical = vp_tcc_canonical_service(service);
    if (!canonical) {
        return tccError(@"invalid_request", [NSString stringWithFormat:@"Unknown privacy service '%@'", service ?: @""]);
    }
    NSString *normStatus = status.length ? status.lowercaseString : @"allow";
    int authValue = -1;
    if ([normStatus isEqualToString:@"allow"]) authValue = 2;
    else if ([normStatus isEqualToString:@"deny"]) authValue = 0;
    else if ([normStatus isEqualToString:@"limited"]) authValue = 3;
    else return tccError(@"invalid_request", @"status must be allow, deny, or limited");

    if ([canonical isEqualToString:@"location"]) {
        if (dbPath != nil) {
            return tccError(@"unavailable", @"location authorization is managed by locationd, not TCC.db");
        }
        // CoreLocation CLAuthorizationStatus: 3 = Always, 4 = WhenInUse (limited), 2 = Denied.
        int clStatus = authValue == 2 ? 3 : (authValue == 3 ? 4 : 2);
        if (!tryLocationAuthorization(bundleID, clStatus)) {
            return tccError(@"unavailable", @"CoreLocation authorization SPI unavailable on this guest");
        }
        return tccGrantReport(bundleID, service, canonical, normStatus, @"corelocation");
    }

    if (dbPath == nil && (authValue == 0 || authValue == 2)) {
        if (tryTCCFrameworkGrant(canonical, bundleID, authValue == 2)) {
            return tccGrantReport(bundleID, service, canonical, normStatus, @"tcc_framework");
        }
    }

    VPSqliteAPI sql;
    if (!loadSqlite(&sql)) {
        return tccError(@"unavailable", @"libsqlite3.dylib is unavailable");
    }
    NSString *path = dbPath ?: kDefaultTCCDatabasePath;
    sqlite3 *db = NULL;
    if (sql.open_v2(path.fileSystemRepresentation, &db, VP_SQLITE_OPEN_READWRITE, NULL) != VP_SQLITE_OK) {
        NSString *msg = db ? @(sql.errmsg(db)) : @"cannot open TCC database";
        if (db) sql.close_v2(db);
        return tccError(@"unavailable", [NSString stringWithFormat:@"Failed to open TCC database %@: %@", path, msg]);
    }
    if (sql.busy_timeout) sql.busy_timeout(db, 3000);

    NSSet<NSString *> *cols = readAccessColumns(&sql, db);
    if (![cols containsObject:@"service"] || ![cols containsObject:@"client"] || ![cols containsObject:@"client_type"]) {
        sql.close_v2(db);
        return tccError(@"operation_failed", @"TCC access table schema is unrecognized");
    }

    NSMutableArray<NSString *> *names = [@[@"service", @"client", @"client_type"] mutableCopy];
    NSMutableArray<NSString *> *placeholders = [@[@"?", @"?", @"0"] mutableCopy];
    BOOL hasAuthValue = [cols containsObject:@"auth_value"];
    BOOL hasAllowed = [cols containsObject:@"allowed"];
    if (hasAuthValue) {
        [names addObject:@"auth_value"];
        [placeholders addObject:@"?"];
    } else if (hasAllowed) {
        [names addObject:@"allowed"];
        [placeholders addObject:@"?"];
    }
    if ([cols containsObject:@"auth_reason"]) { [names addObject:@"auth_reason"]; [placeholders addObject:@"4"]; }
    if ([cols containsObject:@"auth_version"]) { [names addObject:@"auth_version"]; [placeholders addObject:@"1"]; }
    if ([cols containsObject:@"prompt_count"]) { [names addObject:@"prompt_count"]; [placeholders addObject:@"1"]; }
    if ([cols containsObject:@"indirect_object_identifier_type"]) {
        [names addObject:@"indirect_object_identifier_type"]; [placeholders addObject:@"0"];
    }
    if ([cols containsObject:@"indirect_object_identifier"]) {
        [names addObject:@"indirect_object_identifier"]; [placeholders addObject:@"'UNUSED'"];
    }
    if ([cols containsObject:@"flags"]) { [names addObject:@"flags"]; [placeholders addObject:@"0"]; }
    BOOL hasLastModified = [cols containsObject:@"last_modified"];
    if (hasLastModified) { [names addObject:@"last_modified"]; [placeholders addObject:@"?"]; }

    NSString *query = [NSString stringWithFormat:@"INSERT OR REPLACE INTO access (%@) VALUES (%@)",
                       [names componentsJoinedByString:@", "],
                       [placeholders componentsJoinedByString:@", "]];
    sqlite3_stmt *stmt = NULL;
    if (sql.prepare_v2(db, query.UTF8String, -1, &stmt, NULL) != VP_SQLITE_OK) {
        NSString *msg = @(sql.errmsg(db));
        sql.close_v2(db);
        return tccError(@"operation_failed", [NSString stringWithFormat:@"TCC prepare failed: %@", msg]);
    }

    int idx = 1;
    sql.bind_text(stmt, idx++, canonical.UTF8String, -1, VP_SQLITE_TRANSIENT);
    sql.bind_text(stmt, idx++, bundleID.UTF8String, -1, VP_SQLITE_TRANSIENT);
    if (hasAuthValue) {
        sql.bind_int(stmt, idx++, authValue);
    } else if (hasAllowed) {
        sql.bind_int(stmt, idx++, authValue > 0 ? 1 : 0);
    }
    if (hasLastModified) {
        sql.bind_int64(stmt, idx++, (int64_t)time(NULL));
    }

    int stepRC = sql.step(stmt);
    NSString *errMsg = stepRC == VP_SQLITE_DONE ? nil : @(sql.errmsg(db));
    sql.finalize(stmt);
    sql.close_v2(db);
    if (stepRC != VP_SQLITE_DONE) {
        return tccError(@"operation_failed", [NSString stringWithFormat:@"TCC write failed: %@", errMsg ?: @"unknown"]);
    }
    return tccGrantReport(bundleID, service, canonical, normStatus, @"sqlite");
}

NSDictionary *vp_tcc_reset_at_path(
    NSString *bundleID,
    NSString * _Nullable service,
    NSString * _Nullable dbPath
) {
    if (!isValidBundleID(bundleID)) {
        return tccError(@"invalid_request", @"bundle_id must be a valid bundle identifier");
    }
    NSString *canonical = nil;
    if (service.length) {
        canonical = vp_tcc_canonical_service(service);
        if (!canonical) {
            return tccError(@"invalid_request", [NSString stringWithFormat:@"Unknown privacy service '%@'", service]);
        }
    }

    if ([canonical isEqualToString:@"location"]) {
        if (dbPath != nil) {
            return tccError(@"unavailable", @"location authorization is managed by locationd, not TCC.db");
        }
        // CoreLocation CLAuthorizationStatusNotDetermined = 0
        if (!tryLocationAuthorization(bundleID, 0)) {
            return tccError(@"unavailable", @"CoreLocation authorization SPI unavailable on this guest");
        }
        return tccResetReport(bundleID, service, canonical, 1, @"corelocation");
    }

    if (dbPath == nil && tryTCCFrameworkReset(canonical, bundleID)) {
        return tccResetReport(bundleID, service, canonical, 1, @"tcc_framework");
    }

    VPSqliteAPI sql;
    if (!loadSqlite(&sql)) {
        return tccError(@"unavailable", @"libsqlite3.dylib is unavailable");
    }
    NSString *path = dbPath ?: kDefaultTCCDatabasePath;
    sqlite3 *db = NULL;
    if (sql.open_v2(path.fileSystemRepresentation, &db, VP_SQLITE_OPEN_READWRITE, NULL) != VP_SQLITE_OK) {
        NSString *msg = db ? @(sql.errmsg(db)) : @"cannot open TCC database";
        if (db) sql.close_v2(db);
        return tccError(@"unavailable", [NSString stringWithFormat:@"Failed to open TCC database %@: %@", path, msg]);
    }
    if (sql.busy_timeout) sql.busy_timeout(db, 3000);

    const char *query = canonical
        ? "DELETE FROM access WHERE client = ? AND service = ?"
        : "DELETE FROM access WHERE client = ?";
    sqlite3_stmt *stmt = NULL;
    if (sql.prepare_v2(db, query, -1, &stmt, NULL) != VP_SQLITE_OK) {
        NSString *msg = @(sql.errmsg(db));
        sql.close_v2(db);
        return tccError(@"operation_failed", [NSString stringWithFormat:@"TCC reset prepare failed: %@", msg]);
    }
    sql.bind_text(stmt, 1, bundleID.UTF8String, -1, VP_SQLITE_TRANSIENT);
    if (canonical) sql.bind_text(stmt, 2, canonical.UTF8String, -1, VP_SQLITE_TRANSIENT);
    int stepRC = sql.step(stmt);
    int removed = sql.changes(db);
    NSString *errMsg = stepRC == VP_SQLITE_DONE ? nil : @(sql.errmsg(db));
    sql.finalize(stmt);
    sql.close_v2(db);
    if (stepRC != VP_SQLITE_DONE) {
        return tccError(@"operation_failed", [NSString stringWithFormat:@"TCC reset failed: %@", errMsg ?: @"unknown"]);
    }
    return tccResetReport(bundleID, service, canonical, removed, @"sqlite");
}

NSDictionary *vp_tcc_list_at_path(
    NSString * _Nullable bundleID,
    NSString * _Nullable service,
    NSString * _Nullable dbPath
) {
    if (bundleID.length && !isValidBundleID(bundleID)) {
        return tccError(@"invalid_request", @"bundle_id must be a valid bundle identifier");
    }
    NSString *canonical = nil;
    if (service.length) {
        canonical = vp_tcc_canonical_service(service);
        if (!canonical) {
            return tccError(@"invalid_request", [NSString stringWithFormat:@"Unknown privacy service '%@'", service]);
        }
        if ([canonical isEqualToString:@"location"]) {
            return tccError(@"invalid_request", @"location entries are managed by locationd and not listed in TCC.db");
        }
    }

    VPSqliteAPI sql;
    if (!loadSqlite(&sql)) {
        return tccError(@"unavailable", @"libsqlite3.dylib is unavailable");
    }
    NSString *path = dbPath ?: kDefaultTCCDatabasePath;
    sqlite3 *db = NULL;
    if (sql.open_v2(path.fileSystemRepresentation, &db, VP_SQLITE_OPEN_READONLY, NULL) != VP_SQLITE_OK) {
        NSString *msg = db ? @(sql.errmsg(db)) : @"cannot open TCC database";
        if (db) sql.close_v2(db);
        return tccError(@"unavailable", [NSString stringWithFormat:@"Failed to open TCC database %@: %@", path, msg]);
    }
    if (sql.busy_timeout) sql.busy_timeout(db, 3000);

    NSSet<NSString *> *cols = readAccessColumns(&sql, db);
    NSString *authCol = [cols containsObject:@"auth_value"] ? @"auth_value"
        : ([cols containsObject:@"allowed"] ? @"allowed" : @"0");
    NSString *reasonCol = [cols containsObject:@"auth_reason"] ? @"auth_reason" : @"0";
    NSString *modCol = [cols containsObject:@"last_modified"] ? @"last_modified" : @"0";

    NSMutableArray<NSString *> *clauses = [NSMutableArray array];
    if (bundleID.length) [clauses addObject:@"client = ?"];
    if (canonical.length) [clauses addObject:@"service = ?"];
    NSString *where = clauses.count ? [@" WHERE " stringByAppendingString:[clauses componentsJoinedByString:@" AND "]] : @"";
    NSString *query = [NSString stringWithFormat:@"SELECT service, client, %@, %@, %@ FROM access%@ ORDER BY client, service",
                       authCol, reasonCol, modCol, where];

    sqlite3_stmt *stmt = NULL;
    if (sql.prepare_v2(db, query.UTF8String, -1, &stmt, NULL) != VP_SQLITE_OK) {
        NSString *msg = @(sql.errmsg(db));
        sql.close_v2(db);
        return tccError(@"operation_failed", [NSString stringWithFormat:@"TCC list prepare failed: %@", msg]);
    }
    int idx = 1;
    if (bundleID.length) sql.bind_text(stmt, idx++, bundleID.UTF8String, -1, VP_SQLITE_TRANSIENT);
    if (canonical.length) sql.bind_text(stmt, idx++, canonical.UTF8String, -1, VP_SQLITE_TRANSIENT);

    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    BOOL usingAllowed = ![cols containsObject:@"auth_value"] && [cols containsObject:@"allowed"];
    while (sql.step(stmt) == VP_SQLITE_ROW) {
        const unsigned char *rawService = sql.column_text(stmt, 0);
        const unsigned char *rawClient = sql.column_text(stmt, 1);
        int rawAuth = sql.column_int(stmt, 2);
        int authValue = usingAllowed ? (rawAuth ? 2 : 0) : rawAuth;
        int authReason = sql.column_int(stmt, 3);
        int64_t lastModified = sql.column_int64(stmt, 4);
        [entries addObject:@{
            @"service": rawService ? @((const char *)rawService) : @"",
            @"bundle_id": rawClient ? @((const char *)rawClient) : @"",
            @"auth_value": @(authValue),
            @"status": authStatusName(authValue),
            @"auth_reason": @(authReason),
            @"last_modified": @(lastModified),
        }];
    }
    sql.finalize(stmt);
    sql.close_v2(db);
    return tccListReport(entries.copy, path);
}

NSDictionary *vp_tcc_grant(NSString *bundleID, NSString *service, NSString *status) {
    return vp_tcc_grant_at_path(bundleID, service, status, nil);
}

NSDictionary *vp_tcc_reset(NSString *bundleID, NSString * _Nullable service) {
    return vp_tcc_reset_at_path(bundleID, service, nil);
}

NSDictionary *vp_tcc_list(NSString * _Nullable bundleID, NSString * _Nullable service) {
    return vp_tcc_list_at_path(bundleID, service, nil);
}

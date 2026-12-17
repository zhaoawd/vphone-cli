#import "../Native/vphoned_tcc.h"
#import <Foundation/Foundation.h>
#include <assert.h>
#include <sqlite3.h>

static void execSQL(sqlite3 *db, const char *sql) {
    char *err = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &err);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "sqlite3_exec failed: %s\n", err ?: "unknown");
        abort();
    }
}

static void testModernTCCSchema(NSString *path) {
    sqlite3 *db = NULL;
    assert(sqlite3_open(path.fileSystemRepresentation, &db) == SQLITE_OK);
    execSQL(db,
        "CREATE TABLE access ("
        "service TEXT NOT NULL, "
        "client TEXT NOT NULL, "
        "client_type INTEGER NOT NULL, "
        "auth_value INTEGER NOT NULL, "
        "auth_reason INTEGER NOT NULL, "
        "auth_version INTEGER NOT NULL, "
        "csreq BLOB, "
        "policy_id INTEGER, "
        "indirect_object_identifier_type INTEGER, "
        "indirect_object_identifier TEXT NOT NULL DEFAULT 'UNUSED', "
        "indirect_object_code_identity BLOB, "
        "flags INTEGER, "
        "last_modified INTEGER NOT NULL DEFAULT 0, "
        "PRIMARY KEY (service, client, client_type, indirect_object_identifier));");
    sqlite3_close(db);

    // Canonical alias resolution.
    assert([vp_tcc_canonical_service(@"camera") isEqual:@"kTCCServiceCamera"]);
    assert([vp_tcc_canonical_service(@"MICROPHONE") isEqual:@"kTCCServiceMicrophone"]);
    assert([vp_tcc_canonical_service(@"photos") isEqual:@"kTCCServicePhotos"]);
    assert([vp_tcc_canonical_service(@"local_network") isEqual:@"kTCCServiceLocalNetwork"]);
    assert([vp_tcc_canonical_service(@"location") isEqual:@"location"]);
    assert([vp_tcc_canonical_service(@"kTCCServiceCalendar") isEqual:@"kTCCServiceCalendar"]);
    assert(vp_tcc_canonical_service(@"bogus") == nil);
    assert(vp_tcc_canonical_service(@"kTCCService;DROP") == nil);

    // Grant allow, deny, limited.
    NSDictionary *r1 = vp_tcc_grant_at_path(@"com.example.App", @"camera", @"allow", path);
    assert(!r1[@"error"] && [r1[@"tcc_service"] isEqual:@"kTCCServiceCamera"] && [r1[@"status"] isEqual:@"allow"]);
    assert([r1[@"backend"] isEqual:@"sqlite"]);

    NSDictionary *r2 = vp_tcc_grant_at_path(@"com.example.App", @"photos", @"limited", path);
    assert(!r2[@"error"] && [r2[@"status"] isEqual:@"limited"]);

    NSDictionary *r3 = vp_tcc_grant_at_path(@"com.example.Other", @"kTCCServiceMicrophone", @"deny", path);
    assert(!r3[@"error"] && [r3[@"status"] isEqual:@"deny"]);

    // List all, list by bundle, list by service.
    NSDictionary *all = vp_tcc_list_at_path(nil, nil, path);
    assert(!all[@"error"] && [all[@"count"] intValue] == 3);

    NSDictionary *byApp = vp_tcc_list_at_path(@"com.example.App", nil, path);
    assert([byApp[@"count"] intValue] == 2);
    NSArray *entries = byApp[@"entries"];
    assert([entries[0][@"service"] isEqual:@"kTCCServiceCamera"] && [entries[0][@"status"] isEqual:@"allow"] && [entries[0][@"auth_value"] intValue] == 2);
    assert([entries[1][@"service"] isEqual:@"kTCCServicePhotos"] && [entries[1][@"status"] isEqual:@"limited"] && [entries[1][@"auth_value"] intValue] == 3);

    NSDictionary *byService = vp_tcc_list_at_path(nil, @"microphone", path);
    assert([byService[@"count"] intValue] == 1 && [byService[@"entries"][0][@"status"] isEqual:@"deny"]);

    // Update existing entry via INSERT OR REPLACE.
    NSDictionary *rUpdate = vp_tcc_grant_at_path(@"com.example.App", @"camera", @"deny", path);
    assert(!rUpdate[@"error"] && [rUpdate[@"status"] isEqual:@"deny"]);
    NSDictionary *afterUpdate = vp_tcc_list_at_path(@"com.example.App", @"camera", path);
    assert([afterUpdate[@"count"] intValue] == 1 && [afterUpdate[@"entries"][0][@"status"] isEqual:@"deny"]);

    // Reset single service, then reset all for bundle.
    NSDictionary *resetOne = vp_tcc_reset_at_path(@"com.example.App", @"camera", path);
    assert(!resetOne[@"error"] && [resetOne[@"removed"] intValue] == 1);
    assert([vp_tcc_list_at_path(@"com.example.App", nil, path)[@"count"] intValue] == 1);

    NSDictionary *resetAll = vp_tcc_reset_at_path(@"com.example.App", nil, path);
    assert(!resetAll[@"error"] && [resetAll[@"removed"] intValue] == 1);
    assert([vp_tcc_list_at_path(@"com.example.App", nil, path)[@"count"] intValue] == 0);
    assert([vp_tcc_list_at_path(nil, nil, path)[@"count"] intValue] == 1);

    // Invalid inputs rejected cleanly.
    assert([vp_tcc_grant_at_path(@"bad bundle!", @"camera", @"allow", path)[@"error"] isEqual:@"invalid_request"]);
    assert([vp_tcc_grant_at_path(@"com.example.App", @"invalid_svc", @"allow", path)[@"error"] isEqual:@"invalid_request"]);
    assert([vp_tcc_grant_at_path(@"com.example.App", @"camera", @"maybe", path)[@"error"] isEqual:@"invalid_request"]);
}

static void testLegacyTCCSchema(NSString *path) {
    sqlite3 *db = NULL;
    assert(sqlite3_open(path.fileSystemRepresentation, &db) == SQLITE_OK);
    execSQL(db,
        "CREATE TABLE access ("
        "service TEXT NOT NULL, "
        "client TEXT NOT NULL, "
        "client_type INTEGER NOT NULL, "
        "allowed INTEGER NOT NULL, "
        "prompt_count INTEGER NOT NULL, "
        "PRIMARY KEY (service, client, client_type));");
    sqlite3_close(db);

    NSDictionary *granted = vp_tcc_grant_at_path(@"com.example.Legacy", @"camera", @"allow", path);
    assert(!granted[@"error"] && [granted[@"backend"] isEqual:@"sqlite"]);
    NSDictionary *listed = vp_tcc_list_at_path(@"com.example.Legacy", nil, path);
    assert([listed[@"count"] intValue] == 1 && [listed[@"entries"][0][@"status"] isEqual:@"allow"]);
}

int main(void) {
    @autoreleasepool {
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
        testModernTCCSchema([dir stringByAppendingPathComponent:@"modern.db"]);
        testLegacyTCCSchema([dir stringByAppendingPathComponent:@"legacy.db"]);
        [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        puts("TCC privacy grant, list, reset, alias and schema adaptation tests passed");
    }
    return 0;
}

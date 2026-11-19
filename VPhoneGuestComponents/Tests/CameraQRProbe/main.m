#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <time.h>
#import <unistd.h>

@interface QRScene : UIResponder <UIWindowSceneDelegate, AVCaptureMetadataOutputObjectsDelegate>
@property(nonatomic, strong) UIWindow *window;
@property(nonatomic, strong) AVCaptureSession *session;
@property(nonatomic, strong) dispatch_queue_t captureQueue;
@property(nonatomic, copy) NSString *deviceID;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *events;
@property(nonatomic, strong) dispatch_source_t heartbeat;
@property(nonatomic, copy) NSString *sessionID;
@property(nonatomic, strong) NSMapTable<AVCaptureOutput *, NSString *> *outputSessions;
@end

@implementation QRScene
- (void)writeJournal {
    NSDictionary *journal = @{
        @"events": self.events, @"pid": @(getpid()), @"running": @(self.session.isRunning),
        @"monotonic_ns": @(clock_gettime_nsec_np(CLOCK_MONOTONIC)), @"session_id": self.sessionID
    };
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *data = [NSJSONSerialization dataWithJSONObject:journal options:0 error:nil];
    [data writeToURL:[docs URLByAppendingPathComponent:@"journal.json"] atomically:YES];
}
- (void)record:(NSString *)state details:(NSDictionary *)details {
    NSMutableDictionary *report = [details mutableCopy];
    report[@"state"] = state;
    report[@"bundle_id"] = NSBundle.mainBundle.bundleIdentifier;
    report[@"pid"] = @(getpid());
    report[@"timestamp"] = @(NSDate.date.timeIntervalSince1970);
    if (self.deviceID) report[@"device_id"] = self.deviceID;
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    [json writeToURL:[docs URLByAppendingPathComponent:@"callback.json"] atomically:YES];
}
- (void)startCapture {
    AVCaptureDevice *device = [AVCaptureDevice deviceWithUniqueID:@"vphone:vcam:0"];
    if (!device) device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    self.deviceID = device.uniqueID;
    if (![self.deviceID isEqualToString:@"vphone:vcam:0"]) {
        [self record:@"unavailable" details:@{@"reason": @"virtual camera missing"}];
        return;
    }
    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
    self.session = [AVCaptureSession new];
    if (!input || ![self.session canAddInput:input]) {
        [self record:@"unavailable" details:@{@"reason": error.localizedDescription ?: @"input unavailable"}];
        return;
    }
    [self.session addInput:input];
    AVCaptureMetadataOutput *output = [AVCaptureMetadataOutput new];
    if (![self.session canAddOutput:output]) {
        [self record:@"unavailable" details:@{@"reason": @"metadata output unavailable"}];
        return;
    }
    [self.session addOutput:output];
    self.sessionID = NSUUID.UUID.UUIDString;
    [self.outputSessions setObject:self.sessionID forKey:output];
    if (![output.availableMetadataObjectTypes containsObject:AVMetadataObjectTypeQRCode]) {
        [self record:@"unavailable" details:@{@"reason": @"QR type unavailable"}];
        return;
    }
    [output setMetadataObjectsDelegate:self queue:self.captureQueue];
    output.metadataObjectTypes = @[AVMetadataObjectTypeQRCode];
    [self.session startRunning];
    [self record:@"ready" details:@{@"running": @(self.session.isRunning)}];
    self.heartbeat = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self.captureQueue);
    dispatch_source_set_timer(self.heartbeat, DISPATCH_TIME_NOW, NSEC_PER_SEC / 4, NSEC_PER_MSEC * 20);
    __weak QRScene *weakSelf = self;
    dispatch_source_set_event_handler(self.heartbeat, ^{ [weakSelf writeJournal]; });
    dispatch_resume(self.heartbeat);
}
- (void)rebuildScanner {
    dispatch_async(self.captureQueue, ^{
        if (!self.session.isRunning) return;
        [self.session stopRunning];
        dispatch_source_cancel(self.heartbeat);
        self.heartbeat = nil;
        self.session = nil;
        [self startCapture];
    });
}
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *controller = [UIViewController new];
    controller.view.backgroundColor = UIColor.systemBackgroundColor;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:@"Rebuild scanner" forState:UIControlStateNormal];
    button.accessibilityIdentifier = @"probe.rebuild";
    [button addTarget:self action:@selector(rebuildScanner) forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [controller.view addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.centerXAnchor constraintEqualToAnchor:controller.view.centerXAnchor],
        [button.centerYAnchor constraintEqualToAnchor:controller.view.centerYAnchor]
    ]];
    self.window.rootViewController = controller;
    [self.window makeKeyAndVisible];
    self.captureQueue = dispatch_queue_create("com.vphone.tests.qr.capture", DISPATCH_QUEUE_SERIAL);
    self.events = [NSMutableArray new];
    self.outputSessions = [NSMapTable weakToStrongObjectsMapTable];
    [self record:@"requesting_camera" details:@{}];
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {
        dispatch_async(self.captureQueue, ^{
            if (granted) [self startCapture];
            else [self record:@"unavailable" details:@{@"reason": @"camera permission denied"}];
        });
    }];
}
- (void)captureOutput:(AVCaptureOutput *)output didOutputMetadataObjects:(NSArray<__kindof AVMetadataObject *> *)objects
       fromConnection:(AVCaptureConnection *)connection {
    NSNumber *received = @(clock_gettime_nsec_np(CLOCK_MONOTONIC));
    for (AVMetadataObject *object in objects) {
        if (![object.type isEqualToString:AVMetadataObjectTypeQRCode] ||
            ![object isKindOfClass:AVMetadataMachineReadableCodeObject.class]) continue;
        NSString *value = ((AVMetadataMachineReadableCodeObject *)object).stringValue;
        if (value) {
            NSDictionary *event = @{@"type":object.type, @"string_value":value, @"monotonic_ns":received,
                                    @"session_id":[self.outputSessions objectForKey:output] ?: @"unknown"};
            [self.events addObject:event];
            [self writeJournal];
            [self record:@"callback" details:event];
        }
    }
}
@end

@interface QRApp : UIResponder <UIApplicationDelegate> @end
@implementation QRApp
- (UISceneConfiguration *)application:(UIApplication *)app configurationForConnectingSceneSession:(UISceneSession *)session
                             options:(UISceneConnectionOptions *)options {
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Scanner" sessionRole:session.role];
    config.delegateClass = QRScene.class;
    return config;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(QRApp.class)); }
}

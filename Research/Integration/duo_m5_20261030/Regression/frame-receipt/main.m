#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <unistd.h>

static FILE *receipts;
static NSUInteger nextFrame;

static void record(const char *event, NSUInteger frame, NSUInteger scene, double first, double last) {
    double before = CACurrentMediaTime();
    double uptime = NSProcessInfo.processInfo.systemUptime;
    double after = CACurrentMediaTime();
    flockfile(receipts);
    fprintf(receipts, "%s\t%lu\t%lu\t%.9f\t%.9f\t%.9f\t%.9f\t%.9f\n",
            event, (unsigned long)frame, (unsigned long)scene, first, last, before, uptime, after);
    fflush(receipts);
    funlockfile(receipts);
}

@interface FrameView : UIView
@end
@implementation FrameView {
    id<MTLCommandQueue> _queue;
    CADisplayLink *_link;
    NSUInteger _scene;
}
+ (Class)layerClass { return CAMetalLayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        static NSUInteger scenes;
        _scene = ++scenes;
        CAMetalLayer *layer = (CAMetalLayer *)self.layer;
        layer.device = MTLCreateSystemDefaultDevice();
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = NO;
        _queue = [layer.device newCommandQueue];
    }
    return self;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_link invalidate];
    _link = nil;
    if (self.window) {
        _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawFrame:)];
        NSNumber *rate = [NSBundle.mainBundle objectForInfoDictionaryKey:@"FrameReceiptFPS"];
        _link.preferredFramesPerSecond = rate.integerValue;
        [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}
- (void)drawFrame:(CADisplayLink *)link {
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    const NSUInteger width = 256, height = 128;
    layer.drawableSize = CGSizeMake(width, height);
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) return;
    id<MTLBuffer> buffer = [layer.device newBufferWithLength:width * height * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> command = [_queue commandBuffer];
    if (!buffer || !command) return;
    NSUInteger frame = ++nextFrame, scene = _scene;
    uint32_t *pixels = buffer.contents;
    const uint32_t guards[] = {0xff00ffff, 0xff00ff00, 0xffff0000, 0xffffff00};
    for (NSUInteger y = 0; y < height; ++y) {
        for (NSUInteger x = 0; x < width; ++x) {
            uint32_t color = 0xff183050;
            if (x >= 8 && x < 248 && y >= 16 && y < 112) {
                NSUInteger row = (y-16)/24, cell = (x-8)/24;
                if (cell == 0) color = guards[row];
                else if (cell == 9) color = 0xffff00ff;
                else {
                    NSUInteger shift = (row % 2 == 0 ? 8 : 0) + 8 - cell;
                    BOOL white = ((frame >> shift) & 1) ^ (row >= 2);
                    color = white ? 0xffeeeeee : 0xff121212;
                }
            }
            pixels[y * width + x] = color;
        }
    }
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    [blit copyFromBuffer:buffer sourceOffset:0 sourceBytesPerRow:width*4 sourceBytesPerImage:width*height*4
              sourceSize:MTLSizeMake(width,height,1) toTexture:drawable.texture destinationSlice:0
        destinationLevel:0 destinationOrigin:MTLOriginMake(0,0,0)];
    [blit endEncoding];
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        record("present", frame, scene, shown.presentedTime, CACurrentMediaTime());
    }];
    [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        record(completed.status == MTLCommandBufferStatusCompleted ? "gpu" : "error",
               frame, scene, completed.GPUStartTime, completed.GPUEndTime);
    }];
    double before = CACurrentMediaTime();
    [command presentDrawable:drawable];
    [command commit];
    record("submit", frame, scene, before, CACurrentMediaTime());
}
@end

@interface FrameScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation FrameScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UIViewController *controller = [UIViewController new];
    controller.view = [[FrameView alloc] initWithFrame:self.window.bounds];
    self.window.rootViewController = controller;
    [self.window makeKeyAndVisible];
}
@end
@interface FrameApp : UIResponder <UIApplicationDelegate>
@end
@implementation FrameApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *file = [docs URLByAppendingPathComponent:[NSString stringWithFormat:@"frames-%d.tsv",getpid()]];
    receipts = fopen(file.fileSystemRepresentation,"w");
    if (!receipts) abort();
    fputs("event\tframe\tscene\tfirst\tlast\tcaBefore\tuptime\tcaAfter\n",receipts);
    record("start",0,0,0,0);
    return YES;
}
@end
int main(int argc,char **argv) {
    @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(FrameApp.class)); }
}

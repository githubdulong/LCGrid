#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <fcntl.h>
#import <unistd.h>
static NSString *SafeString(id v){return [v isKindOfClass:NSString.class]?v:([v isKindOfClass:NSNumber.class]?[v stringValue]:nil);}
static NSString *SafeStringOr(id v,NSString *d){return SafeString(v)?:d;}
static NSInteger IntOr(id v,NSInteger d){return [v isKindOfClass:NSNumber.class]?[v integerValue]:d;}
static NSArray *SafeArray(id v){return [v isKindOfClass:NSArray.class]?v:@[];}
static NSUserDefaults *UD(void){return NSUserDefaults.standardUserDefaults;}
#define LCG_LOG(...) do{}while(0)
@interface NSUserDefaults (LCGridAccess)
+ (NSString *)lcAppGroupPath;
+ (NSUserDefaults *)lcSharedDefaults;
@end

static NSUserDefaults *LCGSharedUD(void){
    if([NSUserDefaults respondsToSelector:@selector(lcSharedDefaults)]){
        NSUserDefaults *d=NSUserDefaults.lcSharedDefaults;
        if(d)return d;
    }
    return NSUserDefaults.standardUserDefaults;
}
static NSString *LCGDocuments(void){
    const char *h=getenv("LC_HOME_PATH");
    if(h){NSString *home=[NSString stringWithUTF8String:h];
        if(home.isAbsolutePath)return [home stringByAppendingPathComponent:@"Documents"];}
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
}
static UIWindow *KeyWindow(void){
    for(UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if([sc isKindOfClass:UIWindowScene.class])
            for(UIWindow *w in ((UIWindowScene*)sc).windows)if(w.isKeyWindow)return w;
    return nil;
}

static NSArray<NSDictionary*> *LCGScanApps(void){
    NSMutableArray *apps=[NSMutableArray array]; NSMutableArray *dirs=[NSMutableArray array];
    NSString *docs=LCGDocuments();
    if(docs)[dirs addObject:[docs stringByAppendingPathComponent:@"Applications"]];
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]?NSUserDefaults.lcAppGroupPath:nil;
    if(group.length)[dirs addObject:[group stringByAppendingPathComponent:@"LiveContainer/Applications"]];
    NSMutableSet *seen=[NSMutableSet set];
    for(NSUInteger di=0;di<dirs.count;di++){ NSString *dir=dirs[di];
        for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]?:@[]){
            if(![name hasSuffix:@".app"])continue;
            NSString *appPath=[dir stringByAppendingPathComponent:name];
            NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Info.plist"]];
            NSDictionary *lcInfo=[NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
            if(!info)continue;
            NSString *bid=SafeString(lcInfo[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"CFBundleIdentifier"]);
            NSString *ver=SafeString(info[@"CFBundleShortVersionString"])?:SafeString(info[@"CFBundleVersion"]);
            NSString *disp=SafeString(info[@"CFBundleDisplayName"])?:SafeString(info[@"CFBundleName"])?:[name stringByDeletingPathExtension];
            NSString *seenKey=[NSString stringWithFormat:@"%lu:%@",(unsigned long)di,name];
            if(!bid||!ver||[seen containsObject:seenKey])continue;
            [seen addObject:seenKey];
            [apps addObject:@{@"bundleId":bid,@"cfBundleId":SafeString(info[@"CFBundleIdentifier"])?:bid,
                @"version":ver,@"name":disp,@"path":appPath,@"folder":name,
                @"hidden":@([info[@"isHidden"] boolValue]||[lcInfo[@"isHidden"] boolValue]),
                @"shared":@(di>0),@"jit":@([lcInfo[@"isJITNeeded"] boolValue]),
                @"locked":@([lcInfo[@"isLocked"] boolValue]),@"bit32":@([lcInfo[@"is32bit"] boolValue]),
                @"container":SafeString(lcInfo[@"LCDataUUID"])?:@""}];
        }
    }
    return apps;
}

static NSArray<NSString*> *LCGAppDirs(void){
    NSMutableArray *dirs=[NSMutableArray array];
    NSString *docs=LCGDocuments();
    if(docs)[dirs addObject:[docs stringByAppendingPathComponent:@"Applications"]];
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]?NSUserDefaults.lcAppGroupPath:nil;
    if(group.length)[dirs addObject:[group stringByAppendingPathComponent:@"LiveContainer/Applications"]];
    return dirs;
}

static NSString *LCGDirSignature(void){
    NSMutableString *sig=[NSMutableString string];
    for(NSString *dir in LCGAppDirs()){
        NSArray *names=[[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]?:@[]
            sortedArrayUsingSelector:@selector(compare:)];
        for(NSString *name in names){
            if(![name hasSuffix:@".app"])continue;
            NSDictionary *at=[NSFileManager.defaultManager
                attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:nil];
            [sig appendFormat:@"%@|%.0f;",name,[at[NSFileModificationDate] timeIntervalSince1970]];
        }
    }
    return sig;
}

static NSDictionary<NSString*,NSString*> *gLCGUpdates=nil;
static NSTimeInterval gLCGUpdatesStamp=0;
static NSTimeInterval gLCGUpdatesCheckedAt=0;
static NSDictionary<NSString*,NSString*> *LCGUpdates(void){
    NSMutableArray *paths=[NSMutableArray array];
    NSString *docs=LCGDocuments();
    if(docs){
        [paths addObject:[docs stringByAppendingPathComponent:@"LCUpdateChecker/config/LCUCShared.plist"]];
        [paths addObject:[docs stringByAppendingPathComponent:@"LCUCShared.plist"]];
    }
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]?NSUserDefaults.lcAppGroupPath:nil;
    if(group.length)[paths addObject:[group stringByAppendingPathComponent:@"LCUCShared.plist"]];
    NSTimeInterval stamp=0;
    for(NSString *path in paths){
        NSDate *m=[NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileModificationDate];
        if(m)stamp=MAX(stamp,m.timeIntervalSince1970);
    }

    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    if(gLCGUpdates&&stamp<=gLCGUpdatesStamp&&now-gLCGUpdatesCheckedAt<2)return gLCGUpdates;
    gLCGUpdatesCheckedAt=now;
    NSMutableDictionary *out=[NSMutableDictionary dictionary];

    NSMutableArray *lists=[NSMutableArray array];
    for(NSString *path in paths){
        NSDictionary *d=[NSDictionary dictionaryWithContentsOfFile:path];
        id v=[d isKindOfClass:NSDictionary.class]?d[@"LCUC.cachedUpdates"]:nil;
        if([v isKindOfClass:NSArray.class])[lists addObject:v];
    }
    id ud=[LCGSharedUD() objectForKey:@"LCUC.cachedUpdates"];
    if([ud isKindOfClass:NSArray.class])[lists addObject:ud];

    NSArray *auth=lists.lastObject;
    for(id e in auth?:@[]){
        if(![e isKindOfClass:NSDictionary.class])continue;
        NSString *bid=SafeString(e[@"bundleId"]);
        if(bid.length)out[bid]=SafeString(e[@"latestVersion"])?:@"";
    }
    gLCGUpdates=[out copy]; gLCGUpdatesStamp=stamp;
    return gLCGUpdates;
}
static NSInteger LCGUpdateBadgeStyle(void){
    id v=[LCGSharedUD() objectForKey:@"LCUC.badgeStyle"];
    return [v isKindOfClass:NSNumber.class]?MAX(0,MIN(1,[v integerValue])):0;
}

static NSString *const kGridColumns=@"LCGrid.columns";

static NSInteger gGridColsCache=0;
static NSString *LCGCachePath(void){
    NSString *docs=LCGDocuments();
    return docs?[docs stringByAppendingPathComponent:@"LCGCache.plist"]:nil;
}
static NSDictionary *gLCGCache=nil;
static NSDictionary *LCGCacheRead(void){
    static dispatch_once_t once;
    dispatch_once(&once,^{
        NSString *p=LCGCachePath();
        NSDictionary *c=p?[NSDictionary dictionaryWithContentsOfFile:p]:nil;
        gLCGCache=[c isKindOfClass:NSDictionary.class]?c:@{};
    });
    return gLCGCache;
}
static void LCGCacheWrite(NSInteger cols,NSArray *apps){
    NSString *p=LCGCachePath(); if(!p)return;
    NSMutableDictionary *d=[NSMutableDictionary dictionary];
    d[@"cols"]=@(cols);
    if(apps){
        NSMutableArray *slim=[NSMutableArray array];
        for(NSDictionary *a in apps){
            NSMutableDictionary *s=[NSMutableDictionary dictionary];
            for(NSString *k in @[@"name",@"version",@"bundleId",@"cfBundleId",@"path",@"folder",@"container",@"hidden",@"shared",@"jit",@"locked",@"bit32"])
                if(a[k])s[k]=a[k];
            [slim addObject:s];
        }
        d[@"apps"]=slim;
    }else if(LCGCacheRead()[@"apps"])d[@"apps"]=LCGCacheRead()[@"apps"];
    gLCGCache=[d copy];
    static dispatch_queue_t wq; static dispatch_once_t once;
    dispatch_once(&once,^{wq=dispatch_queue_create("lcgrid.cache",DISPATCH_QUEUE_SERIAL);});
    dispatch_async(wq,^{ [d writeToFile:p atomically:YES]; });
}
static NSInteger LCGColumns(void){
    if(gGridColsCache>=1&&gGridColsCache<=6)return gGridColsCache;
    NSInteger v=IntOr(LCGCacheRead()[@"cols"],0);
    if(v<1||v>6)v=IntOr([UD() objectForKey:kGridColumns],0);
    if(v<1||v>6)v=2;
    gGridColsCache=MAX(1,MIN(6,v));
    return gGridColsCache;
}
static void LCGSetColumns(NSInteger n){
    n=MAX(1,MIN(6,n)); gGridColsCache=n;
    [UD() setInteger:n forKey:kGridColumns];
    LCGCacheWrite(n,nil);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[UD() synchronize];});
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCGChanged" object:nil];
}

@interface LCGSettingsView : UIView
@property(nonatomic,copy) void(^onWallpaper)(void);
@property(nonatomic,copy) void(^onRemoveWallpaper)(void);
@property(nonatomic,copy) void(^onRestore)(void);
@property(nonatomic,strong) UIView *catcher;
@property(nonatomic,strong) UIView *card;
@property(nonatomic,strong) UIVisualEffectView *blur;
@property(nonatomic) CGRect anchorRect;
@property(nonatomic) CGFloat cardHeight;
@property(nonatomic) BOOL dismissing;
@property(nonatomic) BOOL presenting;
- (void)build:(BOOL)hasRemove;
- (void)showInWindow:(UIWindow*)win;
- (void)dismissWithCompletion:(void(^)(void))cb;
@end
static __weak LCGSettingsView *gLCGSettingsView;
@implementation LCGSettingsView
+ (UIColor*)lcgTint{
    return [UIColor colorWithDynamicProvider:^UIColor*(UITraitCollection *t){
        return t.userInterfaceStyle==UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:0 alpha:0.22]
            : [UIColor colorWithWhite:1 alpha:0.52];
    }];
}
- (UIButton*)pill:(NSString*)title action:(SEL)act{
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    b.layer.cornerRadius=12; b.clipsToBounds=YES;
    b.titleLabel.font=[UIFont systemFontOfSize:15];
    [b setTitle:title forState:UIControlStateNormal];
    b.backgroundColor=[UIColor secondarySystemFillColor];
    [b setTitleColor:UIColor.labelColor forState:UIControlStateNormal];
    [b addTarget:self action:act forControlEvents:UIControlEventTouchUpInside];
    return b;
}
- (void)build:(BOOL)hasRemove{
    self.backgroundColor=UIColor.clearColor; self.opaque=NO;
    self.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _catcher=[[UIView alloc] initWithFrame:self.bounds];
    _catcher.backgroundColor=UIColor.clearColor; _catcher.opaque=NO;
    _catcher.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [_catcher addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissTap)]];
    [self addSubview:_catcher];
    _card=[UIView new];
    _card.backgroundColor=UIColor.clearColor; _card.opaque=NO;
    _card.layer.shadowColor=UIColor.blackColor.CGColor;
    _card.layer.shadowOpacity=0.28; _card.layer.shadowRadius=20;
    _card.layer.shadowOffset=CGSizeMake(0,8);
    [self addSubview:_card];
    UIVisualEffectView *blur=[[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
    _blur=blur;
    blur.opaque=NO;
    blur.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [_card addSubview:blur];
    UIView *tint=[UIView new];
    tint.opaque=NO; tint.userInteractionEnabled=NO;
    tint.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    tint.backgroundColor=[LCGSettingsView lcgTint];
    [blur.contentView addSubview:tint];
    UIView *content=blur.contentView;
    CGFloat W=240,pad=16,gap=10;
    UILabel *t=[[UILabel alloc] initWithFrame:CGRectMake(pad,28,W-pad*2,24)];
    t.text=@"LCGrid 设置"; t.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    t.textColor=UIColor.labelColor; [content addSubview:t];
    UILabel *sub=[[UILabel alloc] initWithFrame:CGRectMake(pad,52,W-pad*2,18)];
    sub.text=@"App 列数"; sub.font=[UIFont systemFontOfSize:12];
    sub.textColor=UIColor.secondaryLabelColor; [content addSubview:sub];
    UISegmentedControl *seg=[[UISegmentedControl alloc] initWithItems:@[@"1",@"2",@"3",@"4",@"5",@"6"]];
    seg.frame=CGRectMake(pad,76,W-pad*2,38);
    seg.selectedSegmentIndex=LCGColumns()-1;
    [seg setTitleTextAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:15]} forState:UIControlStateNormal];
    [seg setTitleTextAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold]} forState:UIControlStateSelected];
    [seg addTarget:self action:@selector(pickColumn:) forControlEvents:UIControlEventValueChanged];
    [content addSubview:seg];
    CGFloat y=76+38+14;
    CGFloat hw=(W-pad*2-gap)/2;
    UIButton *wall=[self pill:@"更换壁纸" action:@selector(pickWallpaper)];
    wall.frame=CGRectMake(pad,y,hw,38); [content addSubview:wall];
    UIButton *restore=[self pill:@"恢复排序" action:@selector(pickRestore)];
    restore.frame=CGRectMake(pad+hw+gap,y,hw,38); [content addSubview:restore];
    y+=38;
    if(hasRemove){
        y+=gap;
        UIButton *rm=[self pill:@"移除壁纸" action:@selector(pickRemove)];
        [rm setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
        rm.frame=CGRectMake(pad,y,W-pad*2,38); [content addSubview:rm];
        y+=38;
    }
    _cardHeight=y+pad;
    _card.frame=CGRectMake(0,0,W,_cardHeight);
    blur.frame=_card.bounds;
    tint.frame=blur.bounds;
}
- (void)positionCard{
    if(!_card||_cardHeight<1||CGRectIsEmpty(_anchorRect))return;
    CGFloat W=240,H=_cardHeight;
    CGFloat winW=self.bounds.size.width,winH=self.bounds.size.height;
    CGFloat ax=CGRectGetMidX(_anchorRect),ay=CGRectGetMaxY(_anchorRect);
    CGFloat x=MAX(12,MIN(ax-W/2,MAX(12,winW-W-12)));
    CGFloat y=MAX(2,MIN(ay+2,MAX(2,winH-H-24)));
    CGFloat arrowX=MAX(30,MIN(ax-x,W-30));
    _card.layer.anchorPoint=CGPointMake(arrowX/W,0);
    _card.frame=CGRectMake(x,y,W,H);
    UIBezierPath *shape=[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0,10,W,H-10) cornerRadius:24];
    [shape moveToPoint:CGPointMake(arrowX-11,13)];
    [shape addLineToPoint:CGPointMake(arrowX,0)];
    [shape addLineToPoint:CGPointMake(arrowX+11,13)];
    [shape closePath];
    CAShapeLayer *mask=[CAShapeLayer layer];
    mask.frame=_blur.bounds;
    mask.path=shape.CGPath;
    _blur.layer.mask=mask;
    _card.layer.shadowPath=shape.CGPath;
}
- (void)layoutSubviews{
    [super layoutSubviews];
    _catcher.frame=self.bounds;
    if(!_presenting&&!_dismissing)[self positionCard];
}
- (void)showInWindow:(UIWindow*)win{
    self.frame=win.bounds;
    [win addSubview:self];
    [self positionCard];
    _presenting=YES;
    _card.alpha=0;
    _card.transform=CGAffineTransformMakeScale(0.82,0.82);
    __weak typeof(self) ws=self;
    [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.6
        options:UIViewAnimationOptionAllowUserInteraction|UIViewAnimationOptionCurveEaseOut
        animations:^{ ws.card.alpha=1; ws.card.transform=CGAffineTransformIdentity; }
        completion:^(BOOL done){ ws.presenting=NO; }];
}
- (void)dismissWithCompletion:(void(^)(void))cb{
    if(_dismissing)return;
    _dismissing=YES;
    __weak typeof(self) ws=self;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseIn|UIViewAnimationOptionBeginFromCurrentState
        animations:^{ ws.card.alpha=0; ws.card.transform=CGAffineTransformMakeScale(0.9,0.9); }
        completion:^(BOOL done){
            if(gLCGSettingsView==ws)gLCGSettingsView=nil;
            [ws removeFromSuperview];
            if(cb)cb();
        }];
}
- (void)dismissTap{ [self dismissWithCompletion:nil]; }
- (BOOL)accessibilityPerformEscape{ [self dismissWithCompletion:nil]; return YES; }
- (void)pickColumn:(UISegmentedControl*)seg{ NSInteger n=seg.selectedSegmentIndex+1; [self dismissWithCompletion:^{ LCGSetColumns(n); }]; }
- (void)pickWallpaper{ void(^cb)(void)=self.onWallpaper; [self dismissWithCompletion:^{ if(cb)cb(); }]; }
- (void)pickRemove{ void(^cb)(void)=self.onRemoveWallpaper; [self dismissWithCompletion:^{ if(cb)cb(); }]; }
- (void)pickRestore{ void(^cb)(void)=self.onRestore; [self dismissWithCompletion:^{ if(cb)cb(); }]; }
@end
static void LCGPresentSettings(UIViewController *host,UIView *sourceView,CGRect sourceRect,
                               void(^onWallpaper)(void),void(^onRemove)(void),void(^onRestore)(void)){
    if(!host||!sourceView||gLCGSettingsView||host.presentedViewController)return;
    UIWindow *win=sourceView.window?:host.view.window?:KeyWindow();
    if(!win)return;
    UIImpactFeedbackGenerator *haptic=[[UIImpactFeedbackGenerator alloc]
        initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic prepare]; [haptic impactOccurred];
    LCGSettingsView *v=[LCGSettingsView new];
    v.onWallpaper=onWallpaper; v.onRemoveWallpaper=onRemove; v.onRestore=onRestore;
    v.anchorRect=[sourceView convertRect:sourceRect toView:win];
    v.frame=win.bounds;
    [v build:onRemove!=nil];
    gLCGSettingsView=v;
    [v showInWindow:win];
}

static NSCache<NSString*,UIImage*> *LCGIconCache(void){
    static NSCache *c; static dispatch_once_t once;
    dispatch_once(&once,^{c=[NSCache new]; c.countLimit=160;});
    return c;
}
static UIColor *LCGCardColorDark(UIImage *icon,NSString *seed,BOOL dark);
static volatile int gLCGDark=-1;
static BOOL LCGDark(void){
    if(NSThread.isMainThread){
        UIWindow *w=KeyWindow();
        if(w)gLCGDark=(w.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark)?1:0;
    }
    return gLCGDark==1;
}
static void LCGSetDark(BOOL dark){ gLCGDark=dark?1:0; }
static NSString *LCGIconDiskDir(void){
    NSString *docs=LCGDocuments(); if(!docs)return nil;
    NSString *dir=[docs stringByAppendingPathComponent:@"LCGIconsV3"];
    static dispatch_once_t once; dispatch_once(&once,^{
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    });
    return dir;
}
static uint64_t LCGHash(NSString *str){
    uint64_t h=1469598103934665603ULL;
    for(NSUInteger i=0;i<str.length;i++){ h^=[str characterAtIndex:i]; h*=1099511628211ULL; }
    return h;
}

static NSString *LCGIconSource(NSString *appPath,BOOL dark,NSString **diskPath){
    NSArray *names=dark?@[@"LCAppIconDark.png",@"LCAppIconLight.png",@"AppIcon60x60@3x.png",@"AppIcon60x60@2x.png"]
                       :@[@"LCAppIconLight.png",@"AppIcon60x60@3x.png",@"AppIcon60x60@2x.png",@"LCAppIconDark.png"];
    for(NSString *n in names){
        NSString *full=[appPath stringByAppendingPathComponent:n];
        NSDictionary *attr=[NSFileManager.defaultManager attributesOfItemAtPath:full error:nil];
        if(!attr)continue;
        if(diskPath){
            NSString *dir=LCGIconDiskDir();
            *diskPath=dir?[dir stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%llx-%d.png",
                 (unsigned long long)LCGHash([NSString stringWithFormat:@"%@|%@|%lld|%llu",appPath,n,
                    (long long)[attr fileModificationDate].timeIntervalSince1970,
                    (unsigned long long)[attr fileSize]]),dark?1:0]]:nil;
        }
        return full;
    }
    if(diskPath)*diskPath=nil;
    return nil;
}

static UIImage *LCGDecodeThumb(NSString *file){
    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:file],NULL);
    if(!src)return nil;
    NSDictionary *opts=@{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                         (id)kCGImageSourceThumbnailMaxPixelSize:@228,
                         (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
                         (id)kCGImageSourceShouldCacheImmediately:@YES};
    CGImageRef cg=CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if(!cg)return nil;
    UIImage *img=[UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return img;
}
static UIImage *LCGGenerateIcon(NSString *appPath,BOOL dark){
    SEL sel=NSSelectorFromString(@"generateIconForBundleURL:style:hasBorder:");
    if(![UIImage respondsToSelector:sel])return nil;
    static NSMutableSet *tried; static dispatch_once_t once;
    dispatch_once(&once,^{tried=[NSMutableSet new];});
    NSString *mark=[NSString stringWithFormat:@"%@|%d",appPath,dark?1:0];
    @synchronized(tried){ if([tried containsObject:mark])return nil; [tried addObject:mark]; }
    __block UIImage *img=nil;
    void(^gen)(void)=^{ img=((UIImage*(*)(id,SEL,id,NSInteger,BOOL))objc_msgSend)(UIImage.class,sel,
        [NSURL fileURLWithPath:appPath],dark?1:0,YES); };
    if(NSThread.isMainThread)gen();
    else dispatch_sync(dispatch_get_main_queue(),gen);
    if(img.CGImage){
        NSString *dst=[appPath stringByAppendingPathComponent:dark?@"LCAppIconDark.png":@"LCAppIconLight.png"];
        [UIImagePNGRepresentation(img) writeToFile:dst atomically:YES];
    }
    return img;
}
static BOOL LCGSameFile(NSString *a,NSString *b){
    NSDictionary *aa=[NSFileManager.defaultManager attributesOfItemAtPath:a error:nil];
    NSDictionary *bb=[NSFileManager.defaultManager attributesOfItemAtPath:b error:nil];
    if(!aa||!bb||[aa fileSize]!=[bb fileSize])return NO;
    NSData *da=[NSData dataWithContentsOfFile:a];
    NSData *db=[NSData dataWithContentsOfFile:b];
    return da.length&&[da isEqualToData:db];
}
static UIImage *LCGIconSyncDark(NSString *appPath,BOOL dark){
    if(!appPath.length)return nil;
    NSString *key=[NSString stringWithFormat:@"%@|%d",appPath,dark?1:0];
    UIImage *hit=[LCGIconCache() objectForKey:key];
    if(hit)return hit;
    NSString *want=[appPath stringByAppendingPathComponent:dark?@"LCAppIconDark.png":@"LCAppIconLight.png"];
    NSString *other=[appPath stringByAppendingPathComponent:dark?@"LCAppIconLight.png":@"LCAppIconDark.png"];
    BOOL wantExists=[NSFileManager.defaultManager fileExistsAtPath:want];
    if(!wantExists||LCGSameFile(want,other)){
        UIImage *gen=LCGGenerateIcon(appPath,dark);
        if(gen){ [LCGIconCache() setObject:gen forKey:key]; return gen; }
    }
    NSString *disk=nil;
    NSString *src=LCGIconSource(appPath,dark,&disk);
    if(!src)return nil;

    if(disk){
        UIImage *img=LCGDecodeThumb(disk);
        if(img){ [LCGIconCache() setObject:img forKey:key]; return img; }
    }

    UIImage *img=LCGDecodeThumb(src);
    if(!img)img=[UIImage imageWithContentsOfFile:src];
    if(img){
        [LCGIconCache() setObject:img forKey:key];
        if(disk)dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            [UIImagePNGRepresentation(img) writeToFile:disk atomically:YES];
        });
    }
    return img;
}

static UIImage *LCGIconCachedDark(NSString *appPath,BOOL dark){
    if(!appPath.length)return nil;
    NSString *key=[NSString stringWithFormat:@"%@|%d",appPath,dark?1:0];
    UIImage *hit=[LCGIconCache() objectForKey:key];
    if(hit)return hit;
    NSString *disk=nil;
    if(!LCGIconSource(appPath,dark,&disk)||!disk)return nil;
    UIImage *img=LCGDecodeThumb(disk);
    if(img)[LCGIconCache() setObject:img forKey:key];
    return img;
}

static UIImage *LCGIconMemoryDark(NSString *appPath,BOOL dark){
    if(!appPath.length)return nil;
    return [LCGIconCache() objectForKey:[NSString stringWithFormat:@"%@|%d",appPath,dark?1:0]];
}
static UIImage *LCGIconCached(NSString *appPath){ return LCGIconCachedDark(appPath,LCGDark()); }

static void LCGIconLoadAsync(NSString *path,void(^done)(UIImage*));
static void LCGIconLoadAsyncDark(NSString *path,BOOL dark,void(^done)(UIImage*)){
    if(!path.length){ if(done)done(nil); return; }
    static NSMutableSet *loading; static NSMutableDictionary *waiters; static dispatch_once_t once;
    dispatch_once(&once,^{loading=[NSMutableSet set]; waiters=[NSMutableDictionary dictionary];});
    NSString *loadKey=[NSString stringWithFormat:@"%@|%d",path,dark?1:0];
    @synchronized(loading){
        if([loading containsObject:loadKey]){
            if(done){ NSMutableArray *w=waiters[loadKey]?:[NSMutableArray array]; [w addObject:[done copy]]; waiters[loadKey]=w; }
            return;
        }
        [loading addObject:loadKey];
        if(done)waiters[loadKey]=[NSMutableArray arrayWithObject:[done copy]];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        UIImage *img=LCGIconSyncDark(path,dark);
        if(img)LCGCardColorDark(img,path,dark);
        NSArray *ws;
        @synchronized(loading){ [loading removeObject:loadKey]; ws=waiters[loadKey]; [waiters removeObjectForKey:loadKey]; }
        if(ws.count)dispatch_async(dispatch_get_main_queue(),^{ for(void(^b)(UIImage*) in ws)b(img); });
    });
}

static void LCGIconLoadAsync(NSString *path,void(^done)(UIImage*)){ LCGIconLoadAsyncDark(path,LCGDark(),done); }
static NSCache<NSString*,UIColor*> *LCGColorCache(void){
    static NSCache *c; static dispatch_once_t once;
    dispatch_once(&once,^{c=[NSCache new]; c.countLimit=160;});
    return c;
}
static BOOL LCGDynamicColors(void){
    id v=[LCGSharedUD() objectForKey:@"dynamicColors"];
    return v?[v boolValue]:YES;
}
static BOOL LCGDarkModeIcon(void){
    id v=[LCGSharedUD() objectForKey:@"darkModeIcon"];
    return v?[v boolValue]:NO;
}
static NSString *LCGColorKey(NSString *seed){
    return [NSString stringWithFormat:@"%@|%d|%d",seed?:@"",LCGDynamicColors()?1:0,LCGDarkModeIcon()?1:0];
}
static UIColor *LCGPlainCardColor(void){
    return [UIColor colorNamed:@"AppBannerBG"]?:UIColor.secondarySystemBackgroundColor;
}
static UIColor *LCGMainColor(UIImage *icon){
    CGImageRef cg=icon.CGImage; if(!cg)return nil;
    uint8_t px[4]={0,0,0,0};
    CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(px,1,1,8,4,cs,(CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    if(!ctx){ CGColorSpaceRelease(cs); return nil; }
    CGContextDrawImage(ctx,CGRectMake(0,0,1,1),cg);
    CGContextRelease(ctx); CGColorSpaceRelease(cs);
    UIColor *avg=[UIColor colorWithRed:px[0]/255.0 green:px[1]/255.0 blue:px[2]/255.0 alpha:1];
    CGFloat h=0,sat=0,b=0,a=0;
    [avg getHue:&h saturation:&sat brightness:&b alpha:&a];
    if(b<0.1&&sat<0.1)return UIColor.systemRedColor;
    return [UIColor colorWithHue:h saturation:sat brightness:MAX(b,0.3) alpha:1];
}
static UIColor *LCGCardColorDark(UIImage *icon,NSString *seed,BOOL dark){
    if(!LCGDynamicColors())return LCGPlainCardColor();
    NSCache<NSString*,UIColor*> *cache=LCGColorCache();
    NSString *key=LCGColorKey(seed);
    UIColor *hit=[cache objectForKey:key]; if(hit)return hit;
    if(!icon)return LCGPlainCardColor();
    UIImage *src=icon;
    BOOL darkIcon=LCGDarkModeIcon();
    if(seed.length&&darkIcon!=dark)src=LCGIconMemoryDark(seed,darkIcon)?:LCGIconSyncDark(seed,darkIcon)?:icon;
    UIColor *main=LCGMainColor(src);
    if(!main)return LCGPlainCardColor();
    UIColor *c=[main colorWithAlphaComponent:0.5];
    if(seed.length)[cache setObject:c forKey:key];
    return c;
}
static UIColor *LCGCardColor(UIImage *icon,NSString *seed){ return LCGCardColorDark(icon,seed,LCGDark()); }
static UIColor *LCGCardColorCachedDark(NSString *seed,BOOL dark){
    if(!LCGDynamicColors())return LCGPlainCardColor();
    return [LCGColorCache() objectForKey:LCGColorKey(seed)];
}
static UIColor *LCGCardColorCached(NSString *seed){ return LCGCardColorCachedDark(seed,LCGDark()); }

static NSString *LCGScheme(void){
    Class utils=NSClassFromString(@"LCUtils");
    SEL sel=NSSelectorFromString(@"appUrlScheme");
    if(utils&&[utils respondsToSelector:sel]){
        id v=((id(*)(id,SEL))objc_msgSend)(utils,sel);
        if([v isKindOfClass:NSString.class]&&[v length])return v;
    }
    for(NSDictionary *t in SafeArray(NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"])){
        for(NSString *s in SafeArray(t[@"CFBundleURLSchemes"]))
            if([s isKindOfClass:NSString.class]&&s.length)return s;
    }
    return nil;
}
static void LCGLaunch(NSDictionary *app){
    NSString *folder=SafeString(app[@"folder"]), *scheme=LCGScheme();
    if(!folder.length||!scheme.length){
        LCG_LOG(@"grid launch miss folder=%@ scheme=%@",folder,scheme); return;
    }
    NSURLComponents *comp=[NSURLComponents new];
    comp.scheme=scheme; comp.host=@"livecontainer-launch";
    NSMutableArray *items=[NSMutableArray arrayWithObject:
        [NSURLQueryItem queryItemWithName:@"bundle-name" value:folder]];
    NSString *container=SafeString(app[@"container"]);
    if(container.length)
        [items addObject:[NSURLQueryItem queryItemWithName:@"container-folder-name" value:container]];
    comp.queryItems=items;
    LCG_LOG(@"grid launch %@",folder);
    [UIApplication.sharedApplication openURL:comp.URL options:@{} completionHandler:^(BOOL ok){
        if(!ok)LCG_LOG(@"grid launch rejected %@",folder);
    }];
}

@interface LCGFooterView : UICollectionReusableView
@property UILabel *label;
@end
@implementation LCGFooterView
- (instancetype)initWithFrame:(CGRect)f{
    if((self=[super initWithFrame:f])){
        _label=[UILabel new];
        _label.textAlignment=NSTextAlignmentCenter;
        _label.font=[UIFont systemFontOfSize:13];
        _label.textColor=UIColor.secondaryLabelColor;
        _label.userInteractionEnabled=YES;
        [self addSubview:_label];
    }
    return self;
}
- (void)layoutSubviews{ [super layoutSubviews]; _label.frame=self.bounds; }
@end

static CGFloat LCGIconCorner(CGFloat side){
    return NSProcessInfo.processInfo.operatingSystemVersion.majorVersion>=26 ? side*16.0/60.0 : side*0.225;
}
@interface LCGCell : UICollectionViewCell <UIGestureRecognizerDelegate>
@property UIImageView *iconView; @property UILabel *nameLabel,*verLabel,*updLabel,*dot; @property UIStackView *badgeStack;
@property NSString *appPath,*bundleId; @property NSTimeInterval lastBadgeTime; @property NSInteger special; @property NSInteger cols; @property NSInteger laidOutCols; @property UIColor *previewColor;
- (void)configure:(NSDictionary*)app columns:(NSInteger)cols updateVersion:(NSString*)updVer;
- (CGRect)badgeHitRect:(UIView*)v;
- (BOOL)isBadgeTouch:(CGPoint)pt;
- (void)badgeTapped;
@end
@implementation LCGCell
- (void)layoutSubviews{
    [super layoutSubviews];
    CGFloat W=self.bounds.size.width,H=self.bounds.size.height;
    if(W<10||H<10)return;
    BOOL colsChanged=self.laidOutCols!=self.cols; self.laidOutCols=self.cols;
    CGFloat tx=0,tw=W;
    if(self.cols<=2){
        CGFloat s=MIN(self.cols==1?52:48,H-20);
        CGFloat ix=self.cols==1?14:10;
        self.iconView.frame=CGRectMake(ix,(H-s)/2,s,s);
        self.iconView.layer.cornerRadius=LCGIconCorner(s);
        tx=ix+s+(self.cols==1?12:8); tw=W-tx-(self.cols==1?10:6);
        if(colsChanged){
            self.nameLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
            self.nameLabel.textAlignment=NSTextAlignmentLeft; self.nameLabel.numberOfLines=1;
            self.verLabel.font=[UIFont systemFontOfSize:13];
            self.verLabel.textAlignment=NSTextAlignmentLeft;
        }
        self.nameLabel.frame=CGRectMake(tx,H/2-24,tw,24);
        self.verLabel.frame=CGRectMake(tx,H/2+2,tw,20);
    }else{
        self.verLabel.hidden=YES;
        CGFloat s=MIN(W-16,H-30); s=MAX(36,s);
        self.iconView.layer.cornerRadius=LCGIconCorner(s);
        self.iconView.frame=CGRectMake((W-s)/2,2,s,s);
        if(colsChanged){
            self.nameLabel.font=[UIFont systemFontOfSize:self.cols<=4?13:11];
            self.nameLabel.textColor=UIColor.labelColor;
            self.nameLabel.textAlignment=NSTextAlignmentCenter; self.nameLabel.numberOfLines=1;
        }
        self.nameLabel.frame=CGRectMake(0,4+s,W,18);
    }
    if(self.cols<=2)self.verLabel.hidden=NO;
    if(self.special==1||self.special==3){
        self.iconView.hidden=YES; self.verLabel.hidden=YES; self.dot.hidden=YES; self.updLabel.hidden=YES; self.badgeStack.hidden=YES;
        self.nameLabel.hidden=NO;
        self.nameLabel.frame=CGRectMake(2,0,W-4,H);
        return;
    }
    self.iconView.hidden=NO; self.nameLabel.hidden=NO;

    CGFloat bs=self.cols<=2?16:MIN(21,MAX(15,round(self.iconView.frame.size.width*0.33)));
    NSUInteger bc=self.badgeStack.arrangedSubviews.count;
    self.badgeStack.spacing=(self.cols>2&&bc>2)?-round(bs*0.31):(self.cols<=2?8:1);
    CGFloat bw=bc?bs*bc+self.badgeStack.spacing*(bc-1):0;
    if(self.cols<=2){
        CGFloat gap=bc?8:0;
        CGFloat avail=MAX(0,tw-bw-gap);
        NSString *txt=self.nameLabel.text?:@"";
        CGFloat fs=16;
        CGFloat textW=ceil([txt sizeWithAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:fs weight:UIFontWeightSemibold]}].width);
        while(textW>avail&&avail>0&&fs>10){
            fs-=0.5;
            textW=ceil([txt sizeWithAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:fs weight:UIFontWeightSemibold]}].width);
        }
        self.nameLabel.font=[UIFont systemFontOfSize:fs weight:UIFontWeightSemibold];
        CGFloat nw=MIN(textW,avail);
        self.nameLabel.frame=CGRectMake(tx,H/2-24,nw,24);
        self.badgeStack.frame=CGRectMake(tx+nw+gap,H/2-24+4,bw,bs);
    }else self.badgeStack.frame=CGRectMake(CGRectGetMaxX(self.iconView.frame)+4-bw,CGRectGetMaxY(self.iconView.frame)+3-bs,bw,bs);
    for(UIView *b in self.badgeStack.arrangedSubviews){b.layer.cornerRadius=bs/2;b.layer.borderColor=(self.cols<=2?UIColor.clearColor:UIColor.systemBackgroundColor).CGColor;}

    CGFloat iw=self.iconView.frame.size.width;
    CGFloat d=MIN(28,MAX(22,iw*0.34));
    self.dot.font=[UIFont boldSystemFontOfSize:d*0.62];
    self.dot.layer.cornerRadius=d/2;
    CGRect bf=CGRectMake(CGRectGetMaxX(self.iconView.frame)-d/2,CGRectGetMinY(self.iconView.frame)-d/2,d,d);
    bf.origin.x=MIN(MAX(bf.origin.x,2),W-d-2); bf.origin.y=MIN(MAX(bf.origin.y,2),H-d-2);
    self.dot.frame=bf;
    CGFloat uw=60,uh=26;
    CGRect pf=CGRectMake(CGRectGetMaxX(self.iconView.frame)-uw+8,CGRectGetMinY(self.iconView.frame)-8,uw,uh);
    pf.origin.x=MIN(MAX(pf.origin.x,2),W-uw-2); pf.origin.y=MIN(MAX(pf.origin.y,2),H-uh-2);
    self.updLabel.frame=pf;
}
- (instancetype)initWithFrame:(CGRect)f{
    if((self=[super initWithFrame:f])){
        self.contentView.layer.cornerRadius=20;
        self.contentView.layer.cornerCurve=kCACornerCurveContinuous;

        self.layer.cornerRadius=20; self.layer.cornerCurve=kCACornerCurveContinuous;
        self.backgroundColor=UIColor.clearColor;
        UIView *sel=[UIView new]; sel.backgroundColor=UIColor.clearColor;
        self.selectedBackgroundView=sel;
        _iconView=[UIImageView new]; _iconView.contentMode=UIViewContentModeScaleAspectFit;
        _iconView.layer.cornerRadius=LCGIconCorner(48); _iconView.layer.cornerCurve=kCACornerCurveContinuous;
        _iconView.backgroundColor=UIColor.secondarySystemBackgroundColor;
        _iconView.clipsToBounds=YES;
        _nameLabel=[UILabel new]; _nameLabel.lineBreakMode=NSLineBreakByTruncatingTail; _nameLabel.opaque=NO;
        _verLabel=[UILabel new]; _verLabel.lineBreakMode=NSLineBreakByTruncatingTail; _verLabel.opaque=NO;
        _dot=[UILabel new]; _dot.text=@"!"; _dot.textColor=UIColor.whiteColor;
        _dot.textAlignment=NSTextAlignmentCenter; _dot.backgroundColor=UIColor.systemRedColor;
        _dot.layer.borderWidth=2.5; _dot.layer.borderColor=UIColor.whiteColor.CGColor;
        _dot.clipsToBounds=YES; _dot.hidden=YES; _dot.userInteractionEnabled=YES;
        UITapGestureRecognizer *dt=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(badgeTapped)];
        dt.cancelsTouchesInView=YES; dt.delegate=self; [_dot addGestureRecognizer:dt];
        _updLabel=[UILabel new]; _updLabel.hidden=YES; _updLabel.userInteractionEnabled=YES;
        _updLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        _updLabel.textColor=UIColor.whiteColor; _updLabel.textAlignment=NSTextAlignmentCenter;
        _updLabel.backgroundColor=UIColor.systemRedColor;
        _updLabel.layer.cornerRadius=13; _updLabel.layer.cornerCurve=kCACornerCurveContinuous;
        _updLabel.layer.borderWidth=2; _updLabel.layer.borderColor=UIColor.whiteColor.CGColor;
        _updLabel.clipsToBounds=YES;
        UITapGestureRecognizer *ut=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(badgeTapped)];
        ut.cancelsTouchesInView=YES; ut.delegate=self; [_updLabel addGestureRecognizer:ut];
        _badgeStack=[UIStackView new]; _badgeStack.axis=UILayoutConstraintAxisHorizontal; _badgeStack.distribution=UIStackViewDistributionFillEqually; _badgeStack.userInteractionEnabled=NO;
        for(UIView *v in @[_iconView,_nameLabel,_verLabel,_badgeStack,_dot,_updLabel])[self.contentView addSubview:v];
    }
    return self;
}
- (CGRect)badgeHitRect:(UIView*)v{ return v.frame; }
- (BOOL)isBadgeTouch:(CGPoint)pt{
    if(!self.dot.hidden&&CGRectContainsPoint([self badgeHitRect:self.dot],pt))return YES;
    if(!self.updLabel.hidden&&CGRectContainsPoint([self badgeHitRect:self.updLabel],pt))return YES;
    return NO;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other{ return YES; }
- (UIView*)hitTest:(CGPoint)pt withEvent:(UIEvent*)e{
    if(!self.dot.hidden&&CGRectContainsPoint([self badgeHitRect:self.dot],pt))return self.dot;
    if(!self.updLabel.hidden&&CGRectContainsPoint([self badgeHitRect:self.updLabel],pt))return self.updLabel;
    return [super hitTest:pt withEvent:e];
}
- (void)setHighlighted:(BOOL)h{
    [super setHighlighted:h];
    self.contentView.alpha=h?0.82:1.0;
}
- (void)badgeTapped{
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    if(now-self.lastBadgeTime<0.6)return;
    self.lastBadgeTime=now;
    Class h=NSClassFromString(@"LCUCBadgeHandler");
    SEL shared=NSSelectorFromString(@"shared"), show=NSSelectorFromString(@"showMenuForBid:");
    if(h&&[h respondsToSelector:shared]){
        id inst=((id(*)(id,SEL))objc_msgSend)(h,shared);
        if(inst&&[inst respondsToSelector:show]&&self.bundleId.length)
            ((void(*)(id,SEL,id))objc_msgSend)(inst,show,self.bundleId);
    }
}
- (void)traitCollectionDidChange:(UITraitCollection*)prev{
    [super traitCollectionDidChange:prev];
    BOOL dark=(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark);
    LCGSetDark(dark);
    if(prev.userInterfaceStyle==self.traitCollection.userInterfaceStyle||!self.appPath.length)return;
    NSString *path=self.appPath;
    UIImage *icon=LCGIconMemoryDark(path,dark);
    if(icon)self.iconView.image=icon;
    else LCGIconLoadAsyncDark(path,dark,^(UIImage *img){
        if(img&&[self.appPath isEqualToString:path]&&(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark)==dark){
            self.iconView.image=img;
            if(self.cols<=2){ UIColor *c=LCGCardColorCachedDark(path,dark)?:LCGCardColorDark(img,path,dark); self.previewColor=c; self.contentView.backgroundColor=c; }
        }
    });
    if(self.cols<=2){
        UIColor *c=LCGCardColorCachedDark(path,dark);
        if(c){ self.previewColor=c; self.contentView.backgroundColor=c; }
        else if(icon)dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            UIColor *cc=LCGCardColorDark(icon,path,dark);
            dispatch_async(dispatch_get_main_queue(),^{
                if([self.appPath isEqualToString:path]&&self.cols<=2&&(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark)==dark){
                    self.previewColor=cc; self.contentView.backgroundColor=cc; }});
        });
    }
    self.nameLabel.textColor=dark?UIColor.whiteColor:[UIColor colorWithWhite:0.12 alpha:1];
    self.verLabel.textColor=dark?[UIColor colorWithWhite:0.75 alpha:1]:[UIColor colorWithWhite:0.42 alpha:1];
}
- (void)configure:(NSDictionary*)app columns:(NSInteger)cols updateVersion:(NSString*)updVer{
    self.cols=cols; self.laidOutCols=0;
    self.special=[app[@"lcgSpecial"] integerValue];
    self.bundleId=SafeString(app[@"bundleId"]);
    if(self.special==1||self.special==3){
        self.appPath=nil; self.iconView.image=nil;
        self.contentView.backgroundColor=UIColor.clearColor; self.backgroundColor=UIColor.clearColor;
        self.nameLabel.text=SafeString(app[@"name"])?:@"";
        self.nameLabel.font=self.special==1?[UIFont systemFontOfSize:22 weight:UIFontWeightBold]
                                           :[UIFont systemFontOfSize:15];
        self.nameLabel.textColor=self.special==1?UIColor.labelColor:UIColor.secondaryLabelColor;
        self.nameLabel.textAlignment=self.special==1?NSTextAlignmentLeft:NSTextAlignmentCenter;
        [self setNeedsLayout]; return;
    }
    if(self.special==2){
        self.appPath=nil; self.bundleId=nil; self.iconView.image=nil;
        self.iconView.backgroundColor=UIColor.tertiarySystemFillColor;
        self.contentView.backgroundColor=cols<=2?UIColor.tertiarySystemFillColor:UIColor.clearColor;
        self.nameLabel.text=@""; self.verLabel.text=@"";
        self.nameLabel.backgroundColor=UIColor.tertiarySystemFillColor;
        self.nameLabel.layer.cornerRadius=6; self.nameLabel.clipsToBounds=YES;
        self.dot.hidden=YES; self.updLabel.hidden=YES; self.badgeStack.hidden=YES;
        [self setNeedsLayout]; return;
    }
    self.nameLabel.backgroundColor=UIColor.clearColor;
    self.appPath=SafeString(app[@"path"]);
    BOOL dark=(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark);
    LCGSetDark(dark);
    UIImage *icon=LCGIconMemoryDark(self.appPath,dark);
    self.iconView.image=icon;
    self.iconView.backgroundColor=UIColor.secondarySystemBackgroundColor;
    if(!icon&&self.appPath.length){
        NSString *path=self.appPath;
        LCGIconLoadAsyncDark(path,dark,^(UIImage *img){
            if(img&&[self.appPath isEqualToString:path]&&(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark)==dark){ self.iconView.image=img; self.iconView.backgroundColor=UIColor.secondarySystemBackgroundColor;
                if(self.cols<=2){ UIColor *c=LCGCardColorCachedDark(path,dark)?:LCGCardColorDark(img,path,dark); self.previewColor=c; self.contentView.backgroundColor=c; } }
        });
    }
    UIColor *cc=cols<=2?LCGCardColorCachedDark(self.appPath,dark):nil;
    self.previewColor=cc?:UIColor.systemBackgroundColor;
    self.contentView.backgroundColor=cols<=2?(cc?:UIColor.tertiarySystemFillColor):UIColor.clearColor;
    self.backgroundColor=UIColor.clearColor;
    if(cols<=2&&icon&&!cc){ NSString *path=self.appPath;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            UIColor *c=LCGCardColorDark(icon,path,dark);
            dispatch_async(dispatch_get_main_queue(),^{
                if([self.appPath isEqualToString:path]&&self.cols<=2&&(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark)==dark){
                    self.previewColor=c; self.contentView.backgroundColor=c; }});
        });
    }
    self.layer.cornerRadius=cols<=2?20:18;
    self.contentView.layer.cornerRadius=cols<=2?20:18;
    self.contentView.layer.opaque=NO;
    self.nameLabel.text=SafeString(app[@"name"])?:@"";
    self.verLabel.text=SafeString(app[@"version"])?:@"";
    for(UIView *b in self.badgeStack.arrangedSubviews)[b removeFromSuperview];
    self.badgeStack.hidden=NO;

    struct {BOOL on; NSString *sym,*txt,*color; UIColor *fallback;} badges[]={
        {[app[@"shared"] boolValue],@"arrowshape.turn.up.left.fill",nil,@"BadgeColor",UIColor.systemOrangeColor},
        {[app[@"jit"] boolValue]&&![app[@"bit32"] boolValue],@"bolt.fill",nil,@"JITBadgeColor",UIColor.systemPurpleColor},
        {[app[@"bit32"] boolValue],nil,@"32",@"32BitBadgeColor",UIColor.systemBlueColor},
        {[app[@"locked"] boolValue]&&![app[@"hidden"] boolValue],@"lock.fill",nil,@"BadgeColor",UIColor.systemOrangeColor}};
    for(int i=0;i<4;i++)if(badges[i].on){
        UIView *b;
        if(badges[i].sym){
            b=[UIView new];
            UIImageView *iv=[UIImageView new]; iv.contentMode=UIViewContentModeCenter;
            iv.tintColor=UIColor.whiteColor;
            iv.image=[UIImage systemImageNamed:badges[i].sym withConfiguration:cols<=2?[UIImageSymbolConfiguration configurationWithPointSize:8]:[UIImageSymbolConfiguration configurationWithPointSize:10 weight:UIImageSymbolWeightBold]];
            iv.translatesAutoresizingMaskIntoConstraints=NO;
            [b addSubview:iv];
            [NSLayoutConstraint activateConstraints:@[
                [iv.centerXAnchor constraintEqualToAnchor:b.centerXAnchor],
                [iv.centerYAnchor constraintEqualToAnchor:b.centerYAnchor]]];
        }else{
            UILabel *l=[UILabel new]; l.text=badges[i].txt;
            l.font=[UIFont systemFontOfSize:cols<=2?8:9 weight:UIFontWeightBold];
            l.textColor=UIColor.whiteColor; l.textAlignment=NSTextAlignmentCenter; b=l;
        }
        b.backgroundColor=[UIColor colorNamed:badges[i].color]?:badges[i].fallback;
        b.clipsToBounds=YES; b.layer.borderWidth=cols>2?1:0;
        [self.badgeStack addArrangedSubview:b];
    }
    BOOL hasUpd=updVer!=nil;
    BOOL pill=hasUpd&&LCGUpdateBadgeStyle()==1&&updVer.length;
    self.dot.hidden=!hasUpd||pill;
    self.updLabel.hidden=!pill;
    if(pill){ NSString *lv=[updVer stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        while([lv hasPrefix:@"v"]||[lv hasPrefix:@"V"])lv=[lv substringFromIndex:1];
        self.updLabel.text=[@"v" stringByAppendingString:lv]; }else self.updLabel.text=nil;
    self.nameLabel.textColor=dark?UIColor.whiteColor:[UIColor colorWithWhite:0.12 alpha:1];
    self.verLabel.textColor=dark?[UIColor colorWithWhite:0.75 alpha:1]:[UIColor colorWithWhite:0.42 alpha:1];
    [self setNeedsLayout];
}
@end

@interface LCGRootView : UIView @property BOOL searchMode; @end
@implementation LCGRootView
- (UIView*)hitTest:(CGPoint)pt withEvent:(UIEvent*)e{
    CGFloat W=self.bounds.size.width,H=self.bounds.size.height;
    CGFloat safeTop=self.window.safeAreaInsets.top; if(safeTop<1)safeTop=54;
    if(!self.searchMode&&pt.y<safeTop+52&&(pt.x<160||pt.x>W-160))return nil;
    if(pt.y>H-108)return nil;
    return [super hitTest:pt withEvent:e];
}
@end
static NSMutableArray *gLCGBannerVCs=nil;
static void LCGRegisterBannerVC(id vc){
    if(!vc)return;
    if(!gLCGBannerVCs)gLCGBannerVCs=[NSMutableArray array];
    if(![gLCGBannerVCs containsObject:vc]){
        [gLCGBannerVCs addObject:vc];
        if(gLCGBannerVCs.count>300)[gLCGBannerVCs removeObjectAtIndex:0];
    }
}
static void (*LCGOrigBannerDidLoad)(id,SEL)=NULL;
static void LCGBannerDidLoad(id self_,SEL _cmd){
    if(LCGOrigBannerDidLoad)LCGOrigBannerDidLoad(self_,_cmd);
    @try{ LCGRegisterBannerVC(self_); }@catch(NSException *e){}
}
static void LCGInstallBannerHook(void){
    static BOOL done=NO; if(done)return;

    Class cls=objc_getClass("LiveContainerSwiftUI.LCAppBannerViewController");
    if(!cls){
        unsigned int n=0; Class *list=objc_copyClassList(&n);
        for(unsigned int i=0;i<n;i++){
            NSString *name=NSStringFromClass(list[i]);
            if([name hasSuffix:@"LCAppBannerViewController"]){ cls=list[i]; break; }
        }
        free(list);
    }
    if(!cls)return;
    Method m=class_getInstanceMethod(cls,@selector(viewDidLoad));
    if(!m)return;
    if(class_getMethodImplementation(cls,@selector(viewDidLoad))==
       class_getMethodImplementation(UIViewController.class,@selector(viewDidLoad))){
        class_addMethod(cls,@selector(viewDidLoad),(IMP)LCGBannerDidLoad,"v@:");
        LCGOrigBannerDidLoad=(void*)class_getMethodImplementation(UIViewController.class,@selector(viewDidLoad));
    }else{
        LCGOrigBannerDidLoad=(void*)method_getImplementation(m);
        method_setImplementation(m,(IMP)LCGBannerDidLoad);
    }
    done=YES;
    LCG_LOG(@"banner hook installed %@",NSStringFromClass(cls));
}
@interface LCGVC : UIViewController <UICollectionViewDataSource,UICollectionViewDelegateFlowLayout,UICollectionViewDataSourcePrefetching,UICollectionViewDragDelegate,UICollectionViewDropDelegate,UITextFieldDelegate,UIImagePickerControllerDelegate,UINavigationControllerDelegate,UIGestureRecognizerDelegate>
@property UICollectionView *cv; @property NSString *footerText; @property UILabel *titleLabel; @property UILabel *smallTitle; @property UITextField *searchField; @property UIView *headerView; @property CGFloat lastSafeTop; @property CGFloat lastSmallAlpha;
@property NSArray<NSDictionary*> *allApps,*apps; @property NSString *query;
@property NSInteger columns; @property BOOL loaded;

@property CGFloat searchReveal; @property BOOL adjustingOffset; @property BOOL scanning; @property CGSize lastLayoutSize; @property BOOL wasAtTop;
@property CGFloat kbBottomInset; @property BOOL searchMode; @property UIButton *closeBtn; @property UIView *searchCover; @property BOOL hidNavBar; @property NSArray *savedLeftItems,*savedRightItems; @property UIImageView *wallView; @property UIVisualEffectView *wallBlur; @property CGFloat preKbOffsetY; @property BOOL kbActive; @property BOOL userScrolledDuringKb; @property CGFloat lastScrolled;
@property UILongPressGestureRecognizer *titleLP,*dragLP; @property UIButton *searchTapBtn; @property UITapGestureRecognizer *cellTapGR; @property NSString *lastLaunchKey; @property NSTimeInterval lastLaunchTime,tapTouchTime;
@property id menuBannerVC; @property UIScrollView *menuScrollView; @property CGPoint menuSavedOffset; @property CGFloat menuSavedAlpha; @property BOOL menuScrolledNative;
@property CGFloat laidW,laidH,laidReveal,laidKb,laidSafeTop; @property BOOL hiddenUnlocked; @property NSString *dirSig; @property BOOL laidSearch,laidOnce,exitingSearch; @property CGFloat preSearchOffsetY;
- (void)reloadApps:(BOOL)force;
- (void)checkAppsChanged;
- (void)applyColumns;
- (void)showSettings;
- (void)exitSearchMode;
- (void)enforceSearchChrome;
- (void)restoreSearchChrome;
@end
@implementation LCGVC
- (void)loadView{ self.view=[LCGRootView new]; }
- (void)viewDidLoad{
    [super viewDidLoad];
    self.view.backgroundColor=UIColor.systemBackgroundColor; self.view.opaque=YES; self.view.clipsToBounds=YES;
    UICollectionViewFlowLayout *layout=[UICollectionViewFlowLayout new];
    layout.minimumInteritemSpacing=10; layout.minimumLineSpacing=10;
    layout.sectionInset=UIEdgeInsetsMake(6,18,6,18);
    _cv=[[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    _cv.backgroundColor=UIColor.clearColor;
    _cv.dataSource=self; _cv.delegate=self; _cv.prefetchDataSource=self; _cv.prefetchingEnabled=YES;
    _cv.dragDelegate=self; _cv.dropDelegate=self; _cv.dragInteractionEnabled=YES;
    _cv.alwaysBounceVertical=YES; _cv.bounces=YES; _cv.decelerationRate=UIScrollViewDecelerationRateNormal;
    _cv.contentInsetAdjustmentBehavior=UIScrollViewContentInsetAdjustmentNever;
    _cv.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _cv.keyboardDismissMode=UIScrollViewKeyboardDismissModeOnDrag;
    _cv.delaysContentTouches=NO; _cv.canCancelContentTouches=YES;
    _cellTapGR=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(cellTapped:)];
    _cellTapGR.cancelsTouchesInView=NO; _cellTapGR.delegate=self;
    [_cv addGestureRecognizer:_cellTapGR];
    [_cv registerClass:LCGCell.class forCellWithReuseIdentifier:@"g"];

    [_cv registerClass:LCGFooterView.class forSupplementaryViewOfKind:UICollectionElementKindSectionFooter withReuseIdentifier:@"foot"];
    _titleLabel=[UILabel new]; _titleLabel.text=@"App";
    _titleLabel.font=[UIFont systemFontOfSize:34 weight:UIFontWeightBold];
    _titleLabel.textColor=UIColor.labelColor;
    _searchField=[UITextField new];
    _searchField.placeholder=@"搜索";
    _searchField.font=[UIFont systemFontOfSize:17];
    _searchField.textColor=UIColor.labelColor;
    _searchField.backgroundColor=[UIColor colorWithDynamicProvider:^UIColor*(UITraitCollection *t){
        return t.userInterfaceStyle==UIUserInterfaceStyleDark?
            [UIColor colorWithWhite:0.16 alpha:1]:[UIColor colorWithWhite:0.94 alpha:1];}];
    _searchField.layer.cornerRadius=19; _searchField.layer.cornerCurve=kCACornerCurveContinuous;
    _searchField.clipsToBounds=YES;
    UIImageView *mag=[[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"magnifyingglass"
            withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightMedium]]];
    mag.tintColor=UIColor.secondaryLabelColor; mag.contentMode=UIViewContentModeCenter;
    UIView *left=[[UIView alloc] initWithFrame:CGRectMake(0,0,40,38)];
    mag.frame=CGRectMake(14,9,20,20); [left addSubview:mag];
    _searchField.leftView=left;
    _searchField.leftViewMode=UITextFieldViewModeAlways;
    _searchReveal=0;
    _searchField.clearButtonMode=UITextFieldViewModeWhileEditing;
    _searchField.returnKeyType=UIReturnKeySearch;
    _searchField.autocorrectionType=UITextAutocorrectionTypeNo;
    _searchField.autocapitalizationType=UITextAutocapitalizationTypeNone;
    _searchField.accessibilityLabel=@"搜索";
    [_searchField addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
    _searchField.delegate=self;
    _titleLabel.hidden=NO; _searchField.hidden=NO;
    _smallTitle=[UILabel new]; _smallTitle.text=@"App";
    _smallTitle.font=[UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _smallTitle.textColor=UIColor.labelColor; _smallTitle.textAlignment=NSTextAlignmentCenter;
    _smallTitle.alpha=0; _smallTitle.userInteractionEnabled=NO; _titleLabel.userInteractionEnabled=NO;
    [self.view addSubview:_cv];

    _headerView=[UIView new]; _headerView.backgroundColor=UIColor.clearColor; _headerView.clipsToBounds=NO;
    [_headerView addSubview:_titleLabel]; [_headerView addSubview:_searchField];

    _searchTapBtn=[UIButton buttonWithType:UIButtonTypeCustom];
    _searchTapBtn.backgroundColor=UIColor.clearColor;
    _searchTapBtn.accessibilityLabel=@"搜索";
    [_searchTapBtn addTarget:self action:@selector(searchTapped) forControlEvents:UIControlEventTouchUpInside];
    [_headerView addSubview:_searchTapBtn];
    [_cv addSubview:_headerView];
    [self.view addSubview:_smallTitle];

    _searchCover=[UIView new]; _searchCover.hidden=YES;
    _searchCover.backgroundColor=UIColor.systemBackgroundColor;
    [self.view addSubview:_searchCover];
    _closeBtn=[UIButton buttonWithType:UIButtonTypeSystem];
    [_closeBtn setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    _closeBtn.tintColor=UIColor.labelColor;
    _closeBtn.backgroundColor=[UIColor colorWithDynamicProvider:^UIColor*(UITraitCollection *t){
        return t.userInterfaceStyle==UIUserInterfaceStyleDark?[UIColor colorWithWhite:0.16 alpha:1]:[UIColor colorWithWhite:0.94 alpha:1];}];
    _closeBtn.layer.cornerRadius=19; _closeBtn.clipsToBounds=YES; _closeBtn.hidden=YES;
    _closeBtn.accessibilityLabel=@"关闭搜索";
    [_closeBtn addTarget:self action:@selector(exitSearchMode) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_closeBtn];

    _wallView=[[UIImageView alloc] initWithFrame:CGRectZero];
    _wallView.contentMode=UIViewContentModeScaleAspectFill; _wallView.clipsToBounds=YES;
    _wallView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [self.view insertSubview:_wallView atIndex:0];
    [self loadWallpaper];

    _titleLP=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(titleLongPress:)];
    _titleLP.minimumPressDuration=0.4; _titleLP.allowableMovement=12;
    _titleLP.cancelsTouchesInView=NO; _titleLP.delegate=self;
    [self.view addGestureRecognizer:_titleLP];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updatesChanged)
        name:@"LCUCUpdatesChanged" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshAppsNote:)
        name:@"LCGRefreshApps" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(kbWillShow:)
        name:UIKeyboardWillShowNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(kbWillHide:)
        name:UIKeyboardWillHideNotification object:nil];
}
- (void)dealloc{[NSNotificationCenter.defaultCenter removeObserver:self];}
- (void)traitCollectionDidChange:(UITraitCollection*)prev{
    [super traitCollectionDidChange:prev];
    LCGSetDark(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark);
    if(prev.userInterfaceStyle!=self.traitCollection.userInterfaceStyle)[self.cv reloadData];
}
- (CGFloat)headerHeight{ return _searchMode?0:(64+_searchReveal); }
- (void)applyHeaderLayout{
    CGFloat W=self.view.bounds.size.width,H=self.view.bounds.size.height;
    if(W<10||H<10)return;
    CGFloat safeTop=self.view.window.safeAreaInsets.top; if(safeTop<1)safeTop=54;

    if(_laidOnce&&W==_laidW&&H==_laidH&&_searchReveal==_laidReveal&&_kbBottomInset==_laidKb
       &&_searchMode==_laidSearch&&safeTop==_laidSafeTop
       &&CGRectEqualToRect(_cv.frame,self.view.bounds))return;
    _laidOnce=YES; _laidW=W; _laidH=H; _laidReveal=_searchReveal; _laidKb=_kbBottomInset;
    _laidSearch=_searchMode; _laidSafeTop=safeTop;
    CGFloat headerH=[self headerHeight];
    if(!CGRectEqualToRect(_cv.frame,self.view.bounds))_cv.frame=self.view.bounds;
    _wallView.frame=self.view.bounds;
    CGFloat topInset=_searchMode?(safeTop+58):(safeTop+52+headerH);
    UIEdgeInsets wantInset=UIEdgeInsetsMake(topInset,0,110+_kbBottomInset,0);
    if(fabs(_cv.contentInset.top-wantInset.top)>0.5||fabs(_cv.contentInset.bottom-wantInset.bottom)>0.5){
        _cv.contentInset=wantInset;
        _cv.scrollIndicatorInsets=UIEdgeInsetsMake(safeTop+52,0,100+_kbBottomInset,0);
    }

    CGRect hf=CGRectMake(0,-headerH,W,116);
    if(!CGRectEqualToRect(_headerView.frame,hf))_headerView.frame=hf;
    _headerView.hidden=_searchMode;
    _titleLabel.frame=CGRectMake(16,6,92,44);
    if(!_searchMode){
        if(_searchField.superview!=_headerView)[_headerView addSubview:_searchField];
        _searchField.frame=CGRectMake(16,64,W-32,38);
        _searchField.userInteractionEnabled=NO;
        _searchTapBtn.frame=_searchField.frame;
        _searchTapBtn.hidden=_searchReveal<8;
    }else{
        _searchTapBtn.hidden=YES;
    }
    _smallTitle.frame=CGRectMake(W/2-32,safeTop+8,64,36);
    _searchCover.frame=CGRectMake(0,0,W,safeTop+52);
    if(_searchMode){
        _closeBtn.frame=CGRectMake(W-54,safeTop+1,38,38);
        _searchField.frame=CGRectMake(16,safeTop+1,W-81,38);
    }
    _lastScrolled=-9999;
    [self updateHeaderAlpha];
}

- (void)setReveal:(CGFloat)r{
    r=MAX(0,MIN(52,r));
    if(fabs(r-_searchReveal)<0.01)return;
    _searchReveal=r;
    [self applyHeaderLayout];
}
- (NSString*)wallpaperPath{ return [LCGDocuments() stringByAppendingPathComponent:@"LCGridWallpaper.jpg"]; }
- (void)loadWallpaper{
    UIImage *img=[UIImage imageWithContentsOfFile:[self wallpaperPath]];
    _wallView.image=img; _wallView.hidden=!img;
    self.view.backgroundColor=img?UIColor.clearColor:UIColor.systemBackgroundColor;
    _cv.backgroundColor=UIColor.clearColor;
}
- (void)titleLongPress:(UILongPressGestureRecognizer*)g{
    if(g.state==UIGestureRecognizerStateBegan&&!_searchMode)[self showSettings];
}
- (BOOL)isTitleTouch:(CGPoint)pt{

    if(_titleLabel.alpha>0.05&&!_headerView.hidden){
        CGRect r=[self.view convertRect:_titleLabel.frame fromView:_headerView];
        if(CGRectContainsPoint(CGRectInset(r,-16,-12),pt))return YES;
    }

    if(_smallTitle.alpha>0.05&&CGRectContainsPoint(CGRectInset(_smallTitle.frame,-16,-10),pt))return YES;
    return NO;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldReceiveTouch:(UITouch*)touch{
    if(_searchMode||touch.view==_searchField)return NO;
    CGPoint pt=[touch locationInView:self.view];
    if(g==_titleLP)return [self isTitleTouch:pt];
    if(g==_dragLP){
        if([self isTitleTouch:pt])return NO;

        return [_cv indexPathForItemAtPoint:[touch locationInView:_cv]]!=nil;
    }
    if(g==_cellTapGR){
        _tapTouchTime=NSDate.date.timeIntervalSince1970;
        CGPoint cp=[touch locationInView:_cv];
        NSIndexPath *ip=[_cv indexPathForItemAtPoint:cp];
        if(!ip)return NO;
        LCGCell *cell=(LCGCell*)[_cv cellForItemAtIndexPath:ip];
        if(cell){
            (void)cell;
        }
        return YES;
    }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other{

    if(g==_cellTapGR||other==_cellTapGR)return YES;
    return other==_cv.panGestureRecognizer||other==_dragLP||other==_titleLP;
}

- (void)enforceSearchChrome{
    if(!_searchMode)return;
    UIViewController *host=self.parentViewController;
    UINavigationController *nav=host.navigationController?:self.navigationController;
    if(nav&&!nav.navigationBarHidden){ _hidNavBar=YES; [nav setNavigationBarHidden:YES animated:YES]; }
    if(host){
        if(host.navigationItem.leftBarButtonItems.count){
            if(!_savedLeftItems)_savedLeftItems=host.navigationItem.leftBarButtonItems;
            host.navigationItem.leftBarButtonItems=nil;
        }
        if(host.navigationItem.rightBarButtonItems.count){
            if(!_savedRightItems)_savedRightItems=host.navigationItem.rightBarButtonItems;
            host.navigationItem.rightBarButtonItems=nil;
        }
    }
}
- (void)restoreSearchChrome{
    UIViewController *host=self.parentViewController;
    UINavigationController *nav=host.navigationController?:self.navigationController;
    if(_hidNavBar&&nav){ [nav setNavigationBarHidden:NO animated:YES]; _hidNavBar=NO; }
    if(host&&_savedLeftItems){ host.navigationItem.leftBarButtonItems=_savedLeftItems; _savedLeftItems=nil; }
    if(host&&_savedRightItems){ host.navigationItem.rightBarButtonItems=_savedRightItems; _savedRightItems=nil; }
}
- (void)showSettings{

    CGRect anchor;
    if(_smallTitle.alpha>0.05)anchor=_smallTitle.frame;
    else anchor=[self.view convertRect:_titleLabel.frame fromView:_headerView];
    __weak typeof(self) ws=self;
    LCGPresentSettings(self,self.view,anchor,^{
        UIImagePickerController *pc=[UIImagePickerController new];
        pc.sourceType=UIImagePickerControllerSourceTypePhotoLibrary; pc.delegate=ws;
        [ws presentViewController:pc animated:YES completion:nil];
    },_wallView.image?^{
        [NSFileManager.defaultManager removeItemAtPath:[ws wallpaperPath] error:nil]; [ws loadWallpaper];
    }:nil,^{
        [UD() removeObjectForKey:@"LCGrid.order"]; [ws reloadApps:YES];
    });
}
- (void)imagePickerController:(UIImagePickerController*)pc didFinishPickingMediaWithInfo:(NSDictionary*)info{
    UIImage *img=info[UIImagePickerControllerOriginalImage];
    [pc dismissViewControllerAnimated:YES completion:nil];
    if(!img)return;

    CGFloat maxW=900;
    if(img.size.width>maxW){
        CGSize sz=CGSizeMake(maxW,img.size.height*maxW/img.size.width);
        UIGraphicsBeginImageContextWithOptions(sz,YES,1);
        [img drawInRect:CGRectMake(0,0,sz.width,sz.height)];
        img=UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    }
    NSData *data=UIImageJPEGRepresentation(img,0.85);
    [data writeToFile:[self wallpaperPath] atomically:YES];
    [self loadWallpaper];
}
- (void)imagePickerControllerDidCancel:(UIImagePickerController*)pc{ [pc dismissViewControllerAnimated:YES completion:nil]; }
- (void)dragGesture:(UILongPressGestureRecognizer*)g{
    if(_searchMode||_query.length)return;
    CGPoint pt=[g locationInView:_cv];
    NSIndexPath *ip=[_cv indexPathForItemAtPoint:pt];
    switch(g.state){
        case UIGestureRecognizerStateBegan: if(ip)[_cv beginInteractiveMovementForItemAtIndexPath:ip]; break;
        case UIGestureRecognizerStateChanged: [_cv updateInteractiveMovementTargetPosition:pt]; break;
        case UIGestureRecognizerStateEnded: [_cv endInteractiveMovement]; break;
        default: [_cv cancelInteractiveMovement]; break;
    }
}
- (BOOL)collectionView:(UICollectionView*)cv canMoveItemAtIndexPath:(NSIndexPath*)ip{ return !_query.length&&ip.item<(NSInteger)self.apps.count&&![self.apps[ip.item][@"lcgSpecial"] integerValue]; }
- (void)lcgReorderFromDisplay:(NSInteger)from toDisplay:(NSInteger)to{
    if(from>=(NSInteger)self.apps.count||to>=(NSInteger)self.apps.count)return;
    NSDictionary *srcApp=self.apps[from],*dstApp=self.apps[to];
    if([srcApp[@"lcgSpecial"] integerValue]||[dstApp[@"lcgSpecial"] integerValue])return;
    NSString *srcId=SafeString(srcApp[@"bundleId"]),*dstId=SafeString(dstApp[@"bundleId"]);
    if(!srcId.length||!dstId.length||[srcId isEqualToString:dstId])return;
    NSMutableArray *m=[self.allApps mutableCopy];
    NSInteger si=-1,di=-1;
    for(NSInteger i=0;i<(NSInteger)m.count;i++){
        if([SafeString(m[i][@"bundleId"]) isEqualToString:srcId])si=i;
        if([SafeString(m[i][@"bundleId"]) isEqualToString:dstId])di=i;
    }
    if(si<0||di<0)return;
    id obj=m[si]; [m removeObjectAtIndex:si]; [m insertObject:obj atIndex:di];
    self.allApps=m;
    NSMutableArray *order=[NSMutableArray array];
    for(NSDictionary *a in m)if(SafeString(a[@"bundleId"]))[order addObject:a[@"bundleId"]];
    [UD() setObject:order forKey:@"LCGrid.order"];
    LCGCacheWrite(LCGColumns(),m);
    [self applyQuery];
}
- (void)collectionView:(UICollectionView*)cv moveItemAtIndexPath:(NSIndexPath*)from toIndexPath:(NSIndexPath*)to{
    [self lcgReorderFromDisplay:from.item toDisplay:to.item];
}
- (void)showColumnPicker{ [self showSettings]; }
- (void)searchTapped{
    if(_searchMode){ [_searchField becomeFirstResponder]; return; }
    [self enterSearchMode];

    dispatch_async(dispatch_get_main_queue(),^{ [self.searchField becomeFirstResponder]; });
}
- (BOOL)textFieldShouldBeginEditing:(UITextField*)tf{
    if(!_searchMode){ [self searchTapped]; return NO; }
    return YES;
}
- (BOOL)textFieldShouldReturn:(UITextField*)tf{ [tf resignFirstResponder]; return YES; }
- (BOOL)textFieldShouldClear:(UITextField*)tf{
    self.query=@""; [self applyQuery]; return YES;
}
- (void)enterSearchMode{
    if(_searchMode)return;
    _preSearchOffsetY=_cv.contentOffset.y;
    _userScrolledDuringKb=NO;
    _searchMode=YES;
    ((LCGRootView*)self.view).searchMode=YES;
    [self enforceSearchChrome];
    _searchCover.hidden=NO;
    _smallTitle.alpha=0; _lastSmallAlpha=0;

    CGRect from=[self.view convertRect:_searchField.frame fromView:_headerView];
    [self.view addSubview:_searchField];
    _searchField.frame=from;
    _closeBtn.hidden=NO;
    [self.view bringSubviewToFront:_searchCover];
    [self.view bringSubviewToFront:_searchField];
    [self.view bringSubviewToFront:_closeBtn];
    _searchField.alpha=1; _searchField.userInteractionEnabled=YES; _searchTapBtn.hidden=YES;
    _laidOnce=NO;
    [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self applyHeaderLayout];
        self.cv.contentOffset=CGPointMake(0,-self.cv.contentInset.top);
    } completion:nil];
}
- (void)exitSearchMode{
    if(!_searchMode)return;
    _exitingSearch=YES;
    _searchField.text=@""; self.query=@""; [self applyQuery];
    [_searchField resignFirstResponder];
    _kbBottomInset=0; _kbActive=NO;
    _searchMode=NO; _searchReveal=0;
    ((LCGRootView*)self.view).searchMode=NO;
    [self restoreSearchChrome];
    _searchCover.hidden=YES;
    _closeBtn.hidden=YES;
    _searchField.alpha=0;
    [_headerView addSubview:_searchField];
    _laidOnce=NO;
    [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self applyHeaderLayout];
        self.cv.contentOffset=CGPointMake(0,-self.cv.contentInset.top);
    } completion:^(BOOL f){ self.exitingSearch=NO; }];
}
- (void)viewWillAppear:(BOOL)animated{
    [super viewWillAppear:animated];
    _laidOnce=NO; [self applyHeaderLayout];
    [self checkAppsChanged];
    gLCGUpdates=nil; gLCGUpdatesStamp=0; if(self.loaded)[self.cv reloadData];
}
- (void)viewWillDisappear:(BOOL)animated{
    [super viewWillDisappear:animated];
    if(_searchField.isFirstResponder)[_searchField resignFirstResponder];
}
- (void)viewDidLayoutSubviews{
    [super viewDidLayoutSubviews];
    CGSize sz=self.view.bounds.size;
    BOOL sizeChanged=!CGSizeEqualToSize(sz,_lastLayoutSize)&&sz.width>10&&sz.height>10;
    if(sizeChanged){

        CGFloat oldTop=_cv.contentInset.top;
        _wasAtTop=(_lastLayoutSize.width<10)||(_cv.contentOffset.y<=-oldTop+2);
        _lastLayoutSize=sz;
    }
    [self applyHeaderLayout];
    if(sizeChanged){
        [_cv.collectionViewLayout invalidateLayout];
        [_cv reloadData];
        if(_wasAtTop&&!_cv.isDragging){
            _adjustingOffset=YES;
            _cv.contentOffset=CGPointMake(0,-_cv.contentInset.top);
            _adjustingOffset=NO;
        }else{

            CGFloat minY=-_cv.contentInset.top;
            CGFloat maxY=MAX(minY,_cv.contentSize.height+_cv.contentInset.bottom-_cv.bounds.size.height);
            if(_cv.contentOffset.y<minY||_cv.contentOffset.y>maxY){
                _adjustingOffset=YES;
                _cv.contentOffset=CGPointMake(0,MAX(minY,MIN(maxY,_cv.contentOffset.y)));
                _adjustingOffset=NO;
            }
        }
        [self updateHeaderAlpha];
    }
}
- (void)viewWillTransitionToSize:(CGSize)size withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator{
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx){
        [self.view layoutIfNeeded];
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx){
        [self viewDidLayoutSubviews];
    }];
}

- (void)updateHeaderAlpha{
    CGFloat scrolled=_cv.contentOffset.y+_cv.contentInset.top;
    if(fabs(scrolled-_lastScrolled)<1.0&&!_searchMode)return;
    _lastScrolled=scrolled;
    CGFloat small=_searchMode?0:MAX(0,MIN(1,(scrolled-44)/20.0));
    if(fabs(small-_lastSmallAlpha)>0.01){ _lastSmallAlpha=small; _smallTitle.alpha=small; }
    CGFloat tA=MAX(0,MIN(1,1-scrolled/40.0));
    if(fabs(tA-_titleLabel.alpha)>0.01)_titleLabel.alpha=tA;
    if(!_searchMode){
        CGFloat sA=MAX(0,MIN(1,_searchReveal/26.0))*MAX(0,MIN(1,1-MAX(0,scrolled-8)/24.0));
        if(fabs(sA-_searchField.alpha)>0.01)_searchField.alpha=sA;
    }
    CGFloat par=-MAX(0,MIN(64,scrolled))*0.35;
    CGAffineTransform tr=CGAffineTransformMakeTranslation(0,par);
    if(!CGAffineTransformEqualToTransform(tr,_headerView.transform))_headerView.transform=tr;
}
- (void)scrollViewDidScroll:(UIScrollView*)sv{
    if(sv!=_cv||_adjustingOffset||_searchMode)return;
    CGFloat top=-_cv.contentInset.top;
    CGFloat over=top-_cv.contentOffset.y;
    if(over>0&&_searchReveal<52){

        CGFloat old=_searchReveal;
        CGFloat want=MIN(52,old+over);
        _adjustingOffset=YES;
        [self setReveal:want];
        _cv.contentOffset=CGPointMake(0,-_cv.contentInset.top-(over-(want-old)));
        _adjustingOffset=NO;
    }else if(_searchReveal>0&&_cv.contentOffset.y>top&&!_query.length){

        CGFloat delta=_cv.contentOffset.y-top;
        CGFloat want=MAX(0,_searchReveal-delta);
        CGFloat consumed=_searchReveal-want;
        _adjustingOffset=YES;
        [self setReveal:want];
        _cv.contentOffset=CGPointMake(0,-_cv.contentInset.top+(delta-consumed));
        _adjustingOffset=NO;
    }
    [self updateHeaderAlpha];
}
- (void)scrollViewWillEndDragging:(UIScrollView*)sv withVelocity:(CGPoint)v targetContentOffset:(inout CGPoint*)target{
    if(sv!=_cv||_searchMode)return;
    if(_searchReveal>0&&_searchReveal<52){
        BOOL expand=(v.y<-0.2)||(_searchReveal>26&&v.y<=0.2);
        CGFloat safeTop=self.view.window.safeAreaInsets.top; if(safeTop<1)safeTop=54;

        CGFloat finalTop=-(safeTop+52+64+(expand?52:0));
        target->y=finalTop;
        dispatch_async(dispatch_get_main_queue(),^{
            [UIView animateWithDuration:0.25 delay:0
                options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState
                animations:^{ [self setReveal:expand?52:0]; } completion:nil];
        });
    }else{
        CGFloat top=-_cv.contentInset.top;
        if(target->y<top+4)target->y=top;
    }
}
- (void)snapRevealIfNeeded{
    if(_searchMode||_cv.isDragging||_cv.isDecelerating)return;
    if(_searchReveal>0&&_searchReveal<52){
        BOOL expand=_searchReveal>26;
        [UIView animateWithDuration:0.25 delay:0
            options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState
            animations:^{
                [self setReveal:expand?52:0];
                self.cv.contentOffset=CGPointMake(0,-self.cv.contentInset.top);
            } completion:nil];
    }
}
- (void)scrollViewWillBeginDragging:(UIScrollView*)sv{
    if(sv==_cv&&_kbActive)_userScrolledDuringKb=YES;
}
- (void)scrollViewDidEndDragging:(UIScrollView*)sv willDecelerate:(BOOL)dec{
    if(sv==_cv&&!dec)[self snapRevealIfNeeded];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView*)sv{
    if(sv==_cv)[self snapRevealIfNeeded];
}

- (void)textFieldDidBeginEditing:(UITextField*)tf{
    _kbActive=YES; _userScrolledDuringKb=NO;
    [self enterSearchMode];
}
- (void)kbWillShow:(NSNotification*)n{
    if(!_searchField.isFirstResponder)return;
    _kbActive=YES;
    CGRect kb=[n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];

    CGRect kbInView=[self.view convertRect:kb fromView:nil];
    CGFloat overlap=MAX(0,self.view.bounds.size.height-kbInView.origin.y);

    _kbBottomInset=MAX(0,overlap-110);
    [self applyHeaderLayout];
}
- (void)kbWillHide:(NSNotification*)n{
    _kbActive=NO; _kbBottomInset=0;
    [self applyHeaderLayout];

    if(_searchMode&&!_exitingSearch&&!_userScrolledDuringKb){
        CGFloat top=-_cv.contentInset.top;
        if(_cv.contentOffset.y<top-1||(!_query.length&&fabs(_cv.contentOffset.y-top)>1)){
            [UIView animateWithDuration:0.25 animations:^{
                self.cv.contentOffset=CGPointMake(0,top);
            }];
        }
    }
}
- (void)collectionView:(UICollectionView*)cv prefetchItemsAtIndexPaths:(NSArray<NSIndexPath*>*)ips{
    for(NSIndexPath *ip in ips){
        if(ip.item>=(NSInteger)self.apps.count)continue;
        NSString *path=SafeString(self.apps[ip.item][@"path"]);
        if(!path.length)continue;
        LCGIconLoadAsync(path,nil);
    }
}
- (void)searchChanged:(UITextField*)tf{ if([self.query isEqualToString:tf.text?:@""])return; self.query=tf.text?:@""; [self applyQuery]; }
- (void)updatesChanged{ gLCGUpdates=nil; gLCGUpdatesStamp=0; if(self.loaded&&!self.cv.isTracking&&!self.cv.isDragging)[self.cv reloadData]; }
- (void)refreshAppsNote:(NSNotification*)n{ if([n.userInfo[@"force"] boolValue]||!self.loaded)[self reloadApps:YES]; else [self checkAppsChanged]; }
- (void)applyColumns{
    self.columns=LCGColumns();
    [self.cv.collectionViewLayout invalidateLayout];
    [self.cv reloadData];
}
- (void)checkAppsChanged{
    if(!self.loaded||self.scanning)return;
    NSString *sig=LCGDirSignature();
    if(self.dirSig&&[sig isEqualToString:self.dirSig])return;
    [self reloadApps:YES];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),
        dispatch_get_main_queue(),^{ [self checkAppsChanged]; });
}
- (void)reloadApps:(BOOL)force{

    if(!self.loaded){
        NSArray *cached=LCGCacheRead()[@"apps"];
        BOOL cacheHasBadges=YES;
        if([cached isKindOfClass:NSArray.class])for(NSDictionary *a in cached)
            if([a isKindOfClass:NSDictionary.class]&&!a[@"shared"]){ cacheHasBadges=NO; break; }
        if(cacheHasBadges&&[cached isKindOfClass:NSArray.class]&&cached.count){

            NSInteger warmed=0;
            for(NSDictionary *a in cached){
                NSString *path=SafeString(a[@"path"]);
                if(warmed<24){ UIImage *i=LCGIconCached(path); if(i){ LCGCardColor(i,path); warmed++; continue; } }
                LCGIconLoadAsync(path,nil);
            }
            self.allApps=cached; self.loaded=YES; [self applyQuery];
        }
    }
    if(!self.loaded){
        NSMutableArray *list=[NSMutableArray array];
        for(NSDictionary *a in LCGScanApps()) if(SafeString(a[@"folder"]).length)[list addObject:a];
        [list sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y){
            return [SafeStringOr(x[@"name"],@"") localizedStandardCompare:SafeStringOr(y[@"name"],@"")];}];
        self.allApps=list; self.loaded=YES; self.dirSig=LCGDirSignature(); [self applyQuery];
        LCGCacheWrite(LCGColumns(),list);
        return;
    }
    if(self.scanning)return;
    if(!force&&self.loaded){

        static NSTimeInterval lastSched=0;
        if(NSDate.date.timeIntervalSince1970-lastSched>30){ lastSched=NSDate.date.timeIntervalSince1970;
            dispatch_async(dispatch_get_main_queue(),^{ if(self.view.window)[self reloadApps:YES]; });
            return;
        }
    }
    self.scanning=YES;
    NSString *sigAtScan=LCGDirSignature();

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSMutableArray *list=[NSMutableArray array];
        for(NSDictionary *a in LCGScanApps()){
            if(!SafeString(a[@"folder"]).length)continue;
            [list addObject:a];
        }
        [list sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y){
            return [SafeStringOr(x[@"name"],@"") localizedStandardCompare:SafeStringOr(y[@"name"],@"")];}];
        LCGCacheWrite(LCGColumns(),list);
        dispatch_async(dispatch_get_main_queue(),^{
            self.scanning=NO;
            self.dirSig=sigAtScan;
            if(!self.view.window&&!self.parentViewController)return;
            self.allApps=list; self.loaded=YES; [self applyQuery];
            for(NSDictionary *a in list)LCGIconLoadAsync(SafeString(a[@"path"]),nil);
        });
    });
}
- (BOOL)lcgStrictHiding{
    Class u=NSClassFromString(@"LCSharedUtils");
    SEL sel=NSSelectorFromString(@"appGroupID");
    if(u&&[u respondsToSelector:sel]){
        id gid=((id(*)(id,SEL))objc_msgSend)(u,sel);
        if([gid isKindOfClass:NSString.class]&&[gid length]){
            NSUserDefaults *suite=[[NSUserDefaults alloc] initWithSuiteName:gid];
            if(suite)return [suite boolForKey:@"LCStrictHiding"];
        }
    }
    return [UD() boolForKey:@"LCStrictHiding"];
}
- (id)lcgSharedModel{

    NSMutableArray *stack=[NSMutableArray array];
    if(self.parentViewController)[stack addObject:self.parentViewController];
    NSMutableSet *seen=[NSMutableSet set];
    while(stack.count){
        UIViewController *vc=stack.lastObject; [stack removeLastObject];
        if(!vc||[seen containsObject:vc])continue; [seen addObject:vc];
        for(Class c=[vc class];c&&c!=NSObject.class;c=class_getSuperclass(c)){
            unsigned n=0; Ivar *ivs=class_copyIvarList(c,&n);
            for(unsigned i=0;i<n;i++){
                const char *t=ivar_getTypeEncoding(ivs[i]);
                if(!t||t[0]!='@')continue;
                @try{ id v=object_getIvar(vc,ivs[i]);
                    if(v&&[NSStringFromClass([v class]) containsString:@"SharedModel"])return v;
                }@catch(NSException *e){}
            }
            if(ivs)free(ivs);
        }
        for(UIViewController *ch in vc.childViewControllers)if(ch!=self)[stack addObject:ch];
        if(vc.navigationController)for(UIViewController *v in vc.navigationController.viewControllers)
            if(v!=self)[stack addObject:v];
    }
    return nil;
}
- (BOOL)lcgHiddenUnlocked{
    if(_hiddenUnlocked)return YES;
    id m=[self lcgSharedModel];
    @try{ if(m&&[[m valueForKey:@"isHiddenAppUnlocked"] boolValue]){ _hiddenUnlocked=YES; return YES; } }
    @catch(NSException *e){}
    return NO;
}
- (void)unlockHiddenApps{
    if([self lcgHiddenUnlocked]){ [self applyQuery]; return; }

    LAContext *ctx=[LAContext new]; NSError *err=nil;
    void (^done)(BOOL)=^(BOOL ok){
        dispatch_async(dispatch_get_main_queue(),^{
            if(!ok)return;
            self.hiddenUnlocked=YES;
            id m=[self lcgSharedModel];
            @try{ [m setValue:@YES forKey:@"isHiddenAppUnlocked"]; }@catch(NSException *e){}
            [self applyQuery];
        });
    };
    if([ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&err]){
        NSString *reason=NSLocalizedString(@"lc.utils.requireAuthentication",nil);
        if(!reason.length||[reason isEqualToString:@"lc.utils.requireAuthentication"])reason=@"验证身份以显示隐藏的 App";
        [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:reason
            reply:^(BOOL success,NSError *e){ done(success); }];
    }else if(err.code==LAErrorPasscodeNotSet)done(YES);
    else done(NO);
}
- (void)applyQuery{
    NSString *q=[self.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSArray *base=self.allApps?:@[];
    NSArray *order=[UD() objectForKey:@"LCGrid.order"];
    if([order isKindOfClass:NSArray.class]&&order.count&&!q.length){
        NSMutableArray *sorted=[NSMutableArray array];
        NSMutableDictionary *byId=[NSMutableDictionary dictionary];
        for(NSDictionary *a in base)if(SafeString(a[@"bundleId"]))byId[a[@"bundleId"]]=a;
        for(NSString *bid in order)if(byId[bid]){ [sorted addObject:byId[bid]]; [byId removeObjectForKey:bid]; }
        for(NSDictionary *a in base)if(SafeString(a[@"bundleId"])&&byId[a[@"bundleId"]]){ [sorted addObject:a]; [byId removeObjectForKey:a[@"bundleId"]]; }
        for(NSDictionary *a in base)if(!SafeString(a[@"bundleId"]))[sorted addObject:a];
        base=sorted; self.allApps=sorted;
    }
    BOOL unlocked=[self lcgHiddenUnlocked];
    NSMutableArray *visible=[NSMutableArray array],*hidden=[NSMutableArray array];
    for(NSDictionary *a in base){
        BOOL match=!q.length
            ||[SafeStringOr(a[@"name"],@"") localizedCaseInsensitiveContainsString:q]
            ||[SafeStringOr(a[@"bundleId"],@"") localizedCaseInsensitiveContainsString:q];
        if([a[@"hidden"] boolValue]){

            if(!unlocked||match)[hidden addObject:a];
        }else if(match)[visible addObject:a];
    }
    NSMutableArray *display=[NSMutableArray arrayWithArray:visible];

    BOOL strict=[self lcgStrictHiding];
    if(strict){
        if(unlocked){
            [display addObject:@{@"lcgSpecial":@1,@"name":@"隐藏的 App"}];
            if(hidden.count)[display addObjectsFromArray:hidden];
            else [display addObject:@{@"lcgSpecial":@3,@"name":@"在 App 设置中开启「隐藏 App」后，它会出现在这里。"}];
        }
    }else if(hidden.count){
        [display addObject:@{@"lcgSpecial":@1,@"name":@"隐藏的 App"}];
        if(unlocked)[display addObjectsFromArray:hidden];
        else for(NSUInteger i=0;i<hidden.count;i++)[display addObject:@{@"lcgSpecial":@2}];
    }
    self.apps=display;
    _cv.dragInteractionEnabled=!q.length&&!_searchMode;
    NSUInteger count=unlocked?visible.count+hidden.count:visible.count;
    self.footerText=(q.length&&!count)?@"无结果":
        [NSString stringWithFormat:@"共 %lu 个 App",(unsigned long)count];
    [self.cv reloadData];
    if(_searchMode&&!_userScrolledDuringKb){
        CGFloat top=-_cv.contentInset.top;
        if(_cv.contentOffset.y<top)_cv.contentOffset=CGPointMake(0,top);
    }
}
- (NSInteger)collectionView:(UICollectionView*)cv numberOfItemsInSection:(NSInteger)s{
    return (NSInteger)self.apps.count;
}
- (CGSize)collectionView:(UICollectionView*)cv layout:(UICollectionViewLayout*)l referenceSizeForFooterInSection:(NSInteger)s{
    return CGSizeMake(MAX(1,cv.bounds.size.width-36),44);
}
- (UICollectionReusableView*)collectionView:(UICollectionView*)cv viewForSupplementaryElementOfKind:(NSString*)kind atIndexPath:(NSIndexPath*)ip{
    LCGFooterView *v=[cv dequeueReusableSupplementaryViewOfKind:kind withReuseIdentifier:@"foot" forIndexPath:ip];
    v.label.text=self.footerText;
    if(!v.label.gestureRecognizers.count){
        UITapGestureRecognizer *t=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(unlockHiddenApps)];
        t.numberOfTapsRequired=3; [v.label addGestureRecognizer:t];
    }
    return v;
}
- (CGSize)collectionView:(UICollectionView*)cv layout:(UICollectionViewLayout*)l sizeForItemAtIndexPath:(NSIndexPath*)ip{
    if(ip.item<(NSInteger)self.apps.count){
        NSInteger sp=[self.apps[ip.item][@"lcgSpecial"] integerValue];
        if(sp==1)return CGSizeMake(MAX(1,cv.bounds.size.width-36),40);
        if(sp==3)return CGSizeMake(MAX(1,cv.bounds.size.width-36),44);
    }
    NSInteger cols=MAX(2,self.columns);
    if(cv.bounds.size.width<80)return CGSizeMake(1,1);
    CGFloat avail=cv.bounds.size.width-36-(cols-1)*10;
    CGFloat w=floor(avail/cols);
    CGFloat availW=cv.bounds.size.width-36-(cols-1)*10; CGFloat cw=floor(availW/cols); CGFloat h=cols<=2?72:MIN(cw-16,76)+28;
    return CGSizeMake(w,h);
}
- (UICollectionViewCell*)collectionView:(UICollectionView*)cv cellForItemAtIndexPath:(NSIndexPath*)ip{
    LCGCell *cell=[cv dequeueReusableCellWithReuseIdentifier:@"g" forIndexPath:ip];
    NSDictionary *app=ip.item<(NSInteger)self.apps.count?self.apps[ip.item]:@{};
    NSString *bid=SafeString(app[@"bundleId"]), *cf=SafeString(app[@"cfBundleId"]);
    NSDictionary *updates=LCGUpdates();
    NSString *updVer=(bid?updates[bid]:nil)?:(cf?updates[cf]:nil);
    [cell configure:app columns:self.columns updateVersion:updVer];
    return cell;
}
- (void)lcgActivateItemAtIndexPath:(NSIndexPath*)ip{
    if(_searchField.isFirstResponder)[_searchField resignFirstResponder];
    if(!ip||ip.item>=(NSInteger)self.apps.count)return;
    NSDictionary *app=self.apps[ip.item];
    NSInteger sp=[app[@"lcgSpecial"] integerValue];
    NSString *key=sp?[NSString stringWithFormat:@"sp%ld",(long)sp]:(SafeString(app[@"folder"])?:SafeString(app[@"bundleId"]));
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    if(key.length&&[key isEqualToString:_lastLaunchKey]&&now-_lastLaunchTime<1.0)return;
    _lastLaunchKey=key; _lastLaunchTime=now;
    if(sp==2){ [self unlockHiddenApps]; return; }
    if(sp)return;
    LCGLaunch(app);
}
- (void)cellTapped:(UITapGestureRecognizer*)g{
    if(g.state!=UIGestureRecognizerStateEnded)return;
    if(NSDate.date.timeIntervalSince1970-_tapTouchTime>0.45)return;
    NSIndexPath *ip=[_cv indexPathForItemAtPoint:[g locationInView:_cv]];
    LCGCell *cell=ip?(LCGCell*)[_cv cellForItemAtIndexPath:ip]:nil;
    if(cell&&[cell isBadgeTouch:[g locationInView:cell]]){ [cell badgeTapped]; return; }
    [self lcgActivateItemAtIndexPath:ip];
}
- (void)collectionView:(UICollectionView*)cv didSelectItemAtIndexPath:(NSIndexPath*)ip{
    [self lcgActivateItemAtIndexPath:ip];
}

- (NSArray<NSString*>*)lcgTextsInView:(UIView*)root{
    NSMutableArray *texts=[NSMutableArray array];
    NSMutableArray *stack=[NSMutableArray arrayWithObject:root];
    while(stack.count){
        UIView *v=stack.lastObject; [stack removeLastObject];
        for(UIView *sub in v.subviews)[stack addObject:sub];
        if([v isKindOfClass:UILabel.class]&&((UILabel*)v).text.length)[texts addObject:((UILabel*)v).text];
        if(v.accessibilityLabel.length)[texts addObject:v.accessibilityLabel];
    }
    return texts;
}
- (BOOL)lcgBannerVC:(UIViewController*)vc matchesApp:(NSDictionary*)app{
    if(!vc.isViewLoaded)return NO;
    NSArray<NSString*> *texts=[self lcgTextsInView:vc.view];
    if(!texts.count)return NO;
    NSString *joined=[texts componentsJoinedByString:@"\n"];
    for(NSString *k in @[@"bundleId",@"cfBundleId"]){
        NSString *bid=SafeString(app[k]);
        if(bid.length&&[joined containsString:bid])return YES;
    }
    NSString *folder=SafeString(app[@"folder"]);
    if(folder.length&&[joined containsString:folder])return YES;

    NSString *name=SafeString(app[@"name"]),*ver=SafeString(app[@"version"]);
    if(name.length&&ver.length&&[joined containsString:name]&&[joined containsString:ver])return YES;
    return NO;
}
- (UIContextMenuConfiguration*)lcgConfigurationFromBannerVC:(UIViewController*)vc{
    UIContextMenuConfiguration *cfg=nil;
    @try{
        if([vc respondsToSelector:@selector(contextMenuInteraction:configurationForMenuAtLocation:)])
            cfg=[(id<UIContextMenuInteractionDelegate>)vc
                contextMenuInteraction:(UIContextMenuInteraction*)nil
                configurationForMenuAtLocation:CGPointZero];
    }@catch(NSException *e){ LCG_LOG(@"banner cfg exception %@",e); }
    return cfg;
}
- (UIMenu*)lcgMenuFromConfiguration:(UIContextMenuConfiguration*)cfg{
    if(!cfg)return nil;
    id provider=nil;
    @try{ provider=[cfg valueForKey:@"actionProvider"]; }@catch(NSException *e){}
    if(!provider){
        unsigned int n=0; Ivar *ivars=class_copyIvarList(cfg.class,&n);
        for(unsigned int i=0;i<n;i++){
            NSString *name=[NSString stringWithUTF8String:ivar_getName(ivars[i])];
            if([name.lowercaseString containsString:@"actionprovider"]){
                @try{ provider=object_getIvar(cfg,ivars[i]); }@catch(NSException *e){}
                break;
            }
        }
        free(ivars);
    }
    UIMenu *menu=nil;
    @try{ if(provider)menu=((UIMenu*(^)(NSArray*))provider)(@[]); }@catch(NSException *e){}
    return menu;
}

- (UIViewController*)lcgFindBannerVCForApp:(NSDictionary*)app{
    for(id vc in [gLCGBannerVCs copy]?:@[]){
        if([vc isKindOfClass:UIViewController.class]&&[self lcgBannerVC:vc matchesApp:app])
            return vc;
    }

    NSMutableArray *views=[NSMutableArray array];
    for(UIScene *sc in UIApplication.sharedApplication.connectedScenes)
        if([sc isKindOfClass:UIWindowScene.class])
            for(UIWindow *w in ((UIWindowScene*)sc).windows)[views addObject:w];
    NSMutableSet *seen=[NSMutableSet set];
    while(views.count){
        UIView *v=views.lastObject; [views removeLastObject];
        if(v==self.view)continue;
        for(UIView *sub in v.subviews)if(sub!=self.view)[views addObject:sub];
        for(id<UIInteraction> inter in v.interactions){
            if(![inter isKindOfClass:UIContextMenuInteraction.class])continue;
            id d=((UIContextMenuInteraction*)inter).delegate;
            if(!d||d==(id)self||[seen containsObject:d])continue;
            [seen addObject:d];
            if(![NSStringFromClass([d class]) containsString:@"LCAppBannerViewController"])continue;
            LCGRegisterBannerVC(d);
            if([d isKindOfClass:UIViewController.class]&&[self lcgBannerVC:d matchesApp:app])
                return d;
        }
    }
    return nil;
}
- (UIScrollView*)lcgNativeScrollView{
    UIView *host=self.parentViewController.view?:self.view.superview;
    if(!host)return nil;
    UIScrollView *best=nil; CGFloat bestH=0;
    NSMutableArray *stack=[NSMutableArray arrayWithObject:host];
    while(stack.count){
        UIView *v=stack.lastObject; [stack removeLastObject];
        if(v==self.view)continue;
        for(UIView *sub in v.subviews)if(sub!=self.view)[stack addObject:sub];
        if([v isKindOfClass:UIScrollView.class]&&v.bounds.size.height>bestH
           &&v.bounds.size.height>host.bounds.size.height*0.4){
            best=(UIScrollView*)v; bestH=v.bounds.size.height;
        }
    }
    return best;
}

- (UIViewController*)lcgMaterializeBannerVCForApp:(NSDictionary*)app{
    UIScrollView *sv=[self lcgNativeScrollView];
    if(!sv)return nil;
    UIView *host=self.parentViewController.view;
    CGPoint saved=sv.contentOffset;
    CGFloat savedAlpha=sv.alpha; sv.alpha=0;
    CGFloat maxY=MAX(0,sv.contentSize.height-sv.bounds.size.height+sv.adjustedContentInset.bottom);
    CGFloat step=MAX(200,sv.bounds.size.height*0.75);
    for(CGFloat y=-sv.adjustedContentInset.top;;y+=step){
        sv.contentOffset=CGPointMake(saved.x,MIN(y,maxY));
        [host layoutIfNeeded];
        [CATransaction flush];
        UIViewController *vc=[self lcgFindBannerVCForApp:app];
        if(vc){
            _menuScrollView=sv; _menuSavedOffset=saved; _menuSavedAlpha=savedAlpha; _menuScrolledNative=YES;
            LCG_LOG(@"banner materialized at offset %.0f",sv.contentOffset.y);
            return vc;
        }
        if(y>=maxY)break;
    }
    sv.contentOffset=saved; sv.alpha=savedAlpha;
    [host layoutIfNeeded];
    return nil;
}
- (UIContextMenuConfiguration*)collectionView:(UICollectionView*)cv
    contextMenuConfigurationForItemAtIndexPath:(NSIndexPath*)ip point:(CGPoint)pt{
    if(ip.item>=(NSInteger)self.apps.count)return nil;
    NSDictionary *app=self.apps[ip.item];
    if([app[@"lcgSpecial"] integerValue])return nil;
    LCGInstallBannerHook();
    UIViewController *banner=[self lcgFindBannerVCForApp:app]
        ?:[self lcgMaterializeBannerVCForApp:app];
    if(!banner){
        LCG_LOG(@"native banner not found for %@ (registry %lu), no substitute menu",
            SafeString(app[@"folder"]),(unsigned long)(gLCGBannerVCs.count));
        return nil;
    }
    _menuBannerVC=banner;
    UIContextMenuConfiguration *nativeCfg=[self lcgConfigurationFromBannerVC:banner];
    if(!nativeCfg){ LCG_LOG(@"native cfg nil for %@",SafeString(app[@"folder"])); return nil; }
    UIMenu *nativeMenu=[self lcgMenuFromConfiguration:nativeCfg];
    if(nativeMenu){
        return [UIContextMenuConfiguration configurationWithIdentifier:ip previewProvider:nil
            actionProvider:^UIMenu*(NSArray<UIMenuElement*> *suggested){ return nativeMenu; }];
    }

    LCG_LOG(@"using native cfg directly for %@",SafeString(app[@"folder"]));
    return nativeCfg;
}
- (void)collectionView:(UICollectionView*)cv
    contextMenuInteraction:(UIContextMenuInteraction*)interaction
    willEndForConfiguration:(UIContextMenuConfiguration*)cfg animator:(id<UIContextMenuInteractionAnimating>)animator{
    if(_menuScrolledNative&&_menuScrollView){
        UIScrollView *sv=_menuScrollView; CGPoint saved=_menuSavedOffset; CGFloat savedAlpha=_menuSavedAlpha;
        _menuScrolledNative=NO; _menuScrollView=nil;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.6*NSEC_PER_SEC)),
            dispatch_get_main_queue(),^{ sv.contentOffset=saved; sv.alpha=savedAlpha; });
    }
    _menuBannerVC=nil;
}
- (UITargetedPreview*)collectionView:(UICollectionView*)cv
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration*)cfg{
    NSIndexPath *ip=[(id)cfg.identifier isKindOfClass:NSIndexPath.class]?(NSIndexPath*)cfg.identifier:nil;
    UICollectionViewCell *cell=ip?[cv cellForItemAtIndexPath:ip]:nil;
    if(!cell)return nil;
    UIPreviewParameters *p=[UIPreviewParameters new];
    p.backgroundColor=UIColor.clearColor;
    return [[UITargetedPreview alloc] initWithView:cell parameters:p];
}

- (NSArray<UIDragItem*>*)collectionView:(UICollectionView*)cv itemsForBeginningDragSession:(id<UIDragSession>)session
    atIndexPath:(NSIndexPath*)ip{
    if(_query.length||_searchMode||ip.item>=(NSInteger)self.apps.count)return @[];
    if([self.apps[ip.item][@"lcgSpecial"] integerValue])return @[];
    UIDragItem *item=[[UIDragItem alloc] initWithItemProvider:[NSItemProvider new]];
    item.localObject=@(ip.item);
    return @[item];
}
- (BOOL)collectionView:(UICollectionView*)cv canHandleDropSession:(id<UIDropSession>)session{
    return session.localDragSession!=nil;
}
- (UICollectionViewDropProposal*)collectionView:(UICollectionView*)cv dropSessionDidUpdate:(id<UIDropSession>)session
    withDestinationIndexPath:(NSIndexPath*)ip{
    if(!session.localDragSession||_query.length)
        return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationForbidden];
    return [[UICollectionViewDropProposal alloc] initWithDropOperation:UIDropOperationMove
        intent:UICollectionViewDropIntentInsertAtDestinationIndexPath];
}
- (void)collectionView:(UICollectionView*)cv performDropWithCoordinator:(id<UICollectionViewDropCoordinator>)coordinator{
    id<UICollectionViewDropItem> di=coordinator.items.firstObject;
    NSIndexPath *src=di.sourceIndexPath, *dst=coordinator.destinationIndexPath;
    if(!src||!dst||src.item==dst.item||src.item>=(NSInteger)self.apps.count||dst.item>=(NSInteger)self.apps.count)return;
    if([self.apps[src.item][@"lcgSpecial"] integerValue]||[self.apps[dst.item][@"lcgSpecial"] integerValue])return;
    [cv performBatchUpdates:^{ [cv moveItemAtIndexPath:src toIndexPath:dst]; } completion:nil];
    [coordinator dropItem:di.dragItem toItemAtIndexPath:dst];
    [self lcgReorderFromDisplay:src.item toDisplay:dst.item];
}
@end

static const void *kLCGAssoc=&kLCGAssoc;

static UIViewController *LCGFindHost(UIViewController *vc){
    if(!vc||!vc.isViewLoaded||!vc.view.window||vc.view.hidden)return nil;
    if([vc isKindOfClass:LCGVC.class])return nil;
    if([vc isKindOfClass:UITabBarController.class])
        return LCGFindHost(((UITabBarController*)vc).selectedViewController);
    if([vc isKindOfClass:UINavigationController.class]){
        UINavigationController *nav=(UINavigationController*)vc;
        UIViewController *top=nav.topViewController;
        if(!top||nav.viewControllers.count!=1)return nil;
        if(![NSStringFromClass(top.class) containsString:@"HostingController"])return nil;

        NSString *saved=objc_getAssociatedObject(top,(void*)"lcgSavedTitle");
        NSArray<NSString*> *cands=@[top.navigationItem.title?:@"",nav.navigationBar.topItem.title?:@"",
            saved?:@"",top.tabBarItem.title?:@"",nav.tabBarItem.title?:@"",top.title?:@""];
        BOOL ok=NO;
        for(NSString *t in cands){
            if([t isEqualToString:@"App"]||[t isEqualToString:@"Apps"]||
               [t isEqualToString:@"My Apps"]||[t isEqualToString:@"我的应用"]||
               [t isEqualToString:@"我的 App"]){ok=YES;break;}
        }

        if(!ok&&objc_getAssociatedObject(top,kLCGAssoc))ok=YES;
        return ok?top:nil;
    }
    for(UIViewController *child in vc.childViewControllers){
        UIViewController *found=LCGFindHost(child);
        if(found)return found;
    }
    return nil;
}

static CGFloat LCGTopInset(UIView *hostView){

    CGFloat winTop=hostView.window.safeAreaInsets.top;
    if(winTop<1)winTop=54;
    return winTop+52;
}

static void LCGSuppressNative(UIView *hostView,UIView *overlay){
    NSMutableArray *stack=[NSMutableArray arrayWithObject:hostView];
    while(stack.count){
        UIView *v=stack.lastObject;[stack removeLastObject];
        if(v==overlay)continue;
        for(UIView *sub in v.subviews)if(sub!=overlay)[stack addObject:sub];
        if([v isKindOfClass:UISearchBar.class]||[v isKindOfClass:UITextField.class]){

            if(v.alpha!=0){ v.alpha=0; v.userInteractionEnabled=NO;
                objc_setAssociatedObject(v,(void*)"lcgSuppressedSearch",@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            continue;
        }
        if([v isKindOfClass:UIScrollView.class]&&v.bounds.size.height>hostView.bounds.size.height*0.4){
            UIScrollView *sv=(UIScrollView*)v;
            if(sv.alpha==0&&!sv.scrollEnabled)continue;
            sv.scrollEnabled=NO; sv.showsVerticalScrollIndicator=NO;
            objc_setAssociatedObject(sv,(void*)"lcgSuppressed",@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            v.alpha=0; v.userInteractionEnabled=NO;
        }
    }
}
static void LCGRestoreNative(UIView *hostView){
    NSMutableArray *stack=[NSMutableArray arrayWithObject:hostView];
    while(stack.count){
        UIView *v=stack.lastObject;[stack removeLastObject];
        for(UIView *sub in v.subviews)[stack addObject:sub];
        if(objc_getAssociatedObject(v,(void*)"lcgSuppressedSearch")){
            objc_setAssociatedObject(v,(void*)"lcgSuppressedSearch",nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            v.alpha=1; v.userInteractionEnabled=YES;
        }
        if([v isKindOfClass:UIScrollView.class]&&
           objc_getAssociatedObject(v,(void*)"lcgSuppressed")){
            objc_setAssociatedObject(v,(void*)"lcgSuppressed",nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ((UIScrollView*)v).scrollEnabled=YES; v.alpha=1; v.userInteractionEnabled=YES;
        }
    }
}
static BOOL gLCGAttached;
static void LCGDetach(UIViewController *host){
    LCGVC *g=objc_getAssociatedObject(host,kLCGAssoc);
    if(!g)return;
    if(g.searchMode)[g exitSearchMode]; else [g restoreSearchChrome];
    LCGRestoreNative(host.view);
    NSString *savedTitle=objc_getAssociatedObject(host,(void*)"lcgSavedTitle");
    if(savedTitle){ host.navigationItem.title=savedTitle;
        objc_setAssociatedObject(host,(void*)"lcgSavedTitle",nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    UISearchController *savedSC=objc_getAssociatedObject(host,(void*)"lcgSavedSearchController");
    if(savedSC){ host.navigationItem.searchController=savedSC;
        objc_setAssociatedObject(host,(void*)"lcgSavedSearchController",nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    [g willMoveToParentViewController:nil];
    [g.view removeFromSuperview]; [g removeFromParentViewController];
    objc_setAssociatedObject(host,kLCGAssoc,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    gLCGAttached=NO;
    LCG_LOG(@"grid detached");
}

static const void *kLCGTitleRect=(void*)"lcgTitleRect";
static void LCGUpdateNativeTitleRect(UIViewController *host){
    UIView *hv=host.view;

    static const void *kRectStamp=(void*)"lcgTitleRectStamp";
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    NSNumber *stamp=objc_getAssociatedObject(hv,kRectStamp);
    if(stamp&&now-stamp.doubleValue<0.2&&objc_getAssociatedObject(hv,kLCGTitleRect))return;
    objc_setAssociatedObject(hv,kRectStamp,@(now),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat safeTop=hv.window.safeAreaInsets.top; if(safeTop<1)safeTop=54;
    CGFloat W=hv.bounds.size.width;
    CGRect best=CGRectNull; CGFloat bestFont=0; BOOL searchActive=NO;
    NSMutableArray *stack=[NSMutableArray arrayWithObject:hv];
    while(stack.count){
        UIView *v=stack.lastObject; [stack removeLastObject];
        for(UIView *sub in v.subviews)[stack addObject:sub];
        if(v.hidden||v.alpha<0.3)continue;
        if([v isKindOfClass:UITextField.class]||[v isKindOfClass:UISearchBar.class]){
            CGRect f=[hv convertRect:v.bounds fromView:v];
            if(f.origin.y<safeTop+20&&f.size.width>W*0.5)searchActive=YES;
            continue;
        }
        if(![v isKindOfClass:UILabel.class])continue;
        UILabel *lb=(UILabel*)v; NSString *t=lb.text?:@"";
        if(!([t isEqualToString:@"App"]||[t isEqualToString:@"Apps"]||
             [t isEqualToString:@"My Apps"]||[t isEqualToString:@"我的应用"]||
             [t isEqualToString:@"我的 App"]))continue;
        CGRect f=[hv convertRect:lb.bounds fromView:lb];
        if(f.size.width<24||f.size.width>180||f.size.height<16||f.size.height>70)continue;
        if(f.origin.y<safeTop-12||f.origin.y>safeTop+140)continue;
        BOOL left=f.origin.x<90;
        BOOL center=fabs(CGRectGetMidX(f)-W/2)<70;
        if(!left&&!center)continue;
        CGFloat fs=lb.font.pointSize;
        if(fs>bestFont){ bestFont=fs; best=f; }
    }
    if(searchActive){ objc_setAssociatedObject(hv,kLCGTitleRect,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC); return; }
    if(CGRectIsNull(best)){

        UIScrollView *native=nil;
        NSMutableArray *st=[NSMutableArray arrayWithObject:hv];
        while(st.count){ UIView *v=st.lastObject; [st removeLastObject];
            for(UIView *sub in v.subviews)[st addObject:sub];
            if([v isKindOfClass:UIScrollView.class]&&v.bounds.size.height>hv.bounds.size.height*0.4)
                native=(UIScrollView*)v;
        }
        CGFloat scrolled=native?(native.contentOffset.y+native.adjustedContentInset.top):0;
        best=(scrolled<24)?CGRectMake(16,safeTop+54,92,44)
                          :CGRectMake(W/2-32,safeTop+8,64,36);
    }
    objc_setAssociatedObject(hv,kLCGTitleRect,[NSValue valueWithCGRect:CGRectInset(best,-8,-8)],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@interface LCGPickerTarget : NSObject <UIGestureRecognizerDelegate,UIImagePickerControllerDelegate,UINavigationControllerDelegate>
+ (instancetype)shared; - (void)show:(UIGestureRecognizer*)g; @end
@implementation LCGPickerTarget
+ (instancetype)shared{ static id o; static dispatch_once_t once; dispatch_once(&once,^{o=[self new];}); return o; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldReceiveTouch:(UITouch*)touch{
    if(LCGColumns()>1)return NO;
    NSValue *v=objc_getAssociatedObject(g.view,kLCGTitleRect);
    if(!v)return NO;
    return CGRectContainsPoint([v CGRectValue],[touch locationInView:g.view]);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other{ return YES; }
- (UIViewController*)topVC{
    UIViewController *host=KeyWindow().rootViewController;
    while(host.presentedViewController)host=host.presentedViewController;
    return host;
}
- (NSString*)wallpaperPath{ return [LCGDocuments() stringByAppendingPathComponent:@"LCGridWallpaper.jpg"]; }
- (void)show:(UIGestureRecognizer*)g{
    if(g.state!=UIGestureRecognizerStateBegan)return;
    UIViewController *host=[self topVC];
    NSValue *v=objc_getAssociatedObject(g.view,kLCGTitleRect);
    CGRect anchor=v?[v CGRectValue]:CGRectMake(16,100,92,44);
    __weak typeof(self) ws=self;
    LCGPresentSettings(host,g.view,anchor,^{
        UIImagePickerController *pc=[UIImagePickerController new];
        pc.sourceType=UIImagePickerControllerSourceTypePhotoLibrary; pc.delegate=ws;
        [[ws topVC] presentViewController:pc animated:YES completion:nil];
    },[NSFileManager.defaultManager fileExistsAtPath:[self wallpaperPath]]?^{
        [NSFileManager.defaultManager removeItemAtPath:[ws wallpaperPath] error:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCGChanged" object:nil];
    }:nil,^{
        [UD() removeObjectForKey:@"LCGrid.order"];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCGRefreshApps" object:nil userInfo:@{@"force":@YES}];
    });
}
- (void)imagePickerController:(UIImagePickerController*)pc didFinishPickingMediaWithInfo:(NSDictionary*)info{
    UIImage *img=info[UIImagePickerControllerOriginalImage];
    [pc dismissViewControllerAnimated:YES completion:nil];
    if(!img)return;
    CGFloat maxW=900;
    if(img.size.width>maxW){
        CGSize sz=CGSizeMake(maxW,img.size.height*maxW/img.size.width);
        UIGraphicsBeginImageContextWithOptions(sz,YES,1);
        [img drawInRect:CGRectMake(0,0,sz.width,sz.height)];
        img=UIGraphicsGetImageFromCurrentImageContext(); UIGraphicsEndImageContext();
    }
    [UIImageJPEGRepresentation(img,0.85) writeToFile:[self wallpaperPath] atomically:YES];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCGChanged" object:nil];
}
- (void)imagePickerControllerDidCancel:(UIImagePickerController*)pc{ [pc dismissViewControllerAnimated:YES completion:nil]; }
@end
static void LCGTick(void){
    @try{
        if(UIApplication.sharedApplication.applicationState==UIApplicationStateBackground)return;
        NSInteger cols=LCGColumns();
        for(UIScene *scene in UIApplication.sharedApplication.connectedScenes){
            if(![scene isKindOfClass:UIWindowScene.class])continue;
            if(scene.activationState==UISceneActivationStateBackground||
               scene.activationState==UISceneActivationStateUnattached)continue;
            for(UIWindow *w in ((UIWindowScene*)scene).windows){
                if(w.hidden||w.alpha<0.01||w.windowLevel!=UIWindowLevelNormal)continue;
                UIViewController *host=LCGFindHost(w.rootViewController);
                if(!host)continue;
                if(cols<=1){ LCGDetach(host);
                    if(!objc_getAssociatedObject(host.view,(void*)"lcgTitleLongPress")){
                        objc_setAssociatedObject(host.view,(void*)"lcgTitleLongPress",@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        UILongPressGestureRecognizer *lp=[[UILongPressGestureRecognizer alloc] initWithTarget:LCGPickerTarget.shared action:@selector(show:)];
                        lp.minimumPressDuration=0.45; lp.allowableMovement=12;
                        lp.cancelsTouchesInView=NO; lp.delegate=LCGPickerTarget.shared;
                        [host.view addGestureRecognizer:lp];
                    }
                    LCGUpdateNativeTitleRect(host);
                    continue; }

                BOOL foreign=NO;
                for(UIViewController *child in host.childViewControllers){
                    NSString *cn=NSStringFromClass(child.class);
                    if(![child isKindOfClass:LCGVC.class]&&([cn containsString:@"Theme"]||[cn containsString:@"GridLayout"])){foreign=YES;break;}
                }
                if(foreign){ LCGDetach(host); continue; }
                LCGVC *g=objc_getAssociatedObject(host,kLCGAssoc);
                if(g&&g.view.superview!=host.view){ LCGDetach(host); g=nil; }
                if(!g){
                    g=[LCGVC new];
                    g.view.frame=host.view.bounds;
                    g.view.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
                    [host addChildViewController:g];
                    [host.view addSubview:g.view];
                    [g didMoveToParentViewController:host];
                    objc_setAssociatedObject(host,kLCGAssoc,g,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [g reloadApps:NO];
                    gLCGAttached=YES;
                    LCG_LOG(@"grid attached cols=%ld",(long)cols);
                }

                static const void *kTopKey=(void*)"lcgTopV9";
                NSDictionary *cachedTop=objc_getAssociatedObject(host,kTopKey);
                CGFloat top;
                if(cachedTop&&[cachedTop[@"top"] doubleValue]>50&&CGSizeEqualToSize([cachedTop[@"size"] CGSizeValue],host.view.bounds.size))
                    top=[cachedTop[@"top"] doubleValue];
                else{
                    top=LCGTopInset(host.view);
                    objc_setAssociatedObject(host,kTopKey,
                        @{@"size":[NSValue valueWithCGSize:host.view.bounds.size],@"top":@(top)},
                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                (void)top;
                CGRect frame=host.view.bounds;
                if(!CGRectEqualToRect(g.view.frame,frame))g.view.frame=frame;
                if(host.navigationItem.searchController){
                    if(!objc_getAssociatedObject(host,(void*)"lcgSavedSearchController"))
                        objc_setAssociatedObject(host,(void*)"lcgSavedSearchController",
                            host.navigationItem.searchController,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [host.navigationItem.searchController setActive:NO];
                    host.navigationItem.searchController=nil;
                }

                if(host.navigationItem.title.length){
                    if(!objc_getAssociatedObject(host,(void*)"lcgSavedTitle"))
                        objc_setAssociatedObject(host,(void*)"lcgSavedTitle",host.navigationItem.title,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    host.navigationItem.title=nil;
                }

                static NSTimeInterval lastSuppress=0;
                if(NSDate.date.timeIntervalSince1970-lastSuppress>12||g.view.tag!=777){
                    g.view.tag=777;
                    lastSuppress=NSDate.date.timeIntervalSince1970;
                    LCGSuppressNative(host.view,g.view);
                }
                if(host.view.subviews.lastObject!=g.view)[host.view bringSubviewToFront:g.view];
                if(g.columns!=cols)[g applyColumns];
                [g checkAppsChanged];
                if(g.searchMode)[g enforceSearchChrome];
            }
        }
    }@catch(NSException *e){ LCG_LOG(@"grid tick exception: %@",e); }
}
static void LCGInstallLayoutHook(Class cls);
static void (*LCGOrigWillAppear)(id,SEL,BOOL);
static void LCGWillAppear(id self_,SEL _cmd,BOOL animated){
    LCGOrigWillAppear(self_,_cmd,animated);

    if([NSStringFromClass([self_ class]) containsString:@"HostingController"]){
        LCGInstallLayoutHook([self_ class]);
        LCGTick();
    }
}
static void (*LCGOrigDidLayout)(id,SEL);
static void LCGDidLayout(id self_,SEL _cmd){
    LCGOrigDidLayout(self_,_cmd);

    static NSTimeInterval last=0;
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    if(gLCGAttached&&now-last<2.0)return;
    last=now;
    LCGTick();
}
static void LCGInstallLayoutHook(Class cls){
    static NSMutableSet *done; static dispatch_once_t once;
    dispatch_once(&once,^{done=[NSMutableSet set];});
    NSString *name=NSStringFromClass(cls);
    @synchronized(done){ if([done containsObject:name])return; [done addObject:name]; }
    Method m=class_getInstanceMethod(cls,@selector(viewDidLayoutSubviews));
    if(!m)return;

    if(class_getMethodImplementation(cls,@selector(viewDidLayoutSubviews))==
       class_getMethodImplementation(UIViewController.class,@selector(viewDidLayoutSubviews))){
        class_addMethod(cls,@selector(viewDidLayoutSubviews),(IMP)LCGDidLayout,"v@:");
        LCGOrigDidLayout=(void*)class_getMethodImplementation(UIViewController.class,@selector(viewDidLayoutSubviews));
    }else{
        LCGOrigDidLayout=(void*)method_getImplementation(m);
        method_setImplementation(m,(IMP)LCGDidLayout);
    }
}
static void LCGInstallLifecycleHook(void){
    static dispatch_once_t once; dispatch_once(&once,^{
        Method m=class_getInstanceMethod(UIViewController.class,@selector(viewWillAppear:));
        LCGOrigWillAppear=(void*)method_getImplementation(m);
        method_setImplementation(m,(IMP)LCGWillAppear);
    });
}
static void LCGStart(void){
    static dispatch_once_t once;
    dispatch_once(&once,^{
        LCGInstallLifecycleHook();
        LCGInstallBannerHook();
        LCGColumns();
        LCGCacheRead();
        LCGTick();
        for(double d=0.016;d<1.0;d+=0.05)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(d*NSEC_PER_SEC)),
                dispatch_get_main_queue(),^{LCGTick();});

        NSTimer *t=[NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer){
            LCGTick();
        }];
        t.tolerance=0.5;
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCGChanged"
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            LCGTick();

            UIWindow *w=KeyWindow();
            UIViewController *host=w?LCGFindHost(w.rootViewController):nil;
            LCGVC *g=host?objc_getAssociatedObject(host,kLCGAssoc):nil;
            if(g)[g applyColumns];
        }];

        [NSNotificationCenter.defaultCenter addObserverForName:UITextFieldTextDidChangeNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            UITextField *tf=n.object;
            if(![tf isKindOfClass:UITextField.class])return;
            NSString *ph=tf.placeholder?:@"";
            if(![ph containsString:@"搜索"]&&![ph localizedCaseInsensitiveContainsString:@"search"])return;
            UIWindow *w=KeyWindow();
            UIViewController *host=w?LCGFindHost(w.rootViewController):nil;
            LCGVC *g=host?objc_getAssociatedObject(host,kLCGAssoc):nil;
            if(g&&tf!=g.searchField){ g.query=tf.text?:@""; [g applyQuery]; }
        }];

        for(NSString *dir in LCGAppDirs()){
            int fd=open(dir.fileSystemRepresentation,O_EVTONLY);
            if(fd<0)continue;
            dispatch_source_t src=dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE,fd,
                DISPATCH_VNODE_WRITE|DISPATCH_VNODE_DELETE|DISPATCH_VNODE_RENAME,
                dispatch_get_main_queue());
            dispatch_source_set_event_handler(src,^{
                static NSTimeInterval lastFire=0;
                NSTimeInterval now=NSDate.date.timeIntervalSince1970;
                if(now-lastFire<0.3)return; lastFire=now;
                [NSNotificationCenter.defaultCenter postNotificationName:@"LCGRefreshApps" object:nil];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),
                    dispatch_get_main_queue(),^{
                    [NSNotificationCenter.defaultCenter postNotificationName:@"LCGRefreshApps" object:nil];});
            });
            dispatch_source_set_cancel_handler(src,^{ close(fd); });
            dispatch_resume(src);
        }
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCGRefreshApps" object:nil];
        }];
        LCG_LOG(@"grid watcher started cols=%ld",(long)LCGColumns());
    });
}

__attribute__((constructor)) static void LCGInit(void){
    @try{
        NSString *bid=NSBundle.mainBundle.bundleIdentifier?:@"";

        if([bid containsString:@"sidestore"]||[bid containsString:@"SideStore"])return;
        SEL gi=NSSelectorFromString(@"guestAppInfo");
        if([NSUserDefaults respondsToSelector:gi]&&((id(*)(id,SEL))[NSUserDefaults methodForSelector:gi])(NSUserDefaults.class,gi))return;
        SEL ss=NSSelectorFromString(@"isSideStore");
        if([NSUserDefaults respondsToSelector:ss]&&((BOOL(*)(id,SEL))[NSUserDefaults methodForSelector:ss])(NSUserDefaults.class,ss))return;
        if([NSBundle.mainBundle.bundlePath containsString:@".appex"])return;
        LCGInstallLifecycleHook();
        LCGInstallBannerHook();
        dispatch_async(dispatch_get_main_queue(),^{ LCGStart(); });
    }@catch(NSException *e){}
}

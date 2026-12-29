// LCGrid — LiveContainer App 排列插件
// constructor 装生命周期 hook，宿主 viewWillAppear/viewDidLayoutSubviews
// 同帧挂载覆盖层、直接读 Applications 目录、禁自动 contentInset 安全区
// 叠加，杀后台秒加载。1-6 列、图标色卡片、原生式搜索（默认隐藏下拉
// 展开、点按上移顶部带 X）。长按 App 标题改列数。
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <ImageIO/ImageIO.h>
#import <fcntl.h>
#import <unistd.h>
static NSString *SafeString(id v){return [v isKindOfClass:NSString.class]?v:([v isKindOfClass:NSNumber.class]?[v stringValue]:nil);}
static NSString *SafeStringOr(id v,NSString *d){return SafeString(v)?:d;}
static NSInteger IntOr(id v,NSInteger d){return [v isKindOfClass:NSNumber.class]?[v integerValue]:d;}
static NSArray *SafeArray(id v){return [v isKindOfClass:NSArray.class]?v:@[];}
static NSUserDefaults *UD(void){return NSUserDefaults.standardUserDefaults;}
#define LCG_LOG(...) NSLog(@"[LCGrid] " __VA_ARGS__)
@interface NSUserDefaults (LCGridAccess)
+ (NSString *)lcAppGroupPath;
@end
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
// 直接读 Applications 目录
static NSArray<NSDictionary*> *LCGScanApps(void){
    NSMutableArray *apps=[NSMutableArray array]; NSMutableArray *dirs=[NSMutableArray array];
    NSString *docs=LCGDocuments();
    if(docs)[dirs addObject:[docs stringByAppendingPathComponent:@"Applications"]];
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]?NSUserDefaults.lcAppGroupPath:nil;
    if(group.length)[dirs addObject:[group stringByAppendingPathComponent:@"LiveContainer/Applications"]];
    NSMutableSet *seen=[NSMutableSet set];
    for(NSString *dir in dirs){
        for(NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]?:@[]){
            if(![name hasSuffix:@".app"])continue;
            NSString *appPath=[dir stringByAppendingPathComponent:name];
            NSDictionary *info=[NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"Info.plist"]];
            NSDictionary *lcInfo=[NSDictionary dictionaryWithContentsOfFile:[appPath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
            if(!info)continue;
            NSString *bid=SafeString(lcInfo[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"LCOrignalBundleIdentifier"])?:SafeString(info[@"CFBundleIdentifier"]);
            NSString *ver=SafeString(info[@"CFBundleShortVersionString"])?:SafeString(info[@"CFBundleVersion"]);
            NSString *disp=SafeString(info[@"CFBundleDisplayName"])?:SafeString(info[@"CFBundleName"])?:[name stringByDeletingPathExtension];
            if(!bid||!ver||[seen containsObject:bid])continue;
            [seen addObject:bid];
            [apps addObject:@{@"bundleId":bid,@"cfBundleId":SafeString(info[@"CFBundleIdentifier"])?:bid,
                @"version":ver,@"name":disp,@"path":appPath,@"folder":name,
                @"hidden":@([info[@"isHidden"] boolValue]||[lcInfo[@"isHidden"] boolValue]),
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
// 目录签名:只列名+修改时间不读 plist,便宜;新装/卸载/覆盖装都会变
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
// 更新标签数据:读更新检测插件的缓存(同进程 UD + 共享表文件),bundleId->最新版本。
// 只读不写,不依赖对方插件在不在;没有数据就没有标签。
static NSDictionary<NSString*,NSString*> *gLCGUpdates=nil;
static NSTimeInterval gLCGUpdatesStamp=0;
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
    if(gLCGUpdates&&stamp<=gLCGUpdatesStamp)return gLCGUpdates;
    NSMutableDictionary *out=[NSMutableDictionary dictionary];
    NSMutableArray *lists=[NSMutableArray array];
    id ud=[UD() objectForKey:@"LCUC.cachedUpdates"];
    if([ud isKindOfClass:NSArray.class])[lists addObject:ud];
    for(NSString *path in paths){
        NSDictionary *d=[NSDictionary dictionaryWithContentsOfFile:path];
        id v=[d isKindOfClass:NSDictionary.class]?d[@"LCUC.cachedUpdates"]:nil;
        if([v isKindOfClass:NSArray.class])[lists addObject:v];
    }
    for(NSArray *list in lists)for(id e in list){
        if(![e isKindOfClass:NSDictionary.class])continue;
        NSString *bid=SafeString(e[@"bundleId"]);
        if(bid.length&&!out[bid])out[bid]=SafeString(e[@"latestVersion"])?:@"";
    }
    gLCGUpdates=[out copy]; gLCGUpdatesStamp=stamp;
    return gLCGUpdates;
}
static NSInteger LCGUpdateBadgeStyle(void){ // 0红点 1版本号,与更新检测插件设置同口径
    id v=[UD() objectForKey:@"LCUC.badgeStyle"];
    return [v isKindOfClass:NSNumber.class]?MAX(0,MIN(1,[v integerValue])):0;
}

static NSString *const kGridColumns=@"LCGrid.columns";
// 设置缓存:内存值+落盘文件,启动先读缓存立即生效,不等插件全量加载/扫描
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
            for(NSString *k in @[@"name",@"version",@"bundleId",@"cfBundleId",@"path",@"folder",@"container"])
                if(a[k])s[k]=a[k];
            [slim addObject:s];
        }
        d[@"apps"]=slim;
    }else if(LCGCacheRead()[@"apps"])d[@"apps"]=LCGCacheRead()[@"apps"];
    gLCGCache=[d copy]; // 内存缓存同步更新,重挂覆盖层不读到旧列表
    static dispatch_queue_t wq; static dispatch_once_t once;
    dispatch_once(&once,^{wq=dispatch_queue_create("lcgrid.cache",DISPATCH_QUEUE_SERIAL);});
    dispatch_async(wq,^{ [d writeToFile:p atomically:YES]; }); // 串行写,防旧写覆盖新写
}
static NSInteger LCGColumns(void){
    if(gGridColsCache>=1&&gGridColsCache<=6)return gGridColsCache;
    NSInteger v=IntOr(LCGCacheRead()[@"cols"],0);
    if(v<1||v>6)v=IntOr([UD() objectForKey:kGridColumns],0);
    if(v<1||v>6)v=2; // 默认2列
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

// ---------- 图标（LC 生成的 LCAppIcon 优先，异步加载+缓存，滚动不卡） ----------
static NSCache<NSString*,UIImage*> *LCGIconCache(void){
    static NSCache *c; static dispatch_once_t once;
    dispatch_once(&once,^{c=[NSCache new]; c.countLimit=160;});
    return c;
}
static UIColor *LCGCardColor(UIImage *icon,NSString *seed);
static BOOL LCGDark(void){
    @try{ return UITraitCollection.currentTraitCollection.userInterfaceStyle==UIUserInterfaceStyleDark; }@catch(NSException *e){ return NO; }
}
static NSString *LCGIconDiskDir(void){
    NSString *docs=LCGDocuments(); if(!docs)return nil;
    NSString *dir=[docs stringByAppendingPathComponent:@"LCGIcons"];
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
// 源图标文件(按深浅优先)+其 mtime/size 进缓存名:图标更新自动失效,不串图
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
// ImageIO 缩略图:直接从文件解出 <=228px 并立即解码,不先载 1024 原图再 UIGraphics 重绘
// (旧路径每图标数十ms,冷启动 7 个图标蓝占位半秒、滚动赋值掉帧的主因)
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
static UIImage *LCGIconSync(NSString *appPath){
    if(!appPath.length)return nil;
    BOOL dark=LCGDark();
    NSString *key=[NSString stringWithFormat:@"%@|%d",appPath,dark?1:0];
    UIImage *hit=[LCGIconCache() objectForKey:key];
    if(hit)return hit;
    NSString *disk=nil;
    NSString *src=LCGIconSource(appPath,dark,&disk);
    if(!src)return nil;
    // 1) 磁盘预解码缓存(228px PNG):冷启动同步读也只要约1ms,首帧即真图标无蓝占位
    if(disk){
        UIImage *img=LCGDecodeThumb(disk);
        if(img){ [LCGIconCache() setObject:img forKey:key]; return img; }
    }
    // 2) 源图缩略解码,顺手落盘,下次杀后台直接命中上面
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
// 只查内存+磁盘缓存(不解源图):configure 首帧用,命中即真图标
static UIImage *LCGIconCached(NSString *appPath){
    if(!appPath.length)return nil;
    BOOL dark=LCGDark();
    NSString *key=[NSString stringWithFormat:@"%@|%d",appPath,dark?1:0];
    UIImage *hit=[LCGIconCache() objectForKey:key];
    if(hit)return hit;
    NSString *disk=nil;
    if(!LCGIconSource(appPath,dark,&disk)||!disk)return nil;
    UIImage *img=LCGDecodeThumb(disk);
    if(img)[LCGIconCache() setObject:img forKey:key];
    return img;
}
// 只查内存(滚动 configure 用,绝不在主线程读盘/解码)
static UIImage *LCGIconMemory(NSString *appPath){
    if(!appPath.length)return nil;
    return [LCGIconCache() objectForKey:[NSString stringWithFormat:@"%@|%d",appPath,LCGDark()?1:0]];
}
// 图标异步加载去重:configure/prefetch/预热共用,同一图标只解一次
static void LCGIconLoadAsync(NSString *path,void(^done)(UIImage*)){
    if(!path.length){ if(done)done(nil); return; }
    static NSMutableSet *loading; static NSMutableDictionary *waiters; static dispatch_once_t once;
    dispatch_once(&once,^{loading=[NSMutableSet set]; waiters=[NSMutableDictionary dictionary];});
    @synchronized(loading){
        if([loading containsObject:path]){
            if(done){ NSMutableArray *w=waiters[path]?:[NSMutableArray array]; [w addObject:[done copy]]; waiters[path]=w; }
            return;
        }
        [loading addObject:path];
        if(done)waiters[path]=[NSMutableArray arrayWithObject:[done copy]];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        UIImage *img=LCGIconSync(path);
        if(img)LCGCardColor(img,path); // 卡片底色也后台算好,configure 不在主线程算
        NSArray *ws;
        @synchronized(loading){ [loading removeObject:path]; ws=waiters[path]; [waiters removeObjectForKey:path]; }
        if(ws.count)dispatch_async(dispatch_get_main_queue(),^{ for(void(^b)(UIImage*) in ws)b(img); });
    });
}
// 卡片底色：图标平均色与系统背景混合（浅色 pastel / 深色压暗）
static NSCache<NSString*,UIColor*> *LCGColorCache(void){
    static NSCache *c; static dispatch_once_t once;
    dispatch_once(&once,^{c=[NSCache new]; c.countLimit=160;});
    return c;
}
static UIColor *LCGCardColor(UIImage *icon,NSString *seed){
    NSCache<NSString*,UIColor*> *cache=LCGColorCache();
    BOOL dark=NO;
    @try{ dark=(UITraitCollection.currentTraitCollection.userInterfaceStyle==UIUserInterfaceStyleDark); }@catch(NSException *e){}
    NSString *key=[NSString stringWithFormat:@"%@|%d",seed?:@"",dark?1:0];
    UIColor *hit=[cache objectForKey:key]; if(hit&&icon)return hit;
    CGFloat r=0.6,g=0.6,b=0.65;
    if(icon){
        CGImageRef cg=icon.CGImage;
        if(cg){
            uint8_t px[4]={0,0,0,0};
            CGColorSpaceRef cs=CGColorSpaceCreateDeviceRGB();
            CGContextRef ctx=CGBitmapContextCreate(px,1,1,8,4,cs,
                (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            if(ctx){CGContextDrawImage(ctx,CGRectMake(0,0,1,1),cg);
                r=px[0]/255.0; g=px[1]/255.0; b=px[2]/255.0; CGContextRelease(ctx);}
            CGColorSpaceRelease(cs);
        }
    }
    UIColor *avg=[UIColor colorWithRed:r green:g blue:b alpha:1];
    CGFloat h=0,sat=0,bri=0,a=1; [avg getHue:&h saturation:&sat brightness:&bri alpha:&a];
    UIColor *c;
    if(dark){
        // 同原生暗色卡片:保留图标色相,饱和度抬升,亮度保底不发黑;无彩色图标用系统深灰
        if(sat<0.12) c=[UIColor colorWithWhite:0.17 alpha:1];
        else c=[UIColor colorWithHue:h saturation:MIN(0.65,MAX(0.35,sat)) brightness:0.30 alpha:1];
    }else{
        if(sat<0.12) c=[UIColor colorWithWhite:(bri<0.25?0.62:0.93) alpha:1]; // 黑图标用原生灰底
        else c=[UIColor colorWithHue:h saturation:MIN(0.35,MAX(0.15,sat*0.6)) brightness:0.94 alpha:1];
    }
    if(icon)[cache setObject:c forKey:key]; // 无图标时算出的近白底绝不缓存,否则明亮模式背景永久变白
    return c;
}
static UIColor *LCGCardColorCached(NSString *seed){
    BOOL dark=NO;
    @try{ dark=(UITraitCollection.currentTraitCollection.userInterfaceStyle==UIUserInterfaceStyleDark); }@catch(NSException *e){}
    return [LCGColorCache() objectForKey:[NSString stringWithFormat:@"%@|%d",seed?:@"",dark?1:0]];
}

// ---------- 启动（原生 livecontainer-launch scheme） ----------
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

// ---------- 卡片 ----------
@interface LCGCell : UICollectionViewCell
@property UIImageView *iconView; @property UILabel *nameLabel,*verLabel,*updLabel; @property UIView *dot;
@property NSString *appPath; @property NSInteger cols; @property NSInteger laidOutCols; @property UIColor *previewColor;
- (void)configure:(NSDictionary*)app columns:(NSInteger)cols updateVersion:(NSString*)updVer;
@end
@implementation LCGCell
- (void)layoutSubviews{
    [super layoutSubviews];
    CGFloat W=self.bounds.size.width,H=self.bounds.size.height;
    if(W<10||H<10)return;
    BOOL colsChanged=self.laidOutCols!=self.cols; self.laidOutCols=self.cols;
    if(self.cols<=2){ // 横向卡片：图标左、名称+版本右
        CGFloat s=MIN(48,H-20);
        self.iconView.frame=CGRectMake(14,(H-s)/2,s,s);
        CGFloat tx=14+s+12, tw=W-tx-10;
        if(colsChanged){ // 字体/对齐只在列数变化时设,滚动复用不再反复触发布局
            self.nameLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
            self.nameLabel.textAlignment=NSTextAlignmentLeft; self.nameLabel.numberOfLines=1;
            self.verLabel.font=[UIFont systemFontOfSize:13];
            self.verLabel.textAlignment=NSTextAlignmentLeft;
            self.iconView.layer.cornerRadius=14;
        }
        self.nameLabel.frame=CGRectMake(tx,H/2-24,tw,24);
        self.verLabel.frame=CGRectMake(tx,H/2+2,tw,20);
    }else{ // 3-6 列:iOS 主屏风格,仅图标+下方名称,无卡片底/版本
        self.verLabel.hidden=YES;
        CGFloat s=MIN(W-16,H-30); s=MAX(36,s);
        self.iconView.layer.cornerRadius=s*0.225;
        self.iconView.frame=CGRectMake((W-s)/2,2,s,s);
        if(colsChanged){
            self.nameLabel.font=[UIFont systemFontOfSize:self.cols<=4?13:11];
            self.nameLabel.textColor=UIColor.labelColor;
            self.nameLabel.textAlignment=NSTextAlignmentCenter; self.nameLabel.numberOfLines=1;
        }
        self.nameLabel.frame=CGRectMake(0,4+s,W,18);
    }
    if(self.cols<=2)self.verLabel.hidden=NO;
    self.dot.frame=CGRectMake(W-16,8,10,10);
    [self.updLabel sizeToFit];
    CGFloat uw=self.updLabel.bounds.size.width+12;
    self.updLabel.frame=CGRectMake(W-uw-6,6,uw,16);
}
- (instancetype)initWithFrame:(CGRect)f{
    if((self=[super initWithFrame:f])){
        self.contentView.layer.cornerRadius=20;
        self.contentView.layer.cornerCurve=kCACornerCurveContinuous;
        // 不开 shouldRasterize/多重 clipsToBounds:复用时反复离屏光栅+三层裁剪是滚动掉帧源;
        // contentView 圆角背景本身即圆角,子视图都在界内无需裁剪
        self.layer.cornerRadius=20; self.layer.cornerCurve=kCACornerCurveContinuous;
        self.backgroundColor=UIColor.clearColor;
        UIView *sel=[UIView new]; sel.backgroundColor=UIColor.clearColor;
        self.selectedBackgroundView=sel;
        _iconView=[UIImageView new]; _iconView.contentMode=UIViewContentModeScaleAspectFit;
        _iconView.layer.cornerRadius=14; _iconView.layer.cornerCurve=kCACornerCurveContinuous;
        _iconView.clipsToBounds=YES;
        _nameLabel=[UILabel new]; _nameLabel.lineBreakMode=NSLineBreakByTruncatingTail; _nameLabel.opaque=NO;
        _verLabel=[UILabel new]; _verLabel.lineBreakMode=NSLineBreakByTruncatingTail; _verLabel.opaque=NO;
        _dot=[UIView new]; _dot.backgroundColor=UIColor.systemRedColor;
        _dot.layer.cornerRadius=5; _dot.hidden=YES;
        _updLabel=[UILabel new]; _updLabel.hidden=YES;
        _updLabel.font=[UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        _updLabel.textColor=UIColor.whiteColor; _updLabel.textAlignment=NSTextAlignmentCenter;
        _updLabel.backgroundColor=UIColor.systemRedColor;
        _updLabel.layer.cornerRadius=8; _updLabel.layer.cornerCurve=kCACornerCurveContinuous;
        _updLabel.clipsToBounds=YES;
        for(UIView *v in @[_iconView,_nameLabel,_verLabel,_dot,_updLabel])[self.contentView addSubview:v];
    }
    return self;
}
- (void)setHighlighted:(BOOL)h{
    [super setHighlighted:h];
    self.contentView.alpha=h?0.82:1.0; // 原生按压变暗反馈
}
- (void)configure:(NSDictionary*)app columns:(NSInteger)cols updateVersion:(NSString*)updVer{
    self.cols=cols;
    self.appPath=SafeString(app[@"path"]);
    UIImage *icon=LCGIconMemory(self.appPath); // 只查内存:滚动中不在主线程读盘解码(首屏已预热)
    self.iconView.image=icon;
    self.iconView.backgroundColor=icon?UIColor.clearColor:UIColor.tertiarySystemFillColor; // 中性灰占位,不再蓝 app.fill
    if(!icon&&self.appPath.length){
        NSString *path=self.appPath;
        LCGIconLoadAsync(path,^(UIImage *img){
            if(img&&[self.appPath isEqualToString:path]){ self.iconView.image=img; self.iconView.backgroundColor=UIColor.clearColor;
                if(self.cols<=2){ UIColor *c=LCGCardColorCached(path)?:LCGCardColor(img,path); self.previewColor=c; self.contentView.backgroundColor=c; } }
        });
    }
    UIColor *cc=cols<=2?LCGCardColorCached(self.appPath):nil;
    self.previewColor=cc?:UIColor.systemBackgroundColor;
    self.contentView.backgroundColor=cols<=2?(cc?:UIColor.tertiarySystemFillColor):UIColor.clearColor;
    self.backgroundColor=UIColor.clearColor; // 只画 contentView 一层圆角底,不双层渲染
    if(cols<=2&&icon&&!cc){ NSString *path=self.appPath; // 底色后台算,算好再染
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
            UIColor *c=LCGCardColor(icon,path);
            dispatch_async(dispatch_get_main_queue(),^{
                if([self.appPath isEqualToString:path]&&self.cols<=2){
                    self.previewColor=c; self.contentView.backgroundColor=c; }});
        });
    }
    self.layer.cornerRadius=cols<=2?20:18;
    self.contentView.layer.cornerRadius=cols<=2?20:18;
    self.contentView.layer.opaque=(cols<=2);
    self.nameLabel.text=SafeString(app[@"name"])?:@"";
    self.verLabel.text=SafeString(app[@"version"])?:@"";
    BOOL hasUpd=updVer!=nil;
    BOOL pill=hasUpd&&LCGUpdateBadgeStyle()==1&&updVer.length;
    self.dot.hidden=!hasUpd||pill;
    self.updLabel.hidden=!pill;
    self.updLabel.text=pill?updVer:nil;
    BOOL dark=(self.traitCollection.userInterfaceStyle==UIUserInterfaceStyleDark);
    self.nameLabel.textColor=dark?UIColor.whiteColor:[UIColor colorWithWhite:0.12 alpha:1];
    self.verLabel.textColor=dark?[UIColor colorWithWhite:0.75 alpha:1]:[UIColor colorWithWhite:0.42 alpha:1];
    [self setNeedsLayout];
}
@end

// ---------- 覆盖层 ----------
// 全屏覆盖但顶栏按钮区/底栏区透传触摸给原生半透明栏,卡片在其下滚动可见
@interface LCGRootView : UIView @property BOOL searchMode; @end
@implementation LCGRootView
- (UIView*)hitTest:(CGPoint)pt withEvent:(UIEvent*)e{
    CGFloat W=self.bounds.size.width,H=self.bounds.size.height;
    CGFloat safeTop=self.window.safeAreaInsets.top; if(safeTop<1)safeTop=54;
    if(!self.searchMode&&pt.y<safeTop+52&&(pt.x<160||pt.x>W-160))return nil; // +/? 与链接/菜单按钮
    if(pt.y>H-108)return nil; // 悬浮底栏区透传防挡Tab;132太高会挡住短列表最后一行卡片
    return [super hitTest:pt withEvent:e];
}
@end
@interface LCGVC : UIViewController <UICollectionViewDataSource,UICollectionViewDelegateFlowLayout,UICollectionViewDataSourcePrefetching,UICollectionViewDragDelegate,UICollectionViewDropDelegate,UITextFieldDelegate,UIImagePickerControllerDelegate,UINavigationControllerDelegate,UIGestureRecognizerDelegate>
@property UICollectionView *cv; @property UILabel *footer; @property UILabel *titleLabel; @property UILabel *smallTitle; @property UITextField *searchField; @property UIView *headerView; @property CGFloat lastSafeTop; @property CGFloat lastSmallAlpha;
@property NSArray<NSDictionary*> *allApps,*apps; @property NSString *query;
@property NSInteger columns; @property BOOL loaded;
// 搜索抽屉展开量 0..52:默认隐藏(同原生 searchable),下拉展开,上滚先收起再滚卡片
@property CGFloat searchReveal; @property BOOL adjustingOffset; @property BOOL scanning; @property CGSize lastLayoutSize; @property BOOL wasAtTop;
@property CGFloat kbBottomInset; @property BOOL searchMode; @property UIButton *closeBtn; @property UIView *searchCover; @property BOOL hidNavBar; @property NSArray *savedLeftItems,*savedRightItems; @property UIImageView *wallView; @property UIVisualEffectView *wallBlur; @property CGFloat preKbOffsetY; @property BOOL kbActive; @property BOOL userScrolledDuringKb; @property CGFloat lastScrolled;
@property UILongPressGestureRecognizer *titleLP,*dragLP; @property UIButton *searchTapBtn;
@property CGFloat laidW,laidH,laidReveal,laidKb,laidSafeTop; @property NSString *dirSig; @property BOOL laidSearch,laidOnce,exitingSearch; @property CGFloat preSearchOffsetY;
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
    _cv.dragDelegate=self; _cv.dropDelegate=self; _cv.dragInteractionEnabled=YES; // 原生拖拽排序,与长按菜单共存(同原生网格)
    _cv.alwaysBounceVertical=YES; _cv.bounces=YES; _cv.decelerationRate=UIScrollViewDecelerationRateNormal;
    _cv.contentInsetAdjustmentBehavior=UIScrollViewContentInsetAdjustmentNever; // 禁系统自动加安全区,否则inset翻倍下拉不靠上
    _cv.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    _cv.keyboardDismissMode=UIScrollViewKeyboardDismissModeOnDrag;
    [_cv registerClass:LCGCell.class forCellWithReuseIdentifier:@"g"];
    _footer=[UILabel new];
    _footer.textAlignment=NSTextAlignmentCenter;
    _footer.font=[UIFont systemFontOfSize:13];
    _footer.textColor=UIColor.secondaryLabelColor;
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
    _searchReveal=0; // 同原生:搜索默认隐藏,下拉展开
    _searchField.clearButtonMode=UITextFieldViewModeWhileEditing;
    _searchField.returnKeyType=UIReturnKeySearch;
    _searchField.autocorrectionType=UITextAutocorrectionTypeNo;
    _searchField.autocapitalizationType=UITextAutocapitalizationTypeNone;
    _searchField.accessibilityLabel=@"搜索";
    [_searchField addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
    _searchField.delegate=self;
    _titleLabel.hidden=NO; _searchField.hidden=NO; // 原生标题在被隐藏的列表里,自带同款大标题
    _smallTitle=[UILabel new]; _smallTitle.text=@"App";
    _smallTitle.font=[UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _smallTitle.textColor=UIColor.labelColor; _smallTitle.textAlignment=NSTextAlignmentCenter;
    _smallTitle.alpha=0; _smallTitle.userInteractionEnabled=NO; _titleLabel.userInteractionEnabled=NO;
    [self.view addSubview:_cv]; [self.view addSubview:_footer];
    // 大标题+搜索放进单一头部容器(滚动内容顶部),整体随滚动移动,内部相对位置恒定,
    // 不再分别定位/变换,杜绝搜索与卡片重叠、与标题间距漂移(同原生)
    _headerView=[UIView new]; _headerView.backgroundColor=UIColor.clearColor; _headerView.clipsToBounds=NO; // 抽屉式露出搜索框,不裁切半展开状态
    [_headerView addSubview:_titleLabel]; [_headerView addSubview:_searchField];
    // 搜索点击层:展开未满(旧逻辑 reveal<=40 禁用输入框)点搜索也必须进搜索模式+弹键盘
    _searchTapBtn=[UIButton buttonWithType:UIButtonTypeCustom];
    _searchTapBtn.backgroundColor=UIColor.clearColor;
    _searchTapBtn.accessibilityLabel=@"搜索";
    [_searchTapBtn addTarget:self action:@selector(searchTapped) forControlEvents:UIControlEventTouchUpInside];
    [_headerView addSubview:_searchTapBtn];
    [_cv addSubview:_headerView];
    [self.view addSubview:_smallTitle];
    // 搜索模式顶部遮盖:卡片/标题不透到搜索框周边(原生工具栏另行隐藏)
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
    // 壁纸:Documents/LCGridWallpaper.jpg
    _wallView=[[UIImageView alloc] initWithFrame:CGRectZero];
    _wallView.contentMode=UIViewContentModeScaleAspectFill; _wallView.clipsToBounds=YES;
    _wallView.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    [self.view insertSubview:_wallView atIndex:0];
    [self loadWallpaper];
    // 设置入口:长按 App 标题文字弹出(delegate 只认标题文字区域,不误触卡片/滚动)
    // 2-6列曾失效:拖拽排序长按(0.35s)挂在cv上先识别,标题长按(0.45s)被排他判失败;
    // 1列无覆盖层/无拖拽手势故正常。现拖拽手势delegate拒绝标题区触摸,只认卡片。
    _titleLP=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(titleLongPress:)];
    _titleLP.minimumPressDuration=0.4; _titleLP.allowableMovement=12;
    _titleLP.cancelsTouchesInView=NO; _titleLP.delegate=self;
    [self.view addGestureRecognizer:_titleLP];
    // 拖拽排序走原生 drag/drop interaction:长按先出原生菜单,拖动抬起排序,互不抢占
    // (旧版自加长按手势与菜单冲突,已移除)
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
    if(prev.userInterfaceStyle!=self.traitCollection.userInterfaceStyle)[self.cv reloadData];
}
- (CGFloat)headerHeight{ return _searchMode?0:(64+_searchReveal); }
- (void)applyHeaderLayout{
    CGFloat W=self.view.bounds.size.width,H=self.view.bounds.size.height;
    if(W<10||H<10)return;
    CGFloat safeTop=self.view.window.safeAreaInsets.top; if(safeTop<1)safeTop=54;
    // 实例级布局缓存(旧版 static 跨实例共享,重挂新VC时几何相同就跳过,帧从未设置)
    if(_laidOnce&&W==_laidW&&H==_laidH&&_searchReveal==_laidReveal&&_kbBottomInset==_laidKb
       &&_searchMode==_laidSearch&&safeTop==_laidSafeTop
       &&CGRectEqualToRect(_cv.frame,self.view.bounds))return;
    _laidOnce=YES; _laidW=W; _laidH=H; _laidReveal=_searchReveal; _laidKb=_kbBottomInset;
    _laidSearch=_searchMode; _laidSafeTop=safeTop;
    CGFloat headerH=[self headerHeight]; // 64+reveal,搜索模式0
    if(!CGRectEqualToRect(_cv.frame,self.view.bounds))_cv.frame=self.view.bounds;
    _wallView.frame=self.view.bounds;
    CGFloat topInset=_searchMode?(safeTop+58):(safeTop+52+headerH);
    UIEdgeInsets wantInset=UIEdgeInsetsMake(topInset,0,110+_kbBottomInset,0);
    if(fabs(_cv.contentInset.top-wantInset.top)>0.5||fabs(_cv.contentInset.bottom-wantInset.bottom)>0.5){
        _cv.contentInset=wantInset;
        _cv.scrollIndicatorInsets=UIEdgeInsetsMake(safeTop+52,0,100+_kbBottomInset,0);
    }
    // 头部容器高度恒定116(标题44+间距+搜索38+底距),frame.y=-(64+reveal):
    // reveal=0时搜索框正好藏在首行卡片之后(alpha0),下拉时卡片被inset推下逐步露出,
    // 同原生抽屉;旧版容器高随reveal变且裁切,半展开时搜索框被切一半/点不到。
    CGRect hf=CGRectMake(0,-headerH,W,116);
    if(!CGRectEqualToRect(_headerView.frame,hf))_headerView.frame=hf;
    _headerView.hidden=_searchMode;
    _titleLabel.frame=CGRectMake(16,6,92,44); // 宽度只包住 App 三字,长按区域精确
    if(!_searchMode){
        if(_searchField.superview!=_headerView)[_headerView addSubview:_searchField];
        _searchField.frame=CGRectMake(16,64,W-32,38);
        _searchField.userInteractionEnabled=NO; // 点击统一走 searchTapBtn,先上移再弹键盘
        _searchTapBtn.frame=_searchField.frame;
        _searchTapBtn.hidden=_searchReveal<8;
    }else{
        _searchTapBtn.hidden=YES;
    }
    _smallTitle.frame=CGRectMake(W/2-32,safeTop+8,64,36);
    _footer.frame=CGRectMake(0,H-118,W,24);
    _searchCover.frame=CGRectMake(0,0,W,safeTop+52);
    if(_searchMode){
        _closeBtn.frame=CGRectMake(W-54,safeTop+1,38,38);
        _searchField.frame=CGRectMake(16,safeTop+1,W-81,38);
    }
    _lastScrolled=-9999; // 强制刷新头部透明度(旧版1pt量化会吞掉reveal/模式变化)
    [self updateHeaderAlpha];
}
// 展开量变化:同步 header 高度与 top inset;调用方决定 offset 是否跟随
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
    // 大标题文字区域(header 在滚动内容里,convertRect 计入滚动+视差变换)
    if(_titleLabel.alpha>0.05&&!_headerView.hidden){
        CGRect r=[self.view convertRect:_titleLabel.frame fromView:_headerView];
        if(CGRectContainsPoint(CGRectInset(r,-16,-12),pt))return YES;
    }
    // 小标题(上滑后工具栏中央 App)同一入口
    if(_smallTitle.alpha>0.05&&CGRectContainsPoint(CGRectInset(_smallTitle.frame,-16,-10),pt))return YES;
    return NO;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g shouldReceiveTouch:(UITouch*)touch{
    if(_searchMode||touch.view==_searchField)return NO;
    CGPoint pt=[touch locationInView:self.view];
    if(g==_titleLP)return [self isTitleTouch:pt];
    if(g==_dragLP){
        if([self isTitleTouch:pt])return NO; // 标题区归设置长按,拖拽不得抢占
        // 拖拽只认卡片:标题/搜索/空白区不接收,免与标题长按排他竞争
        return [_cv indexPathForItemAtPoint:[touch locationInView:_cv]]!=nil;
    }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer*)g
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other{
    // 不挡滚动;标题长按与拖拽长按可并行判定(触摸区已互斥,不会双触发)
    return other==_cv.panGestureRecognizer||other==_dragLP||other==_titleLP;
}
// 搜索模式隐藏原生工具栏(+/?、链接/菜单):导航栏在覆盖层之上,不藏就会透出重叠
- (void)enforceSearchChrome{
    if(!_searchMode)return;
    UIViewController *host=self.parentViewController;
    UINavigationController *nav=host.navigationController?:self.navigationController;
    if(nav&&!nav.navigationBarHidden){ _hidNavBar=YES; [nav setNavigationBarHidden:YES animated:YES]; }
    if(host){
        if(host.navigationItem.leftBarButtonItems.count){
            if(!_savedLeftItems)_savedLeftItems=host.navigationItem.leftBarButtonItems;
            host.navigationItem.leftBarButtonItems=nil; // SwiftUI 可能重建,每次都清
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
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"排列设置" message:@"长按 App 标题呼出" preferredStyle:UIAlertControllerStyleActionSheet];
    for(NSInteger i=1;i<=6;i++){
        NSString *t=i==1?@"1 列（原版）":[NSString stringWithFormat:@"%ld 列",(long)i];
        if(i==LCGColumns())t=[t stringByAppendingString:@" ✓"];
        [ac addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ LCGSetColumns(i); }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"更换背景壁纸" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIImagePickerController *pc=[UIImagePickerController new];
        pc.sourceType=UIImagePickerControllerSourceTypePhotoLibrary; pc.delegate=self;
        [self presentViewController:pc animated:YES completion:nil];
    }]];
    if(_wallView.image)[ac addAction:[UIAlertAction actionWithTitle:@"移除背景壁纸" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [NSFileManager.defaultManager removeItemAtPath:[self wallpaperPath] error:nil]; [self loadWallpaper];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"恢复默认排序" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [UD() removeObjectForKey:@"LCGrid.order"]; [self reloadApps:YES];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"刷新 App 列表" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self reloadApps:YES]; }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView=self.view;
    ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
    ac.popoverPresentationController.permittedArrowDirections=0;
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)imagePickerController:(UIImagePickerController*)pc didFinishPickingMediaWithInfo:(NSDictionary*)info{
    UIImage *img=info[UIImagePickerControllerOriginalImage];
    [pc dismissViewControllerAnimated:YES completion:nil];
    if(!img)return;
    // 压缩到屏幕宽2倍,避免大图拖慢加载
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
- (BOOL)collectionView:(UICollectionView*)cv canMoveItemAtIndexPath:(NSIndexPath*)ip{ return !_query.length; }
- (void)collectionView:(UICollectionView*)cv moveItemAtIndexPath:(NSIndexPath*)from toIndexPath:(NSIndexPath*)to{
    NSMutableArray *m=[self.allApps mutableCopy];
    // apps 与 allApps 同序(无搜索时),直接移动并持久化顺序
    if(from.item>=(NSInteger)m.count||to.item>=(NSInteger)m.count)return;
    id obj=m[from.item]; [m removeObjectAtIndex:from.item]; [m insertObject:obj atIndex:to.item];
    self.allApps=m; self.apps=m;
    NSMutableArray *order=[NSMutableArray array];
    for(NSDictionary *a in m)if(SafeString(a[@"bundleId"]))[order addObject:a[@"bundleId"]];
    [UD() setObject:order forKey:@"LCGrid.order"];
    LCGCacheWrite(LCGColumns(),m);
}
- (void)showColumnPicker{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"App 排列方式" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    for(NSInteger i=1;i<=6;i++){
        NSString *t=i==1?@"1（原版）":[NSString stringWithFormat:@"%ld 列",(long)i];
        if(i==LCGColumns())t=[t stringByAppendingString:@" ✓"];
        [ac addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ LCGSetColumns(i); }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"刷新 App 列表" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ [self reloadApps:YES]; }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView=self.view;
    ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
    ac.popoverPresentationController.permittedArrowDirections=0;
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)searchTapped{
    if(_searchMode){ [_searchField becomeFirstResponder]; return; }
    [self enterSearchMode];
    // 先换父视图上移到顶部,下一runloop再成为第一响应者;顺序反了键盘会被换父视图顶掉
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
    // 先记录搜索框当前屏幕位置,换父视图后从原位动画上移,不跳变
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
    _exitingSearch=YES; // kbWillHide在此期间不做靠上动画,防与退出动画打架
    _searchField.text=@""; self.query=@""; [self applyQuery];
    [_searchField resignFirstResponder];
    _kbBottomInset=0; _kbActive=NO;
    _searchMode=NO; _searchReveal=0;
    ((LCGRootView*)self.view).searchMode=NO;
    [self restoreSearchChrome];
    _searchCover.hidden=YES;
    _closeBtn.hidden=YES;
    _searchField.alpha=0; // 回到头部抽屉内保持隐藏,防动画中闪现错位搜索框
    [_headerView addSubview:_searchField];
    _laidOnce=NO;
    [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self applyHeaderLayout];
        self.cv.contentOffset=CGPointMake(0,-self.cv.contentInset.top);
    } completion:^(BOOL f){ self.exitingSearch=NO; }];
}
- (void)viewWillAppear:(BOOL)animated{
    [super viewWillAppear:animated];
    _laidOnce=NO; [self applyHeaderLayout]; // 回到App页时安全区/几何可能已变,强制重排
    [self checkAppsChanged]; // 别处装完App切回来,立即出现,不用杀后台
    gLCGUpdates=nil; gLCGUpdatesStamp=0; if(self.loaded)[self.cv reloadData];
}
- (void)viewWillDisappear:(BOOL)animated{
    [super viewWillDisappear:animated];
    if(_searchField.isFirstResponder)[_searchField resignFirstResponder]; // 切Tab收键盘,不留悬空键盘
}
- (void)viewDidLayoutSubviews{
    [super viewDidLayoutSubviews];
    CGSize sz=self.view.bounds.size;
    BOOL sizeChanged=!CGSizeEqualToSize(sz,_lastLayoutSize)&&sz.width>10&&sz.height>10;
    if(sizeChanged){
        // 横竖屏:先记是否在顶部,重排后恢复,防变形/卡死/空白
        CGFloat oldTop=_cv.contentInset.top;
        _wasAtTop=(_lastLayoutSize.width<10)||(_cv.contentOffset.y<=-oldTop+2);
        _lastLayoutSize=sz;
    }
    [self applyHeaderLayout];
    if(sizeChanged){
        [_cv.collectionViewLayout invalidateLayout];
        [_cv reloadData]; // cell 按新宽度重排(configure+layoutSubviews)
        if(_wasAtTop&&!_cv.isDragging){
            _adjustingOffset=YES;
            _cv.contentOffset=CGPointMake(0,-_cv.contentInset.top);
            _adjustingOffset=NO;
        }else{
            // 非顶部:钳制 offset 到合法范围,防旋转后停在空白区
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
// 原生手感:搜索默认隐藏,下拉先展开搜索(卡片不动),展开完再下拉刷新;
// 往上滚先隐藏搜索栏(卡片原地不动),收完才滚卡片。搜索中/有搜索词时不收起。
- (void)updateHeaderAlpha{
    CGFloat scrolled=_cv.contentOffset.y+_cv.contentInset.top;
    if(fabs(scrolled-_lastScrolled)<1.0&&!_searchMode)return; // 1pt 量化,滚动帧少改 alpha/transform
    _lastScrolled=scrolled;
    CGFloat small=_searchMode?0:MAX(0,MIN(1,(scrolled-44)/20.0));
    if(fabs(small-_lastSmallAlpha)>0.01){ _lastSmallAlpha=small; _smallTitle.alpha=small; }
    CGFloat foot=MAX(0,MIN(1,1-scrolled/60.0));
    if(fabs(foot-_footer.alpha)>0.01)_footer.alpha=foot;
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
    CGFloat over=top-_cv.contentOffset.y; // >0 下拉越界
    if(over>0&&_searchReveal<52){
        // 下拉先展开搜索:展开量吃掉越界量,卡片被推下,松手吸附
        CGFloat old=_searchReveal;
        CGFloat want=MIN(52,old+over);
        _adjustingOffset=YES;
        [self setReveal:want];
        _cv.contentOffset=CGPointMake(0,-_cv.contentInset.top-(over-(want-old)));
        _adjustingOffset=NO;
    }else if(_searchReveal>0&&_cv.contentOffset.y>top&&!_query.length){
        // 上滚先收搜索:收起量吃掉滚动量,卡片原地不动,收完才滚卡片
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
        // 目标必须是吸附完成后的最终top(旧版用旧inset的top,系统减速与动画打架=回弹卡顿/不靠上)
        CGFloat finalTop=-(safeTop+52+64+(expand?52:0));
        target->y=finalTop;
        dispatch_async(dispatch_get_main_queue(),^{
            [UIView animateWithDuration:0.25 delay:0
                options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState
                animations:^{ [self setReveal:expand?52:0]; } completion:nil];
        });
    }else{
        CGFloat top=-_cv.contentInset.top;
        if(target->y<top+4)target->y=top; // 靠上,不停在下拉空白区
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
// 键盘:点搜索时系统会把页面往下拉一点(scrollRectToVisible/安全区变化),
// 收键盘后不自动回去。编辑前记 offset,收键盘时若用户没主动滚动则动画恢复原位。
- (void)textFieldDidBeginEditing:(UITextField*)tf{
    _kbActive=YES; _userScrolledDuringKb=NO;
    [self enterSearchMode];
}
- (void)kbWillShow:(NSNotification*)n{
    if(!_searchField.isFirstResponder)return;
    _kbActive=YES;
    CGRect kb=[n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    // 键盘帧是window坐标,换算到覆盖层坐标(旧版直接用bounds高减,宿主非全屏时算错)
    CGRect kbInView=[self.view convertRect:kb fromView:nil];
    CGFloat overlap=MAX(0,self.view.bounds.size.height-kbInView.origin.y);
    // 底部inset只需让出键盘,底栏110已含在内,避免双重叠加把内容顶飞
    _kbBottomInset=MAX(0,overlap-110);
    [self applyHeaderLayout];
}
- (void)kbWillHide:(NSNotification*)n{
    _kbActive=NO; _kbBottomInset=0;
    [self applyHeaderLayout];
    // 点搜索时系统把页面往下拉一点,收键盘不自动回去(旧版只恢复inset不拉offset)。
    // 用户没主动滚动且停在顶部空白区/无搜索词时,动画靠上;主动滚过结果则不干预。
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
- (void)updatesChanged{ gLCGUpdates=nil; gLCGUpdatesStamp=0; if(self.loaded)[self.cv reloadData]; }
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
    // 安装中途目录先出现、Info.plist 后写完:1.5s 后再查一次签名兜底
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.5*NSEC_PER_SEC)),
        dispatch_get_main_queue(),^{ [self checkAppsChanged]; });
}
- (void)reloadApps:(BOOL)force{
    // 先用落盘缓存立即上屏(杀后台重进不等扫描),后台扫完再刷新并更新缓存
    if(!self.loaded){
        NSArray *cached=LCGCacheRead()[@"apps"];
        if([cached isKindOfClass:NSArray.class]&&cached.count){
            // 首屏图标先同步命中磁盘预解码缓存(每张约1ms,上限24张),杀后台首帧无蓝占位
            NSInteger warmed=0;
            for(NSDictionary *a in cached){
                NSString *path=SafeString(a[@"path"]);
                if(warmed<24){ UIImage *i=LCGIconCached(path); if(i){ LCGCardColor(i,path); warmed++; continue; } }
                LCGIconLoadAsync(path,nil);
            }
            self.allApps=cached; self.loaded=YES; [self applyQuery];
        }
    }
    if(!self.loaded){ // 无缓存(首次):直接同步读目录上屏
        NSMutableArray *list=[NSMutableArray array];
        for(NSDictionary *a in LCGScanApps()) if(![a[@"hidden"] boolValue]&&SafeString(a[@"folder"]).length)[list addObject:a];
        [list sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y){
            return [SafeStringOr(x[@"name"],@"") localizedStandardCompare:SafeStringOr(y[@"name"],@"")];}];
        self.allApps=list; self.loaded=YES; self.dirSig=LCGDirSignature(); [self applyQuery];
        LCGCacheWrite(LCGColumns(),list);
        return;
    }
    if(self.scanning)return; // force也不并发扫描,防两轮结果竞态覆盖
    if(!force&&self.loaded){
        // 缓存已上屏:延迟后台刷新,不阻塞首屏/滚动
        static NSTimeInterval lastSched=0;
        if(NSDate.date.timeIntervalSince1970-lastSched>30){ lastSched=NSDate.date.timeIntervalSince1970;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2.5*NSEC_PER_SEC)),
                dispatch_get_main_queue(),^{ if(self.view.window)[self reloadApps:YES]; });
            return;
        }
    }
    self.scanning=YES;
    NSString *sigAtScan=LCGDirSignature();
    // 扫描放后台（读 Info.plist），回主线程刷；隐藏 App 不显示，同原版
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        NSMutableArray *list=[NSMutableArray array];
        for(NSDictionary *a in LCGScanApps()){
            if([a[@"hidden"] boolValue])continue;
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
- (void)applyQuery{
    NSString *q=[self.query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if(!q.length)self.apps=self.allApps?:@[];
    else{
        NSMutableArray *out=[NSMutableArray array];
        for(NSDictionary *a in self.allApps?:@[])
            if([SafeStringOr(a[@"name"],@"") localizedCaseInsensitiveContainsString:q]||
               [SafeStringOr(a[@"bundleId"],@"") localizedCaseInsensitiveContainsString:q])
                [out addObject:a];
        self.apps=out;
    }
    NSArray *order=[UD() objectForKey:@"LCGrid.order"];
    if([order isKindOfClass:NSArray.class]&&order.count&&!q.length){
        NSMutableArray *sorted=[NSMutableArray array];
        NSMutableDictionary *byId=[NSMutableDictionary dictionary];
        for(NSDictionary *a in self.apps)if(SafeString(a[@"bundleId"]))byId[a[@"bundleId"]]=a;
        for(NSString *bid in order)if(byId[bid]){ [sorted addObject:byId[bid]]; [byId removeObjectForKey:bid]; }
        for(NSDictionary *a in self.apps)if(SafeString(a[@"bundleId"])&&byId[a[@"bundleId"]]){ [sorted addObject:a]; [byId removeObjectForKey:a[@"bundleId"]]; }
        self.apps=sorted; self.allApps=sorted;
    }
    _cv.dragInteractionEnabled=!q.length&&!_searchMode;
    self.footer.text=(q.length&&!self.apps.count)?@"无结果":
        [NSString stringWithFormat:@"共 %lu 个 App",(unsigned long)self.apps.count];
    [self.cv reloadData];
    if(_searchMode&&!_userScrolledDuringKb){
        // 输入过滤后结果变少,offset可能停在空白区,靠上对齐
        CGFloat top=-_cv.contentInset.top;
        if(_cv.contentOffset.y<top)_cv.contentOffset=CGPointMake(0,top);
    }
}
- (NSInteger)collectionView:(UICollectionView*)cv numberOfItemsInSection:(NSInteger)s{
    return (NSInteger)self.apps.count;
}
- (CGSize)collectionView:(UICollectionView*)cv layout:(UICollectionViewLayout*)l sizeForItemAtIndexPath:(NSIndexPath*)ip{
    NSInteger cols=MAX(2,self.columns);
    if(cv.bounds.size.width<80)return CGSizeMake(1,1); // 挂载未布局时负尺寸会崩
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
- (void)collectionView:(UICollectionView*)cv didSelectItemAtIndexPath:(NSIndexPath*)ip{
    if(_searchField.isFirstResponder)[_searchField resignFirstResponder];
    if(ip.item<(NSInteger)self.apps.count)LCGLaunch(self.apps[ip.item]);
}

// ---------- 原生长按菜单 ----------
// 只加排版,原生功能全保留:长按优先触发原生 LC 的菜单(menu(for:)等),
// 找不到原生入口时按原生逻辑逐项复刻(bundleId头/打开数据文件夹/启动/
// 添加到主屏幕>/设置/卸载),动作走原生 scheme/shareddocuments/文件操作。
- (NSArray*)lcgIvarObjects:(id)obj{
    NSMutableArray *out=[NSMutableArray array];
    if(!obj)return out;
    for(Class c=[obj class];c&&c!=NSObject.class;c=class_getSuperclass(c)){
        unsigned n=0; Ivar *ivs=class_copyIvarList(c,&n);
        for(unsigned i=0;i<n;i++){
            const char *t=ivar_getTypeEncoding(ivs[i]);
            if(!t||t[0]!='@')continue;
            @try{ id v=object_getIvar(obj,ivs[i]); if(v)[out addObject:v]; }@catch(NSException *e){}
        }
        if(ivs)free(ivs);
    }
    return out;
}
- (BOOL)lcgObject:(id)obj matchesApp:(NSDictionary*)app depth:(NSInteger)depth{
    if(!obj||depth<0)return NO;
    NSString *bid=SafeString(app[@"bundleId"]),*folder=SafeString(app[@"folder"]),*path=SafeString(app[@"path"]);
    if([obj isKindOfClass:NSString.class]){
        NSString *v=obj;
        return (bid.length&&[v isEqualToString:bid])||(folder.length&&[v isEqualToString:folder])
            ||(path.length&&[v isEqualToString:path]);
    }
    if(depth==0)return NO;
    for(id v in [self lcgIvarObjects:obj])
        if([self lcgObject:v matchesApp:app depth:depth-1])return YES;
    return NO;
}
- (NSArray*)lcgNativeCandidates{
    NSMutableArray *out=[NSMutableArray array];
    NSMutableArray *stack=[NSMutableArray array];
    if(self.parentViewController)[stack addObject:self.parentViewController];
    while(stack.count){
        UIViewController *vc=stack.lastObject; [stack removeLastObject];
        if(!vc||[out containsObject:vc])continue;
        [out addObject:vc];
        for(UIViewController *ch in vc.childViewControllers)if(ch!=self)[stack addObject:ch];
        if(vc.navigationController)for(UIViewController *v in vc.navigationController.viewControllers)
            if(v!=self&&![out containsObject:v])[stack addObject:v];
    }
    // 候选对象:宿主VC及其 ivar 里的共享模型等
    NSMutableArray *objs=[NSMutableArray arrayWithArray:out];
    for(id vc in out)for(id v in [self lcgIvarObjects:vc]){
        NSString *cn=NSStringFromClass([v class]);
        if([cn containsString:@"Shared"]||[cn containsString:@"AppList"]||[cn containsString:@"Model"])
            if(![objs containsObject:v])[objs addObject:v];
    }
    return objs;
}
- (id)lcgNativeModelForApp:(NSDictionary*)app candidates:(NSArray*)cands{
    for(id owner in cands){
        NSMutableArray *pools=[NSMutableArray arrayWithObject:owner];
        for(id v in [self lcgIvarObjects:owner])[pools addObject:v];
        for(id pool in pools){
            NSArray *items=nil;
            if([pool isKindOfClass:NSArray.class])items=pool;
            else{
                NSMutableArray *sub=[NSMutableArray array];
                for(id v in [self lcgIvarObjects:pool])
                    if([v isKindOfClass:NSArray.class])[sub addObjectsFromArray:v];
                items=sub;
            }
            for(id m in items){
                NSString *cn=NSStringFromClass([m class]);
                if(!([cn containsString:@"AppModel"]||[cn containsString:@"AppInfo"]))continue;
                if([self lcgObject:m matchesApp:app depth:2])return m;
            }
        }
    }
    return nil;
}
- (UIMenu*)lcgNativeMenuForApp:(NSDictionary*)app{
    @try{
        NSArray *cands=[self lcgNativeCandidates];
        id model=[self lcgNativeModelForApp:app candidates:cands];
        if(!model)return nil;
        for(NSString *name in @[@"menuFor:",@"menuForModel:",@"contextMenuFor:",
                                 @"makeMenuFor:",@"appMenuFor:",@"menuWithModel:"]){
            SEL sel=NSSelectorFromString(name);
            for(id owner in cands){
                if(![owner respondsToSelector:sel])continue;
                id r=((id(*)(id,SEL,id))objc_msgSend)(owner,sel,model);
                if([r isKindOfClass:UIMenu.class]){ LCG_LOG(@"native menu via %@",name); return r; }
            }
        }
    }@catch(NSException *e){ LCG_LOG(@"native menu exception %@",e); }
    return nil;
}
- (BOOL)lcgNativeSettingsForApp:(NSDictionary*)app{
    @try{
        NSArray *cands=[self lcgNativeCandidates];
        id model=[self lcgNativeModelForApp:app candidates:cands];
        if(!model)return NO;
        for(NSString *name in @[@"openSettingsFor:",@"showSettingsFor:",@"settingsFor:",
                                 @"openAppSettingsFor:",@"showAppSettingsFor:"]){
            SEL sel=NSSelectorFromString(name);
            for(id owner in cands)if([owner respondsToSelector:sel]){
                ((void(*)(id,SEL,id))objc_msgSend)(owner,sel,model); return YES;
            }
        }
    }@catch(NSException *e){}
    return NO;
}
- (NSString*)lcgLaunchURLString:(NSDictionary*)app{
    NSString *folder=SafeString(app[@"folder"]); if(!folder.length)return nil;
    NSString *u=[NSString stringWithFormat:@"livecontainer://livecontainer-launch?bundle-name=%@",
        [folder stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]];
    NSString *c=SafeString(app[@"container"]);
    if(c.length)u=[u stringByAppendingFormat:@"&container-folder-name=%@",
        [c stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]];
    return u;
}
- (NSString*)lcgDataFolderPath:(NSDictionary*)app{
    NSString *uuid=SafeString(app[@"container"]); if(!uuid.length)return nil;
    NSMutableArray *bases=[NSMutableArray array];
    NSString *docs=LCGDocuments(); if(docs)[bases addObject:docs];
    NSString *group=[NSUserDefaults respondsToSelector:@selector(lcAppGroupPath)]?NSUserDefaults.lcAppGroupPath:nil;
    if(group.length){ [bases addObject:group]; [bases addObject:[group stringByAppendingPathComponent:@"LiveContainer"]]; }
    for(NSString *b in bases)for(NSString *rel in @[@"Data",@""]){
        NSString *p=[[b stringByAppendingPathComponent:rel] stringByAppendingPathComponent:uuid];
        BOOL isDir=NO;
        if([NSFileManager.defaultManager fileExistsAtPath:p isDirectory:&isDir]&&isDir)return p;
    }
    return docs?[[docs stringByAppendingPathComponent:@"Data"] stringByAppendingPathComponent:uuid]:nil;
}
- (void)lcgAlert:(NSString*)title msg:(NSString*)msg{
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:title message:msg
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)lcgOpenDataFolder:(NSDictionary*)app{
    NSString *p=[self lcgDataFolderPath:app];
    if(!p.length){ [self lcgAlert:@"打开数据文件夹" msg:@"该 App 还没有数据文件夹，先启动一次再试。"]; return; }
    NSString *enc=[p stringByAddingPercentEncodingWithAllowedCharacters:
        [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/-._~"]];
    NSURL *url=[NSURL URLWithString:[@"shareddocuments://" stringByAppendingString:enc]];
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL ok){
        if(!ok)[self lcgAlert:@"打开数据文件夹" msg:p];
    }];
}
- (void)lcgShareItems:(NSArray*)items{
    UIActivityViewController *vc=[[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    vc.popoverPresentationController.sourceView=self.view;
    vc.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
    vc.popoverPresentationController.permittedArrowDirections=0;
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)lcgSaveIcon:(NSDictionary*)app{
    UIImage *img=LCGIconSync(SafeString(app[@"path"]));
    if(!img){ [self lcgAlert:@"保存应用图标" msg:@"没找到图标。"]; return; }
    NSString *name=[SafeStringOr(app[@"name"],@"App") stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    NSString *file=[NSTemporaryDirectory() stringByAppendingPathComponent:[name stringByAppendingString:@" Icon.png"]];
    [UIImagePNGRepresentation(img) writeToFile:file atomically:YES];
    [self lcgShareItems:@[[NSURL fileURLWithPath:file]]];
}
- (void)lcgCreateAppClip:(NSDictionary*)app{
    NSString *url=[self lcgLaunchURLString:app]; if(!url)return;
    UIImage *img=LCGIconSync(SafeString(app[@"path"]));
    NSString *name=SafeStringOr(app[@"name"],@"App");
    NSMutableDictionary *clip=[NSMutableDictionary dictionaryWithDictionary:@{
        @"FullScreen":@NO,@"IsRemovable":@YES,@"Label":name,@"Precomposed":@YES,@"URL":url,
        @"PayloadDescription":name,@"PayloadDisplayName":name,
        @"PayloadIdentifier":[NSString stringWithFormat:@"app.livecontainer.webclip.%@",SafeStringOr(app[@"bundleId"],@"app")],
        @"PayloadOrganization":@"LiveContainer",@"PayloadType":@"com.apple.webClip.managed",
        @"PayloadUUID":NSUUID.UUID.UUIDString,@"PayloadVersion":@1}];
    if(img)clip[@"Icon"]=UIImagePNGRepresentation(img);
    NSDictionary *profile=@{@"PayloadContent":@[clip],@"PayloadDisplayName":name,
        @"PayloadIdentifier":[NSString stringWithFormat:@"app.livecontainer.webclip.profile.%@",SafeStringOr(app[@"bundleId"],@"app")],
        @"PayloadRemovalDisallowed":@NO,@"PayloadType":@"Configuration",
        @"PayloadUUID":NSUUID.UUID.UUIDString,@"PayloadVersion":@1};
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:profile format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    if(!data){ [self lcgAlert:@"创建 App Clip" msg:@"生成失败。"]; return; }
    NSString *file=[NSTemporaryDirectory() stringByAppendingPathComponent:
        [[name stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByAppendingString:@".mobileconfig"]];
    [data writeToFile:file atomically:YES];
    [self lcgShareItems:@[[NSURL fileURLWithPath:file]]];
}
- (void)lcgAppSettings:(NSDictionary*)app{
    if([self lcgNativeSettingsForApp:app])return;
    NSString *name=SafeStringOr(app[@"name"],@"App");
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:name
        message:[NSString stringWithFormat:@"%@\n版本 %@",SafeStringOr(app[@"bundleId"],@""),SafeStringOr(app[@"version"],@"")]
        preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:@"隐藏 App" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        NSString *p=[SafeString(app[@"path"]) stringByAppendingPathComponent:@"LCAppInfo.plist"];
        NSMutableDictionary *d=[NSMutableDictionary dictionaryWithContentsOfFile:p]?:[NSMutableDictionary dictionary];
        d[@"isHidden"]=@YES; [d writeToFile:p atomically:YES];
        [self reloadApps:YES];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"复制 Bundle ID" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIPasteboard.generalPasteboard.string=SafeString(app[@"bundleId"]);
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"打开数据文件夹" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [self lcgOpenDataFolder:app];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"卸载" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        [self lcgUninstall:app];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView=self.view;
    ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(self.view.bounds),CGRectGetMidY(self.view.bounds),1,1);
    ac.popoverPresentationController.permittedArrowDirections=0;
    [self presentViewController:ac animated:YES completion:nil];
}
- (void)lcgUninstall:(NSDictionary*)app{
    NSString *name=SafeStringOr(app[@"name"],@"App");
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"卸载"
        message:[NSString stringWithFormat:@"确定卸载 %@？",name] preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"卸载" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        NSString *data=[self lcgDataFolderPath:app];
        void (^doDelete)(BOOL)=^(BOOL removeData){
            NSString *path=SafeString(app[@"path"]);
            NSError *err=nil;
            if(!([path containsString:@"/Applications/"]&&[path hasSuffix:@".app"])||
               ![NSFileManager.defaultManager removeItemAtPath:path error:&err]){
                [self lcgAlert:@"卸载失败" msg:err.localizedDescription?:path]; return;
            }
            if(removeData&&data.length)[NSFileManager.defaultManager removeItemAtPath:data error:nil];
            [self reloadApps:YES];
        };
        if(!data.length){ doDelete(NO); return; }
        UIAlertController *ac2=[UIAlertController alertControllerWithTitle:@"删除数据"
            message:[NSString stringWithFormat:@"同时删除 %@ 的数据文件夹？",name] preferredStyle:UIAlertControllerStyleAlert];
        [ac2 addAction:[UIAlertAction actionWithTitle:@"保留" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){ doDelete(NO); }]];
        [ac2 addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){ doDelete(YES); }]];
        [self presentViewController:ac2 animated:YES completion:nil];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}
- (UIContextMenuConfiguration*)collectionView:(UICollectionView*)cv
    contextMenuConfigurationForItemAtIndexPath:(NSIndexPath*)ip point:(CGPoint)pt{
    if(ip.item>=(NSInteger)self.apps.count)return nil;
    NSDictionary *app=self.apps[ip.item];
    return [UIContextMenuConfiguration configurationWithIdentifier:ip previewProvider:nil
        actionProvider:^UIMenu*(NSArray<UIMenuElement*> *suggested){
        UIMenu *native=[self lcgNativeMenuForApp:app];
        if(native)return native; // 原生菜单原样触发,功能全保留
        NSMutableArray *items=[NSMutableArray array];
        if(SafeString(app[@"container"]).length)
            [items addObject:[UIAction actionWithTitle:@"打开数据文件夹"
                image:[UIImage systemImageNamed:@"folder"] identifier:nil handler:^(__kindof UIAction *a){
                [self lcgOpenDataFolder:app]; }]];
        [items addObject:[UIAction actionWithTitle:@"启动"
            image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(__kindof UIAction *a){
            LCGLaunch(app); }]];
        UIMenu *home=[UIMenu menuWithTitle:@"添加到主屏幕"
            image:[UIImage systemImageNamed:@"plus.app"] identifier:nil
            options:0 children:@[
            [UIAction actionWithTitle:@"复制启动链接" image:[UIImage systemImageNamed:@"link"]
                identifier:nil handler:^(__kindof UIAction *a){
                UIPasteboard.generalPasteboard.string=[self lcgLaunchURLString:app]; }],
            [UIAction actionWithTitle:@"保存应用图标" image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                identifier:nil handler:^(__kindof UIAction *a){ [self lcgSaveIcon:app]; }],
            [UIAction actionWithTitle:@"创建 App Clip" image:[UIImage systemImageNamed:@"appclip"]
                identifier:nil handler:^(__kindof UIAction *a){ [self lcgCreateAppClip:app]; }],
        ]];
        [items addObject:home];
        [items addObject:[UIAction actionWithTitle:@"设置"
            image:[UIImage systemImageNamed:@"gear"] identifier:nil handler:^(__kindof UIAction *a){
            [self lcgAppSettings:app]; }]];
        UIAction *un=[UIAction actionWithTitle:@"卸载"
            image:[UIImage systemImageNamed:@"trash"] identifier:nil handler:^(__kindof UIAction *a){
            [self lcgUninstall:app]; }];
        un.attributes=UIMenuElementAttributesDestructive;
        [items addObject:un];
        UIMenu *section=[UIMenu menuWithTitle:SafeStringOr(app[@"bundleId"],@"") image:nil identifier:nil
            options:UIMenuOptionsDisplayInline children:items];
        return [UIMenu menuWithTitle:@"" children:@[section]];
    }];
}
- (UITargetedPreview*)collectionView:(UICollectionView*)cv
    previewForHighlightingContextMenuWithConfiguration:(UIContextMenuConfiguration*)cfg{
    NSIndexPath *ip=(NSIndexPath*)cfg.identifier;
    UICollectionViewCell *cell=[cv cellForItemAtIndexPath:ip];
    if(!cell)return nil;
    UIPreviewParameters *p=[UIPreviewParameters new];
    p.backgroundColor=UIColor.clearColor;
    return [[UITargetedPreview alloc] initWithView:cell parameters:p];
}
// 原生拖拽排序(与长按菜单共存)
- (NSArray<UIDragItem*>*)collectionView:(UICollectionView*)cv itemsForBeginningDragSession:(id<UIDragSession>)session
    atIndexPath:(NSIndexPath*)ip{
    if(_query.length||_searchMode||ip.item>=(NSInteger)self.apps.count)return @[];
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
    if(!src||!dst||src.item==dst.item||src.item>=(NSInteger)self.allApps.count)return;
    NSInteger to=MIN(dst.item,(NSInteger)self.allApps.count-1);
    NSMutableArray *m=[self.allApps mutableCopy];
    id obj=m[src.item]; [m removeObjectAtIndex:src.item]; [m insertObject:obj atIndex:to];
    self.allApps=m; self.apps=m;
    NSMutableArray *order=[NSMutableArray array];
    for(NSDictionary *a in m)if(SafeString(a[@"bundleId"]))[order addObject:a[@"bundleId"]];
    [UD() setObject:order forKey:@"LCGrid.order"];
    LCGCacheWrite(LCGColumns(),m);
    [cv performBatchUpdates:^{ [cv moveItemAtIndexPath:src toIndexPath:[NSIndexPath indexPathForItem:to inSection:0]]; }
        completion:nil];
    [coordinator dropItem:di.dragItem toItemAtIndexPath:[NSIndexPath indexPathForItem:to inSection:0]];
}
@end

static const void *kLCGAssoc=&kLCGAssoc;
// ---------- 宿主发现与挂载 ----------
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
        // 严格判定:标题为空绝不匹配。切Tab瞬间新页标题常为空,旧逻辑会把覆盖层
        // 立刻挂到源/模块/设置页,看起来卡死在App页切不过去。
        // 标题被我们抑制后为空,靠保存的原标题/Tab标题识别已挂载宿主。
        NSString *saved=objc_getAssociatedObject(top,(void*)"lcgSavedTitle");
        NSArray<NSString*> *cands=@[top.navigationItem.title?:@"",nav.navigationBar.topItem.title?:@"",
            saved?:@"",top.tabBarItem.title?:@"",nav.tabBarItem.title?:@"",top.title?:@""];
        BOOL ok=NO;
        for(NSString *t in cands){
            if([t isEqualToString:@"App"]||[t isEqualToString:@"Apps"]||
               [t isEqualToString:@"My Apps"]||[t isEqualToString:@"我的应用"]||
               [t isEqualToString:@"我的 App"]){ok=YES;break;}
        }
        // 已挂载的宿主即使标题暂时读不到也认(防重复挂/误 detach)
        if(!ok&&objc_getAssociatedObject(top,kLCGAssoc))ok=YES;
        return ok?top:nil;
    }
    for(UIViewController *child in vc.childViewControllers){
        UIViewController *found=LCGFindHost(child);
        if(found)return found;
    }
    return nil;
}
// 覆盖层顶部 = 宿主安全区下沿:安全区已含工具栏+原生大标题,卡片紧跟标题无空白。
// 原生首卡约 180pt,安全区下沿约 174pt,+6 内边距正好对齐。
// 之前 safeTop+52 再叠自带标题/搜索 98pt,是顶部大空白的根因,已去掉。
static CGFloat LCGTopInset(UIView *hostView){
    // 覆盖层从工具栏按钮下沿起(实测按钮底约106=安全区54+52),自带大标题+搜索;
    // 原生标题/搜索在被隐藏的SwiftUI列表里,不自带就会丢标题。
    CGFloat winTop=hostView.window.safeAreaInsets.top;
    if(winTop<1)winTop=54;
    return winTop+52;
}

// 禁用并隐藏原生列表滚动视图,防原生列表在覆盖层后滚动重叠;覆盖层自身滚动
static void LCGSuppressNative(UIView *hostView,UIView *overlay){
    NSMutableArray *stack=[NSMutableArray arrayWithObject:hostView];
    while(stack.count){
        UIView *v=stack.lastObject;[stack removeLastObject];
        if(v==overlay)continue;
        for(UIView *sub in v.subviews)if(sub!=overlay)[stack addObject:sub];
        if([v isKindOfClass:UISearchBar.class]||[v isKindOfClass:UITextField.class]){
            // 原生搜索栏与覆盖层自带搜索重复/重叠在标题上方:隐藏原生,只留覆盖层一个
            if(v.alpha!=0){ v.alpha=0; v.userInteractionEnabled=NO;
                objc_setAssociatedObject(v,(void*)"lcgSuppressedSearch",@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            continue;
        }
        if([v isKindOfClass:UIScrollView.class]&&v.bounds.size.height>hostView.bounds.size.height*0.4){
            UIScrollView *sv=(UIScrollView*)v;
            if(sv.alpha==0&&!sv.scrollEnabled)continue; // 已处理,勿每0.5s重置offset(SwiftUI重挂崩溃)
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
// 1 列原版:长按原生 App 标题呼出设置(不锁死)。手势挂 host.view,
// delegate 只认当前标题文字矩形(每 tick 按原生标题 label 位置更新),不挡滚动/卡片。
static const void *kLCGTitleRect=(void*)"lcgTitleRect";
static void LCGUpdateNativeTitleRect(UIViewController *host){
    UIView *hv=host.view;
    // 节流:tick 在每次 layout 都跑,全树遍历不能跟滚动帧走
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
            if(f.origin.y<safeTop+20&&f.size.width>W*0.5)searchActive=YES; // 原生搜索编辑态在顶部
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
        // 找不到标题 label 时按原生滚动位置推算:顶部=大标题区,上滑后=中央小标题区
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
    if(LCGColumns()>1)return NO; // 覆盖层在时走覆盖层标题入口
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
    UIAlertController *ac=[UIAlertController alertControllerWithTitle:@"排列设置" message:@"长按 App 标题呼出" preferredStyle:UIAlertControllerStyleActionSheet];
    for(NSInteger i=1;i<=6;i++){
        NSString *t=i==1?@"1 列（原版）":[NSString stringWithFormat:@"%ld 列",(long)i];
        if(i==LCGColumns())t=[t stringByAppendingString:@" ✓"];
        [ac addAction:[UIAlertAction actionWithTitle:t style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){ LCGSetColumns(i); }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"更换背景壁纸" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIImagePickerController *pc=[UIImagePickerController new];
        pc.sourceType=UIImagePickerControllerSourceTypePhotoLibrary; pc.delegate=self;
        [[self topVC] presentViewController:pc animated:YES completion:nil];
    }]];
    if([NSFileManager.defaultManager fileExistsAtPath:[self wallpaperPath]])
        [ac addAction:[UIAlertAction actionWithTitle:@"移除背景壁纸" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
            [NSFileManager.defaultManager removeItemAtPath:[self wallpaperPath] error:nil];
            [NSNotificationCenter.defaultCenter postNotificationName:@"LCGChanged" object:nil];
        }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"恢复默认排序" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [UD() removeObjectForKey:@"LCGrid.order"];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCGRefreshApps" object:nil userInfo:@{@"force":@YES}];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"刷新 App 列表" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCGRefreshApps" object:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    ac.popoverPresentationController.sourceView=g.view;
    ac.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(g.view.bounds),CGRectGetMidY(g.view.bounds),1,1);
    ac.popoverPresentationController.permittedArrowDirections=0;
    [host presentViewController:ac animated:YES completion:nil];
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
        if(UIApplication.sharedApplication.applicationState==UIApplicationStateBackground)return; // 启动inactive阶段就挂,不等Active(慢数秒根因)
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
                    continue; } // 1=原版布局,长按原生 App 标题可改回
                // 已有其他排列/主题覆盖层时不叠挂，避免冲突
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
                // 顶部偏移只在宿主尺寸变化时重扫，避免每 0.5s 遍历整棵 SwiftUI 树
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
                CGRect frame=host.view.bounds; // 全屏,卡片滚到半透明顶/底栏下
                if(!CGRectEqualToRect(g.view.frame,frame))g.view.frame=frame;
                if(host.navigationItem.searchController){
                    if(!objc_getAssociatedObject(host,(void*)"lcgSavedSearchController"))
                        objc_setAssociatedObject(host,(void*)"lcgSavedSearchController",
                            host.navigationItem.searchController,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    [host.navigationItem.searchController setActive:NO];
                    host.navigationItem.searchController=nil; // 防原生搜索与自带搜索重复重叠
                }
                // 原生内联标题与自带大/小标题重复(双 App):抑制原生标题,detach 时恢复
                if(host.navigationItem.title.length){
                    if(!objc_getAssociatedObject(host,(void*)"lcgSavedTitle"))
                        objc_setAssociatedObject(host,(void*)"lcgSavedTitle",host.navigationItem.title,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    host.navigationItem.title=nil;
                }
                // 遍历原生视图树很贵:挂载后每3s一次即可,每0.5s遍历是滚动/回弹卡顿主因
                static NSTimeInterval lastSuppress=0;
                if(NSDate.date.timeIntervalSince1970-lastSuppress>12||g.view.tag!=777){
                    g.view.tag=777; // 新挂载立即抑制原生列表,不等12s(旧版原生列表在覆盖层后露出/滚动)
                    lastSuppress=NSDate.date.timeIntervalSince1970;
                    LCGSuppressNative(host.view,g.view);
                }
                if(host.view.subviews.lastObject!=g.view)[host.view bringSubviewToFront:g.view];
                if(g.columns!=cols)[g applyColumns];
                [g checkAppsChanged]; // 新装App不用杀后台,目录变了立即刷
                if(g.searchMode)[g enforceSearchChrome];
            }
        }
    }@catch(NSException *e){ LCG_LOG(@"grid tick exception: %@",e); }
}
static void LCGInstallLayoutHook(Class cls);
static void (*LCGOrigWillAppear)(id,SEL,BOOL);
static void LCGWillAppear(id self_,SEL _cmd,BOOL animated){
    LCGOrigWillAppear(self_,_cmd,animated);
    // 宿主出现同帧挂载,不等轮询,杀后台秒加载
    if([NSStringFromClass([self_ class]) containsString:@"HostingController"]){
        LCGInstallLayoutHook([self_ class]);
        LCGTick();
    }
}
static void (*LCGOrigDidLayout)(id,SEL);
static void LCGDidLayout(id self_,SEL _cmd){
    LCGOrigDidLayout(self_,_cmd);
    // 未挂载时同帧 Tick 秒挂载;已挂载后 layout 每帧都来(SwiftUI滚动中频繁),
    // 再全量 Tick(找宿主遍历)就是滚动卡顿,节流到 0.5s 轮询节奏即可
    static NSTimeInterval last=0;
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    if(gLCGAttached&&now-last<2.0)return; // 已挂载靠 viewWillAppear/通知触发,layout 轮询降到2s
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
    // 只 hook HostingController 子类自身实现;继承自 UIViewController 时先加到子类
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
        LCGColumns(); // 预热设置缓存
        LCGCacheRead(); // 预热App列表缓存
        LCGTick(); // 立即挂,不等首个 timer
        for(double d=0.016;d<1.0;d+=0.05)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(d*NSEC_PER_SEC)),
                dispatch_get_main_queue(),^{LCGTick();});
        // 轻量轮询找宿主，后台/原版布局时直接跳过
        NSTimer *t=[NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer){
            LCGTick();
        }];
        t.tolerance=0.5;
        [NSNotificationCenter.defaultCenter addObserverForName:@"LCGChanged"
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            LCGTick();
            // 列数变化后已挂覆盖层立即重排
            UIWindow *w=KeyWindow();
            UIViewController *host=w?LCGFindHost(w.rootViewController):nil;
            LCGVC *g=host?objc_getAssociatedObject(host,kLCGAssoc):nil;
            if(g)[g applyColumns];
        }];
        // 镜像原生搜索框输入过滤卡片
        [NSNotificationCenter.defaultCenter addObserverForName:UITextFieldTextDidChangeNotification
            object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){
            UITextField *tf=n.object;
            if(![tf isKindOfClass:UITextField.class])return;
            NSString *ph=tf.placeholder?:@"";
            if(![ph containsString:@"搜索"]&&![ph localizedCaseInsensitiveContainsString:@"search"])return;
            UIWindow *w=KeyWindow();
            UIViewController *host=w?LCGFindHost(w.rootViewController):nil;
            LCGVC *g=host?objc_getAssociatedObject(host,kLCGAssoc):nil;
            if(g&&tf!=g.searchField){ g.query=tf.text?:@""; [g applyQuery]; } // 自带搜索框走searchChanged,不重复reload
        }];
        // 监听 Applications 目录变化:装/卸App当场刷新,不等切页/杀后台
        for(NSString *dir in LCGAppDirs()){
            int fd=open(dir.fileSystemRepresentation,O_EVTONLY);
            if(fd<0)continue;
            dispatch_source_t src=dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE,fd,
                DISPATCH_VNODE_WRITE|DISPATCH_VNODE_DELETE|DISPATCH_VNODE_RENAME,
                dispatch_get_main_queue());
            dispatch_source_set_event_handler(src,^{
                static NSTimeInterval lastFire=0;
                NSTimeInterval now=NSDate.date.timeIntervalSince1970;
                if(now-lastFire<0.3)return; lastFire=now; // 安装写多次,合并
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

// constructor 只装 hook,不读缓存/不扫描,启动零负担;宿主出现同帧挂载
__attribute__((constructor)) static void LCGInit(void){
    @try{
        NSString *bid=NSBundle.mainBundle.bundleIdentifier?:@"";
        // 只在 LC 本体进程工作:guest/SideStore/扩展不装
        if([bid containsString:@"sidestore"]||[bid containsString:@"SideStore"])return;
        SEL gi=NSSelectorFromString(@"guestAppInfo");
        if([NSUserDefaults respondsToSelector:gi]&&((id(*)(id,SEL))[NSUserDefaults methodForSelector:gi])(NSUserDefaults.class,gi))return;
        SEL ss=NSSelectorFromString(@"isSideStore");
        if([NSUserDefaults respondsToSelector:ss]&&((BOOL(*)(id,SEL))[NSUserDefaults methodForSelector:ss])(NSUserDefaults.class,ss))return;
        if([NSBundle.mainBundle.bundlePath containsString:@".appex"])return;
        LCGInstallLifecycleHook();
        dispatch_async(dispatch_get_main_queue(),^{ LCGStart(); });
    }@catch(NSException *e){}
}

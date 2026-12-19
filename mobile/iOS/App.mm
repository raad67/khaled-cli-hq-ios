#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Processor.h"
#include <atomic>
#include <cmath>
#include <initializer_list>

namespace {
UIColor *paint(unsigned hex){
    return [UIColor colorWithRed:((hex>>16)&255)/255.0 green:((hex>>8)&255)/255.0 blue:(hex&255)/255.0 alpha:1];
}
UIColor *paper(){return paint(0xf3f1e9);}
UIColor *subtle(){return paint(0xbab9af);}
UIColor *amber(){return paint(0xefaa3d);}
UIColor *panel(){return paint(0x242421);}
UIColor *ink(){return paint(0x161615);}
UIColor *mint(){return paint(0x7ad5b9);}
UIFont *mono(CGFloat size){return [UIFont monospacedSystemFontOfSize:size weight:UIFontWeightSemibold];}
UILabel *label(NSString *text,CGFloat size,UIColor *color,UIFontWeight weight=UIFontWeightRegular){
    UILabel *view=[UILabel new];view.text=text;view.textColor=color;view.numberOfLines=0;
    view.font=[[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:size weight:weight] maximumPointSize:size*1.4];
    view.adjustsFontForContentSizeCategory=YES;
    view.textAlignment=NSTextAlignmentRight;
    return view;
}
UILabel *technical(NSString *text,CGFloat size,UIColor *color){
    UILabel *l=label(text,size,color);l.font=mono(size);l.textAlignment=NSTextAlignmentLeft;
    l.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    l.adjustsFontSizeToFitWidth=YES;l.minimumScaleFactor=.74;l.numberOfLines=1;
    return l;
}
UIStackView *stack(NSArray<UIView *> *views,CGFloat gap,BOOL horizontal=NO){
    UIStackView *s=[[UIStackView alloc] initWithArrangedSubviews:views];
    s.axis=horizontal?UILayoutConstraintAxisHorizontal:UILayoutConstraintAxisVertical;
    s.alignment=UIStackViewAlignmentFill;s.spacing=gap;
    return s;
}
void rounded(UIView *v,CGFloat r){
    v.layer.cornerRadius=r;v.layer.cornerCurve=kCACornerCurveContinuous;v.clipsToBounds=YES;
}
void card(UIStackView *s){
    s.layoutMarginsRelativeArrangement=YES;
    s.directionalLayoutMargins=NSDirectionalEdgeInsetsMake(18,18,18,18);s.backgroundColor=panel();
    rounded(s,20);
}
UIButton *button(NSString *text,NSString *symbol,UIColor *bg,UIColor *fg,id target,SEL action){
    UIButtonConfiguration *cfg=[UIButtonConfiguration filledButtonConfiguration];
    cfg.baseBackgroundColor=bg;cfg.baseForegroundColor=fg;cfg.cornerStyle=UIButtonConfigurationCornerStyleLarge;
    cfg.image=[UIImage systemImageNamed:symbol];cfg.imagePadding=9;
    cfg.preferredSymbolConfigurationForImage=[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    cfg.attributedTitle=[[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName:[UIFont systemFontOfSize:16 weight:UIFontWeightSemibold]}];
    cfg.contentInsets=NSDirectionalEdgeInsetsMake(14,12,14,12);
    UIButton *b=[UIButton buttonWithConfiguration:cfg primaryAction:nil];b.accessibilityLabel=text;
    b.semanticContentAttribute=UISemanticContentAttributeForceRightToLeft;
    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];return b;
}
UIStackView *bars(){
    UIStackView *s=stack(@[],0,YES);s.distribution=UIStackViewDistributionFillEqually;
    s.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    for(int color:{0xd3d1c7,0xef9f27,0x5dcaa5,0x639922,0xd4537e,0xe24b4a,0x378add}){
        UIView *block=[UIView new];block.backgroundColor=paint(color);[s addArrangedSubview:block];
    }
    [s.heightAnchor constraintEqualToConstant:6].active=YES;rounded(s,3);return s;
}
NSURL *documents(){
    return [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
}
NSURL *tempBase(){return [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"HQWork" isDirectory:YES];}
NSString *localizedError(NSError *error){
    return error.localizedDescription?:@"تعذّرت قراءة المقطع";
}
}
@interface HQViewController : UIViewController <PHPickerViewControllerDelegate,UIDocumentPickerDelegate,UIDropInteractionDelegate>
-(void)receive:(NSSet<UIOpenURLContext *> *)contexts;
@end

@implementation HQViewController {
    UIScrollView *_scroll;
    UIStackView *_root,*_chooser,*_work,*_results;
    UISegmentedControl *_resolution;
    UILabel *_stage,*_filename,*_meter,*_badge,*_heading,*_hint;
    UIProgressView *_gauge;
    UIButton *_stop;
    NSMutableArray<NSURL *> *_completed;
    NSMutableArray *_queue;
    NSUInteger _total,_index,_failed,_review;
    int _side;
    BOOL _busy,_testing;
    std::atomic<bool> _cancelled;
    NSProgress *_loading;
    UIBackgroundTaskIdentifier _ticket;
    BOOL _previousIdle;
}
-(void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    self.view.backgroundColor=ink();
    self.view.semanticContentAttribute=UISemanticContentAttributeForceRightToLeft;
    _ticket=UIBackgroundTaskInvalid;
    _cancelled.store(false);
    _scroll=[UIScrollView new];_scroll.translatesAutoresizingMaskIntoConstraints=NO;
    _scroll.alwaysBounceVertical=YES;_scroll.showsVerticalScrollIndicator=NO;
    [self.view addSubview:_scroll];
    _badge=technical(@"STBY",12,mint());_badge.textAlignment=NSTextAlignmentRight;
    UILabel *brand=technical(@"khaled_cli  HQ   1.0.1",16,paper());
    UIStackView *top=stack(@[brand,_badge],10,YES);
    top.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;top.alignment=UIStackViewAlignmentCenter;
    [brand setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    _heading=label(@"جهّز مقطعك لتيك توك",28,paper(),UIFontWeightBold);
    _hint=label(@"اختر الدقة ثم المقطع. المعالجة على جهازك، والأصل يبقى مثل ما هو.",15,subtle());
    UIStackView *intro=stack(@[_heading,_hint],5);
    _resolution=[[UISegmentedControl alloc] initWithItems:@[@"4K",@"1440p",@"1080p"]];
    _resolution.selectedSegmentTintColor=amber();
    [_resolution setTitleTextAttributes:@{NSForegroundColorAttributeName:ink(),NSFontAttributeName:mono(14)} forState:UIControlStateSelected];
    [_resolution setTitleTextAttributes:@{NSForegroundColorAttributeName:paper(),NSFontAttributeName:mono(14)} forState:UIControlStateNormal];
    _resolution.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    _resolution.selectedSegmentIndex=MIN(2,MAX(0,[NSUserDefaults.standardUserDefaults integerForKey:@"quality"]));
    [_resolution addTarget:self action:@selector(remember) forControlEvents:UIControlEventValueChanged];
    [_resolution.heightAnchor constraintGreaterThanOrEqualToConstant:42].active=YES;
    UIStackView *settings=stack(@[label(@"حدّ الدقة",15,paper(),UIFontWeightSemibold),_resolution,
        label(@"المقاطع الأصغر تحتفظ بدقّتها. الحد الأقصى 120 فريم في الثانية حسب المصدر والجهاز.",13,subtle())],10);
    card(settings);
    UIButton *photos=button(@"من الصور",@"photo.on.rectangle",amber(),ink(),self,@selector(photos));
    UIButton *files=button(@"من الملفات",@"folder",paint(0x343430),paper(),self,@selector(files));
    UIStackView *row=stack(@[photos,files],10,YES);row.distribution=UIStackViewDistributionFillEqually;
    if(self.traitCollection.horizontalSizeClass==UIUserInterfaceSizeClassCompact && self.view.bounds.size.width<350)
        row.axis=UILayoutConstraintAxisVertical;
    UILabel *drop=label(@"أو اسحب مقطعًا هنا لبدء التجهيز",13,subtle());drop.textAlignment=NSTextAlignmentCenter;
    UIButton *trial=button(@"اختبر الجهاز بمقطع مرفق",@"play.circle",panel(),mint(),self,@selector(trial));
    _chooser=stack(@[settings,row,drop,trial],14);
    [_chooser setCustomSpacing:20 afterView:drop];
    _meter=technical(@"0%",13,amber());_filename=technical(@"",14,subtle());_filename.lineBreakMode=NSLineBreakByTruncatingMiddle;
    _stage=label(@"",19,paper(),UIFontWeightSemibold);
    _gauge=[[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _gauge.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    _gauge.trackTintColor=paint(0x42423d);_gauge.progressTintColor=amber();
    [_gauge.heightAnchor constraintEqualToConstant:6].active=YES;
    _stop=button(@"إلغاء المعالجة",@"xmark.circle",paint(0x3d2a28),paint(0xffaaa0),self,@selector(cancel));
    _work=stack(@[_filename,_stage,_gauge,_meter,_stop],16);card(_work);_work.hidden=YES;
    _results=stack(@[],14);_results.hidden=YES;
    UILabel *note=label(@"تلقى الناتج في «الملفات» داخل مجلد khaled_cli HQ. ارفع ملف MP4 نفسه من متصفح الكمبيوتر حسب توصية المطوّر. تيك توك قد يعيد ضغطه.",13,subtle());
    UILabel *credits=technical(@"H.264   /   MP4    •    @khaled_cli",11,paint(0x99988f));credits.textAlignment=NSTextAlignmentCenter;
    _root=stack(@[top,bars(),intro,_chooser,_work,_results,note,credits],20);
    [_root setCustomSpacing:12 afterView:top];_root.translatesAutoresizingMaskIntoConstraints=NO;
    [_scroll addSubview:_root];
    UILayoutGuide *frame=_scroll.frameLayoutGuide,*body=_scroll.contentLayoutGuide,*safe=self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *ideal=[_root.widthAnchor constraintEqualToAnchor:frame.widthAnchor constant:-40];ideal.priority=UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],[_scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],[_scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [body.widthAnchor constraintEqualToAnchor:frame.widthAnchor],[_root.centerXAnchor constraintEqualToAnchor:frame.centerXAnchor],
        [_root.topAnchor constraintEqualToAnchor:body.topAnchor constant:24],[_root.bottomAnchor constraintEqualToAnchor:body.bottomAnchor constant:-26],
        [_root.widthAnchor constraintLessThanOrEqualToConstant:570],[_root.widthAnchor constraintLessThanOrEqualToAnchor:frame.widthAnchor constant:-32],ideal]];
    [self.view addInteraction:[[UIDropInteraction alloc] initWithDelegate:self]];
}
-(void)remember { [NSUserDefaults.standardUserDefaults setInteger:_resolution.selectedSegmentIndex forKey:@"quality"]; }
-(void)photos {
    if(_busy)return;
    PHPickerConfiguration *cfg=[[PHPickerConfiguration alloc] init];
    cfg.filter=PHPickerFilter.videosFilter;cfg.selectionLimit=0;cfg.selection=PHPickerConfigurationSelectionOrdered;
    cfg.preferredAssetRepresentationMode=PHPickerConfigurationAssetRepresentationModeCurrent;
    PHPickerViewController *picker=[[PHPickerViewController alloc] initWithConfiguration:cfg];picker.delegate=self;
    [self presentViewController:picker animated:YES completion:nil];
}
-(void)picker:(PHPickerViewController*)picker didFinishPicking:(NSArray<PHPickerResult *>*)results {
    NSMutableArray *items=[NSMutableArray array];
    for(PHPickerResult *r in results)[items addObject:r.itemProvider];
    [picker dismissViewControllerAnimated:YES completion:^{[self start:items testing:NO];}];
}
-(void)files {
    if(_busy)return;
    UIDocumentPickerViewController *p=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeMovie] asCopy:NO];
    p.allowsMultipleSelection=YES;p.delegate=self;
    [self presentViewController:p animated:YES completion:nil];
}
-(void)documentPicker:(UIDocumentPickerViewController*)controller didPickDocumentsAtURLs:(NSArray<NSURL *>*)urls {
    [self start:urls testing:NO];
}
-(void)receive:(NSSet<UIOpenURLContext*>*)contexts {
    [self loadViewIfNeeded];
    NSMutableArray *items=[NSMutableArray array];
    for(UIOpenURLContext *item in contexts)if(item.URL.isFileURL)[items addObject:item.URL];
    if(_busy){
        if(!_cancelled.load()){[_queue addObjectsFromArray:items];_total+=items.count;}return;
    }
    [self start:items testing:NO];
}
-(BOOL)dropInteraction:(UIDropInteraction*)interaction canHandleSession:(id<UIDropSession>)session{
    return !_busy&&[session hasItemsConformingToTypeIdentifiers:@[UTTypeMovie.identifier]];
}
-(UIDropProposal *)dropInteraction:(UIDropInteraction *)interaction sessionDidUpdate:(id<UIDropSession>)session {
    return [[UIDropProposal alloc] initWithDropOperation:_busy?UIDropOperationCancel:UIDropOperationCopy];
}
-(void)dropInteraction:(UIDropInteraction*)interaction performDrop:(id<UIDropSession>)session{
    NSMutableArray *items=[NSMutableArray array];
    for(UIDragItem *item in session.items)if([item.itemProvider hasItemConformingToTypeIdentifier:UTTypeMovie.identifier])[items addObject:item.itemProvider];
    [self start:items testing:NO];
}
-(void)trial{
    NSURL *url=[NSBundle.mainBundle URLForResource:@"Test" withExtension:@"mov"];
    if(url)[self start:@[url] testing:YES];
}
-(void)start:(NSArray*)items testing:(BOOL)testing {
    if(!items.count||_busy)return;
    _queue=[items mutableCopy];_index=0;_total=items.count;_failed=0;_review=0;
    _completed=[NSMutableArray array];_busy=YES;_testing=testing;_cancelled.store(false);
    _side=_resolution.selectedSegmentIndex==0?2160:(_resolution.selectedSegmentIndex==1?1440:1080);
    for(UIView *v in _results.arrangedSubviews)[v removeFromSuperview];
    _chooser.hidden=YES;_work.hidden=NO;_stop.enabled=YES;_results.hidden=YES;
    _heading.text=testing?@"اختبار المعالجة على جهازك":@"جارٍ تجهيز الفيديو";
    _hint.text=testing?@"المقطع فيه صوت و60 فريم. الاختبار يمر بجميع مراحل المعالجة والحفظ.":@"خلّ التطبيق مفتوحًا لين يكتمل الفحص والحفظ.";
    _badge.text=@"REC";_badge.textColor=paint(0xff7566);
    [_scroll setContentOffset:CGPointZero animated:NO];
    UIApplication *app=UIApplication.sharedApplication;
    _previousIdle=app.idleTimerDisabled;app.idleTimerDisabled=YES;
    __weak HQViewController *weakSelf=self;
    _ticket=[app beginBackgroundTaskWithName:@"HQ export" expirationHandler:^{
        [weakSelf cancel];[weakSelf endTicket];
    }];
    [self next];
}
-(void)endTicket{
    if(_ticket!=UIBackgroundTaskInvalid){
        [UIApplication.sharedApplication endBackgroundTask:_ticket];_ticket=UIBackgroundTaskInvalid;
    }
}
-(void)cancel{
    _cancelled.store(true);_stop.enabled=NO;_stage.text=@"جارٍ الإلغاء";[_loading cancel];
}
-(void)progress:(double)p stage:(NSString*)text {
    if(_cancelled.load())return;
    _gauge.progress=p;_stage.text=text;
    _meter.text=[NSString stringWithFormat:@"%3.0f%%    ·    %lu / %lu",floor(100*p),(unsigned long)_index,(unsigned long)_total];
}

-(void)next{
    _loading=nil;
    if(!_queue.count||_cancelled.load()){[self finish];return;}
    ++_index;
    id item=_queue.firstObject;[_queue removeObjectAtIndex:0];
    NSURL *scratch=[tempBase() URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSError *err=nil;
    BOOL created=[NSFileManager.defaultManager createDirectoryAtURL:scratch withIntermediateDirectories:YES attributes:nil error:&err];
    BOOL file=[item isKindOfClass:NSURL.class];
    NSString *name=file?[(NSURL*)item lastPathComponent]:[(NSItemProvider*)item suggestedName];
    if(!name.length)name=[NSString stringWithFormat:@"Clip-%lu",(unsigned long)_index];
    _filename.text=name;
    [self progress:0 stage:@"جلب المقطع"];
    if(!created){[self result:nil name:name message:localizedError(err)];return;}
    if(file){[self process:item name:name folder:scratch preparation:nil];return;}
    NSItemProvider *provider=item;
    NSString *type=UTTypeMovie.identifier;
    for(NSString *identifier in provider.registeredTypeIdentifiers){
        UTType *ut=[UTType typeWithIdentifier:identifier];
        if([ut conformsToType:UTTypeMovie]){type=identifier;break;}
    }
    _loading=[provider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url,NSError *error){
        @autoreleasepool{
            NSURL *local=nil;NSError *copyError=error;
            if(url&&!self->_cancelled.load()){
                NSString *ext=url.pathExtension.length?url.pathExtension:@"mov";
                NSURL *target=[scratch URLByAppendingPathComponent:[@"import" stringByAppendingPathExtension:ext]];
                if([NSFileManager.defaultManager copyItemAtURL:url toURL:target error:&copyError])local=target;
            }
            [self process:local name:name folder:scratch preparation:copyError];
        }
    }];
}
-(void)process:(NSURL*)url name:(NSString*)name folder:(NSURL*)scratch preparation:(NSError*)importError{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        @autoreleasepool{
            __block HQReport *report=nil;
            __block NSError *error=importError;
            __block double last=0;
            HQUpdate update=^BOOL(double p,NSString *phase){
                if(self->_cancelled.load())return NO;
                double now=NSProcessInfo.processInfo.systemUptime;
                if(last==0||now-last>0.12||p>=.998){
                    last=now;
                    dispatch_async(dispatch_get_main_queue(),^{[self progress:p stage:phase];});
                }
                return YES;
            };
            if(url&&!self->_cancelled.load()){
                BOOL scoped=[url startAccessingSecurityScopedResource];
                @try{
                    // Prepare the selected file in place. A coordinated read also materializes iCloud files.
                    void (^work)(NSURL*)=^(NSURL *real){
                        NSError *processing=nil;
                        report=HQProcess(real,name,scratch,documents(),self->_side,update,&processing);
                        error=processing;
                    };
                    if([url.path hasPrefix:scratch.path]||[url.path hasPrefix:NSBundle.mainBundle.bundlePath]){
                        work(url);
                    }else{
                        NSError *access=nil;
                        NSFileCoordinator *coordinator=[[NSFileCoordinator alloc] initWithFilePresenter:nil];
                        [coordinator coordinateReadingItemAtURL:url options:NSFileCoordinatorReadingWithoutChanges error:&access byAccessor:work];
                        if(access)error=access;
                    }
                }@catch(NSException *exception){
                    error=[NSError errorWithDomain:@"HQ" code:2 userInfo:@{NSLocalizedDescriptionKey:exception.reason?:@"تعذّر فتح الملف"}];
                }@finally{
                    if(scoped)[url stopAccessingSecurityScopedResource];
                }
            }
            NSString *message=report?nil:localizedError(error);
            if(self->_testing&&report&&[url isEqual:[NSBundle.mainBundle URLForResource:@"Test" withExtension:@"mov"]]){
                if(report.frames!=60||report.declared!=600||!report.hasAudio||report.width!=360||report.height!=640){
                    message=@"الملف التجريبي ما طابق العدد أو الصوت أو الاتجاه المتوقع.";
                    [NSFileManager.defaultManager removeItemAtURL:report.url error:nil];report=nil;
                }
            }
            [NSFileManager.defaultManager removeItemAtURL:scratch error:nil];
            dispatch_async(dispatch_get_main_queue(),^{[self result:report name:name message:message];});
        }
    });
}
-(void)result:(HQReport*)report name:(NSString*)name message:(NSString*)message{
#if defined(HQ_SIM_TEST)
    if(_testing&&[NSProcessInfo.processInfo.arguments containsObject:@"--test-video"]){
        NSDictionary *status=@{@"passed":@(report!=nil&&report.finalDecoded),@"description":report.detail?:message?:@"No result",
            @"result":report.url.lastPathComponent?:@"",@"count":@(report.frames),@"declared":@(report.declared),
            @"audio":@(report.hasAudio),@"width":@(report.width),@"height":@(report.height)};
        NSData *data=[NSJSONSerialization dataWithJSONObject:status options:NSJSONWritingPrettyPrinted error:nil];
        [data writeToURL:[documents() URLByAppendingPathComponent:@"self-test.json"] atomically:YES];
    }
#endif
    if(report){
        if(report.finalDecoded)[_completed addObject:report.url];else ++_review;
        UILabel *title=technical(report.url.lastPathComponent,13,report.finalDecoded?mint():amber());title.lineBreakMode=NSLineBreakByTruncatingMiddle;
        UILabel *data=technical(report.summary,13,paper());
        UIStackView *item=stack(@[title,data,label(report.detail,14,subtle())],10);
        card(item);[_results addArrangedSubview:item];
    }else if(!_cancelled.load()){
        ++_failed;
        UIStackView *item=stack(@[technical(name,13,paint(0xff8d7c)),label(message?:@"ما اكتملت المعالجة",15,paper())],8);
        card(item);[_results addArrangedSubview:item];
    }
    [self next];
}
-(void)finish{
    BOOL cancelled=_cancelled.load();
    _busy=NO;_loading=nil;[_queue removeAllObjects];
    UIApplication.sharedApplication.idleTimerDisabled=_previousIdle;[self endTicket];
    _work.hidden=YES;_results.hidden=NO;
    if(cancelled){_heading.text=@"أُلغيت المعالجة";_badge.text=@"STOP";_badge.textColor=amber();}
    else if(_review){_heading.text=@"تعذّر تأكيد الملف النهائي";_badge.text=@"CHECK";_badge.textColor=amber();}
    else if(_failed){_heading.text=_completed.count?@"اكتمل جزء من المقاطع":@"ما اكتملت المعالجة";_badge.text=@"CHECK";_badge.textColor=paint(0xff8272);}
    else{_heading.text=_testing?@"نجح اختبار الجهاز":@"تم الفحص والحفظ";_badge.text=@"OK";_badge.textColor=mint();}
    if(_completed.count){
        _hint.text=[NSString stringWithFormat:@"المقاطع اللي اجتازت الفحص في «الملفات»  %lu من %lu",(unsigned long)_completed.count,(unsigned long)_total];
        UIButton *save=button(@"حفظ نسخة في مجلد آخر",@"folder.badge.plus",amber(),ink(),self,@selector(exportFiles));
        [_results insertArrangedSubview:save atIndex:0];
    }else if(_review)_hint.text=@"حفظت نسخة للفحص باسم فيه CHECK. لا ترفعها قبل التأكد من سلامتها.";
    else _hint.text=@"ما انحفظ أي ناتج. مقاطعك الأصلية ما تغيّرت.";
    [_results addArrangedSubview:button(@"تجهيز مقطع جديد",@"plus",panel(),paper(),self,@selector(reset))];
    [_scroll setContentOffset:CGPointZero animated:NO];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification,_heading);
}
-(void)exportFiles{
    if(!_completed.count)return;
    NSMutableArray *present=[NSMutableArray array];
    for(NSURL *url in _completed)if([NSFileManager.defaultManager fileExistsAtPath:url.path])[present addObject:url];
    if(!present.count){_hint.text=@"الملفات انحذفت أو انتقلت من مجلد التطبيق.";return;}
    UIDocumentPickerViewController *p=[[UIDocumentPickerViewController alloc] initForExportingURLs:present asCopy:YES];
    [self presentViewController:p animated:YES completion:nil];
}
-(void)reset{
    _chooser.hidden=NO;_results.hidden=YES;_work.hidden=YES;
    _heading.text=@"جهّز مقطعك لتيك توك";
    _hint.text=@"اختر الدقة ثم المقطع. المعالجة على جهازك، والأصل يبقى مثل ما هو.";
    _badge.text=@"STBY";_badge.textColor=mint();
    [_scroll setContentOffset:CGPointZero animated:NO];
}
@end

@interface HQScene : UIResponder<UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation HQScene
-(void)scene:(UIScene*)scene willConnectToSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options{
    if(![scene isKindOfClass:UIWindowScene.class])return;
    HQViewController *controller=[HQViewController new];
    self.window=[[UIWindow alloc] initWithWindowScene:(UIWindowScene*)scene];
    self.window.rootViewController=controller;[self.window makeKeyAndVisible];
    if(options.URLContexts.count)[controller receive:options.URLContexts];
#if defined(HQ_SIM_TEST)
    NSArray *args=NSProcessInfo.processInfo.arguments;
    if([args containsObject:@"--test-video"]){
        NSURL *test=nil;
        if([args containsObject:@"one"])test=[NSBundle.mainBundle URLForResource:@"one" withExtension:@"mov"];
        if([args containsObject:@"minute"])test=[NSBundle.mainBundle URLForResource:@"minute" withExtension:@"mp4"];
        if(test)[controller start:@[test] testing:YES];
        else [controller trial];
    }
#endif
}
-(void)scene:(UIScene*)scene openURLContexts:(NSSet<UIOpenURLContext*>*)contexts{
    [(HQViewController*)self.window.rootViewController receive:contexts];
}
@end
@interface HQDelegate:UIResponder<UIApplicationDelegate>
@end
@implementation HQDelegate
-(BOOL)application:(UIApplication*)app didFinishLaunchingWithOptions:(NSDictionary*)options{
    // Remove scratch from a previous interrupted export only.
    [NSFileManager.defaultManager removeItemAtURL:tempBase() error:nil];
    return YES;
}
-(UISceneConfiguration*)application:(UIApplication*)app configurationForConnectingSceneSession:(UISceneSession*)session options:(UISceneConnectionOptions*)options{
    UISceneConfiguration *cfg=[[UISceneConfiguration alloc] initWithName:@"HQ" sessionRole:session.role];
    cfg.delegateClass=HQScene.class;return cfg;
}
@end
int main(int argc,char** argv){
    @autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(HQDelegate.class));}
}

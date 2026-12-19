#import "Processor.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <Accelerate/Accelerate.h>
#import <AudioToolbox/AudioToolbox.h>
#include "../Core/HQ.hpp"
#include <cmath>
#include <algorithm>
#include <memory>
#include <stdexcept>
#include <cstdio>
#include <unistd.h>
@implementation HQReport
@end

namespace {
[[noreturn]] void fail(NSString *message) {
    throw std::runtime_error(message.UTF8String ?: "Processing failed");
}
void need(bool ok,NSString *message){ if(!ok)fail(message); }
NSString *diagnosis(NSString *stage,NSError *err) {
    return err?[NSString stringWithFormat:@"%@\n%@ (%@ %ld)",stage,err.localizedDescription,err.domain,(long)err.code]:stage;
}
void tick(HQUpdate update,double p,NSString *phase){
    if(!update(p,phase))fail(@"أُلغيت المعالجة");
}
template<typename T> struct Hold {
    T value;
    explicit Hold(T x=nullptr):value(x){}
    ~Hold(){ reset(); }
    Hold(const Hold&)=delete;
    Hold& operator=(const Hold&)=delete;
    void reset(T next=nullptr){if(value)CFRelease(value);value=next;}
};
AVURLAsset *openAsset(NSURL *url){
    return [AVURLAsset URLAssetWithURL:url options:@{AVURLAssetPreferPreciseDurationAndTimingKey:@YES}];
}
AVAssetReader *reader(AVAsset *asset, AVAssetReaderOutput *out, CMTimeRange time=kCMTimeRangeInvalid) {
    NSError *err=nil;
    AVAssetReader *r=[[AVAssetReader alloc] initWithAsset:asset error:&err];
    if(!r)fail(diagnosis(@"تعذّر فتح المقطع",err));
    need([r canAddOutput:out],@"جهازك ما يدعم قراءة هذا المسار");
    out.alwaysCopiesSampleData=NO;
    [r addOutput:out];
    if(CMTIMERANGE_IS_VALID(time))r.timeRange=time;
    if(![r startReading])fail(diagnosis(@"تعذّرت قراءة المقطع",r.error));
    return r;
}
void checkReader(AVAssetReader *r){
    if(r.status==AVAssetReaderStatusFailed||r.status==AVAssetReaderStatusCancelled)
        fail(diagnosis(@"توقفت قراءة الملف",r.error));
}
AVAssetReaderTrackOutput *videoOut(AVAssetTrack *track,BOOL hdr){
    OSType fmt=hdr?kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    return [[AVAssetReaderTrackOutput alloc] initWithTrack:track outputSettings:@{
        (id)kCVPixelBufferPixelFormatTypeKey:@(fmt),
        (id)kCVPixelBufferIOSurfacePropertiesKey:@{}
    }];
}
// The compressed reader may emit a marker with zero samples, for example
// EndsPreviousSampleDuration. Use one definition of a displayed picture for
// timing, encoding and decoding the result. Never count the container packets.
bool displayable(CMSampleBufferRef sample){
    if(!CMSampleBufferGetImageBuffer(sample))return false;
    CFArrayRef attrs=CMSampleBufferGetSampleAttachmentsArray(sample,false);
    if(attrs&&CFArrayGetCount(attrs)){
        auto one=(CFDictionaryRef)CFArrayGetValueAtIndex(attrs,0);
        if(CFDictionaryGetValue(one,kCMSampleAttachmentKey_DoNotDisplay)==kCFBooleanTrue)return false;
    }
    return true;
}
CMSampleBufferRef copyPicture(AVAssetReader *r,AVAssetReaderTrackOutput *out){
    while(true){
        auto sample=[out copyNextSampleBuffer];
        if(!sample){checkReader(r);return nullptr;}
        if(displayable(sample))return sample;
        CFRelease(sample);
        checkReader(r);
    }
}
CMSampleBufferRef copyAudio(AVAssetReader *r,AVAssetReaderTrackOutput *out){
    while(true){
        auto sample=[out copyNextSampleBuffer];
        if(!sample){checkReader(r);return nullptr;}
        if(CMSampleBufferGetNumSamples(sample)>0 && CMSampleBufferGetDataBuffer(sample))return sample;
        CFRelease(sample);
        checkReader(r);
    }
}
std::vector<double> timestamps(AVAsset *asset,AVAssetTrack *track,bool hdr,HQUpdate update){
    AVAssetReaderTrackOutput *v=videoOut(track,hdr);
    AVAssetReader *r=reader(asset,v,track.timeRange);
    std::vector<double> pts;
    double dur=CMTimeGetSeconds(track.timeRange.duration),start=CMTimeGetSeconds(track.timeRange.start);
    bool usable=true;
    tick(update,0,@"قياس توقيت الصور الفعلية");
    while(true){@autoreleasepool{
        Hold<CMSampleBufferRef> sb(copyPicture(r,v));
        if(!sb.value)break;
        if(pts.size()>=hq::MaxFrames)
            fail(@"تجاوز الفيديو مليون صورة مفكوكة. قسّم المقطع إلى أجزاء أصغر.");
        CMTime stamp=CMSampleBufferGetOutputPresentationTimeStamp(sb.value);
        if(!CMTIME_IS_NUMERIC(stamp))stamp=CMSampleBufferGetPresentationTimeStamp(sb.value);
        const double t=CMTimeGetSeconds(stamp)-start;
        if(!std::isfinite(t)||(!pts.empty()&&t<pts.back()))usable=false;
        pts.push_back(t);
        if(pts.size()%8==1)tick(update,usable?0.16*std::clamp(t/dur,0.,1.):0.,@"قياس توقيت الصور الفعلية");
    }}
    checkReader(r);
    need(!pts.empty(),@"تعذّر فك أي صورة من الفيديو. جرّب فتح النسخة الأصلية من الملفات.");
    // A sample can carry a picture and no valid timestamp. Keep its slot so
    // the second pass always addresses the same pictures, even in that case.
    if(!usable||pts.back()<=pts.front()){
        for(size_t j=0;j<pts.size();++j)pts[j]=dur*double(j)/pts.size();
    }
    return pts;
}
bool isHDR(AVAssetTrack *t){
    if([t hasMediaCharacteristic:AVMediaCharacteristicContainsHDRVideo])return true;
    for(id item in t.formatDescriptions) {
        auto desc=(__bridge CMFormatDescriptionRef)item;
        CFTypeRef transfer=CMFormatDescriptionGetExtension(desc,kCMFormatDescriptionExtension_TransferFunction);
        if(transfer&&(CFEqual(transfer,kCVImageBufferTransferFunction_ITU_R_2100_HLG)||
                      CFEqual(transfer,kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ)))return true;
    }
    return false;
}
struct PixelLock{
    CVPixelBufferRef b;
    explicit PixelLock(CVPixelBufferRef p):b(p){
        need(CVPixelBufferLockBaseAddress(b,kCVPixelBufferLock_ReadOnly)==kCVReturnSuccess,@"تعذّر فحص صورة");
    }
    ~PixelLock(){CVPixelBufferUnlockBaseAddress(b,kCVPixelBufferLock_ReadOnly);}
};
// Save a small luma reference for EVERY picture before the encoder. The second pass
// decodes the encoded stream. These temporary frames never enter the exported MP4.
class Pictures {
    std::unique_ptr<FILE,int(*)(FILE*)> f;
    size_t w,h;
    std::vector<uint8_t> luma,ref,rgb;
    void shrink(CVPixelBufferRef pixel){
        PixelLock lock(pixel);
        vImage_Buffer target{luma.data(),h,w,w};
        vImage_Error err;
        auto fmt=CVPixelBufferGetPixelFormatType(pixel);
        if(fmt==kCVPixelFormatType_32BGRA){
            vImage_Buffer src{CVPixelBufferGetBaseAddress(pixel),CVPixelBufferGetHeight(pixel),CVPixelBufferGetWidth(pixel),CVPixelBufferGetBytesPerRow(pixel)};
            vImage_Buffer small{rgb.data(),h,w,w*4};
            err=vImageScale_ARGB8888(&src,&small,nullptr,kvImageNoFlags);
            const int16_t weights[]={254,2516,748,0}; // Rec.709, legal range
            if(!err)err=vImageMatrixMultiply_ARGB8888ToPlanar8(&small,&target,weights,4096,nullptr,16*4096+2048,kvImageNoFlags);
        }else{
            need(fmt==kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange||fmt==kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,@"صيغة ألوان غير متوقعة أثناء الفحص");
            vImage_Buffer src{CVPixelBufferGetBaseAddressOfPlane(pixel,0),CVPixelBufferGetHeightOfPlane(pixel,0),CVPixelBufferGetWidthOfPlane(pixel,0),CVPixelBufferGetBytesPerRowOfPlane(pixel,0)};
            err=vImageScale_Planar8(&src,&target,nullptr,kvImageNoFlags);
            if(fmt==kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
                for(auto& v:luma)v=16+(v*219+127)/255;
        }
        need(err==kvImageNoError,@"فشل تصغير الصورة للمقارنة");
    }
public:
    double worst=INFINITY;
    Pictures(NSURL *url,hq::Dimensions dim):f(fopen(url.fileSystemRepresentation,"w+b"),fclose){
        need(f!=nullptr,@"ما قدرت أفتح ملف الفحص المؤقت");
        double factor=std::min(1.,160./std::max(dim.width,dim.height));
        w=std::max(1L,lround(dim.width*factor));h=std::max(1L,lround(dim.height*factor));
        ref.resize(w*h);luma.resize(w*h);rgb.resize(w*h*4);
    }
    void record(CVPixelBufferRef p){
        shrink(p);need(fwrite(luma.data(),1,luma.size(),f.get())==luma.size(),@"المساحة المتاحة ما تكفي لفحص المقطع");
    }
    void begin(){worst=INFINITY;clearerr(f.get());need(fflush(f.get())==0&&fseeko(f.get(),0,SEEK_SET)==0,@"فشل فتح صور المقارنة");}
    void compare(CVPixelBufferRef p) {
        shrink(p);
        need(fread(ref.data(),1,ref.size(),f.get())==ref.size(),@"عدد الفريمات تغيّر أثناء الترميز");
        worst=std::min(worst,hq::psnr(luma.data(),ref.data(),ref.size()));
    }
    void finish(){
        need(fgetc(f.get())==EOF && !ferror(f.get()),@"الملف الناتج ناقص فريمات");
        if(worst<35.0)fail([NSString stringWithFormat:@"وقفت الحفظ لأن أضعف فريم سجّل %.1f dB. المطلوب 35 dB أو أكثر.",worst]);
    }
};
struct Setup {
    hq::Plan timing;
    hq::Dimensions size;
    bool hdr,render;
    CGAffineTransform orientation;
    double duration;
    int rate;
    CMTime start;
    CMTime at(size_t n) const{return CMTimeAdd(start,CMTimeMake(int64_t(n)*timing.den,timing.num));}
    double tolerance()const{return std::max({0.05,2.0/timing.fps(),duration*0.002});}
};
NSDictionary *encoding(const Setup& s){
    return @{AVVideoCodecKey:AVVideoCodecTypeH264,AVVideoWidthKey:@(s.size.width),AVVideoHeightKey:@(s.size.height),
        AVVideoColorPropertiesKey:@{
            AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2
        },AVVideoCompressionPropertiesKey:@{
            AVVideoProfileLevelKey:AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAverageBitRateKey:@(s.rate),
            AVVideoAllowFrameReorderingKey:@NO,
            AVVideoExpectedSourceFrameRateKey:@(lround(s.timing.fps())),
            AVVideoMaxKeyFrameIntervalKey:@(lround(s.timing.fps())*2)
        }};
}
NSDictionary *pcm(){
    return @{AVFormatIDKey:@(kAudioFormatLinearPCM),AVSampleRateKey:@48000,
             AVNumberOfChannelsKey:@2,AVLinearPCMBitDepthKey:@16,AVLinearPCMIsFloatKey:@NO,
             AVLinearPCMIsBigEndianKey:@NO,AVLinearPCMIsNonInterleaved:@NO};
}
void render(CIContext *context,CGColorSpaceRef rec709,const Setup& s,CVPixelBufferRef source,CVPixelBufferRef output){
    CIImage *img=[CIImage imageWithCVPixelBuffer:source options:@{kCIImageToneMapHDRtoSDR:@(s.hdr)}];
    // preferredTransform is in top-left display coordinates, CI uses bottom-left.
    CGAffineTransform a=s.orientation;
    img=[img imageByApplyingTransform:CGAffineTransformMake(a.a,-a.b,-a.c,a.d,0,0)];
    CGRect e=img.extent;
    need(!CGRectIsEmpty(e)&&!CGRectIsInfinite(e),@"تعذّر ضبط اتجاه المقطع");
    img=[img imageByApplyingTransform:CGAffineTransformMakeTranslation(-e.origin.x,-e.origin.y)];
    CGFloat sx=s.size.width/e.size.width,sy=s.size.height/e.size.height;
    if(std::abs(sx-1)>0.00001||std::abs(sy-1)>0.00001)
        img=[img imageByApplyingTransform:CGAffineTransformMakeScale(sx,sy) highQualityDownsample:YES];
    CVBufferSetAttachment(output,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_709_2,kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(output,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(output,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_709_2,kCVAttachmentMode_ShouldPropagate);
    [context render:img toCVPixelBuffer:output bounds:CGRectMake(0,0,s.size.width,s.size.height) colorSpace:rec709];
}

// Use independent readers to avoid interleaving pressure during long 4K encodes.
void encode(AVAsset *asset,AVAssetTrack *v,AVAssetTrack *a,NSURL *url,
            const Setup& s,Pictures& pictures,HQUpdate update){
    NSError *err=nil;
    AVAssetWriter *writer=[[AVAssetWriter alloc] initWithURL:url fileType:AVFileTypeMPEG4 error:&err];
    if(!writer)fail(diagnosis(@"فشل إنشاء الملف المؤقت",err));
    writer.movieFragmentInterval=kCMTimeInvalid;
    writer.shouldOptimizeForNetworkUse=NO;
    int scale=s.timing.num;
    if(scale<1000)scale*=1000;
    writer.movieTimeScale=scale;
    NSDictionary *settings=encoding(s);
    need([writer canApplyOutputSettings:settings forMediaType:AVMediaTypeVideo],@"إعدادات H.264 غير مدعومة على هذا الجهاز. جرّب دقة أقل.");
    AVAssetWriterInput *video=[[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:settings];
    video.expectsMediaDataInRealTime=NO;
    video.mediaTimeScale=scale;
    need([writer canAddInput:video],@"تعذّر إنشاء مسار الفيديو");
    [writer addInput:video];
    OSType pixelType=s.render?kCVPixelFormatType_32BGRA:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    NSDictionary *attrs=@{(id)kCVPixelBufferPixelFormatTypeKey:@(pixelType),
        (id)kCVPixelBufferWidthKey:@(s.size.width),(id)kCVPixelBufferHeightKey:@(s.size.height),
        (id)kCVPixelBufferIOSurfacePropertiesKey:@{},(id)kCVPixelBufferMetalCompatibilityKey:@YES};
    AVAssetWriterInputPixelBufferAdaptor *adaptor=[[AVAssetWriterInputPixelBufferAdaptor alloc]
        initWithAssetWriterInput:video sourcePixelBufferAttributes:attrs];
    auto vo=videoOut(v,s.hdr);
    AVAssetReader *vr=reader(asset,vo,v.timeRange);
    AVAssetWriterInput *audio=nil;
    AVAssetReaderTrackOutput *ao=nil;
    AVAssetReader *ar=nil;
    if(a){
        ao=[[AVAssetReaderTrackOutput alloc] initWithTrack:a outputSettings:pcm()];
        ar=reader(asset,ao,v.timeRange);
        NSDictionary *aac=@{AVFormatIDKey:@(kAudioFormatMPEG4AAC),AVSampleRateKey:@48000,
                             AVNumberOfChannelsKey:@2,AVEncoderBitRateKey:@192000};
        audio=[[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:aac];
        audio.expectsMediaDataInRealTime=NO;
        need([writer canAddInput:audio],@"تعذّر تجهيز صوت AAC");
        [writer addInput:audio];
    }
    CIContext *ctx=s.render?[CIContext contextWithOptions:@{kCIContextCacheIntermediates:@NO}]:nil;
    Hold<CGColorSpaceRef> cs(CGColorSpaceCreateWithName(kCGColorSpaceITUR_709));
    if(s.render)need(ctx!=nil&&cs.value,@"تعذّر بدء معالجة الألوان");
    if(![writer startWriting])fail(diagnosis(@"تعذّر بدء ترميز H.264",writer.error));
    [writer startSessionAtSourceTime:s.start];
    const auto& order=s.timing.source;
    size_t i=0,j=0,acount=0;
    bool vd=false,ad=!a;
    double lastMove=NSProcessInfo.processInfo.systemUptime;
    NSString *stage=s.hdr?@"تحويل HDR إلى SDR وترميز الفيديو":a?@"ترميز الفيديو والصوت":@"ترميز الفيديو";
    Hold<CVPixelBufferRef> pixel;
    @try {
        while(!vd||!ad){@autoreleasepool{
            tick(update,0.16+0.47*i/order.size(),stage);
            if(writer.status!=AVAssetWriterStatusWriting)
                fail(diagnosis(@"توقّف ترميز الفيديو. جرّب دقة أقل.",writer.error));
            bool moved=false;
            if(!vd && video.readyForMoreMediaData){
                moved=true;
                if(i==order.size()){
                    [video markAsFinished];vd=true;
                    [vr cancelReading];
                }else{
                    if(!pixel.value){
                        Hold<CMSampleBufferRef> sb(copyPicture(vr,vo));
                        if(!sb.value){
                            checkReader(vr);fail([NSString stringWithFormat:@"توقّف فك الفيديو عند الفريم %zu من %zu",i,order.size()]);
                        }
                        auto buf=CMSampleBufferGetImageBuffer(sb.value);
                        need(buf!=nullptr,@"تعذّر فك إحدى الصور");
                        if(j==order[i]){
                            if(s.render){
                                CVPixelBufferPoolRef pool=adaptor.pixelBufferPool;
                                need(pool&&CVPixelBufferPoolCreatePixelBuffer(nullptr,pool,&pixel.value)==kCVReturnSuccess,@"تعذّر حجز الذاكرة. جرّب دقة أقل.");
                                render(ctx,cs.value,s,buf,pixel.value);
                            }else{
                                need(CVPixelBufferGetWidth(buf)==size_t(s.size.width)&&CVPixelBufferGetHeight(buf)==size_t(s.size.height),@"أبعاد الصورة تغيّرت أثناء القراءة");
                                pixel.reset(CVPixelBufferRetain(buf));
                            }
                        }
                        ++j;
                    }
                    if(pixel.value){
                        pictures.record(pixel.value);
                        if(![adaptor appendPixelBuffer:pixel.value withPresentationTime:s.at(i)])
                            fail(diagnosis(@"رفض الجهاز ترميز الفريم. جرّب دقة أقل.",writer.error));
                        ++i;
                        if(i==order.size()||order[i]!=order[i-1])pixel.reset();
                    }
                }
            }
            if(!ad&&audio.readyForMoreMediaData){
                moved=true;
                Hold<CMSampleBufferRef> sb(copyAudio(ar,ao));
                if(!sb.value){
                    checkReader(ar);need(acount>0,@"المصدر فيه مسار صوت لكن ما قدرت أقرأه");
                    [audio markAsFinished];ad=true;
                }else{
                    if(![audio appendSampleBuffer:sb.value])fail(diagnosis(@"فشل ترميز الصوت",writer.error));
                    acount+=CMSampleBufferGetNumSamples(sb.value);
                }
            }
            if(moved)lastMove=NSProcessInfo.processInfo.systemUptime;
            else{
                need(NSProcessInfo.processInfo.systemUptime-lastMove<90,@"تأخر المُرمّز. افتح التطبيق مجددًا وجرّب دقة أقل.");
                usleep(2500);
            }
        }}
        need(i==order.size()&&i>0,@"عدد الصور المكتوبة غير صحيح");
        if(writer.status!=AVAssetWriterStatusWriting)fail(diagnosis(@"ما اكتملت الكتابة",writer.error));
        [writer endSessionAtSourceTime:s.at(i)];
        dispatch_semaphore_t done=dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{dispatch_semaphore_signal(done);}];
        double end=NSProcessInfo.processInfo.systemUptime+180;
        while(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/4))){
            tick(update,.64,@"إنهاء ملف الفيديو");
            need(NSProcessInfo.processInfo.systemUptime<end,@"انتهت مهلة كتابة الملف");
        }
        if(writer.status!=AVAssetWriterStatusCompleted)
            fail(diagnosis(@"فشل حفظ الفيديو المُرمّز",writer.error));
    } @finally {
        if(writer.status==AVAssetWriterStatusWriting)[writer cancelWriting];
        if(vr.status==AVAssetReaderStatusReading)[vr cancelReading];
        if(ar.status==AVAssetReaderStatusReading)[ar cancelReading];
        [ctx clearCaches];
    }
}
// Apple's decoder should see only the actual presentation interval. Do not ask it
// to decode placeholder entries beyond the edit list.
void audit(NSURL *file,const Setup& s,bool sound,Pictures& pictures,HQUpdate update){
    AVAsset *asset=openAsset(file);
    AVAssetTrack *v=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVAssetTrack *a=[asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    need(v!=nil,@"الفيديو المُرمّز ما فيه صورة");
    need((a!=nil)==sound,@"حالة مسار الصوت تغيّرت");
    need(std::abs(CMTimeGetSeconds(v.timeRange.duration)-s.duration)<=s.tolerance(),@"مدة الفيديو تغيّرت أثناء الترميز");
    need(std::lround(v.naturalSize.width)==s.size.width&&std::lround(v.naturalSize.height)==s.size.height,@"الأبعاد بعد الترميز ما تطابق المطلوب");
    auto vo=videoOut(v,false);AVAssetReader *r=reader(asset,vo,v.timeRange);
    pictures.begin();size_t i=0;
    while(i<s.timing.source.size()){@autoreleasepool{
        Hold<CMSampleBufferRef> sb(copyPicture(r,vo));
        if(!sb.value)break;
        tick(update,0.76+0.215*i/s.timing.source.size(),@"فحص الصورة والفريمات");
        auto pixel=CMSampleBufferGetImageBuffer(sb.value);
        need(pixel!=nullptr,@"تعذّر قراءة فريم بعد الترميز");
        double t=CMTimeGetSeconds(CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sb.value),v.timeRange.start));
        need(std::abs(t-double(i)/s.timing.fps())<std::max(.001,0.25/s.timing.fps()),@"توقيت الفريمات بعد الترميز غير ثابت");
        pictures.compare(pixel);++i;
    }}
    if(i<s.timing.source.size())checkReader(r);
    if(r.status==AVAssetReaderStatusReading)[r cancelReading];
    need(i==s.timing.source.size(),@"عدد الفريمات يختلف عن المطلوب");pictures.finish();
    if(a){
        AVAssetReaderTrackOutput *ao=[[AVAssetReaderTrackOutput alloc] initWithTrack:a outputSettings:pcm()];
        AVAssetReader *ar=reader(asset,ao);
        size_t count=0;
        while(true){@autoreleasepool{
            Hold<CMSampleBufferRef> sb(copyAudio(ar,ao));
            if(!sb.value)break;
            count+=CMSampleBufferGetNumSamples(sb.value);
            tick(update,.98,@"فحص الصوت");
        }}
        checkReader(ar);need(count>0,@"تعذّر فك الصوت بعد الترميز");
        need(std::abs(double(count)/48000.-CMTimeGetSeconds(a.timeRange.duration))<0.15,@"كمية الصوت المفكوكة ما تطابق مدته");
    }
}
NSURL *safeOutput(NSURL *folder,NSString *name,int side,bool decoded){
    NSString *label=side==2160?@"4K":[NSString stringWithFormat:@"%dp",side];
    NSString *stem=name.lastPathComponent.stringByDeletingPathExtension;
    if(stem.length<1||[stem hasPrefix:@"."])stem=@"Video";
    if(stem.length>50)stem=[stem substringWithRange:[stem rangeOfComposedCharacterSequencesForRange:NSMakeRange(0,50)]];
    for(int n=1;;n++){
        NSString *suffix=n>1?[NSString stringWithFormat:@" (%d)",n]:@"";
        if(!decoded)suffix=[@"_CHECK" stringByAppendingString:suffix];
        NSURL *url=[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%@_%@_khaled_cli%@.mp4",stem,label,suffix]];
        if(![NSFileManager.defaultManager fileExistsAtPath:url.path])return url;
    }
}
HQReport *run(NSURL *url,NSString *name,NSURL *scratch,NSURL *folder,int side,HQUpdate update){
    tick(update,0,@"قراءة بيانات المقطع");
    AVAsset *asset=openAsset(url);
    need(!asset.hasProtectedContent,@"تعذّرت قراءة مقطع محمي");
    AVAssetTrack *v=[asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVAssetTrack *a=[asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
    need(v!=nil,@"ما لقيت فيديو مدعوم في الملف");
    Setup s;
    s.start=v.timeRange.start;s.duration=CMTimeGetSeconds(v.timeRange.duration);
    need(std::isfinite(s.duration)&&s.duration>0,@"مدة المقطع غير صالحة");
    s.hdr=isHDR(v);
    auto stamps=timestamps(asset,v,s.hdr,update);size_t inputCount=stamps.size();
    s.timing=hq::plan(std::move(stamps),s.duration);s.orientation=v.preferredTransform;
    CGRect bounds=CGRectApplyAffineTransform((CGRect){CGPointZero,v.naturalSize},s.orientation);
    s.size=hq::fit(bounds.size.width,bounds.size.height,side);
    s.render=s.hdr||!CGAffineTransformIsIdentity(s.orientation)||
             v.naturalSize.width!=s.size.width||v.naturalSize.height!=s.size.height;
    s.rate=hq::bitRate(side,s.timing.fps());
    // Smaller inputs need fewer bits. Keep a generous per-pixel budget without
    // requesting an unsupported 4K bitrate for, e.g., a 360p source.
    double budget=double(s.size.width)*s.size.height*std::max(30.,s.timing.fps())*.42;
    s.rate=int(std::min(double(s.rate),std::max(1800000.,budget)));
    NSURL *prep=[scratch URLByAppendingPathComponent:@"prep.mp4"];
    NSURL *final=[scratch URLByAppendingPathComponent:@"checked.mp4"];
    double score;
    hq::Stats stats{};
    BOOL decoded=YES;
    NSString *warning=nil;
    @autoreleasepool{
        Pictures pictures([scratch URLByAppendingPathComponent:@"luma.bin"],s.size);
        encode(asset,v,a,prep,s,pictures,update);
        tick(update,.65,@"تطبيق تعديل HQ");
        stats=hq::transform(prep.fileSystemRepresentation,final.fileSystemRepresentation,[&](double p)->bool{
            return update(.65+p*.10,p<.58?@"تعديل جداول MP4":@"مطابقة البيانات بعد الكتابة");
        });
        tick(update,.76,@"فك ملف MP4 النهائي وفحصه");
        @try {
            try{ audit(final,s,a!=nil,pictures,update); }
            catch(const std::exception& ex){ warning=[NSString stringWithUTF8String:ex.what()]; }
        } @catch(NSException *ex){ warning=ex.reason?:@"تعذّرت قراءة الناتج"; }
        if(warning){
            // Some players reject the nonstandard extra entries. Verify the
            // unpadded track independently and clearly mark this file for review.
            tick(update,.76,@"إعادة فحص المسار قبل التعديل");
            decoded=NO;
            audit(prep,s,a!=nil,pictures,update);
        }
        score=pictures.worst;
    }
    [NSFileManager.defaultManager removeItemAtURL:[scratch URLByAppendingPathComponent:@"luma.bin"] error:nil];
    need(stats.frames==s.timing.source.size()&&stats.declared==stats.frames*10&&
         (stats.audioSamples!=0)==(a!=nil)&&std::abs(stats.duration-s.duration)<=s.tolerance(),
         @"ما اجتاز الملف النهائي فحص الفريمات والمدة والصوت");
    tick(update,.998,@"حفظ نسخة مستقلة");
    HQReport *report=[HQReport new];
    report.url=safeOutput(folder,name,side,decoded);
    report.finalDecoded=decoded;
    report.frames=stats.frames;report.declared=stats.declared;report.hasAudio=(a!=nil);
    report.width=s.size.width;report.height=s.size.height;
    report.summary=[NSString stringWithFormat:@"%d × %d   ·   %.2f fps   ·   %.2f MB",s.size.width,s.size.height,s.timing.fps(),stats.bytes/1000000.];
    NSString *sound=a?@"AAC  ·  48 kHz":@"المصدر بدون صوت";
    NSString *mode=s.timing.variable?@"تحويل المعدّل المتغيّر إلى ثابت":(s.timing.step>1?@"خفض معدّل الفريمات":@"توقيت ثابت");
    NSString *quality=std::isfinite(score)?[NSString stringWithFormat:@"%.1f dB",score]:@"تطابق تام";
    report.detail=[NSString stringWithFormat:@"المدة %.2f ث  ·  %@\nالمصدر %zu فريم  ·  الناتج %u فريم فعلي\n%@  ·  %@\nأضعف فريم %@  ·  %@\nفُحصت %u عيّنة في جداول MP4 وطابقت بيانات الفيديو والصوت بعد الكتابة.",
        stats.duration,sound,inputCount,stats.frames,mode,s.hdr?@"HDR إلى SDR":@"SDR Rec.709",quality,@"H.264",stats.declared];
    if(!decoded)report.detail=[NSString stringWithFormat:@"تنبيه · لا ترفع ملف CHECK. نجح فحص المسار قبل التعديل، لكن فحص الملف النهائي على الجهاز ما اكتمل.\n%@\n%@",warning,report.detail];
    NSError *err=nil;
    if(![NSFileManager.defaultManager moveItemAtURL:final toURL:report.url error:&err])
        fail(diagnosis(@"تعذّر حفظ الملف في مجلد التطبيق",err));
    return report;
}
} // namespace

HQReport *HQProcess(NSURL *source,NSString *name,NSURL *scratch,NSURL *destination,
                    int side,HQUpdate update,NSError **error){
    NSString *message=nil;
    @try {
        try{return run(source,name,scratch,destination,side,update);}
        catch(const std::exception& e){message=[NSString stringWithUTF8String:e.what()];}
    } @catch(NSException *e){message=e.reason;}
    if(error)*error=[NSError errorWithDomain:@"HQ" code:1 userInfo:@{NSLocalizedDescriptionKey:message?:@"فشلت معالجة المقطع"}];
    return nil;
}

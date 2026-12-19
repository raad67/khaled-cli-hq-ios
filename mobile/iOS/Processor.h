#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface HQReport : NSObject
@property(nonatomic,copy) NSURL *url;
@property(nonatomic,copy) NSString *summary;
@property(nonatomic,copy) NSString *detail;
@property(nonatomic) NSUInteger frames;
@property(nonatomic) NSUInteger declared;
@property(nonatomic) BOOL hasAudio;
@property(nonatomic) BOOL finalDecoded;
@property(nonatomic) NSInteger width;
@property(nonatomic) NSInteger height;
@end
// Called on the worker queue. A false result means cancel.
typedef BOOL (^HQUpdate)(double fraction,NSString *phase);
HQReport * _Nullable HQProcess(NSURL *source, NSString *name, NSURL *scratch,
                              NSURL *destination, int shortSide, HQUpdate update,
                              NSError * _Nullable * _Nullable error);
NS_ASSUME_NONNULL_END

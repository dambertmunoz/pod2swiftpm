#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CRRMessage : NSObject
@property (nonatomic, copy, readonly) NSString *text;
- (instancetype)initWithText:(NSString *)text;
+ (NSString *)version;
@end

NS_ASSUME_NONNULL_END

#import "CRRMessage.h"
#import "CRRFormat.h"

@implementation CRRMessage

- (instancetype)initWithText:(NSString *)text {
    if ((self = [super init])) {
        _text = [CRRFormatTrim(text) copy];
    }
    return self;
}

// COURIER_VERSION comes from GCC_PREPROCESSOR_DEFINITIONS (an Objective-C string literal);
// without it this file does not compile.
+ (NSString *)version {
    return COURIER_VERSION;
}

@end

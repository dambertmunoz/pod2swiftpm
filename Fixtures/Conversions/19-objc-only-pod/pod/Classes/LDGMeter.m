#import "LDGMeter.h"
#import "LDGMath.h"

#if !LEDGER_STRICT || LEDGER_VERSION != 2
#error "definitions from compiler_flags and the xcconfig must reach this file"
#endif

@implementation LDGMeter
+ (NSString *)greeting {
    return [NSString stringWithFormat:@"Ledger %d", LDGDouble(21)];
}
@end

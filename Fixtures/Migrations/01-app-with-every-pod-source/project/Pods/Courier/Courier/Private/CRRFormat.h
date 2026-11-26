#import <Foundation/Foundation.h>

static inline NSString *CRRFormatTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}

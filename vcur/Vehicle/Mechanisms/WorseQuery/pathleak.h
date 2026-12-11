//
//  pathleak.h
//  worse_query
//

#ifndef pathleak_h
#define pathleak_h

#import <Foundation/Foundation.h>

NSArray<NSString *> *pathleak(NSString *filter, uint64_t max_inode);

/// Enumerates direct children beneath `filter` and stops as soon as `matches`
/// accepts one. This avoids building the full path array when a caller needs
/// only a single known container.
NSString * _Nullable pathleak_first_matching(
    NSString *filter,
    uint64_t max_inode,
    BOOL (^matches)(NSString *candidate)
);

#endif /* pathleak_h */

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const CSErrorDomain;

@interface CSAppRecord : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *signer;
@property (nonatomic, copy) NSString *containerUUID;
@property (nonatomic, copy) NSString *bundleName;
@property (nonatomic) NSUInteger sdkOffset;
@property (nonatomic) NSInteger sdkMajor;
@property (nonatomic) NSInteger sdkMinor;
@property (nonatomic) NSInteger sdkPatch;
@property (nonatomic, readonly) BOOL storeSigned;
@end

@interface CSStore : NSObject
@property (class, nonatomic, readonly) CSStore *shared;
@property (nonatomic, readonly, nullable) NSString *storePath;
@property (nonatomic, readonly) NSString *lastLog;

/// Locates and reads the LaunchServices store, parsing every user app (bundleID + name).
- (nullable NSArray<CSAppRecord *> *)loadApps:(NSError **)error;

+ (NSString *)deviceModel;
@end

NS_ASSUME_NONNULL_END

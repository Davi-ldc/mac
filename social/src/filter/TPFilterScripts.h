#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface TPFilterScripts : NSObject

+ (NSString *)documentStartScriptWithPaused:(BOOL)paused
                               selfUsername:(nullable NSString *)selfUsername
                              allowedReelID:(nullable NSString *)allowedReelID
                          allowedStoryOwner:(nullable NSString *)allowedStoryOwner
                     allowProfileHighlights:(BOOL)allowProfileHighlights
                                 originPath:(nullable NSString *)originPath;

+ (NSString *)stateUpdateScriptWithPaused:(BOOL)paused
                             selfUsername:(nullable NSString *)selfUsername
                            allowedReelID:(nullable NSString *)allowedReelID
                        allowedStoryOwner:(nullable NSString *)allowedStoryOwner
                   allowProfileHighlights:(BOOL)allowProfileHighlights
                               originPath:(nullable NSString *)originPath;

+ (NSString *)contentRuleListJSON;

@end

NS_ASSUME_NONNULL_END

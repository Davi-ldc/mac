// What the window and the media keys command: whichever device is playing. While the active
// Connect device is another one (a phone, a speaker), every command goes to it through Spotify
// Connect, as on Spotify's own clients; otherwise to the engine that plays on this Mac.
#import <Foundation/Foundation.h>

#import "audio/engine.h"
#import "connect/connect.h"
#import "store/store.h"

NS_ASSUME_NONNULL_BEGIN

@interface SPPlaybackRouter : NSObject <SPAudioEngine>
/// The engine that plays on this Mac; replaced when the preference or a fallback changes it.
@property (nonatomic, strong, nullable) id<SPAudioEngine> engine;

- (instancetype)initWithConnectClient:(SPConnectClient *)connect store:(SPStore *)store NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Takes over local playback on this Mac's FairPlay engine from a snapshot (fallback when pulling to self).
- (void)takeOverLocalPlaybackFromState:(nullable SPPlaybackState *)state;
@end

NS_ASSUME_NONNULL_END

// Native macOS Spotifly-styled AppKit controls: SPButton, SPHeartButton, SPSlider, SPSearchField,
// SPDetailHeaderView, virtualized SPTrackListView with single-row heart redraws, and SPEntityListView.
#import <AppKit/AppKit.h>

#import "model/track.h"
#import "render/icons.h"
#import "store/store.h"
#import "ui/kit/list.h"
#import "ui/kit/nav.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SPButtonStyle) {
    SPButtonStyleGhost = 0,
    SPButtonStyleSecondary,
    SPButtonStylePrimary,
    SPButtonStyleCirclePlay,
    SPButtonStyleLink,
    SPButtonStyleDestructive,
};

@interface SPButton : NSView
@property (nonatomic) SPButtonStyle style;
@property (nonatomic) BOOL hasIcon;
@property (nonatomic) SPIconName icon;
@property (nonatomic) CGFloat iconSize;
@property (nonatomic) NSFontWeight iconWeight;
@property (nonatomic) BOOL primaryWhenIdle;
@property (nonatomic) BOOL pillShape;
@property (nonatomic, copy, nullable) NSString *title;
@property (nonatomic, getter=isActive) BOOL active;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic, copy, nullable) void (^onClick)(void);
@property (nonatomic, readonly) NSColor *resolvedForegroundColor;

+ (instancetype)iconButton:(SPIconName)icon size:(CGFloat)iconSize frame:(NSRect)frame;
+ (instancetype)pillButtonWithTitle:(NSString *)title style:(SPButtonStyle)style frame:(NSRect)frame;
@end

/// Lightweight native-look macOS segmented capsule (exact #1DB954 green selection for pickers, or momentary icon pair for header <|>).
@interface SPSegmentedControl : NSView
@property (nonatomic) NSInteger selectedSegment;
@property (nonatomic) BOOL momentary;
@property (nonatomic) BOOL hostedInGlass;
@property (nonatomic, copy, nullable) void (^onSelectSegment)(NSInteger index);

+ (instancetype)segmentedControlWithLabels:(NSArray<NSString *> *)labels;
+ (instancetype)momentaryControlWithIcons:(NSArray<NSNumber *> *)icons iconSize:(CGFloat)iconSize;
- (void)setEnabled:(BOOL)enabled forSegment:(NSInteger)segment;
- (void)sizeToFit;
@end

@interface SPHeartButton : NSView
@property (nonatomic, getter=isFavorited) BOOL favorited;
@property (nonatomic) BOOL primaryWhenUnfavorited;
@property (nonatomic) CGFloat iconPointSize;
@property (nonatomic, copy, nullable) void (^onToggle)(void);
@end

/// Native macOS NSSlider wrapper matching Spotifly TrackProgress (.mini) and VolumeControl (.small).
@interface SPSlider : NSView
@property (nonatomic) double minValue;
@property (nonatomic) double maxValue;
@property (nonatomic) double doubleValue;
@property (nonatomic) NSControlSize controlSize;
@property (nonatomic) BOOL accentFill;
@property (nonatomic) BOOL alwaysShowKnob;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic, readonly) BOOL isDragging;
@property (nonatomic, copy, nullable) void (^onChange)(double value);
@property (nonatomic, copy, nullable) void (^onCommit)(double value);
@end

/// Precision macOS keycap badge ("⌘K" / "Esc") for Liquid Glass search capsule: 21pt tall, 6pt rounded rect, clickable.
@interface SPKeyCapButton : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy, nullable) void (^onClick)(void);

+ (CGFloat)keyCapHeight;
- (NSSize)intrinsicContentSize;
@end

/// Always-active Liquid Glass header search capsule (36pt tall, matching macOS 27 / Spotifly)
/// with lazy NSTextField, 1-click focus, circular clear button, trailing ⌘K + Esc keycaps, and instant keystroke callback.
@interface SPSearchField : NSView <NSTextFieldDelegate>
@property (nonatomic, readonly) NSTextField *textField;
@property (nonatomic, readonly, nullable) SPKeyCapButton *keyCapButton;
@property (nonatomic, readonly, nullable) SPKeyCapButton *escapeKeyCapButton;
@property (nonatomic) BOOL hostedInGlass;
@property (nonatomic, copy) NSString *stringValue;
@property (nonatomic, copy) NSString *placeholderString;
@property (nonatomic, readonly) BOOL isFocused;

@property (nonatomic, copy, nullable) void (^onTextChange)(NSString *text);
@property (nonatomic, copy, nullable) void (^onSubmit)(NSString *text);
@property (nonatomic, copy, nullable) void (^onEscape)(void);
@property (nonatomic, copy, nullable) void (^onFocus)(void);

- (void)focusSelectingAll:(BOOL)selectAll;
- (void)clearAndResign:(BOOL)resign;
/// Programmatic typing helper used by UI tests after 1-click focus.
- (void)typeString:(NSString *)text;
@end

/// Spotifly DetailHeader: 132pt art beside kind, bold title, optional description, metadata (with optional artist link), and actions.
@interface SPDetailHeaderView : NSView
@property (nonatomic, copy) NSString *kindText;
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, copy, nullable) NSString *descriptionText;
@property (nonatomic, copy, nullable) NSString *metadataLinkText;
@property (nonatomic, copy, nullable) NSString *metadataText;
@property (nonatomic, copy, nullable) NSString *artworkURL;
@property (nonatomic, copy) NSString *placeholderSymbol;
@property (nonatomic) BOOL artworkCircular;
@property (nonatomic) BOOL isFavoritesHeader;

@property (nonatomic) BOOL showPlayButton;
@property (nonatomic) BOOL playEnabled;
@property (nonatomic) BOOL showShuffleButton;
@property (nonatomic) BOOL showLibraryButton;
@property (nonatomic) BOOL libraryButtonOn;
@property (nonatomic, copy) NSString *libraryOnTitle;
@property (nonatomic, copy) NSString *libraryOffTitle;

@property (nonatomic, copy, nullable) void (^onPlay)(void);
@property (nonatomic, copy, nullable) void (^onShuffle)(void);
@property (nonatomic, copy, nullable) void (^onLibraryToggle)(void);
@property (nonatomic, copy, nullable) void (^onMetadataLink)(void);

+ (CGFloat)preferredHeightForWidth:(CGFloat)width hasDescription:(BOOL)hasDescription;
@end

typedef NS_ENUM(NSInteger, SPTrackSortColumn) {
    SPTrackSortNone = 0,
    SPTrackSortNumber,
    SPTrackSortTitle,
    SPTrackSortAlbum,
    SPTrackSortAdded,
    SPTrackSortDuration,
};

typedef struct {
    CGFloat contentX;
    CGFloat titleW;
    BOOL showAlbum;
    CGFloat albumX;
    CGFloat albumW;
    BOOL showAdded;
    CGFloat addedX;
    CGFloat durationRight;
    CGFloat rightEdge;
} SPTrackColumnLayout;

/// Shared horizontal column geometry for SPTrackTableHeaderView and SPTrackRowView.
SPTrackColumnLayout SPComputeTrackColumns(CGFloat width, BOOL showArtwork, BOOL showAlbumColumn, BOOL showAddedColumn);

/// Builds an "Add to Playlist" submenu item listing all user-owned playlists from `store`.
NSMenuItem *_Nullable SPBuildAddToPlaylistSubmenuItem(SPStore *store,
                                                      SPTrack *track,
                                                      id<SPNavigator> _Nullable navigator);

/// Builds a context menu for an Album, Artist, Playlist, ShelfItem, or Liked Songs entity.
NSMenu *_Nullable SPBuildEntityContextMenu(id _Nullable representedObject,
                                           BOOL isLikedSongsTile,
                                           NSString *_Nullable contextURI,
                                           SPStore *store,
                                           id<SPNavigator> _Nullable navigator);

/// Non-layer-backed track table row; attaches SPWaveformView ONLY when this row is actively playing.
@interface SPTrackRowView : SPListRowView
@property (nonatomic, strong, nullable) SPTrack *track;
@property (nonatomic) NSUInteger displayNumber;
@property (nonatomic) BOOL showArtwork;
@property (nonatomic) BOOL showAlbumColumn;
@property (nonatomic) BOOL isPlayingTrack;
@property (nonatomic) BOOL isAudioPlaying;
@property (nonatomic) BOOL isFavorited;
@property (nonatomic) BOOL isDimmed;
/// A table's even rows carry the system's alternate row background.
@property (nonatomic) BOOL alternateBackground;
/// "Date added" as the row shows it; nil without the column.
@property (nonatomic, copy, nullable) NSString *addedText;
@property (nonatomic, copy, nullable) NSString *badgeTag;
@property (nonatomic, readonly) SPHeartButton *heartButton;
@property (nonatomic, readonly) BOOL hasWaveformAttached;
@property (nonatomic, copy, nullable) void (^onToggleFavorite)(SPTrack *track);
@property (nonatomic, copy, nullable) void (^onMoreClick)(SPTrack *track, NSView *anchor);
@property (nonatomic, copy, nullable) void (^onClickArtist)(SPTrack *track);
@property (nonatomic, copy, nullable) void (^onClickAlbum)(SPTrack *track);
@end

/// Reusable virtualized track list supporting single-row heart redraws, 30 fps waveform on playing row,
/// optional sortable column header, single-click playback, and right-click / ellipsis context menu.
@interface SPTrackListView : SPListView
@property (nonatomic, weak, nullable) id<SPNavigator> navigator;
@property (nonatomic, weak, nullable) SPStore *store;
@property (nonatomic, copy) NSArray<SPTrack *> *tracks;
@property (nonatomic, copy, nullable) NSString *contextURI;
@property (nonatomic) BOOL showArtwork;
@property (nonatomic) BOOL showAlbumColumn;
@property (nonatomic) BOOL showColumnHeader;
/// When each track was added (Unix seconds by track ID): shows the "Date added" column.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSNumber *> *addedAtByTrackID;
@property (nonatomic) BOOL sortable;
@property (nonatomic) BOOL playWithSongRadio;
@property (nonatomic, readonly, nullable) NSView *tableHeaderView;
@property (nonatomic, copy, nullable) NSInteger (^contextIndexResolver)(SPTrack *track, NSUInteger displayIndex);
@property (nonatomic, copy, nullable) void (^onActivateTrack)(SPTrack *track, NSUInteger displayIndex);
@property (nonatomic, copy, nullable) NSArray<NSMenuItem *> *_Nullable (^extraMenuItemsProvider)(SPTrack *track, NSUInteger index);

- (instancetype)initWithFrame:(NSRect)frame store:(SPStore *)store navigator:(nullable id<SPNavigator>)navigator;
/// Maps a displayed (possibly sorted) row index back to its original unsorted index in `tracks`.
- (NSUInteger)sourceIndexForDisplayIndex:(NSUInteger)displayIndex;
/// Toggles sorting by `col` when `sortable` is YES.
- (void)toggleSortColumn:(SPTrackSortColumn)col;
/// Updates only visible rows affected by a favorite or playback change.
- (void)applyStoreChange:(SPChange *)change;
/// Refreshes playing-row waveform indicator when current track or play/pause state changes.
- (void)syncPlaybackState;
@end

/// One row of an SPEntityListView: a playlist, an album or an artist.
@interface SPEntityEntry : NSObject
@property (nonatomic, copy) NSString *entityID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *artworkURL;
@property (nonatomic, copy) NSString *uri;
@property (nonatomic) BOOL circular;
@property (nonatomic, copy) NSString *placeholderSymbol;
/// The SPPlaylist, SPAlbum or SPArtist the row stands for, when the store may not hold it (search results).
@property (nonatomic, strong, nullable) id representedObject;
@end

/// Vertical rows of 36 pt artwork, name and subtitle with a Play button under the pointer: the
/// library's columns and the search results. Double-click plays.
@interface SPEntityListView : SPListView
@property (nonatomic, copy) NSArray<SPEntityEntry *> *entries;
@property (nonatomic, copy, nullable) NSString *selectedEntityID;
/// Where the artwork starts from the row's left edge (16 by default). The hover fill starts at half
/// of it, and no further in than a track row's 14.
@property (nonatomic) CGFloat contentInset;
@property (nonatomic, copy, nullable) void (^onSelectEntry)(SPEntityEntry *entry);
@property (nonatomic, copy, nullable) void (^onPlayEntry)(SPEntityEntry *entry);
@property (nonatomic, copy, nullable) NSMenu *_Nullable (^contextMenuProvider)(SPEntityEntry *entry);
+ (CGFloat)rowHeight;
@end

NS_ASSUME_NONNULL_END

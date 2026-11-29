// Shared track "Add to Playlist" submenu and Album/Artist/Playlist/Shelf card context menu builders.
#import "ui/kit/controls.h"
#import "model/album.h"
#import "model/artist.h"
#import "model/playlist.h"
#import "model/shelf.h"
#import "render/icons.h"

@interface SPMenuBlockTarget : NSObject
@property (nonatomic, copy) void (^block)(void);
+ (NSMenuItem *)itemWithTitle:(NSString *)title symbol:(nullable NSString *)symbol block:(void (^)(void))block;
@end

@implementation SPMenuBlockTarget

+ (NSMenuItem *)itemWithTitle:(NSString *)title symbol:(NSString *)symbol block:(void (^)(void))block {
    SPMenuBlockTarget *target = [SPMenuBlockTarget new];
    target.block = block;
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(invoke:) keyEquivalent:@""];
    item.target = target;
    item.representedObject = target;
    if (symbol.length) {
        item.image = SPSFSymbolImage(symbol, 12.0, NSFontWeightRegular, nil);
    }
    return item;
}

- (void)invoke:(id)sender {
    (void)sender;
    if (_block) _block();
}

@end

static BOOL SPIsPlaylistOwnedByStoreUser(SPPlaylist *pl, SPStore *store) {
    if (!pl || !pl.ownerID.length) return NO;
    NSString *me = store.userProfile.username;
    return (me.length > 0 && [pl.ownerID isEqualToString:me]);
}

NSMenuItem *SPBuildAddToPlaylistSubmenuItem(SPStore *store,
                                            SPTrack *track,
                                            id<SPNavigator> navigator) {
    if (!store || !track || !track.trackID.length) return nil;
    NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:@"Add to Playlist" action:nil keyEquivalent:@""];
    parent.image = SPSFSymbolImage(@"plus.circle", 12.0, NSFontWeightRegular, nil);
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"Add to Playlist"];

    NSInteger added = 0;
    __weak id<SPNavigator> weakNav = navigator;
    for (SPPlaylist *pl in store.libraryPlaylists) {
        if (!SPIsPlaylistOwnedByStoreUser(pl, store)) continue;
        NSString *pid = [pl.playlistID copy];
        NSString *title = pl.name.length ? pl.name : @"Untitled Playlist";
        NSMenuItem *plItem = [SPMenuBlockTarget itemWithTitle:title symbol:@"music.note.list" block:^{
            [weakNav addTrack:track toPlaylistID:pid];
        }];
        [sub addItem:plItem];
        added++;
    }

    if (added == 0) {
        NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"No Editable Playlists" action:nil keyEquivalent:@""];
        empty.enabled = NO;
        [sub addItem:empty];
    }
    parent.submenu = sub;
    return parent;
}

static void SPCopyWebLink(NSString *kind, NSString *entityID) {
    if (!kind.length || !entityID.length) return;
    NSString *url = [NSString stringWithFormat:@"https://open.spotify.com/%@/%@", kind, entityID];
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setString:url forType:NSPasteboardTypeString];
}

NSMenu *SPBuildEntityContextMenu(id representedObject,
                                 BOOL isLikedSongsTile,
                                 NSString *contextURI,
                                 SPStore *store,
                                 id<SPNavigator> navigator) {
    if (!store) return nil;
    __weak id<SPNavigator> weakNav = navigator;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];

    if (isLikedSongsTile) {
        [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Play Liked Songs" symbol:@"play.fill" block:^{
            [weakNav playContextURI:SPLikedSongsPlaylistURI];
        }]];
        [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Open Liked Songs" symbol:@"heart.fill" block:^{
            [weakNav openFavorites];
        }]];
        return menu;
    }

    NSString *kind = nil;
    NSString *entityID = nil;
    NSString *uri = contextURI;

    if ([representedObject isKindOfClass:SPAlbum.class]) {
        SPAlbum *al = (SPAlbum *)representedObject;
        kind = @"album";
        entityID = al.albumID;
        if (!uri.length) uri = al.uri;
    } else if ([representedObject isKindOfClass:SPArtist.class]) {
        SPArtist *ar = (SPArtist *)representedObject;
        kind = @"artist";
        entityID = ar.artistID;
        if (!uri.length) uri = ar.uri;
    } else if ([representedObject isKindOfClass:SPPlaylist.class]) {
        SPPlaylist *pl = (SPPlaylist *)representedObject;
        kind = @"playlist";
        entityID = pl.playlistID;
        if (!uri.length) uri = pl.uri;
    } else if ([representedObject isKindOfClass:SPShelfItem.class]) {
        SPShelfItem *si = (SPShelfItem *)representedObject;
        entityID = si.entityID;
        if (si.kind == SPShelfItemAlbum) kind = @"album";
        else if (si.kind == SPShelfItemArtist) kind = @"artist";
        else kind = @"playlist";
        if (!uri.length && entityID.length) {
            uri = [NSString stringWithFormat:@"spotify:%@:%@", kind, entityID];
        }
    }

    if (!kind.length || !entityID.length) return nil;

    NSString *eid = [entityID copy];
    NSString *playURI = uri.length ? [uri copy] : [NSString stringWithFormat:@"spotify:%@:%@", kind, eid];
    [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Play" symbol:@"play.fill" block:^{
        [weakNav playContextURI:playURI];
    }]];

    if ([kind isEqualToString:@"album"]) {
        [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Go to Album" symbol:@"opticaldisc" block:^{
            [weakNav openAlbumWithID:eid];
        }]];
        BOOL saved = NO;
        for (SPAlbum *a in store.libraryAlbums) {
            if ([a.albumID isEqualToString:eid]) { saved = YES; break; }
        }
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItem:[SPMenuBlockTarget itemWithTitle:(saved ? @"Remove from Library" : @"Add to Library")
                                                symbol:(saved ? @"checkmark.circle.fill" : @"plus.circle")
                                                 block:^{
            [weakNav toggleSaveAlbumID:eid];
        }]];
    } else if ([kind isEqualToString:@"artist"]) {
        [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Go to Artist" symbol:@"mic.fill" block:^{
            [weakNav openArtistWithID:eid];
        }]];
        BOOL followed = NO;
        for (SPArtist *a in store.libraryArtists) {
            if ([a.artistID isEqualToString:eid]) { followed = YES; break; }
        }
        [menu addItem:[NSMenuItem separatorItem]];
        [menu addItem:[SPMenuBlockTarget itemWithTitle:(followed ? @"Unfollow Artist" : @"Follow Artist")
                                                symbol:(followed ? @"checkmark.circle.fill" : @"plus.circle")
                                                 block:^{
            [weakNav toggleFollowArtistID:eid];
        }]];
    } else if ([kind isEqualToString:@"playlist"]) {
        [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Open Playlist" symbol:@"music.note.list" block:^{
            [weakNav openPlaylistWithID:eid];
        }]];
        SPPlaylist *pl = [store playlistWithID:eid];
        BOOL owned = SPIsPlaylistOwnedByStoreUser(pl, store);
        if (!owned) {
            BOOL followed = NO;
            for (SPPlaylist *p in store.libraryPlaylists) {
                if ([p.playlistID isEqualToString:eid]) { followed = YES; break; }
            }
            [menu addItem:[NSMenuItem separatorItem]];
            [menu addItem:[SPMenuBlockTarget itemWithTitle:(followed ? @"Remove from Library" : @"Add to Library")
                                                    symbol:(followed ? @"checkmark.circle.fill" : @"plus.circle")
                                                     block:^{
                [weakNav toggleFollowPlaylistID:eid];
            }]];
        }
    }

    [menu addItem:[NSMenuItem separatorItem]];
    NSString *linkKind = [kind copy];
    [menu addItem:[SPMenuBlockTarget itemWithTitle:@"Copy Link" symbol:@"link" block:^{
        SPCopyWebLink(linkKind, eid);
    }]];
    return menu;
}

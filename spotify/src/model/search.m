// Immutable search results & typeahead suggestion models (`searchDesktop` + `searchSuggestions`).
#import "model/search.h"
#import "model/json.h"

@implementation SPSearchSuggestion

- (instancetype)initWithKind:(SPSearchSuggestionKind)kind
                        text:(NSString *)text
                    entityID:(NSString *)entityID
                    subtitle:(NSString *)subtitle
                  artworkURL:(NSString *)artworkURL
           representedObject:(id)representedObject {
    if (!(self = [super init])) return nil;
    _kind = kind;
    _text = [text copy];
    _entityID = [entityID copy];
    _subtitle = [subtitle copy];
    _artworkURL = [artworkURL copy];
    _representedObject = representedObject;
    return self;
}

- (instancetype)initWithKind:(SPSearchSuggestionKind)kind
                        text:(NSString *)text
                    entityID:(NSString *)entityID
                    subtitle:(NSString *)subtitle
                  artworkURL:(NSString *)artworkURL {
    return [self initWithKind:kind
                         text:text
                     entityID:entityID
                     subtitle:subtitle
                   artworkURL:artworkURL
            representedObject:nil];
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (BOOL)isEqual:(id)object {
    if (self == object) return YES;
    if (![object isKindOfClass:SPSearchSuggestion.class]) return NO;
    SPSearchSuggestion *o = (SPSearchSuggestion *)object;
    if (_kind != o->_kind) return NO;
    BOOL sameID = (_entityID == o->_entityID) || (_entityID && o->_entityID && [_entityID isEqualToString:o->_entityID]);
    if (!sameID) return NO;
    if (_entityID) return YES;
    return (_text == o->_text) || (_text && o->_text && [_text isEqualToString:o->_text]);
}

- (NSUInteger)hash { return (_entityID ?: _text).hash ^ ((NSUInteger)_kind * 31u); }

@end

@implementation SPSearchResults

- (instancetype)initWithQuery:(NSString *)query
                      topHits:(NSArray<SPSearchSuggestion *> *)topHits
                       tracks:(NSArray<SPTrack *> *)tracks
                       albums:(NSArray<SPAlbum *> *)albums
                      artists:(NSArray<SPArtist *> *)artists
                    playlists:(NSArray<SPPlaylist *> *)playlists
                  tracksTotal:(NSInteger)tracksTotal
                  albumsTotal:(NSInteger)albumsTotal
                 artistsTotal:(NSInteger)artistsTotal
               playlistsTotal:(NSInteger)playlistsTotal
                  suggestions:(NSArray<SPSearchSuggestion *> *)suggestions
                  isLocalOnly:(BOOL)isLocalOnly {
    if (!(self = [super init])) return nil;
    _query = [query copy];
    _topHits = [topHits copy];
    _tracks = [tracks copy];
    _albums = [albums copy];
    _artists = [artists copy];
    _playlists = [playlists copy];
    _tracksTotal = tracksTotal;
    _albumsTotal = albumsTotal;
    _artistsTotal = artistsTotal;
    _playlistsTotal = playlistsTotal;
    _suggestions = [suggestions copy];
    _isLocalOnly = isLocalOnly;
    return self;
}

/// Unwraps either `entry.data` or `entry.item.data` (Pathfinder varies wrapper shape across operations).
static NSDictionary *UnwrapSearchItemData(NSDictionary *entry) {
    if (!entry) return nil;
    NSDictionary *direct = SPJSONDict(entry[@"data"]);
    if (direct) return direct;
    NSDictionary *item = SPJSONDict(entry[@"item"]);
    NSDictionary *nested = SPJSONDict(item[@"data"]);
    if (nested) return nested;
    if (entry[@"uri"] || entry[@"id"]) return entry;
    if (item && (item[@"uri"] || item[@"id"])) return item;
    return nil;
}

static NSArray<SPTrack *> *DecodeTracksSection(NSDictionary *sec, NSInteger *totalOut, NSInteger *sentOut) {
    NSArray *items = SPJSONArray(sec[@"items"]);
    if (totalOut) *totalOut = SPJSONInt(sec[@"totalCount"], (NSInteger)items.count);
    if (sentOut) *sentOut = (NSInteger)items.count;
    NSMutableArray<SPTrack *> *out = [NSMutableArray arrayWithCapacity:items.count];
    for (id raw in items) {
        SPTrack *t = [SPTrack trackFromPathfinderDict:UnwrapSearchItemData(SPJSONDict(raw))];
        if (t) [out addObject:t];
    }
    return [out copy];
}

static NSArray<SPAlbum *> *DecodeAlbumsSection(NSDictionary *sec, NSInteger *totalOut, NSInteger *sentOut) {
    NSArray *items = SPJSONArray(sec[@"items"]);
    if (totalOut) *totalOut = SPJSONInt(sec[@"totalCount"], (NSInteger)items.count);
    if (sentOut) *sentOut = (NSInteger)items.count;
    NSMutableArray<SPAlbum *> *out = [NSMutableArray arrayWithCapacity:items.count];
    for (id raw in items) {
        SPAlbum *a = [SPAlbum albumFromPathfinderDict:UnwrapSearchItemData(SPJSONDict(raw))];
        if (a) [out addObject:a];
    }
    return [out copy];
}

static NSArray<SPArtist *> *DecodeArtistsSection(NSDictionary *sec, NSInteger *totalOut, NSInteger *sentOut) {
    NSArray *items = SPJSONArray(sec[@"items"]);
    if (totalOut) *totalOut = SPJSONInt(sec[@"totalCount"], (NSInteger)items.count);
    if (sentOut) *sentOut = (NSInteger)items.count;
    NSMutableArray<SPArtist *> *out = [NSMutableArray arrayWithCapacity:items.count];
    for (id raw in items) {
        SPArtist *ar = [SPArtist artistFromPathfinderDict:UnwrapSearchItemData(SPJSONDict(raw))];
        if (ar) [out addObject:ar];
    }
    return [out copy];
}

static NSArray<SPPlaylist *> *DecodePlaylistsSection(NSDictionary *sec, NSInteger *totalOut, NSInteger *sentOut) {
    NSArray *items = SPJSONArray(sec[@"items"]);
    if (totalOut) *totalOut = SPJSONInt(sec[@"totalCount"], (NSInteger)items.count);
    if (sentOut) *sentOut = (NSInteger)items.count;
    NSMutableArray<SPPlaylist *> *out = [NSMutableArray arrayWithCapacity:items.count];
    for (id raw in items) {
        SPPlaylist *pl = [SPPlaylist playlistFromPathfinderDict:UnwrapSearchItemData(SPJSONDict(raw))];
        if (pl) [out addObject:pl];
    }
    return [out copy];
}

static NSArray<SPSearchSuggestion *> *DecodeTopItemsV2(NSArray *itemsV2) {
    NSMutableArray<SPSearchSuggestion *> *out = [NSMutableArray arrayWithCapacity:itemsV2.count];
    for (id raw in itemsV2) {
        NSDictionary *entry = SPJSONDict(raw);
        if (!entry) continue;
        NSDictionary *item = SPJSONDict(entry[@"item"]) ?: entry;
        NSDictionary *data = SPJSONDict(item[@"data"]) ?: (item != entry ? nil : UnwrapSearchItemData(entry));
        NSString *typename = SPJSONString(item[@"__typename"]);
        NSString *dataType = SPJSONString(data[@"__typename"]);

        if ([typename isEqualToString:@"SearchAutoCompleteEntity"] ||
            [typename isEqualToString:@"SearchAutocompleteQuery"]) {
            NSString *text = SPJSONString(item[@"text"]) ?: SPJSONString(item[@"query"]) ?: SPJSONString(data[@"text"]) ?: SPJSONString(data[@"query"]);
            if (text.length) {
                [out addObject:[[SPSearchSuggestion alloc] initWithKind:SPSearchSuggestionQuery
                                                                   text:text
                                                               entityID:nil
                                                               subtitle:nil
                                                             artworkURL:nil
                                                      representedObject:nil]];
            }
        } else if ([typename isEqualToString:@"TrackResponseWrapper"] || [dataType isEqualToString:@"Track"]) {
            SPTrack *t = [SPTrack trackFromPathfinderDict:data];
            if (t) {
                NSString *sub = t.artistNames.count ? [t.artistNames componentsJoinedByString:@", "] : t.artistName;
                [out addObject:[[SPSearchSuggestion alloc] initWithKind:SPSearchSuggestionTrack
                                                                   text:t.name
                                                               entityID:t.trackID
                                                               subtitle:sub
                                                             artworkURL:(t.artworkURL ?: t.artworkSmallURL)
                                                      representedObject:t]];
            }
        } else if ([typename isEqualToString:@"AlbumResponseWrapper"] || [dataType isEqualToString:@"Album"]) {
            SPAlbum *a = [SPAlbum albumFromPathfinderDict:data];
            if (a) {
                NSString *sub = a.artistNames.count ? [a.artistNames componentsJoinedByString:@", "] : a.artistName;
                [out addObject:[[SPSearchSuggestion alloc] initWithKind:SPSearchSuggestionAlbum
                                                                   text:a.name
                                                               entityID:a.albumID
                                                               subtitle:sub
                                                             artworkURL:(a.artworkURL ?: a.artworkSmallURL)
                                                      representedObject:a]];
            }
        } else if ([typename isEqualToString:@"ArtistResponseWrapper"] || [dataType isEqualToString:@"Artist"]) {
            SPArtist *ar = [SPArtist artistFromPathfinderDict:data];
            if (ar) {
                [out addObject:[[SPSearchSuggestion alloc] initWithKind:SPSearchSuggestionArtist
                                                                   text:ar.name
                                                               entityID:ar.artistID
                                                               subtitle:nil
                                                             artworkURL:(ar.artworkURL ?: ar.artworkSmallURL)
                                                      representedObject:ar]];
            }
        } else if ([typename isEqualToString:@"PlaylistResponseWrapper"] || [dataType isEqualToString:@"Playlist"]) {
            SPPlaylist *pl = [SPPlaylist playlistFromPathfinderDict:data];
            if (pl) {
                [out addObject:[[SPSearchSuggestion alloc] initWithKind:SPSearchSuggestionPlaylist
                                                                   text:pl.name
                                                               entityID:pl.playlistID
                                                               subtitle:pl.ownerName
                                                             artworkURL:(pl.artworkURL ?: pl.artworkSmallURL)
                                                      representedObject:pl]];
            }
        }
    }
    return [out copy];
}

+ (instancetype)resultsFromSearchDesktopJSON:(NSDictionary *)root query:(NSString *)query {
    NSDictionary *s2 = SPJSONDict(SPJSONDict(root[@"data"])[@"searchV2"]);
    NSArray *topItems = SPJSONArray(SPJSONDict(s2[@"topResultsV2"])[@"itemsV2"]);
    NSArray<SPSearchSuggestion *> *topHits = DecodeTopItemsV2(topItems);

    NSInteger tTotal = 0, aTotal = 0, arTotal = 0, plTotal = 0;
    NSArray<SPTrack *> *tracks = DecodeTracksSection(SPJSONDict(s2[@"tracksV2"]) ?: SPJSONDict(s2[@"tracks"]), &tTotal, NULL);
    NSArray<SPAlbum *> *albums = DecodeAlbumsSection(SPJSONDict(s2[@"albumsV2"]) ?: SPJSONDict(s2[@"albums"]), &aTotal, NULL);
    NSArray<SPArtist *> *artists = DecodeArtistsSection(SPJSONDict(s2[@"artists"]), &arTotal, NULL);
    NSArray<SPPlaylist *> *playlists = DecodePlaylistsSection(SPJSONDict(s2[@"playlists"]), &plTotal, NULL);

    return [[self alloc] initWithQuery:query ?: @""
                               topHits:topHits
                                tracks:tracks
                                albums:albums
                               artists:artists
                             playlists:playlists
                           tracksTotal:tTotal
                           albumsTotal:aTotal
                          artistsTotal:arTotal
                        playlistsTotal:plTotal
                           suggestions:@[]
                           isLocalOnly:NO];
}

+ (NSArray<SPSearchSuggestion *> *)suggestionsFromSearchSuggestionsJSON:(NSDictionary *)root {
    NSDictionary *s2 = SPJSONDict(SPJSONDict(root[@"data"])[@"searchV2"]);
    NSArray *itemsV2 = SPJSONArray(SPJSONDict(s2[@"topResultsV2"])[@"itemsV2"]);
    return DecodeTopItemsV2(itemsV2);
}

+ (NSArray<SPTrack *> *)tracksPageFromSearchJSON:(NSDictionary *)root totalOut:(NSInteger *)totalOut sentOut:(NSInteger *)sentOut {
    NSDictionary *s2 = SPJSONDict(SPJSONDict(root[@"data"])[@"searchV2"]);
    return DecodeTracksSection(SPJSONDict(s2[@"tracksV2"]) ?: SPJSONDict(s2[@"tracks"]), totalOut, sentOut);
}

+ (NSArray<SPAlbum *> *)albumsPageFromSearchJSON:(NSDictionary *)root totalOut:(NSInteger *)totalOut sentOut:(NSInteger *)sentOut {
    NSDictionary *s2 = SPJSONDict(SPJSONDict(root[@"data"])[@"searchV2"]);
    return DecodeAlbumsSection(SPJSONDict(s2[@"albumsV2"]) ?: SPJSONDict(s2[@"albums"]), totalOut, sentOut);
}

+ (NSArray<SPArtist *> *)artistsPageFromSearchJSON:(NSDictionary *)root totalOut:(NSInteger *)totalOut sentOut:(NSInteger *)sentOut {
    NSDictionary *s2 = SPJSONDict(SPJSONDict(root[@"data"])[@"searchV2"]);
    return DecodeArtistsSection(SPJSONDict(s2[@"artists"]), totalOut, sentOut);
}

+ (NSArray<SPPlaylist *> *)playlistsPageFromSearchJSON:(NSDictionary *)root totalOut:(NSInteger *)totalOut sentOut:(NSInteger *)sentOut {
    NSDictionary *s2 = SPJSONDict(SPJSONDict(root[@"data"])[@"searchV2"]);
    return DecodePlaylistsSection(SPJSONDict(s2[@"playlists"]), totalOut, sentOut);
}

/// `local` as it already shows, then what `remote` adds: rows on screen never move or leave
/// when the server answers.
static NSArray *SPAppendNew(NSArray *local, NSArray *remote, NSString *idKey) {
    if (!local.count) return remote ?: @[];
    NSMutableSet *seen = [NSMutableSet setWithArray:[local valueForKey:idKey]];
    NSMutableArray *all = [local mutableCopy];
    for (id item in remote) {
        id identifier = [item valueForKey:idKey];
        if (!identifier || [seen containsObject:identifier]) continue;
        [seen addObject:identifier];
        [all addObject:item];
    }
    return all;
}

+ (instancetype)mergedLocalResults:(SPSearchResults *)local
                     remoteResults:(SPSearchResults *)remote
                       suggestions:(NSArray<SPSearchSuggestion *> *)suggestions {
    // Show instant <1 ms local library preview only while waiting for Spotify's server response (or offline).
    if (!remote) {
        return [[self alloc] initWithQuery:local.query ?: @""
                                   topHits:local.topHits ?: @[]
                                    tracks:local.tracks ?: @[]
                                    albums:local.albums ?: @[]
                                   artists:local.artists ?: @[]
                                 playlists:local.playlists ?: @[]
                               tracksTotal:local.tracksTotal
                               albumsTotal:local.albumsTotal
                              artistsTotal:local.artistsTotal
                            playlistsTotal:local.playlistsTotal
                               suggestions:suggestions ?: local.suggestions ?: @[]
                               isLocalOnly:YES];
    }

    return [[self alloc] initWithQuery:(remote.query.length ? remote.query : (local.query ?: @""))
                               topHits:remote.topHits ?: @[]
                                tracks:SPAppendNew(local.tracks, remote.tracks, @"trackID")
                                albums:SPAppendNew(local.albums, remote.albums, @"albumID")
                               artists:SPAppendNew(local.artists, remote.artists, @"artistID")
                             playlists:SPAppendNew(local.playlists, remote.playlists, @"playlistID")
                           tracksTotal:remote.tracksTotal
                           albumsTotal:remote.albumsTotal
                          artistsTotal:remote.artistsTotal
                        playlistsTotal:remote.playlistsTotal
                           suggestions:suggestions ?: remote.suggestions ?: @[]
                           isLocalOnly:NO];
}

@end

// Internal search subview declarations shared between search.m and search_views.m.
#import "ui/search/search.h"

NS_ASSUME_NONNULL_BEGIN

@interface SPRecentRowView : NSView
@property (nonatomic, copy) NSString *queryText;
@property (nonatomic) BOOL showBottomDivider;
@property (nonatomic, copy, nullable) void (^onSelect)(NSString *q);
@property (nonatomic, copy, nullable) void (^onRemove)(NSString *q);
@end

@interface SPSearchDocumentView : NSView
@property (nonatomic) BOOL showEmptyHome;
@property (nonatomic) BOOL hasRecentSearches;
@property (nonatomic) NSRect recentCardRect;
@property (nonatomic) BOOL showSearching;
@property (nonatomic) BOOL showNoResults;
@property (nonatomic, copy, nullable) NSString *queryTitle;
/// The headings over the result lists: title -> top, each drawn at the page inset.
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *sectionHeaders;
@end

NS_ASSUME_NONNULL_END

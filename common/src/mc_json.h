// Defensive JSON extraction and fast UTC ISO-8601 parsing (pure Foundation).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Direct value extractors (return nil or fallback when the value has an unexpected type).
NSDictionary * _Nullable MCJSONDict(id _Nullable value);
NSArray * _Nullable MCJSONArray(id _Nullable value);
NSString * _Nullable MCJSONString(id _Nullable value);
NSString * _Nullable MCJSONNonEmptyString(id _Nullable value);
NSNumber * _Nullable MCJSONNumber(id _Nullable value);
NSInteger MCJSONInt(id _Nullable value, NSInteger fallback);
int64_t MCJSONInt64(id _Nullable value, int64_t fallback);
double MCJSONDouble(id _Nullable value, double fallback);
BOOL MCJSONBool(id _Nullable value, BOOL fallback);

// Keyed dictionary extractors (safely ignore non-dictionary containers).
NSDictionary * _Nullable MCJSONDictForKey(id _Nullable dict, NSString *key);
NSArray * _Nullable MCJSONArrayForKey(id _Nullable dict, NSString *key);
NSString * _Nullable MCJSONStringForKey(id _Nullable dict, NSString *key);
NSString * _Nullable MCJSONNonEmptyStringForKey(id _Nullable dict, NSString *key);
NSNumber * _Nullable MCJSONNumberForKey(id _Nullable dict, NSString *key);
NSInteger MCJSONIntForKey(id _Nullable dict, NSString *key, NSInteger fallback);
int64_t MCJSONInt64ForKey(id _Nullable dict, NSString *key, int64_t fallback);
double MCJSONDoubleForKey(id _Nullable dict, NSString *key, double fallback);
BOOL MCJSONBoolForKey(id _Nullable dict, NSString *key, BOOL fallback);

/// Extracts an http:// or https:// URL string for `key`; returns nil for any other scheme or shape.
NSURL * _Nullable MCJSONHTTPURLForKey(id _Nullable dict, NSString *key);

/// Extracts all NSString elements from the array at `key`, skipping non-string entries.
NSArray<NSString *> *MCJSONStringArrayForKey(id _Nullable dict, NSString *key);

/// Decodes each NSDictionary element in the array at `key` using `decode`, dropping nil results.
NSArray *MCJSONMapForKey(id _Nullable dict,
                         NSString *key,
                         id _Nullable (^decode)(NSDictionary *item));

/// Returns a shallow copy of `base` overlaid with `changes`; NSNull values remove the key.
NSDictionary *MCJSONMerge(NSDictionary *base, NSDictionary * _Nullable changes);

/// Fast thread-safe ISO-8601 UTC/offset timestamp parser (e.g. "2026-08-13T07:12:40Z").
/// Returns Unix epoch seconds, or 0.0 on failure.
double MCParseISO8601UTC(NSString * _Nullable isoString);

NS_ASSUME_NONNULL_END

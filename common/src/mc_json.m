// Defensive JSON extraction and fast UTC ISO-8601 parsing without NSDateFormatter overhead.
#import "mc_json.h"

#include <ctype.h>
#include <errno.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static inline id _Nullable MCJSONLookup(id _Nullable dict, NSString *key) {
    if (!key || ![dict isKindOfClass:NSDictionary.class]) return nil;
    return ((NSDictionary *)dict)[key];
}

NSDictionary *MCJSONDict(id value) {
    return [value isKindOfClass:NSDictionary.class] ? (NSDictionary *)value : nil;
}

NSArray *MCJSONArray(id value) {
    return [value isKindOfClass:NSArray.class] ? (NSArray *)value : nil;
}

NSString *MCJSONString(id value) {
    return [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
}

NSString *MCJSONNonEmptyString(id value) {
    NSString *s = MCJSONString(value);
    return s.length > 0 ? s : nil;
}

NSNumber *MCJSONNumber(id value) {
    return [value isKindOfClass:NSNumber.class] ? (NSNumber *)value : nil;
}

static BOOL MCParseStrictInt64(NSString *str, int64_t *outVal) {
    const char *s = str.UTF8String;
    if (!s) return NO;
    while (*s && isspace((unsigned char)*s)) s++;
    if (*s == '\0') return NO;
    char *end = NULL;
    errno = 0;
    long long v = strtoll(s, &end, 10);
    if (errno == ERANGE || end == s) return NO;
    while (*end && isspace((unsigned char)*end)) end++;
    if (*end != '\0') return NO;
    *outVal = (int64_t)v;
    return YES;
}

static BOOL MCParseStrictDouble(NSString *str, double *outVal) {
    const char *s = str.UTF8String;
    if (!s) return NO;
    while (*s && isspace((unsigned char)*s)) s++;
    if (*s == '\0') return NO;
    char *end = NULL;
    errno = 0;
    double v = strtod(s, &end);
    if (errno == ERANGE || end == s || !isfinite(v)) return NO;
    while (*end && isspace((unsigned char)*end)) end++;
    if (*end != '\0') return NO;
    *outVal = v;
    return YES;
}

NSInteger MCJSONInt(id value, NSInteger fallback) {
    if ([value isKindOfClass:NSNumber.class]) {
        return [(NSNumber *)value integerValue];
    }
    if ([value isKindOfClass:NSString.class]) {
        int64_t parsed = 0;
        if (MCParseStrictInt64((NSString *)value, &parsed)) {
            return (NSInteger)parsed;
        }
    }
    return fallback;
}

int64_t MCJSONInt64(id value, int64_t fallback) {
    if ([value isKindOfClass:NSNumber.class]) {
        return [(NSNumber *)value longLongValue];
    }
    if ([value isKindOfClass:NSString.class]) {
        int64_t parsed = 0;
        if (MCParseStrictInt64((NSString *)value, &parsed)) {
            return parsed;
        }
    }
    return fallback;
}

double MCJSONDouble(id value, double fallback) {
    if ([value isKindOfClass:NSNumber.class]) {
        double v = [(NSNumber *)value doubleValue];
        return isfinite(v) ? v : fallback;
    }
    if ([value isKindOfClass:NSString.class]) {
        double parsed = 0.0;
        if (MCParseStrictDouble((NSString *)value, &parsed)) {
            return parsed;
        }
    }
    return fallback;
}

BOOL MCJSONBool(id value, BOOL fallback) {
    if ([value isKindOfClass:NSNumber.class]) {
        return [(NSNumber *)value boolValue];
    }
    return fallback;
}

NSDictionary *MCJSONDictForKey(id dict, NSString *key) {
    return MCJSONDict(MCJSONLookup(dict, key));
}

NSArray *MCJSONArrayForKey(id dict, NSString *key) {
    return MCJSONArray(MCJSONLookup(dict, key));
}

NSString *MCJSONStringForKey(id dict, NSString *key) {
    return MCJSONString(MCJSONLookup(dict, key));
}

NSString *MCJSONNonEmptyStringForKey(id dict, NSString *key) {
    return MCJSONNonEmptyString(MCJSONLookup(dict, key));
}

NSNumber *MCJSONNumberForKey(id dict, NSString *key) {
    return MCJSONNumber(MCJSONLookup(dict, key));
}

NSInteger MCJSONIntForKey(id dict, NSString *key, NSInteger fallback) {
    return MCJSONInt(MCJSONLookup(dict, key), fallback);
}

int64_t MCJSONInt64ForKey(id dict, NSString *key, int64_t fallback) {
    return MCJSONInt64(MCJSONLookup(dict, key), fallback);
}

double MCJSONDoubleForKey(id dict, NSString *key, double fallback) {
    return MCJSONDouble(MCJSONLookup(dict, key), fallback);
}

BOOL MCJSONBoolForKey(id dict, NSString *key, BOOL fallback) {
    return MCJSONBool(MCJSONLookup(dict, key), fallback);
}

NSURL *MCJSONHTTPURLForKey(id dict, NSString *key) {
    NSString *str = MCJSONNonEmptyStringForKey(dict, key);
    if (!str) return nil;
    if (!([str hasPrefix:@"https://"] || [str hasPrefix:@"http://"])) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:str];
    return url.host.length > 0 ? url : nil;
}

NSArray<NSString *> *MCJSONStringArrayForKey(id dict, NSString *key) {
    NSArray *raw = MCJSONArrayForKey(dict, key);
    if (!raw.count) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        if ([item isKindOfClass:NSString.class]) {
            [out addObject:(NSString *)item];
        }
    }
    return out;
}

NSArray *MCJSONMapForKey(id dict, NSString *key, id _Nullable (^decode)(NSDictionary *item)) {
    NSArray *raw = MCJSONArrayForKey(dict, key);
    if (!raw.count || !decode) return @[];
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:raw.count];
    for (id item in raw) {
        if ([item isKindOfClass:NSDictionary.class]) {
            id decoded = decode((NSDictionary *)item);
            if (decoded) {
                [out addObject:decoded];
            }
        }
    }
    return out;
}

NSDictionary *MCJSONMerge(NSDictionary *base, NSDictionary *changes) {
    if (!changes.count) return [base copy];
    NSMutableDictionary *merged = [base mutableCopy];
    [changes enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        if (value == NSNull.null) {
            [merged removeObjectForKey:key];
        } else {
            merged[key] = value;
        }
    }];
    return merged;
}

static BOOL MCReadDigits(const char *p, int count, int *outVal) {
    int v = 0;
    for (int i = 0; i < count; i++) {
        unsigned char c = (unsigned char)p[i];
        if (c < '0' || c > '9') return NO;
        v = v * 10 + (int)(c - '0');
    }
    *outVal = v;
    return YES;
}

double MCParseISO8601UTC(NSString *isoString) {
    if (isoString.length < 19) return 0.0;
    const char *s = isoString.UTF8String;
    if (!s || strlen(s) < 19) return 0.0;

    int y = 0, mo = 0, d = 0, h = 0, mi = 0, sec = 0;
    if (!MCReadDigits(s, 4, &y) || s[4] != '-' ||
        !MCReadDigits(s + 5, 2, &mo) || s[7] != '-' ||
        !MCReadDigits(s + 8, 2, &d) || (s[10] != 'T' && s[10] != 't' && s[10] != ' ') ||
        !MCReadDigits(s + 11, 2, &h) || s[13] != ':' ||
        !MCReadDigits(s + 14, 2, &mi) || s[16] != ':' ||
        !MCReadDigits(s + 17, 2, &sec)) {
        return 0.0;
    }
    if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || sec > 60) {
        return 0.0;
    }

    const char *p = s + 19;
    double frac = 0.0;
    if (*p == '.' || *p == ',') {
        p++;
        double scale = 0.1;
        while (*p >= '0' && *p <= '9') {
            frac += (double)(*p - '0') * scale;
            scale *= 0.1;
            p++;
        }
    }

    int tzOffsetSec = 0;
    if (*p == '+' || *p == '-') {
        int sign = (*p == '+') ? 1 : -1;
        p++;
        int tzH = 0, tzM = 0;
        if (MCReadDigits(p, 2, &tzH)) {
            p += 2;
            if (*p == ':') p++;
            if (p[0] >= '0' && p[0] <= '9' && p[1] >= '0' && p[1] <= '9') {
                MCReadDigits(p, 2, &tzM);
            }
            tzOffsetSec = sign * (tzH * 3600 + tzM * 60);
        }
    }

    struct tm t;
    memset(&t, 0, sizeof(t));
    t.tm_year = y - 1900;
    t.tm_mon = mo - 1;
    t.tm_mday = d;
    t.tm_hour = h;
    t.tm_min = mi;
    t.tm_sec = sec;
    time_t epoch = timegm(&t);
    if (epoch == (time_t)-1 && y != 1969) return 0.0;
    return (double)epoch - (double)tzOffsetSec + frac;
}

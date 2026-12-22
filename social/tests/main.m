#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <WebKit/WebKit.h>
#import <sqlite3.h>

#import "filter/TPFilterScripts.h"
#import "filter/TPNavigationPolicy.h"
#import "pause/TPPauseController.h"
#import "tracker/TPUsageStore.h"

static int gFailures = 0;
static int gChecks = 0;

#define EXPECT(cond, fmt, ...) do { \
    gChecks++; \
    if (!(cond)) { \
        gFailures++; \
        NSString *msg = [NSString stringWithFormat:@fmt, ##__VA_ARGS__]; \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, msg.UTF8String); \
    } \
} while (0)

static NSURL *U(NSString *s) {
    return [NSURL URLWithString:s];
}

@interface TPTestPauseDelegate : NSObject <TPPauseControllerDelegate>
@property (nonatomic, assign) NSInteger changeCount;
@property (nonatomic, assign) TPPauseState lastState;
@end

@implementation TPTestPauseDelegate
- (void)pauseControllerDidChangeState:(TPPauseController *)controller {
    self.changeCount += 1;
    self.lastState = controller.state;
}
@end

static void testNavigationPolicy(void) {
    TPNavigationPolicy *p = [[TPNavigationPolicy alloc] init];
    p.selfUsername = @"@DaviLima ";
    EXPECT([p.selfUsername isEqualToString:@"davilima"], "username normalization failed: %@", p.selfUsername);

    // Reject reserved Instagram route segments and invalid characters as selfUsername.
    p.selfUsername = @"highlights";
    EXPECT(p.selfUsername == nil, "reserved username 'highlights' must be rejected");
    p.selfUsername = @"bad user!";
    EXPECT(p.selfUsername == nil, "invalid username chars must be rejected");
    p.selfUsername = @"@davilima";
    EXPECT([p.selfUsername isEqualToString:@"davilima"], "valid username must be accepted");

    // Cold launch starts on /explore/, redirects to login when logged out, and post-login "/" MUST redirect back to /explore/.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/explore/") fromURL:nil] == TPNavDecisionAllow,
           "cold explore must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/accounts/login/") fromURL:U(@"https://www.instagram.com/explore/")] == TPNavDecisionAllow,
           "login redirect must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/") fromURL:U(@"https://www.instagram.com/accounts/login/")] == TPNavDecisionRedirectToSearch,
           "post-login root must redirect to Search");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/explore/") fromURL:nil] == TPNavDecisionAllow,
           "post-login explore landing allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/") fromURL:U(@"https://www.instagram.com/explore/")] == TPNavDecisionAllow,
           "deliberate Home tap after landing allowed for own story");

    // Facebook OAuth allowed and resets post-auth landing.
    EXPECT([p evaluateURL:U(@"https://m.facebook.com/login/") fromURL:nil] == TPNavDecisionAllow,
           "facebook oauth must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/") fromURL:U(@"https://m.facebook.com/login/")] == TPNavDecisionRedirectToSearch,
           "post-OAuth root must redirect to Search");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/explore/") fromURL:nil] == TPNavDecisionAllow,
           "explore after OAuth allowed");

    // Notifications (/accounts/activity/) must NOT be treated as login auth or reset initial landing.
    EXPECT(![TPNavigationPolicy isAuthPath:@"/accounts/activity/"],
           "/accounts/activity/ must not be classified as auth path");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/accounts/activity/") fromURL:U(@"https://www.instagram.com/")] == TPNavDecisionAllow,
           "notifications must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/") fromURL:U(@"https://www.instagram.com/accounts/activity/")] == TPNavDecisionAllow,
           "returning Home after notifications must not reset initial landing");

    // Deep links to native IG app / App Store cancelled.
    EXPECT([p evaluateURL:U(@"instagram://reels") fromURL:nil] == TPNavDecisionCancel,
           "instagram:// deep link must be cancelled");
    EXPECT([p evaluateURL:U(@"itms-apps://itunes.apple.com/app/id389801252") fromURL:nil] == TPNavDecisionCancel,
           "app store redirect must be cancelled");

    // External links open outside Tempo.
    EXPECT([p evaluateURL:U(@"https://example.com/article") fromURL:nil] == TPNavDecisionOpenExternal,
           "external url must open outside");
    EXPECT([p evaluateURL:U(@"https://l.instagram.com/?u=https%3A%2F%2Fexample.com") fromURL:nil] == TPNavDecisionOpenExternal,
           "l.instagram.com shim must open outside");

    // Reels blocked from feed/explore/inbox, allowed ONLY from a Direct thread or directly from a person's profile (scroll-locked).
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reels/") fromURL:U(@"https://www.instagram.com/explore/")] == TPNavDecisionRedirectToSearch,
           "reels tab must be blocked");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/ABC123/") fromURL:U(@"https://www.instagram.com/explore/")] == TPNavDecisionRedirectToSearch,
           "reel from explore must be blocked");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/direct/inbox/") fromURL:nil] == TPNavDecisionAllow,
           "direct inbox allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/FROM_INBOX/") fromURL:U(@"https://www.instagram.com/direct/inbox/")] == TPNavDecisionRedirectToSearch,
           "reel from direct inbox (not thread) must be blocked");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reels/videos/") fromURL:U(@"https://www.instagram.com/direct/t/99/")] == TPNavDecisionRedirectToSearch,
           "reels sub-feed must stay blocked even from direct thread");

    // Profile reels (/alice/ or /alice/reels/) allowed and scroll-locked to the tapped reel, returning to profile on advance.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/alice/reels/") fromURL:U(@"https://www.instagram.com/alice/")] == TPNavDecisionAllow,
           "profile reels tab must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/alice/reel/PROF_REEL_1/") fromURL:U(@"https://www.instagram.com/alice/reels/")] == TPNavDecisionAllowLockedReel,
           "reel tapped directly from profile reels tab must be allowed and scroll-locked");
    EXPECT([p.originPath isEqualToString:@"/alice/reels/"], "profile reel originPath mismatch: %@", p.originPath);
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/PROF_NEXT/") fromURL:U(@"https://www.instagram.com/alice/reel/PROF_REEL_1/")] == TPNavDecisionReturnToOrigin,
           "advancing from profile reel to next reel must return to profile");
    EXPECT([p.originReturnURL.absoluteString isEqualToString:@"https://www.instagram.com/alice/reels/"],
           "profile originReturnURL mismatch: %@", p.originReturnURL.absoluteString);
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/alice/") fromURL:nil] == TPNavDecisionAllow,
           "returning to profile resets reel allowance");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/PROF_REEL_2/") fromURL:U(@"https://www.instagram.com/alice/")] == TPNavDecisionAllowLockedReel,
           "short /reel/<id>/ tapped from profile main grid must be allowed and scroll-locked");

    // DM Reel allowed ONLY for tapped shortcode from Direct thread, locked against advancing, returning to originating thread.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/direct/t/42/") fromURL:nil] == TPNavDecisionAllow,
           "direct thread must be allowed");
    // Explicit non-Direct sourceURL must NOT inherit stale lastAllowedPath=/direct/t/42/.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/STALE_TEST/") fromURL:U(@"https://www.instagram.com/explore/")] == TPNavDecisionRedirectToSearch,
           "explicit non-Direct source must not inherit stale Direct thread");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/direct/t/42/") fromURL:nil] == TPNavDecisionAllow,
           "re-enter direct thread");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/DM_ONE/") fromURL:U(@"https://www.instagram.com/direct/t/42/")] == TPNavDecisionAllowLockedReel,
           "reel tapped from DM thread must be allowed and scroll-locked");
    EXPECT([p.originPath isEqualToString:@"/direct/t/42/"], "originPath mismatch: %@", p.originPath);
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/DM_ONE/?igsh=xyz") fromURL:U(@"https://www.instagram.com/reel/DM_ONE/")] == TPNavDecisionAllowLockedReel,
           "same DM reel query reload must stay allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reel/NEXT_SCROLL/") fromURL:U(@"https://www.instagram.com/reel/DM_ONE/")] == TPNavDecisionReturnToOrigin,
           "scrolling to a second reel from DM reel must return to Direct thread");
    EXPECT([p.originReturnURL.absoluteString isEqualToString:@"https://www.instagram.com/direct/t/42/"],
           "originReturnURL mismatch: %@", p.originReturnURL.absoluteString);

    // Username-prefixed reel from DM thread also allowed & locked.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/direct/t/77/") fromURL:nil] == TPNavDecisionAllow,
           "enter thread 77");
    EXPECT([p noteSPARoutePath:@"/creator/reel/DM_TWO/"] == TPNavDecisionAllowLockedReel,
           "username-prefixed reel from DM thread allowed via SPA");
    EXPECT([p.allowedReelID isEqualToString:@"DM_TWO"], "allowedReelID must track DM_TWO");
    EXPECT([p noteSPARoutePath:@"/creator/reel/DM_THREE/"] == TPNavDecisionReturnToOrigin,
           "next username-prefixed reel must be blocked");

    // Stories & Highlights: own story always allowed; other users' stories & highlights ONLY when opened directly from that profile.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/davilima/12345/") fromURL:U(@"https://www.instagram.com/")] == TPNavDecisionAllow,
           "own story must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/someoneelse/999/") fromURL:U(@"https://www.instagram.com/")] == TPNavDecisionRedirectToSearch,
           "other users' stories from home must be blocked");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/someoneelse/999/") fromURL:U(@"https://www.instagram.com/accounts/activity/")] == TPNavDecisionRedirectToSearch,
           "other users' stories from notifications must be blocked");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/highlights/123/") fromURL:U(@"https://www.instagram.com/")] == TPNavDecisionRedirectToSearch,
           "story highlights from home must be blocked");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/create/story/") fromURL:U(@"https://www.instagram.com/")] == TPNavDecisionAllow,
           "create own story must be allowed");

    // Directly from Alice's profile: Alice's stories & highlights allowed; auto-advance to Bob blocked back to Alice's profile.
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/alice/") fromURL:U(@"https://www.instagram.com/explore/")] == TPNavDecisionAllow,
           "alice profile allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/bob/111/") fromURL:U(@"https://www.instagram.com/alice/")] == TPNavDecisionRedirectToSearch,
           "bob story must not open from alice profile");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/alice/111/") fromURL:U(@"https://www.instagram.com/alice/")] == TPNavDecisionAllow,
           "alice story opened directly from alice profile must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/alice/222/") fromURL:U(@"https://www.instagram.com/stories/alice/111/")] == TPNavDecisionAllow,
           "next slide of alice story must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/bob/333/") fromURL:U(@"https://www.instagram.com/stories/alice/222/")] == TPNavDecisionReturnToOrigin,
           "auto-advancing from alice story to bob story must return to alice profile");
    EXPECT([p.originReturnURL.absoluteString isEqualToString:@"https://www.instagram.com/alice/"],
           "story return url must be alice profile, got %@", p.originReturnURL.absoluteString);
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/alice/") fromURL:nil] == TPNavDecisionAllow,
           "back on alice profile");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/highlights/179123/") fromURL:U(@"https://www.instagram.com/alice/")] == TPNavDecisionAllow,
           "pinned highlights opened directly from profile must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/highlights/179456/") fromURL:U(@"https://www.instagram.com/stories/highlights/179123/")] == TPNavDecisionAllow,
           "advancing within profile pinned highlights must be allowed");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/bob/444/") fromURL:U(@"https://www.instagram.com/stories/highlights/179456/")] == TPNavDecisionReturnToOrigin,
           "leaving profile highlights into another user's story must return to alice profile");

    // Paused lifts all Instagram route blocks.
    p.paused = YES;
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reels/") fromURL:nil] == TPNavDecisionAllow,
           "reels must be allowed while paused");
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/stories/someoneelse/999/") fromURL:nil] == TPNavDecisionAllow,
           "other stories must be allowed while paused");
    p.paused = NO;
    EXPECT([p evaluateURL:U(@"https://www.instagram.com/reels/") fromURL:nil] == TPNavDecisionRedirectToSearch,
           "reels must be blocked again after pause ends");
}

static void testWebKitContentRuleCompilation(void) {
    NSString *json = [TPFilterScripts contentRuleListJSON];
    NSError *err = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:&err];
    EXPECT(err == nil && [parsed isKindOfClass:[NSArray class]] && [(NSArray *)parsed count] == 3,
           "content rule list JSON must contain 3 valid rules: %@", err);

    __block BOOL done = NO;
    __block BOOL compiledOK = NO;
    __block NSError *compileErr = nil;
    NSString *testID = @"tempo.test.blocker.v2";
    WKContentRuleListStore *store = WKContentRuleListStore.defaultStore;
    [store compileContentRuleListForIdentifier:testID
                        encodedContentRuleList:json
                             completionHandler:^(WKContentRuleList * _Nullable list, NSError * _Nullable error) {
        compiledOK = (list != nil && error == nil);
        compileErr = error;
        [store removeContentRuleListForIdentifier:testID completionHandler:^(__unused NSError * _Nullable rmErr) {
            done = YES;
        }];
    }];

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
    while (!done && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    EXPECT(done, "WKContentRuleListStore compilation timed out");
    EXPECT(compiledOK, "WebKit rejected content rule list: %@", compileErr);
}

// Minimal DOM + browser harness inside JavaScriptCore to execute the exact shipped JS without mocking away its logic.
static NSString *TPJSHarnessPrefix(NSString *hostname, NSString *pathname) {
    return [NSString stringWithFormat:@""
        "var __redirects = [];\n"
        "var __nativeMsgs = [];\n"
        "var __storage = {};\n"
        "var __listeners = {};\n"
        "var __rafQueue = [];\n"
        "var __observerActive = false;\n"
        "var location = {\n"
        "  hostname: '%@',\n"
        "  pathname: '%@',\n"
        "  href: 'https://%@%@',\n"
        "  replace: function(u) { __redirects.push(u); }\n"
        "};\n"
        "var localStorage = {\n"
        "  getItem: function(k) { return Object.prototype.hasOwnProperty.call(__storage, k) ? __storage[k] : null; },\n"
        "  setItem: function(k, v) { __storage[k] = String(v); },\n"
        "  removeItem: function(k) { delete __storage[k]; }\n"
        "};\n"
        "function URL(u, base) {\n"
        "  var s = String(u);\n"
        "  if (s.indexOf('http') === 0) {\n"
        "    var m = s.match(/^https?:\\/\\/([^\\/]+)(\\/[^?#]*)?/);\n"
        "    this.hostname = m ? m[1] : location.hostname;\n"
        "    this.pathname = (m && m[2]) ? m[2] : '/';\n"
        "  } else {\n"
        "    this.hostname = location.hostname;\n"
        "    this.pathname = s.charAt(0) === '/' ? s.split(/[?#]/)[0] : '/' + s.split(/[?#]/)[0];\n"
        "  }\n"
        "}\n"
        "var history = {\n"
        "  pushState: function(st, title, u) { if (u != null) { location.pathname = new URL(u, location.href).pathname; } },\n"
        "  replaceState: function(st, title, u) { if (u != null) { location.pathname = new URL(u, location.href).pathname; } }\n"
        "};\n"
        "function mkEl(tag, attrs, text) {\n"
        "  var el = {\n"
        "    nodeType: 1, tagName: tag.toUpperCase(), attrs: Object.assign({}, attrs || {}),\n"
        "    textContent: text || '', children: [], parentElement: null, isConnected: true,\n"
        "    autoplay: false, preload: 'auto', paused: false, _pauseCalls: 0,\n"
        "    classList: { _set: {}, add: function(c){ this._set[c]=1; }, remove: function(c){ delete this._set[c]; }, contains: function(c){ return !!this._set[c]; } },\n"
        "    getAttribute: function(k){ return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; },\n"
        "    setAttribute: function(k,v){ this.attrs[k] = String(v); },\n"
        "    removeAttribute: function(k){ delete this.attrs[k]; },\n"
        "    hasAttribute: function(k){ return Object.prototype.hasOwnProperty.call(this.attrs, k); },\n"
        "    appendChild: function(ch){ ch.parentElement = this; this.children.push(ch); return ch; },\n"
        "    contains: function(o){ var cur = o; while (cur) { if (cur === this) return true; cur = cur.parentElement; } return false; },\n"
        "    pause: function(){ this.paused = true; this._pauseCalls++; },\n"
        "    getBoundingClientRect: function(){ return { top: 100, height: 400 }; },\n"
        "    matches: function(sel) {\n"
        "      return sel.split(',').some(function(raw){\n"
        "        var s = raw.trim();\n"
        "        if (s === 'main') return el.tagName === 'MAIN';\n"
        "        if (s === 'article') return el.tagName === 'ARTICLE';\n"
        "        if (s === 'video') return el.tagName === 'VIDEO';\n"
        "        if (s === 'canvas') return el.tagName === 'CANVAS';\n"
        "        if (s === 'img') return el.tagName === 'IMG';\n"
        "        if (s === 'input') return el.tagName === 'INPUT';\n"
        "        if (s === 'textarea') return el.tagName === 'TEXTAREA';\n"
        "        if (s === 'form') return el.tagName === 'FORM';\n"
        "        if (s === 'li') return el.tagName === 'LI';\n"
        "        if (s === 'ul li') return el.tagName === 'LI' && el.parentElement && el.parentElement.tagName === 'UL';\n"
        "        if (s === '[contenteditable=\"true\"]') return el.getAttribute('contenteditable') === 'true';\n"
        "        if (s === '[role=\"main\"]') return el.getAttribute('role') === 'main';\n"
        "        if (s === '[role=\"feed\"]') return el.getAttribute('role') === 'feed';\n"
        "        if (s === '[role=\"dialog\"]') return el.getAttribute('role') === 'dialog';\n"
        "        if (s === '[role=\"listbox\"]') return el.getAttribute('role') === 'listbox';\n"
        "        if (s === '[role=\"search\"]') return el.getAttribute('role') === 'search';\n"
        "        if (s === '[role=\"menuitem\"]') return el.getAttribute('role') === 'menuitem';\n"
        "        if (s === '[data-tp-hide]') return el.hasAttribute('data-tp-hide');\n"
        "        if (s === '[data-tp-hide=\"explore\"]') return el.getAttribute('data-tp-hide') === 'explore';\n"
        "        if (s === '[data-tp-hide=\"home\"]') return el.getAttribute('data-tp-hide') === 'home';\n"
        "        if (s === '[data-tp-hide=\"story\"]') return el.getAttribute('data-tp-hide') === 'story';\n"
        "        if (s === '[data-tp-keep]') return el.hasAttribute('data-tp-keep');\n"
        "        if (s === '[data-tp-keep=\"1\"]') return el.getAttribute('data-tp-keep') === '1';\n"
        "        if (s === '[data-tp-own-story]') return el.hasAttribute('data-tp-own-story');\n"
        "        if (s === 'video[data-tp-media-paused=\"1\"]') return el.tagName === 'VIDEO' && el.getAttribute('data-tp-media-paused') === '1';\n"
        "        if (s === 'a[href]') return el.tagName === 'A' && el.hasAttribute('href');\n"
        "        if (s === 'a[href^=\"/p/\"]') return el.tagName === 'A' && (el.getAttribute('href')||'').indexOf('/p/') === 0;\n"
        "        if (s === 'a[href^=\"/reel/\"]') return el.tagName === 'A' && (el.getAttribute('href')||'').indexOf('/reel/') === 0;\n"
        "        if (s === 'a[href^=\"/reels/\"]') return el.tagName === 'A' && (el.getAttribute('href')||'').indexOf('/reels/') === 0;\n"
        "        if (s === 'a[href^=\"/stories/\"]') return el.tagName === 'A' && (el.getAttribute('href')||'').indexOf('/stories/') === 0;\n"
        "        if (s === 'a[href^=\"/create/story\"]') return el.tagName === 'A' && (el.getAttribute('href')||'').indexOf('/create/story') === 0;\n"
        "        if (s === 'button[aria-label]' || s === '[role=\"button\"][aria-label]') return (el.tagName === 'BUTTON' || el.getAttribute('role') === 'button') && el.hasAttribute('aria-label');\n"
        "        if (s.indexOf('aria-label*=\"story\"') !== -1) return (el.tagName === 'BUTTON' || el.getAttribute('role') === 'button') && /story/i.test(el.getAttribute('aria-label')||'');\n"
        "        if (s.indexOf('aria-label*=\"hist') !== -1) return (el.tagName === 'BUTTON' || el.getAttribute('role') === 'button') && /hist[o\\u00f3]ria/i.test(el.getAttribute('aria-label')||'');\n"
        "        if (s === 'nav a[href]') return el.tagName === 'A' && el.hasAttribute('href') && !!el.closest('nav');\n"
        "        if (s === 'nav') return el.tagName === 'NAV';\n"
        "        if (s === '[role=\"tablist\"] a[href]') return el.tagName === 'A' && el.hasAttribute('href') && !!el.closest('[role=\"tablist\"]');\n"
        "        if (s === '[role=\"tablist\"]') return el.getAttribute('role') === 'tablist';\n"
        "        if (s === '[role=\"menu\"] [role=\"menuitem\"]') return el.getAttribute('role') === 'menuitem' && !!el.closest('[role=\"menu\"]');\n"
        "        if (s === '[role=\"menu\"]') return el.getAttribute('role') === 'menu';\n"
        "        return false;\n"
        "      });\n"
        "    },\n"
        "    closest: function(sel){ var cur = this; while (cur) { if (cur.matches && cur.matches(sel)) return cur; cur = cur.parentElement; } return null; },\n"
        "    querySelectorAll: function(sel){\n"
        "      var out = [];\n"
        "      function walk(n){ for (var i=0;i<n.children.length;i++){ var c=n.children[i]; if (c.matches(sel)) out.push(c); walk(c); } }\n"
        "      walk(this);\n"
        "      return out;\n"
        "    },\n"
        "    querySelector: function(sel){ var a = this.querySelectorAll(sel); return a.length ? a[0] : null; }\n"
        "  };\n"
        "  return el;\n"
        "}\n"
        "var __docRoot = mkEl('html', {});\n"
        "var __head = mkEl('head', {}); __docRoot.appendChild(__head);\n"
        "var __body = mkEl('body', {}); __docRoot.appendChild(__body);\n"
        "var document = {\n"
        "  documentElement: __docRoot, head: __head, body: __body,\n"
        "  getElementById: function(id){ return __docRoot.querySelectorAll('style').filter(function(s){ return s.id === id; })[0] || null; },\n"
        "  createElement: function(tag){ return mkEl(tag, {}); },\n"
        "  querySelector: function(sel){ return __docRoot.querySelector(sel); },\n"
        "  querySelectorAll: function(sel){ return __docRoot.querySelectorAll(sel); },\n"
        "  addEventListener: function(){}\n"
        "};\n"
        "function MutationObserver(cb){ this._cb = cb; }\n"
        "MutationObserver.prototype.observe = function(){ __observerActive = true; };\n"
        "MutationObserver.prototype.disconnect = function(){ __observerActive = false; };\n"
        "function requestAnimationFrame(cb){ __rafQueue.push(cb); }\n"
        "function __flushRAF(){ while (__rafQueue.length) { var fn = __rafQueue.shift(); fn(); } }\n"
        "var window = {\n"
        "  innerHeight: 800,\n"
        "  webkit: { messageHandlers: { tempo: { postMessage: function(m){ __nativeMsgs.push(m); } } } },\n"
        "  addEventListener: function(t, fn){ (__listeners[t] = __listeners[t] || []).push(fn); },\n"
        "  removeEventListener: function(t, fn){ if (!__listeners[t]) return; __listeners[t] = __listeners[t].filter(function(f){ return f !== fn; }); }\n"
        "};\n",
        hostname, pathname, hostname, pathname];
}

static JSContext *TPMakeJSContext(void) {
    JSContext *ctx = [[JSContext alloc] init];
    ctx.exceptionHandler = ^(__unused JSContext *c, JSValue *exception) {
        gFailures++;
        fprintf(stderr, "FAIL JS exception: %s\n", exception.toString.UTF8String);
    };
    return ctx;
}

static void testFilterScriptsBehavior(void) {
    // 1. Origin guard: script must do nothing on facebook.com OAuth pages.
    {
        JSContext *ctx = TPMakeJSContext();
        [ctx evaluateScript:TPJSHarnessPrefix(@"m.facebook.com", @"/reels/")];
        [ctx evaluateScript:[TPFilterScripts documentStartScriptWithPaused:NO selfUsername:@"davilima" allowedReelID:nil allowedStoryOwner:nil allowProfileHighlights:NO originPath:nil]];
        EXPECT(![ctx[@"window"][@"__tempoInstalled"] toBool], "script must not install on non-Instagram host");
        EXPECT([ctx[@"__redirects"][@"length"] toInt32] == 0, "non-Instagram host must never redirect");
    }

    // 2. Bootstrap during Pause at /reels/ must NOT redirect.
    {
        JSContext *ctx = TPMakeJSContext();
        [ctx evaluateScript:TPJSHarnessPrefix(@"www.instagram.com", @"/reels/")];
        [ctx evaluateScript:[TPFilterScripts documentStartScriptWithPaused:YES selfUsername:@"davilima" allowedReelID:nil allowedStoryOwner:nil allowProfileHighlights:NO originPath:nil]];
        EXPECT([ctx[@"__redirects"][@"length"] toInt32] == 0, "paused bootstrap at /reels/ must not redirect");
        EXPECT(![[ctx evaluateScript:@"__docRoot.classList.contains('tp-active')"] toBool], "paused bootstrap must not enable tp-active");
    }

    // 3. Full-page authorized DM Reel bootstrap: stays allowed, locks vertical swipe (even at x=15!), allows horizontal edge swipe & textarea typing, blocks pushState to next reel.
    {
        JSContext *ctx = TPMakeJSContext();
        [ctx evaluateScript:TPJSHarnessPrefix(@"www.instagram.com", @"/reel/DM_ONE/")];
        [ctx evaluateScript:[TPFilterScripts documentStartScriptWithPaused:NO selfUsername:@"davilima" allowedReelID:@"DM_ONE" allowedStoryOwner:nil allowProfileHighlights:NO originPath:@"/direct/t/42/"]];
        EXPECT([ctx[@"__redirects"][@"length"] toInt32] == 0, "seeded DM reel must not redirect");
        EXPECT([[ctx evaluateScript:@"__docRoot.classList.contains('tp-dm-reel-lock')"] toBool], "DM reel must enable scroll lock");

        // Vertical swipe at x=15 MUST be prevented (no edge bypass!).
        JSValue *vertBlocked = [ctx evaluateScript:@""
            "var ev1 = { touches: [{ clientX: 15, clientY: 300 }] };\n"
            "(__listeners.touchstart || []).forEach(function(f){ f(ev1); });\n"
            "var prevented = false;\n"
            "var ev2 = { touches: [{ clientX: 17, clientY: 260 }], target: __body, preventDefault: function(){ prevented = true; }, stopPropagation: function(){} };\n"
            "(__listeners.touchmove || []).forEach(function(f){ f(ev2); });\n"
            "prevented;"];
        EXPECT([vertBlocked toBool], "vertical swipe at x=15 must be blocked on DM reel");

        // Horizontal edge swipe-back at x=15 MUST stay allowed.
        JSValue *horizAllowed = [ctx evaluateScript:@""
            "var ev3 = { touches: [{ clientX: 15, clientY: 300 }] };\n"
            "(__listeners.touchstart || []).forEach(function(f){ f(ev3); });\n"
            "var prevented2 = false;\n"
            "var ev4 = { touches: [{ clientX: 60, clientY: 304 }], target: __body, preventDefault: function(){ prevented2 = true; }, stopPropagation: function(){} };\n"
            "(__listeners.touchmove || []).forEach(function(f){ f(ev4); });\n"
            "!prevented2;"];
        EXPECT([horizAllowed toBool], "horizontal left-edge swipe must stay allowed on DM reel");

        // Typing 'j' inside a textarea or scrolling a dialog MUST stay allowed.
        JSValue *textareaAllowed = [ctx evaluateScript:@""
            "var ta = mkEl('textarea', {}); __body.appendChild(ta);\n"
            "var prevented3 = false;\n"
            "var kev = { key: 'j', target: ta, preventDefault: function(){ prevented3 = true; }, stopPropagation: function(){} };\n"
            "(__listeners.keydown || []).forEach(function(f){ f(kev); });\n"
            "!prevented3;"];
        EXPECT([textareaAllowed toBool], "typing 'j' in comment textarea must not be blocked");

        // SPA pushState to next reel is suppressed; path stays DM_ONE.
        [ctx evaluateScript:@"history.pushState({}, '', '/reel/NEXT_TWO/');"];
        EXPECT([[ctx evaluateScript:@"location.pathname"] toString] != nil &&
               [[[ctx evaluateScript:@"location.pathname"] toString] isEqualToString:@"/reel/DM_ONE/"],
               "pushState to next reel must stay on DM_ONE");
    }

    // 4. Home DOM: exact handle matching ('ann' must NOT keep 'joanna'), own story inside [role=feed] kept, feed posts hidden & videos paused, pause restores video attrs.
    {
        JSContext *ctx = TPMakeJSContext();
        [ctx evaluateScript:TPJSHarnessPrefix(@"www.instagram.com", @"/")];
        [ctx evaluateScript:@""
            "var main = mkEl('main', {}); __body.appendChild(main);\n"
            "var feed = mkEl('div', { role: 'feed' }); main.appendChild(feed);\n"
            "var ul = mkEl('ul', {}); feed.appendChild(ul);\n"
            "var liOwn = mkEl('li', {}); ul.appendChild(liOwn);\n"
            "var btnOwn = mkEl('button', { 'aria-label': 'Seu story' }, 'Seu story'); liOwn.appendChild(btnOwn);\n"
            "var liJoanna = mkEl('li', {}); ul.appendChild(liJoanna);\n"
            "var btnJoanna = mkEl('button', { 'aria-label': 'Story de joanna' }, 'joanna'); liJoanna.appendChild(btnJoanna);\n"
            "var liPlainOther = mkEl('li', {}); ul.appendChild(liPlainOther);\n"
            "liPlainOther.appendChild(mkEl('a', { href: '/stories/other/123/' }, 'other'));\n"
            "var post = mkEl('article', {}); feed.appendChild(post);\n"
            "var vid = mkEl('video', {}); vid.autoplay = true; vid.preload = 'auto'; post.appendChild(vid);\n"];
        [ctx evaluateScript:[TPFilterScripts documentStartScriptWithPaused:NO selfUsername:@"ann" allowedReelID:nil allowedStoryOwner:nil allowProfileHighlights:NO originPath:nil]];
        [ctx evaluateScript:@"__flushRAF();"];

        EXPECT(![[ctx evaluateScript:@"liOwn.hasAttribute('data-tp-hide')"] toBool], "own story inside [role=feed] must stay visible");
        EXPECT([[ctx evaluateScript:@"liOwn.getAttribute('data-tp-keep') === '1'"] toBool], "own story must be marked keep");
        EXPECT([[ctx evaluateScript:@"liOwn.getAttribute('data-tp-own-story') === '1'"] toBool], "own story must be marked data-tp-own-story");
        EXPECT([[ctx evaluateScript:@"liJoanna.getAttribute('data-tp-hide') === 'story'"] toBool], "joanna story must be hidden with global story tag when selfUser is ann");
        EXPECT([[ctx evaluateScript:@"liPlainOther.getAttribute('data-tp-hide') === 'story'"] toBool], "plain /stories/other/ link must be hidden with global story tag");
        EXPECT([[ctx evaluateScript:@"post.getAttribute('data-tp-hide') === 'home'"] toBool], "feed post must be hidden");
        EXPECT([[ctx evaluateScript:@"vid.paused && !vid.autoplay && vid.preload === 'none'"] toBool], "hidden post video must be paused");

        // Clicking Notifications (/accounts/activity/) must keep tp-active ON and NEVER unhide mounted stories during transition.
        [ctx evaluateScript:@"history.pushState({}, '', '/accounts/activity/'); __flushRAF();"];
        EXPECT([[ctx evaluateScript:@"document.documentElement.classList.contains('tp-active')"] toBool],
               "notifications route /accounts/activity/ must keep tp-active enabled");
        EXPECT([[ctx evaluateScript:@"liJoanna.getAttribute('data-tp-hide') === 'story'"] toBool],
               "other stories must stay hidden during transition to notifications");
        EXPECT([[ctx evaluateScript:@"liPlainOther.getAttribute('data-tp-hide') === 'story'"] toBool],
               "story links must stay hidden during transition to notifications");
        EXPECT([[ctx evaluateScript:@"__observerActive"] toBool],
               "observer must stay active on notifications route to suppress transient story trays");

        // Pausing restores video attributes and clears hides; clearing username via null removes storage.
        JSValue *ack = [ctx evaluateScript:[TPFilterScripts stateUpdateScriptWithPaused:YES selfUsername:nil allowedReelID:nil allowedStoryOwner:nil allowProfileHighlights:NO originPath:nil]];
        EXPECT([ack toBool], "__tempoSetState must return true acknowledgment");
        EXPECT([[ctx evaluateScript:@"!liJoanna.hasAttribute('data-tp-hide')"] toBool], "pause must clear story hides");
        EXPECT([[ctx evaluateScript:@"vid.autoplay === true && vid.preload === 'auto'"] toBool], "pause must restore video autoplay/preload");
        EXPECT([[ctx evaluateScript:@"localStorage.getItem('__tp_self_user') === null"] toBool], "passing null selfUsername must clear localStorage");
    }

    // 5. Explore DOM: hide media tiles + sibling videos inside tile wrapper, NEVER hide search listbox or profile links, clear stale tags on SPA route change.
    {
        JSContext *ctx = TPMakeJSContext();
        [ctx evaluateScript:TPJSHarnessPrefix(@"www.instagram.com", @"/explore/")];
        [ctx evaluateScript:@""
            "var main = mkEl('main', {}); __body.appendChild(main);\n"
            "var listbox = mkEl('div', { role: 'listbox' }); main.appendChild(listbox);\n"
            "var searchProfile = mkEl('a', { href: '/alice/' }, 'alice'); listbox.appendChild(searchProfile);\n"
            "var searchReel = mkEl('a', { href: '/reel/IN_LISTBOX/' }, 'reel'); listbox.appendChild(searchReel);\n"
            "var sharedWrap = mkEl('div', {}); main.appendChild(sharedWrap);\n"
            "var profileLink = mkEl('a', { href: '/bob/' }, 'bob'); sharedWrap.appendChild(profileLink);\n"
            "var mixedTile = mkEl('a', { href: '/p/MIXED/' }, ''); sharedWrap.appendChild(mixedTile);\n"
            "var tileWrap = mkEl('div', {}); main.appendChild(tileWrap);\n"
            "var tileLink = mkEl('a', { href: '/reel/GRID1/' }, ''); tileWrap.appendChild(tileLink);\n"
            "var siblingVid = mkEl('video', {}); siblingVid.autoplay = true; tileWrap.appendChild(siblingVid);\n"];
        [ctx evaluateScript:[TPFilterScripts documentStartScriptWithPaused:NO selfUsername:@"davilima" allowedReelID:nil allowedStoryOwner:nil allowProfileHighlights:NO originPath:nil]];
        [ctx evaluateScript:@"__flushRAF();"];

        EXPECT(![[ctx evaluateScript:@"listbox.hasAttribute('data-tp-hide')"] toBool], "search listbox must never be hidden");
        EXPECT(![[ctx evaluateScript:@"searchProfile.hasAttribute('data-tp-hide')"] toBool], "search profile result must stay visible");
        EXPECT(![[ctx evaluateScript:@"sharedWrap.hasAttribute('data-tp-hide')"] toBool], "shared parent holding a profile link must not be hidden");
        EXPECT([[ctx evaluateScript:@"tileWrap.getAttribute('data-tp-hide') === 'explore'"] toBool], "pure media tile wrapper must be hidden");
        EXPECT([[ctx evaluateScript:@"siblingVid.paused && siblingVid.preload === 'none'"] toBool], "sibling video inside hidden explore tile wrapper must be paused");

        // Navigating via SPA to /alice/ clears stale hide tags, marks tp-route-profile, and disconnects observer.
        [ctx evaluateScript:@"history.pushState({}, '', '/alice/');"];
        EXPECT(![[ctx evaluateScript:@"tileWrap.hasAttribute('data-tp-hide')"] toBool], "stale explore hide tags must clear on SPA navigation to profile");
        EXPECT([[ctx evaluateScript:@"__docRoot.classList.contains('tp-route-profile')"] toBool], "profile route must set tp-route-profile");
        EXPECT(![[ctx evaluateScript:@"__observerActive"] toBool], "observer must disconnect on routes needing no DOM filter");
    }

    // 6. Profile browsing SPA flows: reels (scroll-locked), profile stories (auto-advance to next person blocked), and pinned highlights.
    {
        JSContext *ctx = TPMakeJSContext();
        [ctx evaluateScript:TPJSHarnessPrefix(@"www.instagram.com", @"/alice/")];
        [ctx evaluateScript:[TPFilterScripts documentStartScriptWithPaused:NO selfUsername:@"davilima" allowedReelID:nil allowedStoryOwner:nil allowProfileHighlights:NO originPath:nil]];
        EXPECT([[ctx evaluateScript:@"__docRoot.classList.contains('tp-route-profile')"] toBool], "profile boot must set tp-route-profile");

        // Tapping a Reel from Alice's profile opens locked to that Reel; trying to advance stays on that Reel.
        [ctx evaluateScript:@"history.pushState({}, '', '/alice/reel/PR1/');"];
        EXPECT([[[ctx evaluateScript:@"location.pathname"] toString] isEqualToString:@"/alice/reel/PR1/"], "profile reel must be allowed via SPA");
        EXPECT([[ctx evaluateScript:@"__docRoot.classList.contains('tp-dm-reel-lock')"] toBool], "profile reel must enable scroll lock");
        [ctx evaluateScript:@"history.pushState({}, '', '/reel/PR_NEXT/');"];
        EXPECT([[[ctx evaluateScript:@"location.pathname"] toString] isEqualToString:@"/alice/reel/PR1/"], "advancing from profile reel must be blocked");

        // Returning to Alice's profile allows viewing her pinned highlights (/stories/highlights/...).
        [ctx evaluateScript:@"history.pushState({}, '', '/alice/');"];
        [ctx evaluateScript:@"history.pushState({}, '', '/stories/highlights/179999/');"];
        EXPECT([[[ctx evaluateScript:@"location.pathname"] toString] isEqualToString:@"/stories/highlights/179999/"], "pinned highlight from profile must be allowed");
        EXPECT([[ctx evaluateScript:@"__docRoot.classList.contains('tp-route-story')"] toBool], "highlight viewer must set tp-route-story");

        // Returning to Alice's profile allows Alice's stories; auto-advancing into Bob's story returns to /alice/.
        [ctx evaluateScript:@"history.pushState({}, '', '/alice/');"];
        [ctx evaluateScript:@"history.pushState({}, '', '/stories/alice/111/');"];
        EXPECT([[[ctx evaluateScript:@"location.pathname"] toString] isEqualToString:@"/stories/alice/111/"], "profile owner story must be allowed");
        [ctx evaluateScript:@"history.pushState({}, '', '/stories/alice/222/');"];
        EXPECT([[[ctx evaluateScript:@"location.pathname"] toString] isEqualToString:@"/stories/alice/222/"], "next slide of same profile story must be allowed");
        [ctx evaluateScript:@"history.pushState({}, '', '/stories/bob/333/');"];
        EXPECT([ctx[@"__redirects"][@"length"] toInt32] == 1 &&
               [[[ctx evaluateScript:@"__redirects[0]"] toString] isEqualToString:@"https://www.instagram.com/alice/"],
               "auto-advancing to bob story must return to alice profile");
    }
}

static void testUsageStore(void) {
    // Fixed local time: 2026-12-13 23:55:00 local time so a 10-minute session crosses local midnight.
    struct tm t = {0};
    t.tm_year = 2026 - 1900;
    t.tm_mon = 11;
    t.tm_mday = 13;
    t.tm_hour = 23;
    t.tm_min = 55;
    t.tm_sec = 0;
    t.tm_isdst = -1;
    __block int64_t wallSec = (int64_t)mktime(&t);
    __block uint64_t upNsec = 1000ULL * 1000000000ULL;

    NSString *dbPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"tempo-test-%u.sqlite", arc4random()]];
    TPUsageStore *store = [[TPUsageStore alloc] initWithPath:dbPath
                                                 uptimeClock:^uint64_t { return upNsec; }
                                                   wallClock:^int64_t { return wallSec; }];
    EXPECT(store != nil, "failed creating TPUsageStore");

    [store beginSessionPaused:NO];
    // Periodic flush mid-session keeps sessionCount == 1.
    upNsec += 120ULL * 1000000000ULL;
    wallSec += 120;
    EXPECT([store flushActiveSegment], "mid-session flush must succeed");
    EXPECT([store todayTotalSeconds] == 120, "expected 120s after flush");
    EXPECT([store todaySessionCount] == 1, "periodic flush must keep session count at 1");

    // Advance 8 minutes across midnight (3m left on Dec 13, 5m on Dec 14 -> 00:05:00) WITHOUT flushing yet!
    upNsec += 480ULL * 1000000000ULL;
    wallSec += 480;
    NSArray<TPDayUsage *> *liveDays = [store recentDays:2];
    EXPECT(liveDays.count == 2, "expected 2 live days");
    if (liveDays.count == 2) {
        EXPECT(liveDays[0].totalSeconds == 300, "live Dec 13 total expected 300s, got %lld", (long long)liveDays[0].totalSeconds);
        EXPECT(liveDays[0].sessionCount == 1, "live Dec 13 sessionCount expected 1, got %ld", (long)liveDays[0].sessionCount);
        EXPECT(liveDays[1].totalSeconds == 300, "live Dec 14 total expected 300s, got %lld", (long long)liveDays[1].totalSeconds);
        EXPECT(liveDays[1].sessionCount == 0, "live Dec 14 continuation must not double-count session, got %ld", (long)liveDays[1].sessionCount);
    }

    // Now end session and confirm persisted totals match live totals identically.
    [store endSession];
    NSArray<TPDayUsage *> *persistedDays = [store recentDays:2];
    if (persistedDays.count == 2) {
        EXPECT(persistedDays[0].totalSeconds == 300, "persisted Dec 13 total expected 300s, got %lld", (long long)persistedDays[0].totalSeconds);
        EXPECT(persistedDays[0].sessionCount == 1, "persisted Dec 13 sessionCount expected 1, got %ld", (long)persistedDays[0].sessionCount);
        EXPECT(persistedDays[1].totalSeconds == 300, "persisted Dec 14 total expected 300s, got %lld", (long long)persistedDays[1].totalSeconds);
        EXPECT(persistedDays[1].sessionCount == 0, "persisted Dec 14 sessionCount expected 0, got %ld", (long)persistedDays[1].sessionCount);
    }

    // Fractional nanosecond retention: 10 x 0.9s flushes inside a session must accumulate to 9s, not 0s.
    [store beginSessionPaused:YES];
    for (int i = 0; i < 10; i++) {
        upNsec += 900000000ULL; // 0.9s
        wallSec += 1;
        [store flushActiveSegment];
    }
    [store endSession];
    EXPECT([store todayTotalSeconds] == 309, "fractional carry expected 309s, got %lld", (long long)[store todayTotalSeconds]);
    EXPECT([store todayPausedSeconds] == 9, "fractional paused expected 9s, got %lld", (long long)[store todayPausedSeconds]);

    // Simulated SQLite write failure: rollback must NOT lose pending time, and retry after recovery succeeds.
    sqlite3 *rawDB = NULL;
    EXPECT(sqlite3_open(dbPath.UTF8String, &rawDB) == SQLITE_OK, "raw sqlite open failed");
    sqlite3_exec(rawDB, "CREATE TRIGGER fail_insert BEFORE INSERT ON sessions BEGIN SELECT RAISE(ABORT, 'disk full'); END;", NULL, NULL, NULL);

    [store beginSessionPaused:NO];
    upNsec += 30ULL * 1000000000ULL;
    wallSec += 30;
    EXPECT(![store flushActiveSegment], "flush must return NO when SQLite insert fails");
    // Pending 30s must still be reflected live and NOT lost.
    EXPECT([store todayTotalSeconds] == 339, "pending 30s must survive failed flush, got %lld", (long long)[store todayTotalSeconds]);

    // Remove failure trigger and retry flush -> persists cleanly!
    sqlite3_exec(rawDB, "DROP TRIGGER fail_insert;", NULL, NULL, NULL);
    sqlite3_close(rawDB);
    EXPECT([store flushActiveSegment], "retry flush must succeed once DB writable");
    [store endSession];

    store = nil;
    TPUsageStore *reopened = [[TPUsageStore alloc] initWithPath:dbPath
                                                    uptimeClock:^uint64_t { return upNsec; }
                                                      wallClock:^int64_t { return wallSec; }];
    EXPECT([reopened todayTotalSeconds] == 339, "reopened DB must have 339s after retry, got %lld", (long long)[reopened todayTotalSeconds]);
    reopened = nil;
    [NSFileManager.defaultManager removeItemAtPath:dbPath error:nil];
    [NSFileManager.defaultManager removeItemAtPath:[dbPath stringByAppendingString:@"-wal"] error:nil];
    [NSFileManager.defaultManager removeItemAtPath:[dbPath stringByAppendingString:@"-shm"] error:nil];
}

static void testPauseController(void) {
    __block uint64_t nowNsec = 100ULL * 1000000000ULL;
    TPPauseController *pc = [[TPPauseController alloc] initWithContinuousClock:^uint64_t { return nowNsec; }];
    TPTestPauseDelegate *del = [[TPTestPauseDelegate alloc] init];
    pc.delegate = del;

    EXPECT(pc.state == TPPauseStateFocused && !pc.isPaused, "initial state must be Focused");

    [pc startCountdown];
    EXPECT(pc.state == TPPauseStateCountingDown && !pc.isPaused, "must enter CountingDown");
    EXPECT([pc remainingCountdownSeconds] == 15, "countdown must start at 15s");

    // Switching apps during countdown cancels it (anti-bypass).
    nowNsec += 7ULL * 1000000000ULL;
    [pc handleAppDidResignActive];
    EXPECT(pc.state == TPPauseStateFocused && !pc.isPaused, "resign active during countdown must cancel");

    // Full 15s countdown activates 5-minute pause.
    [pc startCountdown];
    nowNsec += 14ULL * 1000000000ULL;
    EXPECT(![pc advanceCountdown] && [pc remainingCountdownSeconds] == 1, "at 14s must still have 1s left");
    nowNsec += 1ULL * 1000000000ULL;
    EXPECT([pc advanceCountdown], "at 15s pause must activate");
    EXPECT(pc.isPaused && [pc remainingPauseSeconds] == 300, "pause must last 300s (5m)");
    EXPECT(del.lastState == TPPauseStatePaused, "delegate must observe Paused state");

    // 4m59s later -> still paused (1s left).
    nowNsec += 299ULL * 1000000000ULL;
    EXPECT(![pc checkPauseExpiration] && pc.isPaused && [pc remainingPauseSeconds] == 1, "must still be paused at 299s");

    // 1s later -> auto-expires back to Focused.
    nowNsec += 1ULL * 1000000000ULL;
    EXPECT([pc checkPauseExpiration] && !pc.isPaused && pc.state == TPPauseStateFocused, "pause must auto-expire at 300s");
    EXPECT(del.lastState == TPPauseStateFocused, "delegate must observe return to Focused");

    // Early manual resume works.
    [pc startCountdown];
    nowNsec += 15ULL * 1000000000ULL;
    [pc advanceCountdown];
    EXPECT(pc.isPaused, "must be paused again");
    [pc resumeFocusNow];
    EXPECT(!pc.isPaused && pc.state == TPPauseStateFocused, "manual resume must immediately restore focus");
}

int main(void) {
    @autoreleasepool {
        testNavigationPolicy();
        testWebKitContentRuleCompilation();
        testFilterScriptsBehavior();
        testUsageStore();
        testPauseController();
        if (gFailures > 0) {
            fprintf(stderr, "FAILED %d/%d checks\n", gFailures, gChecks);
            return 1;
        }
        printf("PASS %d/%d checks\n", gChecks, gChecks);
        return 0;
    }
}

// Entry points of the features, each of which runs on its own once started.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class NSPasteboard;

/// Records what is copied, for the launcher's Clipboard History.
void DKStartClipboardHistory(void);
/// cmd+space opens the launcher; cmd+shift+v opens the clipboard history on its own.
void DKStartLauncher(void);
/// cmd+shift+c opens Claude Code in the Clad folder; pressing r before releasing adds
/// --resume.
void DKStartClaudeShortcut(void);
/// What the shortcut does, in a new tab of Rex's current session or in a new session when
/// there is none. The arguments are appended to the claude command. NO when Rex refuses.
BOOL DKOpenClaude(NSString *arguments);
/// In Ghostty and Rex, cmd+q only quits when held and cmd+v pastes a copied image as ctrl+v;
/// in Ghostty, cmd+e also closes the focused terminal permanently without the undo stack.
void DKStartGhostty(void);
/// Closing the last window of a Dock app quits it.
void DKStartLastWindowRule(void);
/// When the focused window closes and nothing takes focus, the window used before it does.
void DKStartRefocus(void);
/// New screenshots in ~/Pictures are also put on the clipboard.
void DKStartScreenshotCopy(void);
/// Rectangle's shortcuts for moving and resizing windows.
void DKStartSnapping(void);
/// ctrl+option+cmd with the right shift sleeps the Mac, also while `pmset disablesleep` is on.
void DKStartSleepShortcut(void);
/// ctrl+option+cmd+b turns macOS's Low Power Mode on and off.
void DKStartLowPowerMode(void);
/// ctrl+option+cmd+t turns the keyboard light off and on; changing the power mode, whoever does it,
/// turns it off in Low and on in Automatic and High.
void DKStartKeyboardLight(void);
/// fn+l toggles playback of the soundboard clip without typing 'l'.
void DKStartSoundboard(void);
/// True when a keyDown matches the fn+l soundboard trigger (fn + L with no other modifiers).
BOOL DKSoundboardMatchesKey(int64_t keyCode, CGEventFlags flags);

/// Opens one launcher screen ("launcher", "quicklinks", "create", "history" or "actions"),
/// with a query after a colon typed into its search field ("launcher:c"), behind other
/// windows, without focus or shortcuts, for checking the look.
void DKInspectLauncher(NSString *show);
/// Prints the launcher's first `count` results for `query`, one per line: title, kind, match
/// score, frecency, remembered-query class and key, tab separated (`deskkit --rank <query>
/// [count]`).
int DKPrintRanking(NSString *query, NSUInteger count);

/// True when the pasteboard holds an image and no text, which is when Ghostty and Rex get
/// cmd+v as ctrl+v: Claude Code reads clipboard images on ctrl+v.
BOOL DKPasteboardHoldsOnlyImage(NSPasteboard *pasteboard);
/// The modifier that makes V paste what the pasteboard holds into the app with this bundle
/// identifier: control for an image without text into Ghostty or Rex, command everywhere else.
CGEventFlags DKPasteModifier(NSString *_Nullable bundleIdentifier, NSPasteboard *pasteboard);

/// Terminates user-owned processes in the subtree rooted at `rootPID` (deepest descendants
/// first, escalating SIGHUP -> SIGTERM -> SIGKILL). Returns YES when all targeted processes
/// have exited.
BOOL DKTerminateProcessTree(pid_t rootPID);

/// Target frame of a snapping action in Accessibility coordinates (origin at the top
/// left of the primary screen); CGRectNull for an unknown action.
CGRect DKSnapTarget(NSString *action, CGRect window, CGRect visible);

NS_ASSUME_NONNULL_END

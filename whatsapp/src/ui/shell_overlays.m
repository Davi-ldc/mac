// Lazy drawers, rail tab switching, modal overlays, emoji reaction popover, and settings menu for WAShell.
#import "ui/shell.h"

#import <QuartzCore/QuartzCore.h>

#import "ui/emoji_picker.h"

@implementation WAShell (Overlays)

#pragma mark - Navigation Rail

- (void)selectRailTab:(WARailTab)tab {
    if (self.inPairingMode) return;
    _activeRailTab = tab;
    if (_railView) {
        _railView.selectedTab = tab;
    }
    if (self.sidebarCollapsed) {
        [self toggleSidebar];
    }

    if (tab == WARailTabChats || tab == WARailTabArchived) {
        self.chatListView.archivedMode = (tab == WARailTabArchived);
        if (_railListView) {
            _railListView.hidden = YES;
        }
    } else {
        self.chatListView.archivedMode = NO;
        if (!_railListView && _rootView) {
            _railListView = [[WARailListView alloc] initWithFrame:NSZeroRect
                                                            store:self.store
                                                        navigator:self];
            if (_chatListView && _chatListView.superview == _rootView) {
                [_rootView addSubview:_railListView positioned:NSWindowAbove relativeTo:_chatListView];
            } else {
                [_rootView addSubview:_railListView];
            }
        }
        [_railListView showMode:(NSInteger)tab];
        _railListView.hidden = NO;
    }

    if (_rootView) {
        [self layoutPanesInBounds:_rootView.bounds];
    }
}

- (void)syncRailBadgesFromStore {
    if (!_railView) return;
    _railView.unreadChatCount = self.store.unreadChatCount;
    _railView.archivedUnreadCount = self.store.archivedUnreadChatCount;
    if (_activeRailTab == WARailTabArchived && !self.chatListView.archivedMode) {
        _activeRailTab = WARailTabChats;
        _railView.selectedTab = WARailTabChats;
    }
}

#pragma mark - In-Chat Search

- (void)toggleInChatSearch {
    if (self.inPairingMode || !_rootView) return;
    NSString *activeJID = self.store.activeChatJID;
    if (!activeJID.length) return;

    if (_inChatSearchBar && _inChatSearchBar.isOpen) {
        [_inChatSearchBar closeSearch];
        [self layoutPanesInBounds:_rootView.bounds];
        return;
    }

    if (!_inChatSearchBar) {
        __weak typeof(self) weakSelf = self;
        _inChatSearchBar = [[WAInChatSearchBar alloc] initWithFrame:NSZeroRect store:self.store];
        _inChatSearchBar.onSelectMessageID = ^(NSString *msgID) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !msgID.length) return;
            NSString *jid = s.store.activeChatJID;
            if (!jid.length) return;
            [s.store loadMessagesUntilMessageID:msgID inChat:jid];
            [s.timelineView reloadActiveChatTargetingMessageID:msgID];
        };
        _inChatSearchBar.onClose = ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s && s->_rootView) {
                [s layoutPanesInBounds:s->_rootView.bounds];
            }
        };
        if (self.headerView && self.headerView.superview == _rootView) {
            [_rootView addSubview:_inChatSearchBar positioned:NSWindowAbove relativeTo:self.headerView];
        } else {
            [_rootView addSubview:_inChatSearchBar];
        }
    }

    [_inChatSearchBar openForChatJID:activeJID];
    [self layoutPanesInBounds:_rootView.bounds];
}

#pragma mark - Contact / Group Inspector

- (void)toggleInspector {
    if (self.inPairingMode || !_rootView) return;
    _inspectorOpen = !_inspectorOpen;

    if (_inspectorOpen) {
        if (!_inspectorView) {
            __weak typeof(self) weakSelf = self;
            _inspectorView = [[WAInspectorView alloc] initWithFrame:NSZeroRect
                                                              store:self.store
                                                          navigator:self];
            _inspectorView.onClose = ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (!s || !s->_inspectorOpen) return;
                s->_inspectorOpen = NO;
                s->_inspectorView.hidden = YES;
                if (s->_rootView) {
                    [s layoutPanesInBounds:s->_rootView.bounds];
                }
            };
            if (self.composerView && self.composerView.superview == _rootView) {
                [_rootView addSubview:_inspectorView positioned:NSWindowAbove relativeTo:self.composerView];
            } else {
                [_rootView addSubview:_inspectorView];
            }
        }
        [self requestGroupInfoIfNeededForChat:self.store.activeChat];
        [_inspectorView updateWithChat:self.store.activeChat];
        _inspectorView.hidden = NO;
    } else if (_inspectorView) {
        _inspectorView.hidden = YES;
    }

    [self layoutPanesInBounds:_rootView.bounds];
}

- (void)syncInspectorFromStore {
    if (_inspectorOpen && _inspectorView) {
        [_inspectorView updateWithChat:self.store.activeChat];
    }
}

#pragma mark - Media Lightbox, Emoji Reaction Popover, New Chat & Forward Sheets

- (void)openMediaLightboxForMessage:(WAMessage *)message {
    if (!_rootView || !message) return;
    BOOL hasLocal = (message.media.localPath.length > 0 &&
                     [NSFileManager.defaultManager fileExistsAtPath:message.media.localPath]);
    if (!hasLocal && message.media.directPath.length > 0) {
        [self requestDownloadMediaForMessage:message];
        return;
    }
    if (!message.media.localPath.length) {
        [self requestDownloadMediaForMessage:message];
        return;
    }
    if (!_lightboxOverlay) {
        _lightboxOverlay = [[WAMediaLightboxOverlay alloc] initWithFrame:_rootView.bounds];
        [_rootView addSubview:_lightboxOverlay];
    }
    _lightboxOverlay.frame = _rootView.bounds;
    [_lightboxOverlay showMessage:message];
    if (_window) {
        [_window makeFirstResponder:_lightboxOverlay];
    }
}

- (void)openQuickReactionBarForMessage:(WAMessage *)message fromView:(NSView *)anchorView {
    if (!message || !anchorView || !anchorView.window) return;
    __weak typeof(self) weakSelf = self;
    __weak NSView *weakAnchor = anchorView;
    [[WAQuickReactionPopover sharedQuickBar] showRelativeToRect:anchorView.bounds
                                                         ofView:anchorView
                                                  preferredEdge:NSRectEdgeMinY
                                                       onSelect:^(NSString *emoji) {
        [weakSelf sendReaction:emoji toMessage:message];
    }
                                                         onMore:^{
        __strong typeof(weakSelf) s = weakSelf;
        NSView *anchor = weakAnchor;
        if (s && anchor && anchor.window) {
            [s openEmojiPickerForMessage:message fromView:anchor];
        }
    }];
}

- (void)openEmojiPickerForMessage:(WAMessage *)message fromView:(NSView *)anchorView {
    if (!message || !anchorView || !anchorView.window) return;
    __weak typeof(self) weakSelf = self;
    [[WAEmojiPickerPopover sharedPicker] showRelativeToRect:anchorView.bounds
                                                     ofView:anchorView
                                              preferredEdge:NSRectEdgeMinY
                                                   onSelect:^(NSString *emoji) {
        [weakSelf sendReaction:emoji toMessage:message];
    }];
}

- (void)openNewChatSheet {
    if (self.inPairingMode || !_rootView) return;
    if (_switcherOverlay.isOpen) [_switcherOverlay dismiss];
    if (_forwardOverlay.visible) [_forwardOverlay dismiss];
    if (_lightboxOverlay.visible) [_lightboxOverlay dismiss];

    if (!_newChatOverlay) {
        _newChatOverlay = [[WANewChatOverlay alloc] initWithFrame:_rootView.bounds];
        _newChatOverlay.navigator = self;
        [_rootView addSubview:_newChatOverlay];
    }
    if (self.store.contacts.count == 0 &&
        [self.protocolClient respondsToSelector:@selector(requestContactsListWithReqID:)]) {
        [self.protocolClient requestContactsListWithReqID:[self nextReqID]];
    }
    _newChatOverlay.frame = _rootView.bounds;
    [_newChatOverlay showWithStore:self.store];
}

- (void)openForwardSheetForMessage:(WAMessage *)message {
    if (self.inPairingMode || !_rootView || !message) return;
    if (_switcherOverlay.isOpen) [_switcherOverlay dismiss];
    if (_newChatOverlay.visible) [_newChatOverlay dismiss];
    if (_lightboxOverlay.visible) [_lightboxOverlay dismiss];

    if (!_forwardOverlay) {
        _forwardOverlay = [[WAForwardOverlay alloc] initWithFrame:_rootView.bounds];
        _forwardOverlay.navigator = self;
        [_rootView addSubview:_forwardOverlay];
    }
    _forwardOverlay.frame = _rootView.bounds;
    [_forwardOverlay showForMessage:message store:self.store];
}

- (void)openSettingsMenuFromView:(NSView *)anchorView {
    if (!anchorView) return;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Settings"];

    NSMenuItem *newChat = [menu addItemWithTitle:@"New Chat" action:@selector(shellMenuNewChat:) keyEquivalent:@""];
    newChat.target = self;

    NSMenuItem *starred = [menu addItemWithTitle:@"Starred Messages" action:@selector(shellMenuStarred:) keyEquivalent:@""];
    starred.target = self;

    NSMenuItem *archived = [menu addItemWithTitle:@"Archived Chats" action:@selector(shellMenuArchived:) keyEquivalent:@""];
    archived.target = self;

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *blur = [menu addItemWithTitle:@"Blur Conversation" action:@selector(shellMenuToggleBlur:) keyEquivalent:@""];
    blur.target = self;
    blur.state = self.privacyBlurEnabled ? NSControlStateValueOn : NSControlStateValueOff;

    NSMenuItem *reconnect = [menu addItemWithTitle:@"Reconnect" action:@selector(shellMenuReconnect:) keyEquivalent:@""];
    reconnect.target = self;

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *logout = [menu addItemWithTitle:@"Log Out" action:@selector(shellMenuLogout:) keyEquivalent:@""];
    logout.target = self;

    NSPoint pt = NSMakePoint(NSWidth(anchorView.bounds) + 4.0, 0.0);
    [menu popUpMenuPositioningItem:nil atLocation:pt inView:anchorView];
}

- (void)shellMenuNewChat:(id)sender { (void)sender; [self openNewChatSheet]; }
- (void)shellMenuStarred:(id)sender { (void)sender; [self selectRailTab:WARailTabStarred]; }
- (void)shellMenuArchived:(id)sender { (void)sender; [self selectRailTab:WARailTabArchived]; }
- (void)shellMenuToggleBlur:(id)sender { (void)sender; [self togglePrivacyBlur]; }
- (void)shellMenuReconnect:(id)sender { (void)sender; [self retryConnection]; }
- (void)shellMenuLogout:(id)sender { (void)sender; [self logoutAccount]; }

#pragma mark - Modal Routing & Teardown

- (BOOL)isAnyModalOverlayOpen {
    return _switcherOverlay.isOpen ||
           _newChatOverlay.visible ||
           _forwardOverlay.visible ||
           _lightboxOverlay.visible;
}

- (BOOL)handleModalOverlayKeyEvent:(NSEvent *)event {
    if (_lightboxOverlay.visible) {
        NSString *chars = event.charactersIgnoringModifiers ?: @"";
        unichar ch = chars.length ? [chars characterAtIndex:0] : 0;
        if (ch == 27 || event.keyCode == 53) {
            [_lightboxOverlay dismiss];
            return YES;
        }
        return YES;
    }
    if (_newChatOverlay.visible) {
        return [_newChatOverlay handleKeyEvent:event];
    }
    if (_forwardOverlay.visible) {
        return [_forwardOverlay handleKeyEvent:event];
    }
    if (_switcherOverlay.isOpen) {
        return [_switcherOverlay handleKeyEvent:event];
    }
    return NO;
}

- (void)dismissAllModalOverlays {
    if (_switcherOverlay.isOpen) [_switcherOverlay dismiss];
    if (_newChatOverlay.visible) [_newChatOverlay dismiss];
    if (_forwardOverlay.visible) [_forwardOverlay dismiss];
    if (_lightboxOverlay.visible) [_lightboxOverlay dismiss];
    if (_inChatSearchBar.isOpen) [_inChatSearchBar closeSearch];
    [[WAQuickReactionPopover sharedQuickBar] close];
    [[WAEmojiPickerPopover sharedPicker] close];
}

- (void)releaseOverlayResources {
    [_railListView releaseResources];
    [_inspectorView releaseResources];
    [_lightboxOverlay releaseResources];
    [_switcherOverlay releaseRowResources];
    [[WAQuickReactionPopover sharedQuickBar] close];
    [[WAEmojiPickerPopover sharedPicker] close];
}

- (void)teardownOverlaysAndDrawers {
    [[WAQuickReactionPopover sharedQuickBar] close];
    [[WAEmojiPickerPopover sharedPicker] close];

    if (_railListView) {
        [self.store removeObserver:_railListView];
        _railListView.navigator = nil;
        [_railListView releaseResources];
        [_railListView removeFromSuperview];
        _railListView = nil;
    }
    if (_railView) {
        _railView.navigator = nil;
        _railView.onSelectTab = nil;
        _railView.onSettingsClick = nil;
        [_railView removeFromSuperview];
        _railView = nil;
    }
    if (_inChatSearchBar) {
        _inChatSearchBar.onSelectMessageID = nil;
        _inChatSearchBar.onClose = nil;
        [_inChatSearchBar closeSearch];
        [_inChatSearchBar removeFromSuperview];
        _inChatSearchBar = nil;
    }
    if (_inspectorView) {
        _inspectorView.navigator = nil;
        _inspectorView.onClose = nil;
        [_inspectorView releaseResources];
        [_inspectorView removeFromSuperview];
        _inspectorView = nil;
    }
    if (_lightboxOverlay) {
        _lightboxOverlay.onDismiss = nil;
        [_lightboxOverlay dismiss];
        [_lightboxOverlay removeFromSuperview];
        _lightboxOverlay = nil;
    }
    if (_newChatOverlay) {
        _newChatOverlay.navigator = nil;
        _newChatOverlay.onDismiss = nil;
        [_newChatOverlay dismiss];
        [_newChatOverlay removeFromSuperview];
        _newChatOverlay = nil;
    }
    if (_forwardOverlay) {
        _forwardOverlay.navigator = nil;
        _forwardOverlay.onDismiss = nil;
        [_forwardOverlay dismiss];
        [_forwardOverlay removeFromSuperview];
        _forwardOverlay = nil;
    }
    _inspectorOpen = NO;
    _activeRailTab = WARailTabChats;
}

@end

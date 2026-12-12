import unittest
from pathlib import Path


SRC = Path(__file__).resolve().parents[1] / 'src'
APP = (SRC / 'LBApp.m').read_text()
DASHBOARD = (SRC / 'LBDashboard.m').read_text()


class WorkspaceGateTests(unittest.TestCase):
    def test_locked_tabs_do_not_create_or_prewarm_workspace_views(self):
        lock = APP.split('@implementation LBLockedTabViewController', 1)[1].split('@end', 1)[0]
        self.assertIn('self.view.backgroundColor = LBTheme.paper;', lock)
        self.assertIn('self.navigationItem.rightBarButtonItem = LBAccountBarButton(self);', lock)
        self.assertIn('LBNotice(@"lock"', lock)
        self.assertEqual(lock.count('addSubview:'), 1)
        self.assertIn('打开个人账户', lock)
        rebuild = APP.split('- (void)rebuildTabsForSession {', 1)[1].split('- (void)scene:', 1)[0]
        factory = APP.split('- (UIViewController *)rootForTab:', 1)[1].split('- (UINavigationController *)stackForTab:', 1)[0]
        self.assertIn('_showingWorkspace && _workspaceIdentityEra == LBAuthSession.shared.identityEra && LBWorkspaceUnlocked()', factory)
        unlocked = factory.split('LBWorkspaceUnlocked()) {', 1)[1].split('return [self lockedRootForTabID:', 1)[0]
        for kind in ('LBInboxViewController', 'LBDashboardViewController', 'LBPostsViewController',
                     'LBMemosTimelineController', 'LBSiteConfigViewController'):
            self.assertIn(kind, unlocked)
        self.assertLess(rebuild.index('if (!unlocked) {'), rebuild.index('[self startChatIfActive]'))
        self.assertNotIn('prewarmReader', APP)
        self.assertNotIn('prewarmMemoEngine', APP)
        self.assertIn('[LBPostReaderViewController prewarmReader]', (SRC / 'LBContent.m').read_text())
        self.assertIn('[LBMemoContentView prewarmMemoEngine]', (SRC / 'LBMemosTimeline.m').read_text())
        self.assertIn('auth.signedIn && !auth.reauthenticationRequired', APP)

    def test_account_stays_accessible_as_private_stacks_are_replaced(self):
        self.assertIn('rightBarButtonItem = LBAccountBarButton(self);', DASHBOARD)
        self.assertNotIn('themeMenu', DASHBOARD)
        self.assertNotIn('openSite', DASHBOARD)
        theme = (SRC / 'LBTheme.m').read_text()
        self.assertIn('!auth.signedIn || auth.reauthenticationRequired) return UIUserInterfaceStyleUnspecified', theme)
        self.assertIn('LBPresentSettingsFromBarButton(source, weakItem)', APP)
        settings = (SRC / 'LBSettings.m').read_text()
        shell = settings.split('void LBPresentSettingsFromBarButton(', 1)[1].split('static BOOL LBSettingsOwnerActive', 1)[0]
        self.assertIn('UIModalPresentationPageSheet', shell)
        self.assertIn('prefersGrabberVisible = YES', shell)
        self.assertNotIn('zoomWithOptions:', shell)
        self.assertIn('![modalRoot isKindOfClass:LBSettingsViewController.class]', APP)
        self.assertIn('[presented dismissViewControllerAnimated:NO completion:nil]', APP)
        self.assertIn('[navigation setViewControllers:@[ root ] animated:NO]', APP)
        self.assertIn('name:LBAuthSessionDidChangeNotification', APP)
        route = APP.split('- (void)openSession:', 1)[1].split('- (void)ownerSessionDidChange:', 1)[0]
        for check in ['!LBWorkspaceUnlocked()', '_workspaceIdentityEra != LBAuthSession.shared.identityEra', '!LBAPI.shared.configured']:
            self.assertLess(route.index(check), route.index('_tabs.selectedTab = _inboxTab'))
        self.assertIn('isKindOfClass:LBInboxViewController.class', route)

    def test_config_can_return_to_previous_tab_with_or_without_a_session(self):
        self.assertIn('[self rememberTabBeforeConfig:previousTab newTab:selectedTab]', APP)
        self.assertIn('_tabBeforeConfig ?: @"dashboard"', APP)
        self.assertIn('config.returnToPreviousTab = ^{ [tabs returnFromConfig]; };', APP)
        self.assertIn('locked.returnToPreviousTab = ^{ [tabs returnFromConfig]; };', APP)
        self.assertIn('UISwipeGestureRecognizerDirectionLeft', APP)

    def test_chat_and_config_subpages_handle_left_swipe(self):
        chat = (SRC / 'LBChat.m').read_text()
        config = (SRC / 'LBConfig.m').read_text()
        self.assertIn('_returnSwipe.direction = UISwipeGestureRecognizerDirectionLeft', chat)
        self.assertIn('[self.navigationController popViewControllerAnimated:LBShouldAnimate(YES)]', chat)
        self.assertIn('LBInstallLeftSwipeBack(self,', config)
        self.assertIn('n.returnAction = ^{ [weakEditor requestReturn]; }', config)
        self.assertIn('放弃本项修改？', config)

    def test_archive_navigation_keeps_row_swipes_and_registers_item_details(self):
        inbox = (SRC / 'LBInbox.m').read_text()
        terminal_archive = (SRC / 'LBArchive.m').read_text()
        memos = (SRC / 'LBMemosTimeline.m').read_text()
        for source in (inbox, memos):
            self.assertIn('LBEnableLeftSwipeForPush(archive, self, YES)', source)
        self.assertIn('LBEnableLeftSwipeForPush(chat, self, NO)', terminal_archive)
        self.assertIn('LBEnableLeftSwipeForPush(detail, self, NO)', memos)
        nav = (SRC / 'LBNavigationController.m').read_text()
        self.assertIn('target.preservesRowActions && [view isKindOfClass:UITableViewCell.class]', nav)


if __name__ == '__main__':
    unittest.main()

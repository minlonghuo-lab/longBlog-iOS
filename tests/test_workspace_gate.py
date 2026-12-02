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
        self.assertNotIn('addSubview:', lock)
        rebuild = APP.split('- (void)rebuildTabsForSession {', 1)[1].split('- (void)scene:', 1)[0]
        unlocked = rebuild.split('if (unlocked) {', 1)[1].split('if (replaceRoots)', 1)[0]
        for kind in ('LBInboxViewController', 'LBDashboardViewController', 'LBPostsViewController',
                     'LBMemosTimelineController', 'LBSiteConfigViewController'):
            self.assertIn(kind, unlocked)
        self.assertLess(rebuild.index('if (!unlocked) {'), rebuild.index('prewarmReader'))
        self.assertIn('auth.signedIn && !auth.reauthenticationRequired', APP)

    def test_account_stays_accessible_as_private_stacks_are_replaced(self):
        self.assertIn('rightBarButtonItems = @[ LBAccountBarButton(self)', DASHBOARD)
        self.assertIn('LBPresentSettings(source.tabBarController ?: source)', APP)
        self.assertIn('![modalRoot isKindOfClass:LBSettingsViewController.class]', APP)
        self.assertIn('[presented dismissViewControllerAnimated:NO completion:nil]', APP)
        self.assertIn('[navigation setViewControllers:@[ root ] animated:NO]', APP)
        self.assertIn('name:LBAuthSessionDidChangeNotification', APP)
        self.assertIn('!owner || !LBWorkspaceUnlocked() || !owner->_inbox', APP)

    def test_config_can_return_to_previous_tab_with_or_without_a_session(self):
        self.assertIn('[self rememberTabBeforeConfig:previousTab newTab:selectedTab]', APP)
        self.assertIn('_tabBeforeConfig ?: @"dashboard"', APP)
        self.assertIn('config.returnToPreviousTab = ^{ [tabs returnFromConfig]; };', APP)
        self.assertIn('locked.returnToPreviousTab = ^{ [tabs returnFromConfig]; };', APP)
        self.assertIn('UISwipeGestureRecognizerDirectionLeft', APP)


if __name__ == '__main__':
    unittest.main()

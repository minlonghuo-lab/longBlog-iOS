"""Contracts for 2.15.4 optimization batch:
- Native iOS 26 card-to-detail fluid zoom transitions (posts + memos)
- Swipeable multi-image gallery preview for memos (timeline + detail)
- Silent background memo publish with file-level resumable outbox & navigation header progress
- Lazy Mermaid JS loading + warm standby WKWebView + precompiled LBMemoPlain regex cache
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / 'src'


def read(name):
    return (SRC / name).read_text()


class OptV3Contracts(unittest.TestCase):
    def test_card_fluid_zoom_transitions(self):
        self.assertIn('zoomSourceView', read('LB.h'))
        self.assertIn('- (UIView *)zoomSourceView', read('LBCard.m'))
        transition = read('LBCardZoom.m')
        self.assertIn('shell.clipsToBounds = YES', transition)
        for layer in ('glass', 'pageStage', 'summaryShot'):
            self.assertIn(f'[shell addSubview:{layer}];', transition)
        self.assertIn('shell.frame = end', transition)
        self.assertIn('[carrier removeFromSuperview];', transition)
        for name in ('LBContent.m', 'LBMemosTimeline.m'):
            code = read(name)
            self.assertIn('LBInstallCardZoom(', code)
            self.assertIn('return cell;', code)
            self.assertIn('UIAccessibilityIsReduceMotionEnabled()', read('LBNavigationController.m'))

    def test_memo_swipeable_image_gallery_and_even_grid(self):
        reader_h = read('LBPostReader.h')
        reader_m = read('LBPostReader.m')
        timeline = read('LBMemosTimeline.m')
        detail = read('LBMemosDetail.m')
        self.assertIn('@interface LBImageGalleryController : UIPageViewController', reader_h)
        self.assertIn('@implementation LBImageGalleryController', reader_m)
        self.assertIn('UIPageViewControllerTransitionStyleScroll', reader_m)
        self.assertIn('LBImageGalleryController', timeline)
        self.assertIn('LBImageGalleryController', detail)
        self.assertIn('images.count == 8', timeline)

    def test_silent_background_outbox_resumable_and_header_progress(self):
        outbox_h = read('LBMemosOutbox.h')
        outbox_m = read('LBMemosOutbox.m')
        editor = read('LBMemosEditor.m')
        timeline = read('LBMemosTimeline.m')
        app = read('LBApp.m')
        self.assertIn('@interface LBMemoOutboxManager : NSObject', outbox_h)
        self.assertIn('nw_path_monitor_create()', outbox_m)
        self.assertIn('beginBackgroundTaskWithName:', outbox_m)
        self.assertIn('NSDataWritingAtomic', outbox_m)
        self.assertIn('pendingAtt.resourceID = rid', outbox_m)
        self.assertIn('LBMemoOutboxManager.shared enqueueContent:', editor)
        self.assertIn('LBTransferProgressView *_navProgress', timeline)
        self.assertIn('initWithArrangedSubviews:@[ _navTitleLabel, _navSubtitleStack, _navProgress ]', timeline)
        self.assertIn('[_navProgress setCompleted:percentage total:100]', timeline)
        self.assertNotIn('LBRingProgressView', timeline)
        self.assertIn('LBMemoOutboxProgressNotification', timeline)
        self.assertIn('LBMemoOutboxManager.shared resumePendingIfNeeded', app)

    def test_instant_local_article_open_and_smooth_scroll(self):
        reader = read('LBPostReader.m')
        memo_content = read('LBMemoContentView.m')
        views = read('LBMemosViews.m')
        app = read('LBApp.m')
        card = read('LBCard.m')
        self.assertIn('LBPostNeedsMermaid', reader)
        self.assertIn('LBReaderWarmStandby', reader)
        self.assertIn('LBReaderMermaidScript', reader)
        self.assertIn('_bodyLoaded', reader)
        self.assertIn('LBAuroraView *aurora', reader)
        self.assertIn('BOOL needsMermaid =', memo_content)
        self.assertIn('LBMemoImagePixelSize', memo_content)
        self.assertIn('LBMemoDetailImageCache', memo_content)
        self.assertIn('static NSArray<NSRegularExpression *> *regexes;', views)
        self.assertIn('setTabBarHidden:hideTabBar', app)
        self.assertIn('- (UIView *)zoomSourceView { return _zoomHost; }', card)
        self.assertNotIn('8192', card)

    def test_wenkai_light_theme_and_instant_article_prerender(self):
        theme = read('LBTheme.m')
        app = read('LBApp.m')
        reader_h = read('LBPostReader.h')
        reader_m = read('LBPostReader.m')
        content = read('LBContent.m')
        proj = (ROOT / 'project.yaml').read_text()
        adapter_css = (ROOT / 'resources/Reader/article-adapter.css').read_text()
        memo_html = (ROOT / 'resources/Reader/memo-detail.html').read_text()
        memo_css = (ROOT / 'resources/Reader/memo-detail.css').read_text()
        # 1. Global LXGW WenKai fonts registered and bundled
        self.assertIn('LXGWWenKaiLite-Regular.ttf', proj)
        self.assertIn('LXGWWenKaiLite-Medium.ttf', proj)
        self.assertIn('CoreText', proj)
        self.assertIn('CTFontManagerRegisterFontsForURL', theme)
        self.assertIn('LXGWWenKaiLite-Regular', theme)
        self.assertIn('[LBTheme registerAppFonts]', app)
        self.assertIn('LXGW WenKai Screen', adapter_css)
        self.assertIn('vendor/site-fonts.css', memo_html)
        self.assertIn('LXGW WenKai Screen', memo_css)
        # 2. Switchable light/dark/system theme (not permanently locked to Light)
        self.assertNotIn('UIUserInterfaceStyle: Light', proj)
        self.assertIn('LBAppearanceDidChange', theme)
        self.assertIn('setAppearanceMode:', theme)
        self.assertIn('applyAppearanceToWindow:', app)
        self.assertNotIn('themeMenu', read('LBDashboard.m'))
        self.assertIn('UISegmentedControl', read('LBSettings.m'))
        self.assertIn("html.lb-article-reader[data-theme='dark']{color-scheme:dark}", adapter_css)
        self.assertIn('prefers-color-scheme:dark', memo_css)
        # 3. Unified aurora + frosted glass palette in article reader (light + dark)
        self.assertIn('aurora.alpha = 1.0;', reader_m)
        self.assertIn('0.52 : 0.42', reader_m)
        # 4. Zero-placeholder instant article open + 120Hz scroll/transition smoothness
        self.assertIn('prewarmArticles:', reader_h)
        self.assertIn('prewarmBodyOnly:', reader_h)
        self.assertIn('prewarmPost:', reader_h)
        self.assertIn('invalidatePrewarmedCache', reader_h)
        self.assertIn('LBArticleBodyCache', reader_m)
        self.assertIn('LBReaderPreRenderedPool', reader_m)
        self.assertIn('LBClaimPreRenderedEntry', reader_m)
        self.assertIn('shouldHighlightRowAtIndexPath:', content)
        self.assertIn('prefetchRowsAtIndexPaths:', content)
        self.assertIn('estimatedHeightForRowAtIndexPath:', content)
        self.assertIn('[LBPostReaderViewController prewarmPost:', content)
        self.assertIn('[LBPostReaderViewController prewarmArticles:', content)
        timeline = read('LBMemosTimeline.m')
        self.assertIn('prefetchRowsAtIndexPaths:', timeline)
        self.assertIn('estimatedHeightForRowAtIndexPath:', timeline)
        self.assertIn('prewarmMemoImages:', timeline)
        # 5. Both article detail and memo detail hide bottom tab bar smoothly, never minimize to circle
        self.assertIn('[vc isKindOfClass:LBMemosDetailController.class]', app)
        self.assertNotIn('UITabBarMinimizeBehaviorOnScrollDown', app)
        # 6. 2.15.8 fixes: AppIcon60x60 + AppIcon catalog, vertical scroll-up never exits detail,
        # rapid push/pop transition guard + reader/memo WebView recycling
        self.assertIn('AppIcon60x60', proj)
        self.assertIn('CFBundleIconName: AppIcon', proj)
        for code in (content, timeline):
            self.assertIn('canNavigateToDetail', code)
        navigation = read('LBNavigationController.m')
        self.assertIn('dx > dy * 1.35', navigation)
        self.assertIn('updateInteractiveTransition:progress', navigation)
        self.assertIn('canRecycle', reader_m)
        self.assertIn('prewarmMemoEngine', read('LBMemoContentView.h'))
        self.assertIn('LBMemoSharedWarmWeb', read('LBMemoContentView.m'))


if __name__ == '__main__':
    unittest.main(verbosity=2)

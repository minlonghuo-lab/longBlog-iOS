"""Compile the real reader policy on the host and check UIKit handoff contracts."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'src/LBPostReader.m').read_text()


def between(start, end):
    begin = SOURCE.index(start)
    return SOURCE[begin:SOURCE.index(end, begin)]


class ReaderResourceTests(unittest.TestCase):
    def test_preparation_policy(self):
        function = between('static BOOL LBReaderAllowsSpeculation(', 'BOOL LBReaderMayPrewarm(void) {')
        program = '''
#include <assert.h>
typedef int BOOL, UIApplicationState, NSProcessInfoThermalState;
typedef double NSTimeInterval;
enum { UIApplicationStateActive = 0, NSProcessInfoThermalStateSerious = 2 };
static NSTimeInterval LBReaderResumeAfter;
''' + function + '''
int main(void) {
    assert(LBReaderAllowsSpeculation(0, 0, 0, 1));
    assert(LBReaderAllowsSpeculation(0, 0, 1, 1));
    assert(!LBReaderAllowsSpeculation(0, 0, 2, 1));
    assert(!LBReaderAllowsSpeculation(0, 0, 3, 1));
    assert(!LBReaderAllowsSpeculation(0, 1, 0, 1));
    assert(!LBReaderAllowsSpeculation(1, 0, 0, 1));
    assert(!LBReaderAllowsSpeculation(2, 0, 0, 1));
    LBReaderResumeAfter = 130;
    assert(!LBReaderAllowsSpeculation(0, 0, 0, 129.999));
    assert(LBReaderAllowsSpeculation(0, 0, 0, 130));
    assert(!LBReaderAllowsSpeculation(0, 1, 0, 130));
}
'''
        with tempfile.TemporaryDirectory() as work:
            executable = Path(work) / 'policy'
            subprocess.run(['cc', '-Wall', '-Werror', '-x', 'c', '-', '-o', executable],
                           input=program, text=True, check=True)
            subprocess.run([executable], check=True)

    def test_eviction_does_not_recreate_idle_webviews(self):
        policy = between('BOOL LBReaderMayPrewarm(void) {', 'static void LBReplenishWarmStandby(void) {')
        for required in ('UIApplicationDidEnterBackgroundNotification',
                         'UIApplicationDidReceiveMemoryWarningNotification',
                         'NSProcessInfoPowerStateDidChangeNotification',
                         'NSProcessInfoThermalStateDidChangeNotification',
                         'LBReaderResumeAfter = NSProcessInfo.processInfo.systemUptime + 30',
                         'LBDropSpeculativeReaderState()', 'LBReleaseWarmStandby()',
                         '[LBReaderDiagramCache() removeAllObjects]'):
            self.assertIn(required, policy)
        self.assertNotIn('LBReplenishWarmStandby()', policy)
        self.assertNotIn('LBSecondaryWarmStandby', SOURCE)
        prepare = between('static void LBReplenishWarmStandby(void) {', 'static void LBScheduleWarmStandbyReplenish')
        self.assertLess(prepare.index('generation != LBReaderPrewarmGeneration'),
                        prepare.index('[[WKWebView alloc]'))
        delayed = between('static void LBScheduleWarmStandbyReplenish', 'static void LBPreRenderArticleIntoPool')
        self.assertIn('if (generation == LBReaderPrewarmGeneration)', delayed)
        self.assertIn('BOOL canRecycle = NSThread.isMainThread && LBReaderMayPrewarm()', SOURCE)

    def test_cancel_skips_foreground_and_promoted_reads(self):
        cancel = between('static void LBCancelSpeculativeBodyJobs(void) {', 'static void LBRequestLocalBody(')
        self.assertLess(cancel.index('if (job.readers.count) continue'), cancel.index('[job.operation cancel]'))
        self.assertIn('[LBReaderBodyJobs removeObjectForKey:key]', cancel)
        request = between('static void LBRequestLocalBody(', 'NSString *const LBArticleNavigationActionsIdentifier')
        self.assertIn('!reader && priority == NSOperationQueuePriorityLow && jobs.count >= 20', request)
        self.assertIn('if (!finished || jobs[key] != finished) return;', request)
        self.assertIn('in finished.readers) done(current)', request)
        self.assertNotIn('LBReaderMayPrewarm', between('- (void)requestLocalBody {', '- (void)viewDidLoad'))

    def test_image_decode_is_bounded_and_cancellable(self):
        preview = between('static dispatch_queue_t LBReaderImageQueue', '#pragma mark - Swipeable')
        self.assertIn('DISPATCH_QUEUE_SERIAL', preview)
        self.assertLess(preview.index('if (!ticket) return;'), preview.index('CGImageSourceCreateWithURL'))
        self.assertIn('generation != owner->_imageGeneration || !ticket', preview)
        self.assertIn('kCGImageSourceShouldCache:@NO', preview)
        self.assertEqual(preview.count('CGImageSourceCreateThumbnailAtIndex'), 1)
        self.assertIn('_decodeTicket = nil', between('- (void)stopImageLoad', '- (void)close {'))

    def test_memo_uses_shared_policy_and_discards_stale_warmup(self):
        content = (Path(__file__).resolve().parents[1] / 'src/LBMemoContentView.m').read_text()
        prepare = content.split('static void LBMemoReplenishWarmWeb(void) {', 1)[1].split('static void LBMemoScheduleWarmReplenish(void) {', 1)[0]
        self.assertLess(prepare.index('LBMemoWarmPreparing = YES'), prepare.index('dispatch_async(dispatch_get_global_queue'))
        self.assertLess(prepare.index('epoch != LBMemoWarmEpoch'), prepare.index('[[WKWebView alloc]'))
        self.assertGreaterEqual(prepare.count('!LBReaderMayPrewarm()'), 2)
        purge = content.split('+ (void)prewarmMemoEngine {', 1)[1].split('+ (void)prewarmMemoImages:', 1)[0]
        for guard in ['UIApplicationDidReceiveMemoryWarningNotification', 'UIApplicationDidEnterBackgroundNotification',
                      'LBMemoWarmEpoch++', '[LBMemoDetailImageCache() removeAllObjects]', 'LBMemoSharedWarmWeb = nil']:
            self.assertIn(guard, purge)
        self.assertNotIn('[_web stopLoading]', purge)

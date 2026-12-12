"""Execute the production interval policy and check UIKit lifecycle wiring."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SRC = Path(__file__).resolve().parents[1] / "src"
CHAT = (SRC / "LBChat.m").read_text()
SYNC = (SRC / "LBSync.m").read_text()


class PollingTests(unittest.TestCase):
    def test_idle_error_recovery_and_power_limits(self):
        compiler = shutil.which("cc") or shutil.which("clang")
        if not compiler:
            self.skipTest("Host C compiler unavailable")
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / "polling"
            subprocess.run([compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", "-I", SRC,
                            "-x", "c", "-", "-o", exe], check=True, text=True, input=r"""
#include "LBPolling.h"
#include <assert.h>
int main(void) {
    LBPollState state = {0};
    for (int i = 0; i < 6; i++) {
        assert(LBPollDelay(state, 5, false) == 5);
        assert(LBPollDelay(state, 12, true) == 24);
        LBRecordPoll(&state, false, true);
    }
    assert(LBPollDelay(state, 5, false) == 10);
    assert(LBPollDelay(state, 12, false) == 24);
    LBRecordPoll(&state, false, false);
    assert(LBPollDelay(state, 5, false) == 5);
    assert(LBPollDelay(state, 12, false) == 12);
    for (int i = 0; i < 10000; i++) {
        LBRecordPoll(&state, true, true);
        assert(LBPollDelay(state, 5, true) == (i == 0 ? 10 : i == 1 ? 20 : 40));
        assert(LBPollDelay(state, 12, false) == (i == 0 ? 24 : i == 1 ? 48 : 60));
    }
    LBRecordPoll(&state, false, true);
    assert(LBPollDelay(state, 5, false) == 5);
    assert(LBPollDelay(state, 5, true) == 10);
    return 0;
}
""")
            subprocess.run([exe], check=True)

    def test_foreground_only_timers(self):
        for source in (CHAT, SYNC):
            schedule = source.split("- (void)scheduleNextPoll {")[1].split("\n}")[0]
            for contract in ("lowPowerModeEnabled", "__weak typeof(self)", "repeats:NO",
                             "tolerance", "UIApplicationStateActive", "LBAPI.shared.configured"):
                self.assertIn(contract, schedule)
        self.assertIn("if (!_visible || _loading || _removed || _session.archived", CHAT)
        self.assertIn("name:UIApplicationWillResignActiveNotification", CHAT)
        self.assertIn("name:UIApplicationDidBecomeActiveNotification", CHAT)
        pause = CHAT.split("- (void)chatWillResign:")[1].split("\n}")[0]
        for required in ("_visible = NO", "activeSession = nil", "[_poll invalidate]", "_resumePending = YES"):
            self.assertIn(required, pause)
        resume = CHAT.split("- (void)chatDidActivate:")[1].split("\n}")[0]
        self.assertLess(resume.index("_connectionRevision !="), resume.index("markRead:"))
        self.assertIn("[self load:!_didReadCache]", resume)

    def test_sign_out_and_background_callbacks_cannot_rearm_polling(self):
        reset = SYNC.split("- (void)resetBaseline {")[1].split("\n}")[0]
        self.assertIn("[self stopForegroundPolling]", reset)
        response = SYNC.split("[LBAPI.shared fetchSessions:")[1].split("\n}")[0]
        self.assertLess(response.index("generation != self->_generation"), response.index("LBRecordPoll"))
        self.assertLess(response.index("if (self->_foregroundPolling)"), response.index("scheduleNextPoll"))
        self.assertIn("!NSProcessInfo.processInfo.lowPowerModeEnabled) [cache warmSessions:list]", response)
        self.assertIn("if (previous != m.count) [self save:m key:key]", response)

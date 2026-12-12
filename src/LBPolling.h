#pragma once
#include <stdbool.h>

// Only foreground GET requests use this policy. The OS controls background
// refresh. A successful nonempty response immediately restores normal cadence.
typedef struct {
  unsigned quiet;
  unsigned failures;
} LBPollState;

static inline void LBRecordPoll(LBPollState *state, bool failed, bool idle) {
  if (!failed) state->failures = 0;
  else if (state->failures < 3) state->failures++;
  if (failed || !idle) state->quiet = 0;
  else if (state->quiet < 6) state->quiet++;
}

static inline double LBPollDelay(LBPollState state, double base, bool lowPower) {
  unsigned factor = state.failures ? 1u << state.failures : (lowPower || state.quiet >= 6 ? 2u : 1u);
  double seconds = base * factor;
  return seconds < 60 ? seconds : 60;
}

#pragma once
#import <UIKit/UIKit.h>

// Optional effects and speculative work yield to interaction, power and heat.
// Never use this to gate a user request, draft write or recovery transaction.
static inline BOOL LBAllowsExtraWork(void) {
  NSProcessInfo *process = NSProcessInfo.processInfo;
  return !process.lowPowerModeEnabled && process.thermalState < NSProcessInfoThermalStateSerious;
}

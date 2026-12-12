#import <Foundation/Foundation.h>
#import <os/signpost.h>

// Static event names only. No text, identifiers, URLs or account metadata.
static inline os_log_t LBPerformanceLog(void) {
  static os_log_t log;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ log = os_log_create("longBlog", OS_LOG_CATEGORY_POINTS_OF_INTEREST); });
  return log;
}
#define LBMeasureBegin(name) \
  os_log_t lbLog = LBPerformanceLog(); \
  os_signpost_id_t lbInterval = os_signpost_id_generate(lbLog); \
  os_signpost_interval_begin(lbLog, lbInterval, name)
#define LBMeasureEnd(name) os_signpost_interval_end(lbLog, lbInterval, name)

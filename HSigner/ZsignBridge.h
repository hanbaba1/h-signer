#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^HZLogBlock)(NSString *line);

/// Runs the embedded zsign engine with CLI-style arguments.
/// args[0] should be @"zsign". Returns the engine exit code (0 = success).
/// Log output (stdout + stderr) is delivered line by line on a background queue.
int HZSignRun(NSArray<NSString *> *args, HZLogBlock _Nullable logBlock);

NS_ASSUME_NONNULL_END

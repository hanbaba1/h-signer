#import "ZsignBridge.h"
#include <unistd.h>
#include <getopt.h>
#include <string.h>
#include <stdlib.h>

extern "C" int zsign_main(int argc, char *argv[]);

int HZSignRun(NSArray<NSString *> *args, HZLogBlock logBlock) {
    int argc = (int)args.count;
    char **argv = (char **)calloc(argc + 1, sizeof(char *));
    for (int i = 0; i < argc; i++) {
        argv[i] = strdup(args[i].UTF8String);
    }

    // Capture stdout/stderr so the UI can show the signing log.
    int pipeFds[2];
    int savedOut = -1, savedErr = -1;
    BOOL capturing = (logBlock != nil && pipe(pipeFds) == 0);
    dispatch_semaphore_t readerDone = dispatch_semaphore_create(0);
    if (capturing) {
        fflush(stdout);
        fflush(stderr);
        savedOut = dup(STDOUT_FILENO);
        savedErr = dup(STDERR_FILENO);
        dup2(pipeFds[1], STDOUT_FILENO);
        dup2(pipeFds[1], STDERR_FILENO);
        close(pipeFds[1]);
        int readFd = pipeFds[0];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSMutableData *buffer = [NSMutableData data];
            char chunk[4096];
            ssize_t n;
            while ((n = read(readFd, chunk, sizeof(chunk))) > 0) {
                [buffer appendBytes:chunk length:(NSUInteger)n];
                // Emit complete lines.
                while (YES) {
                    NSRange nl = [buffer rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]
                                              options:0
                                                range:NSMakeRange(0, buffer.length)];
                    if (nl.location == NSNotFound) break;
                    NSData *lineData = [buffer subdataWithRange:NSMakeRange(0, nl.location)];
                    [buffer replaceBytesInRange:NSMakeRange(0, nl.location + 1)
                                      withBytes:NULL length:0];
                    NSString *line = [[NSString alloc] initWithData:lineData
                                                           encoding:NSUTF8StringEncoding];
                    if (line.length > 0) logBlock(line);
                }
            }
            if (buffer.length > 0) {
                NSString *line = [[NSString alloc] initWithData:buffer
                                                       encoding:NSUTF8StringEncoding];
                if (line.length > 0) logBlock(line);
            }
            close(readFd);
            dispatch_semaphore_signal(readerDone);
        });
    }

    // Reset getopt state so the engine can run more than once per process.
    optind = 1;
    optreset = 1;

    int rc = zsign_main(argc, argv);

    fflush(stdout);
    fflush(stderr);
    if (capturing) {
        dup2(savedOut, STDOUT_FILENO);
        dup2(savedErr, STDERR_FILENO);
        close(savedOut);
        close(savedErr);
        // Closing our copies of the pipe write end happens via the dup2 restore
        // above only if nothing else holds it; force EOF by closing stdout copy.
        dispatch_semaphore_wait(readerDone,
                                dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    }

    for (int i = 0; i < argc; i++) free(argv[i]);
    free(argv);
    return rc;
}

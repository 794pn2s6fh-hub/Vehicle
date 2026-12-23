// Logging policy. CS_VERBOSE = 1 is the developer build: readable logs, paths and method names.
// CS_VERBOSE = 0 (default) is the build handed to other people: readable lines are compiled out and
// only short codes remain, which a user can send back. The legend is kept outside the app.
#ifndef CS_VERBOSE
#define CS_VERBOSE 0
#endif
#if CS_VERBOSE
#define CSV(log, ...) [(log) appendFormat:__VA_ARGS__]
#define CSTEXT(verbose, code) (verbose)
#else
#define CSV(log, ...) do {} while (0)
#define CSTEXT(verbose, code) (code)
#endif
#define CSC(log, ...) [(log) appendFormat:__VA_ARGS__]

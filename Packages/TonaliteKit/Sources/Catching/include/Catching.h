// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// Apple's camera framework says no to some settings by raising an Objective-C exception, which Swift cannot catch: the
// app stops. This runs one call of it and gives back what it raised. For one call into the framework and no more: an
// exception that passes through Swift's own code leaves what that code held as it was. On Linux this is empty.

#if __APPLE__
#import <Foundation/Foundation.h>

/// Runs `body`; the exception it raised, or nil.
NSException *_Nullable TonaliteCaught(void (NS_NOESCAPE ^_Nonnull body)(void));
#endif

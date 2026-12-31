// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios

#include "Catching.h"

#if __APPLE__
NSException *_Nullable TonaliteCaught(void (NS_NOESCAPE ^_Nonnull body)(void)) {
    @try {
        body();
    } @catch (NSException *exception) {
        return exception;
    }
    return nil;
}
#endif

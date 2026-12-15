#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*SonyWearCallback)(void* context, uint32_t status);
typedef struct SonyWearSession SonyWearSession;

SonyWearSession* sony_wear_start(const char* address, const char* deviceName, SonyWearCallback callback, void* context);
void sony_wear_stop(SonyWearSession* session);

#ifdef __cplusplus
}
#endif

#pragma once

#include <execinfo.h>
#include <mach/mach.h>

typedef struct {
    mach_port_t port;
    uintptr_t lower;
    uintptr_t upper;
} ModaMainThread;

ModaMainThread moda_current_main_thread(void);
int moda_main_thread_frames(ModaMainThread thread, struct image_offset *frames, int capacity);

typedef struct {
    uint64_t ticks;
    uint64_t cpuTicks;
    uint64_t footprint;
} ModaProcessUsage;

ModaProcessUsage moda_process_usage(void);

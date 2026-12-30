#include "CModaDiagnostics.h"
#include <libproc.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <pthread/stack_np.h>
#include <unistd.h>

ModaMainThread moda_current_main_thread(void) {
    if (!pthread_main_np()) return (ModaMainThread){0};
    pthread_t thread = pthread_self();
    uintptr_t upper = (uintptr_t)pthread_get_stackaddr_np(thread);
    // pthread owns the borrowed port for the lifetime of the main thread.
    return (ModaMainThread){
        pthread_mach_thread_np(thread), upper - pthread_get_stacksize_np(thread), upper
    };
}

int moda_main_thread_frames(ModaMainThread thread, struct image_offset *frames, int capacity) {
    if (!thread.port || capacity <= 0 || pthread_main_np()) return 0;
#if defined(__arm64__)
    arm_thread_state64_t state;
    mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(thread.port, ARM_THREAD_STATE64, (thread_state_t)&state, &count) != KERN_SUCCESS) {
        return 0;
    }
    uintptr_t pc = arm_thread_state64_get_pc(state);
    uintptr_t fp = arm_thread_state64_get_fp(state);
#elif defined(__x86_64__)
    x86_thread_state64_t state;
    mach_msg_type_number_t count = x86_THREAD_STATE64_COUNT;
    if (thread_get_state(thread.port, x86_THREAD_STATE64, (thread_state_t)&state, &count) != KERN_SUCCESS) {
        return 0;
    }
    uintptr_t pc = state.__rip;
    uintptr_t fp = state.__rbp;
#endif

    // Never suspend the main thread. Copy only a frame link and return PC from
    // its stack. A concurrently unwinding or unreadable chain can end early.
    void *addresses[24] = { (void *)pc };
    int length = 1;
    while (length < capacity && length < 24) {
        uintptr_t pair[2];
        if (fp < thread.lower || fp > thread.upper - sizeof(pair) || fp % sizeof(uintptr_t)) break;
        mach_vm_size_t copied = 0;
        if (mach_vm_read_overwrite(mach_task_self(), fp, sizeof(pair),
                                   (mach_vm_address_t)pair, &copied) != KERN_SUCCESS ||
            copied != sizeof(pair)) break;

        uintptr_t address = 0;
        uintptr_t next = pthread_stack_frame_decode_np((uintptr_t)pair, &address);
        if (!address) break;
        addresses[length++] = (void *)address;
        if (next <= fp) break;
        fp = next;
    }
    backtrace_image_offsets(addresses, frames, length);
    return length;
}

ModaProcessUsage moda_process_usage(void) {
    struct rusage_info_v0 usage;
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V0, (rusage_info_t *)&usage) != 0) {
        return (ModaProcessUsage){0};
    }
    return (ModaProcessUsage){
        mach_absolute_time(), usage.ri_user_time + usage.ri_system_time, usage.ri_phys_footprint
    };
}

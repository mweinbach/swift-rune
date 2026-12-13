#include "CRuneProcwatch.h"
#if defined(__APPLE__) && defined(__arm64__) && TARGET_OS_OSX

#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>

struct RuneInteractionThread {
    thread_t thread;
    uintptr_t stack_low;
    uintptr_t stack_high;
};

static _Atomic(uint64_t) unload_count;
static pthread_once_t watch_once = PTHREAD_ONCE_INIT;

static void image_unloaded(const struct mach_header *header, intptr_t slide) {
    (void)header;
    (void)slide;
    atomic_fetch_add(&unload_count, 1);
}

static void watch_unloads(void) {
    _dyld_register_func_for_remove_image(image_unloaded);
}

uint64_t rune_perf_images_generation(void) {
    return atomic_load(&unload_count);
}

RuneInteractionThread *rune_perf_interaction_thread_current(void) {
    pthread_t me = pthread_self();
    uintptr_t high = (uintptr_t)pthread_get_stackaddr_np(me);
    size_t size = pthread_get_stacksize_np(me);
    if (!size || size >= high) return NULL;
    RuneInteractionThread *target = malloc(sizeof(*target));
    if (!target) return NULL;
    target->thread = mach_thread_self();
    if (!MACH_PORT_VALID(target->thread)) {
        free(target);
        return NULL;
    }
    target->stack_low = high - size;
    target->stack_high = high;
    pthread_once(&watch_once, watch_unloads);
    return target;
}

void rune_perf_interaction_thread_destroy(RuneInteractionThread *target) {
    if (!target) return;
    mach_port_deallocate(mach_task_self(), target->thread);
    free(target);
}

static const uintptr_t address_mask = UINT64_C(0x00007fffffffffff);

static void push_pc(uintptr_t *pcs, size_t capacity, size_t *count, uintptr_t pc) {
    pc &= address_mask;
    if (pc && *count < capacity && (!*count || pcs[*count - 1] != pc)) {
        pcs[(*count)++] = pc;
    }
}

/* No Swift, allocation, loader or application locks between suspend and resume.
   Returning only the PCs also leaves symbol resolution off the sampled thread. */
size_t rune_perf_interaction_sample(const RuneInteractionThread *target,
    uintptr_t *pcs, size_t capacity, bool *waiting, uint64_t *cpu_us, uint64_t *generation) {
    if (!target || !pcs || !capacity || !waiting || !cpu_us || !generation ||
        target->thread == pthread_mach_thread_np(pthread_self())) return 0;
    thread_basic_info_data_t info;
    mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
    if (thread_info(target->thread, THREAD_BASIC_INFO, (thread_info_t)&info, &count) != KERN_SUCCESS) return 0;
    *cpu_us = ((uint64_t)info.user_time.seconds + (uint64_t)info.system_time.seconds) * 1000000 +
              info.user_time.microseconds + info.system_time.microseconds;
    *waiting = info.run_state != TH_STATE_RUNNING;
    *generation = rune_perf_images_generation();

    arm_thread_state64_t state;
    count = ARM_THREAD_STATE64_COUNT;
    size_t depth = 0;
    if (thread_suspend(target->thread) != KERN_SUCCESS) return 0;
    if (thread_get_state(target->thread, ARM_THREAD_STATE64, (thread_state_t)&state, &count) == KERN_SUCCESS) {
        push_pc(pcs, capacity, &depth, arm_thread_state64_get_pc(state));
        uintptr_t fp = arm_thread_state64_get_fp(state);
        uintptr_t lr = arm_thread_state64_get_lr(state);
        bool first = true;
        while (depth < capacity && fp >= target->stack_low && !(fp & 7) &&
               fp <= target->stack_high - 2 * sizeof(uintptr_t)) {
            // A guard page or an incomplete frame record ends the walk.
            uintptr_t saved[2];
            mach_vm_size_t size = 0;
            if (mach_vm_read_overwrite(mach_task_self(), fp, sizeof(saved),
                (mach_vm_address_t)saved, &size) != KERN_SUCCESS || size != sizeof(saved)) break;
            // A leaf function need not have stored the return address yet.
            if (first && ((saved[1] ^ lr) & address_mask)) push_pc(pcs, capacity, &depth, lr);
            first = false;
            if (!(saved[1] & address_mask)) break;
            push_pc(pcs, capacity, &depth, saved[1]);
            if (saved[0] <= fp) break;
            fp = saved[0];
        }
    }
    thread_resume(target->thread);
    return depth;
}

#endif

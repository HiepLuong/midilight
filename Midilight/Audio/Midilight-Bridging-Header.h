#ifndef Midilight_Bridging_Header_h
#define Midilight_Bridging_Header_h

#include <stdatomic.h>
#include <stdint.h>

static inline int64_t midilight_atomic_load_acquire(const int64_t *ptr) {
    return atomic_load_explicit((const _Atomic(int64_t) *)ptr, memory_order_acquire);
}

static inline void midilight_atomic_store_release(int64_t *ptr, int64_t val) {
    atomic_store_explicit((_Atomic(int64_t) *)ptr, val, memory_order_release);
}

#endif /* Midilight_Bridging_Header_h */

#ifndef CATOMICS_H
#define CATOMICS_H
#include <stdatomic.h>
#include <stdint.h>

/* A 64-bit counter shared between one producer and one consumer thread (lock-free ring buffer). */
typedef struct { _Atomic int64_t value; } seemless_atomic_i64;

static inline void seemless_atomic_init(seemless_atomic_i64 *a, int64_t v) { atomic_init(&a->value, v); }
static inline int64_t seemless_atomic_load(seemless_atomic_i64 *a) { return atomic_load_explicit(&a->value, memory_order_acquire); }
static inline void seemless_atomic_store(seemless_atomic_i64 *a, int64_t v) { atomic_store_explicit(&a->value, v, memory_order_release); }
static inline int64_t seemless_atomic_add(seemless_atomic_i64 *a, int64_t v) { return atomic_fetch_add_explicit(&a->value, v, memory_order_acq_rel); }

#endif

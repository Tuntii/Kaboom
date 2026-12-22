#ifndef VCORE_HEAPCOUNT_H
#define VCORE_HEAPCOUNT_H

// V's -d track_heap hooks; called only with this flag. Counters live in a single TU.
static unsigned long long vcore_heap_allocs = 0;
static unsigned long long vcore_heap_frees = 0;

void vheap_alloc(void *p, unsigned long long n) {
	(void)p;
	(void)n;
	vcore_heap_allocs++;
}

void vheap_free(void *p) {
	(void)p;
	vcore_heap_frees++;
}

unsigned long long vcore_heap_count(void) {
	return vcore_heap_allocs;
}

unsigned long long vcore_heap_free_count(void) {
	return vcore_heap_frees;
}

#endif

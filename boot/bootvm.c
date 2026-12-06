/*
 * bootvm.c - Portable Stage-0 Samaltak bytecode interpreter.
 *
 * Self-contained C11 + POSIX interpreter with zero external dependencies
 * (no SDL, no OpenSSL, no Objective-C, no JIT, no generated C).
 * Executes boot/seed.image and LowtalkCompiler to bootstrap the native VM.
 */

#if defined(__APPLE__)
#define _DARWIN_C_SOURCE 1
#else
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE 1
#endif

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

typedef uint64_t oop;

/* --- Object model constants (src/Kernel-Objects/VMConstants.st) --- */

#define H_FMT_SHIFT       32
#define H_FMT_MASK        0x1FULL
#define H_HASH_SHIFT      37
#define H_HASH_MASK       0x3FFFFFULL
#define H_ESCAPED         (1ULL << 58)
#define H_IMMUTABLE       (1ULL << 59)
#define H_REMEMBERED      (1ULL << 60)
#define H_AGE_SHIFT       61
#define H_AGE_MASK        (3ULL << 61)
#define H_FORWARDED       (1ULL << 63)
#define H_GCBITS          (H_REMEMBERED | H_AGE_MASK | H_FORWARDED)

#define F_EMPTY           0
#define F_FIXED           1
#define F_VAR             2
#define F_FIXVAR          3
#define F_WEAK            4
#define F_IMMEDIATE       7
#define F_W64             9
#define F_W32             10
#define F_BYTES           16

#define CLS_SPEC_SHIFT    16
#define CLS_INSTSIZE_MASK 0xFFFF

#define VM_INT_MAX        INT64_C(0x3FFFFFFFFFFFFFFF)
#define VM_INT_MIN        (-VM_INT_MAX - 1)
#define CHAR_VALUE_MAX    0x10FFFFU

#define CM_PRIM_MASK      0xFFFF
#define CM_PRIM_ERROR_FLAG 0x10000
#define PRIM_ENSURE_MARKER 198
#define PRIM_ONDO_MARKER  199
#define PRIM_ERR_NO_MEMORY 1
#define CTX_SLACK         2

enum {
	SO_NIL = 0, SO_FALSE, SO_TRUE, SO_PROCESSOR, SO_SMALLTALK,
	SO_SMALLINTEGER, SO_CHARACTER, SO_SMALLFLOAT, SO_BOXEDFLOAT,
	SO_ARRAY, SO_BYTEARRAY, SO_BYTESTRING, SO_BYTESYMBOL, SO_WIDESTRING,
	SO_COMPILEDMETHOD, SO_CONTEXT, SO_BLOCKCLOSURE, SO_PROCESS, SO_SEMAPHORE,
	SO_POINT, SO_LARGEPOS, SO_LARGENEG, SO_MESSAGE, SO_ASSOCIATION, SO_BITMAP,
	SO_SEL_DNU, SO_SEL_MUSTBEBOOLEAN, SO_SEL_CANNOTRETURN,
	SO_SEL_ABOUTTORETURN, SO_SEL_ATTEMPTTOASSIGN, SO_SPECIAL_SELECTORS,
	SO_TIMER_SEMAPHORE, SO_EXTERNAL_OBJECTS, SO_WIDESYMBOL,
	SO_SEL_PRIMITIVEFAILED, SO_FINALIZATION_SEMAPHORE, SO_SEL_STACKOVERFLOW,
	SO_COUNT
};

enum { BEH_SUPERCLASS = 0, BEH_METHODDICT = 1, BEH_FORMAT = 2, CLS_NAME = 6, META_THISCLASS = 5 };
enum { MD_TALLY = 0, MD_KEYS = 1, MD_VALUES = 2 };
enum { CM_SELECTOR = 0, CM_CLASS = 1, CM_LITERALS = 2, CM_BYTECODES = 3,
       CM_NUMARGS = 4, CM_NUMTEMPS = 5, CM_FRAMESIZE = 6, CM_PRIMITIVE = 7 };
enum { CTX_SENDER = 0, CTX_PC = 1, CTX_STACKP = 2, CTX_METHOD = 3,
       CTX_CLOSURE = 4, CTX_RECEIVER = 5, CTX_FIXED = 6 };
enum { BC_OUTER = 0, BC_STARTPC = 1, BC_NUMARGS = 2, BC_NUMTEMPS = 3, BC_FRAMESIZE = 4 };
enum { PROC_NEXT = 0, PROC_SUSPENDED = 1, PROC_PRIORITY = 2, PROC_MYLIST = 3,
       PROC_NAME = 4, PROC_CPUTIME = 5 };
enum { SCHED_LISTS = 0, SCHED_ACTIVE = 1 };
enum { LL_FIRST = 0, LL_LAST = 1, SEM_EXCESS = 2 };
enum { ASSOC_KEY = 0, ASSOC_VALUE = 1 };
enum { MSG_SELECTOR = 0, MSG_ARGS = 1 };

enum { PS_NONE = 0, PS_OK = 1, PS_FAIL = 2, PS_SWITCHED = 3, PS_RESEND = 4 };
enum { K_PRIM = 1, K_QUICK = 2, K_SETTER = 4, K_CONST = 8, K_LEAF = 16 };

typedef struct {
	char magic[8];
	uint64_t version;
	uint64_t headerSize;
	uint64_t heapBytes;
	uint64_t base;
	uint64_t specials;
	uint64_t hashSeed;
	uint64_t stringHash;
} ImageHeader;

typedef void (*PrimFn)(void);

typedef struct {
	oop cls;
	oop sel;
	oop method;
	PrimFn prim;
	oop qconst;
	uint8_t *bcs;
	oop *lits;
	int32_t ntemps;
	int32_t fsize;
	uint8_t kind;
	int8_t quick;
	uint8_t nset;
	uint8_t setIvar[4];
} CacheEntry;

#define CACHE_SIZE 4096
#define MAX_ROOTS  1024
#define MAX_PRIM   1024
#define FFI_BINDING_LIMIT 4096
#define FFI_OWNED_LIMIT   16
#define FFI_OWNED_BYTE_LIMIT (64U * 1024U * 1024U)
#define PF_OWNED_NAMES    16
#define PF_MAX_FILES      1024

typedef struct {
	uint64_t ticket;
	uint32_t capacity;
	uint32_t payloadBytes;
	uint8_t state;
	uint8_t *bytes;
} FFIOwnedRow;

typedef struct {
	uint64_t ticket;
	uint32_t count;
	char **names;
} PFOwnedNames;

typedef struct {
	int32_t number;
	int32_t flags;
	const char *name;
	PrimFn fn;
} PrimSpec;

#define PRIM_LEAF    1
#define PRIM_TRYABLE 2

/* --- Global VM state --- */

static uint8_t *spaceA = NULL;
static uint8_t *spaceB = NULL;
static uint8_t *heapLo = NULL;
static uint8_t *heapTop = NULL;
static uint8_t *heapEnd = NULL;
static uint8_t *gcBudgetEnd = NULL;
static size_t maxHeapBytes = 4096ULL << 20;
static size_t edenBytes = 16ULL << 20;
static uint64_t gcEpoch = 1;
static uint64_t statGCs = 0;
static uint64_t statGCUs = 0;
static uint64_t statAllocated = 0;
static uint64_t statWeakCleared = 0;
static uint64_t statSwitches = 0;
static bool finalizationPending = false;

static oop specialsOop = 0;
static oop nilOop = 0, falseOop = 0, trueOop = 0;
static oop clsSmallint = 0, clsChar = 0, clsSmallfloat = 0, clsBoxedfloat = 0;
static oop clsArray = 0, clsContext = 0, clsBlock = 0, clsPoint = 0;
static oop clsBytestring = 0, clsBytearray = 0, clsMessage = 0;
static oop tagClass[8];
static uint64_t hashSeed = 0x5A4D414C54414BULL;
static bool wordHash = true;

static oop activeCtx = 0;
static oop primResult = 0;
static oop resendSelector = 0;
static oop lastPreempted = 0;
static oop tmpRoots[8];
static oop *rootStack[MAX_ROOTS];
static int32_t rootCount = 0;

static int32_t primStatus = PS_NONE;
static int32_t primErrorCode = -1;
static int32_t primNargs = 0;
static oop *primBase = NULL;
static int64_t primBaseIndex = 0;
static int32_t resendArgc = 0;

static int64_t stackLimit = 1000000;
static uint64_t sendCounter = 0;
static int32_t specialArgc[32];
static CacheEntry cache[CACHE_SIZE];

static int vmArgc = 0;
static char **vmArgv = NULL;
static int vmArgsStart = 0;
static char *imagePathStr = NULL;

static int64_t startUs = 0;
static int64_t timerMs = -1;
static int64_t timeSliceUs = 0;

static PrimFn primByNum[MAX_PRIM];
static const char *primNameByNum[MAX_PRIM];
static int32_t primFlagsByNum[MAX_PRIM];

/* FFI & POSIX platform state */
static uint64_t ffiSession = 0;
static int32_t ffiCount = 0;
static oop ffiOwners[FFI_BINDING_LIMIT];
static uint16_t ffiEntryId[FFI_BINDING_LIMIT];
static uint8_t ffiArity[FFI_BINDING_LIMIT];
static bool ffiUntryable[FFI_BINDING_LIMIT];

static FFIOwnedRow ownedRows[FFI_OWNED_LIMIT];
static uint32_t ownedReserved = 0;
static uint64_t ownedSession = 0;
static uint64_t ownedSerial = 0;

static int fileFds[PF_MAX_FILES];
static PFOwnedNames pfOwnedNames[PF_OWNED_NAMES];
static uint64_t pfNamesSession = 0;
static uint64_t pfNamesSerial = 0;
static char lastErrorBuf[512];

/* --- Inline object helpers --- */

static inline bool is_int(oop o) { return (o & 1ULL) != 0; }
static inline int64_t int_val(oop o) { return (int64_t)o >> 1; }
static inline oop int_oop(int64_t v) { return ((uint64_t)v << 1) | 1ULL; }
static inline bool int_fits(int64_t v) { return v >= VM_INT_MIN && v <= VM_INT_MAX; }

static inline bool is_char(oop o) { return (o & 7ULL) == 2ULL; }
static inline uint32_t char_val(oop o) { return (uint32_t)(o >> 3); }
static inline oop char_oop(uint32_t c) { return ((uint64_t)c << 3) | 2ULL; }

static inline bool is_small_float(oop o) { return (o & 7ULL) == 4ULL; }
static inline bool is_ptr(oop o) { return o != 0 && (o & 7ULL) == 0; }

static inline oop bool_oop(bool b) { return b ? trueOop : falseOop; }

static inline uint64_t obj_header(oop o) { return *(uint64_t *)(uintptr_t)o; }
static inline void set_header(oop o, uint64_t h) { *(uint64_t *)(uintptr_t)o = h; }
static inline uint32_t num_slots(oop o) { return (uint32_t)obj_header(o); }
static inline int32_t format_of(oop o) { return (int32_t)((obj_header(o) >> H_FMT_SHIFT) & H_FMT_MASK); }
static inline bool is_immutable(oop o) { return (obj_header(o) & H_IMMUTABLE) != 0; }
static inline oop raw_class(oop o) { return *(oop *)(uintptr_t)(o + 8); }
static inline void set_raw_class(oop o, oop c) { *(oop *)(uintptr_t)(o + 8) = c; }
static inline size_t obj_bytes(oop o) { return 16ULL + 8ULL * (size_t)num_slots(o); }
static inline bool fmt_has_ptrs(int32_t f) { return f >= 1 && f <= 4; }
static inline oop *slots_of(oop o) { return (oop *)(uintptr_t)(o + 16); }
static inline uint8_t *bytes_of(oop o) { return (uint8_t *)(uintptr_t)(o + 16); }
static inline uint32_t *words32_of(oop o) { return (uint32_t *)(uintptr_t)(o + 16); }

static inline oop load_ref(oop o, uint64_t i) { return slots_of(o)[i]; }
static inline void store_ref(oop o, uint64_t i, oop v) { slots_of(o)[i] = v; }

static inline oop special(int idx) {
	if (idx < 0 || (uint32_t)idx >= num_slots(specialsOop)) return nilOop;
	return load_ref(specialsOop, (uint64_t)idx);
}

static inline oop class_of(oop o) {
	if (is_int(o)) return clsSmallint;
	switch (o & 7ULL) {
	case 0: return raw_class(o);
	case 2: return clsChar;
	case 4: return clsSmallfloat;
	default: return nilOop;
	}
}

static inline oop receiver_class(oop r) {
	uint64_t t = r & 7ULL;
	return t ? tagClass[t] : raw_class(r);
}

static inline double double_from_bits(uint64_t b) {
	double d;
	memcpy(&d, &b, sizeof(d));
	return d;
}

static inline uint64_t bits_of_double(double d) {
	uint64_t b;
	memcpy(&b, &d, sizeof(b));
	return b;
}

static inline uint64_t rotl1(uint64_t x) { return (x << 1) | (x >> 63); }
static inline uint64_t rotr1(uint64_t x) { return (x >> 1) | (x << 63); }

static inline bool is_float(oop o) {
	return is_small_float(o) || (is_ptr(o) && raw_class(o) == clsBoxedfloat);
}

static inline uint64_t small_float_bits(oop o) {
	uint64_t r = o >> 3;
	return r <= 1 ? (r << 63) : rotr1(r + (896ULL << 53));
}

static inline double float_val(oop o) {
	uint64_t b = is_small_float(o) ? small_float_bits(o) : slots_of(o)[0];
	return double_from_bits(b);
}

static inline oop float_imm(double d) {
	uint64_t b = bits_of_double(d);
	if ((b << 1) == 0) return ((b >> 63) << 3) | 4ULL;
	uint32_t e = (uint32_t)((b >> 52) & 0x7FFULL);
	if (e > 896 && e < 1151) return ((rotl1(b) - (896ULL << 53)) << 3) | 4ULL;
	return 0;
}

static inline size_t word32_size(oop o) {
	int32_t f = format_of(o);
	if (f == 10 || f == 11) return (size_t)num_slots(o) * 2 - (size_t)(f - F_W32);
	return 0;
}

static inline size_t byte_size(oop o) {
	int32_t f = format_of(o);
	if (f >= F_BYTES) return (size_t)num_slots(o) * 8 - (size_t)(f - F_BYTES);
	if (f >= F_W32 && f < F_BYTES) return word32_size(o) * 4;
	return (size_t)num_slots(o) * 8;
}

static inline uint32_t fixed_fields(oop o) {
	int32_t f = format_of(o);
	if (f == F_FIXED) return num_slots(o);
	if (f == F_FIXVAR || f == F_WEAK) {
		return (uint32_t)(int_val(load_ref(raw_class(o), BEH_FORMAT)) & CLS_INSTSIZE_MASK);
	}
	return 0;
}

static inline size_t indexable_size(oop o) {
	if (!is_ptr(o)) return 0;
	int32_t f = format_of(o);
	if (f == F_VAR) return num_slots(o);
	if (f == F_FIXVAR || f == F_WEAK) return num_slots(o) - fixed_fields(o);
	if (f == F_W64) return num_slots(o);
	if (f == 10 || f == 11) return word32_size(o);
	if (f >= F_BYTES) return byte_size(o);
	return 0;
}

static inline bool is_string_like(oop o) {
	if (!is_ptr(o)) return false;
	int32_t f = format_of(o);
	return f >= F_BYTES || f == 10 || f == 11;
}

static inline bool is_kind_of_string(oop o) {
	if (!is_ptr(o)) return false;
	oop c = raw_class(o);
	return c == clsBytestring || c == special(SO_BYTESYMBOL)
		|| c == special(SO_WIDESTRING) || c == special(SO_WIDESYMBOL);
}

static inline size_t string_size(oop s) {
	int32_t f = format_of(s);
	if (f >= F_BYTES) return byte_size(s);
	if (f == 10 || f == 11) return word32_size(s);
	return 0;
}

static inline uint32_t string_char_at(oop s, size_t i) {
	return format_of(s) >= F_BYTES ? (uint32_t)bytes_of(s)[i] : words32_of(s)[i];
}

static inline uint32_t assign_hash(oop o) {
	hashSeed = hashSeed * 6364136223846793005ULL + 1442695040888963407ULL;
	uint32_t h = (uint32_t)((hashSeed >> 40) & H_HASH_MASK);
	if (h == 0) h = 1;
	set_header(o, obj_header(o) | ((uint64_t)h << H_HASH_SHIFT));
	return h;
}

static inline uint32_t hash_of(oop o) {
	uint32_t h = (uint32_t)((obj_header(o) >> H_HASH_SHIFT) & H_HASH_MASK);
	return h ? h : assign_hash(o);
}

static inline int64_t raw_now_us(void) {
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000000 + (int64_t)(ts.tv_nsec / 1000);
}

static inline int64_t now_us(void) { return raw_now_us() - startUs; }
static inline int64_t now_ms(void) { return now_us() / 1000; }

static inline int64_t thread_cpu_us(void) {
	struct timespec ts;
	if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) return VM_INT_MIN;
	return (int64_t)ts.tv_sec * 1000000 + (int64_t)(ts.tv_nsec / 1000);
}

/* --- Diagnostics --- */

static void print_class_name(oop cls, FILE *f) {
	if (!is_ptr(cls) || cls == nilOop) { fputs("nil", f); return; }
	oop cc = raw_class(cls);
	if (num_slots(cls) > CLS_NAME) {
		oop n = load_ref(cls, CLS_NAME);
		if (is_ptr(n) && format_of(n) >= F_BYTES && raw_class(n) == special(SO_BYTESYMBOL)) {
			fprintf(f, "%.*s", (int)byte_size(n), (const char *)bytes_of(n));
			return;
		}
	}
	if (num_slots(cls) > META_THISCLASS && cc != cls) {
		oop t = load_ref(cls, META_THISCLASS);
		if (is_ptr(t) && num_slots(t) > CLS_NAME) {
			print_class_name(t, f);
			fputs(" class", f);
			return;
		}
	}
	fputc('?', f);
}

static void print_symbol(oop s, FILE *f) {
	if (is_ptr(s) && format_of(s) >= F_BYTES)
		fprintf(f, "%.*s", (int)byte_size(s), (const char *)bytes_of(s));
	else
		fputc('?', f);
}

static void print_activation(oop m, oop r, oop closure, FILE *f) {
	if (closure != nilOop) fputs("[] in ", f);
	oop rc = class_of(r);
	oop mc = is_ptr(m) ? load_ref(m, CM_CLASS) : nilOop;
	print_class_name(rc, f);
	if (mc != rc) {
		fputc('(', f);
		print_class_name(mc, f);
		fputc(')', f);
	}
	fputs(">>", f);
	print_symbol(is_ptr(m) ? load_ref(m, CM_SELECTOR) : nilOop, f);
	fputc('\n', f);
}

static void print_stack(oop ctx, FILE *f) {
	int64_t depth = 0;
	for (oop c = ctx; is_ptr(c) && c != nilOop; c = load_ref(c, CTX_SENDER)) depth++;
	int64_t i = 0;
	for (oop c = ctx; is_ptr(c) && c != nilOop; c = load_ref(c, CTX_SENDER), i++) {
		if (depth > 60 && i == 40)
			fprintf(f, "... %lld more frames ...\n", (long long)(depth - 50));
		if (depth <= 60 || i < 40 || i >= depth - 10)
			print_activation(load_ref(c, CTX_METHOD), load_ref(c, CTX_RECEIVER),
			                 load_ref(c, CTX_CLOSURE), f);
	}
}

static _Noreturn void fatal(const char *fmt, ...) {
	va_list ap;
	fputs("samaltak: fatal: ", stderr);
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
	fflush(stdout);
	if (is_ptr(activeCtx) && specialsOop != 0) {
		fputs("Smalltalk stack:\n", stderr);
		print_stack(activeCtx, stderr);
	}
	exit(70);
}

static inline void push_root(oop *p) {
	if (rootCount >= MAX_ROOTS) fatal("root stack overflow");
	rootStack[rootCount++] = p;
}

static inline void pop_root(void) { rootCount--; }

static void refresh_specials(void) {
	oop *s = slots_of(specialsOop);
	nilOop        = s[SO_NIL];
	falseOop      = s[SO_FALSE];
	trueOop       = s[SO_TRUE];
	clsSmallint   = s[SO_SMALLINTEGER];
	clsChar       = s[SO_CHARACTER];
	clsSmallfloat = s[SO_SMALLFLOAT];
	clsBoxedfloat = s[SO_BOXEDFLOAT];
	clsArray      = s[SO_ARRAY];
	clsContext    = s[SO_CONTEXT];
	clsBlock      = s[SO_BLOCKCLOSURE];
	clsPoint      = s[SO_POINT];
	clsBytestring = s[SO_BYTESTRING];
	clsBytearray  = s[SO_BYTEARRAY];
	clsMessage    = s[SO_MESSAGE];
	for (int t = 1; t < 8; t++) {
		tagClass[t] = (t & 1) ? clsSmallint : (t == 2 ? clsChar : (t == 4 ? clsSmallfloat : nilOop));
	}
}

static void flush_method_cache(void) {
	memset(cache, 0, sizeof(cache));
}

/* --- Semispace Cheney Copying GC --- */

static uint8_t *toLo = NULL;
static uint8_t *toTop = NULL;

static oop *weakList = NULL;
static size_t weakCount = 0;
static size_t weakCap = 0;

static void gc_init_heap(void) {
	if (maxHeapBytes < (8ULL << 20)) maxHeapBytes = 8ULL << 20;
	spaceA = mmap(NULL, maxHeapBytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	spaceB = mmap(NULL, maxHeapBytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
	if (spaceA == MAP_FAILED || spaceB == MAP_FAILED) fatal("cannot mmap heap (%zu bytes)", maxHeapBytes);
	heapLo = spaceA;
	heapTop = heapLo;
	heapEnd = heapLo + maxHeapBytes;
	size_t initBudget = edenBytes * 4;
	if (initBudget < (32ULL << 20)) initBudget = 32ULL << 20;
	if (initBudget > maxHeapBytes) initBudget = maxHeapBytes;
	gcBudgetEnd = heapLo + initBudget;
}

static inline oop gc_copy(oop o) {
	if (!is_ptr(o)) return o;
	uint64_t h = obj_header(o);
	if (h & H_FORWARDED) return h & ~H_FORWARDED;
	size_t bytes = 16ULL + 8ULL * (size_t)(uint32_t)h;
	oop dst = (oop)(uintptr_t)toTop;
	toTop += bytes;
	memcpy((void *)(uintptr_t)dst, (const void *)(uintptr_t)o, bytes);
	set_header(dst, h & ~H_GCBITS);
	set_header(o, dst | H_FORWARDED);
	return dst;
}

static inline void gc_forward_slot(oop *p) {
	oop o = *p;
	if (is_ptr(o)) *p = gc_copy(o);
}

static inline uint32_t gc_fixed_fields(oop o) {
	int32_t f = format_of(o);
	if (f == F_FIXED) return num_slots(o);
	if (f == F_FIXVAR || f == F_WEAK) {
		oop cls = raw_class(o);
		uint64_t ch = obj_header(cls);
		if (ch & H_FORWARDED) cls = ch & ~H_FORWARDED;
		return (uint32_t)(int_val(load_ref(cls, BEH_FORMAT)) & CLS_INSTSIZE_MASK);
	}
	return 0;
}

#define DEAD_CTX_CAP 64
static oop deadCtxs[DEAD_CTX_CAP];
static int deadCtxCount = 0;

static inline void mark_ctx_escaped(oop c) {
	if (is_ptr(c)) set_header(c, obj_header(c) | H_ESCAPED);
}

static void mark_chain_escaped(oop c) {
	while (is_ptr(c) && c != nilOop && !(obj_header(c) & H_ESCAPED)) {
		set_header(c, obj_header(c) | H_ESCAPED);
		c = load_ref(c, CTX_SENDER);
	}
}

static inline void free_dead_ctx(oop c) {
	if (obj_header(c) & H_ESCAPED) return;
	size_t bytes = obj_bytes(c);
	if ((uint8_t *)(uintptr_t)c + bytes == heapTop) {
		heapTop = (uint8_t *)(uintptr_t)c;
		return;
	}
	if (deadCtxCount < DEAD_CTX_CAP) {
		slots_of(c)[CTX_STACKP] = int_oop(0);
		deadCtxs[deadCtxCount++] = c;
	}
}

static void gc_collect(void) {
	int64_t t0 = raw_now_us();
	uint8_t *oldLo = heapLo;
	uint8_t *oldTop = heapTop;
	toLo = (heapLo == spaceA) ? spaceB : spaceA;
	toTop = toLo;
	weakCount = 0;
	deadCtxCount = 0;

	gc_forward_slot(&specialsOop);
	gc_forward_slot(&activeCtx);
	gc_forward_slot(&primResult);
	gc_forward_slot(&resendSelector);
	gc_forward_slot(&lastPreempted);
	for (int i = 0; i < 8; i++) gc_forward_slot(&tmpRoots[i]);
	for (int32_t i = 0; i < rootCount; i++) gc_forward_slot(rootStack[i]);

	oop newNil = gc_copy(nilOop);
	oop newClsContext = gc_copy(clsContext);

	uint8_t *scan = toLo;
	while (scan < toTop) {
		oop o = (oop)(uintptr_t)scan;
		oop c = gc_copy(raw_class(o));
		set_raw_class(o, c);
		int32_t f = format_of(o);
		if (fmt_has_ptrs(f)) {
			uint32_t n = num_slots(o);
			oop *sl = slots_of(o);
			if (f == F_FIXVAR && c == newClsContext) {
				oop spOop = sl[CTX_STACKP];
				uint32_t live = n;
				if (is_int(spOop)) {
					int64_t spv = int_val(spOop);
					if (spv >= 0 && spv <= (int64_t)n - CTX_FIXED) {
						live = (uint32_t)(CTX_FIXED + spv);
						for (uint32_t i = live; i < n; i++) sl[i] = newNil;
					}
				}
				for (uint32_t i = 0; i < live; i++) gc_forward_slot(&sl[i]);
			} else if (f == F_WEAK) {
				uint32_t fix = gc_fixed_fields(o);
				if (fix > n) fix = n;
				for (uint32_t i = 0; i < fix; i++) gc_forward_slot(&sl[i]);
				if (weakCount == weakCap) {
					weakCap = weakCap ? weakCap * 2 : 256;
					weakList = realloc(weakList, weakCap * sizeof(oop));
					if (!weakList) fatal("out of memory in GC weak list");
				}
				weakList[weakCount++] = o;
			} else {
				for (uint32_t i = 0; i < n; i++) gc_forward_slot(&sl[i]);
			}
		}
		scan += obj_bytes(o);
	}

	/* Clear dead weak slots */
	for (size_t wi = 0; wi < weakCount; wi++) {
		oop o = weakList[wi];
		uint32_t n = num_slots(o);
		uint32_t fix = gc_fixed_fields(o);
		oop *sl = slots_of(o);
		bool cleared = false;
		for (uint32_t i = fix; i < n; i++) {
			oop v = sl[i];
			if (!is_ptr(v)) continue;
			uint64_t h = obj_header(v);
			if (h & H_FORWARDED) {
				sl[i] = h & ~H_FORWARDED;
			} else {
				sl[i] = newNil;
				statWeakCleared++;
				cleared = true;
			}
		}
		if (cleared) finalizationPending = true;
	}

	/* Update weak FFI binding owners */
	for (int32_t i = 0; i < ffiCount; i++) {
		oop ow = ffiOwners[i];
		if (!is_ptr(ow)) continue;
		uint64_t h = obj_header(ow);
		if (h & H_FORWARDED) ffiOwners[i] = h & ~H_FORWARDED;
		else ffiOwners[i] = 0;
	}

	heapLo = toLo;
	heapTop = toTop;
	heapEnd = heapLo + maxHeapBytes;

	size_t live = (size_t)(heapTop - heapLo);
	size_t minBudget = edenBytes * 4;
	if (minBudget < (32ULL << 20)) minBudget = 32ULL << 20;
	size_t budget = live * 2;
	if (budget < live + minBudget) budget = live + minBudget;
	if (budget > maxHeapBytes) budget = maxHeapBytes;
	gcBudgetEnd = heapLo + budget;

	/* Release old semispace pages back to OS */
	size_t oldUsed = (size_t)(oldTop - oldLo);
	if (oldUsed > 0) madvise(oldLo, (oldUsed + 4095) & ~(size_t)4095, MADV_DONTNEED);

	refresh_specials();
	flush_method_cache();
	if (is_ptr(activeCtx)) primBase = slots_of(activeCtx) + CTX_FIXED + primBaseIndex;
	gcEpoch++;
	statGCs++;
	statGCUs += (uint64_t)(raw_now_us() - t0);
}

static oop alloc_raw_try(oop cls, int32_t fmt, uint64_t nslots, bool fill_nil) {
	if (nslots > 0x7FFFFFF0ULL) return 0;
	size_t bytes = 16ULL + 8ULL * (size_t)nslots;
	if ((size_t)(gcBudgetEnd - heapTop) < bytes) {
		oop clsRoot = cls;
		push_root(&clsRoot);
		gc_collect();
		pop_root();
		cls = clsRoot;
		if ((size_t)(heapEnd - heapTop) < bytes) return 0;
		if ((size_t)(gcBudgetEnd - heapTop) < bytes) gcBudgetEnd = heapEnd;
	}
	oop o = (oop)(uintptr_t)heapTop;
	heapTop += bytes;
	statAllocated += bytes;
	set_header(o, (uint64_t)(uint32_t)nslots | ((uint64_t)fmt << H_FMT_SHIFT));
	set_raw_class(o, cls);
	if (fmt_has_ptrs(fmt)) {
		if (fill_nil) {
			oop *s = slots_of(o);
			oop nl = nilOop;
			for (uint64_t i = 0; i < nslots; i++) s[i] = nl;
		}
	} else if (nslots > 0) {
		memset(slots_of(o), 0, (size_t)nslots * 8);
	}
	return o;
}

static oop alloc_obj_try(oop cls, int32_t fmt, uint64_t nslots) {
	return alloc_raw_try(cls, fmt, nslots, true);
}

static oop alloc_obj(oop cls, int32_t fmt, uint64_t nslots) {
	oop o = alloc_obj_try(cls, fmt, nslots);
	if (!o) fatal("out of memory (%llu slots)", (unsigned long long)nslots);
	return o;
}

static oop alloc_bytes(oop cls, size_t nbytes) {
	size_t pad = (8 - (nbytes & 7)) & 7;
	uint64_t slots = (nbytes >> 3) + (pad ? 1 : 0);
	return alloc_obj(cls, F_BYTES + (int32_t)pad, slots);
}

static oop alloc_context(uint32_t indexable_slots) {
	uint32_t need = (uint32_t)CTX_FIXED + indexable_slots;
	for (int i = deadCtxCount - 1; i >= 0; i--) {
		oop c = deadCtxs[i];
		uint32_t ns = num_slots(c);
		if (ns >= need && ns <= need + 16) {
			deadCtxs[i] = deadCtxs[--deadCtxCount];
			set_header(c, (uint64_t)ns | ((uint64_t)F_FIXVAR << H_FMT_SHIFT));
			oop *s = slots_of(c);
			oop nl = nilOop;
			for (uint32_t k = CTX_FIXED; k < need; k++) s[k] = nl;
			return c;
		}
	}
	return alloc_obj(clsContext, F_FIXVAR, need);
}

static oop instantiate_cls(oop cls, uint64_t n, int *err) {
	*err = -1;
	if (!is_ptr(cls) || num_slots(cls) <= BEH_FORMAT) return nilOop;
	oop fo = load_ref(cls, BEH_FORMAT);
	if (!is_int(fo)) return nilOop;
	int64_t fv = int_val(fo);
	int64_t spec = fv >> CLS_SPEC_SHIFT;
	int64_t isize = fv & CLS_INSTSIZE_MASK;
	int32_t fmt;
	uint64_t nslots;
	if (spec <= 1) {
		if (n != 0) return nilOop;
		fmt = isize ? F_FIXED : F_EMPTY;
		nslots = (uint64_t)isize;
	} else if (spec >= 2 && spec <= 4) {
		fmt = (isize != 0 && spec == 2) ? F_FIXVAR : (int32_t)spec;
		nslots = (uint64_t)isize + n;
	} else if (spec == 9) {
		fmt = F_W64;
		nslots = n;
	} else if (spec == 10) {
		fmt = F_W32 + (int32_t)(n & 1);
		nslots = (n >> 1) + (n & 1);
	} else if (spec == 16) {
		fmt = F_BYTES + (int32_t)((8 - (n & 7)) & 7);
		nslots = (n >> 3) + ((n & 7) ? 1 : 0);
	} else {
		return nilOop;
	}
	oop o = (n > 0x7FFFFFF0ULL) ? 0 : alloc_obj_try(cls, fmt, nslots);
	*err = o ? 0 : PRIM_ERR_NO_MEMORY;
	return o ? o : nilOop;
}

static oop float_oop(double d) {
	oop imm = float_imm(d);
	if (imm) return imm;
	oop f = alloc_obj(clsBoxedfloat, F_W64, 1);
	slots_of(f)[0] = bits_of_double(d);
	return f;
}

static oop large_int_from(uint64_t v, bool neg) {
	int n = 0;
	for (uint64_t t = v; t != 0; t >>= 8) n++;
	if (n == 0) n = 1;
	oop o = alloc_bytes(special(neg ? SO_LARGENEG : SO_LARGEPOS), (size_t)n);
	uint8_t *b = bytes_of(o);
	for (int i = 0; i < n; i++) b[i] = (uint8_t)((v >> (8 * i)) & 0xFF);
	return o;
}

static oop int64_oop(int64_t v) {
	if (int_fits(v)) return int_oop(v);
	if (v < 0) return large_int_from((uint64_t)(0ULL - (uint64_t)v), true);
	return large_int_from((uint64_t)v, false);
}

static bool large_magnitude(oop o, uint64_t *mag, bool *neg) {
	if (!is_ptr(o) || format_of(o) < F_BYTES) return false;
	oop c = raw_class(o);
	if (c == special(SO_LARGEPOS)) *neg = false;
	else if (c == special(SO_LARGENEG)) *neg = true;
	else return false;
	size_t n = byte_size(o);
	uint8_t *b = bytes_of(o);
	while (n > 0 && b[n - 1] == 0) n--;
	if (n > 8) return false;
	uint64_t m = 0;
	for (size_t i = 0; i < n; i++) m |= (uint64_t)b[i] << (8 * i);
	*mag = m;
	return true;
}

static bool u64_of(oop o, uint64_t *out) {
	if (is_int(o)) {
		int64_t v = int_val(o);
		if (v < 0) return false;
		*out = (uint64_t)v;
		return true;
	}
	bool neg = false;
	return large_magnitude(o, out, &neg) && !neg;
}

static bool int64_of(oop o, int64_t *out) {
	if (is_int(o)) { *out = int_val(o); return true; }
	uint64_t m = 0;
	bool neg = false;
	if (!large_magnitude(o, &m, &neg)) return false;
	if (!neg && m > 0x7FFFFFFFFFFFFFFFULL) return false;
	if (neg && m > 0x8000000000000000ULL) return false;
	*out = neg ? (int64_t)(0ULL - m) : (int64_t)m;
	return true;
}

/* --- Strings & UTF-8 --- */

static uint32_t fnv_hash(oop s) {
	uint32_t f = 2166136261U;
	size_t n = string_size(s);
	for (size_t k = 0; k < n; k++) f = (f ^ string_char_at(s, k)) * 16777619U;
	return f & 0x3FFFFFFFU;
}

static uint32_t string_hash(oop s) {
	uint64_t n = string_size(s);
	if (!wordHash || n <= 8) return fnv_hash(s);
	uint64_t i = 0, h = n;
	if (format_of(s) >= F_BYTES) {
		const uint8_t *p = bytes_of(s);
		while (i + 8 <= n) {
			uint64_t w;
			memcpy(&w, p + i, 8);
			h = (h ^ w) * 0x5851F42D4C957F2DULL;
			i += 8;
		}
	} else {
		for (uint64_t j = 0; j < n; j++) {
			if (string_char_at(s, j) > 255) return fnv_hash(s);
		}
	}
	uint64_t w = 0;
	while (i < n) {
		w |= (uint64_t)string_char_at(s, i) << (8 * (i & 7));
		i++;
		if ((i & 7) == 0 || i == n) {
			h = (h ^ w) * 0x5851F42D4C957F2DULL;
			w = 0;
		}
	}
	h ^= h >> 32;
	h *= 0x2545F4914F6CDD1DULL;
	h ^= h >> 29;
	return (uint32_t)(h & 0x3FFFFFFFULL);
}

static uint32_t utf8_decode(const uint8_t *s, size_t n, size_t *idx) {
	size_t i = *idx;
	uint32_t c = s[i];
	*idx = i + 1;
	if (c < 0x80) return c;
	int len = 0;
	uint32_t lo = 0x80, hi = 0xBF;
	if (c >= 0xC2 && c <= 0xDF) len = 2;
	else if (c >= 0xE0 && c <= 0xEF) {
		len = 3;
		if (c == 0xE0) lo = 0xA0;
		if (c == 0xED) hi = 0x9F;
	} else if (c >= 0xF0 && c <= 0xF4) {
		len = 4;
		if (c == 0xF0) lo = 0x90;
		if (c == 0xF4) hi = 0x8F;
	}
	if (len == 0 || (size_t)len > n - i) return 0xDC00U + c;
	uint32_t cp = c & (0x7FU >> len);
	for (int k = 1; k < len; k++) {
		uint32_t d = s[i + (size_t)k];
		if (d < lo || d > hi) return 0xDC00U + c;
		cp = (cp << 6) | (d & 0x3FU);
		lo = 0x80;
		hi = 0xBF;
	}
	*idx = i + (size_t)len;
	return cp;
}

static oop string_from_utf8_try(const char *str, size_t n) {
	const uint8_t *s = (const uint8_t *)str;
	size_t count = 0, i = 0;
	uint32_t maxcp = 0;
	while (i < n) {
		uint32_t cp = utf8_decode(s, n, &i);
		if (cp > maxcp) maxcp = cp;
		count++;
	}
	if (maxcp < 256) {
		size_t pad = (8 - (count & 7)) & 7;
		uint64_t slots = (count >> 3) + (pad ? 1 : 0);
		oop r = alloc_raw_try(clsBytestring, F_BYTES + (int32_t)pad, slots, false);
		if (!r) return 0;
		uint8_t *b = bytes_of(r);
		i = 0;
		while (i < n) *b++ = (uint8_t)utf8_decode(s, n, &i);
		if (pad) memset(b, 0, pad);
		return r;
	}
	size_t pad = count & 1;
	uint64_t slots = (count >> 1) + pad;
	oop r = alloc_raw_try(special(SO_WIDESTRING), F_W32 + (int32_t)pad, slots, false);
	if (!r) return 0;
	uint32_t *w = words32_of(r);
	i = 0;
	while (i < n) *w++ = utf8_decode(s, n, &i);
	if (pad) *w = 0;
	return r;
}

static oop string_from_utf8(const char *str, size_t n) {
	oop r = string_from_utf8_try(str, n);
	if (!r) fatal("out of memory decoding string (%zu bytes)", n);
	return r;
}

static char *utf8_bytes_of(oop s, size_t *out_size) {
	if (!is_ptr(s)) {
		*out_size = 0;
		char *e = malloc(1);
		if (e) e[0] = 0;
		return e;
	}
	if (raw_class(s) == clsBytearray) {
		size_t n = byte_size(s);
		*out_size = n;
		char *r = malloc(n + 1);
		if (!r) return NULL;
		if (n) memcpy(r, bytes_of(s), n);
		r[n] = 0;
		return r;
	}
	size_t n = string_size(s);
	uint8_t *r = malloc(n * 4 + 1);
	if (!r) return NULL;
	uint8_t *p = r;
	for (size_t i = 0; i < n; i++) {
		uint32_t c = string_char_at(s, i);
		if (c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF && (c < 0xDC80 || c > 0xDCFF)))
			c = 0xFFFD;
		if (c < 0x80 || (c >= 0xDC80 && c <= 0xDCFF)) {
			*p++ = (uint8_t)(c & 0xFF);
		} else if (c < 0x800) {
			*p++ = (uint8_t)(0xC0 | (c >> 6));
			*p++ = (uint8_t)(0x80 | (c & 0x3F));
		} else if (c < 0x10000) {
			*p++ = (uint8_t)(0xE0 | (c >> 12));
			*p++ = (uint8_t)(0x80 | ((c >> 6) & 0x3F));
			*p++ = (uint8_t)(0x80 | (c & 0x3F));
		} else {
			*p++ = (uint8_t)(0xF0 | (c >> 18));
			*p++ = (uint8_t)(0x80 | ((c >> 12) & 0x3F));
			*p++ = (uint8_t)(0x80 | ((c >> 6) & 0x3F));
			*p++ = (uint8_t)(0x80 | (c & 0x3F));
		}
	}
	*p = 0;
	*out_size = (size_t)(p - r);
	return (char *)r;
}

static char *utf8_cstr_of(oop s) {
	size_t n = 0;
	char *r = utf8_bytes_of(s, &n);
	if (r && strlen(r) != n) { free(r); return NULL; }
	return r;
}

/* --- Image load & snapshot --- */

static void load_image(const char *path) {
	FILE *f = fopen(path, "rb");
	if (!f) fatal("cannot open image %s", path);
	ImageHeader h;
	if (fread(&h, sizeof(h), 1, f) != 1 || memcmp(h.magic, "SAMALTK1", 8) != 0 || h.version != 1)
		fatal("%s is not a Samaltak image", path);
	if (h.heapBytes > maxHeapBytes) fatal("image too large for heap limit");
	fseek(f, (long)h.headerSize, SEEK_SET);
	if (fread(heapLo, 1, (size_t)h.heapBytes, f) != (size_t)h.heapBytes)
		fatal("truncated image %s", path);
	fclose(f);

	uint64_t delta = (uint64_t)(uintptr_t)heapLo - h.base;
	heapTop = heapLo + h.heapBytes;
	uint8_t *p = heapLo;
	while (p < heapTop) {
		oop o = (oop)(uintptr_t)p;
		uint64_t hdr = obj_header(o) & ~(H_GCBITS | H_ESCAPED);
		if (((hdr >> H_FMT_SHIFT) & H_FMT_MASK) == F_FIXVAR) hdr |= H_ESCAPED;
		set_header(o, hdr);
		set_raw_class(o, raw_class(o) + delta);
		if (fmt_has_ptrs(format_of(o))) {
			oop *s = slots_of(o);
			uint32_t n = num_slots(o);
			for (uint32_t i = 0; i < n; i++) {
				if (is_ptr(s[i])) s[i] += delta;
			}
		}
		p += obj_bytes(o);
	}
	specialsOop = h.specials + delta;
	hashSeed = h.hashSeed;
	wordHash = (h.stringHash == 1);

	size_t budget = (size_t)h.heapBytes * 2;
	if (budget < (32ULL << 20)) budget = 32ULL << 20;
	if (budget > maxHeapBytes) budget = maxHeapBytes;
	gcBudgetEnd = heapLo + budget;

	imagePathStr = realpath(path, NULL);
	if (!imagePathStr) imagePathStr = strdup(path);
	refresh_specials();
}

static bool write_snapshot(const char *path) {
	gc_collect();
	for (uint8_t *p = heapLo; p < heapTop; ) {
		oop o = (oop)(uintptr_t)p;
		set_header(o, obj_header(o) & ~H_ESCAPED);
		p += obj_bytes(o);
	}
	ImageHeader h;
	memset(&h, 0, sizeof(h));
	memcpy(h.magic, "SAMALTK1", 8);
	h.version = 1;
	h.headerSize = 64;
	h.heapBytes = (uint64_t)(heapTop - heapLo);
	h.base = (uint64_t)(uintptr_t)heapLo;
	h.specials = specialsOop;
	h.hashSeed = hashSeed;
	h.stringHash = wordHash ? 1 : 0;
	FILE *f = fopen(path, "wb");
	bool ok = false;
	if (f) {
		ok = fwrite(&h, sizeof(h), 1, f) == 1
		  && fwrite(heapLo, 1, (size_t)h.heapBytes, f) == (size_t)h.heapBytes;
		ok = (fclose(f) == 0) && ok;
	}
	for (uint8_t *p = heapLo; p < heapTop; ) {
		oop o = (oop)(uintptr_t)p;
		if (raw_class(o) == clsContext) set_header(o, obj_header(o) | H_ESCAPED);
		p += obj_bytes(o);
	}
	return ok;
}

/* --- Become forward --- */

static void become_forward(oop from, oop to) {
	if (from == to) return;
	deadCtxCount = 0;
	for (uint8_t *p = heapLo; p < heapTop; ) {
		oop o = (oop)(uintptr_t)p;
		if (raw_class(o) == from) set_raw_class(o, to);
		if (fmt_has_ptrs(format_of(o))) {
			oop *s = slots_of(o);
			uint32_t n = num_slots(o);
			for (uint32_t i = 0; i < n; i++) {
				if (s[i] == from) s[i] = to;
			}
		}
		p += obj_bytes(o);
	}
	if (specialsOop == from) specialsOop = to;
	if (activeCtx == from) activeCtx = to;
	if (primResult == from) primResult = to;
	if (resendSelector == from) resendSelector = to;
	if (lastPreempted == from) lastPreempted = to;
	for (int i = 0; i < 8; i++) if (tmpRoots[i] == from) tmpRoots[i] = to;
	for (int32_t i = 0; i < rootCount; i++) if (*rootStack[i] == from) *rootStack[i] = to;
	/* Invalidate FFI bindings on becomeForward */
	for (int32_t i = 0; i < ffiCount; i++) ffiOwners[i] = 0;
	ffiCount = 0;
	ffiSession = 0;
	refresh_specials();
	flush_method_cache();
	if (is_ptr(activeCtx)) primBase = slots_of(activeCtx) + CTX_FIXED + primBaseIndex;
	gcEpoch++;
}

/* --- Scheduler --- */

static inline oop processor(void) { return special(SO_PROCESSOR); }
static inline oop active_process(void) { return load_ref(processor(), SCHED_ACTIVE); }

static int64_t priority_of(oop p) {
	oop v = load_ref(p, PROC_PRIORITY);
	int64_t pr = is_int(v) ? int_val(v) : 1;
	if (pr < 1) pr = 1;
	if (pr > 80) pr = 80;
	return pr;
}

static oop run_list(int64_t pri) {
	return load_ref(load_ref(processor(), SCHED_LISTS), (uint64_t)(pri - 1));
}

static void add_last_link(oop proc, oop list) {
	store_ref(proc, PROC_NEXT, nilOop);
	store_ref(proc, PROC_MYLIST, list);
	oop last = load_ref(list, LL_LAST);
	if (last == nilOop) {
		store_ref(list, LL_FIRST, proc);
	} else {
		store_ref(last, PROC_NEXT, proc);
	}
	store_ref(list, LL_LAST, proc);
}

static oop remove_first_link(oop list) {
	oop first = load_ref(list, LL_FIRST);
	if (first == nilOop) return nilOop;
	oop next = load_ref(first, PROC_NEXT);
	store_ref(list, LL_FIRST, next);
	if (next == nilOop) store_ref(list, LL_LAST, nilOop);
	store_ref(first, PROC_NEXT, nilOop);
	store_ref(first, PROC_MYLIST, nilOop);
	return first;
}

static bool remove_link(oop proc, oop list) {
	oop prev = nilOop;
	oop cur = load_ref(list, LL_FIRST);
	while (cur != nilOop) {
		if (cur == proc) {
			oop next = load_ref(cur, PROC_NEXT);
			if (prev == nilOop) store_ref(list, LL_FIRST, next);
			else store_ref(prev, PROC_NEXT, next);
			if (next == nilOop) store_ref(list, LL_LAST, prev);
			store_ref(cur, PROC_NEXT, nilOop);
			store_ref(cur, PROC_MYLIST, nilOop);
			return true;
		}
		prev = cur;
		cur = load_ref(cur, PROC_NEXT);
	}
	return false;
}

static bool inIdle = false;
static int64_t sliceStartUs = 0;

static void charge_active(void) {
	int64_t now = raw_now_us();
	int64_t dt = now - sliceStartUs;
	sliceStartUs = now;
	if (dt <= 0) return;
	oop proc = active_process();
	oop ct = load_ref(proc, PROC_CPUTIME);
	int64_t cur = is_int(ct) ? int_val(ct) : 0;
	store_ref(proc, PROC_CPUTIME, int_oop(cur + dt));
}

static void transfer_to(oop proc) {
	charge_active();
	mark_ctx_escaped(activeCtx);
	oop old = active_process();
	store_ref(old, PROC_SUSPENDED, activeCtx);
	store_ref(processor(), SCHED_ACTIVE, proc);
	oop ctx = load_ref(proc, PROC_SUSPENDED);
	if (!is_ptr(ctx) || ctx == nilOop) fatal("resuming a process without a context");
	store_ref(proc, PROC_SUSPENDED, nilOop);
	activeCtx = ctx;
	statSwitches++;
}

static void resume_process(oop proc) {
	oop active = active_process();
	if (!inIdle && priority_of(proc) > priority_of(active)) {
		add_last_link(active, run_list(priority_of(active)));
		lastPreempted = active;
		transfer_to(proc);
	} else {
		add_last_link(proc, run_list(priority_of(proc)));
	}
}

static bool is_semaphore(oop s) {
	return is_ptr(s) && s != nilOop && fmt_has_ptrs(format_of(s)) && num_slots(s) > SEM_EXCESS;
}

static void semaphore_signal(oop sem) {
	if (load_ref(sem, LL_FIRST) == nilOop) {
		oop ex = load_ref(sem, SEM_EXCESS);
		int64_t v = is_int(ex) ? int_val(ex) : 0;
		store_ref(sem, SEM_EXCESS, int_oop(v + 1));
	} else {
		resume_process(remove_first_link(sem));
	}
}

static void handle_interrupts(void) {
	if (timerMs >= 0 && now_ms() >= timerMs) {
		timerMs = -1;
		oop s = special(SO_TIMER_SEMAPHORE);
		if (is_semaphore(s)) semaphore_signal(s);
	}
	if (finalizationPending) {
		finalizationPending = false;
		oop s = special(SO_FINALIZATION_SEMAPHORE);
		if (is_semaphore(s)) semaphore_signal(s);
	}
}

static void sleep_us(int64_t us) {
	if (us <= 0) return;
	struct timespec ts;
	ts.tv_sec = (time_t)(us / 1000000);
	ts.tv_nsec = (long)((us % 1000000) * 1000);
	nanosleep(&ts, NULL);
}

static void transfer_to_highest(void) {
	for (;;) {
		oop lists = load_ref(processor(), SCHED_LISTS);
		int64_t top = (int64_t)num_slots(lists);
		for (int64_t i = top - 1; i >= 0; i--) {
			oop l = load_ref(lists, (uint64_t)i);
			if (load_ref(l, LL_FIRST) != nilOop) {
				transfer_to(remove_first_link(l));
				return;
			}
		}
		inIdle = true;
		if (timerMs >= 0) {
			int64_t wait = timerMs * 1000 - now_us();
			if (wait > 0) sleep_us(wait > 50000 ? 50000 : wait);
		} else {
			sleep_us(1000);
		}
		handle_interrupts();
		inIdle = false;
	}
}

static void semaphore_wait(oop sem) {
	oop ex = load_ref(sem, SEM_EXCESS);
	if (is_int(ex) && int_val(ex) > 0) {
		store_ref(sem, SEM_EXCESS, int_oop(int_val(ex) - 1));
		return;
	}
	add_last_link(active_process(), sem);
	transfer_to_highest();
}

static void processor_yield(void) {
	oop active = active_process();
	oop l = run_list(priority_of(active));
	if (load_ref(l, LL_FIRST) == nilOop) return;
	add_last_link(active, l);
	transfer_to(remove_first_link(l));
}

/* --- Method lookup & cache --- */

static int selector_argc(oop aSelector) {
	if (!is_ptr(aSelector) || format_of(aSelector) < F_BYTES) return -1;
	size_t n = byte_size(aSelector);
	const uint8_t *b = bytes_of(aSelector);
	if (n == 0) return 0;
	uint8_t c0 = b[0];
	if (!((c0 >= 'a' && c0 <= 'z') || (c0 >= 'A' && c0 <= 'Z') || c0 == '_')) return 1;
	int c = 0;
	for (size_t i = 0; i < n; i++) if (b[i] == ':') c++;
	return c;
}

static inline int64_t method_prim(oop m) {
	oop p = load_ref(m, CM_PRIMITIVE);
	return is_int(p) ? int_val(p) : 0;
}

static oop lookup_method(oop cls, oop sel) {
	uint32_t h = hash_of(sel);
	for (oop c = cls; is_ptr(c) && c != nilOop; c = load_ref(c, BEH_SUPERCLASS)) {
		oop md = load_ref(c, BEH_METHODDICT);
		if (!is_ptr(md) || md == nilOop) continue;
		oop keys = load_ref(md, MD_KEYS);
		oop vals = load_ref(md, MD_VALUES);
		uint32_t cap = num_slots(keys);
		if (cap == 0 || !is_ptr(vals) || num_slots(vals) < cap) continue;
		uint32_t mask = cap - 1;
		uint32_t i = h & mask;
		for (uint32_t n = 0; n < cap; n++) {
			oop k = load_ref(keys, i);
			if (k == sel) return load_ref(vals, i);
			if (k == nilOop) break;
			i = (i + 1) & mask;
		}
	}
	return 0;
}

static inline uint32_t cache_index(oop cls, oop sel) {
	return (uint32_t)((((cls >> 3) ^ (sel >> 3)) ^ (sel >> 12)) & (CACHE_SIZE - 1));
}

static CacheEntry *fill_cache(oop cls, oop sel) {
	oop m = lookup_method(cls, sel);
	if (!m || !is_ptr(m)) return NULL;
	CacheEntry *e = &cache[cache_index(cls, sel)];
	e->cls = cls;
	e->sel = sel;
	e->method = m;
	oop bc = load_ref(m, CM_BYTECODES);
	oop lits = load_ref(m, CM_LITERALS);
	e->bcs = bytes_of(bc);
	e->lits = slots_of(lits);
	int32_t nargs = (int32_t)int_val(load_ref(m, CM_NUMARGS));
	int32_t ntemps = (int32_t)int_val(load_ref(m, CM_NUMTEMPS));
	int32_t fsize = (int32_t)int_val(load_ref(m, CM_FRAMESIZE));
	if (fsize < nargs + ntemps) fsize = nargs + ntemps;
	e->ntemps = ntemps;
	e->fsize = fsize;
	int64_t p = method_prim(m) & CM_PRIM_MASK;
	PrimFn pf = (p > 0 && p < MAX_PRIM) ? primByNum[p] : NULL;
	e->prim = pf;
	e->qconst = 0;
	e->quick = -1;
	e->nset = 0;
	e->kind = 0;

	if (p == 0 && is_ptr(bc) && format_of(bc) >= F_BYTES) {
		const uint8_t *b = bytes_of(bc);
		size_t sz = byte_size(bc);
		/* Quick getter: pushInstVar i; returnTop */
		if (nargs == 0 && sz == 2 && b[0] >= 0x10 && b[0] <= 0x1F && b[1] == 0x79) {
			e->quick = (int8_t)(b[0] - 0x10);
			e->kind |= K_QUICK;
		} else if (nargs == 0 && sz == 3 && b[0] == 0x81 && b[2] == 0x79 && b[1] < 128) {
			e->quick = (int8_t)b[1];
			e->kind |= K_QUICK;
		}
		/* Quick setter: (pushTemp k; storeInstVarX iv; pop)*; returnSelf */
		if (nargs >= 1 && nargs <= 4 && sz == (size_t)nargs * 4 + 1 && b[sz - 1] == 0x7A) {
			bool ok = true;
			for (int k = 0; k < nargs; k++) {
				if (b[4 * k] != (uint8_t)k || b[4 * k + 1] != 0x85 || b[4 * k + 3] != 0x78)
					ok = false;
			}
			if (ok) {
				for (int k = 0; k < nargs; k++) e->setIvar[k] = b[4 * k + 2];
				e->nset = (uint8_t)nargs;
				e->kind |= K_SETTER;
			}
		}
		/* Quick constant return */
		bool qc = false;
		oop qv = 0;
		if (sz == 1 && b[0] == 0x7A) {
			qc = true; qv = 0;
		} else if (sz == 2 && b[1] == 0x79 && b[0] >= 0x71 && b[0] <= 0x75) {
			qc = true;
			qv = b[0] == 0x71 ? trueOop : (b[0] == 0x72 ? falseOop : (b[0] == 0x73 ? nilOop : int_oop(b[0] - 0x74)));
		} else if (sz == 2 && b[1] == 0x79 && b[0] >= 0x20 && b[0] <= 0x3F
		           && is_ptr(lits) && (uint32_t)(b[0] - 0x20) < num_slots(lits)) {
			qv = load_ref(lits, (uint64_t)(b[0] - 0x20));
			if (qv != 0) qc = true;
		} else if (sz == 4 && b[0] == 0x93 && b[3] == 0x79) {
			int16_t iv = (int16_t)((uint16_t)b[1] | ((uint16_t)b[2] << 8));
			qv = int_oop(iv);
			qc = true;
		}
		if (qc) { e->qconst = qv; e->kind |= K_CONST; }
	}
	if (pf) {
		e->kind |= K_PRIM;
		if (primFlagsByNum[p] & PRIM_LEAF) e->kind |= K_LEAF;
	}
	return e;
}

/* --- Primitive helpers --- */

static inline oop prim_receiver(void) { return primBase[0]; }
static inline oop prim_arg(int i) { return primBase[1 + i]; }
static inline void prim_answer(oop v) { primResult = v; primStatus = PS_OK; }
static inline void prim_answer_bool(bool b) { prim_answer(bool_oop(b)); }
static inline void prim_fail(void) { primStatus = PS_FAIL; primErrorCode = -1; }
static inline void prim_fail_code(int32_t c) { primStatus = PS_FAIL; primErrorCode = c; }
static inline void prim_answer_int(int64_t v) {
	if (int_fits(v)) prim_answer(int_oop(v));
	else prim_fail();
}
static inline void prim_answer_float(double d) { prim_answer(float_oop(d)); }

static inline int64_t active_stackp(void) { return int_val(load_ref(activeCtx, CTX_STACKP)); }
static inline void active_set_stackp(int64_t n) { store_ref(activeCtx, CTX_STACKP, int_oop(n)); }
static inline oop *active_slots(void) { return slots_of(activeCtx) + CTX_FIXED; }
static inline int64_t active_capacity(void) { return (int64_t)num_slots(activeCtx) - CTX_FIXED; }

static void prim_commit(oop res) {
	primBase[0] = res;
	active_set_stackp(active_stackp() - primNargs);
	primNargs = 0;
	primStatus = PS_SWITCHED;
}

static int64_t index_of(oop idx, size_t limit) {
	if (!is_int(idx)) return -1;
	int64_t k = int_val(idx) - 1;
	if (k < 0 || (uint64_t)k >= limit) return -1;
	return k;
}

/* --- Numeric primitives --- */

static void prim_int_add(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_int(int_val(a) + int_val(b));
}
static void prim_int_sub(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_int(int_val(a) - int_val(b));
}
static void prim_int_less(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_bool(int_val(a) < int_val(b));
}
static void prim_int_greater(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_bool(int_val(a) > int_val(b));
}
static void prim_int_lesseq(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_bool(int_val(a) <= int_val(b));
}
static void prim_int_greatereq(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_bool(int_val(a) >= int_val(b));
}
static void prim_int_eq(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_bool(a == b);
}
static void prim_int_noteq(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_bool(a != b);
}
static void prim_int_mul(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t r;
	if (__builtin_mul_overflow(int_val(a), int_val(b), &r)) { prim_fail(); return; }
	prim_answer_int(r);
}
static void prim_int_div(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t x = int_val(a), y = int_val(b);
	if (y == 0 || (x % y) != 0) { prim_fail(); return; }
	prim_answer_int(x / y);
}
static void prim_int_mod(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t x = int_val(a), y = int_val(b);
	if (y == 0) { prim_fail(); return; }
	int64_t r = x % y;
	if (r != 0 && ((r < 0) != (y < 0))) r += y;
	prim_answer_int(r);
}
static void prim_int_floordiv(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t x = int_val(a), y = int_val(b);
	if (y == 0) { prim_fail(); return; }
	int64_t q = x / y;
	if ((x % y) != 0 && ((x < 0) != (y < 0))) q--;
	prim_answer_int(q);
}
static void prim_int_quo(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t y = int_val(b);
	if (y == 0) { prim_fail(); return; }
	prim_answer_int(int_val(a) / y);
}
static void prim_int_bitand(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_int(int_val(a) & int_val(b));
}
static void prim_int_bitor(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_int(int_val(a) | int_val(b));
}
static void prim_int_bitxor(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	prim_answer_int(int_val(a) ^ int_val(b));
}
static void prim_int_bitshift(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t x = int_val(a), y = int_val(b);
	if (y >= 0) {
		if (x == 0) { prim_answer_int(0); return; }
		if (y >= 62) { prim_fail(); return; }
		int64_t r = (int64_t)((uint64_t)x << y);
		if ((r >> y) != x) { prim_fail(); return; }
		prim_answer_int(r);
	} else {
		prim_answer_int(y <= -63 ? (x < 0 ? -1 : 0) : (x >> -y));
	}
}
static void prim_int_rem(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_int(a) || !is_int(b)) { prim_fail(); return; }
	int64_t y = int_val(b);
	if (y == 0) { prim_fail(); return; }
	prim_answer_int(int_val(a) % y);
}
static void prim_int_asfloat(void) {
	oop r = prim_receiver();
	if (!is_int(r)) { prim_fail(); return; }
	prim_answer_float((double)int_val(r));
}

static bool get_float_args(double *x, double *y) {
	oop a = prim_receiver();
	if (!is_float(a) || primNargs < 1) return false;
	oop b = prim_arg(0);
	if (!is_float(b) && !is_int(b)) return false;
	*x = float_val(a);
	*y = is_int(b) ? (double)int_val(b) : float_val(b);
	return true;
}

static void prim_float_add(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_float(x + y); }
static void prim_float_sub(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_float(x - y); }
static void prim_float_less(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_bool(x < y); }
static void prim_float_greater(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_bool(x > y); }
static void prim_float_lesseq(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_bool(x <= y); }
static void prim_float_greatereq(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_bool(x >= y); }
static void prim_float_eq(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_bool(x == y); }
static void prim_float_noteq(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_bool(x != y); }
static void prim_float_mul(void) { double x, y; if (!get_float_args(&x, &y)) { prim_fail(); return; } prim_answer_float(x * y); }
static void prim_float_div(void) {
	double x, y;
	if (!get_float_args(&x, &y) || y == 0.0) { prim_fail(); return; }
	prim_answer_float(x / y);
}
static void prim_float_truncated(void) {
	oop r = prim_receiver();
	if (!is_float(r)) { prim_fail(); return; }
	double t = trunc(float_val(r));
	if (!(t >= -4611686018427387904.0 && t < 4611686018427387904.0)) { prim_fail(); return; }
	prim_answer(int_oop((int64_t)t));
}
static void prim_float_exponent(void) {
	oop r = prim_receiver();
	if (!is_float(r)) { prim_fail(); return; }
	double a = float_val(r);
	if (a == 0.0 || !isfinite(a)) { prim_answer(int_oop(0)); return; }
	prim_answer(int_oop(ilogb(a)));
}
static void prim_float_times_two_power(void) {
	oop r = prim_receiver(), e = prim_arg(0);
	if (!is_float(r) || !is_int(e)) { prim_fail(); return; }
	int64_t n = int_val(e);
	if (n > 100000) n = 100000;
	if (n < -100000) n = -100000;
	prim_answer_float(ldexp(float_val(r), (int)n));
}
static void prim_float_sqrt(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(sqrt(float_val(r))); }
static void prim_float_sin(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(sin(float_val(r))); }
static void prim_float_cos(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(cos(float_val(r))); }
static void prim_float_atan(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(atan(float_val(r))); }
static void prim_float_ln(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(log(float_val(r))); }
static void prim_float_exp(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(exp(float_val(r))); }
static void prim_float_as_ieee(void) {
	oop r = prim_receiver();
	if (!is_float(r)) { prim_fail(); return; }
	uint64_t b = bits_of_double(float_val(r));
	prim_answer(b <= (uint64_t)VM_INT_MAX ? int_oop((int64_t)b) : large_int_from(b, false));
}
static void prim_float_from_ieee(void) {
	uint64_t b = 0;
	if (primNargs < 1 || !u64_of(prim_arg(0), &b)) { prim_fail(); return; }
	prim_answer_float(double_from_bits(b));
}
static void prim_float_abs(void) { oop r = prim_receiver(); if (!is_float(r)) { prim_fail(); return; } prim_answer_float(fabs(float_val(r))); }
static void prim_float_hash(void) {
	oop r = prim_receiver();
	if (!is_float(r)) { prim_fail(); return; }
	double a = float_val(r);
	if (!isfinite(a)) {
		if (isnan(a)) { prim_answer(int_oop(0x7FF8)); return; }
		prim_answer(int_oop(a > 0.0 ? 0x7FF0 : -0x7FF0));
		return;
	}
	if (trunc(a) == a) { prim_fail(); return; }
	uint64_t h = bits_of_double(a);
	h ^= h >> 33;
	h *= 0xFF51AFD7ED558CCDULL;
	h ^= h >> 33;
	h *= 0xC4CEB9FE1A85EC53ULL;
	h ^= h >> 33;
	prim_answer(int_oop((int64_t)(h & 0x3FFFFFFFULL)));
}

static void prim_char_value(void) {
	oop r = prim_receiver();
	if (!is_char(r)) { prim_fail(); return; }
	prim_answer(int_oop(char_val(r)));
}
static void prim_char_from_value(void) {
	oop v = prim_arg(0);
	if (!is_int(v) || int_val(v) < 0 || int_val(v) > (int64_t)CHAR_VALUE_MAX) { prim_fail(); return; }
	prim_answer(char_oop((uint32_t)int_val(v)));
}

/* --- Object & string primitives --- */

static void prim_basic_new(void) {
	int err = 0;
	oop o = instantiate_cls(prim_receiver(), 0, &err);
	if (err != 0) { if (err > 0) prim_fail_code(err); else prim_fail(); return; }
	prim_answer(o);
}
static void prim_basic_new_size(void) {
	oop n = prim_arg(0);
	uint64_t u = 0;
	if (!u64_of(n, &u)) {
		if (!is_ptr(n) || raw_class(n) != special(SO_LARGEPOS)) { prim_fail(); return; }
		u = 0xFFFFFFFFFFFFFFFFULL;
	}
	int err = 0;
	oop o = instantiate_cls(prim_receiver(), u, &err);
	if (err != 0) { if (err > 0) prim_fail_code(err); else prim_fail(); return; }
	prim_answer(o);
}
static void prim_basic_size(void) { prim_answer(int_oop((int64_t)indexable_size(prim_receiver()))); }
static void prim_at(void) {
	oop r = prim_receiver();
	if (!is_ptr(r)) { prim_fail(); return; }
	int64_t k = index_of(prim_arg(0), indexable_size(r));
	if (k < 0) { prim_fail(); return; }
	int32_t f = format_of(r);
	if (fmt_has_ptrs(f)) { prim_answer(load_ref(r, fixed_fields(r) + (uint64_t)k)); return; }
	if (f == F_W64) {
		uint64_t v = slots_of(r)[k];
		prim_answer(v <= (uint64_t)VM_INT_MAX ? int_oop((int64_t)v) : large_int_from(v, false));
		return;
	}
	if (f == 10 || f == 11) { prim_answer(int_oop(words32_of(r)[k])); return; }
	if (f >= F_BYTES) { prim_answer(int_oop(bytes_of(r)[k])); return; }
	prim_fail();
}
static void prim_at_put(void) {
	oop r = prim_receiver();
	if (primNargs < 2 || !is_ptr(r) || is_immutable(r)) { prim_fail(); return; }
	int64_t k = index_of(prim_arg(0), indexable_size(r));
	if (k < 0) { prim_fail(); return; }
	oop v = prim_arg(1);
	int32_t f = format_of(r);
	if (fmt_has_ptrs(f)) {
		store_ref(r, fixed_fields(r) + (uint64_t)k, v);
	} else if (f == F_W64) {
		uint64_t u = 0;
		if (!u64_of(v, &u)) { prim_fail(); return; }
		slots_of(r)[k] = u;
	} else if (f == 10 || f == 11) {
		if (!is_int(v) || int_val(v) < 0 || int_val(v) > 0xFFFFFFFFLL) { prim_fail(); return; }
		words32_of(r)[k] = (uint32_t)int_val(v);
	} else if (f >= F_BYTES) {
		if (!is_int(v) || int_val(v) < 0 || int_val(v) > 255) { prim_fail(); return; }
		bytes_of(r)[k] = (uint8_t)int_val(v);
	} else {
		prim_fail(); return;
	}
	prim_answer(v);
}
static void prim_instvar_at(void) {
	oop r = prim_receiver();
	if (!is_ptr(r) || !fmt_has_ptrs(format_of(r))) { prim_fail(); return; }
	int64_t k = index_of(prim_arg(0), num_slots(r));
	if (k < 0) { prim_fail(); return; }
	prim_answer(load_ref(r, (uint64_t)k));
}
static void prim_instvar_at_put(void) {
	oop r = prim_receiver();
	if (primNargs < 2 || !is_ptr(r) || is_immutable(r) || !fmt_has_ptrs(format_of(r))) { prim_fail(); return; }
	int64_t k = index_of(prim_arg(0), num_slots(r));
	if (k < 0) { prim_fail(); return; }
	oop v = prim_arg(1);
	store_ref(r, (uint64_t)k, v);
	prim_answer(v);
}
static void prim_identity_hash(void) {
	oop r = prim_receiver();
	if (is_ptr(r)) { prim_answer(int_oop(hash_of(r))); return; }
	if (is_int(r)) { prim_answer(r); return; }
	if (is_char(r)) { prim_answer(int_oop(char_val(r))); return; }
	prim_answer(int_oop((int64_t)((r >> 3) & 0x3FFFFFFFULL)));
}
static void prim_class(void) { prim_answer(class_of(primNargs > 0 ? prim_arg(0) : prim_receiver())); }
static void prim_identical(void) { prim_answer_bool(prim_receiver() == prim_arg(0)); }
static void prim_shallow_copy(void) {
	oop r = prim_receiver();
	if (!is_ptr(r)) { prim_answer(r); return; }
	oop c = alloc_obj_try(raw_class(r), format_of(r), num_slots(r));
	if (!c) { prim_fail_code(PRIM_ERR_NO_MEMORY); return; }
	r = prim_receiver();
	memcpy(slots_of(c), slots_of(r), (size_t)num_slots(r) * 8);
	prim_answer(c);
}
static void prim_is_immutable(void) {
	oop r = prim_receiver();
	prim_answer_bool(!is_ptr(r) || is_immutable(r));
}
static void prim_set_immutable(void) {
	oop r = prim_receiver(), v = prim_arg(0);
	if (v != trueOop && v != falseOop) { prim_fail(); return; }
	if (!is_ptr(r)) { if (v == trueOop) prim_answer(trueOop); else prim_fail(); return; }
	bool old = is_immutable(r);
	if (v == trueOop) {
		set_header(r, obj_header(r) | H_IMMUTABLE);
	} else {
		if (old) {
			for (int32_t i = 0; i < ffiCount; i++) ffiOwners[i] = 0;
			ffiCount = 0;
			ffiSession = 0;
		}
		set_header(r, obj_header(r) & ~H_IMMUTABLE);
	}
	prim_answer_bool(old);
}
static void prim_change_class_to(void) {
	oop r = prim_receiver(), c = prim_arg(0);
	if (!is_ptr(r) || !is_ptr(c) || num_slots(c) <= BEH_FORMAT || !is_int(load_ref(c, BEH_FORMAT))) {
		prim_fail(); return;
	}
	int64_t fv = int_val(load_ref(c, BEH_FORMAT));
	int64_t spec = fv >> CLS_SPEC_SHIFT;
	int64_t isize = fv & CLS_INSTSIZE_MASK;
	int32_t f = format_of(r), nf = f;
	if (spec <= 1) {
		if (f > 1 || (int64_t)num_slots(r) != isize) { prim_fail(); return; }
		nf = isize ? 1 : 0;
	} else if (spec <= 4) {
		if (f < 2 || f > 4 || (int64_t)fixed_fields(r) != isize) { prim_fail(); return; }
		nf = (spec == 2 && isize != 0) ? 3 : (int32_t)spec;
	} else if (spec == 9) {
		if (f != 9) { prim_fail(); return; }
	} else if (spec == 10) {
		if (f != 10 && f != 11) { prim_fail(); return; }
	} else if (spec == 16) {
		if (f < 16) { prim_fail(); return; }
	} else {
		prim_fail(); return;
	}
	set_header(r, (obj_header(r) & ~(H_FMT_MASK << H_FMT_SHIFT)) | ((uint64_t)nf << H_FMT_SHIFT));
	set_raw_class(r, c);
	prim_answer(r);
}
static void prim_all_instances(void) {
	gc_collect();
	oop cls = prim_receiver();
	size_t count = 0;
	for (uint8_t *p = heapLo; p < heapTop; ) {
		oop o = (oop)(uintptr_t)p;
		if (raw_class(o) == cls) count++;
		p += obj_bytes(o);
	}
	oop a = alloc_obj(clsArray, F_VAR, count);
	cls = prim_receiver();
	size_t idx = 0;
	for (uint8_t *p = heapLo; p < heapTop && idx < count; ) {
		oop o = (oop)(uintptr_t)p;
		if (raw_class(o) == cls && o != a) store_ref(a, idx++, o);
		p += obj_bytes(o);
	}
	prim_answer(a);
}
static void prim_become_forward(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_ptr(a) || !is_ptr(b) || a == nilOop) { prim_fail(); return; }
	gc_collect();
	become_forward(prim_receiver(), prim_arg(0));
	prim_answer(prim_receiver());
}
static void prim_special_objects_array(void) { prim_answer(specialsOop); }

static void prim_string_at(void) {
	oop r = prim_receiver();
	if (!is_string_like(r)) { prim_fail(); return; }
	int64_t k = index_of(prim_arg(0), string_size(r));
	if (k < 0) { prim_fail(); return; }
	prim_answer(char_oop(string_char_at(r, (size_t)k)));
}
static void prim_string_at_put(void) {
	oop r = prim_receiver();
	if (primNargs < 2 || !is_string_like(r) || is_immutable(r)) { prim_fail(); return; }
	int64_t k = index_of(prim_arg(0), string_size(r));
	if (k < 0) { prim_fail(); return; }
	oop c = prim_arg(1);
	if (!is_char(c)) { prim_fail(); return; }
	uint32_t cv = char_val(c);
	if (format_of(r) >= F_BYTES) {
		if (cv > 255) { prim_fail(); return; }
		bytes_of(r)[k] = (uint8_t)cv;
	} else {
		words32_of(r)[k] = cv;
	}
	prim_answer(c);
}
static void prim_string_hash(void) {
	oop s = primNargs > 0 ? prim_arg(0) : prim_receiver();
	if (!is_string_like(s)) { prim_fail(); return; }
	prim_answer(int_oop(string_hash(s)));
}
static void prim_string_compare(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_string_like(a) || !is_string_like(b)) { prim_fail(); return; }
	size_t na = string_size(a), nb = string_size(b), n = na < nb ? na : nb;
	for (size_t i = 0; i < n; i++) {
		uint32_t x = string_char_at(a, i), y = string_char_at(b, i);
		if (x != y) { prim_answer(int_oop(x < y ? -1 : 1)); return; }
	}
	prim_answer(int_oop(na < nb ? -1 : (na > nb ? 1 : 0)));
}
static inline bool is_byte_string(oop o) {
	return is_ptr(o) && (raw_class(o) == clsBytestring || raw_class(o) == special(SO_BYTESYMBOL));
}
static inline int to_lower_byte(int c) {
	return ((c >= 65 && c <= 90) || (c >= 192 && c <= 222 && c != 215)) ? c + 32 : c;
}
static inline int to_upper_byte(int c) {
	return ((c >= 97 && c <= 122) || (c >= 224 && c <= 254 && c != 247)) ? c - 32 : c;
}
static void prim_string_ci_compare(void) {
	oop a = prim_receiver(), b = prim_arg(0);
	if (!is_byte_string(a) || !is_byte_string(b)) { prim_fail(); return; }
	size_t na = byte_size(a), nb = byte_size(b), n = na < nb ? na : nb;
	const uint8_t *pa = bytes_of(a), *pb = bytes_of(b);
	for (size_t i = 0; i < n; i++) {
		int x = pa[i], y = pb[i];
		if (x != y) {
			x = to_lower_byte(x); y = to_lower_byte(y);
			if (x != y) { prim_answer(int_oop(x < y ? -1 : 1)); return; }
		}
	}
	prim_answer(int_oop(na < nb ? -1 : (na > nb ? 1 : 0)));
}
static void convert_case(bool upper) {
	oop r = prim_receiver();
	if (!is_byte_string(r)) { prim_fail(); return; }
	size_t n = byte_size(r);
	oop s = alloc_bytes(clsBytestring, n);
	r = prim_receiver();
	const uint8_t *a = bytes_of(r);
	uint8_t *b = bytes_of(s);
	for (size_t i = 0; i < n; i++) {
		int c = a[i];
		if (upper) {
			if (c == 255) { prim_fail(); return; }
			c = to_upper_byte(c);
		} else {
			c = to_lower_byte(c);
		}
		b[i] = (uint8_t)c;
	}
	prim_answer(s);
}
static void prim_string_upper(void) { convert_case(true); }
static void prim_string_lower(void) { convert_case(false); }

static void prim_string_index_of(void) {
	oop r = prim_receiver(), c = prim_arg(0), s = prim_arg(1);
	if (primNargs != 2 || !is_string_like(r) || !is_char(c) || !is_int(s) || int_val(s) < 1) {
		prim_fail(); return;
	}
	uint32_t v = char_val(c);
	size_t start = (size_t)(int_val(s) - 1);
	if (format_of(r) >= F_BYTES) {
		size_t n = byte_size(r);
		if (v < 256 && start < n) {
			const uint8_t *p = bytes_of(r);
			const uint8_t *found = memchr(p + start, (int)v, n - start);
			if (found) { prim_answer(int_oop((int64_t)(found - p) + 1)); return; }
		}
	} else {
		size_t n = word32_size(r);
		const uint32_t *w = words32_of(r);
		for (size_t i = start; i < n; i++) {
			if (w[i] == v) { prim_answer(int_oop((int64_t)i + 1)); return; }
		}
	}
	prim_answer(int_oop(0));
}
static void prim_string_index_of_sub(void) {
	oop r = prim_receiver(), p = prim_arg(0), s = prim_arg(1);
	if (primNargs != 2 || !is_string_like(r) || !is_kind_of_string(p) || !is_int(s) || int_val(s) < 1) {
		prim_fail(); return;
	}
	int64_t n = (int64_t)string_size(r), m = (int64_t)string_size(p);
	if (m == 0) { prim_answer(s); return; }
	int64_t start = int_val(s) - 1;
	if (start > n - m) { prim_answer(int_oop(0)); return; }
	if (format_of(r) >= F_BYTES && format_of(p) >= F_BYTES) {
		const uint8_t *hb = bytes_of(r), *nb = bytes_of(p);
		uint8_t first = nb[0];
		for (int64_t i = start; i <= n - m; i++) {
			const uint8_t *f = memchr(hb + i, first, (size_t)(n - m - i + 1));
			if (!f) break;
			i = (int64_t)(f - hb);
			if (m == 1 || memcmp(f + 1, nb + 1, (size_t)(m - 1)) == 0) {
				prim_answer(int_oop(i + 1)); return;
			}
		}
		prim_answer(int_oop(0)); return;
	}
	for (int64_t i = start; i <= n - m; i++) {
		int64_t k = 0;
		while (k < m && string_char_at(r, (size_t)(i + k)) == string_char_at(p, (size_t)k)) k++;
		if (k == m) { prim_answer(int_oop(i + 1)); return; }
	}
	prim_answer(int_oop(0));
}

static int element_kind(oop o) {
	int32_t f = format_of(o);
	if (fmt_has_ptrs(f)) return 1;
	if (f == F_W64) return 2;
	if (f == 10 || f == 11) return 3;
	if (f >= F_BYTES) return 4;
	return 0;
}
static void prim_replace_from_to(void) {
	if (primNargs < 4) { prim_fail(); return; }
	oop r = prim_receiver(), so = prim_arg(0), eo = prim_arg(1), src = prim_arg(2), ro = prim_arg(3);
	if (!is_ptr(r) || !is_ptr(src) || is_immutable(r) || !is_int(so) || !is_int(eo) || !is_int(ro)) {
		prim_fail(); return;
	}
	int kind = element_kind(r);
	if (kind == 0 || kind != element_kind(src)) { prim_fail(); return; }
	int64_t start = int_val(so), stop = int_val(eo), rstart = int_val(ro);
	int64_t n = stop - start + 1;
	if (n == 0 && start >= 1) { prim_answer(r); return; }
	if (start < 1 || n < 0 || stop > (int64_t)indexable_size(r)
	    || rstart < 1 || rstart + n - 1 > (int64_t)indexable_size(src)) {
		prim_fail(); return;
	}
	if (kind == 1) {
		memmove(slots_of(r) + fixed_fields(r) + start - 1,
		        slots_of(src) + fixed_fields(src) + rstart - 1, (size_t)n * 8);
	} else if (kind == 2) {
		memmove(slots_of(r) + start - 1, slots_of(src) + rstart - 1, (size_t)n * 8);
	} else if (kind == 3) {
		memmove(words32_of(r) + start - 1, words32_of(src) + rstart - 1, (size_t)n * 4);
	} else {
		memmove(bytes_of(r) + start - 1, bytes_of(src) + rstart - 1, (size_t)n);
	}
	prim_answer(r);
}

static uint8_t *byte_ptr(size_t width, bool is_put) {
	oop r = prim_receiver();
	if (!is_ptr(r) || (is_put && is_immutable(r))) return NULL;
	int32_t f = format_of(r);
	size_t n = (f >= F_BYTES) ? byte_size(r)
	         : ((f == 10 || f == 11) ? word32_size(r) * 4
	         : (f == F_W64 ? (size_t)num_slots(r) * 8 : 0));
	oop i = prim_arg(0);
	if (!is_int(i) || int_val(i) < 1 || (uint64_t)(int_val(i) - 1) + width > n) return NULL;
	return bytes_of(r) + (int_val(i) - 1);
}
static void prim_bytes_u16_at(void) {
	uint8_t *p = byte_ptr(2, false);
	if (!p) { prim_fail(); return; }
	uint16_t v; memcpy(&v, p, 2);
	prim_answer(int_oop(v));
}
static void prim_bytes_u32_at(void) {
	uint8_t *p = byte_ptr(4, false);
	if (!p) { prim_fail(); return; }
	uint32_t v; memcpy(&v, p, 4);
	prim_answer(int_oop(v));
}
static void prim_bytes_i16_at(void) {
	uint8_t *p = byte_ptr(2, false);
	if (!p) { prim_fail(); return; }
	int16_t v; memcpy(&v, p, 2);
	prim_answer(int_oop(v));
}
static void prim_bytes_f32_at(void) {
	uint8_t *p = byte_ptr(4, false);
	if (!p) { prim_fail(); return; }
	float v; memcpy(&v, p, 4);
	prim_answer_float((double)v);
}
static void prim_bytes_f32_at_put(void) {
	uint8_t *p = byte_ptr(4, true);
	if (!p || primNargs < 2) { prim_fail(); return; }
	oop v = prim_arg(1);
	if (!is_float(v) && !is_int(v)) { prim_fail(); return; }
	float fv = (float)(is_int(v) ? (double)int_val(v) : float_val(v));
	memcpy(p, &fv, 4);
	prim_answer(v);
}
static void prim_bytes_u32_at_put(void) {
	uint8_t *p = byte_ptr(4, true);
	if (!p || primNargs < 2) { prim_fail(); return; }
	oop v = prim_arg(1);
	if (!is_int(v) || int_val(v) < 0 || int_val(v) > 0xFFFFFFFFLL) { prim_fail(); return; }
	uint32_t uv = (uint32_t)int_val(v);
	memcpy(p, &uv, 4);
	prim_answer(v);
}
static void prim_bytes_f64_at(void) {
	uint8_t *p = byte_ptr(8, false);
	if (!p) { prim_fail(); return; }
	double v; memcpy(&v, p, 8);
	prim_answer_float(v);
}
static void prim_bytes_f64_at_put(void) {
	uint8_t *p = byte_ptr(8, true);
	if (!p || primNargs < 2) { prim_fail(); return; }
	oop v = prim_arg(1);
	if (!is_float(v) && !is_int(v)) { prim_fail(); return; }
	double dv = is_int(v) ? (double)int_val(v) : float_val(v);
	memcpy(p, &dv, 8);
	prim_answer(v);
}
static void prim_bytes_u16be_at(void) {
	uint8_t *p = byte_ptr(2, false);
	if (!p) { prim_fail(); return; }
	prim_answer(int_oop(((int64_t)p[0] << 8) | p[1]));
}
static void prim_bytes_i16be_at(void) {
	uint8_t *p = byte_ptr(2, false);
	if (!p) { prim_fail(); return; }
	prim_answer(int_oop((int16_t)(((uint16_t)p[0] << 8) | p[1])));
}
static void prim_bytes_u32be_at(void) {
	uint8_t *p = byte_ptr(4, false);
	if (!p) { prim_fail(); return; }
	uint64_t v = ((uint64_t)p[0] << 24) | ((uint64_t)p[1] << 16) | ((uint64_t)p[2] << 8) | p[3];
	prim_answer(int_oop((int64_t)v));
}

/* --- Control, context, process, system primitives --- */

static void prim_perform(void) {
	int32_t n = primNargs - 1;
	if (n < 0) { prim_fail(); return; }
	oop s = primBase[1];
	if (selector_argc(s) != n) { prim_fail(); return; }
	memmove(&primBase[1], &primBase[2], (size_t)n * sizeof(oop));
	active_set_stackp(active_stackp() - 1);
	resendSelector = s;
	resendArgc = n;
	primStatus = PS_RESEND;
}
static void prim_perform_with_args(void) {
	if (primNargs != 2) { prim_fail(); return; }
	oop s = primBase[1], arr = primBase[2];
	if (!is_ptr(arr) || raw_class(arr) != clsArray) { prim_fail(); return; }
	int32_t n = (int32_t)num_slots(arr);
	int64_t bi = primBase - active_slots();
	if (selector_argc(s) != n || bi + 1 + n > active_capacity()) { prim_fail(); return; }
	oop *as = slots_of(arr);
	for (int32_t i = 0; i < n; i++) primBase[1 + i] = as[i];
	active_set_stackp(bi + 1 + n);
	resendSelector = s;
	resendArgc = n;
	primStatus = PS_RESEND;
}

static void activate_block(int32_t nargs, bool from_array) {
	int64_t base = active_stackp() - 1 - (from_array ? 1 : nargs);
	oop cl = active_slots()[base];
	oop arr = from_array ? active_slots()[base + 1] : 0;
	int32_t count = from_array ? (int32_t)num_slots(arr) : nargs;
	int32_t ntemps = (int32_t)int_val(load_ref(cl, BC_NUMTEMPS));
	int32_t fsize = (int32_t)int_val(load_ref(cl, BC_FRAMESIZE));
	if (fsize < count + ntemps) fsize = count + ntemps;

	oop clRoot = cl, arrRoot = arr;
	push_root(&clRoot);
	push_root(&arrRoot);
	oop ctx = alloc_context((uint32_t)(fsize + CTX_SLACK));
	pop_root();
	pop_root();
	cl = clRoot;
	arr = arrRoot;

	oop outer = load_ref(cl, BC_OUTER);
	oop *cs = slots_of(ctx);
	cs[CTX_SENDER]   = activeCtx;
	cs[CTX_PC]       = load_ref(cl, BC_STARTPC);
	cs[CTX_STACKP]   = int_oop(count + ntemps);
	cs[CTX_METHOD]   = load_ref(outer, CTX_METHOD);
	cs[CTX_CLOSURE]  = cl;
	cs[CTX_RECEIVER] = load_ref(outer, CTX_RECEIVER);
	oop *src = from_array ? slots_of(arr) : (active_slots() + base + 1);
	for (int32_t i = 0; i < count; i++) cs[CTX_FIXED + i] = src[i];
	active_set_stackp(base);
	activeCtx = ctx;
	primStatus = PS_SWITCHED;
}

static void prim_closure_value(void) {
	oop b = prim_receiver();
	if (!is_ptr(b) || raw_class(b) != clsBlock || load_ref(b, BC_NUMARGS) != int_oop(primNargs)) {
		prim_fail(); return;
	}
	activate_block(primNargs, false);
}
static void prim_closure_value_args(void) {
	oop b = prim_receiver(), a = prim_arg(0);
	if (!is_ptr(b) || raw_class(b) != clsBlock || !is_ptr(a) || raw_class(a) != clsArray
	    || load_ref(b, BC_NUMARGS) != int_oop((int64_t)num_slots(a))) {
		prim_fail(); return;
	}
	activate_block(0, true);
}

static void prim_always_fail(void) { prim_fail(); }

static oop sender_with_marker(oop c, int64_t marker, oop stop) {
	oop x = load_ref(c, CTX_SENDER);
	while (is_ptr(x) && x != nilOop && x != stop) {
		if (load_ref(x, CTX_CLOSURE) == nilOop
		    && (method_prim(load_ref(x, CTX_METHOD)) & CM_PRIM_MASK) == marker)
			return x;
		x = load_ref(x, CTX_SENDER);
	}
	return nilOop;
}
static void prim_find_unwind(void) {
	oop r = prim_receiver();
	if (!is_ptr(r) || raw_class(r) != clsContext) { prim_fail(); return; }
	prim_answer(sender_with_marker(r, PRIM_ENSURE_MARKER, prim_arg(0)));
}
static void prim_next_handler(void) {
	oop r = prim_receiver();
	if (!is_ptr(r) || raw_class(r) != clsContext) { prim_fail(); return; }
	prim_answer(sender_with_marker(r, PRIM_ONDO_MARKER, nilOop));
}

static void prim_process_resume(void) {
	oop p = prim_receiver();
	if (!is_ptr(p) || raw_class(p) != special(SO_PROCESS)) { prim_fail(); return; }
	oop ctx = load_ref(p, PROC_SUSPENDED);
	if (!is_ptr(ctx) || ctx == nilOop || raw_class(ctx) != clsContext
	    || load_ref(p, PROC_MYLIST) != nilOop || p == active_process()) {
		prim_fail(); return;
	}
	prim_commit(p);
	resume_process(p);
}
static void prim_process_suspend(void) {
	oop p = prim_receiver();
	if (!is_ptr(p) || raw_class(p) != special(SO_PROCESS)) { prim_fail(); return; }
	if (p == active_process()) {
		prim_commit(nilOop);
		transfer_to_highest();
		return;
	}
	oop l = load_ref(p, PROC_MYLIST);
	if (l == nilOop || !remove_link(p, l)) { prim_fail(); return; }
	prim_answer(l);
}
static void prim_processor_yield(void) {
	prim_commit(prim_receiver());
	processor_yield();
}
static void prim_semaphore_signal(void) {
	oop s = prim_receiver();
	if (!is_ptr(s) || num_slots(s) <= SEM_EXCESS) { prim_fail(); return; }
	prim_commit(s);
	semaphore_signal(s);
}
static void prim_semaphore_wait(void) {
	oop s = prim_receiver();
	if (!is_ptr(s) || num_slots(s) <= SEM_EXCESS) { prim_fail(); return; }
	prim_commit(s);
	semaphore_wait(s);
}
static void prim_last_preempted(void) { prim_answer(lastPreempted ? lastPreempted : nilOop); }
static void prim_relinquish(void) {
	oop us = prim_arg(0);
	if (!is_int(us)) { prim_fail(); return; }
	int64_t w = int_val(us);
	if (timerMs >= 0) {
		int64_t rem = timerMs * 1000 - now_us();
		if (rem < w) w = rem;
	}
	prim_commit(prim_receiver());
	charge_active();
	if (w > 0) sleep_us(w);
	sliceStartUs = raw_now_us();
	handle_interrupts();
}
static void prim_signal_at_ms(void) {
	if (primNargs < 2 || !is_int(prim_arg(1))) { prim_fail(); return; }
	oop s = prim_arg(0);
	if (is_ptr(s) && s != nilOop && num_slots(s) > SEM_EXCESS) {
		store_ref(specialsOop, SO_TIMER_SEMAPHORE, s);
		timerMs = int_val(prim_arg(1));
	} else {
		store_ref(specialsOop, SO_TIMER_SEMAPHORE, nilOop);
		timerMs = -1;
	}
	prim_answer(prim_receiver());
}
static void prim_time_slice(void) {
	if (primNargs < 1 || !is_int(prim_arg(0)) || int_val(prim_arg(0)) < 0) { prim_fail(); return; }
	timeSliceUs = int_val(prim_arg(0));
	prim_answer(prim_receiver());
}
static void prim_sampler_noop(void) {
	if (primNargs < 2 || !is_int(prim_arg(0)) || !is_int(prim_arg(1))) { prim_fail(); return; }
	prim_answer(prim_receiver());
}
static void prim_alloc_sample_info(void) {
	oop a = alloc_obj(clsArray, F_VAR, 2);
	store_ref(a, 0, nilOop);
	store_ref(a, 1, int_oop(0));
	prim_answer(a);
}
static void prim_alloc_sample_take(void) { prim_answer(nilOop); }
static void prim_sampler_tick_take(void) { prim_answer_bool(false); }
static void prim_process_cpu_time(void) {
	oop p = prim_receiver();
	if (!is_ptr(p) || num_slots(p) <= PROC_CPUTIME) { prim_fail(); return; }
	oop ct = load_ref(p, PROC_CPUTIME);
	prim_answer(int_oop(is_int(ct) ? int_val(ct) : 0));
}
static void prim_stack_limit(void) {
	if (primNargs > 0 && (!is_int(prim_arg(0)) || int_val(prim_arg(0)) < 0)) { prim_fail(); return; }
	int64_t old = stackLimit;
	if (primNargs > 0) stackLimit = int_val(prim_arg(0));
	prim_answer(int_oop(old));
}

static bool ffi_can_try_owner(oop owner);

static void prim_try_primitive(void) {
	if (primNargs != 3) { prim_fail(); return; }
	oop idx = prim_arg(0), rcv = prim_arg(1), arr = prim_arg(2);
	oop failed = special(SO_SEL_PRIMITIVEFAILED);
	if (!is_int(idx) || !is_ptr(arr) || raw_class(arr) != clsArray) { prim_fail(); return; }
	int64_t pnum = int_val(idx);
	PrimFn fn = (pnum > 0 && pnum < MAX_PRIM) ? primByNum[pnum] : NULL;
	int64_t bi = active_stackp() - 4;
	uint32_t n = num_slots(arr);
	bool tryable = fn != NULL && (primFlagsByNum[pnum] & PRIM_TRYABLE) != 0;
	if (tryable && (pnum == 264 || pnum == 265)) tryable = ffi_can_try_owner(rcv);
	if (!tryable || bi + 1 + (int64_t)n > active_capacity()) {
		prim_answer(failed);
		return;
	}
	oop *b = active_slots() + bi;
	b[0] = b[2];
	oop *as = slots_of(arr);
	for (uint32_t i = 0; i < n; i++) b[1 + i] = as[i];
	active_set_stackp(bi + 1 + n);
	primNargs = (int32_t)n;
	primBaseIndex = bi;
	primBase = b;
	primStatus = PS_NONE;
	fn();
	oop res = (primStatus == PS_OK) ? primResult : special(SO_SEL_PRIMITIVEFAILED);
	primResult = nilOop;
	active_slots()[bi] = res;
	active_set_stackp(bi + 1);
	primNargs = 0;
	primStatus = PS_SWITCHED;
}

static void prim_ms_clock(void) { prim_answer(int_oop(now_ms())); }
static void prim_us_clock(void) { prim_answer(int_oop(now_us())); }
static void prim_quit(void) {
	oop c = prim_arg(0);
	int status = is_int(c) ? (int)int_val(c) : 0;
	fflush(stdout);
	fflush(stderr);
	exit(status);
}
static void prim_snapshot(void) {
	oop pathOop = prim_arg(0);
	if (!is_kind_of_string(pathOop)) { prim_fail(); return; }
	char *path = utf8_cstr_of(pathOop);
	if (!path) { prim_fail_code(PRIM_ERR_NO_MEMORY); return; }
	prim_commit(trueOop);
	store_ref(active_process(), PROC_SUSPENDED, activeCtx);
	bool ok = write_snapshot(path);
	free(path);
	store_ref(active_process(), PROC_SUSPENDED, nilOop);
	slots_of(activeCtx)[CTX_FIXED + active_stackp() - 1] = ok ? falseOop : nilOop;
}
static void prim_gc(void) {
	gc_collect();
	prim_answer(int_oop((int64_t)(heapEnd - heapTop)));
}
static void prim_scavenge(void) {
	gc_collect();
	prim_answer(int_oop((int64_t)(gcBudgetEnd - heapTop)));
}
static void prim_release_memory(void) {
	gc_collect();
	prim_answer(prim_receiver());
}
static void prim_vm_stats(void) {
	int64_t v[46];
	memset(v, 0, sizeof(v));
	v[0] = (int64_t)statGCs;
	v[1] = (int64_t)statGCs;
	v[2] = (int64_t)statGCUs;
	v[3] = (int64_t)statGCUs;
	v[4] = (int64_t)(heapTop - heapLo);
	v[5] = (int64_t)(gcBudgetEnd - heapLo);
	v[6] = (int64_t)edenBytes;
	v[7] = (int64_t)statAllocated;
	v[9] = (int64_t)statSwitches;
	v[11] = (int64_t)statWeakCleared;
	oop a = alloc_obj(clsArray, F_VAR, 46);
	oop *s = slots_of(a);
	for (int i = 0; i < 46; i++) s[i] = int_oop(v[i]);
	prim_answer(a);
}
static void prim_flush_cache(void) { flush_method_cache(); prim_answer(prim_receiver()); }
static void prim_flush_cache_sel(void) { flush_method_cache(); prim_answer(prim_receiver()); }
static void prim_vm_arguments(void) {
	int n = vmArgc - vmArgsStart;
	if (n < 0) n = 0;
	oop a = alloc_obj(clsArray, F_VAR, (uint64_t)n);
	push_root(&a);
	for (int i = 0; i < n; i++) {
		const char *arg = vmArgv[vmArgsStart + i];
		oop s = string_from_utf8(arg, strlen(arg));
		store_ref(a, (uint64_t)i, s);
	}
	pop_root();
	prim_answer(a);
}
static void prim_image_path(void) {
	const char *p = imagePathStr ? imagePathStr : "";
	prim_answer(string_from_utf8(p, strlen(p)));
}
static void prim_vm_banner(void) {
	const char *b = "Samaltak Boot VM";
	prim_answer(string_from_utf8(b, strlen(b)));
}
static void prim_primitive_names(void) {
	int max = 0;
	for (int i = 1; i < MAX_PRIM; i++) if (primNameByNum[i]) max = i;
	oop a = alloc_obj(clsArray, F_VAR, (uint64_t)max);
	push_root(&a);
	for (int i = 1; i <= max; i++) {
		if (primNameByNum[i]) {
			oop s = string_from_utf8(primNameByNum[i], strlen(primNameByNum[i]));
			store_ref(a, (uint64_t)(i - 1), s);
		}
	}
	pop_root();
	prim_answer(a);
}

/* --- Built-in FFI & POSIX Platform --- */

static void pf_set_error(const char *fmt, ...) {
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(lastErrorBuf, sizeof(lastErrorBuf), fmt, ap);
	va_end(ap);
}

static void pf_fail_os(const char *what, const char *path, int err) {
	if (path) pf_set_error("%s %s: %s", what, path, strerror(err));
	else pf_set_error("%s: %s", what, strerror(err));
}

static uint64_t random_u64(void) {
	uint64_t v = 0;
	int fd = open("/dev/urandom", O_RDONLY);
	if (fd >= 0) {
		ssize_t r = read(fd, &v, sizeof(v));
		close(fd);
		if (r == (ssize_t)sizeof(v) && v != 0) return v;
	}
	v = (uint64_t)raw_now_us() ^ ((uint64_t)getpid() << 32) ^ 0x9E3779B97F4A7C15ULL;
	return v ? v : 1;
}

static char *copy_counted_cstr(const uint8_t *bytes, uint64_t n) {
	if (!bytes && n != 0) return NULL;
	if (n > 0 && memchr(bytes, 0, (size_t)n) != NULL) return NULL;
	char *s = malloc((size_t)n + 1);
	if (!s) return NULL;
	if (n > 0) memcpy(s, bytes, (size_t)n);
	s[n] = 0;
	return s;
}

static void finite_float_decimal(double a, char *out) {
	char buf[40], digits[24];
	int lo = 1, hi = 17;
	while (lo < hi) {
		int mid = (lo + hi) / 2;
		snprintf(buf, sizeof(buf), "%.*e", mid - 1, a);
		if (strtod(buf, NULL) == a) hi = mid; else lo = mid + 1;
	}
	snprintf(buf, sizeof(buf), "%.*e", lo - 1, a);
	bool neg = buf[0] == '-';
	const char *s = neg ? buf + 1 : buf;
	int nd = 0;
	while (*s && *s != 'e') {
		if (*s != '.') digits[nd++] = *s;
		s++;
	}
	while (nd > 1 && digits[nd - 1] == '0') nd--;
	digits[nd] = 0;
	int exp = atoi(s + 1);
	char *o = out;
	if (neg) *o++ = '-';
	if (exp >= -5 && exp < 16) {
		if (exp < 0) {
			*o++ = '0'; *o++ = '.';
			for (int i = 1; i < -exp; i++) *o++ = '0';
			for (int i = 0; i < nd; i++) *o++ = digits[i];
		} else {
			for (int i = 0; i <= exp; i++) *o++ = (i < nd) ? digits[i] : '0';
			*o++ = '.';
			if (nd > exp + 1) {
				for (int i = exp + 1; i < nd; i++) *o++ = digits[i];
			} else {
				*o++ = '0';
			}
		}
		*o = 0;
	} else {
		*o++ = digits[0]; *o++ = '.';
		if (nd > 1) {
			for (int i = 1; i < nd; i++) *o++ = digits[i];
		} else {
			*o++ = '0';
		}
		snprintf(o, 16, "e%d", exp);
	}
}

/* FFI owned output rows */
static FFIOwnedRow *owned_row(uint64_t ticket) {
	for (int i = 0; i < FFI_OWNED_LIMIT; i++)
		if (ownedRows[i].ticket == ticket) return &ownedRows[i];
	return NULL;
}
static void owned_clear(FFIOwnedRow *row) {
	free(row->bytes);
	ownedReserved -= row->capacity;
	memset(row, 0, sizeof(*row));
}

/* Platform owned names */
static PFOwnedNames *pf_names_room(uint8_t *receipt, uint64_t cap) {
	if (cap != 12) return NULL;
	for (int i = 0; i < 12; i++) if (receipt[i] != 0) return NULL;
	if (pfNamesSession == 0) {
		pfNamesSession = random_u64() & 0x3FFFFFFFFFFFFFFFULL;
		if (pfNamesSession == 0) pfNamesSession = 1;
	}
	for (int i = 0; i < PF_OWNED_NAMES; i++)
		if (pfOwnedNames[i].ticket == 0) return &pfOwnedNames[i];
	pf_set_error("too many outstanding file name results");
	return NULL;
}
static void pf_names_publish(PFOwnedNames *row, char **names, uint32_t count, uint8_t *out) {
	pfNamesSerial++;
	if (pfNamesSerial == pfNamesSession) pfNamesSerial++;
	uint64_t ticket = pfNamesSession ^ pfNamesSerial;
	row->ticket = ticket;
	row->count = count;
	row->names = names;
	for (int i = 0; i < 4; i++) out[8 + i] = (uint8_t)(count >> (8 * i));
	for (int i = 0; i < 8; i++) out[i] = (uint8_t)(ticket >> (8 * i));
}
static PFOwnedNames *pf_names_find(uint64_t ticket) {
	if (ticket == 0) return NULL;
	for (int i = 0; i < PF_OWNED_NAMES; i++)
		if (pfOwnedNames[i].ticket == ticket) return &pfOwnedNames[i];
	return NULL;
}

/* Process launch wire decoder */
static char **decode_argv(const uint8_t *bytes, uint64_t n, char **storage_out) {
	*storage_out = NULL;
	if (!bytes || n < 4 || n > 0x7FFFFFFF8ULL) { pf_set_error("invalid process record"); return NULL; }
	const uint8_t *p = bytes;
	uint64_t rem = n;
	uint32_t count = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
	p += 4; rem -= 4;
	if (count == 0 || count == 0xFFFFFFFFU || (uint64_t)count > (rem >> 2)) {
		pf_set_error("invalid process record"); return NULL;
	}
	char *storage = malloc((size_t)n + 1);
	char **argv = malloc(((size_t)count + 1) * sizeof(char *));
	if (!storage || !argv) { free(storage); free(argv); pf_set_error("out of memory"); return NULL; }
	char *dst = storage;
	for (uint32_t i = 0; i < count; i++) {
		if (rem < 4) { free(storage); free(argv); pf_set_error("invalid process record"); return NULL; }
		uint32_t len = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
		p += 4; rem -= 4;
		if (len == 0xFFFFFFFFU || len > rem || (len > 0 && memchr(p, 0, len) != NULL)) {
			free(storage); free(argv); pf_set_error("invalid process record"); return NULL;
		}
		argv[i] = dst;
		if (len > 0) memcpy(dst, p, len);
		dst[len] = 0;
		dst += len + 1;
		p += len; rem -= len;
	}
	if (rem != 0 || argv[0][0] == 0) {
		free(storage); free(argv); pf_set_error("invalid process record"); return NULL;
	}
	argv[count] = NULL;
	*storage_out = storage;
	return argv;
}

/* FFI marshalling helpers */
static bool ffi_is_array(oop o, uint32_t n) {
	return is_ptr(o) && raw_class(o) == clsArray && format_of(o) == F_VAR && num_slots(o) == n;
}
static bool ffi_is_bytearray(oop o) {
	return is_ptr(o) && raw_class(o) == clsBytearray && format_of(o) >= F_BYTES;
}
static bool ffi_borrow(oop slice, uint8_t **ptr_out, uint64_t *len_out, bool writable) {
	if (!ffi_is_array(slice, 3)) return false;
	oop bytes = load_ref(slice, 0), off = load_ref(slice, 1), len = load_ref(slice, 2);
	if (!ffi_is_bytearray(bytes) || !is_int(off) || !is_int(len)) return false;
	if (writable && is_immutable(bytes)) return false;
	int64_t start = int_val(off), ln = int_val(len);
	if (start < 1 || ln < 0) return false;
	start--;
	size_t sz = byte_size(bytes);
	if ((uint64_t)start > sz || (uint64_t)ln > sz - (uint64_t)start) return false;
	*ptr_out = bytes_of(bytes) + start;
	*len_out = (uint64_t)ln;
	return true;
}

static size_t ffi_copy_name(oop name, char *buf) {
	if (!is_kind_of_string(name)) return 0;
	size_t n = string_size(name);
	if (n == 0 || n > 127) return 0;
	for (size_t i = 0; i < n; i++) {
		uint32_t c = string_char_at(name, i);
		if (c == 0 || c > 127) return 0;
		buf[i] = (char)c;
	}
	buf[n] = 0;
	return n;
}

enum {
	FFI_NONE = 0,
	/* libm */
	FFI_SIN, FFI_COS, FFI_LOG, FFI_EXP, FFI_ATAN, FFI_SQRT, FFI_FABS, FFI_TRUNC, FFI_LDEXP, FFI_ILOGB,
	/* libc */
	FFI_MEMCMP,
	/* vm:core */
	FFI_CORE_FRAC, FFI_CORE_UTC_US, FFI_CORE_CPU_US,
	FFI_CORE_STDOUT_W, FFI_CORE_STDERR_W, FFI_CORE_FLOAT_STR,
	FFI_CORE_GETENV, FFI_CORE_STDOUT_TEXT, FFI_CORE_STDERR_TEXT, FFI_CORE_GETENV_TEXT,
	FFI_OWNED_RESERVE, FFI_OWNED_SIZE, FFI_OWNED_COPY, FFI_OWNED_RELEASE,
	/* platform */
	FFI_PF_OPEN, FFI_PF_CLOSE, FFI_PF_READ, FFI_PF_WRITE, FFI_PF_SIZE, FFI_PF_POS,
	FFI_PF_SEEK, FFI_PF_FLUSH, FFI_PF_DELETE, FFI_PF_RENAME, FFI_PF_STAT,
	FFI_PF_DIR_CREATE, FFI_PF_MKFIFO, FFI_PF_DIR_ENTRIES, FFI_PF_CWD,
	FFI_PF_NAME_SIZE, FFI_PF_NAME_COPY, FFI_PF_NAME_RELEASE,
	FFI_PF_SPAWN, FFI_PF_WAIT, FFI_PF_EXEC, FFI_PF_LAST_ERROR
};

typedef struct {
	const char *lib;
	const char *sym;
	uint32_t sig;
	uint16_t id;
	uint8_t arity;
	bool untryable;
} BootFFIEntry;

static const BootFFIEntry bootFFITable[] = {
	/* libm */
	{"libm", "sin",   0x66,  FFI_SIN,   1, false},
	{"libm", "cos",   0x66,  FFI_COS,   1, false},
	{"libm", "log",   0x66,  FFI_LOG,   1, false},
	{"libm", "exp",   0x66,  FFI_EXP,   1, false},
	{"libm", "atan",  0x66,  FFI_ATAN,  1, false},
	{"libm", "sqrt",  0x66,  FFI_SQRT,  1, false},
	{"libm", "fabs",  0x66,  FFI_FABS,  1, false},
	{"libm", "trunc", 0x66,  FFI_TRUNC, 1, false},
	{"libm", "ldexp", 0x616, FFI_LDEXP, 2, false},
	{"libm", "ilogb", 0x61,  FFI_ILOGB, 1, false},
	/* libc */
	{"libc", "memcmp", 0x5541, FFI_MEMCMP, 3, false},
	/* vm:core */
	{"vm:core", "core_float_fraction_part",   0x66,   FFI_CORE_FRAC,        1, false},
	{"vm:core", "core_utc_microseconds",      0x3,    FFI_CORE_UTC_US,      0, false},
	{"vm:core", "core_thread_cpu_microseconds", 0x3,  FFI_CORE_CPU_US,      0, false},
	{"vm:core", "core_stdout_write",          0x87,   FFI_CORE_STDOUT_W,    1, false},
	{"vm:core", "core_stderr_write",          0x87,   FFI_CORE_STDERR_W,    1, false},
	{"vm:core", "core_float_print_string",    0x691,  FFI_CORE_FLOAT_STR,   2, false},
	{"vm:core", "core_getenv",                0x841,  FFI_CORE_GETENV,      2, false},
	{"vm:core", "core_stdout_text",           0xD7,   FFI_CORE_STDOUT_TEXT, 1, false},
	{"vm:core", "core_stderr_text",           0xD7,   FFI_CORE_STDERR_TEXT, 1, false},
	{"vm:core", "core_getenv_text",           0xEF,   FFI_CORE_GETENV_TEXT, 1, false},
	{"vm:core", "ffi_owned_reserve",          0x291,  FFI_OWNED_RESERVE,    2, false},
	{"vm:core", "ffi_owned_size",             0x41,   FFI_OWNED_SIZE,       1, false},
	{"vm:core", "ffi_owned_copy",             0x491,  FFI_OWNED_COPY,       2, false},
	{"vm:core", "ffi_owned_release",          0x41,   FFI_OWNED_RELEASE,    1, false},
	/* platform: files & processes */
	{"platform", "platform_files_open",         0x831,  FFI_PF_OPEN,         2, false},
	{"platform", "platform_files_close",        0x31,   FFI_PF_CLOSE,        1, false},
	{"platform", "platform_files_read",         0x393,  FFI_PF_READ,         2, false},
	{"platform", "platform_files_write",        0x383,  FFI_PF_WRITE,        2, false},
	{"platform", "platform_files_size",         0x3C,   FFI_PF_SIZE,         1, false},
	{"platform", "platform_files_position",     0x3C,   FFI_PF_POS,          1, false},
	{"platform", "platform_files_seek",         0x331,  FFI_PF_SEEK,         2, false},
	{"platform", "platform_files_flush",        0x31,   FFI_PF_FLUSH,        1, false},
	{"platform", "platform_files_delete",       0x81,   FFI_PF_DELETE,       1, false},
	{"platform", "platform_files_rename",       0x881,  FFI_PF_RENAME,       2, false},
	{"platform", "platform_files_stat",         0x891,  FFI_PF_STAT,         2, false},
	{"platform", "platform_files_dir_create",   0x81,   FFI_PF_DIR_CREATE,   1, false},
	{"platform", "platform_files_mkfifo",       0x81,   FFI_PF_MKFIFO,       1, false},
	{"platform", "platform_files_dir_entries",  0x891,  FFI_PF_DIR_ENTRIES,  2, false},
	{"platform", "platform_files_cwd",          0x91,   FFI_PF_CWD,          1, false},
	{"platform", "platform_files_name_size",    0x423,  FFI_PF_NAME_SIZE,    2, false},
	{"platform", "platform_files_name_copy",    0x4291, FFI_PF_NAME_COPY,    3, false},
	{"platform", "platform_files_name_release", 0x41,   FFI_PF_NAME_RELEASE, 1, false},
	{"platform", "platform_process_spawn",      0x83,   FFI_PF_SPAWN,        1, false},
	{"platform", "platform_process_wait",       0x3191, FFI_PF_WAIT,         3, false},
	{"platform", "platform_process_exec",       0x81,   FFI_PF_EXEC,         1, true},
	{"platform", "platform_last_error",         0x91,   FFI_PF_LAST_ERROR,   1, false},
};

static const BootFFIEntry *ffi_resolve_descriptor(oop desc) {
	if (!ffi_is_array(desc, 4) || !is_immutable(desc)) return NULL;
	oop libOop = load_ref(desc, 0), symOop = load_ref(desc, 1);
	oop tagOop = load_ref(desc, 2), resOop = load_ref(desc, 3);
	if (!is_ptr(libOop) || !is_ptr(symOop) || !ffi_is_bytearray(tagOop) || !is_int(resOop)) return NULL;
	if (!is_immutable(libOop) || !is_immutable(symOop) || !is_immutable(tagOop)) return NULL;
	char lib[128], sym[128];
	if (!ffi_copy_name(libOop, lib) || !ffi_copy_name(symOop, sym)) return NULL;
	size_t n = byte_size(tagOop);
	if (n > 6) return NULL;
	int64_t res = int_val(resOop);
	if (res < 1 || res > 15) return NULL;
	uint32_t sig = 0;
	const uint8_t *tb = bytes_of(tagOop);
	for (size_t i = 0; i < n; i++) sig = (sig << 4) | tb[i];
	sig = (sig << 4) | (uint32_t)res;
	size_t count = sizeof(bootFFITable) / sizeof(bootFFITable[0]);
	for (size_t i = 0; i < count; i++) {
		if (bootFFITable[i].sig == sig && bootFFITable[i].arity == n
		    && strcmp(bootFFITable[i].lib, lib) == 0 && strcmp(bootFFITable[i].sym, sym) == 0)
			return &bootFFITable[i];
	}
	return NULL;
}

static bool ffi_is_binding_shape(oop o) {
	return is_ptr(o) && format_of(o) == F_FIXED && num_slots(o) == 2 && is_immutable(o);
}

/* Returns slot >= 0 if bound, -1 if needs prepare, -2 if rejected */
static int32_t ffi_bound_slot(oop owner) {
	if (!ffi_is_binding_shape(owner)) return -2;
	oop tok = load_ref(owner, 1);
	if (!is_int(tok)) return (tok == nilOop) ? -1 : -2;
	int64_t tv = int_val(tok);
	if (tv < FFI_BINDING_LIMIT) return -2;
	uint64_t uv = (uint64_t)tv;
	uint64_t sess = uv & ~(uint64_t)(FFI_BINDING_LIMIT - 1);
	if (sess != ffiSession) return -1;
	int32_t slot = (int32_t)(uv & (FFI_BINDING_LIMIT - 1));
	if (slot >= ffiCount || ffiOwners[slot] != owner) return -2;
	return slot;
}

static bool ffi_can_try_owner(oop owner) {
	int32_t slot = ffi_bound_slot(owner);
	if (slot < 0) return true;
	return !ffiUntryable[slot];
}

static oop ffi_dispatch(uint16_t id, const oop *args) {
	switch (id) {
	case FFI_SIN:   if (!is_float(args[0])) return falseOop; return float_oop(sin(float_val(args[0])));
	case FFI_COS:   if (!is_float(args[0])) return falseOop; return float_oop(cos(float_val(args[0])));
	case FFI_LOG:   if (!is_float(args[0])) return falseOop; return float_oop(log(float_val(args[0])));
	case FFI_EXP:   if (!is_float(args[0])) return falseOop; return float_oop(exp(float_val(args[0])));
	case FFI_ATAN:  if (!is_float(args[0])) return falseOop; return float_oop(atan(float_val(args[0])));
	case FFI_SQRT:  if (!is_float(args[0])) return falseOop; return float_oop(sqrt(float_val(args[0])));
	case FFI_FABS:  if (!is_float(args[0])) return falseOop; return float_oop(fabs(float_val(args[0])));
	case FFI_TRUNC: if (!is_float(args[0])) return falseOop; return float_oop(trunc(float_val(args[0])));
	case FFI_LDEXP: {
		int64_t e;
		if (!is_float(args[0]) || !int64_of(args[1], &e) || e < INT32_MIN || e > INT32_MAX) return falseOop;
		return float_oop(ldexp(float_val(args[0]), (int)e));
	}
	case FFI_ILOGB: if (!is_float(args[0])) return falseOop; return int_oop(ilogb(float_val(args[0])));
	case FFI_MEMCMP: {
		uint8_t *a, *b; uint64_t la, lb, cnt;
		if (!u64_of(args[2], &cnt) || !ffi_borrow(args[0], &a, &la, false) || !ffi_borrow(args[1], &b, &lb, false))
			return falseOop;
		if (cnt > la || cnt > lb) return falseOop;
		return int_oop(cnt == 0 ? 0 : memcmp(a, b, (size_t)cnt));
	}
	case FFI_CORE_FRAC: {
		if (!is_float(args[0])) return falseOop;
		double integral;
		return float_oop(modf(float_val(args[0]), &integral));
	}
	case FFI_CORE_UTC_US: {
		struct timeval tv;
		if (gettimeofday(&tv, NULL) != 0) return int_oop(VM_INT_MIN);
		int64_t us = (int64_t)tv.tv_sec * 1000000 + (int64_t)tv.tv_usec;
		return int64_oop(us);
	}
	case FFI_CORE_CPU_US:
		return int64_oop(thread_cpu_us());
	case FFI_CORE_STDOUT_W:
	case FFI_CORE_STDERR_W: {
		uint8_t *p; uint64_t n;
		if (!ffi_borrow(args[0], &p, &n, false)) return falseOop;
		FILE *f = (id == FFI_CORE_STDOUT_W) ? stdout : stderr;
		if (n > 0) fwrite(p, 1, (size_t)n, f);
		fflush(f);
		return nilOop;
	}
	case FFI_CORE_STDOUT_TEXT:
	case FFI_CORE_STDERR_TEXT: {
		oop o = args[0];
		if (!is_ptr(o) || (raw_class(o) != clsBytearray && !is_kind_of_string(o))) return falseOop;
		size_t n = 0;
		char *s = utf8_bytes_of(o, &n);
		if (!s) return falseOop;
		FILE *f = (id == FFI_CORE_STDOUT_TEXT) ? stdout : stderr;
		if (n > 0) fwrite(s, 1, n, f);
		fflush(f);
		free(s);
		return nilOop;
	}
	case FFI_CORE_GETENV_TEXT: {
		oop o = args[0];
		if (!is_kind_of_string(o)) return falseOop;
		char *k = utf8_cstr_of(o);
		if (!k) return falseOop;
		const char *v = getenv(k);
		free(k);
		if (!v) return nilOop;
		oop r = string_from_utf8_try(v, strlen(v));
		return r ? r : nilOop;
	}
	case FFI_CORE_FLOAT_STR: {
		uint8_t *dst; uint64_t cap;
		if (!is_float(args[0]) || !ffi_borrow(args[1], &dst, &cap, true)) return falseOop;
		double x = float_val(args[0]);
		char buf[64];
		const char *src = buf;
		if (isnan(x)) src = "nan";
		else if (!isfinite(x)) src = (x < 0.0) ? "-inf" : "inf";
		else if (x == 0.0) src = ((bits_of_double(x) >> 63) != 0) ? "-0.0" : "0.0";
		else finite_float_decimal(x, buf);
		size_t len = strlen(src);
		if (len > cap) return int_oop(-1);
		memcpy(dst, src, len);
		return int_oop((int64_t)len);
	}
	case FFI_OWNED_RESERVE: {
		uint64_t cap; uint8_t *out; uint64_t olen;
		if (!u64_of(args[0], &cap) || cap > 0xFFFFFFFFULL || !ffi_borrow(args[1], &out, &olen, true))
			return falseOop;
		if (olen != 8) return int_oop(0);
		for (int i = 0; i < 8; i++) if (out[i] != 0) return int_oop(0);
		if (cap > FFI_OWNED_BYTE_LIMIT - ownedReserved) return int_oop(0);
		FFIOwnedRow *row = owned_row(0);
		if (!row) return int_oop(0);
		if (ownedSession == 0) {
			ownedSession = random_u64() & (uint64_t)VM_INT_MAX;
			if (ownedSession == 0) ownedSession = 1;
		}
		ownedSerial++;
		if (ownedSerial == ownedSession) ownedSerial++;
		uint64_t ticket = ownedSession ^ ownedSerial;
		row->capacity = (uint32_t)cap;
		row->state = 0;
		row->ticket = ticket;
		ownedReserved += (uint32_t)cap;
		for (int i = 0; i < 8; i++) out[i] = (uint8_t)(ticket >> (8 * i));
		return int_oop(1);
	}
	case FFI_OWNED_SIZE: {
		uint64_t ticket;
		if (!u64_of(args[0], &ticket)) return falseOop;
		FFIOwnedRow *row = ticket ? owned_row(ticket) : NULL;
		if (!row || row->state != 2) return int_oop(-1);
		return int_oop((int64_t)row->payloadBytes);
	}
	case FFI_OWNED_COPY: {
		uint64_t ticket, len; uint8_t *out;
		if (!u64_of(args[0], &ticket) || !ffi_borrow(args[1], &out, &len, true)) return falseOop;
		FFIOwnedRow *row = ticket ? owned_row(ticket) : NULL;
		if (!row || row->state != 2 || len != row->payloadBytes) return int_oop(0);
		if (len > 0) memcpy(out, row->bytes, (size_t)len);
		return int_oop(1);
	}
	case FFI_OWNED_RELEASE: {
		uint64_t ticket;
		if (!u64_of(args[0], &ticket)) return falseOop;
		FFIOwnedRow *row = ticket ? owned_row(ticket) : NULL;
		if (!row) return int_oop(0);
		owned_clear(row);
		return int_oop(1);
	}
	case FFI_CORE_GETENV: {
		uint8_t *p; uint64_t n, ticket;
		if (!ffi_borrow(args[0], &p, &n, false) || !u64_of(args[1], &ticket)) return falseOop;
		FFIOwnedRow *row = ticket ? owned_row(ticket) : NULL;
		if (!row || row->state != 0) return int_oop(-1);
		row->state = 1;
		char *key = copy_counted_cstr(p, n);
		if (!key) return int_oop(-1);
		const char *val = getenv(key);
		free(key);
		if (!val) return int_oop(0);
		size_t vlen = strlen(val);
		if (vlen > row->capacity) return int_oop(-1);
		if (vlen > 0) {
			row->bytes = malloc(vlen);
			if (!row->bytes) return int_oop(-1);
			memcpy(row->bytes, val, vlen);
		}
		row->payloadBytes = (uint32_t)vlen;
		row->state = 2;
		return int_oop(1);
	}
	/* --- Platform Files --- */
	case FFI_PF_OPEN: {
		uint8_t *p; uint64_t n; int64_t mode;
		if (!ffi_borrow(args[0], &p, &n, false) || !int64_of(args[1], &mode)) return falseOop;
		if (mode < 0 || mode > 4) { pf_set_error("bad file mode %lld", (long long)mode); return int_oop(0); }
		char *path = copy_counted_cstr(p, n);
		if (!path) { pf_set_error("invalid path"); return int_oop(0); }
		int flags = (mode == 0) ? O_RDONLY
		          : (mode == 1) ? (O_RDWR | O_CREAT)
		          : (mode == 2) ? (O_WRONLY | O_APPEND | O_CREAT)
		          : (O_RDWR | O_CREAT | O_TRUNC);
		int fd = open(path, flags | O_CLOEXEC, mode == 4 ? 0600 : 0644);
		if (fd < 0) { pf_fail_os("open", path, errno); free(path); return int_oop(0); }
		free(path);
		for (int h = 1; h < PF_MAX_FILES; h++) {
			if (fileFds[h] < 0) { fileFds[h] = fd; return int_oop(h); }
		}
		close(fd);
		pf_set_error("too many open files");
		return int_oop(0);
	}
	case FFI_PF_CLOSE: {
		int64_t h;
		if (!int64_of(args[0], &h)) return falseOop;
		if (h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file handle %lld", (long long)h); return int_oop(0); }
		int fd = fileFds[h];
		fileFds[h] = -1;
		if (close(fd) != 0) { pf_fail_os("close", NULL, errno); return int_oop(0); }
		return int_oop(1);
	}
	case FFI_PF_READ: {
		int64_t h; uint8_t *buf; uint64_t n;
		if (!int64_of(args[0], &h) || !ffi_borrow(args[1], &buf, &n, true)) return falseOop;
		if (h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file handle %lld", (long long)h); return int_oop(-1); }
		ssize_t r;
		do { r = read(fileFds[h], buf, (size_t)n); } while (r < 0 && errno == EINTR);
		if (r < 0) { pf_fail_os("read", NULL, errno); return int_oop(-1); }
		return int64_oop((int64_t)r);
	}
	case FFI_PF_WRITE: {
		int64_t h; uint8_t *buf; uint64_t n;
		if (!int64_of(args[0], &h) || !ffi_borrow(args[1], &buf, &n, false)) return falseOop;
		if (h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file handle %lld", (long long)h); return int_oop(-1); }
		size_t done = 0;
		while (done < (size_t)n) {
			ssize_t r = write(fileFds[h], buf + done, (size_t)n - done);
			if (r < 0) {
				if (errno == EINTR) continue;
				pf_fail_os("write", NULL, errno);
				return int_oop(-1);
			}
			done += (size_t)r;
		}
		return int64_oop((int64_t)done);
	}
	case FFI_PF_SIZE: {
		int64_t h;
		if (!int64_of(args[0], &h)) return falseOop;
		if (h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file handle %lld", (long long)h); return nilOop; }
		struct stat st;
		if (fstat(fileFds[h], &st) != 0) { pf_fail_os("fstat", NULL, errno); return nilOop; }
		return st.st_size < 0 ? nilOop : int64_oop((int64_t)st.st_size);
	}
	case FFI_PF_POS: {
		int64_t h;
		if (!int64_of(args[0], &h)) return falseOop;
		if (h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file handle %lld", (long long)h); return nilOop; }
		off_t r = lseek(fileFds[h], 0, SEEK_CUR);
		if (r < 0) { pf_fail_os("lseek", NULL, errno); return nilOop; }
		return int64_oop((int64_t)r);
	}
	case FFI_PF_SEEK: {
		int64_t h, pos;
		if (!int64_of(args[0], &h) || !int64_of(args[1], &pos)) return falseOop;
		if (pos < 0 || h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file seek"); return int_oop(0); }
		if (lseek(fileFds[h], (off_t)pos, SEEK_SET) < 0) { pf_fail_os("lseek", NULL, errno); return int_oop(0); }
		return int_oop(1);
	}
	case FFI_PF_FLUSH: {
		int64_t h;
		if (!int64_of(args[0], &h)) return falseOop;
		if (h <= 0 || h >= PF_MAX_FILES || fileFds[h] < 0) { pf_set_error("bad file handle %lld", (long long)h); return int_oop(0); }
		struct stat st;
		if (fstat(fileFds[h], &st) == 0 && S_ISREG(st.st_mode) && fsync(fileFds[h]) != 0) {
			pf_fail_os("fsync", NULL, errno);
			return int_oop(0);
		}
		return int_oop(1);
	}
	case FFI_PF_DELETE: {
		uint8_t *p; uint64_t n;
		if (!ffi_borrow(args[0], &p, &n, false)) return falseOop;
		char *path = copy_counted_cstr(p, n);
		if (!path) return int_oop(0);
		bool ok = (unlink(path) == 0) || ((errno == EISDIR || errno == EPERM) && rmdir(path) == 0);
		if (!ok) pf_fail_os("delete", path, errno);
		free(path);
		return int_oop(ok ? 1 : 0);
	}
	case FFI_PF_RENAME: {
		uint8_t *a, *b; uint64_t la, lb;
		if (!ffi_borrow(args[0], &a, &la, false) || !ffi_borrow(args[1], &b, &lb, false)) return falseOop;
		char *pa = copy_counted_cstr(a, la), *pb = copy_counted_cstr(b, lb);
		bool ok = pa && pb && rename(pa, pb) == 0;
		if (!ok && pa) pf_fail_os("rename", pa, errno);
		free(pa); free(pb);
		return int_oop(ok ? 1 : 0);
	}
	case FFI_PF_STAT: {
		uint8_t *p, *out; uint64_t n, cap;
		if (!ffi_borrow(args[0], &p, &n, false) || !ffi_borrow(args[1], &out, &cap, true)) return falseOop;
		if (cap != 18) return int_oop(0);
		char *path = copy_counted_cstr(p, n);
		if (!path) return int_oop(0);
		struct stat st;
		memset(out, 0, 18);
		if (stat(path, &st) != 0) {
			if (errno == ENOENT || errno == ENOTDIR) { free(path); return int_oop(1); }
			pf_fail_os("stat", path, errno);
			free(path);
			return int_oop(0);
		}
		free(path);
		out[0] = 1;
		out[1] = S_ISDIR(st.st_mode) ? 1 : 0;
		uint64_t fsz = (uint64_t)st.st_size;
#if defined(__APPLE__)
		uint64_t mtime = (uint64_t)st.st_mtimespec.tv_sec * 1000000ULL + (uint64_t)(st.st_mtimespec.tv_nsec / 1000);
#else
		uint64_t mtime = (uint64_t)st.st_mtim.tv_sec * 1000000ULL + (uint64_t)(st.st_mtim.tv_nsec / 1000);
#endif
		for (int i = 0; i < 8; i++) {
			out[2 + i]  = (uint8_t)(fsz >> (8 * i));
			out[10 + i] = (uint8_t)(mtime >> (8 * i));
		}
		return int_oop(1);
	}
	case FFI_PF_DIR_CREATE: {
		uint8_t *p; uint64_t n;
		if (!ffi_borrow(args[0], &p, &n, false)) return falseOop;
		char *path = copy_counted_cstr(p, n);
		bool ok = path && mkdir(path, 0755) == 0;
		if (!ok && path) pf_fail_os("mkdir", path, errno);
		free(path);
		return int_oop(ok ? 1 : 0);
	}
	case FFI_PF_MKFIFO: {
		uint8_t *p; uint64_t n;
		if (!ffi_borrow(args[0], &p, &n, false)) return falseOop;
		char *path = copy_counted_cstr(p, n);
		bool ok = path && mkfifo(path, 0644) == 0;
		if (!ok && path) pf_fail_os("mkfifo", path, errno);
		free(path);
		return int_oop(ok ? 1 : 0);
	}
	case FFI_PF_DIR_ENTRIES: {
		uint8_t *p, *out; uint64_t n, cap;
		if (!ffi_borrow(args[0], &p, &n, false) || !ffi_borrow(args[1], &out, &cap, true)) return falseOop;
		PFOwnedNames *row = pf_names_room(out, cap);
		if (!row) return int_oop(0);
		char *path = copy_counted_cstr(p, n);
		if (!path) return int_oop(0);
		DIR *d = opendir(path);
		if (!d) { pf_fail_os("opendir", path, errno); free(path); return int_oop(0); }
		free(path);
		uint32_t cnt = 0, vcap = 64;
		char **v = malloc(vcap * sizeof(char *));
		bool ok = v != NULL;
		struct dirent *e;
		while (ok && (e = readdir(d)) != NULL) {
			if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
			if (cnt == vcap) {
				vcap *= 2;
				char **nv = realloc(v, vcap * sizeof(char *));
				if (!nv) { ok = false; break; }
				v = nv;
			}
			char *s = strdup(e->d_name);
			if (!s) { ok = false; break; }
			v[cnt++] = s;
		}
		closedir(d);
		if (!ok) {
			for (uint32_t i = 0; i < cnt; i++) free(v[i]);
			free(v);
			pf_set_error("out of memory");
			return int_oop(0);
		}
		pf_names_publish(row, v, cnt, out);
		return int_oop(1);
	}
	case FFI_PF_CWD: {
		uint8_t *out; uint64_t cap;
		if (!ffi_borrow(args[0], &out, &cap, true)) return falseOop;
		PFOwnedNames *row = pf_names_room(out, cap);
		if (!row) return int_oop(0);
		char *cwd = getcwd(NULL, 0);
		if (!cwd) { pf_fail_os("getcwd", NULL, errno); return int_oop(0); }
		char **v = malloc(sizeof(char *));
		if (!v) { free(cwd); pf_set_error("out of memory"); return int_oop(0); }
		v[0] = cwd;
		pf_names_publish(row, v, 1, out);
		return int_oop(1);
	}
	case FFI_PF_NAME_SIZE: {
		uint64_t ticket, idx;
		if (!u64_of(args[0], &ticket) || !u64_of(args[1], &idx) || idx > 0xFFFFFFFFULL) return falseOop;
		PFOwnedNames *row = pf_names_find(ticket);
		if (!row || idx >= row->count) return int_oop(-1);
		return int64_oop((int64_t)strlen(row->names[idx]));
	}
	case FFI_PF_NAME_COPY: {
		uint64_t ticket, idx, cap; uint8_t *out;
		if (!u64_of(args[0], &ticket) || !u64_of(args[1], &idx) || idx > 0xFFFFFFFFULL
		    || !ffi_borrow(args[2], &out, &cap, true)) return falseOop;
		PFOwnedNames *row = pf_names_find(ticket);
		if (!row || idx >= row->count) return int_oop(0);
		const char *s = row->names[idx];
		if (strlen(s) != cap) return int_oop(0);
		if (cap > 0) memcpy(out, s, (size_t)cap);
		return int_oop(1);
	}
	case FFI_PF_NAME_RELEASE: {
		uint64_t ticket;
		if (!u64_of(args[0], &ticket)) return falseOop;
		PFOwnedNames *row = pf_names_find(ticket);
		if (!row) return int_oop(0);
		for (uint32_t i = 0; i < row->count; i++) free(row->names[i]);
		free(row->names);
		memset(row, 0, sizeof(*row));
		return int_oop(1);
	}
	case FFI_PF_SPAWN: {
		uint8_t *p; uint64_t n;
		if (!ffi_borrow(args[0], &p, &n, false)) return falseOop;
		char *storage = NULL;
		char **argv = decode_argv(p, n, &storage);
		if (!argv) return int_oop(-1);
		pid_t pid = 0;
		int r = posix_spawnp(&pid, argv[0], NULL, NULL, argv, environ);
		if (r != 0) pf_fail_os("posix_spawnp", argv[0], r);
		free(argv);
		free(storage);
		return int64_oop(r == 0 ? (int64_t)pid : -1);
	}
	case FFI_PF_WAIT: {
		int64_t pid, block; uint8_t *out; uint64_t cap;
		if (!int64_of(args[0], &pid) || !int64_of(args[1], &block)
		    || !ffi_borrow(args[2], &out, &cap, true)) return falseOop;
		if (cap != 5 || pid != (int32_t)pid || (block != 0 && block != 1)) {
			pf_set_error("invalid process wait arguments"); return int_oop(0);
		}
		int st = 0;
		pid_t r;
		do { r = waitpid((pid_t)pid, &st, block ? 0 : WNOHANG); } while (r < 0 && errno == EINTR);
		if (r < 0) { pf_fail_os("waitpid", NULL, errno); return int_oop(0); }
		bool done = (r != 0);
		uint32_t code = done ? (WIFEXITED(st) ? (uint32_t)WEXITSTATUS(st) : (uint32_t)(128 + WTERMSIG(st))) : 0;
		out[0] = done ? 1 : 0;
		for (int i = 0; i < 4; i++) out[1 + i] = (uint8_t)(code >> (8 * i));
		return int_oop(1);
	}
	case FFI_PF_EXEC: {
		uint8_t *p; uint64_t n;
		if (!ffi_borrow(args[0], &p, &n, false)) return falseOop;
		char *storage = NULL;
		char **argv = decode_argv(p, n, &storage);
		if (!argv) return int_oop(0);
		fflush(stdout);
		fflush(stderr);
		execvp(argv[0], argv);
		pf_fail_os("execvp", argv[0], errno);
		free(argv);
		free(storage);
		return int_oop(0);
	}
	case FFI_PF_LAST_ERROR: {
		uint8_t *out; uint64_t cap;
		if (!ffi_borrow(args[0], &out, &cap, true)) return falseOop;
		size_t n = strlen(lastErrorBuf);
		if (n > cap) return int_oop(-1);
		if (n > 0) memcpy(out, lastErrorBuf, n);
		return int_oop((int64_t)n);
	}
	default:
		return falseOop;
	}
}

static void prim_ffi_prepare(void) {
	if (primNargs != 0) { prim_fail(); return; }
	oop owner = prim_receiver();
	int32_t slot = ffi_bound_slot(owner);
	if (slot == -2) { prim_fail(); return; }
	if (slot >= 0) { prim_answer_bool(true); return; }
	const BootFFIEntry *ent = ffi_resolve_descriptor(load_ref(owner, 0));
	if (!ent) { prim_fail(); return; }
	if (ffiSession == 0) {
		ffiSession = (random_u64() & (uint64_t)VM_INT_MAX) & ~(uint64_t)(FFI_BINDING_LIMIT - 1);
		if (ffiSession == 0) ffiSession = FFI_BINDING_LIMIT;
	}
	int32_t free_slot = -1;
	for (int32_t i = 0; i < ffiCount; i++) {
		if (ffiOwners[i] == owner) { free_slot = i; break; }
		if (free_slot < 0 && ffiOwners[i] == 0) free_slot = i;
	}
	if (free_slot < 0) {
		if (ffiCount < FFI_BINDING_LIMIT) {
			free_slot = ffiCount++;
		} else {
			gc_collect();
			owner = prim_receiver();
			for (int32_t i = 0; i < ffiCount; i++) {
				if (ffiOwners[i] == 0) { free_slot = i; break; }
			}
			if (free_slot < 0) { prim_fail(); return; }
		}
	}
	ffiOwners[free_slot] = owner;
	ffiEntryId[free_slot] = ent->id;
	ffiArity[free_slot] = ent->arity;
	ffiUntryable[free_slot] = ent->untryable;
	/* Store session token into slot 1 bypassing immutability (same as FFIPrimitives.st) */
	store_ref(owner, 1, int_oop((int64_t)(ffiSession | (uint64_t)free_slot)));
	prim_answer_bool(true);
}

static void prim_ffi_bound_invoke(void) {
	int32_t slot = ffi_bound_slot(prim_receiver());
	if (slot == -1) { prim_fail(); return; }
	if (slot == -2 || primNargs != ffiArity[slot]) { prim_answer_bool(false); return; }
	oop args[6];
	for (int i = 0; i < primNargs; i++) args[i] = primBase[1 + i];
	prim_answer(ffi_dispatch(ffiEntryId[slot], args));
}

static void prim_ffi_bound_invoke_array(void) {
	if (primNargs != 1) { prim_fail(); return; }
	int32_t slot = ffi_bound_slot(prim_receiver());
	if (slot == -1) { prim_fail(); return; }
	oop arr = prim_arg(0);
	if (slot == -2 || !ffi_is_array(arr, ffiArity[slot])) { prim_answer_bool(false); return; }
	oop args[6];
	oop *s = slots_of(arr);
	for (uint8_t i = 0; i < ffiArity[slot]; i++) args[i] = s[i];
	prim_answer(ffi_dispatch(ffiEntryId[slot], args));
}

/* --- Primitive table registration --- */

static const PrimSpec primSpecs[] = {
	{1,   PRIM_LEAF | PRIM_TRYABLE, "intAdd",         prim_int_add},
	{2,   PRIM_LEAF | PRIM_TRYABLE, "intSub",         prim_int_sub},
	{3,   PRIM_LEAF | PRIM_TRYABLE, "intLess",        prim_int_less},
	{4,   PRIM_LEAF | PRIM_TRYABLE, "intGreater",     prim_int_greater},
	{5,   PRIM_LEAF | PRIM_TRYABLE, "intLessEq",      prim_int_lesseq},
	{6,   PRIM_LEAF | PRIM_TRYABLE, "intGreaterEq",   prim_int_greatereq},
	{7,   PRIM_LEAF | PRIM_TRYABLE, "intEq",          prim_int_eq},
	{8,   PRIM_LEAF | PRIM_TRYABLE, "intNotEq",       prim_int_noteq},
	{9,   PRIM_LEAF | PRIM_TRYABLE, "intMul",         prim_int_mul},
	{10,  PRIM_LEAF | PRIM_TRYABLE, "intDiv",         prim_int_div},
	{11,  PRIM_LEAF | PRIM_TRYABLE, "intMod",         prim_int_mod},
	{12,  PRIM_LEAF | PRIM_TRYABLE, "intFloorDiv",    prim_int_floordiv},
	{13,  PRIM_LEAF | PRIM_TRYABLE, "intQuo",         prim_int_quo},
	{14,  PRIM_LEAF | PRIM_TRYABLE, "intBitAnd",      prim_int_bitand},
	{15,  PRIM_LEAF | PRIM_TRYABLE, "intBitOr",       prim_int_bitor},
	{16,  PRIM_LEAF | PRIM_TRYABLE, "intBitXor",      prim_int_bitxor},
	{17,  PRIM_LEAF | PRIM_TRYABLE, "intBitShift",    prim_int_bitshift},
	{18,  PRIM_LEAF | PRIM_TRYABLE, "intRem",         prim_int_rem},
	{19,  PRIM_TRYABLE,             "intAsFloat",     prim_int_asfloat},

	{41,  PRIM_TRYABLE,             "floatAdd",       prim_float_add},
	{42,  PRIM_TRYABLE,             "floatSub",       prim_float_sub},
	{43,  PRIM_TRYABLE,             "floatLess",      prim_float_less},
	{44,  PRIM_TRYABLE,             "floatGreater",   prim_float_greater},
	{45,  PRIM_TRYABLE,             "floatLessEq",    prim_float_lesseq},
	{46,  PRIM_TRYABLE,             "floatGreaterEq", prim_float_greatereq},
	{47,  PRIM_TRYABLE,             "floatEq",        prim_float_eq},
	{48,  PRIM_TRYABLE,             "floatNotEq",     prim_float_noteq},
	{49,  PRIM_TRYABLE,             "floatMul",       prim_float_mul},
	{50,  PRIM_TRYABLE,             "floatDiv",       prim_float_div},
	{51,  PRIM_LEAF | PRIM_TRYABLE, "floatTruncated", prim_float_truncated},
	{53,  PRIM_TRYABLE,             "floatExponent",  prim_float_exponent},
	{54,  PRIM_TRYABLE,             "floatTimesTwoPower", prim_float_times_two_power},
	{55,  PRIM_TRYABLE,             "floatSqrt",      prim_float_sqrt},
	{56,  PRIM_TRYABLE,             "floatSin",       prim_float_sin},
	{57,  PRIM_TRYABLE,             "floatCos",       prim_float_cos},
	{58,  PRIM_TRYABLE,             "floatArcTan",    prim_float_atan},
	{59,  PRIM_TRYABLE,             "floatLn",        prim_float_ln},
	{60,  PRIM_TRYABLE,             "floatExp",       prim_float_exp},
	{62,  PRIM_TRYABLE,             "floatAsIEEEBits",   prim_float_as_ieee},
	{63,  PRIM_TRYABLE,             "floatFromIEEEBits", prim_float_from_ieee},
	{64,  PRIM_TRYABLE,             "floatAbs",       prim_float_abs},
	{65,  PRIM_LEAF | PRIM_TRYABLE, "floatHash",      prim_float_hash},

	{70,  PRIM_TRYABLE,             "basicNew",       prim_basic_new},
	{71,  PRIM_TRYABLE,             "basicNew:",      prim_basic_new_size},
	{72,  PRIM_LEAF | PRIM_TRYABLE, "basicSize",      prim_basic_size},
	{73,  PRIM_TRYABLE,             "at",             prim_at},
	{74,  PRIM_TRYABLE,             "atPut",          prim_at_put},
	{75,  PRIM_TRYABLE,             "instVarAt",      prim_instvar_at},
	{76,  PRIM_TRYABLE,             "instVarAtPut",   prim_instvar_at_put},
	{77,  PRIM_LEAF | PRIM_TRYABLE, "identityHash",   prim_identity_hash},
	{78,  PRIM_LEAF | PRIM_TRYABLE, "class",          prim_class},
	{79,  PRIM_LEAF | PRIM_TRYABLE, "identical",      prim_identical},
	{80,  PRIM_TRYABLE,             "shallowCopy",    prim_shallow_copy},
	{81,  0,                        "perform",        prim_perform},
	{82,  0,                        "performWithArguments", prim_perform_with_args},
	{83,  PRIM_LEAF | PRIM_TRYABLE, "isImmutable",    prim_is_immutable},
	{84,  PRIM_TRYABLE,             "setImmutable:",  prim_set_immutable},
	{85,  PRIM_TRYABLE,             "changeClassTo:", prim_change_class_to},
	{86,  PRIM_TRYABLE,             "allInstances",   prim_all_instances},
	{87,  0,                        "tryPrimitiveWithArgs", prim_try_primitive},
	{88,  PRIM_TRYABLE,             "becomeForward",  prim_become_forward},
	{89,  PRIM_TRYABLE,             "specialObjectsArray", prim_special_objects_array},

	{90,  PRIM_LEAF | PRIM_TRYABLE, "charValue",      prim_char_value},
	{91,  PRIM_LEAF | PRIM_TRYABLE, "charFromValue",  prim_char_from_value},
	{92,  PRIM_TRYABLE,             "stringAsUppercase", prim_string_upper},
	{93,  PRIM_TRYABLE,             "stringAsLowercase", prim_string_lower},

	{100, PRIM_LEAF | PRIM_TRYABLE, "stringAt",       prim_string_at},
	{101, PRIM_LEAF | PRIM_TRYABLE, "stringAtPut",    prim_string_at_put},
	{102, PRIM_LEAF | PRIM_TRYABLE, "stringHash",     prim_string_hash},
	{103, PRIM_LEAF | PRIM_TRYABLE, "stringCompare",  prim_string_compare},
	{104, PRIM_LEAF | PRIM_TRYABLE, "replaceFromToWithStartingAt", prim_replace_from_to},
	{105, PRIM_LEAF | PRIM_TRYABLE, "bytesUint16At",  prim_bytes_u16_at},
	{106, PRIM_LEAF | PRIM_TRYABLE, "bytesUint32At",  prim_bytes_u32_at},
	{107, PRIM_LEAF | PRIM_TRYABLE, "bytesInt16At",   prim_bytes_i16_at},
	{108, PRIM_TRYABLE,             "bytesFloat32At", prim_bytes_f32_at},
	{109, PRIM_LEAF | PRIM_TRYABLE, "bytesFloat32AtPut", prim_bytes_f32_at_put},
	{110, PRIM_LEAF | PRIM_TRYABLE, "bytesUint32AtPut",  prim_bytes_u32_at_put},
	{111, PRIM_TRYABLE,             "bytesFloat64At", prim_bytes_f64_at},
	{112, PRIM_LEAF | PRIM_TRYABLE, "bytesFloat64AtPut", prim_bytes_f64_at_put},
	{113, PRIM_LEAF | PRIM_TRYABLE, "bytesUint16BigEndianAt", prim_bytes_u16be_at},
	{114, PRIM_LEAF | PRIM_TRYABLE, "bytesInt16BigEndianAt",  prim_bytes_i16be_at},
	{115, PRIM_LEAF | PRIM_TRYABLE, "bytesUint32BigEndianAt", prim_bytes_u32be_at},
	{116, PRIM_LEAF | PRIM_TRYABLE, "stringCaseInsensitiveCompare", prim_string_ci_compare},
	{117, PRIM_LEAF | PRIM_TRYABLE, "stringIndexOf",  prim_string_index_of},
	{118, PRIM_LEAF | PRIM_TRYABLE, "stringIndexOfSubstring", prim_string_index_of_sub},

	{120, 0,                        "closureValue",   prim_closure_value},
	{121, 0,                        "closureValueWithArguments", prim_closure_value_args},

	{130, 0,                        "processResume",  prim_process_resume},
	{131, 0,                        "processSuspend", prim_process_suspend},
	{132, 0,                        "processorYield", prim_processor_yield},
	{133, 0,                        "semaphoreSignal",prim_semaphore_signal},
	{134, 0,                        "semaphoreWait",  prim_semaphore_wait},
	{135, PRIM_TRYABLE,             "processorLastPreempted", prim_last_preempted},
	{136, PRIM_TRYABLE,             "processorRelinquish",    prim_relinquish},
	{137, PRIM_TRYABLE,             "signalAtMilliseconds",   prim_signal_at_ms},
	{138, PRIM_TRYABLE,             "samplerInterval",        prim_sampler_noop},
	{139, PRIM_TRYABLE,             "allocationSampling",     prim_sampler_noop},
	{140, PRIM_TRYABLE,             "allocationSampleInfo",   prim_alloc_sample_info},
	{141, PRIM_TRYABLE,             "processCpuTime",         prim_process_cpu_time},
	{142, PRIM_TRYABLE,             "processStackInto",       prim_always_fail},
	{143, PRIM_TRYABLE,             "allocationSampleTake",   prim_alloc_sample_take},
	{144, PRIM_TRYABLE,             "samplerTickTake",        prim_sampler_tick_take},
	{145, PRIM_TRYABLE,             "stackLimit",             prim_stack_limit},
	{146, PRIM_TRYABLE,             "timeSlice",      prim_time_slice},

	{150, PRIM_TRYABLE,             "millisecondClock", prim_ms_clock},
	{151, PRIM_TRYABLE,             "microsecondClock", prim_us_clock},

	{160, 0,                        "quit",           prim_quit},
	{161, 0,                        "snapshot",       prim_snapshot},
	{162, PRIM_TRYABLE,             "gc",             prim_gc},
	{163, PRIM_TRYABLE,             "scavenge",       prim_scavenge},
	{164, PRIM_TRYABLE,             "vmStats",        prim_vm_stats},
	{165, PRIM_TRYABLE,             "flushMethodCache", prim_flush_cache},
	{166, PRIM_TRYABLE,             "flushCacheForSelector", prim_flush_cache_sel},
	{167, PRIM_TRYABLE,             "vmArguments",    prim_vm_arguments},
	{168, PRIM_TRYABLE,             "imagePath",      prim_image_path},
	{171, PRIM_TRYABLE,             "primitiveNames", prim_primitive_names},
	{173, PRIM_TRYABLE,             "vmBanner",       prim_vm_banner},
	{174, PRIM_TRYABLE,             "releaseMemory",  prim_release_memory},

	{180, PRIM_TRYABLE,             "jitParameters",  prim_always_fail},
	{181, PRIM_TRYABLE,             "jitCode",        prim_always_fail},
	{182, PRIM_TRYABLE,             "jitSendSites",   prim_always_fail},
	{183, 0,                        "jitWorkerTest",  prim_always_fail},

	{195, PRIM_TRYABLE,             "findNextUnwindContext", prim_find_unwind},
	{196, PRIM_TRYABLE,             "terminateTo",    prim_always_fail},
	{197, PRIM_TRYABLE,             "nextHandlerContext", prim_next_handler},
	{198, PRIM_TRYABLE,             "ensureMarker",   prim_always_fail},
	{199, PRIM_TRYABLE,             "onDoMarker",     prim_always_fail},

	{250, PRIM_TRYABLE,             "ffiBind",        prim_always_fail},
	{251, PRIM_TRYABLE,             "ffiInvoke",      prim_always_fail},
	{252, PRIM_TRYABLE,             "ffiVsyncBind",   prim_always_fail},
	{253, PRIM_TRYABLE,             "ffiVsyncPoll",   prim_always_fail},
	{254, PRIM_TRYABLE,             "ffiVsyncClose",  prim_always_fail},
	{255, PRIM_TRYABLE,             "ffiSDLLogBind",  prim_always_fail},
	{256, PRIM_TRYABLE,             "ffiSDLLogPoll",  prim_always_fail},
	{257, PRIM_TRYABLE,             "ffiSDLLogDropped", prim_always_fail},
	{258, PRIM_TRYABLE,             "ffiSDLLogClose", prim_always_fail},
	{259, PRIM_TRYABLE,             "ffiSDLLogProbe", prim_always_fail},
	{260, PRIM_TRYABLE,             "ffiExternalNotificationBind",  prim_always_fail},
	{261, PRIM_TRYABLE,             "ffiExternalNotificationPoll",  prim_always_fail},
	{262, PRIM_TRYABLE,             "ffiExternalNotificationClose", prim_always_fail},
	{263, PRIM_TRYABLE,             "ffiPrepare",     prim_ffi_prepare},
	{264, PRIM_TRYABLE,             "ffiBoundInvoke", prim_ffi_bound_invoke},
	{265, PRIM_TRYABLE,             "ffiBoundInvokeArray", prim_ffi_bound_invoke_array},

	{401, PRIM_TRYABLE,             "windowClose",    prim_always_fail},
	{404, PRIM_TRYABLE,             "windowDisplayScale", prim_always_fail},
	{406, PRIM_TRYABLE,             "windowShow",     prim_always_fail},
	{407, PRIM_TRYABLE,             "windowHide",     prim_always_fail},
	{408, PRIM_TRYABLE,             "windowRefreshRate", prim_always_fail},
	{409, PRIM_TRYABLE,             "setCursor",      prim_always_fail},
	{414, PRIM_TRYABLE,             "inputSemaphore", prim_always_fail},
	{416, PRIM_TRYABLE,             "vsyncSemaphore", prim_always_fail},
	{419, PRIM_TRYABLE,             "windowSetTextInputArea", prim_always_fail},
	{422, PRIM_TRYABLE,             "windowSetPosition", prim_always_fail},
	{457, PRIM_TRYABLE,             "gpuTextureSize", prim_always_fail},
	{470, PRIM_TRYABLE,             "machineSystemTable", prim_always_fail},
	{471, PRIM_TRYABLE,             "machineCall",    prim_always_fail},
	{472, PRIM_TRYABLE,             "machineRead",    prim_always_fail},
	{473, PRIM_TRYABLE,             "machineWrite",   prim_always_fail},
	{474, PRIM_TRYABLE,             "machineCopy",    prim_always_fail},
	{475, PRIM_TRYABLE,             "machineAllocate", prim_always_fail},
	{476, PRIM_TRYABLE,             "machineFree",    prim_always_fail},
	{477, PRIM_TRYABLE,             "machineBarrier", prim_always_fail},
	{478, PRIM_TRYABLE,             "machineWatch",   prim_always_fail},
	{480, PRIM_TRYABLE,             "rasterDraw",     prim_always_fail},
	{481, PRIM_TRYABLE,             "rasterFill",     prim_always_fail},
	{482, PRIM_TRYABLE,             "rasterBlit",     prim_always_fail},
	{483, PRIM_TRYABLE,             "rasterCopy",     prim_always_fail},
	{563, PRIM_TRYABLE,             "ptyResize",      prim_always_fail},
	{566, PRIM_TRYABLE,             "ptyClose",       prim_always_fail},
	{567, PRIM_TRYABLE,             "workClockStart", prim_always_fail},
	{568, PRIM_TRYABLE,             "workClockStop",  prim_always_fail},
	{569, PRIM_TRYABLE,             "workClockRunning", prim_always_fail},
	{570, PRIM_TRYABLE,             "workClockPaced", prim_always_fail},
	{571, PRIM_TRYABLE,             "ptyForeground",  prim_always_fail},
	{572, PRIM_TRYABLE,             "workClockNextFrame", prim_always_fail},
	{573, PRIM_TRYABLE,             "workClockHold",  prim_always_fail},
	{574, PRIM_TRYABLE,             "workClockRelease", prim_always_fail},
	{575, PRIM_TRYABLE,             "workClockHeldMicros", prim_always_fail},
	{576, PRIM_TRYABLE,             "workClockCharge", prim_always_fail},
	{577, PRIM_TRYABLE,             "workClockQuerying", prim_always_fail},
	{578, PRIM_TRYABLE,             "workClockSkipRealTime", prim_always_fail},
	{580, PRIM_TRYABLE,             "nicOpen",        prim_always_fail},
	{581, PRIM_TRYABLE,             "nicSend",        prim_always_fail},
	{582, PRIM_TRYABLE,             "nicReceive",     prim_always_fail},
	{583, PRIM_TRYABLE,             "nicSemaphore",   prim_always_fail},
	{584, PRIM_TRYABLE,             "nicStatus",      prim_always_fail},
};

static void init_primitives(void) {
	size_t n = sizeof(primSpecs) / sizeof(primSpecs[0]);
	for (size_t i = 0; i < n; i++) {
		int32_t num = primSpecs[i].number;
		primByNum[num] = primSpecs[i].fn;
		primNameByNum[num] = primSpecs[i].name;
		primFlagsByNum[num] = primSpecs[i].flags;
	}
	for (int i = 0; i < PF_MAX_FILES; i++) fileFds[i] = -1;
}

/* --- Interpreter --- */

static oop ctx_home(oop c) {
	oop cl;
	while ((cl = load_ref(c, CTX_CLOSURE)) != nilOop) c = load_ref(cl, BC_OUTER);
	return c;
}

static inline int16_t read_i16(const uint8_t *p) {
	uint16_t v = (uint16_t)p[0] | ((uint16_t)p[1] << 8);
	return (int16_t)v;
}

static bool check_stack_overflow(void) {
	if (stackLimit <= 0) return false;
	int64_t depth = 0;
	size_t bytes = 0;
	for (oop c = activeCtx; is_ptr(c) && c != nilOop; c = load_ref(c, CTX_SENDER)) {
		depth++;
		bytes += obj_bytes(c);
	}
	if (depth <= stackLimit && bytes <= maxHeapBytes / 4) return false;
	oop sel = special(SO_SEL_STACKOVERFLOW);
	oop m = lookup_method(raw_class(activeCtx), sel);
	if (!m || !is_ptr(m) || method_prim(m) != 0 || load_ref(m, CM_NUMARGS) != int_oop(1))
		return false;
	int64_t ntemps = int_val(load_ref(m, CM_NUMTEMPS));
	int64_t fsize = int_val(load_ref(m, CM_FRAMESIZE));
	if (fsize < 1 + ntemps) fsize = 1 + ntemps;
	tmpRoots[0] = m;
	mark_chain_escaped(activeCtx);
	oop ctx = alloc_context((uint32_t)(fsize + CTX_SLACK));
	oop *s = slots_of(ctx);
	s[CTX_SENDER]   = activeCtx;
	s[CTX_RECEIVER] = activeCtx;
	s[CTX_PC]       = int_oop(0);
	s[CTX_STACKP]   = int_oop(1 + ntemps);
	s[CTX_METHOD]   = tmpRoots[0];
	s[CTX_FIXED]    = int_oop(depth);
	tmpRoots[0] = nilOop;
	activeCtx = ctx;
	return true;
}

static void interpret(void) {
	oop ss = special(SO_SPECIAL_SELECTORS);
	for (int i = 0; i < 32; i++) {
		specialArgc[i] = (is_ptr(ss) && (uint32_t)i < num_slots(ss))
			? selector_argc(load_ref(ss, (uint64_t)i)) : 0;
	}

	uint8_t *bcs, *ip;
	oop *fp, *sp, *lits;
	oop sel, cls;
	int32_t argc;

#define LOAD_CTX() do { \
	oop *_s = slots_of(activeCtx); \
	oop _m = _s[CTX_METHOD]; \
	bcs = bytes_of(load_ref(_m, CM_BYTECODES)); \
	lits = slots_of(load_ref(_m, CM_LITERALS)); \
	fp = _s + CTX_FIXED; \
	sp = fp + int_val(_s[CTX_STACKP]) - 1; \
	if (!is_int(_s[CTX_PC])) fatal("resuming a dead context"); \
	ip = bcs + int_val(_s[CTX_PC]); \
} while (0)

#define SAVE_CTX() do { \
	oop *_s = slots_of(activeCtx); \
	_s[CTX_PC] = int_oop((int64_t)(ip - bcs)); \
	_s[CTX_STACKP] = int_oop((int64_t)(sp - fp + 1)); \
} while (0)

#define PUSH(v) do { *++sp = (v); } while (0)

	LOAD_CTX();

	for (;;) {
		uint8_t op = *ip++;
dispatch_op:
		if (op < 0x10) { PUSH(fp[op]); continue; }
		if (op < 0x20) { PUSH(load_ref(fp[-1], (uint64_t)(op - 0x10))); continue; }
		if (op < 0x40) { PUSH(lits[op - 0x20]); continue; }
		if (op < 0x60) { PUSH(load_ref(lits[op - 0x40], ASSOC_VALUE)); continue; }
		if (op >= 0x60 && op <= 0x67) { fp[op & 7] = *sp--; continue; }
		if (op >= 0xC0 && op <= 0xEF) {
			sel = lits[op & 15];
			argc = (op - 0xC0) >> 4;
			goto do_send;
		}
		if (op >= 0xF0 && op <= 0xFB) {
			int k = (op - 0xF0) % 6;
			oop a = fp[ip[0]];
			oop b = (op < 0xF6) ? lits[ip[1]] : int_oop((int8_t)ip[1]);
			ip += 2;
			if (is_int(a & b)) {
				if (k == 0) {
					int64_t r;
					if (!__builtin_add_overflow((int64_t)a, (int64_t)b - 1, &r)) { PUSH((oop)r); continue; }
				} else if (k == 1) {
					int64_t r;
					if (!__builtin_sub_overflow((int64_t)a, (int64_t)b - 1, &r)) { PUSH((oop)r); continue; }
				} else {
					bool c = (k == 2) ? ((int64_t)a < (int64_t)b)
					       : (k == 3) ? ((int64_t)a > (int64_t)b)
					       : (k == 4) ? ((int64_t)a <= (int64_t)b)
					       : ((int64_t)a >= (int64_t)b);
					PUSH(bool_oop(c));
					continue;
				}
			}
			PUSH(a); PUSH(b);
			op = (uint8_t)(0xA0 + k);
			goto dispatch_op;
		}
		switch (op) {
		case 0x70: PUSH(fp[-1]); break;
		case 0x71: PUSH(trueOop); break;
		case 0x72: PUSH(falseOop); break;
		case 0x73: PUSH(nilOop); break;
		case 0x74: PUSH(int_oop(0)); break;
		case 0x75: PUSH(int_oop(1)); break;
		case 0x76: mark_chain_escaped(activeCtx); PUSH(activeCtx); break;
		case 0x77: { oop v = *sp; PUSH(v); break; }
		case 0x78: sp--; break;
		case 0x7A: PUSH(fp[-1]); /* fallthrough */
		case 0x79:
		case 0x7B: {
			oop res = *sp;
			oop dead = activeCtx;
			oop *s = slots_of(dead);
			oop sender = s[CTX_SENDER];
			if (sender == nilOop || !is_int(load_ref(sender, CTX_PC))) {
				mark_chain_escaped(dead);
				*sp = dead;
				PUSH(res);
				sel = special(SO_SEL_CANNOTRETURN);
				argc = 1;
				goto do_send;
			}
			s[CTX_PC] = nilOop;
			s[CTX_SENDER] = nilOop;
			activeCtx = sender;
			free_dead_ctx(dead);
			LOAD_CTX();
			PUSH(res);
			break;
		}
		case 0x7C: {
			oop res = *sp;
			oop home = ctx_home(activeCtx);
			if (!is_int(load_ref(home, CTX_PC))) goto cannot_return;
			oop hs = load_ref(home, CTX_SENDER);
			if (hs == nilOop || !is_int(load_ref(hs, CTX_PC))) goto cannot_return;
			oop c = activeCtx, marked = 0;
			for (;;) {
				if (c == nilOop) goto cannot_return;
				if (!marked && load_ref(c, CTX_CLOSURE) == nilOop
				    && (method_prim(load_ref(c, CTX_METHOD)) & CM_PRIM_MASK) == PRIM_ENSURE_MARKER)
					marked = c;
				if (c == home) break;
				c = load_ref(c, CTX_SENDER);
			}
			if (marked) {
				mark_chain_escaped(activeCtx);
				*sp = activeCtx;
				PUSH(res);
				PUSH(marked);
				sel = special(SO_SEL_ABOUTTORETURN);
				argc = 2;
				goto do_send;
			}
			c = activeCtx;
			for (;;) {
				oop next = load_ref(c, CTX_SENDER);
				store_ref(c, CTX_PC, nilOop);
				store_ref(c, CTX_SENDER, nilOop);
				free_dead_ctx(c);
				if (c == home) break;
				c = next;
			}
			activeCtx = hs;
			LOAD_CTX();
			PUSH(res);
			break;
cannot_return:
			mark_chain_escaped(activeCtx);
			*sp = activeCtx;
			PUSH(res);
			sel = special(SO_SEL_CANNOTRETURN);
			argc = 1;
			goto do_send;
		}
		case 0x80: PUSH(fp[*ip++]); break;
		case 0x81: PUSH(load_ref(fp[-1], *ip++)); break;
		case 0x82: PUSH(lits[*ip++]); break;
		case 0x83: PUSH(load_ref(lits[*ip++], ASSOC_VALUE)); break;
		case 0x84: fp[*ip++] = *sp; break;
		case 0x85:
		case 0x88: {
			uint8_t idx = *ip++;
			oop r = fp[-1];
			if (is_immutable(r)) {
				oop v = *sp;
				*sp = r;
				PUSH(v);
				PUSH(int_oop(idx + 1));
				sel = special(SO_SEL_ATTEMPTTOASSIGN);
				argc = 2;
				goto do_send;
			}
			store_ref(r, idx, *sp);
			break;
		}
		case 0x86: store_ref(lits[*ip++], ASSOC_VALUE, *sp); break;
		case 0x87: fp[*ip++] = *sp--; break;
		case 0x89: store_ref(lits[*ip++], ASSOC_VALUE, *sp--); break;
		case 0x8A:
		case 0x8B:
		case 0x8C: {
			int d = ip[0];
			uint8_t idx = ip[1];
			ip += 2;
			oop cl = load_ref(activeCtx, CTX_CLOSURE);
			oop c = load_ref(cl, BC_OUTER);
			while (--d > 0) c = load_ref(load_ref(c, CTX_CLOSURE), BC_OUTER);
			if (op == 0x8A) PUSH(load_ref(c, (uint64_t)(CTX_FIXED + idx)));
			else {
				store_ref(c, (uint64_t)(CTX_FIXED + idx), *sp);
				if (op == 0x8C) sp--;
			}
			break;
		}
		case 0x8D:
			sel = lits[ip[0]];
			argc = ip[1];
			ip += 2;
			goto do_send;
		case 0x8E:
			sel = lits[ip[0]];
			argc = ip[1];
			ip += 2;
			cls = load_ref(load_ref(load_ref(activeCtx, CTX_METHOD), CM_CLASS), BEH_SUPERCLASS);
			goto do_lookup;
		case 0x8F: {
			uint8_t na = ip[0], nt = ip[1], fs = ip[2];
			int64_t size = ((int64_t)ip[3] << 8) | ip[4];
			ip += 5;
			int64_t startpc = (int64_t)(ip - bcs);
			mark_ctx_escaped(activeCtx);
			SAVE_CTX();
			oop bc = clsBlock;
			int64_t isize = int_val(load_ref(bc, BEH_FORMAT)) & CLS_INSTSIZE_MASK;
			oop b = alloc_obj(bc, F_FIXED, (uint64_t)(isize < 5 ? 5 : isize));
			LOAD_CTX();
			oop *bs = slots_of(b);
			bs[BC_OUTER]     = activeCtx;
			bs[BC_STARTPC]   = int_oop(startpc);
			bs[BC_NUMARGS]   = int_oop(na);
			bs[BC_NUMTEMPS]  = int_oop(nt);
			bs[BC_FRAMESIZE] = int_oop(fs);
			PUSH(b);
			ip += size;
			break;
		}
		case 0x90: {
			int16_t off = read_i16(ip);
			ip += 2 + off;
			if (off < 0 && (++sendCounter & 4095) == 0) {
				SAVE_CTX();
				handle_interrupts();
				LOAD_CTX();
			}
			break;
		}
		case 0x91:
		case 0x92: {
			oop v = *sp--;
			int16_t off = read_i16(ip);
			ip += 2;
			if (v == (op == 0x91 ? trueOop : falseOop)) {
				ip += off;
				if (off < 0 && (++sendCounter & 4095) == 0) {
					SAVE_CTX();
					handle_interrupts();
					LOAD_CTX();
				}
			} else if (v != (op == 0x91 ? falseOop : trueOop)) {
				ip -= 3;
				PUSH(v);
				sel = special(SO_SEL_MUSTBEBOOLEAN);
				argc = 0;
				goto do_send;
			}
			break;
		}
		case 0x93: {
			int16_t v = read_i16(ip);
			ip += 2;
			PUSH(int_oop(v));
			break;
		}
		case 0x94: {
			uint8_t n = *ip++;
			SAVE_CTX();
			oop a = alloc_obj(clsArray, F_VAR, n);
			LOAD_CTX();
			sp -= n;
			if (n > 0) memcpy(slots_of(a), sp + 1, (size_t)n * sizeof(oop));
			PUSH(a);
			break;
		}
		case 0x97: {
			oop a = fp[ip[0]], b = fp[ip[1]];
			uint8_t op2 = ip[2];
			ip += 3;
			PUSH(a); PUSH(b);
			op = op2;
			goto dispatch_op;
		}
		case 0x98: {
			oop a = fp[ip[0]], b = lits[ip[1]];
			uint8_t op2 = ip[2];
			ip += 3;
			PUSH(a); PUSH(b);
			op = op2;
			goto dispatch_op;
		}
		case 0x99: {
			oop a = fp[ip[0]], b = int_oop((int8_t)ip[1]);
			uint8_t op2 = ip[2];
			ip += 3;
			PUSH(a); PUSH(b);
			op = op2;
			goto dispatch_op;
		}
		case 0x9A: case 0x9B: case 0x9C: case 0x9D: case 0x9E: case 0x9F: {
			oop a = fp[ip[0]], b = fp[ip[1]];
			ip += 2;
			PUSH(a); PUSH(b);
			op = (uint8_t)(0xA0 + (op - 0x9A));
			goto dispatch_op;
		}
		/* Special selectors 0xA0..0xBF with SmallInteger & common fast paths */
		case 0xA0: {
			oop a = sp[-1], b = sp[0];
			if (is_int(a & b)) {
				int64_t r;
				if (!__builtin_add_overflow((int64_t)a, (int64_t)b - 1, &r)) {
					*--sp = (oop)r; break;
				}
			}
			goto send_special;
		}
		case 0xA1: {
			oop a = sp[-1], b = sp[0];
			if (is_int(a & b)) {
				int64_t r;
				if (!__builtin_sub_overflow((int64_t)a, (int64_t)b - 1, &r)) {
					*--sp = (oop)r; break;
				}
			}
			goto send_special;
		}
		case 0xA2: case 0xA3: case 0xA4: case 0xA5: case 0xA6: case 0xA7: {
			oop a = sp[-1], b = sp[0];
			if (is_int(a & b)) {
				bool c = (op == 0xA2) ? ((int64_t)a < (int64_t)b)
				       : (op == 0xA3) ? ((int64_t)a > (int64_t)b)
				       : (op == 0xA4) ? ((int64_t)a <= (int64_t)b)
				       : (op == 0xA5) ? ((int64_t)a >= (int64_t)b)
				       : (op == 0xA6) ? (a == b) : (a != b);
				*--sp = bool_oop(c);
				break;
			}
			goto send_special;
		}
		case 0xA8: {
			oop a = sp[-1], b = sp[0];
			if (is_int(a & b)) {
				int64_t r;
				if (!__builtin_mul_overflow(int_val(a), int_val(b), &r) && int_fits(r)) {
					*--sp = int_oop(r); break;
				}
			}
			goto send_special;
		}
		case 0xAE: {
			oop a = sp[-1], b = sp[0];
			if (is_int(a & b)) { *--sp = a & b; break; }
			goto send_special;
		}
		case 0xAF: {
			oop a = sp[-1], b = sp[0];
			if (is_int(a & b)) { *--sp = a | b; break; }
			goto send_special;
		}
		case 0xB0: {
			oop a = sp[-1], b = sp[0];
			if (is_int(b) && is_ptr(a)) {
				oop c = raw_class(a);
				uint64_t k = (uint64_t)(int_val(b) - 1);
				if (c == clsArray && k < num_slots(a)) { *--sp = slots_of(a)[k]; break; }
				if (c == clsBytestring && k < byte_size(a)) { *--sp = char_oop(bytes_of(a)[k]); break; }
				if (c == clsBytearray && k < byte_size(a)) { *--sp = int_oop(bytes_of(a)[k]); break; }
			}
			goto send_special;
		}
		case 0xB1: {
			oop o = sp[-2], a = sp[-1], v = sp[0];
			if (is_int(a) && is_ptr(o) && !is_immutable(o)) {
				oop c = raw_class(o);
				uint64_t k = (uint64_t)(int_val(a) - 1);
				if (c == clsArray && k < num_slots(o)) {
					store_ref(o, k, v); sp -= 2; *sp = v; break;
				}
				if (c == clsBytestring && is_char(v) && char_val(v) < 256 && k < byte_size(o)) {
					bytes_of(o)[k] = (uint8_t)char_val(v); sp -= 2; *sp = v; break;
				}
				if (c == clsBytearray && is_int(v) && (uint64_t)int_val(v) < 256 && k < byte_size(o)) {
					bytes_of(o)[k] = (uint8_t)int_val(v); sp -= 2; *sp = v; break;
				}
			}
			goto send_special;
		}
		case 0xB2: {
			oop b = *sp;
			if (is_ptr(b)) {
				oop c = raw_class(b);
				if (c == clsArray) { *sp = int_oop(num_slots(b)); break; }
				if (c == clsBytestring || c == clsBytearray) { *sp = int_oop((int64_t)byte_size(b)); break; }
			}
			goto send_special;
		}
		case 0xB3: sp[-1] = bool_oop(sp[-1] == sp[0]); sp--; break;
		case 0xB4: sp[-1] = bool_oop(sp[-1] != sp[0]); sp--; break;
		case 0xB5:
		case 0xB6:
		case 0xBE: {
			int32_t n = (op == 0xB5) ? 0 : (op == 0xB6 ? 1 : 2);
			oop bl = sp[-n];
			if (is_ptr(bl) && raw_class(bl) == clsBlock && load_ref(bl, BC_NUMARGS) == int_oop(n)) {
				SAVE_CTX();
				activate_block(n, false);
				LOAD_CTX();
				break;
			}
			goto send_special;
		}
		case 0xBB:
		case 0xBC: {
			oop b = *sp;
			if (is_ptr(b) && raw_class(b) == clsPoint) { *sp = load_ref(b, (uint64_t)(op - 0xBB)); break; }
			goto send_special;
		}
		case 0xBD: *sp = receiver_class(*sp); break;
		case 0xA9: case 0xAA: case 0xAB: case 0xAC: case 0xAD:
		case 0xB7: case 0xB8: case 0xB9: case 0xBA: case 0xBF:
send_special:
			sel = load_ref(special(SO_SPECIAL_SELECTORS), (uint64_t)(op - 0xA0));
			argc = specialArgc[op - 0xA0];
			goto do_send;
		default:
			SAVE_CTX();
			fatal("unknown bytecode 0x%02X", op);
		}
		continue;

do_send:
		cls = receiver_class(sp[-argc]);
do_lookup:;
		CacheEntry *e = &cache[cache_index(cls, sel)];
		if (e->cls != cls || e->sel != sel) {
			e = fill_cache(cls, sel);
			if (!e) {
				oop dnu = special(SO_SEL_DNU);
				if (sel == dnu) {
					SAVE_CTX();
					oop msg = *sp;
					fprintf(stderr, "samaltak: doesNotUnderstand: not understood (");
					print_class_name(cls, stderr);
					fputs(">>", stderr);
					print_symbol((is_ptr(msg) && num_slots(msg) > 0) ? load_ref(msg, MSG_SELECTOR) : nilOop, stderr);
					fputs(")\n", stderr);
					fatal("recursive doesNotUnderstand:");
				}
				SAVE_CTX();
				tmpRoots[1] = sel;
				tmpRoots[2] = cls;
				oop argsArr = alloc_obj(clsArray, F_VAR, (uint64_t)argc);
				LOAD_CTX();
				if (argc > 0) memcpy(slots_of(argsArr), sp - argc + 1, (size_t)argc * sizeof(oop));
				tmpRoots[3] = argsArr;
				oop mc = clsMessage;
				int64_t isize = int_val(load_ref(mc, BEH_FORMAT)) & CLS_INSTSIZE_MASK;
				oop msg = alloc_obj(mc, F_FIXED, (uint64_t)(isize < 2 ? 2 : isize));
				LOAD_CTX();
				store_ref(msg, MSG_SELECTOR, tmpRoots[1]);
				store_ref(msg, MSG_ARGS, tmpRoots[3]);
				cls = tmpRoots[2];
				tmpRoots[1] = tmpRoots[2] = tmpRoots[3] = nilOop;
				sp -= argc;
				PUSH(msg);
				sel = special(SO_SEL_DNU);
				argc = 1;
				goto do_lookup;
			}
		}

		int32_t ecode = -1;
		oop newMethod = e->method;
		int32_t newTemps = e->ntemps;
		int32_t newFsize = e->fsize;

		if (e->kind != 0) {
			if (e->kind & K_LEAF) {
				primNargs = argc;
				primBase = sp - argc;
				primStatus = PS_NONE;
				e->prim();
				if (primStatus == PS_OK) {
					sp -= argc;
					*sp = primResult;
					primResult = nilOop;
					continue;
				}
				if (primErrorCode >= 0 && newTemps > 0 && (method_prim(newMethod) & CM_PRIM_ERROR_FLAG))
					ecode = primErrorCode;
				goto activate_method;
			}
			if (e->kind & K_CONST) {
				oop v = e->qconst ? e->qconst : sp[-argc];
				sp -= argc;
				*sp = v;
				if (finalizationPending) {
					SAVE_CTX();
					handle_interrupts();
					LOAD_CTX();
				}
				continue;
			}
			if ((e->kind & K_QUICK) && argc == 0) {
				oop r = *sp;
				if (is_ptr(r) && format_of(r) <= F_FIXVAR && num_slots(r) > (uint32_t)e->quick) {
					*sp = load_ref(r, (uint64_t)e->quick);
					continue;
				}
			}
			if ((e->kind & K_SETTER) && e->nset == argc && argc != 0) {
				oop r = sp[-argc];
				if (is_ptr(r) && !is_immutable(r) && format_of(r) <= F_FIXVAR) {
					uint32_t ns = num_slots(r);
					bool ok = true;
					for (int k = 0; k < argc; k++) if (e->setIvar[k] >= ns) ok = false;
					if (ok) {
						for (int k = 0; k < argc; k++) store_ref(r, e->setIvar[k], sp[-argc + 1 + k]);
						sp -= argc;
						*sp = r;
						continue;
					}
				}
			}
			if (e->prim) {
				SAVE_CTX();
				primNargs = argc;
				primBase = sp - argc;
				primBaseIndex = primBase - fp;
				uint64_t ep = gcEpoch;
				tmpRoots[0] = newMethod;
				primStatus = PS_NONE;
				e->prim();
				if (primStatus == PS_OK) {
					if (gcEpoch != ep) LOAD_CTX();
					sp -= argc;
					*sp = primResult;
					primResult = nilOop;
					tmpRoots[0] = nilOop;
					continue;
				}
				if (primStatus == PS_SWITCHED) {
					tmpRoots[0] = nilOop;
					LOAD_CTX();
					continue;
				}
				if (primStatus == PS_RESEND) {
					tmpRoots[0] = nilOop;
					LOAD_CTX();
					sel = resendSelector;
					argc = resendArgc;
					goto do_send;
				}
				if (gcEpoch != ep) LOAD_CTX();
				newMethod = tmpRoots[0];
				tmpRoots[0] = nilOop;
				if (primErrorCode >= 0 && newTemps > 0 && (method_prim(newMethod) & CM_PRIM_ERROR_FLAG))
					ecode = primErrorCode;
			}
		}

activate_method:;
		SAVE_CTX();
		tmpRoots[0] = newMethod;
		oop ctx = alloc_context((uint32_t)(newFsize + CTX_SLACK));
		newMethod = tmpRoots[0];
		tmpRoots[0] = nilOop;
		oop *oldSlots = slots_of(activeCtx);
		int64_t oldSp = int_val(oldSlots[CTX_STACKP]);
		int64_t base = oldSp - 1 - argc;
		oop *src = oldSlots + CTX_FIXED + base;
		oop *cs = slots_of(ctx);
		cs[CTX_SENDER]   = activeCtx;
		cs[CTX_PC]       = int_oop(0);
		cs[CTX_STACKP]   = int_oop(argc + newTemps);
		cs[CTX_METHOD]   = newMethod;
		cs[CTX_CLOSURE]  = nilOop;
		cs[CTX_RECEIVER] = src[0];
		for (int32_t k = 0; k < argc; k++) cs[CTX_FIXED + k] = src[1 + k];
		if (ecode >= 0) cs[CTX_FIXED + argc] = int_oop(ecode);
		oldSlots[CTX_STACKP] = int_oop(base);
		activeCtx = ctx;

		if (finalizationPending || (++sendCounter & 4095) == 0) {
			if (!check_stack_overflow()) handle_interrupts();
		}
		LOAD_CTX();
	}
#undef LOAD_CTX
#undef SAVE_CTX
#undef PUSH
}

/* --- Entry point --- */

int main(int argc, char **argv) {
	int i = 1;
	while (i < argc && argv[i][0] == '-') {
		if (strcmp(argv[i], "--max-heap") == 0 && i + 1 < argc) {
			maxHeapBytes = (size_t)atol(argv[++i]) << 20;
		} else if (strcmp(argv[i], "--eden") == 0 && i + 1 < argc) {
			edenBytes = (size_t)atol(argv[++i]) << 20;
		} else if (strcmp(argv[i], "--headless") == 0) {
			/* bootvm is always headless */
		} else if ((strcmp(argv[i], "--jit") == 0 || strcmp(argv[i], "--jit-threshold") == 0
		            || strcmp(argv[i], "--jit-osr") == 0 || strcmp(argv[i], "--jit-opt") == 0
		            || strcmp(argv[i], "--jit-flags") == 0 || strcmp(argv[i], "--jit-cache") == 0)
		           && i + 1 < argc) {
			i++;
		} else {
			fprintf(stderr, "usage: bootvm [--max-heap MB] [--eden MB] image [--headless] [args...]\n");
			return 64;
		}
		i++;
	}
	if (i >= argc) {
		fprintf(stderr, "usage: bootvm [--max-heap MB] [--eden MB] image [--headless] [args...]\n");
		return 64;
	}
	const char *image = argv[i];
	vmArgc = argc;
	vmArgv = argv;
	vmArgsStart = i + 1;

	startUs = raw_now_us();
	sliceStartUs = startUs;
	init_primitives();
	gc_init_heap();
	load_image(image);

	oop proc = active_process();
	oop ctx = load_ref(proc, PROC_SUSPENDED);
	if (!is_ptr(ctx) || ctx == nilOop) fatal("image has no active context");
	activeCtx = ctx;
	store_ref(proc, PROC_SUSPENDED, nilOop);
	for (int k = 0; k < 8; k++) tmpRoots[k] = nilOop;
	primResult = nilOop;
	resendSelector = nilOop;
	lastPreempted = nilOop;

	interpret();
	return 0;
}

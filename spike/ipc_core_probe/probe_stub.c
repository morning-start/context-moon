// Probe-only helpers: stdio flush (redirected stdout is fully buffered) and exit.
#include <stdio.h>
#include <moonbit.h>

MOONBIT_FFI_EXPORT void cm_probe_flush(void) { fflush(NULL); }

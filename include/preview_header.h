/**
 * @file preview_header.h
 * @brief Gate a whole header when preview APIs are disabled
 * @ingroup preview
 *
 * Include this inside the preview header's include guard. Only use it for
 * headers that are not reachable from rdk.h. Mark individual declarations
 * with LIBDRAGON_PREVIEW_API or LIBDRAGON_PREVIEW_SYM instead.
 */

/* Deliberately no include guard: diagnose each preview header's first inclusion. */
#include "preview.h"

#if !defined(__LIBDRAGON_INTERNAL_BUILD)
#if defined(LIBDRAGON_PREVIEW) && LIBDRAGON_PREVIEW == 1
/* #warning works in system headers without enabling -Wsystem-headers, which
 * GCC does not reliably restore on diagnostic pop. Unlike GCC warning pragmas,
 * #warning has a warning option, so it can remain nonfatal under -Werror.
 * Its text cannot expand macros; keep it in sync with __LIBDRAGON_PREVIEW_MSG_WARN.
 */
#pragma GCC diagnostic push
#pragma GCC diagnostic warning "-Wcpp"
#warning libdragon preview API: set LIBDRAGON_PREVIEW=2 in your Makefile (before including n64.mk) to silence this
#pragma GCC diagnostic pop
#elif !LIBDRAGON_HAVE_PREVIEW
__LIBDRAGON_PREVIEW_PRAGMA(GCC error __LIBDRAGON_PREVIEW_MSG)
#endif
#endif

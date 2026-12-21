#!/usr/bin/env bash

# Check that preview APIs are locked for a stable project, warned-about for
# LIBDRAGON_PREVIEW=1, and fully unlocked for LIBDRAGON_PREVIEW=2.
#
# This is what makes the single-branch model safe to rely on: a stable project
# must keep building even though the headers it includes also declare preview
# APIs, and it must not be able to reach those APIs by accident.

set -uo pipefail

: "${N64_CC:?}"
: "${N64_CFLAGS:?}"
: "${N64_CXX:?}"
: "${N64_CXXFLAGS:?}"
: "${N64_INCLUDEDIR:?}"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0

# build <stable|preview|warning> <source> [c|c++] [extra flags...]
# Compiles a snippet, leaving the diagnostics in $output and the compiler exit
# code in $status. This has to be a real compilation rather than -fsyntax-only,
# as the error attribute is only reported once the compiler knows that the call
# survived optimization.
build() {
    local preview=""
    local compiler="$N64_CC"
    local flags="$N64_CFLAGS"
    local extension=c

    if [ "${3:-c}" = "c++" ]; then
        compiler="$N64_CXX"
        flags="$N64_CXXFLAGS"
        extension=cpp
    fi

    case "$1" in
    warning) preview=-DLIBDRAGON_PREVIEW=1 ;;
    preview) preview=-DLIBDRAGON_PREVIEW=2 ;;
    esac
    printf '%s\n' "$2" > "$tmp/snippet.$extension"
    # Treat the SDK headers as system headers even with a separately staged SDK.
    # Otherwise tests could miss a suppressed preview diagnostic.
    output=$($compiler $flags $preview -fdiagnostics-color=never \
        -isystem "$N64_INCLUDEDIR" "${@:4}" \
        -c -o "$tmp/snippet.o" "$tmp/snippet.$extension" 2>&1)
    status=$?
}

fail() {
    echo "FAIL: $*"
    failures=$((failures + 1))
}

# expect <stable|preview|warning> <compiles|rejected> <description> <source>
expect() {
    build "$1" "$4"
    case "$2" in
    compiles)
        if [ $status -ne 0 ]; then
            fail "[$1] $3: expected to compile"
            echo "$output"
        fi
        ;;
    rejected)
        if [ $status -eq 0 ]; then
            fail "[$1] $3: expected to be rejected, but it compiled"
        fi
        ;;
    esac
}

# expect_diagnostic <stable|preview|warning> <description> <source>
# Like expect, but only requires the preview message to be reported, without
# caring whether it was reported as an error or as a warning.
expect_diagnostic() {
    build "$1" "$3"
    if ! grep -q 'libdragon preview API' <<< "$output"; then
        fail "[$1] $2: expected a preview diagnostic"
        echo "$output"
    fi
}

# expect_warning <description> <source> [c|c++] [extra flags...]
# Warning mode must both compile and emit a preview warning (not an error).
expect_warning() {
    build warning "$2" "${3:-c}" "${@:4}"
    if [ $status -ne 0 ]; then
        fail "[warning] $1: expected to compile"
        echo "$output"
    elif ! grep -q 'warning:.*libdragon preview API' <<< "$output"; then
        fail "[warning] $1: expected a preview warning"
        echo "$output"
    fi
}

# A stable project must keep building even though rdk.h also declares
# preview APIs.
expect stable compiles "including rdk.h" '
#include <rdk.h>
'
expect preview compiles "including rdk.h" '
#include <rdk.h>
'
expect warning compiles "including rdk.h" '
#include <rdk.h>
'

# Headers that the user includes explicitly are locked as a whole.
for header in GL/gl.h GL/glu.h GL/gl_integration.h; do
    expect stable rejected "including $header" "
#include <$header>
"
    expect preview compiles "including $header" "
#include <$header>
"
    expect_warning "including $header" "
#include <$header>
"
done

# Single entry points reached through rdk.h are locked one at a time.
expect stable rejected "calling a preview function" '
#include <rdk.h>
float f(void) { return model64_anim_get_length(0, "anim"); }
'
expect preview compiles "using a preview API" '
#include <rdk.h>
float f(void) { model64_t *m = model64_load("x"); return model64_anim_get_length(m, "anim"); }
'

# Warning mode: the call must succeed, but still emit a preview diagnostic.
expect warning compiles "calling a preview function" '
#include <rdk.h>
float f(void) { return model64_anim_get_length(0, "anim"); }
'
expect_diagnostic warning "calling a preview function warns" '
#include <rdk.h>
float f(void) { return model64_anim_get_length(0, "anim"); }
'

# Taking the address of a preview function sidesteps the error attribute, so
# only the deprecated backstop reports it.
expect_diagnostic stable "taking the address of a preview function" '
#include <rdk.h>
void *p = (void*)model64_free;
'

# LIBDRAGON_PREVIEW_SYM uses unavailable on fields: layout stays visible for
# ABI reasons, but reading the field is an error without preview.
expect stable rejected "accessing a preview struct field" '
#include <preview.h>
typedef struct {
    int a;
    LIBDRAGON_PREVIEW_SYM int b;
} probe_t;
int f(probe_t *p) { return p->b; }
'
expect preview compiles "accessing a preview struct field" '
#include <preview.h>
typedef struct {
    int a;
    LIBDRAGON_PREVIEW_SYM int b;
} probe_t;
int f(probe_t *p) { return p->b; }
'
expect warning compiles "accessing a preview struct field" '
#include <preview.h>
typedef struct {
    int a;
    LIBDRAGON_PREVIEW_SYM int b;
} probe_t;
int f(probe_t *p) { return p->b; }
'
expect_diagnostic warning "accessing a preview struct field warns" '
#include <preview.h>
typedef struct {
    int a;
    LIBDRAGON_PREVIEW_SYM int b;
} probe_t;
int f(probe_t *p) { return p->b; }
'

# Enabling -Wsystem-headers in the old header guard leaked past diagnostic pop
# and exposed -Wshadow warnings in libstdc++ after including a preview header.
expect_warning "including functional after a preview header" '
#include <GL/gl.h>
#include <functional>
std::function<void(int)> callback;
' c++ -Werror=shadow

headers='
#include <GL/gl.h>
#include <GL/glu.h>
#include <GL/gl_integration.h>
#include <GL/gl.h>
#include <GL/glu.h>
#include <GL/gl_integration.h>
'

shadow_source='
static inline int shadow_example(void)
{
    int value = 1;
    int result;

    {
        int value = 2;
        result = value;
    }

    return value + result;
}
'
printf '%s\n' "$shadow_source" > "$tmp/shadow.h"

for language in c c++; do
    # The helper must be repeatable, while the public headers remain guarded.
    build warning "$headers" "$language"
    warning_count=$(grep -c 'warning:.*libdragon preview API' <<< "$output")
    if [ $status -ne 0 ] || [ "$warning_count" -ne 3 ]; then
        fail "[$language] expected one warning for each gated header"
        echo "$output"
    fi

    system_source="$headers
#include <shadow.h>
"
    build warning "$system_source" "$language" -Werror=shadow -isystem "$tmp"
    if [ $status -ne 0 ]; then
        fail "[$language] system-header warnings should remain suppressed"
        echo "$output"
    fi

    build warning "$system_source" "$language" -Werror=shadow -isystem "$tmp" -Wsystem-headers
    if [ $status -eq 0 ] || ! grep -q '\[-Werror=shadow\]' <<< "$output"; then
        fail "[$language] explicit system-header warnings should remain enabled"
        echo "$output"
    fi

    build warning "$headers
$shadow_source" "$language" -Werror=shadow
    if [ $status -eq 0 ] || ! grep -q '\[-Werror=shadow\]' <<< "$output"; then
        fail "[$language] user shadow warnings should remain errors"
        echo "$output"
    fi

    caller_warning="$headers
#warning caller warning
"
    build warning "$caller_warning" "$language" -Werror=cpp
    if [ $status -eq 0 ] || ! grep -q '\[-Werror=cpp\]' <<< "$output"; then
        fail "[$language] caller preprocessor warnings should remain errors"
        echo "$output"
    fi

    build warning "$caller_warning" "$language" -Wno-cpp
    warning_count=$(grep -c 'warning:' <<< "$output")
    if [ $status -ne 0 ] || [ "$warning_count" -ne 3 ]; then
        fail "[$language] caller -Wno-cpp should be restored after preview warnings"
        echo "$output"
    fi
done

if [ $failures -ne 0 ]; then
    echo "$failures preview check(s) failed"
    exit 1
fi

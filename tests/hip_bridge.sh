#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# hip/: the spec files name every wrapper, a destroyed FFT plan serves the next transform of its size, and the idle
# plans stay inside their limits. The launcher changes one line of Sapphire's settings. Needs a C compiler, no GPU.
set -eu
cd "$(dirname "$0")/.."
command -v cc > /dev/null 2>&1 && [ "$(uname -m)" = x86_64 ] || { echo "hip_bridge: skipped (no x86-64 C compiler)"; exit 0; }
tmp=$(mktemp -d)
trap 'rm -rf "${tmp:?}"' EXIT
config="$tmp/prefix/drive_c/Program Files/BorisFX/Sapphire 2027 Adobe/s_config.text"
mkdir -p "${config%/*}"
printf '// host_gpu_integration: 1\r\nhost_gpu_integration: 1\r\nuse_gpu: yes\r\n' > "$config"
apply() { PRNUX_CONFIG=/dev/null PRNUX_HOME="$tmp" WINEPREFIX="$tmp/prefix" bash -c '. scripts/common.sh; prnux_sapphire_config'; }
[ -n "$(apply)" ] && [ -z "$(apply)" ] &&
    [ "$(cat "$config")" = "$(printf '// host_gpu_integration: 1\r\nhost_gpu_integration: 0\r\nuse_gpu: yes\r')" ] ||
    { echo "hip_bridge: FAILED (s_config.text)"; exit 1; }
for part in amdhip64_6:premierenux-hip hipfft:premierenux-hipfft; do
    cc -O1 -Wall -Wextra -Werror -fPIC -shared -Wl,-z,defs -o "$tmp/${part%%:*}.so" "hip/${part#*:}.c" -ldl -lpthread
    nm -D --defined-only "$tmp/${part%%:*}.so" | awk '$3 ~ /^w_/ { print substr($3, 3) " " $3 }' | sort > "$tmp/built"
    sed -n 's/^@ cdecl \([A-Za-z0-9_]*\)() \(w_[A-Za-z0-9_]*\)$/\1 \2/p' "hip/${part%%:*}.spec" | sort > "$tmp/spec"
    diff "$tmp/spec" "$tmp/built" || { echo "hip_bridge: FAILED (${part%%:*}.spec)"; exit 1; }
done
cat > "$tmp/check.c" <<'C'
#include "hip/premierenux-hipfft.c"
#include <assert.h>
static int made, live;
static int fake_plan(void **plan, int nx, int ny, int type) {
    (void)ny; (void)type;
    if (nx < 0) return 8;
    made++; live++; *plan = malloc(1);
    return 0;
}
static int fake_exec(void *p, void *i, void *o, int d) { (void)p; (void)i; (void)o; (void)d; return 0; }
static int fake_destroy(void *plan) { live--; free(plan); return 0; }
static void *use(void *arg) {
    for (int i = 0; i < 20000; i++) {
        void *p;
        assert(!w_hipfftPlan2d(&p, 64 + i % 5, 64, 0x29) && !w_hipfftDestroy(p));
    }
    return arg;
}
int main(void) {
    void *a, *b, *c;
    assert(w_hipfftPlan2d(&a, 4, 4, 1) == HIPFFT_SETUP_FAILED);  /* no library */
    plan2d = fake_plan; exec_c2c = fake_exec; destroy = fake_destroy;
    assert(!w_hipfftPlan2d(&a, 512, 256, 0x29) && !w_hipfftPlan2d(&b, 512, 256, 0x29) && a != b);  /* in use twice */
    assert(!w_hipfftDestroy(a) && !w_hipfftPlan2d(&c, 512, 256, 0x29) && c == a && made == 2);     /* reused */
    assert(!w_hipfftDestroy(c) && !w_hipfftPlan2d(&c, 256, 512, 0x29) && made == 3);               /* another size */
    assert(w_hipfftPlan2d(&a, -1, 1, 0x29) == 8);                                                  /* error passed on */
    w_hipfftDestroy(b); w_hipfftDestroy(c);
    for (int i = 0; i < 100; i++) { assert(!w_hipfftPlan2d(&a, 1000 + i, 8, 0x29)); w_hipfftDestroy(a); }
    assert(live == IDLE_PLANS);
    for (int i = 0; i < 8; i++) { assert(!w_hipfftPlan2d(&a, 4096, 4096 - i, 0x29)); w_hipfftDestroy(a); }
    assert(live <= 3);                                                                             /* memory limit */
    pthread_t t[4];
    for (int i = 0; i < 4; i++) pthread_create(&t[i], NULL, use, NULL);
    for (int i = 0; i < 4; i++) pthread_join(t[i], NULL);
    return 0;
}
C
cc -O1 -g -Wall -I. -o "$tmp/check" "$tmp/check.c" -ldl -lpthread
"$tmp/check" || { echo "hip_bridge: FAILED"; exit 1; }
echo "hip_bridge: passed"

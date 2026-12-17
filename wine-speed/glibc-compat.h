/* SPDX-License-Identifier: LGPL-2.1-or-later
 * build.sh compiles winepulse.so and winewayland.so with this file in front (gcc -include): it binds the glibc
 * functions that moved into libc in glibc 2.34 to their older versions, which every glibc from 2.17 on still has.
 * Without it a library built on a newer system would not load where the runner's own does (its libraries need
 * glibc 2.25 at most). */
__asm__(".symver pthread_mutexattr_init,pthread_mutexattr_init@GLIBC_2.2.5");
__asm__(".symver pthread_mutexattr_destroy,pthread_mutexattr_destroy@GLIBC_2.2.5");
__asm__(".symver pthread_mutexattr_settype,pthread_mutexattr_settype@GLIBC_2.2.5");
__asm__(".symver pthread_mutexattr_setprotocol,pthread_mutexattr_setprotocol@GLIBC_2.4");
__asm__(".symver pthread_mutexattr_setrobust,pthread_mutexattr_setrobust@GLIBC_2.12");
__asm__(".symver __pthread_register_cancel,__pthread_register_cancel@GLIBC_2.3.3");
__asm__(".symver __pthread_unregister_cancel,__pthread_unregister_cancel@GLIBC_2.3.3");
__asm__(".symver __pthread_unwind_next,__pthread_unwind_next@GLIBC_2.3.3");

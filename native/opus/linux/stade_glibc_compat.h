#ifndef STADE_GLIBC_COMPAT_H
#define STADE_GLIBC_COMPAT_H
__asm__(".symver exp,exp@GLIBC_2.2.5");
__asm__(".symver exp2,exp2@GLIBC_2.2.5");
__asm__(".symver log,log@GLIBC_2.2.5");
#endif

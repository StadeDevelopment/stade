    .text
    .globl ___chkstk_ms
    .def ___chkstk_ms
    .scl 2
    .type 32
    .endef
    .p2align 4
___chkstk_ms:
    leaq 8(%rsp), %r10
    movq %rax, %r11
1:
    cmpq $0x1000, %r11
    jb 2f
    subq $0x1000, %r10
    orq $0, (%r10)
    subq $0x1000, %r11
    jmp 1b
2:
    testq %r11, %r11
    jz 3f
    subq %r11, %r10
    orq $0, (%r10)
3:
    ret

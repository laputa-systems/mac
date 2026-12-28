#ifdef __MACH__
#define M0_MAIN _payload_main
#define M0_EXC _exc_dispatch
#define M0_BA _m0_boot_args_phys
#else
#define M0_MAIN payload_main
#define M0_EXC exc_dispatch
#define M0_BA m0_boot_args_phys
#endif

    .section .text.entry, "ax"
    .global _start
_start:
    ldr x1, =_stack_top
    mov sp, x1
    msr sp_el0, x1
    ldr x1, =M0_BA
    str x0, [x1]
    ldr x1, =vectors
    msr vbar_el2, x1
    msr daifset, #0xf
    bl M0_MAIN
1:  wfi
    b 1b

    .macro vec_stub kind
    sub sp, sp, #256
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #240]
    mov x0, #\kind
    mrs x1, esr_el2
    mrs x2, elr_el2
    bl M0_EXC
    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30, [sp, #240]
    add sp, sp, #256
    eret
    .endm

    .align 11
    .global vectors
vectors:
    b stub_sync
    .align 7
    b stub_irq
    .align 7
    b stub_fiq
    .align 7
    b stub_sync
    .align 7
    b stub_sync
    .align 7
    b stub_irq
    .align 7
    b stub_fiq
    .align 7
    b stub_sync

stub_sync:
    vec_stub 0
stub_irq:
    vec_stub 1
stub_fiq:
    vec_stub 2

#ifdef __MACH__
    .section __DATA,__bss
#else
    .section .bss.stack, "aw", @nobits
#endif
    .align 12
    .space 0x80000
_stack_top:

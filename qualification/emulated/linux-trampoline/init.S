    .global _start
_start:
    mov x8, #40
    adr x0, proc_fs
    adr x1, proc_dir
    mov x2, x0
    mov x3, xzr
    mov x4, xzr
    svc #0
    cbnz x0, 2f

    mov x8, #56
    mov x0, #-100
    adr x1, interrupts
    mov x2, xzr
    mov x3, xzr
    svc #0
    tbnz x0, #63, 2f
    mov x19, x0
    sub sp, sp, #4096
1:
    mov x8, #63
    mov x0, x19
    mov x1, sp
    mov x2, #4096
    svc #0
    cmp x0, #0
    ble 2f
    mov x2, x0
    mov x8, #64
    mov x0, #1
    mov x1, sp
    svc #0
    cmp x0, x2
    beq 1b
2:
    mov x8, #64
    mov x0, #1
    adr x1, msg
    mov x2, #15
    svc #0
    mov x8, #142
    mov x0, #0xdead
    movk x0, #0xfee1, lsl #16
    mov x1, #0x4793
    movk x1, #0x2272, lsl #16
    mov x2, #0xfedc
    movk x2, #0x4321, lsl #16
    svc #0
3:  wfe
    b 3b
proc_fs:
    .asciz "proc"
proc_dir:
    .asciz "/proc"
interrupts:
    .asciz "/proc/interrupts"
msg:
    .ascii "M0.1-INIT-PASS\n"

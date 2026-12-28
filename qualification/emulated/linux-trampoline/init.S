    .global _start
_start:
    mov x8, #64
    mov x0, #1
    adr x1, msg
    mov x2, #17
    svc #0
    mov x8, #142
    mov x0, #0xdead
    movk x0, #0xfee1, lsl #16
    mov x1, #0x4793
    movk x1, #0x2272, lsl #16
    movk x1, #6, lsl #32
    mov x2, #0xfedc
    movk x2, #0x4321, lsl #16
    svc #0
1:  b 1b
msg:
    .ascii "M0.1-INIT-PASS\n"

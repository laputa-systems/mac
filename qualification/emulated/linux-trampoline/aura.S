.text
entry:
    // Aura writes CNTP_CTL_EL02 before exception_initialize sets HCR_EL2.
    mrs x9, HCR_EL2
    orr x9, x9, #(1 << 34)
    msr HCR_EL2, x9
    isb

    // boot_args.video at byte 40. Reserve the last 4 MiB of the loaded
    // segment below x0 as RAM for the 1280x800 firmware framebuffer.
    sub x9, x0, #0x400, lsl #12
    stp x9, xzr, [x0, #40]
    mov x9, #5120
    mov x10, #1280
    stp x9, x10, [x0, #56]
    mov x9, #800
    mov x10, #32
    stp x9, x10, [x0, #72]

    // __M01BLOB begins at +2 MiB. Aura's CHAINLOAD_ENTRY_OFFSET is 0x800.
    b entry+0x200800

#include <stdint.h>
#include "m0_config.h"

#define TRAMP_BLOB_OFF 0x200000ULL
#define TRAMP_MAGIC 0x4D302E315452414DULL

unsigned long m0_boot_args_phys;

void *memcpy(void *dst, const void *src, unsigned long n) {
    volatile unsigned char *d = (volatile unsigned char *)dst;
    const volatile unsigned char *s = (const volatile unsigned char *)src;
    for (unsigned long i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void *memset(void *dst, int c, unsigned long n) {
    volatile unsigned char *d = (volatile unsigned char *)dst;
    for (unsigned long i = 0; i < n; i++) d[i] = (unsigned char)c;
    return dst;
}

struct tramp_desc {
    uint64_t magic;
    uint64_t image_src_off;
    uint64_t image_size;
    uint64_t dtb_src_off;
    uint64_t dtb_size;
    uint64_t initrd_src_off;
    uint64_t initrd_size;
    uint64_t kern_phys;
    uint64_t fdt_phys;
    uint64_t initrd_phys;
    uint64_t entry_off;
};

static volatile uint32_t *mmio32(uint64_t addr) {
    return (volatile uint32_t *)(unsigned long)addr;
}

static void uart_putc(char c) {
    while (!(*mmio32(M0_UART0_PHYS + 0x10) & 0x04)) {
    }
    *mmio32(M0_UART0_PHYS + 0x20) = (uint32_t)(unsigned char)c;
}

static void uart_puts(const char *s) {
    while (*s) {
        if (*s == '\n') uart_putc('\r');
        uart_putc(*s++);
    }
}

static void uart_hex(uint64_t v) {
    char buf[19];
    int i = 18;
    buf[i] = 0;
    if (!v) {
        uart_puts("0x0");
        return;
    }
    while (v) {
        int d = v & 0xF;
        buf[--i] = d < 10 ? '0' + d : 'a' + d - 10;
        v >>= 4;
    }
    uart_puts("0x");
    uart_puts(buf + i);
}

static void uart_setup(void) {
    *mmio32(M0_UART0_PHYS + 0x00) = 0x03;
    *mmio32(M0_UART0_PHYS + 0x04) = 0x3005;
    *mmio32(M0_UART0_PHYS + 0x08) = 0x06;
    *mmio32(M0_UART0_PHYS + 0x08) = 0x01;
    *mmio32(M0_UART0_PHYS + 0x38) = 0x0F;
}

static void clean_range(uint64_t addr, uint64_t size, int icache) {
    uint64_t end = addr + size;
    for (uint64_t p = addr & ~63ULL; p < end; p += 64) {
        __asm__ volatile("dc cvac, %0" ::"r"(p));
        if (icache) __asm__ volatile("ic ivau, %0" ::"r"(p));
    }
    __asm__ volatile("dsb sy");
    if (icache) __asm__ volatile("isb");
}

__attribute__((noinline)) static void trampoline_main(void) {
    uint64_t sp = M0_LOAD_PHYS + M0_MACHO_VMSIZE - TRAMP_BLOB_OFF;
    __asm__ volatile("mov sp, %0" ::"r"(sp));

    uart_setup();
    uart_puts("M0.1-TRAMP-START\n");

    const struct tramp_desc *desc =
        (const struct tramp_desc *)(unsigned long)(M0_LOAD_PHYS + TRAMP_BLOB_OFF);
    if (desc->magic != TRAMP_MAGIC) {
        uart_puts("M0.1-TRAMP-BADDESC magic=");
        uart_hex(desc->magic);
        uart_puts("\n");
        for (;;) {
            __asm__ volatile("wfi");
        }
    }
    uart_puts("image=");
    uart_hex(desc->image_size);
    uart_puts(" dtb=");
    uart_hex(desc->dtb_size);
    uart_puts(" initrd=");
    uart_hex(desc->initrd_size);
    uart_puts("\n");

    memcpy((void *)(unsigned long)desc->kern_phys,
           (const void *)(unsigned long)(M0_LOAD_PHYS + TRAMP_BLOB_OFF + desc->image_src_off), desc->image_size);
    uart_puts("M0.1-TRAMP-IMAGE-COPIED\n");
    memcpy((void *)(unsigned long)desc->fdt_phys,
           (const void *)(unsigned long)(M0_LOAD_PHYS + TRAMP_BLOB_OFF + desc->dtb_src_off), desc->dtb_size);
    memcpy((void *)(unsigned long)desc->initrd_phys,
           (const void *)(unsigned long)(M0_LOAD_PHYS + TRAMP_BLOB_OFF + desc->initrd_src_off), desc->initrd_size);
    uart_puts("M0.1-TRAMP-DTB-INITRD-COPIED\n");

    clean_range(desc->kern_phys, desc->image_size, 1);
    clean_range(desc->fdt_phys, desc->dtb_size, 0);
    clean_range(desc->initrd_phys, desc->initrd_size, 0);

    uint64_t hcr_rw = 1ULL << 31;
    __asm__ volatile("msr s3_4_c1_c1_0, %0" ::"r"(hcr_rw));
    __asm__ volatile("msr daifset, #0xf");

    uart_puts("M0.1-TRAMP-JUMP kern=");
    uart_hex(desc->kern_phys + desc->entry_off);
    uart_puts(" fdt=");
    uart_hex(desc->fdt_phys);
    uart_puts("\n");

    uint64_t fdt = desc->fdt_phys;
    uint64_t entry = desc->kern_phys + desc->entry_off;
    __asm__ volatile(
        "mov x0, %0\n"
        "mov x1, xzr\n"
        "mov x2, xzr\n"
        "mov x3, xzr\n"
        "mov x4, xzr\n"
        "movk x4, #0xfff4, lsl #48\n"
        "msr s3_4_c1_c1_4, x4\n"
        "msr s3_4_c1_c1_5, x4\n"
        "msr s3_4_c3_c1_4, xzr\n"
        "msr s3_4_c3_c1_5, xzr\n"
        "msr s3_4_c1_c1_6, xzr\n"
        "mov x4, #0xc000\n"
        "msr s3_4_c1_c2_2, x4\n"
        "msr elr_el2, %1\n"
        "mov x4, sp\n"
        "msr sp_el1, x4\n"
        "mov x4, #0x3c5\n"
        "msr spsr_el2, x4\n"
        "eret\n"
        :
        : "r"(fdt), "r"(entry)
        : "x0", "x1", "x2", "x3", "x4");
    for (;;) {
        __asm__ volatile("wfi");
    }
}

void exc_dispatch(uint64_t kind, uint64_t esr, uint64_t elr) {
    if (kind == 0) {
        uart_puts("M0.1-SYNC-EXC esr=");
        uart_hex(esr);
        uart_puts(" elr=");
        uart_hex(elr);
        uart_puts("\n");
        for (;;) {
            __asm__ volatile("wfi");
        }
    }
}

void payload_main(void) {
    trampoline_main();
    for (;;) {
        __asm__ volatile("wfi");
    }
}

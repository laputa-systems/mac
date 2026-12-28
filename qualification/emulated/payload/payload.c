#include <stdint.h>
#include "m0_config.h"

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

#define UART_ULCON 0x00
#define UART_UCON 0x04
#define UART_UFCON 0x08
#define UART_UTRSTAT 0x10
#define UART_UTXH 0x20
#define UART_URXH 0x24
#define UART_UINTM 0x38

#define AIC_NUM_INTS_OFF 0x0C
#define AIC_ENABLE_BASE 0x6600
#define AIC_EOI_VALID 0x10000

static volatile uint32_t *mmio32(uint64_t addr) {
    return (volatile uint32_t *)(unsigned long)addr;
}

static uint32_t rd32(uint64_t base, uint32_t off) {
    return *mmio32(base + off);
}

static void wr32(uint64_t base, uint32_t off, uint32_t v) {
    *mmio32(base + off) = v;
}

static void uart_setup(uint64_t base) {
    wr32(base, UART_ULCON, 0x03);
    wr32(base, UART_UCON, 0x3005);
    wr32(base, UART_UFCON, 0x06);
    wr32(base, UART_UFCON, 0x01);
    wr32(base, UART_UINTM, 0x0E);
}

static void uart_putc(uint64_t base, char c) {
    while (!(rd32(base, UART_UTRSTAT) & 0x04)) {
    }
    wr32(base, UART_UTXH, (uint32_t)(unsigned char)c);
}

static void uart_puts(uint64_t base, const char *s) {
    while (*s) {
        if (*s == '\n') uart_putc(base, '\r');
        uart_putc(base, *s++);
    }
}

static void uart_hex(uint64_t base, uint64_t v) {
    char buf[19];
    int i = 18;
    buf[i] = 0;
    if (!v) {
        uart_puts(base, "0x0");
        return;
    }
    while (v) {
        int d = v & 0xF;
        buf[--i] = d < 10 ? '0' + d : 'a' + d - 10;
        v >>= 4;
    }
    uart_puts(base, "0x");
    uart_puts(base, buf + i);
}

static void uart_dec(uint64_t base, uint64_t v) {
    char buf[24];
    int i = 23;
    buf[i] = 0;
    if (!v) {
        uart_puts(base, "0");
        return;
    }
    while (v) {
        buf[--i] = '0' + (v % 10);
        v /= 10;
    }
    uart_puts(base, buf + i);
}

static uint64_t read_cntfrq(void) {
    uint64_t v;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(v));
    return v;
}

static uint64_t read_cnthvct(void) {
    uint64_t v;
    __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v));
    return v;
}

static void write_cnthv_tval(uint64_t v) {
    __asm__ volatile("msr s3_4_c14_c3_0, %0" ::"r"(v));
}

static void write_cnthv_ctl(uint64_t v) {
    __asm__ volatile("msr s3_4_c14_c3_1, %0" ::"r"(v));
}

static void unmask_irq_fiq(void) {
    __asm__ volatile("msr daifclr, #3");
}

static void hang(void) {
    for (;;) {
        __asm__ volatile("wfi");
    }
}

struct boot_args {
    uint16_t revision;
    uint16_t version;
    uint64_t virt_base;
    uint64_t phys_base;
    uint64_t mem_size;
    uint64_t top_of_kernel_data;
    uint64_t video[6];
    uint32_t machine_type;
    uint64_t device_tree_p;
    uint32_t device_tree_length;
    char command_line[1024];
};

struct adt_prop {
    char name[32];
    uint32_t length;
};

struct adt_node {
    uint32_t n_properties;
    uint32_t n_children;
};

static uint32_t prop_len(const struct adt_prop *p) {
    return p->length & ~0x80000000u;
}

static const void *prop_val(const struct adt_prop *p) {
    return (const void *)(p + 1);
}

static struct adt_node *first_child(struct adt_node *n) {
    struct adt_prop *cursor = (struct adt_prop *)(n + 1);
    for (uint32_t i = 0; i < n->n_properties; i++) {
        uint32_t len = (prop_len(cursor) + 3) & ~3u;
        cursor = (struct adt_prop *)((char *)(cursor + 1) + len);
    }
    return (struct adt_node *)cursor;
}

static struct adt_node *skip_node(struct adt_node *n) {
    struct adt_node *cursor = first_child(n);
    for (uint32_t i = 0; i < n->n_children; i++) {
        cursor = skip_node(cursor);
    }
    return cursor;
}

static int str_eq(const char *a, const char *b);

static const struct adt_prop *find_prop(struct adt_node *n, const char *name) {
    struct adt_prop *cursor = (struct adt_prop *)(n + 1);
    for (uint32_t i = 0; i < n->n_properties; i++) {
        uint32_t len = (prop_len(cursor) + 3) & ~3u;
        if (str_eq(cursor->name, name)) return cursor;
        cursor = (struct adt_prop *)((char *)(cursor + 1) + len);
    }
    return (const struct adt_prop *)0;
}

static const char *node_name(struct adt_node *n) {
    const struct adt_prop *p = find_prop(n, "name");
    return p ? (const char *)prop_val(p) : "";
}

static int str_eq(const char *a, const char *b) {
    while (*a && *b) {
        if (*a != *b) return 0;
        a++;
        b++;
    }
    return *a == *b;
}

static struct adt_node *find_child(struct adt_node *parent, const char *name) {
    struct adt_node *cursor = first_child(parent);
    for (uint32_t i = 0; i < parent->n_children; i++) {
        if (str_eq(node_name(cursor), name)) return cursor;
        cursor = skip_node(cursor);
    }
    return (struct adt_node *)0;
}

static volatile uint64_t g_fiq_hit;
static volatile uint64_t g_aic_count;
static volatile uint64_t g_rx_byte;
static volatile uint64_t g_rx_count;

static uint32_t aic_iack(void) {
    return rd32(M0_AIC_PHYS, (uint32_t)M0_AIC_IACK_OFFSET);
}

static void aic_drain(void) {
    for (;;) {
        uint32_t v = aic_iack();
        if (!(v & AIC_EOI_VALID)) break;
        uint32_t vec = v & 0xFFFF;
        g_aic_count++;
        if (vec == (uint32_t)M0_QEMUPORT0_IRQ) {
            while (rd32(M0_QEMUPORT0_PHYS, UART_UTRSTAT) & 0x01) {
                g_rx_byte = rd32(M0_QEMUPORT0_PHYS, UART_URXH) & 0xFF;
                g_rx_count++;
            }
        }
    }
}

void exc_dispatch(uint64_t kind, uint64_t esr, uint64_t elr) {
    if (kind == 0) {
        uart_puts(M0_UART0_PHYS, "M0-SYNC-EXC esr=");
        uart_hex(M0_UART0_PHYS, esr);
        uart_puts(M0_UART0_PHYS, " elr=");
        uart_hex(M0_UART0_PHYS, elr);
        uart_puts(M0_UART0_PHYS, "\n");
        hang();
    }
    if (kind == 2) {
        uart_puts(M0_UART0_PHYS, "M0-FIQ-EXC\n");
        write_cnthv_ctl(0);
        g_fiq_hit = 1;
    }
    if (kind == 1) {
        uart_puts(M0_UART0_PHYS, "M0-IRQ-EXC\n");
    }
    aic_drain();
}

static void aic_enable(uint32_t vec) {
    uint32_t word = vec >> 5;
    wr32(M0_AIC_PHYS, AIC_ENABLE_BASE + word * 4, 1u << (vec & 31));
}

void payload_main(void) {
    uint64_t uart0 = M0_UART0_PHYS;
    uint64_t hcr = 0;
    __asm__ volatile("mrs %0, s3_4_c1_c1_0" : "=r"(hcr));
    hcr |= 0x18ULL;
    __asm__ volatile("msr s3_4_c1_c1_0, %0" ::"r"(hcr));
    uart_setup(uart0);
    uart_puts(uart0, "M0-PAYLOAD-START\n");

    uint64_t cntfrq = read_cntfrq();
    uart_puts(uart0, "cntfrq=");
    uart_dec(uart0, cntfrq);
    uart_puts(uart0, "\n");
    uint64_t t1 = read_cnthvct();
    for (volatile uint64_t i = 0; i < 5000000; i++) {
    }
    uint64_t t2 = read_cnthvct();
    uart_puts(uart0, "cnthvct_delta=");
    uart_dec(uart0, t2 - t1);
    uart_puts(uart0, "\n");
    if (t2 > t1) uart_puts(uart0, "M0-TIMER-TICK-PASS\n");

    struct boot_args *ba = (struct boot_args *)(unsigned long)m0_boot_args_phys;
    uart_puts(uart0, "ba=");
    uart_hex(uart0, (uint64_t)(unsigned long)m0_boot_args_phys);
    uart_puts(uart0, " virt=");
    uart_hex(uart0, ba->virt_base);
    uart_puts(uart0, " phys=");
    uart_hex(uart0, ba->phys_base);
    uart_puts(uart0, " dtp=");
    uart_hex(uart0, ba->device_tree_p);
    uart_puts(uart0, "\nbootargs=");
    uart_puts(uart0, ba->command_line);
    uart_puts(uart0, "\n");
    uint64_t dtree_phys = ba->device_tree_p - ba->virt_base + ba->phys_base;
    struct adt_node *root = (struct adt_node *)(unsigned long)dtree_phys;
    struct adt_node *chosen = find_child(root, "chosen");
    const struct adt_prop *fw = chosen ? find_prop(chosen, "firmware-version") : 0;
    const char *fwv = fw ? (const char *)prop_val(fw) : "";
    uart_puts(uart0, "firmware=");
    uart_puts(uart0, fwv);
    uart_puts(uart0, "\n");
    struct adt_node *arm_io = find_child(root, "arm-io");
    struct adt_node *uart0_node = arm_io ? find_child(arm_io, "uart0") : 0;
    const struct adt_prop *ureg = uart0_node ? find_prop(uart0_node, "reg") : 0;
    uint64_t uart_base = 0;
    if (ureg) {
        const uint64_t *r = (const uint64_t *)prop_val(ureg);
        uart_base = r[0];
    }
    uart_puts(uart0, "adt_uart0_reg=");
    uart_hex(uart0, uart_base);
    uart_puts(uart0, "\n");
    if (fw && str_eq(fwv, "qemu-sptm") && uart_base == M0_UART0_REG) {
        uart_puts(uart0, "M0-ADT-PASS\n");
    } else {
        uart_puts(uart0, "M0-ADT-FAIL\n");
        hang();
    }

    uint32_t num_ints = rd32(M0_AIC_PHYS, AIC_NUM_INTS_OFF);
    uint32_t idle = aic_iack();
    uart_puts(uart0, "aic_num_ints=");
    uart_hex(uart0, num_ints);
    uart_puts(uart0, " idle_iack=");
    uart_hex(uart0, idle);
    uart_puts(uart0, "\n");
    if (num_ints == 0x1000 && idle == 0) uart_puts(uart0, "M0-AIC-IDLE-PASS\n");

    uart_setup(M0_QEMUPORT0_PHYS);
    unmask_irq_fiq();
    uint64_t daif = 0;
    __asm__ volatile("mrs %0, daif" : "=r"(daif));
    uart_puts(uart0, "daif=");
    uart_hex(uart0, daif);
    uart_puts(uart0, "\n");

    write_cnthv_ctl(0);
    write_cnthv_tval(cntfrq / 20);
    uint64_t f1 = read_cnthvct();
    write_cnthv_ctl(1);
    uint64_t ctl_rb = 0, tval_rb = 0;
    __asm__ volatile("mrs %0, s3_4_c14_c3_1" : "=r"(ctl_rb));
    __asm__ volatile("mrs %0, s3_4_c14_c3_0" : "=r"(tval_rb));
    uart_puts(uart0, "ctl=");
    uart_hex(uart0, ctl_rb);
    uart_puts(uart0, " tval=");
    uart_hex(uart0, tval_rb);
    uart_puts(uart0, "\n");
    uint64_t spins = 0;
    while (!g_fiq_hit && spins < 100000) {
        __asm__ volatile("wfi");
        spins++;
    }
    uint64_t f2 = read_cnthvct();
    uart_puts(uart0, "fiq_delta=");
    uart_dec(uart0, f2 - f1);
    uart_puts(uart0, "\n");
    if (g_fiq_hit) {
        uart_puts(uart0, "M0-FIQ-PASS\n");
    } else {
        uart_puts(uart0, "M0-FIQ-FAIL\n");
        hang();
    }

    aic_enable((uint32_t)M0_QEMUPORT0_IRQ);
    uart_puts(uart0, "M0-AIC-WAIT\n");
    spins = 0;
    while (!g_aic_count && spins < 100000) {
        __asm__ volatile("wfi");
        spins++;
    }
    if (g_aic_count) {
        uart_puts(uart0, "M0-AIC-GOT byte=");
        uart_hex(uart0, g_rx_byte);
        uart_puts(uart0, " count=");
        uart_dec(uart0, g_rx_count);
        uart_puts(uart0, "\nM0-AIC-PASS\n");
    } else {
        uart_puts(uart0, "M0-AIC-FAIL\n");
        hang();
    }

    uart_puts(uart0, "M0-SENTINEL-PASS\n");
    hang();
}

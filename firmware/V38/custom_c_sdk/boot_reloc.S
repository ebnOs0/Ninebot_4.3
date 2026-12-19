/*
 * Boot-time relocator placed at 0x4036CD00 (appended to firmware_rv32.bin).
 * Invoked from _start (0x40000048) via:
 *   lui  t0, 0x4036d
 *   addi t0, t0, -0x300
 *   jalr t1, 0(t0)          # t1 = 0x40000054 (original .bss zero loop)
 *
 * Stub layout (96 bytes total = 0x60):
 *   0x00..0x4B : RV32I relocator instructions (19 instructions = 76 bytes)
 *   0x58..0x5B : uint32_t payload_size (multiple of 4, patched by builder)
 *   0x5C..0x5F : magic 0x4E33524C ("N3RL")
 *   0x60..     : compiled custom_module.bin payload
 */
    .section .text.boot_reloc, "ax"
    .option norvc
    .globl _boot_reloc
_boot_reloc:
    /* t0 = 0x4036CD00 (base of this stub) */
    lw      t2, 0x58(t0)        /* t2 = payload_size (multiple of 4) */
    addi    t3, t0, 0x60        /* t3 = src = 0x4036CD60 */
    lui     t4, 0x40660         /* t4 = dst = 0x40660000 */
    add     t5, t4, t2          /* t5 = dst_end = 0x40660000 + payload_size */

1:  bgeu    t4, t5, 2f
    lw      t6, 0(t3)
    sw      t6, 0(t4)
    addi    t3, t3, 4
    addi    t4, t4, 4
    j       1b

2:  lui     t5, 0x40680         /* zero custom .bss + status up to 0x40680000 */
3:  bgeu    t4, t5, 4f
    sw      zero, 0(t4)
    addi    t4, t4, 4
    j       3b

4:  fence.i                     /* ensure instruction cache sees relocated code */
    addi    a0, gp, 56          /* restore original a0 = 0x4036CD00 (__bss_start) */
    lui     a1, 0x404ac
    addi    a1, a1, 0x52c       /* restore original a1 = 0x404AC52C (__bss_end) */
    jalr    zero, 0(t1)         /* return to _start 0x40000054 (.bss zero loop) */

    .org 0x58
    .word   0                   /* patched by build_custom_firmware.py: payload_size */
    .word   0x4E33524C          /* magic "N3RL" */
    /* 0x60: start of custom_module.bin payload */

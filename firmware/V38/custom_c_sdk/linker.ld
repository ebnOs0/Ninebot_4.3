OUTPUT_ARCH(riscv)
ENTRY(custom_lvgl_hook)

MEMORY
{
    /* 128 KiB reserved at top of RT-Thread system heap (inside 8 MiB D13x PSRAM) */
    CUSTOM_RAM (rwx) : ORIGIN = 0x40660000, LENGTH = 0x0001FF00
}

SECTIONS
{
    .entry 0x40660000 : {
        KEEP(*(.entry))
    } > CUSTOM_RAM

    .text : ALIGN(4) {
        *(.text .text.*)
    } > CUSTOM_RAM

    .rodata : ALIGN(4) {
        *(.rodata .rodata.* .srodata .srodata.*)
    } > CUSTOM_RAM

    .data : ALIGN(4) {
        *(.data .data.* .sdata .sdata.*)
        . = ALIGN(4);
        _custom_data_end = .;
    } > CUSTOM_RAM

    .bss (NOLOAD) : ALIGN(4) {
        _custom_bss_start = .;
        *(.bss .bss.* .sbss .sbss.* COMMON)
        . = ALIGN(4);
        _custom_bss_end = .;
    } > CUSTOM_RAM

    /DISCARD/ : {
        *(.comment)
        *(.eh_frame)
        *(.riscv.attributes)
    }
}

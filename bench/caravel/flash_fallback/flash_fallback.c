// Breaks the flash's data line while its fast clock is on (flash_fallback.py): fast_flash.h must go back to the slower clock.
#include <firmware_apis.h>
#include "fast_flash.h"
static const unsigned src[16] = {1,0x5A3C9671,3,0xFFFFFFFF,5,6,0x80000000,8,9,10,11,12,13,14,15,16};
void main() {
    ManagmentGpio_write(0); ManagmentGpio_outputEnable(); User_enableIF();
    volatile unsigned *d = (volatile unsigned *)0x30020000;
    *(volatile unsigned *)0x30000000 = 0;
    d[16] = fast_flash(src);
    d[17] = *(volatile unsigned *)CSR_FLASH_PHY_CLK_DIVISOR_ADDR;
    for (int i = 0; i < 16; i++) d[i] = src[i];
    ManagmentGpio_write(1);
    for (;;) {}
}

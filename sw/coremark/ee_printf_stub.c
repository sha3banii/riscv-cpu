/* No-op ee_printf: HAS_PRINTF=0/HAS_STDIO=0 already skip CoreMark's
 * own reporting, but core_main.c still calls ee_printf unconditionally
 * in a few places. We don't need readable output at all -- the real
 * result (CRCs + iteration count) is read directly from a fixed
 * memory address by the testbench, set up in core_portme.c's
 * portable_fini(). Real coremark/barebones/ee_printf.c implements an
 * actual formatter; deliberately not used here to avoid needing any
 * character-output peripheral.
 */
int
ee_printf(const char *fmt, ...)
{
    (void)fmt;
    return 0;
}

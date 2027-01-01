# rvmodel_macros.h
# RVMODEL macro definitions for this project's RV32I core.
# Modeled on config/cores/picorv32/picorv32-rv32imc/rvmodel_macros.h
# (also a CSR-less, trap-less DUT), adapted for our own memory map.

#ifndef _RVMODEL_MACROS_H
#define _RVMODEL_MACROS_H

#define RVMODEL_DATA_SECTION

// No DUT-specific boot steps needed.
//#define RVMODEL_BOOT

// STANDARD_SM_SUPPORTED is deliberately NOT defined: this core has no
// CSRs and no privileged state at all (opcode 1110011/SYSTEM is
// entirely unimplemented in decoder.sv -- falls into the default
// no-op case). Leaving it undefined means rvtest_setup.h's shared
// framework code never emits any CSR instruction for us.
//#define RVMODEL_BOOT_TO_MMODE

// No access faults: dmem.sv has no address-range checking at all.
//#define RVMODEL_ACCESS_FAULT_ADDRESS 0x00000000

##### TERMINATION #####

// This core has no ebreak/ecall/trap mechanism of any kind (same
// situation as PicoRV32's own halt macros), so termination is a pure
// memory-write convention: write a recognizable magic word to a fixed
// address reserved at the top of dmem (see link.ld's DMEM_LENGTH,
// which deliberately stops 8 bytes short of dmem.sv's real 1024-byte
// capacity to leave this address free), then loop forever. The
// Verilator testbench watches this exact address for either value and
// ends the simulation when it sees one.
//
// 0x8FFF8 = link.ld's DMEM_ORIGIN (0x80000) + DMEM_LENGTH (0xFFF8) --
// the first byte past the linker-managed dmem region, within the real
// (here, 64KB) capacity core_pipelined.sv's DMEM_DEPTH_BYTES is overridden to
// for this testbench. Must track link.ld's DMEM_ORIGIN/DMEM_LENGTH by
// hand if either ever changes -- there's no way for this header to
// read those linker constants directly.
#define RVMODEL_HALT_ADDR 0x8FFF8

#define RVMODEL_HALT_PASS                \
  li x1, 0xC001C0DE                      ;\
  li t0, RVMODEL_HALT_ADDR               ;\
  sw x1, 0(t0)                           ;\
  self_loop_pass:                        ;\
  j self_loop_pass                       ;\

#define RVMODEL_HALT_FAIL                \
  li x1, 0xBAADC0DE                      ;\
  li t0, RVMODEL_HALT_ADDR               ;\
  sw x1, 0(t0)                           ;\
  self_loop_fail:                        ;\
  j self_loop_fail                       ;\

##### IO #####

// No console of any kind. RVMODEL_IO_WRITE_STR is a hard requirement
// (tests/env/check_defines.h errors out if it's missing), but an
// empty expansion is valid -- it simply emits no instructions
// wherever a test calls it.
//#define RVMODEL_IO_INIT(_R1, _R2, _R3)
#define RVMODEL_IO_WRITE_STR(_R1, _R2, _R3, _STR_PTR)

#endif // _RVMODEL_MACROS_H

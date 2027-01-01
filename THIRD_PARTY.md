# Parts from other projects

The Apache License 2.0 in [LICENSE](LICENSE) covers this repository's own work.
These parts come from others, or started from their files, and keep their
copyright and terms.

| Files | From | License |
|---|---|---|
| `asic/flow/openlane_plugin_riscv_cpu/`: `cts_balanced.tcl`, `cts_sram.tcl`, `timing_postgrt.tcl`, `drt_antenna.tcl` | OpenLane 2, Efabless Corporation; changed, as noted in the files | Apache-2.0 |
| `asic/caravel_wrapper/`: `user_defines.v`, `user_project_wrapper_template.def` | Caravel, Efabless Corporation | Apache-2.0 |
| `asic/dmem_sram/macro/`, `asic/sram2k/macro/`: the sky130_sram macros (`.gds`, `.lef`, `.v`, `.lib`); `sim/models/sky130_sram_2kbyte_1rw1r_32x512_8.v` | sky130_sram_macros, made with OpenRAM; some timing files are our own simulations of them | Apache-2.0 |
| `asic/dmem_sram/char/openram_fixes.patch` | changes to OpenRAM | BSD 3-Clause, below |
| `bench/kws/kws_model.h`, and the networks the other benchmarks read | MLPerf Tiny (mlcommons/tiny) | Apache-2.0 |
| `riscv-arch-test-config/`, `sim/progs/I-add-00.*.hex` | riscv-arch-test, its PicoRV32 configuration, Harvey Mudd College | Apache-2.0 or BSD 3-Clause, per file there |
| `sw/coremark/`: `core_portme.c`, `core_portme.h`, `ee_printf_stub.c` | CoreMark's bare-metal port, EEMBC | Apache-2.0; the name CoreMark is EEMBC's trademark, with its own terms of use |
| `fpga/arty_a7_35t.xdc` | pin list from Digilent's digilent-xdc | MIT, below |

**Not in this repository, and not covered by its license:** ChipFoundry's SRAM,
CF_SRAM_1024x32, which is proprietary. The files here that carry its name are
our own: an empty module with its ports, and a simulation model written from
its datasheet. Test photos and sound clips are downloaded from their sources
and have their own licenses.

## OpenRAM

```
BSD 3-Clause License

Copyright (c) 2019, Regents of the University of California and The Board of Regents for the Oklahoma Agricultural and Mechanical College (acting for and on behalf of Oklahoma State University)
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Digilent digilent-xdc

```
MIT License

Copyright (c) 2017 Digilent

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

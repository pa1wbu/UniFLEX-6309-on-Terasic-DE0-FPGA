# Reference model and C system model

* `hd6309.cpp`, `hd6309.h`, `hd6309defs.h`, `CpuCommon.h` come from **VCC (Virtual
  Color Computer)**, <https://github.com/VCCE/VCC>, © 2015 Joseph Forgione, with 6309
  additions by Walter Zambotti and others, under the **GNU GPL v3 or later**.  They
  were modified for this project (see the note at the top of `hd6309.cpp`); the
  modifications are under the same license.
* The small stub headers (`defines.h`, `tcc1014mmu.h`, `Disassembler.h`, `Event.h`,
  `OpDecoder.h`, `vcc/util/*.h`), `reftrace.cpp` and `ufemu.cpp` were written for this
  project (BSD 2-Clause).  `reftrace` and `ufemu` link with the GPL core, so the
  binaries are GPL v3 or later.

Build (Linux or WSL, g++):

    tools/ref/build.sh          # -> tools/reftrace  (lockstep reference)
    tools/ref/build_ufemu.sh    # -> tools/ufemu     (fast model of the whole system)

`reftrace PROG.bin START MAXINSN STOPPC` prints one register line per instruction.
Environment: `REFCYC=1` also prints the cycle count of each instruction on stderr,
`REFNATIVE=1` starts the CPU in 6309 native mode (for cycle comparisons).

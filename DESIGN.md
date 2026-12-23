# UniFLEX on a Terasic DE0: an FPGA recreation of the CPU09 system

This project runs TSC UniFLEX, the Unix-like multi-user operating system for the
6809 family, on a Terasic DE0 FPGA board (Altera Cyclone III EP3C16). The FPGA
recreates Kees Schoenmakers' CPU09 Eurocard system closely enough that his
unmodified boot ROM, boot block, kernel and disk image run on it as they are.
The system boots from an SD card to multi-user login with an HD6309-compatible
CPU on a 25 MHz system clock.

This document describes what the project set out to do and how it was built in
stages. It also covers what each stage contributed, how the work was verified,
the measured performance, and whose work it builds on.

![Board timings per stage](docs/performance.png)

## Contents

1. [Aim](#aim)
2. [Prior work this project builds on](#prior-work-this-project-builds-on)
3. [System overview](#system-overview)
4. [The stages](#the-stages)
5. [The HD6309 extensions to the CPU core](#the-hd6309-extensions-to-the-cpu-core)
6. [Verification](#verification)
7. [Performance](#performance)
8. [Resource use and timing](#resource-use-and-timing)
9. [Known limitations and open items](#known-limitations-and-open-items)
10. [Repository layout and how to build](#repository-layout-and-how-to-build)
11. [Licensing](#licensing)
12. [Acknowledgements](#acknowledgements)
13. [References and links](#references-and-links)

## Aim

* Run real UniFLEX software, unmodified, on cheap and widely available FPGA
  hardware. The target is Kees Schoenmakers' current CPU09 design and its
  software, not a generic 6809 system.
* Reproduce each board at register level, wherever the software depends on a
  hardware detail. The boards are CPU09MM3 (CPU and memory management),
  CPU09MON (monitor ROM, RAM, console ACIA, PIA timer), CPU09SR4 (four serial
  ports) and CPU09IDE (IDE disk with DMA).
* Kees's kernel runs the CPU in HD6309 *native* mode. The CPU core therefore had
  to become a real 6309, not a 6809, and eventually a complete one.
* Verify every step in simulation before it goes to the board. The CPU was to be
  checked instruction by instruction against an independent reference model.
* Once it works, make it fast: a read cache and a better SDRAM interface.

## Prior work this project builds on

This project would not exist without the following work by others.

| What | By | Used for |
|---|---|---|
| **CPU09 UniFLEX system**: schematics, GAL equations, UniBUG boot ROM, kernel sources, disk images | Kees (C.) Schoenmakers | the system being recreated; UniBUG_E ROM image; the `uf240220.img` disk image; kernel sources used to understand hardware dependencies |
| **System09 / cpu09l.vhd**, a synthesizable 6809-compatible VHDL CPU core | John E. Kent | starting point of the CPU core (`rtl/cpu09h.vhd`) |
| **VCC (Virtual Color Computer)**, an emulator with an HD6309 CPU core | Joseph Forgione, Walter Zambotti (6309 additions) and the VCC contributors | reference model for lockstep verification (`tools/ref`), and the CPU core of the fast C system model `ufemu` |
| **Motorola 6809 and Hitachi 6309 Programming Reference** | Darren Atkinson | authoritative instruction semantics, in particular DIVD/DIVQ/MULD flags and limits |
| **HD63B09EP Technical Reference Guide** | Chet Simpson, with additions by Alan DeKok | 6309 background: registers, modes, traps |
| **UniFLEX operating system** | Technical Systems Consultants (TSC) | the operating system itself; Kees maintains and extends the sources |
| **GHDL** | Tristan Gingold and contributors | all VHDL simulation |
| **Quartus II 13.1 Web Edition** | Altera (now Intel/Altera) | synthesis, place and route, programming; the last version that supports Cyclone III |
| **SD Physical Layer Simplified Specification** | SD Association | the SPI-mode SD card controller |
| **Terasic DE0 board and user manual** | Terasic | pin-out and on-board devices |

## System overview

```
            +------------------------------- Cyclone III EP3C16 -------------------------------+
 RS-232 ----| ACIA 6850 (console)    PIA 6821 (timer, LEDs)    SR4: 4 x 6850 (tty01..04)        |
            |                                                                                    |
            |   cpu09h (6309)  <-->  bus sequencer: R0 (DATBOX lookup + cache index)             |
            |                                       R1 (physical access, tag compare)            |
            |                          |-- ROM window  $FE00-$FFFF (UniBUG_E)                    |
            |                          |-- DATBOX (64 task maps), state counter/fuse,            |
            |                          |   stack-depth counter, white/black hole                 |
            |                          |-- 16 KB 4-way read cache -- SDRAM controller --|-------- SDRAM (8 MB chip, 992 KB used)
            |                          |-- CPU09IDE registers + byte DMA -- SD card (SPI) ------- SD card (raw disk image)
            +------------------------------------------------------------------------------------+
```

* **Clocking:** a PLL makes 25 MHz from the 50 MHz board clock, plus a 180°
  copy that clocks the SDRAM chip. The CPU registers on the falling edge.
* **Bus cycle:** every CPU cycle is two 25 MHz clocks. In R0 the DATBOX
  translates the address and the cache is indexed. In R1 the physical access or
  the cache tag compare happens. A cache hit, ROM or I/O cycle takes 80 ns, so
  the CPU makes up to 12.5 million bus cycles per second.
* **Memory management:** the CPU09MM3 DATBOX (a dual-ported map RAM holding the
  4 KB page maps of 64 tasks), the 74HC193-style state counter with its fuse
  (system/user switching), and the stack-depth counter are reproduced at register
  level. So are the white-hole and black-hole pages and the split interrupt
  vectors.
* **Front panel:** the DE0's LEDs show the kernel's LIGHTS byte, user state and
  traps. The 7-segment displays show the CPU address, physical address, state
  counter and task, selected by SW1–SW0, with SD card status on the decimal
  points. The LCD shows the CPU and physical address, state, task, map and
  LIGHTS together. KEY0 is reset and KEY1 is NMI. Details are in
  [README.md](README.md#board-controls-and-indicators).
* **Disk:** the CPU09IDE task-file registers and byte-wide DMA are reproduced.
  Behind them sits an SD card in SPI mode instead of an IDE drive. The card holds
  the UniFLEX disk image raw, from sector 0.

## The stages

Each stage was finished in simulation first, then compiled in Quartus and tested
on the board. Each one ended in a complete, packaged tree.

### Stage 0: the CPU core

* Started from John Kent's `cpu09l.vhd` (System09, v1.11). Added the HD6309
  register set (E, F, W, V, MD), native mode (E/F stacked on interrupts, FIRQ
  stacking the entire state when FM=1), the illegal-instruction trap, and most
  of the 6309 instruction set. The extensions were applied by scripts
  (`tools/patch_6309_a.py`, `_b.py`), so the changes stay reviewable against the
  original.
* Built a lockstep test bench: random programs run in GHDL and in the VCC 6309
  emulator, and the full register state is compared after every instruction.
  The tests include interrupts (IRQ, FIRQ, NMI), SWI1/2/3, CWAI, SYNC and mode
  switching.
* Lockstep testing found and fixed these bugs in `cpu09l`:
  * DAA missed the $60 correction for one input class.
  * An interrupt taken in `fetch_state` "completed" the fetched but never
    decoded opcode, corrupting A, B and CC. The same applied to HALT.
  * SEX cleared V, although V is unaffected.
  * CC now resets to $50.
* It also found bugs in VCC's HD6309 core: NEGD took C from a stale value, and
  BITMD left a cached MD copy stale.

### Stage 1: system on chip

* CPU09MM3 and CPU09MON reproduced at register level: ROM window, DATBOX, state
  counter and fuse, stack-depth counter, vector split ($FFF0 system, $FFE0 user),
  console ACIA and PIA timer.
* New, register-compatible MC6850 ACIA and MC6821 PIA models, written for this
  project.
* 32 KB of on-chip RAM. UniBUG_E boots, and its memory, configuration, ROM and
  DATBOX commands give the expected output.
* DE0 top level: PLL, console UART, LEDs, 7-segment displays and a 16×2 LCD
  status display.

### Stage 2: SDRAM

* A controller for the DE0's SDRAM chip: CAS latency 2, single-word accesses
  with auto-precharge, refresh every 14.6 µs, and the chip clocked 180° out of
  phase.
* A behavioural SDRAM model with protocol and timing checks, plus a random
  read/write exerciser: 500,000 operations, no mismatches, no timing violations.
* UniBUG reports 960 KB of RAM.

### Stage 3: disk, serial ports, and UniFLEX boots

* **CPU09IDE** register and DMA emulation (READ DMA / WRITE DMA of 1 to 256
  sectors, byte DMA, interrupt). On the DE0 an **SPI-mode SD card controller**
  (SD/SDHC, initialisation at about 380 kHz, data at 6.25 MHz) takes the place
  of the drive.
* **CPU09SR4**: four more 6850s with their baud-rate latches. The kernel is built
  for this board and probes it at start-up.
* **`ufemu`**, a fast C model of the same system, written around the VCC 6309
  core. It boots the disk image in under a second and can trace system calls. It
  was the key tool for finding software-visible hardware details.
* UniFLEX boots to multi-user login, first in simulation and then on the board.
* Bugs found on the way:
  * IDE DMA read was one byte late (the buffer RAM's output register was not
    accounted for).
  * The 6850 status must read $00 during master reset. Otherwise the kernel's
    tty open decides there is no ACIA, and init respawns getty forever.
  * A run-time baud-rate divisor synthesised into four 32-bit dividers and
    failed timing. It is now a constant table.
* The configuration can be written to the DE0's EPCS4 flash, so the board starts
  UniBUG at power-on.

### Stage 4: SDRAM read cache

* 16 KB, 4-way set associative, one 16-bit word per line, write-through with no
  allocation on write misses.
* Indexed by CPU address bits A11–A1. Below A12 the DATBOX does not translate,
  so the lookup runs in R0 together with the DATBOX read, and the physical tag is
  compared in R1. A hit costs 2 clocks, the same as on-chip RAM.
* A disk DMA write invalidates the set it touches in all ways. The tags are
  cleared after every reset.
* Result on the board: 2.6 times faster (`ls -R /` from 43.3 s to 16.7 s; kernel
  build from 3 min 59.6 s to 1 min 33.4 s).

### Stage 5: the complete HD6309 instruction set

* The rest of the 6309 instruction set was added:
  * SEXW, LDQ and STQ;
  * MULD (signed 16×16 on a hardware multiplier);
  * DIVD and DIVQ (a restoring shift-and-subtract divider, 16 or 32 steps);
  * the bit operations BAND, BIAND, BOR, BIOR, BEOR, BIEOR, LDBT and STBT;
  * the E,R / F,R / W,R and ,W / n16,W / ,W++ / ,--W indexed modes with their
    indirect forms.
* The details are in the next section. The extensions were applied by
  `tools/patch_6309_c.py`.
* The reference model's DIVD, DIVQ and MULD were rewritten to follow Atkinson's
  reference. The emulator used a stale value in DIVQ, took C from the wrong
  register, and handled the limits incorrectly.
* Board result: identical speed to stage 4. UniFLEX does not use the new
  instructions, and existing instructions did not change.

### Stage 6: faster SDRAM access

* Bus statistics in simulation showed that the CPU spent about 17 % of all
  clocks waiting for SDRAM writes, against about 5 % waiting for read misses.
* **Posted writes:** the sequencer latches address, data and byte mask, and the
  CPU runs on. It waits only if the next SDRAM access or DMA byte arrives while
  the controller is still busy. A write costs 2 clocks instead of about 6.
  Ordering is preserved.
* **Early read release:** the CPU takes the byte in the same clock the controller
  captures it, and the cache line is filled straight from the data pins. A miss
  costs 7 clocks instead of 8.
* Keeping SDRAM rows open was measured but left out: about 80 % of accesses
  would hit an open row, but read misses are only 1–2 % of bus cycles, so the
  gain would be under 1 %.
* Board result: kernel build 10 % faster (1 min 24.9 s), `ls -R /` 13 % faster
  (14.6 s).

## The HD6309 extensions to the CPU core

The core still has the entity name `cpu09`, with two added debug ports.

| Group | Instructions / features | Stage |
|---|---|---|
| Registers and modes | E, F, W (=E:F), V, MD (NM, FM, IL, /0); LDMD, BITMD; native-mode stacking; FIRQ full stacking with FM=1 | 0 |
| Traps | illegal instruction (vector $FFF0, MD.IL); division by zero (MD bit 7) | 0, 5 |
| Transfers | TFR/EXG with W, V, E, F and the zero register | 0 |
| Inherent D, W, E, F | NEGD COMD LSRD RORD ASRD LSLD ROLD DECD INCD TSTD CLRD; COMW LSRW RORW ROLW DECW INCW TSTW CLRW; COME/F DECE/F INCE/F TSTE/F CLRE/F | 0 |
| Memory operations, all modes | SUBW CMPW SBCD ANDD BITD LDW STW EORD ADCD ORD ADDW; SUBE CMPE LDE STE ADDE; SUBF CMPF LDF STF ADDF | 0 |
| Register to register | ADDR ADCR SUBR SBCR ANDR ORR EORR CMPR | 0 |
| Stack | PSHSW PULSW PSHUW PULUW | 0 |
| Block move | TFM r+,r+ / r-,r- / r+,r / r,r+ | 0 |
| Memory logic | OIM AIM EIM TIM (direct, indexed, extended) | 0 |
| 32-bit | SEXW, LDQ (all modes incl. immediate), STQ | 5 |
| Multiply / divide | MULD, DIVD, DIVQ (results and flags per Atkinson, including the "quotient needs one more bit" and out-of-range cases) | 5 |
| Bit operations | BAND BIAND BOR BIOR BEOR BIEOR LDBT STBT | 5 |
| Indexed modes | E,R  F,R  W,R  ,W  n16,W  ,W++  ,--W and indirect forms | 5 |

The core is instruction-compatible, not cycle-compatible. Kees's kernel was
checked for its use of 6309 features. `sysdefs.h` selects `CPUID 6309`, and the
kernel's first action is `LDMD #3` (native mode plus FIRQ full stacking). It
also uses TFM for block copies, plus LSRD/LSLD, LDW, INCD, DECD, EORR and TFR.

## Verification

* **Lockstep against an independent model:** random programs are generated by
  `tools/gen_random.py`, in 6809 mode and in 6309 mode. They run in GHDL and in
  the VCC HD6309 core, and all registers are compared after every instruction.
  The final round covered:
  * 2,000 programs × 400 instructions and 400 × 1,500 in 6309 mode;
  * 300 × 400 in 6809 mode;
  * 200 without interrupts.

  All runs were identical.
* **Directed corner cases** (`tools/directed.sh`): 1,276 hand-picked instructions.
  They cover:
  * quotients at ±127/128/255/256 and ±32767/32768/65535/65536;
  * −32768 / −1;
  * division by zero in immediate and memory forms;
  * MULD extremes;
  * the SEXW, LDQ and STQ flags;
  * every bit operation on CC, A and B.
* **Mutation check:** a deliberately wrong DIVD carry was caught by 15 of 40
  random programs, which shows that the tests really observe the results.
* **System level:** full UniFLEX boots in GHDL, on on-chip RAM and on SDRAM with
  the cache, using an SD card model and a disk model. Disk images after
  identical runs are byte-identical between stages. The SDRAM model checks every
  access against the chip's timing rules.
* **On the board:** multi-user boot, logins, `ls -R /`, and a full kernel build
  (`do_make` in `/sys/kernel240220/kernel`) after every stage.

## Performance

All timings are on the board, at a 25 MHz system clock.

| Stage | Kernel build (`do_make`) | `ls -R / > /dev/null` |
|---|---|---|
| 3: no cache | 3 min 59.6 s | 43.3 s |
| 4: read cache | 1 min 33.4 s | 16.7 s |
| 5: complete 6309 | 1 min 34.1 s | 16.8 s |
| 6: posted writes | 1 min 24.9 s | 14.6 s |

From stage 3 to stage 6 the kernel build became 2.8 times faster. The build is
almost entirely CPU-bound: only 5–6 s of it is spent waiting for the disk.

**Clock for clock:** 60,000 random 6809 instructions were run through the FPGA
core and through the reference model, with the reference counting cycles for a
6809 and for a 6309 in native mode.

| CPU | Clocks for the same instructions | Relative |
|---|---|---|
| Motorola 6809 | 316,802 | 100 % |
| Hitachi 6309, native mode | 263,453 | 83 % |
| FPGA core (`cpu09h`) | 257,827 | 81 % |

Like the 6309, the core leaves out most of the 6809's idle bus cycles. TFR, for
example, takes 3 clocks instead of 6. Only MUL is slower, at 13 clocks instead
of 11. The instruction mix is uniform rather than taken from real code, so the
figures are indicative.

**Equivalent speed:** about 83–94 % of all clocks are spent on CPU bus cycles;
the rest is waiting for memory. The DE0 therefore behaves like a 6809 at roughly
13–15 MHz. Against Kees's hardware, an HD63C09 at a 4 MHz E clock in native mode
with no wait states, that is an estimated 2.7–3 times faster. That estimate has
not yet been checked by running the same build on Kees's hardware.

## Resource use and timing

Final figures for stage 6, from Quartus II 13.1:

| Resource | Used |
|---|---|
| Logic elements | 5,785 / 15,408 (38 %) |
| Registers | 1,598 |
| Memory bits | 241,664 / 516,096 (47 %) |
| Embedded 9-bit multipliers | 2 / 112 |
| PLLs | 1 / 4 |
| Worst-case setup slack | +6.8 ns (slow 85 °C model, 25 MHz) |

## Known limitations and open items

* **No real-time clock.** The date comes from the file system until it is set.
  A battery-backed RTC (Kees's systems use an MC146818-type part) would need an
  external module.
* **SR4 ports exist only inside the FPGA.** tty01–tty04 work as far as the kernel
  is concerned, but they are not yet routed to GPIO pins.
* **One disk only** (drive 0), backed by the SD card.
* **Not cycle-exact.** The added multiply and divide instructions take 20–40
  clocks, and TFM is not interruptible.
* **`ps`** shows no processes in the C model; this has not been compared on
  real hardware.
* **Next speed step:** a higher CPU clock. Timing has about 7 ns of slack. Most
  of the work would be in re-timing the SDRAM interface and the half-cycle
  memory paths.

## Repository layout and how to build

| Path | Contents |
|---|---|
| `rtl/` | the design: `cpu09h.vhd` (CPU), `uf_soc.vhd` (system), `uf_de0.vhd` (DE0 top level), `sdram_ctrl.vhd`, `cache_way.vhd`, `ide_card.vhd`, `sd_spi.vhd`, `sr4.vhd`, `acia6850.vhd`, `pia6821.vhd`, `lcd1602.vhd` |
| `rom/` | UniBUG_E ROM image, generated from Kees's `unibug_e.s1` (GPL v3, see `rom/README.md`) |
| `quartus/` | Quartus II 13.1 project, pin and timing constraints, programming notes |
| `sim/` | GHDL test benches (`tb_lockstep`, `tb_soc`, `tb_de0`, `tb_sdram`), SDRAM, SD card and disk models |
| `tools/` | lockstep scripts, the random and directed test generators, the reference-model build (`tools/ref`, see its README), `ufemu`, `ufs.py` (reads a UniFLEX file system on the PC), and the patch scripts that turned cpu09l into cpu09h (`patch_6309_a/b/c.py`, kept as a record of the changes) |
| `docs/` | this document's figures |

* **Ready to run:** compiled `uf_de0.sof` and `uf_de0.pof` are attached to the
  [`stage-6` release](https://github.com/pa1wbu/UniFLEX-6309-on-Terasic-DE0-FPGA/releases/tag/stage-6).
* **FPGA:** open `quartus/uf_de0.qpf` in Quartus II 13.1 Web Edition and compile.
  Program the `.sof` over JTAG, or the `.pof` into the EPCS4 with the RUN/PROG
  switch on PROG.
* **SD card:** write `uf240220.img` raw to an SD or SDHC card of at least 128 MB,
  for example with Win32 Disk Imager or `dd`. The image comes from Kees's
  repository (`Software/Disk_Images/uf240220.img.zip`); it is not part of this
  repository.
* **Console:** the DE0's RS-232 port, 19200 baud 8N1. Press `D` at the UniBUG
  prompt to boot, and Ctrl-D at the single-user prompt to go multi-user.
* **Simulation:** GHDL with `--std=93c -fexplicit --ieee=synopsys`; see `README.md`,
  `sim/*.sh` and `tools/lockstep.sh`. The reference model and `ufemu` build with g++ on Linux
  or WSL (`tools/ref/build.sh`, `tools/ref/build_ufemu.sh`).

## Licensing

* **New work in this project** is released under the **BSD 2-Clause License**
  (see `LICENSE`), © 2026 Wilko Bulte. That covers the system design (`uf_soc`,
  `uf_de0`), the SDRAM controller, the cache, the IDE, SD and SR4 emulation, the
  ACIA, PIA and LCD models, the test benches and simulation models, the test
  generators and scripts, and this document.
* **Existing work keeps its original copyright and license:**
  * `rtl/cpu09h.vhd` is derived from John E. Kent's `cpu09l.vhd`, © 2003–2010
    John Kent, **GPL v3 or later**. The 6309 extensions in that file are released
    under the same GPL v3 terms.
  * `tools/ref/` contains code from VCC (Virtual Color Computer), © 2015 Joseph
    Forgione and contributors, **GPL v3**. The fixes made there are under the
    same terms. `ufemu` is linked with it, so `ufemu` binaries fall under GPL v3.
  * `rom/` contains Kees Schoenmakers' UniBUG_E, from his UniFLEX repository,
    **GPL v3**.
* **Consequence for the bitstream:** BSD 2-Clause is compatible with the GPL, but
  a synthesised configuration file contains the GPL v3 CPU core, so it should be
  treated as distributed under GPL v3 terms.
* **Not included:** the UniFLEX disk image and UniFLEX itself. UniFLEX was
  written by Technical Systems Consultants; UniFLEX® was their registered
  trademark. Get the image from Kees's repository.

## Acknowledgements

* **Kees Schoenmakers**, for the CPU09 system and for publishing everything: the
  schematics, GAL equations, UniBUG, the adapted and extended UniFLEX kernel, the
  drivers and the disk images. The register-level detail of this recreation was
  only possible because his design files and sources are public.
* **John E. Kent**, for System09 and the cpu09 VHDL core, the foundation of the
  CPU.
* **Joseph Forgione, Walter Zambotti and the VCC developers**, for an HD6309
  emulator core good enough to serve as a cycle-counting reference model.
* **Darren Atkinson**, for the 6809/6309 programming reference that settled every
  question about 6309 instruction semantics.
* **Chet Simpson and Alan DeKok**, for the HD63B09EP Technical Reference Guide.
* **Technical Systems Consultants**, for UniFLEX.
* **Tristan Gingold and the GHDL contributors**, for the simulator that ran
  millions of verification cycles.
* The design, RTL, verification tooling and this write-up were developed with
  the help of Anthropic's Claude.

## References and links

* Kees Schoenmakers, UniFLEX on Eurocards (CPU09 system):
  <https://github.com/kees1948/UniFLEX>
  * Boards: [CPU09MM3](https://github.com/kees1948/UniFLEX/tree/master/Hardware/CPU09MM3),
    [CPU09MON](https://github.com/kees1948/UniFLEX/tree/master/Hardware/CPU09MON),
    [CPU09SR4](https://github.com/kees1948/UniFLEX/tree/master/Hardware/CPU09SR4),
    [CPU09IDE](https://github.com/kees1948/UniFLEX/tree/master/Hardware/CPU09IDE)
  * [UniBUG boot ROMs](https://github.com/kees1948/UniFLEX/tree/master/Software/UniBug)
  * [Disk images](https://github.com/kees1948/UniFLEX/tree/master/Software/Disk_Images)
  * [Kernel builds](https://github.com/kees1948/UniFLEX/tree/master/Software/Kernel-builds)
* John E. Kent, System09 (6809 system on a chip, cpu09 core):
  <https://opencores.org/projects/system09>;
  GitHub mirror: <https://github.com/freecores/system09>
* VCC (Virtual Color Computer), HD6309 emulator core: <https://github.com/VCCE/VCC>
* Darren Atkinson, *Motorola 6809 and Hitachi 6309 Programmer's Reference* (2009):
  <https://colorcomputerarchive.com/repo/Documents/Books/Motorola%206809%20and%20Hitachi%206309%20Programming%20Reference%20(Darren%20Atkinson).pdf>
* Chet Simpson and Alan DeKok, *HD63B09EP Technical Reference Guide*:
  <https://colorcomputerarchive.com/repo/Documents/Microprocessors/HD6309/HD63B09EP%20Technical%20Reference%20Guide.pdf>
* UniFLEX background: <https://en.wikipedia.org/wiki/UniFLEX>; TSC's 1980
  overview *The UniFLEX Operating System*:
  <https://bitsavers.org/pdf/tsc/uniflex_68xxx/The_UniFLEX_Operating_System_1980.pdf>
* Terasic DE0 board: <https://www.terasic.com.tw/cgi-bin/page/archive.pl?Language=English&No=364>
* GHDL: <https://github.com/ghdl/ghdl>, documentation <https://ghdl.github.io/ghdl>
* SD Association, Physical Layer Simplified Specification:
  <https://www.sdcard.org/downloads/pls/>

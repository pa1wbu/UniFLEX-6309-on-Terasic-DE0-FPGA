# UniFLEX on a Terasic DE0 FPGA board

An FPGA recreation of Kees Schoenmakers' **CPU09** UniFLEX system on a Terasic DE0
board (Altera Cyclone III EP3C16). It runs TSC UniFLEX, the Unix-like multi-user
operating system for the 6809 family, unmodified. Kees's UniBUG boot ROM, boot
block, kernel and disk image run as they are, from an SD card, up to multi-user
login.

* **CPU:** a complete HD6309 in VHDL (native mode, every 6309 instruction and
  addressing mode), based on John E. Kent's cpu09 core from System09. It was
  verified instruction by instruction against the VCC 6309 emulator.
* **System:** the CPU09MM3 memory-management board (DATBOX, state counter, fuse,
  stack-depth counter), CPU09MON (UniBUG ROM, ACIA, PIA timer), CPU09SR4 (four
  serial ports) and CPU09IDE (disk with DMA), reproduced at register level.
* **Memory:** 992 KB in the DE0's SDRAM, behind a 16 KB 4-way read cache and
  posted writes.
* **Speed:** roughly a 6809 at 13–15 MHz, or about three times Kees's 4 MHz
  HD63C09 hardware (an estimate). A full UniFLEX kernel build takes 1 min 25 s.

How it was built, stage by stage, with verification, performance, credits and
licensing: **[DESIGN.md](DESIGN.md)**.

![Board timings per stage](docs/performance.png)

## What you need

* A Terasic DE0 (the original Cyclone III board, not the DE0-Nano or DE0-CV).
* Quartus II **13.1** Web Edition, the last version that supports Cyclone III.
  On Windows 10/11 its USB-Blaster driver will not install (its signature is too
  old); install the signed driver from a current Quartus release and keep using
  13.1 for compiling and programming, see [quartus/README.md](quartus/README.md#the-usb-blaster-driver-on-windows-10-and-11).
* An SD or SDHC card of 128 MB or more.
* A serial terminal on the DE0's RS-232 port: 19200 baud, 8N1.
* The UniFLEX disk image `uf240220.img`, from Kees's repository:
  [Software/Disk_Images](https://github.com/kees1948/UniFLEX/tree/master/Software/Disk_Images).
  UniFLEX is © Technical Systems Consultants and is **not** included here.

## Quick start

**Ready to run:** the [`stage-6` release](https://github.com/pa1wbu/UniFLEX-6309-on-Terasic-DE0-FPGA/releases/tag/stage-6)
has the compiled configuration files `uf_de0.sof` (JTAG) and `uf_de0.pof` (EPCS4
flash). They contain GPL v3 code (the CPU core and UniBUG), so they are
distributed under the GPL v3; this repository is their source. With those you can skip step 1 and need no Quartus installation beyond the
Programmer and its USB-Blaster driver.

1. **Build the FPGA:** open `quartus/uf_de0.qpf` in Quartus II 13.1 and run Start
   Compilation.
2. **Program it:** load `quartus/output_files/uf_de0.sof` over JTAG (RUN/PROG
   switch on RUN). Or, to keep it over power cycles, write `uf_de0.pof` to the
   EPCS4 flash in Active Serial mode with the switch on PROG. Details are in
   [quartus/README.md](quartus/README.md).
3. **Prepare the SD card:** unzip `uf240220.img.zip` and write the image raw to
   the card from sector 0, with Win32 Disk Imager, Rufus (DD mode) or `dd`. This
   erases the card.
4. **Boot:** after reset, UniBUG prints its banner and `%`. Type `D` to boot from
   the card. At the single-user prompt `++`, Ctrl-D starts multi-user mode;
   `root` logs in without a password.

Always run `sync` before reset or power-off: Uniflex caches disk blocks.

## Board controls and indicators

The DE0's keys, switches, LEDs, 7-segment displays and LCD act as a small front
panel. The displays show the bus state of the last CPU cycle. While the system
runs they change constantly; they are most useful when it hangs or traps, because
they then show where.

**Keys and switches**

| Control | Function |
|---|---|
| KEY0 | reset (UniBUG restarts; the cache tags are cleared) |
| KEY1 | NMI |
| KEY2 | not used |
| SW1–SW0 | select what the 7-segment displays show (table below) |
| SW9–SW2 | not used |
| RUN/PROG slide switch | RUN for normal use and JTAG programming; PROG only for writing the EPCS4 flash |

**7-segment displays HEX3–HEX0** (hexadecimal, HEX3 is the leftmost digit)

| SW1–SW0 | HEX3 | HEX2 | HEX1 | HEX0 |
|---|---|---|---|---|
| 00 | CPU address A15–A12 | A11–A8 | A7–A4 | A3–A0 |
| 01 | physical address A15–A12 | A11–A8 | A7–A4 | A3–A0 |
| 10 | state counter (F = user state) | DATBOX map: 0 = kernel, 1 = user | task number, high digit (0–3) | task number, low digit |
| 11 | physical page A19–A16 | physical page A15–A12 | LIGHTS byte, high digit | LIGHTS byte, low digit |

The decimal points are status lights, independent of the switches:

| Decimal point | Lit when |
|---|---|
| HEX0 | the disk (SD card) is busy |
| HEX1 | the SD card has been initialised |
| HEX2 | an SD card error has occurred since the last reset |
| HEX3 | never |

**Green LEDs**

| LED | Shows |
|---|---|
| LEDG7–LEDG0 | PIA port B, the kernel's LIGHTS byte |
| LEDG8 | CPU in user state (state counter at F) |
| LEDG9 | a trap has been seen since reset (illegal instruction or black-hole access) |

**16×2 LCD**, all values in hexadecimal:

```
A=xxxx  P=xxxxx
S=x T=xx K L=xx!
```

| Field | Meaning |
|---|---|
| `A=xxxx` | CPU address of the last cycle |
| `P=xxxxx` | physical (20-bit) address of the last bus cycle |
| `S=x` | state counter (F = user state) |
| `T=xx` | current task number |
| `K` / `U` | the DATBOX map in use: kernel or user |
| `L=xx` | the kernel's LIGHTS byte (PIA port B) |
| `!` | a trap has been seen since reset; blank otherwise |

## Repository layout

| Path | Contents |
|---|---|
| `rtl/` | the design. `cpu09h.vhd` is the HD6309 CPU (GPL v3, derived from cpu09l). `uf_soc.vhd` is the CPU09 system: bus sequencer, DATBOX, state counter and fuse, cache, ROM window, I/O decode. `uf_de0.vhd` is the DE0 top level: PLL, pins, LEDs, displays, LCD. Plus `sdram_ctrl.vhd`, `cache_way.vhd`, `ide_card.vhd` (CPU09IDE), `sd_spi.vhd` (SD card in SPI mode), `sr4.vhd` (CPU09SR4), `acia6850.vhd`, `pia6821.vhd` and `lcd1602.vhd` |
| `rom/` | Kees's UniBUG_E ROM image (GPL v3), see [rom/README.md](rom/README.md) |
| `quartus/` | Quartus project, pin assignments, timing constraints |
| `sim/` | GHDL test benches and models (SDRAM with timing checks, SD card, disk) |
| `tools/` | lockstep verification, test generators, the reference model and the fast C system model `ufemu` (see [tools/ref/README.md](tools/ref/README.md)), and `ufs.py` for reading a UniFLEX file system on the PC |
| `docs/` | figures |

## Simulation and verification

All simulation uses [GHDL](https://github.com/ghdl/ghdl) with
`--std=93c -fexplicit --ieee=synopsys`. The C tools need g++ and gcc on Linux or
WSL.

**CPU lockstep against the VCC 6309 core:**

    tools/ref/build.sh                     # builds tools/reftrace
    sim/build.sh                           # builds the lockstep testbench
    tools/lockstep.sh 1 400 6309           # one random program, 400 instructions, 6309 set
    tools/batch.sh 1000 1999 400 6309      # 1000 programs in parallel, prints failures only
    tools/directed.sh                      # 1,276 corner cases (divide, multiply, bit ops, ...)

Without `6309` the generator emits only 6809 instructions; `noevents` leaves out
interrupts. Test programs use code at `$C000-$EFFF`, data at `$1000-$7FFF`, a
console at `$FF00`, and interrupt-test registers at `$FF01-$FF06` (set and clear
IRQ, FIRQ and NMI).

**Whole system:**

    sim/build_soc.sh
    cd sim/soc && cp /path/to/uf240220.img /tmp/uf_disk.img
    ghdl -r --std=93c -fexplicit --ieee=synopsys tb_soc -gsdram=true -gram_pages=248 \
         -gtimer_hz=400 -grun_ms=1900 '-gcommands=D^' --ieee-asserts=disable

This boots UniFLEX to the single-user prompt. It takes about 25 minutes for 2 s
of simulated time.

* **Commands:** separate them with `/`; `^` is CR. Each command is typed after
  the next prompt.
* **Options:** `-gsdcard=true` uses the SD card model instead of the disk model;
  `-gcache=false` turns the read cache off; `-gutrace=N` gives a user-state
  instruction trace.
* **Disk image:** `$UF_DISK` selects another image file.
* **Bus statistics:** printed every 100 ms of simulated time.

**Fast C model of the whole system** (boots the image in under a second):

    tools/ref/build_ufemu.sh
    tools/ufemu -t 60 -i 'D^|\d|root^|ls -l^|' rom/unibug_e.bin uf240220.img
    tools/ufemu -k rom/unibug_e.bin uf240220.img      # interactive, real time; Ctrl-\ quits

* **Script syntax:** `^` is CR, `|` waits for 3 s of console silence, `~`
  pauses 1 s, and `\d` is Ctrl-D.
* **Options:** `-s` traces system calls; `-u` traces user/system switches and
  disk I/O; `-x` reports instructions the RTL CPU lacks; `-w` writes changes back
  to the image (otherwise a private copy is used).

## License

New work in this project is © 2026 Wilko Bulte, under the **BSD 2-Clause
License** ([LICENSE](LICENSE)).

Existing work keeps its own copyright and license, all **GPL v3**:
`rtl/cpu09h.vhd` (John E. Kent), `tools/ref/` VCC code (Joseph Forgione and
contributors) and `rom/` (Kees Schoenmakers). A configuration file built from
this design contains the GPL CPU core and is therefore distributed under GPL v3
terms. See [DESIGN.md](DESIGN.md#licensing) for details.

UniFLEX is © Technical Systems Consultants; UniFLEX® was their registered
trademark.

## Credits

Kees Schoenmakers (the CPU09 system, UniBUG, the UniFLEX kernel work and disk
images), John E. Kent (System09 and cpu09), Joseph Forgione, Walter Zambotti and
the VCC developers (HD6309 emulator core), Darren Atkinson (6809/6309
Programmer's Reference), Chet Simpson and Alan DeKok (HD63B09EP Technical
Reference Guide), Technical Systems Consultants (UniFLEX), and the GHDL
developers. Full acknowledgements and links are in [DESIGN.md](DESIGN.md).

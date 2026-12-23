# Stage 6, ready to run

Compiled FPGA configuration files for the Terasic DE0 (Cyclone III EP3C16F484C6),
built with Quartus II 13.1 Web Edition (64-bit, build 162) from the sources of this
repository at stage 6.

| File | Use |
|---|---|
| `uf_de0.sof` | load over JTAG (RUN/PROG switch on RUN); lost at power-off |
| `uf_de0.pof` | write to the EPCS4 configuration flash (Programmer mode "Active Serial Programming", switch on PROG); the board then starts UniBUG at every power-on |

Check the download with `sha256sum -c SHA256SUMS` (Linux) or
`Get-FileHash uf_de0.sof` (Windows PowerShell).

**What it contains:**
* a complete HD6309 CPU;
* Kees Schoenmakers' CPU09MM3, CPU09MON, CPU09SR4 and CPU09IDE, reproduced at
  register level;
* 992 KB of SDRAM behind a 16 KB read cache with posted writes;
* an SD card in place of the IDE disk.

It runs on a 25 MHz system clock.

**To run it:**

1. Program one of the files. On Windows 10/11, first install the USB-Blaster
   driver from a current Quartus release; see `../../quartus/README.md`.
2. Get `uf240220.img.zip` from Kees Schoenmakers' repository,
   <https://github.com/kees1948/UniFLEX/tree/master/Software/Disk_Images>. Unzip it
   and write the image raw to an SD or SDHC card of at least 128 MB.
3. Connect a terminal to the DE0's RS-232 port at 19200 baud, 8N1.
4. Press `D` at the UniBUG `%` prompt. At the `++` prompt, Ctrl-D starts
   multi-user mode.

UniFLEX itself (© Technical Systems Consultants) is not included.

**License:** these files contain the GPL v3 CPU core (derived from John E. Kent's
cpu09) and Kees Schoenmakers' GPL v3 UniBUG ROM. They are therefore distributed
under the GNU General Public License v3. The complete corresponding source is this
repository; see `DESIGN.md` for full licensing and credits.

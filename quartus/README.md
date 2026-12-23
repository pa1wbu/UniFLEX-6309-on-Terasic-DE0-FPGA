# Quartus project: UniFLEX on the Terasic DE0

Quartus II 13.1 Web Edition (the last version with Cyclone III support).

## Building

1. Keep the repository layout: the project refers to `../rtl` and `../rom`.
2. Open `quartus/uf_de0.qpf` and run Processing > Start Compilation.
3. Check the timing in TimeQuest. The PLL clock (25 MHz) must show positive
   setup slack in the "Slow 1200mV 85C" model. The reference build has about
   +6.8 ns.
   * The SDRAM I/O constraints are in `uf_de0.sdc`, against the clock
     `sdram_clk`. The SD card pins are slow and set as false paths.
   * The CPU registers on the falling edge, so the critical paths are
     half-cycle (20 ns) paths.

Reference result: 5,785 logic elements (38 %), 241,664 memory bits (47 %),
2 embedded multiplier elements, 1 PLL.

## Programming

* **Temporarily (JTAG):** Programmer, USB-Blaster, JTAG mode,
  `output_files/uf_de0.sof`, with the DE0's RUN/PROG switch on RUN. The
  configuration is lost at power-off.
* **Permanently (EPCS4 flash):** set the RUN/PROG switch to PROG. In the
  Programmer choose Mode "Active Serial Programming" and add
  `output_files/uf_de0.pof` (device EPCS4). Tick Program/Configure and Verify,
  then Start. Switch back to RUN and power-cycle: the FPGA now loads itself and
  starts UniBUG.
* If the Programmer reports "Can't recognize silicon ID", power-cycle the board
  with the switch already on PROG; the running design can interfere.

## The USB-Blaster driver on Windows 10 and 11

The USB-Blaster driver that comes with Quartus II 13.1 is too old for current
Windows. Its digital signature is not accepted, so Windows 10 and 11 refuse to
install it: the DE0 shows up in Device Manager as an unknown "USB-Blaster" device
and the Programmer finds no hardware. Compiling is not affected; only programming
the board is.

Ways round it, in order of preference:

1. **Use the driver of a current Quartus release.** Tested with
   Quartus Prime Pro **24.1** (`QuartusProSetup-24.1.0.115-windows.exe`): its
   USB-Blaster driver is signed for current Windows. The full Pro installer is a
   download of about 15 GB for what is really just a driver; Altera's free
   standalone *Quartus Prime Programmer* of the same release, from the same
   download page, contains the same driver and is a much smaller download.
   Install either next to Quartus II 13.1, then install its driver:
   * In Device Manager, right-click the USB-Blaster, choose Update driver, Browse
     my computer, and select the `quartus\drivers` folder of the new installation
     (wherever you installed it, for example under `C:\altera_pro\24.1`).
   * Then keep using Quartus II 13.1 for everything, programming included: its
     Programmer works with the newer driver (tested with JTAG `.sof` and Active
     Serial `.pof` programming on two Windows 11 PCs). The newer release is only needed
     for its driver.
2. **Use Terasic's newer USB-Blaster driver package** (on the Terasic wiki) the
   same way, by pointing Device Manager's Update driver at the unpacked folder.
3. **Last resort: start Windows once with driver signature enforcement
   disabled** (Settings > System > Recovery > Advanced startup > Troubleshoot >
   Startup Settings > "Disable driver signature enforcement") and install the
   13.1 driver then. This lowers the system's protection for that session; it
   also does not work on PCs where Secure Boot policy or Memory Integrity blocks
   the driver.

## The SD card

The card holds the UniFLEX disk image raw, from sector 0, with no partition
table and no FAT. Writing it erases whatever is on the card. Any SD or SDHC card
of 128 MB or more works, because the image is 125 MiB. SDXC cards usually work
too in SPI mode.

Get `uf240220.img.zip` from Kees Schoenmakers' repository,
<https://github.com/kees1948/UniFLEX/tree/master/Software/Disk_Images>, and unzip it.

* **Windows:** use Win32 Disk Imager, or Rufus in "DD image" mode.
  1. Choose the card's drive letter carefully.
  2. Select `uf240220.img` and click Write.
  3. If Windows then offers to format the card, answer Cancel.

  The same tool's Read button saves the card back to a file.
* **Linux:** `sudo dd if=uf240220.img of=/dev/sdX bs=1M conv=fsync`, replacing
  `/dev/sdX` with the whole card device, not a partition.

## Booting

* **Console:** the on-board RS-232 port, at true RS-232 levels; the DE0 has a
  pin header there, not a DB-9. 19200 baud, 8N1, no handshake.
* **Keys:** KEY0 is reset and KEY1 is NMI. After reset UniBUG prints its banner
  and the `%` prompt.
* **Booting:** `D` boots from drive 0. You see `image: uniflex`, the kernel
  banner and `Total user memory = 884K`, then the single-user shell prompt `++`.
* **Multi-user:** Ctrl-D in the single-user shell goes multi-user, and init
  starts `Login:` on tty00. `root` logs in without a password. tty01–tty04
  exist only inside the FPGA for now.
* **Date:** there is no real-time clock, so the date comes from the file system
  until you set it.
* **Shutting down:** always `sync` (or shut down properly) before reset or
  power-off.

## Keys, switches, lights and displays

KEY0 is reset and KEY1 is NMI. SW1–SW0 select what the 7-segment displays show;
the other keys and switches are not used. The full description of the LEDs, the
7-segment displays and their decimal points, and the LCD is in the top-level
[README](../README.md#board-controls-and-indicators).

## UniBUG checks

| Command | Shows |
|---|---|
| `K` | memory size: 960 K |
| `C` | configuration: RAM pages and a timer test |
| `EF800F83F` | the start of the ROM |
| `EF400F41F` | task 0's DATBOX map |
| `EF100F11F` | the IDE registers; the status reads `50` |

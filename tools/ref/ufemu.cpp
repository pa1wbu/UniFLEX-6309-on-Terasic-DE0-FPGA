// SPDX-License-Identifier: BSD-2-Clause
// Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
// Note: this program is linked with VCC's HD6309 core (hd6309.cpp, GPL v3 or later),
// so the resulting binary is distributed under GPL v3 or later.
// ufemu: fast C model of the DE0 UniFLEX system (CPU09MM3 + CPU09MON + CPU09SR4 +
// CPU09IDE) around the VCC HD6309 core, for booting a UniFLEX disk image quickly
// and for comparing against the RTL simulation.  The memory/state logic is a direct
// port of rtl/uf_soc.vhd (decode, 74HC193 state counter, fuse, stack-depth counter,
// DATBOX, white/black hole, trap), rtl/pia6821.vhd, rtl/ide_card.vhd.
//
// usage: ufemu [options] ROM.bin DISK.img
//   -t SECONDS   run this many emulated seconds (default 30; 4 MHz E clock)
//   -i SCRIPT    console input; '\r' as \r or ^, '~' = pause 1 s; typed after a
//                quiet period on the console (default "D^")
//   -s           trace system calls (task, PC, call number)
//   -u           trace user/system transitions
//   -k           interactive: real-time, console from stdin after the script; ^\ quits
//   -w           write disk changes back to the image (default: copy-on-write)
//   -x           report instructions the RTL 6309 does not implement
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <unistd.h>
#include <fcntl.h>
#include <termios.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include "defines.h"
#include "hd6309.h"
StubState EmuState;
int JS_Ramp_Clock = 0;
void HD6309AssertInterupt(InterruptSource, Interrupt);
void HD6309DeAssertInterupt(InterruptSource, Interrupt);
int RefStep();
static long long cyc = 0;
void Cycles(unsigned int c) { cyc += c; }
void ResetCycles() { }
int GetCycles() { return (int)cyc; }

static const long long EHZ = 4000000;        // emulated E clock
static const int TIMER_HZ = 100;

// ------------------------------------------------------------------ state
static uint8_t phys_mem[1 << 20];
static uint8_t rom[2048];
static uint8_t dat[1024];
static int cnt = 0, fuse = 0, stkcnt = 0, umap = 0, task = 0;
static bool opt_sys = false, opt_user = false, opt_x = false;
// instructions the RTL core (cpu09h) does not implement: report them (-x)
static const char *rtl_missing(uint16_t pc, uint8_t (*pk)(uint16_t)) {
	uint8_t o = pk(pc), o2 = pk(pc + 1);
	int page = 1; uint16_t q = pc;
	if (o == 0x10 || o == 0x11) { page = o == 0x10 ? 2 : 3; o = o2; q = pc + 1; }
	if (page == 1 && o == 0x14) return "SEXW";
	if (page == 1 && o == 0xCD) return "LDQ #";
	if (page == 2 && (o == 0xDC || o == 0xEC || o == 0xFC)) return "LDQ";
	if (page == 2 && (o == 0xDD || o == 0xED || o == 0xFD)) return "STQ";
	if (page == 3 && (o & 0x8F) == 0x8D) return "DIVD";
	if (page == 3 && (o & 0x8F) == 0x8E) return "DIVQ";
	if (page == 3 && (o & 0x8F) == 0x8F) return "MULD";
	if (page == 3 && o >= 0x30 && o <= 0x37) return "bit op";
	bool idx = (o >= 0x30 && o <= 0x33 && page == 1) || (o & 0xF0) == 0x60 || (o & 0xF0) == 0xA0 || (o & 0xF0) == 0xE0;
	if (idx) {
		uint8_t pb = pk(q + 1);
		if (pb & 0x80) {
			uint8_t m = pb & 0x1F;
			if ((pb & 0x9F) == 0x87 || (pb & 0x9F) == 0x8A || (pb & 0x9F) == 0x8E) return "indexed E/F/W,R";
			if (pb == 0x8F || pb == 0x90 || pb == 0xAF || pb == 0xB0 || pb == 0xCF || pb == 0xD0 || pb == 0xEF || pb == 0xF0) return "indexed ,W";
			(void)m;
		}
	}
	return 0;
}

// PIA (CPU09MON): port A timer bits, port B LIGHTS, CA1 timer, CB1 memory trap
struct Pia { uint8_t ora, ddra, orb, ddrb, cra, crb; int ca1, cb1; } pia;
static uint8_t tbits = 0;
static long long tnext = 0;

// ACIA console + 4 on the SR4
struct Acia { uint8_t cr, rdr; int rdrf; std::string out; };
static Acia acia[5];
static uint8_t sr4lat[2];

// IDE
static uint8_t ide_err = 1, ide_scnt = 1, ide_lba0 = 1, ide_lba1 = 0, ide_lba2 = 0, ide_devhd = 0;
static uint8_t ide_status = 0x50, ide_latch = 0;
static int ide_intrq = 0;
static uint16_t ide_dcnt = 0;
static long long ide_done_at = -1;
static uint8_t *disk; static long disk_size;
static long disk_reads = 0, disk_writes = 0;

// console input script
static std::string script = "D^";
static size_t spos = 0;
static long long next_in = 0, last_out = 0;
static bool interactive = false, script_done = false;

// ------------------------------------------------------------------ devices
static void pia_edges(int ca1, int cb1) {
	Pia &p = pia;
	if ((p.cra & 2) ? (!p.ca1 && ca1) : (p.ca1 && !ca1)) p.cra |= 0x80;
	if ((p.crb & 2) ? (!p.cb1 && cb1) : (p.cb1 && !cb1)) p.crb |= 0x80;
	p.ca1 = ca1; p.cb1 = cb1;
}
static uint8_t pia_rd(int rs) {
	Pia &p = pia;
	uint8_t pa_out = (p.ora & p.ddra) | ~p.ddra, pa_in = (tbits << 4) | 0x0F;
	switch (rs) {
	case 0: if (p.cra & 4) { p.cra &= 0x7F; return (p.ora & p.ddra) | (pa_in & ~p.ddra); } return p.ddra;
	case 1: return p.cra;
	case 2: if (p.crb & 4) { p.crb &= 0x7F; return (p.orb & p.ddrb) | (0xFF & ~p.ddrb); } return p.ddrb;
	default: return p.crb;
	}
	(void)pa_out;
}
static void pia_wr(int rs, uint8_t d) {
	Pia &p = pia;
	switch (rs) {
	case 0: if (p.cra & 4) p.ora = d; else p.ddra = d; break;
	case 1: p.cra = (p.cra & 0xC0) | (d & 0x3F); break;
	case 2: if (p.crb & 4) p.orb = d; else p.ddrb = d; break;
	default: p.crb = (p.crb & 0xC0) | (d & 0x3F); break;
	}
}
static int acia_irq(Acia &a) {
	if ((a.cr & 3) == 3) return 0;
	return ((a.cr & 0x80) && a.rdrf) || ((a.cr & 0x60) == 0x20);   // TDRE always 1 (instant TX)
}
static uint8_t acia_rd(int n, int rs) {
	Acia &a = acia[n];
	if (!rs) return (a.cr & 3) == 3 ? 0 : (acia_irq(a) << 7) | 2 | a.rdrf;   // 00 in master reset
	a.rdrf = 0; return a.rdr;
}
static void acia_wr(int n, int rs, uint8_t d) {
	Acia &a = acia[n];
	if (!rs) { a.cr = d; if ((d & 3) == 3) a.rdrf = 0; return; }
	if (n == 0) { putchar(d); fflush(stdout); last_out = cyc; }
	else a.out += (char)d;
}
static uint8_t ide_rd(int rs) {
	if (!(rs & 0x10)) {
		if (!(rs & 1)) return 0;
		switch ((rs >> 1) & 7) {
		case 1: return ide_err; case 2: return ide_scnt; case 3: return ide_lba0; case 4: return ide_lba1;
		case 5: return ide_lba2; case 6: return ide_devhd;
		case 7: if (rs == 0x0F) ide_intrq = 0; return (ide_devhd & 0x10) ? 0 : ide_status;
		}
		return 0;
	}
	switch (rs & 0xF) {
	case 0: return ide_dcnt >> 8; case 1: return ide_dcnt & 0xFF; case 3: return ide_latch;
	case 8: return (ide_intrq << 7) | ((ide_intrq && (ide_latch & 0x20)) << 2) | 2;
	case 0xC: case 0xD: case 0xE: case 0xF: return (ide_devhd & 0x10) ? 0 : ide_status;
	}
	return 0xFF;
}
static void ide_command(uint8_t c) {
	if (ide_status & 0x80 || (ide_devhd & 0x10)) return;
	ide_intrq = 0; ide_err = 0;
	long lba = ((ide_devhd & 15) << 24) | (ide_lba2 << 16) | (ide_lba1 << 8) | ide_lba0;
	int n = ide_scnt ? ide_scnt : 256;
	if (c == 0xC8 || c == 0xCA) {
		bool rd = c == 0xC8, dma = (ide_latch & 0x40) && (((ide_latch >> 7) & 1) == rd);
		for (int s = 0; s < n; s++, lba++) {
			if ((lba + 1) * 512 > disk_size) { ide_status = 0x51; ide_err = 0x40; break; }
			if (opt_user) fprintf(stderr, "[DISK %s LBA %ld -> %05X]\n", rd ? "read " : "write", lba, ((ide_latch & 15) << 16) | ide_dcnt);
			rd ? disk_reads++ : disk_writes++;
			for (int i = 0; i < 512; i++) {
				uint32_t pa = ((ide_latch & 15) << 16) | ide_dcnt;
				if (dma) { if (rd) phys_mem[pa] = disk[lba * 512 + i]; else disk[lba * 512 + i] = phys_mem[pa]; ide_dcnt++; }
			}
		}
		if (ide_status != 0x51) ide_status = 0x50;
		ide_done_at = cyc + 2000 + 100 * n;           // completes a little later
		ide_status |= 0x80;
	} else if ((c >= 0x10 && c <= 0x1F) || c == 0x91 || c == 0xEF || (c >= 0xE0 && c <= 0xE7)) {
		ide_status = 0xD0; ide_done_at = cyc + 200;
	} else {
		ide_status = 0x51; ide_err = 0x04; ide_intrq = 1;
	}
	(void)n;
}
static void ide_wr(int rs, uint8_t d) {
	if (!(rs & 0x10)) {
		if (!(rs & 1)) return;
		switch ((rs >> 1) & 7) {
		case 2: ide_scnt = d; break; case 3: ide_lba0 = d; break; case 4: ide_lba1 = d; break;
		case 5: ide_lba2 = d; break; case 6: ide_devhd = d; break; case 7: ide_command(d); break;
		}
		return;
	}
	switch (rs & 0xF) {
	case 0: ide_dcnt = (ide_dcnt & 0xFF) | (d << 8); break;
	case 1: ide_dcnt = (ide_dcnt & 0xFF00) | d; break;
	case 3: ide_latch = d; break;
	}
}

// ------------------------------------------------------------------ bus (uf_soc.vhd)
static int is_ram(uint32_t p) { return (p >> 15) != 0x1F; }

static uint8_t bus(uint16_t a, int wr, uint8_t d, int iack) {
	int sys = cnt != 15;
	int f = fuse; fuse = 0;                                    // fuse lasts one VMA cycle
	if (!sys) { if (wr) stkcnt = (stkcnt + 1) & 0xFF; else if (!iack) stkcnt = 0; }
	int lclio = sys && (a >> 4) == 0xFE0;
	int a_hi = a >= 0xFE00;
	int xfexx = iack || ((sys || f) && a_hi && !lclio);
	int datsel = sys && (a >> 10) == 0x3D && !umap;
	if (xfexx) {
		uint16_t ra = a & 0x7FF;
		if (umap && iack) ra &= ~0x10;
		return wr ? 0xFF : rom[ra];
	}
	if (lclio) {
		if (wr) {
			switch (a & 15) {
			case 1: if (cnt == 0) fuse = 1; cnt = (cnt - 1) & 15; break;
			case 2: umap = d >> 7; break;
			case 3: task = d & 0x3F; break;
			}
			return 0xFF;
		}
		return (a & 15) == 0 ? stkcnt : 0xFF;
	}
	if (datsel) { if (wr) dat[a & 0x3FF] = d; return dat[a & 0x3FF]; }
	if (a_hi) return 0xFF;                                     // IVMA
	int idx = umap ? (task << 4) | (a >> 12) : (a >> 12);
	uint32_t p = ((uint32_t)dat[idx] << 12) | (a & 0xFFF);
	if (is_ram(p)) { if (wr) phys_mem[p] = d; return phys_mem[p]; }
	uint32_t pg = p >> 12;
	if (pg == 0xFC) return 0x00;
	if (pg == 0xFD) {
		if (!sys) { pia_edges(pia.ca1, 0); pia_edges(pia.ca1, 1); }   // trap pulse on CB1
		return 0x3F;
	}
	if (p >= 0xFF800) return wr ? 0xFF : rom[p & 0x7FF];
	if ((p & ~3) == 0xFF000) { if (wr) { acia_wr(0, p & 1, d); return 0xFF; } return acia_rd(0, p & 1); }
	if ((p & ~3) == 0xFF004) { if (wr) { pia_wr(p & 3, d); return 0xFF; } return pia_rd(p & 3); }
	if ((p & ~15) == 0xFF010) {
		int rs = p & 15, ch = rs >> 2;
		if (rs & 2) { if (wr) sr4lat[rs >> 3] = d; return sr4lat[rs >> 3]; }
		if (wr) { acia_wr(1 + ch, rs & 1, d); return 0xFF; }
		return acia_rd(1 + ch, rs & 1);
	}
	if ((p & ~0x1F) == 0xFF100) { if (wr) { ide_wr(p & 0x1F, d); return 0xFF; } return ide_rd(p & 0x1F); }
	return 0xFF;
}
// side-effect free read with the current map (for traces)
static uint8_t peek(uint16_t a) {
	int idx = umap ? (task << 4) | (a >> 12) : (a >> 12);
	uint32_t p = ((uint32_t)dat[idx] << 12) | (a & 0xFFF);
	return is_ram(p) ? phys_mem[p] : 0xFF;
}

static uint8_t sys_peek(uint16_t a) {             // what the CPU would fetch, no side effects
	int sys = cnt != 15;
	if ((sys || fuse) && a >= 0xFE00 && !(sys && (a >> 4) == 0xFE0)) return rom[a & 0x7FF];
	return peek(a);
}
unsigned char MemRead8(unsigned short a) { return bus(a, 0, 0, 0); }
void MemWrite8(unsigned char d, unsigned short a) { bus(a, 1, d, 0); }
unsigned short MemRead16(unsigned short a) { uint8_t h = MemRead8(a); return (h << 8) | MemRead8(a + 1); }
void MemWrite16(unsigned short d, unsigned short a) { MemWrite8(d >> 8, a); MemWrite8(d & 0xff, a + 1); }
unsigned short VecRead16(unsigned short a) {             // IACK: BS=1 BA=0
	uint8_t h = bus(a, 0, 0, 1), l = bus(a + 1, 0, 0, 1);
	if (opt_user && cnt == 15) fprintf(stderr, "[K enter vec %04X t=%.3f]\n", a, cyc / (double)EHZ);
	cnt = (cnt + 1) & 15;                                   // counts up at the end of IACK
	return (h << 8) | l;
}

// ------------------------------------------------------------------ main
static struct termios tsave; static bool traw = false;
static void restore() { if (traw) tcsetattr(0, TCSANOW, &tsave); }

int main(int argc, char **argv) {
	double secs = 30; bool wback = false; int c;
	while ((c = getopt(argc, argv, "t:i:sukwx")) != -1) switch (c) {
		case 'x': opt_x = true; break;
		case 't': secs = atof(optarg); break;
		case 'i': script = optarg; break;
		case 's': opt_sys = true; break;
		case 'u': opt_user = true; break;
		case 'k': interactive = true; break;
		case 'w': wback = true; break;
		default: return 2;
	}
	if (argc - optind < 2) { fprintf(stderr, "usage: ufemu [-t s] [-i script] [-s] [-u] [-k] [-w] rom.bin disk.img\n"); return 2; }
	FILE *f = fopen(argv[optind], "rb"); if (!f) { perror(argv[optind]); return 1; }
	fread(rom, 1, 2048, f); fclose(f);
	int fd = open(argv[optind + 1], wback ? O_RDWR : O_RDONLY); if (fd < 0) { perror(argv[optind + 1]); return 1; }
	struct stat st; fstat(fd, &st); disk_size = st.st_size;
	disk = (uint8_t *)mmap(0, disk_size, PROT_READ | PROT_WRITE, wback ? MAP_SHARED : MAP_PRIVATE, fd, 0);
	if (interactive && isatty(0)) {
		tcgetattr(0, &tsave); struct termios t = tsave; cfmakeraw(&t); t.c_oflag |= OPOST;
		tcsetattr(0, TCSANOW, &t); traw = true; atexit(restore);
	}
	if (interactive) fcntl(0, F_SETFL, O_NONBLOCK);
	HD6309Init(); HD6309Reset();
	long long end = (long long)(secs * EHZ), tick = EHZ / (TIMER_HZ * 16);
	tnext = tick;
	if (interactive) end = 1LL << 62;                       // run until ^\ (or EOF on stdin)
	struct timespec t0; clock_gettime(CLOCK_MONOTONIC, &t0);
	while (cyc < end) {
		if (interactive && (cyc & 0x3FFF) < 8) {                // pace to real time
			struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
			double wall = (t.tv_sec - t0.tv_sec) + (t.tv_nsec - t0.tv_nsec) * 1e-9;
			double ahead = cyc / (double)EHZ - wall;
			if (ahead > 0.002) usleep((useconds_t)(ahead * 1e6));
		}
		// interrupts (level): ACIAs, PIA, IDE
		int irq = 0;
		for (auto &a : acia) irq |= acia_irq(a);
		irq |= ((pia.cra & 0x81) == 0x81) || ((pia.crb & 0x81) == 0x81);
		irq |= ide_intrq && (ide_latch & 0x20);
		if (irq) HD6309AssertInterupt(IS_PIA0_HSYNC, INT_IRQ); else HD6309DeAssertInterupt(IS_PIA0_HSYNC, INT_IRQ);

		uint16_t pc = HD6309GetState().PC;
		static int sys_pend = -1; static uint16_t sys_ret = 0;
		if (opt_sys && sys_pend >= 0 && cnt == 15 && task == sys_pend && pc == sys_ret) {
			VCC::CPUState s = HD6309GetState();
			fprintf(stderr, "   -> %s D=%04X X=%04X\n", (s.CC & 1) ? "ERR" : "ok ", (s.A << 8) | s.B, s.X);
			sys_pend = -1;
		}
		if (opt_sys && cnt == 15 && peek(pc) == 0x11 && peek(pc + 1) == 0x3F) {
			static const char *nm[] = {"indir","?","exec","fork","wait","term","break","stack","cpint","spint","open","create","read","write","seek","close","dup","dups","link","unlink","crtsd","chdir","lock","chown","chprm","chkacc","defacc","ofstat","status","mount","unmnt","crpipe","gtid","guid","suid","setpr","cdata","profil","trap","time","stime","ttime","update","alarm","stop","ttyget","ttyset","lrec","urec","systat","sacct","ttynum","filtim","skopen","skbind","sklist","skconn","skacpt","skrecv","sksend","msleep","ummap"};
			uint16_t ap = pc + 3; int call = peek(pc + 2);
			static const int nargs[] = {1,0,2,0,0,0,1,0,2,1,2,2,2,2,3,0,0,0,2,1,3,1,1,2,2,2,1,1,2,3,1,0,0,0,0,0,1,4,1,1,0,1,0,1,0,1,1,0,0,0,0,0,1};
			sys_ret = call == 0 ? pc + 5 : call == 1 ? pc + 3 : pc + 3 + 2 * (call < 53 ? nargs[call] : 0);
			if (call == 0) { ap = (peek(pc + 3) << 8) | peek(pc + 4); call = peek(ap); ap++; }
			else if (call == 1) { ap = HD6309GetState().X; call = peek(ap); ap++; }
			uint16_t a0 = (peek(ap) << 8) | peek(ap + 1);
			fprintf(stderr, "[t%02d %04X %-6s", task, pc, call < (int)(sizeof nm / sizeof *nm) ? nm[call] : "?");
			if (call == 2 || call == 10 || call == 11 || call == 19 || call == 20 || call == 21 || call == 28) {
				fputc(' ', stderr); for (int i = 0; i < 40 && peek(a0 + i); i++) fputc(peek(a0 + i), stderr);
			} else fprintf(stderr, " %04X", a0);
			fprintf(stderr, " @%.3f]\n", cyc / (double)EHZ);
			sys_pend = task;
		}
		if (opt_x) {
			const char *m = rtl_missing(pc, sys_peek);
			if (m) {
				static int seen = 0;
				if (seen++ < 50) fprintf(stderr, "[RTL-missing %s at %s %04X task %d @%.3f]\n", m, cnt == 15 ? "user" : "kernel", pc, task, cyc / (double)EHZ);
			}
		}
		long long c0 = cyc;
		int r = RefStep();
		if (cyc == c0) cyc += (r == 1) ? 4 : 2;               // SYNC/CWAI idle, or uncounted
		// timer: 16 sub-ticks per TIMER_HZ period, CA1 = bit 3
		while (cyc >= tnext) {
			tnext += tick;
			if (pia.ora & pia.ddra & 1) tbits = 0; else tbits = (tbits + 1) & 15;
			pia_edges(tbits >> 3 & 1, pia.cb1);
		}
		if (ide_done_at >= 0 && cyc >= ide_done_at) { ide_done_at = -1; ide_status &= 0x7F; ide_intrq = 1; }
		// console input
		if (!acia[0].rdrf && cyc >= next_in) {
			if (spos < script.size()) {
				if (last_out && cyc - last_out > EHZ / 5) {    // after 0.2 s of console silence
					char ch = script[spos++];
					if (ch == '~') next_in = cyc + EHZ;
					else if (ch == '|') { if (cyc - last_out < 3 * EHZ) { spos--; next_in = cyc + EHZ / 10; } }
					else if (ch == '\\' && spos < script.size()) {   // \d = ^D, \c = ^C
						char e = script[spos++]; acia[0].rdr = e == 'd' ? 4 : e == 'c' ? 3 : e; acia[0].rdrf = 1; next_in = cyc + EHZ / 500;
					}
					else { acia[0].rdr = ch == '^' ? '\r' : ch; acia[0].rdrf = 1; next_in = cyc + EHZ / 500; }
				}
			} else if (!script_done) { script_done = true; }
			else if (interactive) {
				char ch; int n = read(0, &ch, 1);
				if (n == 0) break;                                // EOF
				if (n == 1) {
					if (ch == 0x1C) break;                     // ^\ quits
					acia[0].rdr = ch == '\n' ? '\r' : ch; acia[0].rdrf = 1; next_in = cyc + EHZ / 500;
				}
			}
		}
	}
	restore();
	fprintf(stderr, "\n[ufemu: %.2f s emulated, cnt=%d task=%d, disk %ld reads %ld writes", cyc / (double)EHZ, cnt, task, disk_reads, disk_writes);
	for (int i = 1; i < 5; i++) if (acia[i].out.size()) fprintf(stderr, ", tty%02d out %zu bytes", i, acia[i].out.size());
	fprintf(stderr, "]\n");
	for (int i = 1; i < 5; i++) if (acia[i].out.size()) {
		fprintf(stderr, "[tty%02d: ", i);
		for (char ch : acia[i].out.substr(0, 200)) fputc(ch >= 32 && ch < 127 ? ch : '.', stderr);
		fprintf(stderr, "]\n");
	}
	return 0;
}

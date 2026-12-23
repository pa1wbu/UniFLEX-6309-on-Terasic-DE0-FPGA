// SPDX-License-Identifier: BSD-2-Clause
// Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
/* disk.c : disk image backend for the GHDL simulation (VHPIDIRECT).
 * Maps a working copy of a UniFLEX disk image (path in $UF_DISK, default
 * /tmp/uf_disk.img) read/write, so the simulated kernel's writes persist. */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static unsigned char *img;
static long size;

int disk_open(void)
{
    const char *p = getenv("UF_DISK");
    if (!p) p = "/tmp/uf_disk.img";
    int fd = open(p, O_RDWR);
    if (fd < 0) { perror(p); return 0; }
    struct stat st;
    fstat(fd, &st);
    size = st.st_size;
    img = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (img == MAP_FAILED) { perror("mmap"); return 0; }
    fprintf(stderr, "disk: %s, %ld sectors\n", p, size / 512);
    return (int)(size / 512);
}

int disk_rd(int pos) { return (pos >= 0 && pos < size) ? img[pos] : 0; }
int disk_wr(int pos, int v) { if (pos >= 0 && pos < size) img[pos] = (unsigned char)v; return 0; }

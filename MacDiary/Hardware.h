#ifndef MACDIARY_HARDWARE_H
#define MACDIARY_HARDWARE_H
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    int warning, temperature, spare, threshold, used;
    uint64_t read, written, hours, cycles, unsafe, mediaErrors, errorLog;
    uint32_t warmMinutes, hotMinutes;
    uint64_t hostReads, hostWrites, busyMinutes;
    uint32_t status;
    int stage; // 1 unsupported, 2 plug-in, 3 interface, 4 read
} MDHealth;

bool MDReadHealth(uint32_t device, MDHealth *out);

typedef struct {
    uint64_t user, kernel, nice, idle, busy, used, compressed, swap, swapIn, swapOut;
    uint64_t wired, internalBytes, purgeable, freeBytes, fileBacked, swapTotal;
    uint64_t pageIn, pageOut, faults, compressedIn, compressedOut;
    int pressure;
    bool hasSwap, hasVM, hasCPU;
} MDSystem;
MDSystem MDReadSystem(bool cpu, bool memory);
typedef struct { char key[5]; double value; } MDReading;
typedef struct { double cpu, gpu, fan; int count; MDReading readings[64]; } MDThermal;
MDThermal MDThermalRead(void);
double MDBootTime(void);

typedef struct {
    int pid, parent;
    uint64_t birth, read, written, memory;
    double cpuSeconds;
    char name[128];
} MDTask;
// Returns the number filled, or a negative required capacity to retry.
int MDTasks(MDTask *buffer, int capacity);

typedef struct {
    int pid, fd, mode;
    int64_t offset;
    char relative[1024];
} MDOpenFile;
int MDFilesInFolder(const char *directory, MDOpenFile *files, int capacity);

typedef struct {
    char name[32];
    uint64_t down, up, packetsIn, packetsOut, errorsIn, errorsOut, drops;
} MDNetwork;
int MDInterfaces(MDNetwork *buffer, int capacity);

#endif

#ifndef MACDIARY_HARDWARE_H
#define MACDIARY_HARDWARE_H
#include <stdint.h>
#include <stdbool.h>

typedef struct {
    int warning, temperature, spare, threshold, used;
    uint64_t read, written, hours, cycles, unsafe, mediaErrors, errorLog;
    uint32_t warmMinutes, hotMinutes;
} MDHealth;

bool MDReadHealth(uint32_t device, MDHealth *out);

typedef struct {
    uint64_t user, idle, busy, used, compressed, swap, swapIn, swapOut;
    int pressure;
    bool hasSwap, hasVM, hasCPU;
} MDSystem;
MDSystem MDReadSystem(void);
typedef struct { double cpu, gpu, fan; } MDThermal;
MDThermal MDThermalRead(void);
double MDBootTime(void);

typedef struct {
    int pid, parent;
    uint64_t birth, read, written, memory;
    double cpuSeconds;
    char name[128];
} MDTask;
int MDTasks(MDTask *buffer, int capacity);

typedef struct {
    int pid, fd, mode;
    int64_t offset;
    char relative[1024];
} MDOpenFile;
int MDFilesInFolder(const char *directory, MDOpenFile *files, int capacity);

typedef struct {
    char name[32];
    uint64_t down, up;
} MDNetwork;
int MDInterfaces(MDNetwork *buffer, int capacity);

#endif

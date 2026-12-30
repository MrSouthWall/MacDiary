#include "Hardware.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <libproc.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <net/if.h>
#include <net/if_mib.h>
#include <net/route.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <string.h>
#include <stdlib.h>
#include <fcntl.h>

// Start at the block device. USB bridges sometimes advertise the user client
// several levels above it. Never issue NVMe commands that modify the drive.
bool MDReadHealth(uint32_t device, MDHealth *out) {
    io_registry_entry_t service = device;
    IOObjectRetain(service);
    while (service) {
        CFTypeRef prop = IORegistryEntryCreateCFProperty(service, CFSTR("NVMe SMART Capable"), NULL, 0);
        if (prop && CFEqual(prop, kCFBooleanTrue)) {
            CFRelease(prop);
            break;
        }
        if (prop) CFRelease(prop);
        io_registry_entry_t parent = 0;
        IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent);
        IOObjectRelease(service);
        service = parent;
    }
    if (!service) { out->stage = 1; return false; }
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn status = IOCreatePlugInInterfaceForService(service, kIONVMeSMARTUserClientTypeID,
                                                        kIOCFPlugInInterfaceID, &plugin, &score);
    IOObjectRelease(service);
    if (status != kIOReturnSuccess || !plugin) {
        out->stage = 2;
        out->status = status;
        if (plugin) IODestroyPlugInInterface(plugin);
        return false;
    }
    IONVMeSMARTInterface **api = NULL;
    HRESULT result = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (void **)&api);
    if (result || !api) {
        out->stage = 3;
        out->status = (uint32_t)result;
        IODestroyPlugInInterface(plugin);
        return false;
    }
    NVMeSMARTData data = {0};
    status = (*api)->SMARTReadData(api, &data);
    (*api)->Release(api);
    // Stop the user client as well as releasing the COM interface.
    IODestroyPlugInInterface(plugin);
    if (status != kIOReturnSuccess) { out->stage = 4; out->status = status; return false; }
    *out = (MDHealth){
        .hostReads = data.HOST_READ_COMMANDS[0], .hostWrites = data.HOST_WRITE_COMMANDS[0],
        .busyMinutes = data.CONTROLLER_BUSY_TIME[0],
        .warning = data.CRITICAL_WARNING, .temperature = data.TEMPERATURE - 273,
        .spare = data.AVAILABLE_SPARE, .threshold = data.AVAILABLE_SPARE_THRESHOLD,
        .used = data.PERCENTAGE_USED, .read = data.DATA_UNITS_READ[0],
        .written = data.DATA_UNITS_WRITTEN[0], .hours = data.POWER_ON_HOURS[0],
        .cycles = data.POWER_CYCLES[0], .unsafe = data.UNSAFE_SHUTDOWNS[0],
        .mediaErrors = data.MEDIA_ERRORS[0], .errorLog = data.NUM_ERROR_INFO_LOG_ENTRIES[0]
    };
    memcpy(&out->warmMinutes, data.RESERVED2, 4);
    memcpy(&out->hotMinutes, data.RESERVED2 + 4, 4);
    return true;
}

double MDBootTime(void) {
    struct timeval boot = {0};
    size_t size = sizeof boot;
    return sysctlbyname("kern.boottime", &boot, &size, NULL, 0) ? 0 : boot.tv_sec;
}

MDSystem MDReadSystem(bool readCPU, bool readMemory) {
    MDSystem s = {0};
    if (!readCPU && !readMemory) return s;
    mach_port_t host = mach_host_self();
    host_cpu_load_info_data_t cpu = {0};
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (readCPU && host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cpu, &count) == KERN_SUCCESS) {
        s.user = cpu.cpu_ticks[CPU_STATE_USER];
        s.kernel = cpu.cpu_ticks[CPU_STATE_SYSTEM];
        s.nice = cpu.cpu_ticks[CPU_STATE_NICE];
        s.busy = s.user + s.kernel + s.nice;
        s.idle = cpu.cpu_ticks[CPU_STATE_IDLE];
        s.hasCPU = true;
    }
    if (!readMemory) {
        mach_port_deallocate(mach_task_self(), host);
        return s;
    }
    vm_statistics64_data_t vm = {0};
    count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        uint64_t page = vm_kernel_page_size;
        s.hasVM = true;
        s.compressed = vm.compressor_page_count * page;
        uint64_t app = vm.internal_page_count > vm.purgeable_count ? vm.internal_page_count - vm.purgeable_count : 0;
        s.used = (app + vm.wire_count) * page + s.compressed;
        s.wired = vm.wire_count * page;
        s.internalBytes = vm.internal_page_count * page;
        s.purgeable = vm.purgeable_count * page;
        s.fileBacked = vm.external_page_count * page;
        s.freeBytes = vm.free_count * page;
        s.pageIn = vm.pageins * page;
        s.pageOut = vm.pageouts * page;
        s.faults = vm.faults;
        s.compressedIn = vm.compressions * page;
        s.compressedOut = vm.decompressions * page;
        s.swapIn = vm.swapins * page;
        s.swapOut = vm.swapouts * page;
    }
    mach_port_deallocate(mach_task_self(), host);
    struct xsw_usage swap = {0};
    size_t size = sizeof swap;
    if (sysctlbyname("vm.swapusage", &swap, &size, NULL, 0) == 0) {
        s.swap = swap.xsu_used;
        s.swapTotal = swap.xsu_total;
        s.hasSwap = true;
    }
    size = sizeof s.pressure;
    sysctlbyname("kern.memorystatus_vm_pressure_level", &s.pressure, &size, NULL, 0);
    return s;
}

// Optional read-only AppleSMC telemetry. The controller ABI is not public.
// Only query key information and read values, with explicit type/size checks.
typedef struct {
    uint32_t key;
    uint8_t version[8], power[16];
    uint32_t size, type;
    uint8_t attributes, reserved[3], result, status, operation, padding;
    uint32_t index;
    uint8_t bytes[32];
} SMCQuery;
_Static_assert(sizeof(SMCQuery) == 80, "SMC input size");

static uint32_t fourCC(const char *key) {
    return ((uint32_t)key[0] << 24) | ((uint32_t)key[1] << 16) | ((uint32_t)key[2] << 8) | (uint32_t)key[3];
}
static double readSensor(io_connect_t client, const char *key) {
    SMCQuery request = {.key = fourCC(key), .operation = 9}, response = {0};
    size_t count = sizeof response;
    if (IOConnectCallStructMethod(client, 2, &request, sizeof request, &response, &count) ||
        response.result || count != sizeof response || (response.size != 2 && response.size != 4)) return 0;
    request.size = response.size;
    request.type = response.type;
    request.operation = 5;
    if (IOConnectCallStructMethod(client, 2, &request, sizeof request, &response, &count) ||
        response.result || count != sizeof response) return 0;
    if (request.type == fourCC("flt ") && request.size == 4) {
        float value = 0;
        memcpy(&value, response.bytes, 4);
        return value;
    }
    int raw = (response.bytes[0] << 8) | response.bytes[1];
    if (request.type == fourCC("sp78")) return (int16_t)raw / 256.0;
    if (request.type == fourCC("fpe2")) return raw / 4.0;
    return 0;
}
MDThermal MDThermalRead(void) {
    MDThermal thermal = {0};
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return thermal;
    io_connect_t client = 0;
    IOReturn result = IOServiceOpen(service, mach_task_self(), 0, &client);
    IOObjectRelease(service);
    if (result) return thermal;
    static const char *keys[] = {
        "TC0P","TC0D","TC0E","TC0F","Tp00","Tp01","Tp04","Tp05","Tp06","Tp09","Tp0C","Tp0D",
        "Tp0H","Tp0L","Tp0P","Tp0V","Tp0X","Tp0Y","Tp0b","Tp0e","Tp0g","Tp0m","Tp1E","Tp1Q",
        "Te04","Te05","Te06","Te09","Te0H","Te0S","Te0T","Tg0G","Tg0H","Tg0K","Tg0L","Tg0d",
        "Tg0e","Tg0j","Tg0k","Tg1U","Tg1k","TG0P","Tg05","Tg0D"
    };
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); ++i) {
        double value = readSensor(client, keys[i]);
        if (!(value >= 5 && value <= 130)) continue;
        MDReading *reading = &thermal.readings[thermal.count++];
        memcpy(reading->key, keys[i], 4);
        reading->value = value;
        double *peak = keys[i][1] == 'g' || keys[i][1] == 'G' ? &thermal.gpu : &thermal.cpu;
        if (value > *peak) *peak = value;
    }
    _Static_assert(sizeof(keys) / sizeof(keys[0]) + 4 <= 64, "thermal reading capacity");
    for (int i = 0; i < 4; ++i) {
        char key[] = "F0Ac";
        key[1] += i;
        double fan = readSensor(client, key);
        if (!(fan > 0 && fan < 20000)) continue;
        MDReading *reading = &thermal.readings[thermal.count++];
        memcpy(reading->key, key, 4);
        reading->value = fan;
        if (fan > thermal.fan) thermal.fan = fan;
    }
    IOServiceClose(client);
    return thermal;
}

int MDTasks(MDTask *buffer, int capacity) {
    pid_t pids[8192];
    int n = proc_listallpids(pids, sizeof pids);
    if (n <= 0) return 0;
    if (n > (int)(sizeof pids / sizeof pids[0])) n = (int)(sizeof pids / sizeof pids[0]);
    if (n > capacity) return -n;
    mach_timebase_info_data_t timeBase;
    mach_timebase_info(&timeBase);
    int filled = 0;
    for (int i = 0; i < n; ++i) {
        struct rusage_info_v2 usage = {0};
        if (proc_pid_rusage(pids[i], RUSAGE_INFO_V2, (rusage_info_t *)&usage)) continue;
        MDTask *row = &buffer[filled];
        row->pid = pids[i];
        row->parent = 0;
        row->birth = usage.ri_proc_start_abstime;
        row->read = usage.ri_diskio_bytesread;
        row->written = usage.ri_diskio_byteswritten;
        row->memory = usage.ri_phys_footprint;
        row->cpuSeconds = (double)(usage.ri_user_time + usage.ri_system_time) * timeBase.numer / timeBase.denom / 1e9;
        // One lookup returns both the parent and the registered name.
        struct proc_bsdinfo info = {0};
        if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info) {
            row->parent = info.pbi_ppid;
        }
        if (!pids[i]) strlcpy(row->name, "kernel_task", sizeof row->name);
        else if (info.pbi_name[0] && !info.pbi_name[sizeof(info.pbi_name)-1]) {
            strlcpy(row->name, info.pbi_name, sizeof row->name);
        } else if (proc_name(pids[i], row->name, sizeof row->name) <= 0) continue;
        filled++;
    }
    return filled;
}

// Optional, time-limited inspection. Only return relative names beneath the
// explicitly selected root. FD offsets are observations, not byte counters.
int MDFilesInFolder(const char *directory, MDOpenFile *files, int capacity) {
    size_t length = strlen(directory);
    pid_t pids[8192];
    int n = proc_listallpids(pids, sizeof pids);
    int used = 0;
    for (int i = 0; i < n && i < 8192 && used < capacity; i++) {
        struct proc_fdinfo fds[2048];
        int bytes = proc_pidinfo(pids[i], PROC_PIDLISTFDS, 0, fds, sizeof fds);
        for (int k = 0; k < bytes / (int)sizeof(fds[0]) && used < capacity; k++) {
            if (fds[k].proc_fdtype != PROX_FDTYPE_VNODE) continue;
            struct vnode_fdinfowithpath info = {0};
            if (proc_pidfdinfo(pids[i], fds[k].proc_fd, PROC_PIDFDVNODEPATHINFO, &info, sizeof info) != sizeof info) continue;
            const char *path = info.pvip.vip_path;
            if (strncmp(path, directory, length) != 0 || !path[length] || !S_ISREG(info.pvip.vip_vi.vi_stat.vst_mode)) continue;
            MDOpenFile *file = files + used++;
            file->pid = pids[i];
            file->fd = fds[k].proc_fd;
            file->mode = info.pfi.fi_openflags & (FREAD | FWRITE);
            file->offset = info.pfi.fi_offset;
            strlcpy(file->relative, path + length, sizeof file->relative);
        }
    }
    return used;
}

// Use 64-bit link counters. Do not count loopback, VPN overlays or bridges
// again on top of their underlying physical interfaces.
int MDInterfaces(MDNetwork *buffer, int capacity) {
    int mib[] = {CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0};
    size_t size = 0;
    if (sysctl(mib, 6, NULL, &size, NULL, 0) != 0 || size == 0) return 0;
    char *data = malloc(size);
    if (!data) return 0;
    int n = 0;
    if (sysctl(mib, 6, data, &size, NULL, 0) == 0) {
        for (char *p = data; p + sizeof(struct if_msghdr) <= data + size && n < capacity;) {
            struct if_msghdr2 *header = (struct if_msghdr2 *)p;
            if (!header->ifm_msglen || p + header->ifm_msglen > data + size) break;
            p += header->ifm_msglen;
            if (header->ifm_type != RTM_IFINFO2 || header->ifm_msglen < sizeof *header) continue;
            if (!if_indextoname(header->ifm_index, buffer[n].name)) continue;
            if (strncmp(buffer[n].name, "en", 2) && strncmp(buffer[n].name, "pdp_ip", 6)) continue;
            buffer[n].down = header->ifm_data.ifi_ibytes;
            buffer[n].up = header->ifm_data.ifi_obytes;
            buffer[n].packetsIn = header->ifm_data.ifi_ipackets;
            buffer[n].packetsOut = header->ifm_data.ifi_opackets;
            buffer[n].errorsIn = header->ifm_data.ifi_ierrors;
            buffer[n].errorsOut = header->ifm_data.ifi_oerrors;
            buffer[n].drops = header->ifm_data.ifi_iqdrops;
            n++;
        }
    }
    free(data);
    return n;
}

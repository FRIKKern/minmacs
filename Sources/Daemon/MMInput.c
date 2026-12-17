// Read only the two IOKit signals requested by the daemon. EOF ends this
// process even when the daemon was terminated in the middle of a sample.
#include "MMDaemon.h"
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>
#include <unistd.h>

int main(void) {
    char request;
    while (read(STDIN_FILENO, &request, 1) == 1) {
        MMInput input = {.idle = -1, .battery = -1};
        io_service_t hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"));
        if (hid) {
            CFTypeRef idle = IORegistryEntryCreateCFProperty(hid, CFSTR("HIDIdleTime"), NULL, 0);
            int64_t ns;
            if (idle && CFGetTypeID(idle) == CFNumberGetTypeID() &&
                CFNumberGetValue(idle, kCFNumberSInt64Type, &ns)) input.idle = ns / 1e9;
            if (idle) CFRelease(idle);
            IOObjectRelease(hid);
        }
        CFTypeRef sources = IOPSCopyPowerSourcesInfo();
        if (sources) {
            CFStringRef type = IOPSGetProvidingPowerSourceType(sources);
            if (type) input.battery = CFEqual(type, CFSTR(kIOPSBatteryPowerValue));
            CFRelease(sources);
        }
        if (write(STDOUT_FILENO, &input, sizeof input) != sizeof input) break;
    }
    return 0;
}

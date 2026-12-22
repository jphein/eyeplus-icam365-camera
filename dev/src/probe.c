/* probe — report what the on-device environment actually is.
 *
 * Exists because BusyBox on these cameras LIES: `command -v` and `which`
 * report applets that are not compiled in (base64, uudecode, xxd, od,
 * printf, wget, tftp, nc, curl are all absent on 57.x). A compiled probe
 * asks the kernel and libc directly rather than asking a shell that
 * misreports itself.
 */
#include <stdio.h>
#include <sys/utsname.h>
#include <unistd.h>
#include <sys/sysinfo.h>

int main(void)
{
    struct utsname u;
    struct sysinfo si;

    if (uname(&u) == 0)
        printf("kernel   %s %s %s\n", u.sysname, u.release, u.machine);
    if (sysinfo(&si) == 0)
        printf("uptime   %lds\nram      %luK total, %luK free\n",
               si.uptime, si.totalram / 1024, si.freeram / 1024);
    printf("page     %ld bytes\ncpus     %ld\n",
           sysconf(_SC_PAGESIZE), sysconf(_SC_NPROCESSORS_ONLN));
    printf("uid      %d\n", (int)getuid());
    return 0;
}

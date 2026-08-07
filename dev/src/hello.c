#include <stdio.h>
#include <sys/utsname.h>
int main(void){
    struct utsname u;
    uname(&u);
    printf("hello from %s %s %s\n", u.nodename, u.sysname, u.release);
    return 0;
}

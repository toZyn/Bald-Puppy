require("ffi").cdef([[
int open(const char *path,int flags,...);
int close(int fd);
int fsync(int fd);
long write(int fd,const void *data,unsigned long count);
]])

#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneGLSurface.h"

#include <errno.h>
#include <linux/dma-buf.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static int sync_read(int fd, uint64_t op) {
    struct dma_buf_sync request = { .flags = DMA_BUF_SYNC_READ | op };
    int status;
    do { status = ioctl(fd, DMA_BUF_IOCTL_SYNC, &request); }
    while (status < 0 && (errno == EINTR || errno == EAGAIN));
    return status;
}

/* Map only dma-bufs. Regular files may be resized concurrently, so read them
 * with pread instead of risking a SIGBUS on a truncated mapping. */
int rune_dmabuf_copy_plane(int fd, uint32_t offset, uint32_t stride, uint32_t row,
                           uint32_t rows, uint8_t *out, size_t capacity) {
    if (fd < 0 || row == 0 || rows == 0 || stride < row || !out ||
        (uint64_t)row * rows > capacity) return 0;
    const uint64_t size = offset + (uint64_t)stride * rows;
    if (size > SIZE_MAX || size > INT64_MAX) return 0;
    struct stat info;
    if (fstat(fd, &info) != 0) return 0;
    if (info.st_size > 0 && (uint64_t)info.st_size < size) return 0;
    if (sync_read(fd, DMA_BUF_SYNC_START) == 0) {
        int copied = 0;
        if (info.st_size <= 0) {
            off_t bytes = lseek(fd, 0, SEEK_END);
            (void)lseek(fd, 0, SEEK_SET);
            if (bytes < 0 || (uint64_t)bytes < size) goto end;
        }
        void *mapped = mmap(NULL, (size_t)size, PROT_READ, MAP_SHARED, fd, 0);
        if (mapped != MAP_FAILED) {
            const uint8_t *base = (const uint8_t *)mapped + offset;
            for (uint32_t y = 0; y < rows; y++)
                memcpy(out + (size_t)y * row, base + (size_t)y * stride, row);
            munmap(mapped, (size_t)size);
            copied = 1;
        }
    end:
        return sync_read(fd, DMA_BUF_SYNC_END) == 0 && copied;
    }
    if (errno != ENOTTY || !S_ISREG(info.st_mode)) return 0;
    for (uint32_t y = 0; y < rows; y++) {
        size_t done = 0;
        while (done < row) {
            off_t at = (off_t)(offset + (uint64_t)y * stride + done);
            ssize_t n = pread(fd, out + (size_t)y * row + done, row - done, at);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return 0;
            done += (size_t)n;
        }
    }
    return 1;
}
#endif

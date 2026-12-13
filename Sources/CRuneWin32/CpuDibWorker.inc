/* Included by CpuDib.c. The UI owns the backing storage except while an
   accepted blit is reading it. The worker never holds a Swift pointer. */
static void release_regions(RuneWinClipRegions *cache) {
    if (cache->combined) DeleteObject(cache->combined);
    if (cache->scratch) DeleteObject(cache->scratch);
    *cache = (RuneWinClipRegions){0};
}

static HRGN set_clip_rect(HRGN *slot, RuneDibRect r) {
    if (!*slot) *slot = CreateRectRgn(r.left, r.top, r.right, r.bottom);
    else if (!SetRectRgn(*slot, r.left, r.top, r.right, r.bottom)) return NULL;
    return *slot;
}

static HRGN clip_region(RuneWinClipRegions *cache, const RuneDibPlan *plan) {
    if (!set_clip_rect(&cache->combined, plan->clips[0])) return NULL;
    for (int i = 1; i < plan->count; i++) {
        if (!set_clip_rect(&cache->scratch, plan->clips[i]) ||
            CombineRgn(cache->combined, cache->combined, cache->scratch, RGN_OR) == ERROR) return NULL;
    }
    return cache->combined;
}

static BOOL present_plan(HWND window, HDC source, RuneWinClipRegions *cache, const RuneDibPlan *plan) {
    HDC dst = GetDC(window);
    if (!dst) return FALSE;
    int saved = 0;
    if (plan->count > 1) {
        HRGN region = clip_region(cache, plan);
        if (region && (saved = SaveDC(dst)) != 0 && ExtSelectClipRgn(dst, region, RGN_AND) == ERROR) {
            RestoreDC(dst, saved);
            saved = 0;
        }
    }
    RuneDibRect r = plan->bounds;
    /* Never publish a partial sequence of blits. The compositor can sample
       the redirection surface after any one GDI command. */
    BOOL ok = BitBlt(dst, r.left, r.top, r.right - r.left, r.bottom - r.top, source, r.left, r.top, SRCCOPY);
    if (saved && !RestoreDC(dst, saved)) ok = FALSE;
    if (!GdiFlush()) ok = FALSE;
    ReleaseDC(window, dst);
    return ok;
}

struct RuneWinDibWorker {
    HANDLE thread, request, done;
    HWND window;
    HBITMAP bitmap;
    RuneDibPlan plan;
    LONG stop, failed;
    BOOL pending; /* UI thread only */
};

static DWORD WINAPI dib_present_worker(void *opaque) {
    struct RuneWinDibWorker *worker = opaque;
    HDC memory = CreateCompatibleDC(NULL);
    RuneWinClipRegions regions = {0};
    while (WaitForSingleObject(worker->request, INFINITE) == WAIT_OBJECT_0) {
        if (InterlockedCompareExchange(&worker->stop, 0, 0)) break;
        HWND window = worker->window;
        HGDIOBJ old = memory ? SelectObject(memory, worker->bitmap) : NULL;
        BOOL ok = FALSE;
        if (old && old != HGDI_ERROR) {
            ok = present_plan(window, memory, &regions, &worker->plan);
            if (!SelectObject(memory, old)) {
                DeleteDC(memory);
                memory = NULL;
                ok = FALSE;
            }
        }
        InterlockedExchange(&worker->failed, !ok);
        SetEvent(worker->done);
        if (!ok) PostMessageW(window, RUNE_WIN_DIB_RETRY_MESSAGE, 0, 0);
    }
    release_regions(&regions);
    if (memory) DeleteDC(memory);
    return 0;
}

static void release_worker(struct RuneWinDibWorker *worker) {
    if (!worker) return;
    if (worker->thread) {
        InterlockedExchange(&worker->stop, 1);
        SetEvent(worker->request);
        WaitForSingleObject(worker->thread, INFINITE);
        CloseHandle(worker->thread);
    }
    if (worker->done) CloseHandle(worker->done);
    if (worker->request) CloseHandle(worker->request);
    free(worker);
}

static struct RuneWinDibWorker *create_worker(void) {
    struct RuneWinDibWorker *worker = calloc(1, sizeof(*worker));
    if (!worker) return NULL;
    worker->request = CreateEventW(NULL, FALSE, FALSE, NULL);
    worker->done = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (worker->request && worker->done)
        worker->thread = CreateThread(NULL, 0, dib_present_worker, worker, 0, NULL);
    if (!worker->thread) {
        release_worker(worker);
        return NULL;
    }
    return worker;
}

static BOOL dispatch_plan(RuneWinDib *dib, HWND window, RuneDibPlan plan) {
    if (!dib->worker) dib->worker = create_worker();
    struct RuneWinDibWorker *worker = dib->worker;
    if (!worker || !dib->previous || !SelectObject(dib->dc, dib->previous)) return FALSE;
    worker->window = window;
    worker->bitmap = dib->bitmap;
    worker->plan = plan;
    worker->pending = TRUE;
    if (SetEvent(worker->request)) return TRUE;
    worker->pending = FALSE;
    SelectObject(dib->dc, dib->bitmap);
    return FALSE;
}

static BOOL collect_worker(RuneWinDib *dib, BOOL wait) {
    struct RuneWinDibWorker *worker = dib->worker;
    if (!worker || !worker->pending) return FALSE;
    HANDLE handles[2] = {worker->done, worker->thread};
    DWORD result = WaitForMultipleObjects(2, handles, FALSE, wait ? INFINITE : 0);
    if (result == WAIT_TIMEOUT) return FALSE;
    worker->pending = FALSE;
    BOOL failed = result != WAIT_OBJECT_0 || InterlockedCompareExchange(&worker->failed, 0, 0);
    if (result != WAIT_OBJECT_0) {
        release_worker(worker);
        dib->worker = NULL;
    }
    HGDIOBJ old = SelectObject(dib->dc, dib->bitmap);
    if (!old || old == HGDI_ERROR) failed = TRUE;
    rune_dib_step(&dib->ownership, RuneDibCompleted, (RuneDibSync){0}, failed);
    if (failed) dib->retry_full = TRUE;
    return failed;
}

int32_t rune_win_dib_collect(RuneWinDib *dib) {
    return dib && collect_worker(dib, FALSE);
}

int32_t rune_win_dib_drain(RuneWinDib *dib) {
    if (!dib) return 0;
    if (rune_dib_step(&dib->ownership, RuneDibDrain, (RuneDibSync){0}, 0) & RuneDibWait) {
        if (collect_worker(dib, TRUE)) dib->ownership.valid = 0;
    }
    return !dib->retry_full;
}

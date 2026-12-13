#ifndef RUNE_WIN_DROP_OFFER_H
#define RUNE_WIN_DROP_OFFER_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Borrowed data for one synchronous OLE enter, over or drop. Text on enter
   is an availability bit only. Never hold onto these pointers after return. */
typedef struct RuneWinDropOffer {
    const uint16_t * const *paths;
    uint32_t path_count;
    const uint16_t *text;
    uint32_t text_length;
    int32_t has_text;
    uint32_t allowed;
    uint32_t selected;
    const uint8_t *descriptors;
    uint32_t descriptor_bytes;
    void *object;
    void *description;
    /* The target is pinned for the duration of the synchronous dispatch.
       Re-entrant IDataObject calls can end this session or start another. */
    const uint64_t *current_generation;
    uint64_t generation;
} RuneWinDropOffer;

static inline int rune_win_drop_is_current(const RuneWinDropOffer *offer) {
    return offer && (!offer->current_generation || *offer->current_generation == offer->generation);
}

void rune_win_drop_description(const RuneWinDropOffer *, int32_t kind, const uint16_t *message, const uint16_t *insert);
int32_t rune_win_drop_has_contents(const RuneWinDropOffer *, int32_t index, int32_t single);
int32_t rune_win_drop_write_contents(const RuneWinDropOffer *, int32_t index, int32_t single,
                                    int32_t has_size, uint64_t size, const uint16_t *destination);
#ifdef __cplusplus
}
#endif
#endif

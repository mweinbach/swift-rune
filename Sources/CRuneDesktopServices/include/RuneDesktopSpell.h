#ifndef RUNE_DESKTOP_SPELL_H
#define RUNE_DESKTOP_SPELL_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*RuneSpellString)(void *context, const char *utf8);
typedef void (*RuneSpellRange)(void *context, size_t start_utf8, size_t length_utf8);

/* Operations are synchronous and may be called from any thread. Return 1
   when the dictionary answered, 0 when the service or dictionary is absent.
   A callback's data is borrowed until it returns. Tags are BCP 47. */
int rune_spell_languages(void *context, RuneSpellString emit);
int rune_spell_check(const char *tag, const char *text, void *context, RuneSpellRange emit);
int rune_spell_suggest(const char *tag, const char *word, void *context, RuneSpellString emit);
int rune_spell_learn(const char *tag, const char *word);

#if defined(_WIN32)
/* Reuse one UTF-16 word through every active dictionary. */
int rune_spell_suggest_utf16(const char *tag, const uint16_t *word, void *context, RuneSpellString emit);
int rune_spell_learn_utf16(const char *tag, const uint16_t *word);
/* ICU dialect names and collation are optional on older Windows. Callers
   open a collator for one sort and close it on the same thread. */
int rune_spell_display_name(const char *tag, const char *locale, void *context, RuneSpellString emit);
void *rune_spell_open_collator(const char *locale);
int rune_spell_compare(const void *collator, const uint16_t *a, int32_t alen, const uint16_t *b, int32_t blen);
void rune_spell_close_collator(void *collator);
#endif

#ifdef __cplusplus
}
#endif
#endif

#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RuneWinAcrylicTarget RuneWinAcrylicTarget;
typedef struct RuneWinAcrylicBrush RuneWinAcrylicBrush;
typedef struct RuneWinEffectsWatch RuneWinEffectsWatch;

// WinRT objects belong to the UI apartment. Functions return HRESULT.
// The graph's colors and matrix are supplied by Swift's AcrylicRecipe.
int32_t rune_win_material_composed(int32_t *enabled);
int32_t rune_win_material_dispatcher(void);
int32_t rune_win_material_compositor(RuneWinAcrylicTarget **target);
int32_t rune_win_material_backdrop(RuneWinAcrylicTarget *target);
void rune_win_material_release_backdrop(RuneWinAcrylicTarget *target);
RuneWinEffectsWatch *rune_win_material_watch(void *hwnd);
void rune_win_material_unwatch(RuneWinEffectsWatch *watch);
int32_t rune_win_material_policy(RuneWinEffectsWatch *watch);
int32_t rune_win_material_enable(void *hwnd, int32_t enabled);
int32_t rune_win_material_create(void *hwnd, RuneWinAcrylicTarget **target);
void rune_win_material_destroy(RuneWinAcrylicTarget *target);
int32_t rune_win_material_brush(RuneWinAcrylicTarget *target, const float *saturation20,
                                const float *luminosity4, const float *tint4, RuneWinAcrylicBrush **brush);
void rune_win_material_release_brush(RuneWinAcrylicBrush *brush);
void rune_win_material_detach_brushes(RuneWinAcrylicTarget *target);
int32_t rune_win_material_insert(RuneWinAcrylicTarget *target, int32_t slot);
int32_t rune_win_material_update(RuneWinAcrylicTarget *target, int32_t slot, float x, float y,
                                 float width, float height, float radius, float opacity,
                                 int32_t geometric, const RuneWinAcrylicBrush *brush, uint32_t flat_argb);
int32_t rune_win_material_hide(RuneWinAcrylicTarget *target, int32_t slot);
void rune_win_material_remove(RuneWinAcrylicTarget *target, int32_t slot);
int32_t rune_win_material_commit(RuneWinAcrylicTarget *target);

#ifdef __cplusplus
}
#endif

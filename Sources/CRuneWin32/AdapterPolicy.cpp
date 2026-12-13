#if defined(_WIN32)
#include "AdapterPicker.hpp"

extern "C" void rune_gpu_set_power_preference(unsigned value) {
    RuneAdapterPicker::appPowerPreference().store(value <= 2 ? value : 0, std::memory_order_release);
}
#endif

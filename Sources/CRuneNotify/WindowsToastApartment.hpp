#pragma once

#ifdef _WIN32
#include <windows.h>
#include <roapi.h>

namespace rune_notify {
class ToastApartment {
    const HRESULT result;
public:
    ToastApartment() : result(RoInitialize(RO_INIT_MULTITHREADED)) {}
    ToastApartment(const ToastApartment&) = delete;
    ToastApartment& operator=(const ToastApartment&) = delete;
    ~ToastApartment() {
        if (SUCCEEDED(result)) RoUninitialize();
    }
    explicit operator bool() const noexcept {
        return SUCCEEDED(result) || result == RPC_E_CHANGED_MODE;
    }
};
}
#endif

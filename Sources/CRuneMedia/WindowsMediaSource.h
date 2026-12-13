#pragma once
#include "WindowsMediaFoundation.h"
#include "RuneMediaByteSource.h"
#include <memory>

namespace rune_mf {

// A validated target can be opened by multiple independent readers. Each byte
// stream owns its own cursor and a reference to the underlying Swift provider.
class Target {
    std::unique_ptr<wchar_t[]> location;
    wchar_t hint[32]{};
    RuneMediaByteSource provider{};
public:
    Target() = default;
    Target(const Target &) = delete;
    Target &operator=(const Target &) = delete;
    ~Target() { if (provider.release) provider.release(provider.context); }

    HRESULT init(const char *uri, const char *extension, const RuneMediaByteSource *stream);
    HRESULT resolve(IMFMediaSource **source) const;
    HRESULT open(IMFAttributes *options, IMFSourceReader **reader) const;
    const wchar_t *url() const { return location.get(); }
};

} // namespace rune_mf

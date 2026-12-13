#pragma once

namespace RuneDComp {
// Both the swap-chain tree and the one-visual GDI cover can be torn down
// after a lost device, a destroyed HWND, or a partially completed creation.
// Never let a failed COM call skip the remaining detach operations.
template<typename Visual, typename Target, typename Device>
void teardown(Visual *content, Visual *root, Target *target, Device *device) noexcept {
    if (content) {
        (void)content->SetContent(nullptr);
        if (content != root) (void)content->RemoveAllVisuals();
    }
    if (root) (void)root->RemoveAllVisuals();
    if (target) (void)target->SetRoot(nullptr);
    if (device) (void)device->Commit();
}

// Synchronize transfers between the flip visual and the HWND redirection
// surface. Normal frame submissions must stay asynchronous.
template<typename Device>
auto commitAndWait(Device *device) -> decltype(device->Commit()) {
    const auto status = device->Commit();
    return status < 0 ? status : device->WaitForCommitCompletion();
}
}

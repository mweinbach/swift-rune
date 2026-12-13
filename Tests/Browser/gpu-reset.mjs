// Start before mounting a WebGPU canvas. Count replacements and expose the
// first real device for a driver reset while the browser owns its resources.
export function watchGPUReset() {
    const requestAdapter = navigator.gpu.requestAdapter.bind(navigator.gpu);
    let firstDevice, devices = 0;
    navigator.gpu.requestAdapter = async options => {
        const adapter = await requestAdapter(options);
        if (!adapter) return null;
        const requestDevice = adapter.requestDevice.bind(adapter);
        adapter.requestDevice = async descriptor => {
            const device = await requestDevice(descriptor);
            if (++devices === 1) {
                firstDevice = device;
                // The public API allows intentional destruction. Model an unexpected driver reset
                // by translating its reason; the actual native device and its resources still die.
                Object.defineProperty(device, 'lost', { value: device.lost.then(info => ({
                    reason: 'unknown', message: 'Fixture reset (' + info.reason + ')'
                })) });
            }
            return device;
        };
        return adapter;
    };
    return {
        get devices() { return devices; },
        reset() { firstDevice.destroy(); },
        restore() { delete navigator.gpu.requestAdapter; }
    };
}

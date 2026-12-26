// A HEIC or HEIF's pixels, the right way up, for dm_photo.js. libheif-js 1.23.7 (LICENSE-libheif.txt).
"use strict";
importScripts("libheif.js" + self.location.search);

self.onmessage = async (e) => {
    try {
        const heif = await libheif({ locateFile: (name) => name + self.location.search });
        const image = new heif.HeifDecoder().decode(new Uint8Array(e.data.bytes))[0];
        const width = image.get_width(), height = image.get_height();
        const shown = await new Promise((resolve) => image.display({ data: new Uint8ClampedArray(width * height * 4), width, height }, resolve));
        self.postMessage({ pixels: shown.data.buffer, width, height }, [shown.data.buffer]);
    } catch (err) {
        self.postMessage({ failed: true });
    }
};

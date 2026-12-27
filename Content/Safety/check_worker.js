// Whether a photo someone sent is likely nudity, for messages.js to blur. It runs here, on the reader's
// device, and nothing about it is sent. nsfwjs 4.3.0's MobileNetV2 (LICENSE-nsfwjs.txt) on TensorFlow.js
// 4.22.0 (LICENSE-tensorflow.txt).
const VERSION = self.location.search;
const SIDE = 224;
// Of one that moves.
const FRAMES = 8;
const DRAWN = 1, PORN = 3, SEXY = 4;

let ready = null;
async function load() {
    if (!self.tf) importScripts("tf-core.min.js" + VERSION, "tf-layers.min.js" + VERSION, "tf-backend-wasm.min.js" + VERSION);
    const file = async (name, as) => {
        const res = await fetch(new URL(name + VERSION, self.location.href));
        if (!res.ok) throw new Error(name);
        return res[as]();
    };
    // A browser without SIMD can't run it, so its photos go unchecked.
    const simd = new URL("tfjs-backend-wasm-simd.wasm" + VERSION, self.location.href).href;
    tf.wasm.setWasmPaths({ "tfjs-backend-wasm.wasm": simd, "tfjs-backend-wasm-simd.wasm": simd, "tfjs-backend-wasm-threaded-simd.wasm": simd });
    const [model, weightData, on] = await Promise.all([file("model.json", "json"), file("model.bin", "arrayBuffer"), tf.setBackend("wasm")]);
    if (!on) throw new Error("wasm");
    return tf.loadLayersModel(tf.io.fromMemory({ modelTopology: model.modelTopology, weightSpecs: model.weightSpecs, weightData }));
}

// The frames of one that moves, each a WebP of its own, and where they go (webpSize() in dm_e2ee.js).
function framesOf(bytes) {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const three = (at) => view.getUint16(at, true) | (bytes[at + 2] << 16);
    const frames = [];
    for (let at = 44; at + 24 <= bytes.length; at += 8 + view.getUint32(at + 4, true)) {
        const data = bytes.subarray(at + 24, at + 8 + view.getUint32(at + 4, true));
        const file = new Uint8Array(12 + data.length);
        file.set([0x52, 0x49, 0x46, 0x46]);
        new DataView(file.buffer).setUint32(4, 4 + data.length, true);
        file.set([0x57, 0x45, 0x42, 0x50], 8);
        file.set(data, 12);
        frames.push({ file, x: three(at + 8) * 2, y: three(at + 11) * 2 });
    }
    return { width: three(24) + 1, height: three(27) + 1, frames };
}

async function flagged(model, canvas) {
    const scores = tf.tidy(() => model.predict(tf.expandDims(tf.div(tf.cast(tf.browser.fromPixels(canvas), "float32"), 255), 0)));
    const of = await scores.data();
    scores.dispose();
    const shown = of[DRAWN] + of[PORN];
    return shown > 0.5 || shown + of[SEXY] > 0.85;
}

async function check(bytes, type) {
    const model = await (ready = ready || load().catch((err) => { ready = null; throw err; }));
    const canvas = new OffscreenCanvas(SIDE, SIDE);
    const context = canvas.getContext("2d", { willReadFrequently: true });
    context.imageSmoothingQuality = "high";
    const moving = bytes[0] === 0x52 && bytes[15] === 0x58 ? framesOf(bytes) : null;
    if (!moving) {
        const picture = await createImageBitmap(new Blob([bytes], { type }));
        context.drawImage(picture, 0, 0, SIDE, SIDE);
        picture.close();
        return flagged(model, canvas);
    }
    const { width, height, frames } = moving;
    const looks = new Set([0, frames.length - 1]);
    for (let i = 1; i < FRAMES - 1; i++) looks.add(Math.round(i * (frames.length - 1) / (FRAMES - 1)));
    for (let i = 0; i < frames.length; i++) {
        const picture = await createImageBitmap(new Blob([frames[i].file], { type }));
        context.drawImage(picture, frames[i].x * SIDE / width, frames[i].y * SIDE / height, picture.width * SIDE / width, picture.height * SIDE / height);
        picture.close();
        if (looks.has(i) && await flagged(model, canvas)) return true;
    }
    return false;
}

let last = Promise.resolve();
self.onmessage = (e) => {
    const { id, bytes, type } = e.data;
    last = last.then(() => check(new Uint8Array(bytes), type)).then((found) => self.postMessage({ id, found }), () => self.postMessage({ id, failed: true }));
};

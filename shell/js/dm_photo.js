/*!
 * Empanadas.io Messages: a picture made ready to send on the device it is on (docs/MESSAGES.md,
 * Photos): at most 1080p, a WebP, on white where it was see-through, without where and when it was
 * taken. The site loads this file as window.dmPhoto; the desktop app's screens have the same file.
 */
(function (root, factory) {
    "use strict";
    if (typeof module === "object" && module.exports) {
        module.exports = factory(globalThis);
    } else {
        root.dmPhoto = factory(root);
    }
})(typeof self !== "undefined" ? self : this, function (root) {
    "use strict";

    // 1080p, either way round.
    const LONG = 1920;
    const SHORT = 1080;
    // How much of that and at what quality, until it fits.
    const STEPS = [[1, .78], [1, .65], [2 / 3, .65], [1 / 2, .5]];
    const CODECS = "?v=1";
    const HEIF = ["heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs", "mif1", "msf1"];

    // A phone's HEIC often has no type, and a type can be wrong.
    const ACCEPT = "image/*,.heic,.heif,.avif";
    const PICTURE = /\.(jpe?g|jfif|png|gif|webp|hei[cf]s?|avif|bmp|tiff?|jxl|svg|ico)$/i;

    function isPicture(file) {
        return file.type ? file.type.startsWith("image/") : !file.name || PICTURE.test(file.name) || !file.name.includes(".");
    }

    function fit(width, height, share) {
        const scale = Math.min(1, LONG * share / Math.max(width, height), SHORT * share / Math.min(width, height));
        return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
    }

    const tag = (bytes, at) => String.fromCharCode(...bytes.subarray(at, at + 4));

    function isHeif(bytes) {
        return tag(bytes, 4) === "ftyp" && HEIF.includes(tag(bytes, 8));
    }

    // An iPhone's pictures are Display P3, which libheif leaves for the reader to say.
    function isP3(bytes) {
        const head = new TextDecoder("latin1").decode(bytes.subarray(0, 65536)).replace(/\0/g, "");
        return head.includes("Display P3");
    }

    // The lossy frame alone, as every reader takes it (webpSize() in dm_e2ee.js): browsers wrap it
    // with a colour profile. Null for anything else.
    function plainWebp(bytes) {
        const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
        if (bytes.length < 30 || tag(bytes, 0) !== "RIFF" || tag(bytes, 8) !== "WEBP") return null;
        for (let at = 12; at + 8 <= bytes.length;) {
            const length = view.getUint32(at + 4, true), end = at + 8 + length + (length & 1);
            if (tag(bytes, at) === "VP8 " && end <= bytes.length) {
                const out = new Uint8Array(12 + end - at);
                out.set(bytes.subarray(0, 12));
                out.set(bytes.subarray(at, end), 12);
                new DataView(out.buffer).setUint32(4, out.length - 8, true);
                return out;
            }
            at = end;
        }
        return null;
    }

    // A worker to a picture, so the page stays usable and what it took is given back.
    function work(url, type, message, transfer) {
        return new Promise((resolve, reject) => {
            const worker = new root.Worker(url, { type });
            const done = (settle, value) => { worker.terminate(); settle(value); };
            worker.onmessage = (e) => (e.data.failed ? done(reject, new Error("bad_photo")) : done(resolve, e.data));
            worker.onerror = (e) => { if (e.preventDefault) e.preventDefault(); done(reject, new Error("unavailable")); };
            worker.postMessage(message, transfer);
        });
    }

    async function decoded(file, base) {
        try { return await root.createImageBitmap(file, { imageOrientation: "from-image" }); } catch (err) { /* an SVG, a HEIC, or an older browser */ }
        const url = URL.createObjectURL(file);
        try {
            const img = new root.Image();
            img.src = url;
            await img.decode();
            return img;
        } catch (err) { /* not one this browser opens */ } finally { URL.revokeObjectURL(url); }
        const bytes = new Uint8Array(await file.arrayBuffer());
        if (!isHeif(bytes)) throw new Error("bad_photo");
        const colorSpace = isP3(bytes) ? "display-p3" : "srgb";
        const { pixels, width, height } = await work(base + "heif_worker.js" + CODECS, "classic", { bytes: bytes.buffer }, [bytes.buffer]);
        return root.createImageBitmap(new root.ImageData(new Uint8ClampedArray(pixels), width, height, { colorSpace }));
    }

    const blobOf = (canvas, type, quality) => new Promise((resolve) => canvas.toBlob(resolve, type, quality));
    const bytesOf = async (blob) => new Uint8Array(await blob.arrayBuffer());

    async function webpOf(canvas, quality, base) {
        // One that can't gives a PNG instead.
        const blob = await blobOf(canvas, "image/webp", quality);
        if (blob && blob.type === "image/webp") return plainWebp(await bytesOf(blob));
        const { width, height } = canvas;
        const pixels = canvas.getContext("2d").getImageData(0, 0, width, height).data.buffer;
        const made = await work(base + "webp_worker.js" + CODECS, "module", { pixels, width, height, quality }, [pixels]);
        return plainWebp(new Uint8Array(made.bytes));
    }

    /*
     * maxBytes: the most it may be. webp: false for a site that only takes JPEG. onProgress: 0 to 1.
     * base: where the codecs are. Throws "bad_photo" (nothing here opens it) or "too_large".
     */
    async function prepare(file, { maxBytes, webp = true, onProgress = () => { }, base = "/Content/Code/JS/photo/" }) {
        onProgress(.1);
        let picture;
        try { picture = await decoded(file, base); } catch (err) { throw new Error("bad_photo"); }
        try {
            const w = picture.naturalWidth || picture.width, h = picture.naturalHeight || picture.height;
            if (!w || !h) throw new Error("bad_photo");
            onProgress(.45);
            for (const [share, quality] of STEPS) {
                const canvas = Object.assign(root.document.createElement("canvas"), fit(w, h, share));
                const ctx = canvas.getContext("2d");
                ctx.fillStyle = "#fff";
                ctx.fillRect(0, 0, canvas.width, canvas.height);
                ctx.imageSmoothingQuality = "high";
                ctx.drawImage(picture, 0, 0, canvas.width, canvas.height);
                onProgress(.6);
                let bytes = webp ? await webpOf(canvas, quality, base).catch(() => null) : null;
                if (!bytes) {
                    const blob = await blobOf(canvas, "image/jpeg", quality);
                    if (!blob) throw new Error("bad_photo");
                    bytes = await bytesOf(blob);
                }
                onProgress(.9);
                if (bytes.length <= maxBytes) return { bytes, type: bytes[0] === 0xFF ? "image/jpeg" : "image/webp", width: canvas.width, height: canvas.height };
            }
        } finally { if (picture.close) picture.close(); }
        throw new Error("too_large");
    }

    return { prepare, isPicture, fit, plainWebp, isHeif, ACCEPT };
});

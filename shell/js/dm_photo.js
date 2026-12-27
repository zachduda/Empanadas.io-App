/*!
 * Empanadas.io Messages: a picture made ready to send on the device it is on (docs/MESSAGES.md,
 * Photos): at most 1080p, a WebP, on white where it was see-through, without where and when it was
 * taken. A GIF that moves stays one that does. The site loads this file as window.dmPhoto; the
 * desktop app's screens have the same file.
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
    // A GIF's: the most frames, the smallest its longer side gets before frames go instead, and how often it is tried.
    const FRAMES = 300;
    const LEAST = 240;
    const TRIES = 8;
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
    // with a colour profile. The first of one that moves; null for anything else.
    function plainWebp(bytes) {
        const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
        if (bytes.length < 30 || tag(bytes, 0) !== "RIFF" || tag(bytes, 8) !== "WEBP") return null;
        for (let at = 12; at + 8 <= bytes.length;) {
            if (tag(bytes, at) === "ANMF") at += 24;
            if (at + 8 > bytes.length) return null;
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

    // In a worker, so the page stays usable. Ended after, what it took is given back.
    function ask(worker, message, transfer) {
        return new Promise((resolve, reject) => {
            worker.onmessage = (e) => (e.data.failed ? reject(new Error("bad_photo")) : resolve(e.data));
            worker.onerror = (e) => { if (e.preventDefault) e.preventDefault(); reject(new Error("unavailable")); };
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
        const worker = new root.Worker(base + "heif_worker.js" + CODECS);
        try {
            const { pixels, width, height } = await ask(worker, { bytes: bytes.buffer }, [bytes.buffer]);
            return await root.createImageBitmap(new root.ImageData(new Uint8ClampedArray(pixels), width, height, { colorSpace }));
        } finally { worker.terminate(); }
    }

    const blobOf = (canvas, type, quality) => new Promise((resolve) => canvas.toBlob(resolve, type, quality));
    const bytesOf = async (blob) => new Uint8Array(await blob.arrayBuffer());

    // Canvases to WebPs: by the browser, or where that gives a PNG instead (Safari) in a worker, until close().
    function encoder(base) {
        let worker = null;
        return {
            async webp(canvas, quality) {
                if (!worker) {
                    const blob = await blobOf(canvas, "image/webp", quality);
                    if (blob && blob.type === "image/webp") return plainWebp(await bytesOf(blob));
                    worker = new root.Worker(base + "webp_worker.js" + CODECS, { type: "module" });
                }
                const { width, height } = canvas;
                const pixels = canvas.getContext("2d").getImageData(0, 0, width, height).data.buffer;
                return plainWebp(new Uint8Array((await ask(worker, { pixels, width, height, quality }, [pixels])).bytes));
            },
            close() { if (worker) worker.terminate(); }
        };
    }

    // A GIF's frames as they are in the file, or null for anything else. plays: 0 for ever.
    function gifOf(bytes) {
        if (bytes.length < 13 || tag(bytes, 0) !== "GIF8") return null;
        const short = (at) => bytes[at] | (bytes[at + 1] << 8);
        const colours = (flags, at) => (flags & 0x80 ? bytes.subarray(at, at + 3 * (2 << (flags & 7))) : null);
        const shared = colours(bytes[10], 13);
        const gif = { width: short(6), height: short(8), plays: 1, frames: [] };
        let at = 13 + (shared ? shared.length : 0), about = {};
        const blocks = () => {
            const found = [];
            for (let length; (length = bytes[at++]); at += length) found.push(bytes.subarray(at, at + length));
            return found;
        };
        while (at < bytes.length) {
            const kind = bytes[at++];
            if (kind === 0x21) {
                const label = bytes[at++], said = blocks();
                if (label === 0xF9 && said.length && said[0].length >= 4) {
                    const [flags, low, high, clear] = said[0];
                    about = { dispose: (flags >> 2) & 7, delay: (low | (high << 8)) * 10, clear: flags & 1 ? clear : -1 };
                } else if (label === 0xFF && said.length > 1 && said[1].length >= 3 && ["NETS", "ANIM"].includes(tag(said[0], 0)) && said[1][0] === 1) {
                    const again = said[1][1] | (said[1][2] << 8);
                    gif.plays = again ? Math.min(0xFFFF, again + 1) : 0;
                }
            } else if (kind === 0x2C && at + 10 < bytes.length) {
                const flags = bytes[at + 8], own = colours(flags, at + 9);
                const frame = { dispose: 0, delay: 0, clear: -1, ...about, x: short(at), y: short(at + 2), width: short(at + 4), height: short(at + 6),
                    interlaced: (flags & 0x40) !== 0, colours: own || shared };
                at += 9 + (own ? own.length : 0);
                frame.bits = bytes[at++];
                frame.data = blocks();
                about = {};
                if (frame.colours && frame.bits > 0 && frame.bits < 9) gif.frames.push(frame);
            } else break;
        }
        return gif.width && gif.height && gif.frames.length ? gif : null;
    }

    // LZW: a frame's colours by number, as many as are there.
    function unpacked({ data, bits, width, height }) {
        const out = new Uint8Array(width * height), prefix = new Uint16Array(4096), last = new Uint8Array(4096), stack = new Uint8Array(4097);
        const clear = 1 << bits;
        for (let i = 0; i < clear; i++) last[i] = i;
        let size = bits + 1, next = clear + 2, old = -1, first = 0, held = 0, has = 0, n = 0;
        for (const block of data) {
            for (const byte of block) {
                held |= byte << has;
                has += 8;
                while (has >= size) {
                    const code = held & ((1 << size) - 1);
                    held >>>= size;
                    has -= size;
                    if (code === clear) { size = bits + 1; next = clear + 2; old = -1; continue; }
                    if (code === clear + 1 || code > next || (old < 0 && code > clear) || n === out.length) return out.subarray(0, n);
                    let at = code, top = 0;
                    if (code === next) { stack[top++] = first; at = old; }
                    for (; at >= clear; at = prefix[at]) stack[top++] = last[at];
                    stack[top++] = first = at;
                    while (top && n < out.length) out[n++] = stack[--top];
                    if (old >= 0 && next < 4096) {
                        prefix[next] = old;
                        last[next++] = first;
                        if (next === 1 << size && size < 12) size++;
                    }
                    old = code;
                }
            }
        }
        return out.subarray(0, n);
    }

    // Each frame as it is seen, over those before it: how long for, and always the same pixels.
    function* shown(gif) {
        const { width } = gif, pixels = new Uint32Array(width * gif.height);
        const seen = new Uint8ClampedArray(pixels.buffer);
        for (const frame of gif.frames) {
            const right = Math.min(width, frame.x + frame.width), below = Math.min(gif.height, frame.y + frame.height);
            const before = frame.dispose === 3 ? pixels.slice() : null;
            const colour = new Uint32Array(256).fill(0xFF000000);
            for (let i = 0; i * 3 + 2 < frame.colours.length; i++) colour[i] = (0xFF000000 | (frame.colours[i * 3 + 2] << 16) | (frame.colours[i * 3 + 1] << 8) | frame.colours[i * 3]) >>> 0;
            const numbers = unpacked(frame);
            let row = 0;
            for (const [start, step] of frame.interlaced ? [[0, 8], [4, 8], [2, 4], [1, 2]] : [[0, 1]]) {
                for (let y = frame.y + start; y < frame.y + frame.height; y += step, row += frame.width) {
                    if (y >= below) continue;
                    for (let x = frame.x, i = row; x < right && i < numbers.length; x++, i++) if (numbers[i] !== frame.clear) pixels[y * width + x] = colour[numbers[i]];
                }
            }
            // As browsers do, one with next to no time gets a tenth of a second.
            yield { pixels: seen, delay: frame.delay > 10 ? frame.delay : 100 };
            if (before) pixels.set(before);
            else if (frame.dispose === 2) for (let y = frame.y; y < below; y++) if (right > frame.x) pixels.fill(0, y * width + frame.x, y * width + right);
        }
    }

    // Where two pictures of one size differ, from an even corner as a WebP's frames are; null for nowhere.
    function changed(a, b, width, height) {
        const was = new Uint32Array(a.buffer), is = new Uint32Array(b.buffer);
        let from = 0, to = was.length - 1, left = width, right = -1;
        while (from <= to && was[from] === is[from]) from++;
        if (from > to) return null;
        while (was[to] === is[to]) to--;
        const top = Math.floor(from / width) & ~1, bottom = Math.floor(to / width);
        for (let y = top; y <= bottom; y++) {
            const row = y * width;
            for (let x = 0; x < left; x++) if (was[row + x] !== is[row + x]) left = x;
            for (let x = width - 1; x > right; x--) if (was[row + x] !== is[row + x]) right = x;
        }
        left &= ~1;
        return { x: left, y: top, width: right - left + 1, height: bottom - top + 1 };
    }

    // One WebP of frames { x, y, width, height, delay, webp }, each a plainWebp() put over the last.
    function joined({ width, height }, plays, frames) {
        const out = new Uint8Array(frames.reduce((sum, f) => sum + 12 + f.webp.length, 44));
        const view = new DataView(out.buffer);
        const name = (at, words, length) => { for (let i = 0; i < 4; i++) out[at + i] = words.charCodeAt(i); view.setUint32(at + 4, length, true); };
        const three = (at, value) => { view.setUint16(at, value & 0xFFFF, true); out[at + 2] = value >> 16; };
        name(0, "RIFF", out.length - 8);
        name(8, "WEBP", 0);
        name(12, "VP8X", 10);
        out[20] = 2;
        three(24, width - 1);
        three(27, height - 1);
        name(30, "ANIM", 6);
        out.fill(0xFF, 38, 42);
        view.setUint16(42, plays, true);
        let at = 44;
        for (const f of frames) {
            name(at, "ANMF", f.webp.length + 4);
            three(at + 8, f.x / 2);
            three(at + 11, f.y / 2);
            three(at + 14, f.width - 1);
            three(at + 17, f.height - 1);
            three(at + 20, Math.min(f.delay, 0xFFFFFF));
            out[at + 23] = 2;
            out.set(f.webp.subarray(12), at + 24);
            at += 12 + f.webp.length;
        }
        return out;
    }

    function canvasOf(width, height) {
        const canvas = Object.assign(root.document.createElement("canvas"), { width, height });
        return { canvas, ctx: canvas.getContext("2d", { willReadFrequently: true }) };
    }

    // A GIF's frames at one size and quality, or how many times too large they would be, told as soon as it shows.
    async function filmed(gif, { width, height }, { quality, every, maxBytes, codec, signal, step }) {
        const whole = canvasOf(gif.width, gif.height), small = canvasOf(width, height), part = canvasOf(1, 1);
        const total = Math.ceil(gif.frames.length / every), frames = [];
        small.ctx.fillStyle = "#fff";
        small.ctx.imageSmoothingQuality = "high";
        let i = -1, length = 44, first = 0, before = null;
        for (const { pixels, delay } of shown(gif)) {
            i++;
            if (i % every) { frames[frames.length - 1].delay += delay; continue; }
            whole.ctx.putImageData(new root.ImageData(pixels, gif.width, gif.height), 0, 0);
            small.ctx.fillRect(0, 0, width, height);
            small.ctx.drawImage(whole.canvas, 0, 0, width, height);
            const now = small.ctx.getImageData(0, 0, width, height);
            const area = before ? changed(before, now.data, width, height) : { x: 0, y: 0, width, height };
            before = now.data;
            if (!area) { frames[frames.length - 1].delay += delay; continue; }
            Object.assign(part.canvas, { width: area.width, height: area.height });
            part.ctx.putImageData(now, -area.x, -area.y);
            const webp = await codec.webp(part.canvas, quality);
            if (signal && signal.aborted) throw new Error("called_off");
            if (!webp) throw new Error("bad_photo");
            frames.push({ ...area, delay, webp });
            length += 12 + webp.length;
            first = first || length;
            const n = i / every + 1, likely = n > 1 ? first + (length - first) / (n - 1) * (total - 1) : length;
            if (length > maxBytes || (n >= 8 && likely > maxBytes * 1.5)) return { over: Math.max(length, likely) / maxBytes };
            step(n / total);
        }
        return { frames };
    }

    // A GIF as a WebP that moves too, or null for one that doesn't. What doesn't fit is tried at a
    // lower quality, then smaller, then with fewer frames.
    async function animated(gif, { maxBytes, onProgress, base, signal }) {
        const full = fit(gif.width, gif.height, 1), longest = Math.max(full.width, full.height), codec = encoder(base);
        let scale = 1, quality = STEPS[0][1], every = Math.ceil(gif.frames.length / FRAMES), done = .1;
        try {
            for (let tries = 0; tries < TRIES; tries++) {
                const size = { width: Math.max(1, Math.round(full.width * scale)), height: Math.max(1, Math.round(full.height * scale)) };
                const from = done;
                const made = await filmed(gif, size, { quality, every, maxBytes, codec, signal, step: (share) => onProgress(done = from + (.95 - from) * share) });
                if (made.frames) return made.frames.length > 1 ? { bytes: joined(size, gif.plays, made.frames), type: "image/webp", ...size } : null;
                let over = made.over;
                if (quality > STEPS[1][1]) { quality = STEPS[1][1]; over *= .8; }
                if (over <= 1) continue;
                let smaller = scale * Math.min(.95, .95 / Math.sqrt(over));
                for (; smaller * longest < Math.min(LEAST, longest * .95) && every < gif.frames.length / 2; over /= 2) {
                    every *= 2;
                    smaller = scale * Math.min(1, .95 / Math.sqrt(over / 2));
                }
                scale = smaller;
            }
        } finally { codec.close(); }
        throw new Error("too_large");
    }

    /*
     * maxBytes: the most it may be. webp: false for a site that only takes JPEG. onProgress: 0 to 1.
     * base: where the codecs are. signal: an AbortSignal, for one no longer wanted. Throws "bad_photo"
     * (nothing here opens it), "too_large" or "called_off".
     */
    async function prepare(file, { maxBytes, webp = true, onProgress = () => { }, base = "/Content/Code/JS/photo/", signal = null }) {
        onProgress(.1);
        if (webp && tag(new Uint8Array(await file.slice(0, 4).arrayBuffer()), 0) === "GIF8") {
            const gif = gifOf(new Uint8Array(await file.arrayBuffer()));
            const made = gif && gif.frames.length > 1 ? await animated(gif, { maxBytes, onProgress, base, signal }).catch((err) => {
                if (["too_large", "called_off"].includes(err.message)) throw err;
            }) : null;
            if (made) return made;
        }
        let picture;
        try { picture = await decoded(file, base); } catch (err) { throw new Error("bad_photo"); }
        const codec = encoder(base);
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
                let bytes = webp ? await codec.webp(canvas, quality).catch(() => null) : null;
                if (!bytes) {
                    const blob = await blobOf(canvas, "image/jpeg", quality);
                    if (!blob) throw new Error("bad_photo");
                    bytes = await bytesOf(blob);
                }
                onProgress(.9);
                if (bytes.length <= maxBytes) return { bytes, type: bytes[0] === 0xFF ? "image/jpeg" : "image/webp", width: canvas.width, height: canvas.height };
            }
        } finally {
            codec.close();
            if (picture.close) picture.close();
        }
        throw new Error("too_large");
    }

    return { prepare, isPicture, fit, plainWebp, isHeif, gifOf, shown, changed, joined, ACCEPT };
});

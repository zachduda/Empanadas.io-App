/*
 * End-to-end encryption for direct messages (docs/MESSAGES.md). The website loads it as
 * window.dmE2EE; the desktop app requires the same file in its main process. The iOS app does the
 * same with CryptoKit (ios/Empanadas/Core/MessageCrypto.swift).
 *
 * Every device has its own P-256 ECDH key pair; the server keeps only the public halves. A
 * message is sealed with a fresh AES-256-GCM key, and that key is sealed for each device of both
 * players.
 *
 *   {"v":3, "epk": <one-time key>, "spk": <sending device's key>, "c": <iv|ciphertext|tag>,
 *    "k": {<device id>: <iv|sealed key|tag>}, "m": <commitment>}
 *
 * All base64url without padding. A device id is the first 16 bytes of SHA-256 over the raw public
 * key, in hex. c seals franking key (32 bytes) | length of the words (2 bytes, big-endian) | the
 * words (UTF-8) | zeros, to a multiple of PAD bytes, so its size says little about the words. m is
 * HMAC-SHA256 under the franking key over COMMIT\n<sender>\n<recipient>\n<nonce>\n<words>: a
 * reader checks it before showing anything, and a reader reporting the message hands the site the
 * words and the franking key, so the site can check that the sender sent exactly those words.
 * c is sealed with additional data CONTEXT_V3\n<sender>\n<recipient>\n<nonce>\n | m (the
 * players' uuids as 32 lowercase hex digits, the message's nonce), so an envelope moved to
 * another conversation, direction or message doesn't open. Each sealed key comes from HKDF-SHA256
 * over ECDH(one-time, device) | ECDH(sending device, device), salt epk | spk | the device's key,
 * info KEY_INFO_V3, with SHA-256(c) as additional data: only the sending device (or the device it
 * is for) could have made it, and only for that c.
 *
 * The franking key (with a photo, the seed below) is made of 16 random bytes | when it was sent, by
 * the sending device's clock (4 bytes, seconds) | reference() of the newest message that device had
 * from its own player | of the newest from the other (4 bytes each, zeros for none) | mark (4 bytes
 * of SHA-256 over STAMP | the rest). A reader checks both against what the site says (stampOf()).
 * One without the mark, from an older client, is random and says neither.
 *
 * A reseal (r: 1) is an earlier plain-text message sealed once the conversation is encrypted, by
 * a device of its sender: CONTEXT_RESEAL and COMMIT_RESEAL in place of CONTEXT_V3 and COMMIT, so
 * one can never open as a message sealed when it was sent.
 *
 * A photo: p, sealed under the message's key like c, with additional data CONTEXT_PHOTO\n<sender>\n
 * <recipient>\n<nonce>\n | m, holds seed (32 bytes) | length (2 bytes) | info (JSON) | zeros, to a
 * multiple of PAD. The franking key in c is then HMAC-SHA256 under the seed over COMMIT_PHOTO\n
 * <sender>\n<recipient>\n<nonce>\n<info>, so m commits to the photo too. info: {key, sha256, bytes,
 * width, height}, written only as photoInfo() does. The site keeps the photo itself: a WebP, moving
 * or not (webpSize()), or a JPEG | zeros, to a multiple of PHOTO_PAD, sealed under key with additional data
 * PHOTO; sha256 is over that, bytes is the picture's length. The words start with a camera
 * (photoWords()): what clients from before photos show.
 *
 * In a group the recipient is groupContext(), and k is sealed for each device of everyone in it.
 *
 * Still opened: v2 (no m, no padding; c bound to CONTEXT\n<sender>\n<recipient>\n<nonce>, info
 * KEY_INFO_V2) and v1 (no spk; the sealed key from ECDH(one-time, device) alone, salt epk | device
 * key, info KEY_INFO, nothing bound), from clients before them, if sent before OLD_UNTIL.
 *
 * History on a new device: g, beside k, holds grants, {<device id>: {e, s, k}}: the message key
 * sealed again, after the envelope was made, by a device (or the recovery key) of the same player
 * that could open it, for one more of theirs. As k's, with a one-time key e and the granting key s:
 * HKDF-SHA256 over ECDH(e, device) | ECDH(s, device), salt e | s | the device's key, info
 * GRANT_INFO, SHA-256(c) as additional data. A recovery key is a P-256 key pair sealed for like a
 * device; its private half is sealed under a PIN (PBKDF2-SHA256, then HKDF into an auth key the
 * site checks and a wrap key it never sees) and kept by the site. A pairing code is ten
 * characters a new device shows; the device that sends it its history checks the new device's key
 * against it (pairTag()).
 */
(function (root, factory) {
    "use strict";
    if (typeof module === "object" && module.exports) {
        module.exports = factory(globalThis.crypto);
    } else {
        root.dmE2EE = factory(root.crypto);
    }
})(typeof self !== "undefined" ? self : this, function (crypto) {
    "use strict";

    const KEY_INFO = "empanadas-dm/v1/key";
    const KEY_INFO_V2 = "empanadas-dm/v2/key";
    const KEY_INFO_V3 = "empanadas-dm/v3/key";
    const CONTEXT = "empanadas-dm/v2";
    const CONTEXT_V3 = "empanadas-dm/v3";
    const COMMIT = "empanadas-dm/v3/commit";
    const CONTEXT_RESEAL = "empanadas-dm/v3/reseal";
    const COMMIT_RESEAL = "empanadas-dm/v3/reseal/commit";
    const CONTEXT_PHOTO = "empanadas-dm/v3/photo";
    const COMMIT_PHOTO = "empanadas-dm/v3/photo/commit";
    const PHOTO = "empanadas-dm/photo";
    const STAMP = "empanadas-dm/v3/stamp";
    const REFERENCE = "empanadas-dm/v3/reference";
    const VERIFY = "empanadas-dm/verify";
    // December 19, 2026, when the site stopped taking v1 and v2, was over everywhere (Unix seconds).
    const OLD_UNTIL = 1797768000;
    const GRANT_INFO = "empanadas-dm/grant";
    // Derived beside a grant's wrap key: MACs the envelope's sealer into the grant's iv (grantIv()).
    const GRANT_BIND = "empanadas-dm/grant/sealer";
    const RECOVERY_AUTH = "empanadas-dm/recovery/auth";
    const RECOVERY_WRAP = "empanadas-dm/recovery/wrap";
    const RECOVERY_KEY = "empanadas-dm/recovery/key";
    // A passkey's PRF is evaluated at SHA-256(PRF_SALT); its output, through HKDF (salt: the recovery key's device id), seals the recovery key again.
    const PRF_SALT = "empanadas-dm/recovery/prf";
    const PASSKEY_AUTH = "empanadas-dm/recovery/passkey/auth";
    const PASSKEY_WRAP = "empanadas-dm/recovery/passkey/wrap";
    // The desktop app's browser handoff: the page seals the passkey's answer to the app's one-time key.
    const HANDOFF = "empanadas-dm/passkey-handoff";
    const PAIR = "empanadas-dm/pair";
    const PAIR_SLOW = "empanadas-dm/pair/2";
    // March 1, 2027 (Unix seconds): askers use pairSlowTag() from then on, once clients that only match the quick one are gone.
    const PAIR_SLOW_FROM = 1803859200;
    const PAIR_ITERATIONS = 600000;
    // PBKDF2-SHA256 iterations for a recovery PIN (DM_RECOVERY_ITERATIONS_MIN..MAX).
    const RECOVERY_ITERATIONS = 600000;
    const RECOVERY_ITERATIONS_MIN = 100000;
    const RECOVERY_ITERATIONS_MAX = 10000000;
    // Digits only. A new Backup PIN needs PIN_SUGGESTED; older ones of PIN_MIN still open.
    const PIN_MIN = 4;
    const PIN_MAX = 32;
    const PIN_SUGGESTED = 6;
    // Crockford's base32: no I, L, O or U, so a code reads back as typed.
    const PAIR_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    const PAIR_LENGTH = 10;
    // A device's code (80 bits): too long to find another key that shows the same.
    const DEVICE_CODE_LENGTH = 16;
    // What v3 pads to (DM_PAD on the site).
    const PAD = 256;
    // The longest message as the site counts it (DM_MAX_LENGTH, Unicode code points).
    const MAX_CHARS = 1000;
    const GROUP = "empanadas-dm/group";
    // DM_PHOTO_PAD, and the longest photo that is still under DM_PHOTO_MAX_BYTES once sealed.
    const PHOTO_PAD = 16384;
    const PHOTO_MAX = 115 * PHOTO_PAD;
    // Pixels a side: a bigger one is refused, as decoding it could hang the reader.
    const PHOTO_SIDE = 4096;
    // The most frames in one that moves.
    const PHOTO_FRAMES = 300;
    const PHOTO_MARK = "\u{1F4F7}";
    const ECDH = { name: "ECDH", namedCurve: "P-256" };
    const enc = new TextEncoder();
    const dec = new TextDecoder();
    // v3's words are exactly what was committed to.
    const exact = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

    function supported() {
        return !!(crypto && crypto.subtle && crypto.getRandomValues);
    }

    function toB64u(bytes) {
        let binary = "";
        for (let i = 0; i < bytes.length; i += 0x8000) {
            binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
        }
        return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    }

    function fromB64u(text) {
        if (typeof text !== "string" || !/^[A-Za-z0-9_-]+$/.test(text)) throw new Error("bad_payload");
        let padded = text.replace(/-/g, "+").replace(/_/g, "/");
        while (padded.length % 4 !== 0) padded += "=";
        const binary = atob(padded);
        const bytes = new Uint8Array(binary.length);
        for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
        return bytes;
    }

    function concat(...parts) {
        const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
        let at = 0;
        for (const p of parts) { out.set(p, at); at += p.length; }
        return out;
    }

    function random(n) {
        return crypto.getRandomValues(new Uint8Array(n));
    }

    function toHex(bytes) {
        return Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
    }

    /*
     * As the site keeps plain text (dmBody()): Unix line ends, a tab as a space, no control
     * characters but the line break, none that reorder surrounding text, none of the invisible
     * breaks inside words (zero-width space, word joiner, Mongolian vowel separator), no trailing
     * spaces, at most one blank line in a row, nothing around it. The site can't tidy what it can't
     * read, so the sender does before sealing and every reader after opening.
     */
    function tidy(text) {
        return String(text === undefined || text === null ? "" : text)
            .replace(/\r\n?/g, "\n").replace(/\t/g, " ").replace(/[\u2028\u2029]/g, "\n")
            .replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069\uFEFF\u200B\u2060\u180E]/g, "")
            .replace(/(\p{M}{4})\p{M}+/gu, "$1")
            .replace(/[ \u00A0]+\n/g, "\n").replace(/\n{3,}/g, "\n\n").trim();
    }

    // dmVisible(): not only spaces, marks, format characters or letters that draw nothing, which
    // make an empty bubble.
    function visible(text) {
        return /[^\p{Z}\p{Cc}\p{Cf}\p{M}\u3164\u115F\u1160\uFFA0\u2800]/u.test(String(text || ""));
    }

    // Code points, not UTF-16 units.
    function length(text) {
        return Array.from(String(text)).length;
    }

    // Tidied, and no longer than the site would have taken.
    function shown(text) {
        const out = tidy(text);
        if (!out) return "\u2026";
        const chars = Array.from(out);
        return chars.length > MAX_CHARS ? chars.slice(0, MAX_CHARS - 1).join("").trimEnd() + "\u2026" : out;
    }

    function player(id) {
        return String(id || "").toLowerCase().replace(/-/g, "");
    }

    function named(ctx) {
        if (!ctx || !/^[0-9a-f]{32}$/.test(player(ctx.sender)) || !/^[0-9a-f]{32}$/.test(player(ctx.recipient))) throw new Error("bad_context");
        return player(ctx.sender) + "\n" + player(ctx.recipient) + "\n" + String(ctx.nonce || "");
    }

    // What c is bound to: who sent it to whom, under which nonce (and in v3, m).
    function context(ctx) {
        return enc.encode(CONTEXT + "\n" + named(ctx));
    }

    function contextV3(ctx, m, reseal) {
        return concat(enc.encode((reseal ? CONTEXT_RESEAL : CONTEXT_V3) + "\n" + named(ctx) + "\n"), m);
    }

    // What m is over, for words already UTF-8.
    function committed(ctx, words, reseal) {
        return concat(enc.encode((reseal ? COMMIT_RESEAL : COMMIT) + "\n" + named(ctx) + "\n"), words);
    }

    // What a photo's p is bound to, and what its franking key is made over.
    function contextPhoto(ctx, m) {
        return concat(enc.encode(CONTEXT_PHOTO + "\n" + named(ctx) + "\n"), m);
    }

    function committedPhoto(ctx, info) {
        return concat(enc.encode(COMMIT_PHOTO + "\n" + named(ctx) + "\n"), info);
    }

    async function hmacKey(raw) {
        return crypto.subtle.importKey("raw", raw, { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
    }

    // franking key | length | words | zeros, to a multiple of PAD.
    function padded(franking, words) {
        if (words.length > 0xFFFF) throw new Error("too_long");
        const size = Math.ceil((34 + words.length) / PAD) * PAD;
        const out = new Uint8Array(size);
        out.set(franking, 0);
        out[32] = words.length >> 8;
        out[33] = words.length & 0xFF;
        out.set(words, 34);
        return out;
    }

    // Throws unless v3 c opens.
    function unpadded(plain) {
        if (plain.length < PAD || plain.length % PAD !== 0) throw new Error("bad_payload");
        const n = (plain[32] << 8) | plain[33];
        if (34 + n > plain.length) throw new Error("bad_payload");
        for (let i = 34 + n; i < plain.length; i++) if (plain[i] !== 0) throw new Error("bad_payload");
        return { franking: plain.slice(0, 32), words: plain.slice(34, 34 + n) };
    }

    async function deviceId(publicKey) {
        const raw = typeof publicKey === "string" ? fromB64u(publicKey) : publicKey;
        const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", raw));
        return toHex(hash.subarray(0, 16));
    }

    // extractable: the desktop app keeps its key in a file; a browser keeps the CryptoKey itself.
    async function newDeviceKey(extractable) {
        const pair = await crypto.subtle.generateKey(ECDH, !!extractable, ["deriveBits"]);
        const publicKey = toB64u(new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey)));
        return { privateKey: pair.privateKey, publicKey, device: await deviceId(publicKey) };
    }

    async function exportPrivate(privateKey) {
        return crypto.subtle.exportKey("jwk", privateKey);
    }

    async function importPrivate(jwk) {
        return crypto.subtle.importKey("jwk", jwk, ECDH, true, ["deriveBits"]);
    }

    async function ecdh(privateKey, otherRaw) {
        const other = await crypto.subtle.importKey("raw", otherRaw, ECDH, false, []);
        return new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: other }, privateKey, 256));
    }

    async function hkdfKey(ikm, salt, info) {
        const base = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
        const bits = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(info) }, base, 256);
        return crypto.subtle.importKey("raw", bits, "AES-GCM", false, ["encrypt", "decrypt"]);
    }

    async function wrapKey(privateKey, otherRaw, salt) {
        return hkdfKey(await ecdh(privateKey, otherRaw), salt, KEY_INFO);
    }

    // v2: ECDH(a, x) | ECDH(b, y). Sealing: (one-time, device) and (sending device, device);
    // opening: (device, one-time) and (device, sending device).
    async function wrapKeyV2(a, xRaw, b, yRaw, salt, info) {
        return hkdfKey(concat(await ecdh(a, xRaw), await ecdh(b, yRaw)), salt, info || KEY_INFO_V2);
    }

    // As wrapKeyV2(), with the key grantIv() needs.
    async function grantKeys(a, xRaw, b, yRaw, salt) {
        const ikm = concat(await ecdh(a, xRaw), await ecdh(b, yRaw));
        const base = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
        const bind = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(GRANT_BIND) }, base, 256);
        return { wrap: await hkdfKey(ikm, salt, GRANT_INFO), bind: await hmacKey(new Uint8Array(bind)) };
    }

    /*
     * A grant's iv names who sealed the envelope: 4 bytes that say so, then 8 of a MAC over spk. The
     * site can change neither without the grant failing to open, and older clients read it as any iv.
     * The wrap key is used once, so the iv needn't be random.
     */
    async function grantIv(bind, data) {
        const mac = async (label, bytes) => new Uint8Array(await crypto.subtle.sign("HMAC", bind, concat(enc.encode(label), bytes)));
        const mark = await mac("bound", new Uint8Array(0));
        const spk = await mac("sealer\n", data.v >= 2 ? fromB64u(data.spk) : new Uint8Array(0));
        return concat(mark.subarray(0, 4), spk.subarray(0, 8));
    }

    function gcmParams(iv, aad) {
        return aad ? { name: "AES-GCM", iv, additionalData: aad } : { name: "AES-GCM", iv };
    }

    async function gcmSeal(key, plain, aad, useIv) {
        const iv = useIv || random(12);
        return concat(iv, new Uint8Array(await crypto.subtle.encrypt(gcmParams(iv, aad), key, plain)));
    }

    async function gcmOpen(key, sealed, aad) {
        return new Uint8Array(await crypto.subtle.decrypt(gcmParams(sealed.subarray(0, 12), aad), key, sealed.subarray(12)));
    }

    async function sha256(bytes) {
        return new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
    }

    // A group's messages have this as their recipient (ctx), so one never opens as a message between two
    // players: 32 hex digits, as a player's id.
    async function groupContext(id) {
        return toHex((await sha256(enc.encode(GROUP + "\n" + player(id)))).subarray(0, 16));
    }

    const uint32 = (bytes, at) => new DataView(bytes.buffer, bytes.byteOffset).getUint32(at);

    // A message as a later one names it (ctx: as opening()'s): a number.
    async function reference(ctx) {
        return uint32(await sha256(enc.encode(REFERENCE + "\n" + named(ctx))), 0);
    }

    async function stampMark(bytes) {
        return (await sha256(concat(enc.encode(STAMP + "\n"), bytes.subarray(0, 28)))).subarray(0, 4);
    }

    // The 32 bytes that say it: {time: Unix seconds, own, other: reference()s, 0 for none}.
    async function stamped(stamp) {
        const out = random(32);
        const view = new DataView(out.buffer);
        [stamp.time, stamp.own, stamp.other].forEach((n, i) => view.setUint32(16 + 4 * i, Math.min(0xFFFFFFFF, Math.max(0, Math.floor(n) || 0))));
        out.set(await stampMark(out), 28);
        return out;
    }

    // Back from stamped()'s bytes, or null for ones that say nothing.
    async function stampOf(bytes) {
        const mark = await stampMark(bytes);
        return mark.every((b, i) => b === bytes[28 + i]) ? { time: uint32(bytes, 16), own: uint32(bytes, 20), other: uint32(bytes, 24) } : null;
    }

    /*
     * Seal text for every device in `keys` ([{device, key}], both players'); a key whose id doesn't
     * match is left out. With `from` ({from: this device's key, sender, recipient, nonce, photo:
     * sealPhoto()'s info, for a message with one, stamp: when it was sent and after what
     * (stamped())}) makes a v3 envelope, as every client from v3 on does; without, v1 (tests only).
     */
    async function seal(text, keys, from) {
        return (await sealing(text, keys, from)).cipher;
    }

    /*
     * An earlier plain-text message of this player's, sealed now (r: 1). @return {Promise<{cipher:
     * string, key: string}>} key: the message key, which the site, still holding the words, uses to
     * check c opens to them.
     */
    async function reseal(text, keys, from) {
        if (!from) throw new Error("bad_context");
        return sealing(text, keys, Object.assign({}, from, { reseal: true }), true);
    }

    async function sealing(text, keys, from, withKey) {
        const devices = [];
        const seen = new Set();
        for (const k of keys || []) {
            if (!k || typeof k.key !== "string") continue;
            let raw;
            try { raw = fromB64u(k.key); } catch (err) { continue; }
            if (raw.length !== 65 || raw[0] !== 4) continue;
            const id = await deviceId(raw);
            if (id !== k.device || seen.has(id)) continue;
            seen.add(id);
            devices.push({ id, raw });
        }
        if (!devices.length) throw new Error("no_keys");
        const words = from ? tidy(text) : String(text);
        if (from && !visible(words)) throw new Error("empty");
        const spk = from ? fromB64u(from.from.publicKey) : null;
        let plain = enc.encode(words), aad = null, m = null, photo = null;
        const reseal = !!(from && from.reseal);
        if (from) {
            const seed = from.stamp && !reseal ? await stamped(from.stamp) : random(32);
            const info = from.photo ? enc.encode(from.photo) : null;
            const franking = info ? new Uint8Array(await crypto.subtle.sign("HMAC", await hmacKey(seed), committedPhoto(from, info))) : seed.slice();
            if (info) photo = padded(seed, info);
            seed.fill(0);
            m = new Uint8Array(await crypto.subtle.sign("HMAC", await hmacKey(franking), committed(from, plain, reseal)));
            aad = contextV3(from, m, reseal);
            plain = padded(franking, plain);
            franking.fill(0);
        }
        const messageKeyBytes = random(32);
        const messageKey = await crypto.subtle.importKey("raw", messageKeyBytes, "AES-GCM", false, ["encrypt"]);
        const c = await gcmSeal(messageKey, plain, aad);
        const p = photo ? await gcmSeal(messageKey, photo, contextPhoto(from, m)) : null;
        const once = await crypto.subtle.generateKey(ECDH, false, ["deriveBits"]);
        const epk = new Uint8Array(await crypto.subtle.exportKey("raw", once.publicKey));
        const bound = from ? await sha256(c) : null;
        const k = {};
        for (const d of devices) {
            const wrap = from
                ? await wrapKeyV2(once.privateKey, d.raw, from.from.privateKey, d.raw, concat(epk, spk, d.raw), KEY_INFO_V3)
                : await wrapKey(once.privateKey, d.raw, concat(epk, d.raw));
            k[d.id] = toB64u(await gcmSeal(wrap, messageKeyBytes, bound));
        }
        const keyOut = withKey ? toB64u(messageKeyBytes) : null;
        messageKeyBytes.fill(0);
        const out = from ? { v: 3, epk: toB64u(epk), spk: toB64u(spk), c: toB64u(c), k, m: toB64u(m) } : { v: 1, epk: toB64u(epk), c: toB64u(c), k };
        if (reseal) out.r = 1;
        if (p) out.p = toB64u(p);
        return { cipher: JSON.stringify(out), key: keyOut };
    }

    // A photo's message says so in words, for whatever can't show the photo itself.
    function photoWords(caption) {
        return PHOTO_MARK + " " + (tidy(caption) || "Photo");
    }

    function photoCaption(words) {
        const said = tidy(words);
        const caption = said.startsWith(PHOTO_MARK) ? said.slice(PHOTO_MARK.length).trim() : said;
        return caption === "Photo" ? "" : caption;
    }

    // A JPEG's {width, height} by its first frame header, or null.
    function jpegSize(bytes) {
        if (!bytes || bytes.length < 4 || bytes[0] !== 0xFF || bytes[1] !== 0xD8 || bytes[2] !== 0xFF) return null;
        let at = 2;
        while (at + 9 < bytes.length && bytes[at] === 0xFF) {
            const marker = bytes[at + 1];
            if (marker === 0xFF) { at++; continue; }
            if (marker >= 0xC0 && marker <= 0xCF && marker !== 0xC4 && marker !== 0xC8 && marker !== 0xCC) {
                return { width: (bytes[at + 7] << 8) | bytes[at + 8], height: (bytes[at + 5] << 8) | bytes[at + 6] };
            }
            const length = (bytes[at + 2] << 8) | bytes[at + 3];
            if (marker < 0xC0 || (marker >= 0xD0 && marker <= 0xDA) || length < 2) return null;
            at += 2 + length;
        }
        return null;
    }

    // A WebP's {width, height}, or null. Only one lossy frame, or one that moves (photoMoves()): a
    // first that is the whole picture and others put over it. Nothing else in the file: no
    // transparency, lossless or details of where it was taken (dmPhotoType() on the site).
    function webpSize(bytes) {
        if (!bytes || bytes.length < 30) return null;
        const tag = (at) => String.fromCharCode(bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]);
        const three = (at) => bytes[at] | (bytes[at + 1] << 8) | (bytes[at + 2] << 16);
        const long = (at) => (three(at) | (bytes[at + 3] << 24)) >>> 0;
        const frame = (at, end) => {
            if (end - at < 18 || tag(at) !== "VP8 " || long(at + 4) + (long(at + 4) & 1) !== end - at - 8) return null;
            if ((bytes[at + 8] & 1) !== 0 || bytes[at + 11] !== 0x9D || bytes[at + 12] !== 0x01 || bytes[at + 13] !== 0x2A) return null;
            return { width: (bytes[at + 14] | (bytes[at + 15] << 8)) & 0x3FFF, height: (bytes[at + 16] | (bytes[at + 17] << 8)) & 0x3FFF };
        };
        if (tag(0) !== "RIFF" || tag(8) !== "WEBP" || long(4) !== bytes.length - 8) return null;
        if (!photoMoves(bytes)) return frame(12, bytes.length);
        if (bytes.length < 86 || tag(12) !== "VP8X" || long(16) !== 10 || long(20) !== 2 || tag(30) !== "ANIM" || long(34) !== 6) return null;
        const width = three(24) + 1, height = three(27) + 1;
        for (let at = 44, frames = 0; at < bytes.length;) {
            if (++frames > PHOTO_FRAMES || bytes.length - at < 42 || tag(at) !== "ANMF" || bytes[at + 23] !== 2) return null;
            const end = at + 8 + long(at + 4), x = three(at + 8) * 2, y = three(at + 11) * 2;
            const size = end <= bytes.length ? frame(at + 24, end) : null;
            if (!size || size.width !== three(at + 14) + 1 || size.height !== three(at + 17) + 1 || x + size.width > width || y + size.height > height) return null;
            if (at === 44 && (size.width !== width || size.height !== height)) return null;
            at = end;
        }
        return { width, height };
    }

    function photoMoves(bytes) {
        return bytes[0] === 0x52 && bytes[15] === 0x58;
    }

    function photoSize(bytes) {
        return jpegSize(bytes) || webpSize(bytes);
    }

    // Of what openPhoto() gave back.
    function photoType(bytes) {
        return bytes && bytes[0] === 0xFF ? "image/jpeg" : "image/webp";
    }

    function photoInfo(p) {
        return JSON.stringify({ key: p.key, sha256: p.sha256, bytes: p.bytes, width: p.width, height: p.height });
    }

    // A photo to upload: `sealed`, and `info` for seal() to put in its message.
    async function sealPhoto(picture) {
        const size = photoSize(picture);
        if (!size || !(size.width > 0 && size.height > 0) || Math.max(size.width, size.height) > PHOTO_SIDE) throw new Error("bad_photo");
        if (picture.length > PHOTO_MAX) throw new Error("too_large");
        const plain = new Uint8Array(Math.ceil(picture.length / PHOTO_PAD) * PHOTO_PAD);
        plain.set(picture);
        const bytes = random(32);
        const sealed = await gcmSeal(await crypto.subtle.importKey("raw", bytes, "AES-GCM", false, ["encrypt"]), plain, enc.encode(PHOTO));
        const info = photoInfo({ key: toB64u(bytes), sha256: toB64u(await sha256(sealed)), bytes: picture.length, width: size.width, height: size.height });
        bytes.fill(0);
        return { sealed, info };
    }

    // The picture, from opening()'s photo; throws "bad_photo" for anything the sender didn't commit to.
    // Never laxer than the site (dmPhotoOpen()): a photo it can't open can't be reported.
    async function openPhoto(sealed, photo) {
        try {
            if (toB64u(await sha256(sealed)) !== photo.sha256) throw new Error("bad_photo");
            const plain = await gcmOpen(await crypto.subtle.importKey("raw", fromB64u(photo.key), "AES-GCM", false, ["decrypt"]), sealed, enc.encode(PHOTO));
            if (photo.bytes > plain.length) throw new Error("bad_photo");
            for (let i = photo.bytes; i < plain.length; i++) if (plain[i] !== 0) throw new Error("bad_photo");
            const picture = plain.slice(0, photo.bytes);
            const size = photoSize(picture);
            if (!size || size.width !== photo.width || size.height !== photo.height) throw new Error("bad_photo");
            return picture;
        } catch (err) {
            throw new Error("bad_photo");
        }
    }

    // What opens a message's photo, with seed and info for a report the site can check; null without
    // one, {broken: true} when it isn't what m commits to.
    async function photoOf(data, messageKey, m, ctx, franking) {
        if (data.p === undefined || data.r !== undefined) return null;
        try {
            const inside = unpadded(await gcmOpen(messageKey, fromB64u(data.p), contextPhoto(ctx, m)));
            if (!(await crypto.subtle.verify("HMAC", await hmacKey(inside.franking), franking, committedPhoto(ctx, inside.words)))) throw new Error("bad_photo");
            const info = exact.decode(inside.words);
            const said = JSON.parse(info);
            const side = (n) => Number.isInteger(n) && n > 0 && n <= PHOTO_SIDE;
            const bytes32 = (text) => fromB64u(text).length === 32 && toB64u(fromB64u(text)) === text;
            // Written any other way (a key twice, say), two readers could open different photos.
            if (info !== photoInfo(said) || !bytes32(said.key) || !bytes32(said.sha256) || !side(said.width) || !side(said.height)
                || !Number.isInteger(said.bytes) || said.bytes <= 0 || said.bytes > PHOTO_MAX) throw new Error("bad_photo");
            return { key: said.key, sha256: said.sha256, bytes: said.bytes, width: said.width, height: said.height, seed: toB64u(inside.franking), info };
        } catch (err) {
            return { broken: true };
        }
    }

    /*
     * Opens with this device's key ({privateKey, publicKey, device}). `ctx` ({sender, recipient,
     * nonce, sent}) is who the site says sent it to whom, and when: v2 or v3 opens only if that is
     * what it was sealed as, v3 only if its words match m, and v1 or v2 only if sent before
     * OLD_UNTIL. Throws "not_for_device" (sent before it had a key and nothing granted it since) or
     * "bad_payload" (damaged, tampered or moved). @return {Promise<{text: string, words: string,
     * franking: string|null, v: number, granter: string|null, resealed: boolean, photo:
     * object|null, stamp: object|null}>} text tidied as the site would keep it (shown()); words as
     * sealed and franking (v3) for a report the site can check; resealed: a reseal (r: 1), sealed
     * after it was sent, so its words are as the site had them; photo: photoOf(); stamp: stampOf().
     */
    function envelope(cipher) {
        let data;
        try { data = typeof cipher === "string" ? JSON.parse(cipher) : cipher; } catch (err) { throw new Error("bad_payload"); }
        if (!data || ![1, 2, 3].includes(data.v) || !data.k || typeof data.k !== "object" || Array.isArray(data.k)) throw new Error("bad_payload");
        if (data.r !== undefined && !(data.v === 3 && data.r === 1)) throw new Error("bad_payload");
        return data;
    }

    function grantOf(data, device) {
        const g = data.g && typeof data.g === "object" ? data.g[device] : null;
        return g && typeof g === "object" && typeof g.e === "string" && typeof g.s === "string" && typeof g.k === "string" ? g : null;
    }

    // Sealed for it (k) or granted to it since (g).
    function reaches(cipher, device) {
        try {
            const data = envelope(cipher);
            return typeof data.k[device] === "string" || !!grantOf(data, device);
        } catch (err) {
            return false;
        }
    }

    // The 32-byte message key of a parsed envelope for `mine`, through k or g. c: its bytes. sure: it
    // vouches for spk (every way but a grant from before grantIv()).
    async function messageKeyOf(data, mine, c) {
        const own = fromB64u(mine.publicKey);
        const sealedKey = data.k[mine.device];
        if (typeof sealedKey === "string") {
            const epk = fromB64u(data.epk);
            if (data.v >= 2) {
                const spk = fromB64u(data.spk);
                if (spk.length !== 65 || spk[0] !== 4) throw new Error("bad_payload");
                const wrap = await wrapKeyV2(mine.privateKey, epk, mine.privateKey, spk, concat(epk, spk, own), data.v === 3 ? KEY_INFO_V3 : KEY_INFO_V2);
                return { bytes: await gcmOpen(wrap, fromB64u(sealedKey), await sha256(c)), sure: true };
            }
            return { bytes: await gcmOpen(await wrapKey(mine.privateKey, epk, concat(epk, own)), fromB64u(sealedKey)), sure: true };
        }
        const g = grantOf(data, mine.device);
        if (!g) throw new Error("not_for_device");
        const e = fromB64u(g.e);
        const s = fromB64u(g.s);
        if (e.length !== 65 || e[0] !== 4 || s.length !== 65 || s[0] !== 4) throw new Error("bad_payload");
        const keys = await grantKeys(mine.privateKey, e, mine.privateKey, s, concat(e, s, own));
        const sealed = fromB64u(g.k);
        const bytes = await gcmOpen(keys.wrap, sealed, await sha256(c));
        const iv = await grantIv(keys.bind, data);
        const matches = (from, to) => iv.subarray(from, to).every((b, i) => b === sealed[from + i]);
        const sure = matches(0, 4);
        if (sure && !matches(4, 12)) throw new Error("bad_payload");
        return { bytes, sure };
    }

    // Opened through a grant: the id of the granting key, which must be one of the player's own.
    async function granterOf(data, mine) {
        return typeof data.k[mine.device] === "string" ? null : deviceId(grantOf(data, mine.device).s);
    }

    // Whether v1 and v2 open for a message the site says was sent then.
    function takesOld(sent) {
        return Number(sent) > 0 && Number(sent) < OLD_UNTIL;
    }

    async function opening(cipher, mine, ctx) {
        const data = envelope(cipher);
        if (data.v < 3 && !takesOld(ctx && ctx.sent)) throw new Error("bad_payload");
        if (typeof data.k[mine.device] !== "string" && !grantOf(data, mine.device)) throw new Error("not_for_device");
        try {
            const c = fromB64u(data.c);
            let aad = null, m = null;
            const reseal = data.r === 1;
            if (data.v === 3) {
                m = fromB64u(data.m);
                if (m.length !== 32) throw new Error("bad_payload");
                aad = contextV3(ctx, m, reseal);
            } else if (data.v === 2) {
                aad = context(ctx);
            }
            const messageKeyBytes = (await messageKeyOf(data, mine, c)).bytes;
            const messageKey = await crypto.subtle.importKey("raw", messageKeyBytes, "AES-GCM", false, ["decrypt"]);
            messageKeyBytes.fill(0);
            const plain = await gcmOpen(messageKey, c, aad);
            if (data.v !== 3) {
                const words = dec.decode(plain);
                return { text: shown(words), words, franking: null, v: data.v, granter: await granterOf(data, mine), resealed: false, photo: null, stamp: null };
            }
            const inside = unpadded(plain);
            if (!(await crypto.subtle.verify("HMAC", await hmacKey(inside.franking), m, committed(ctx, inside.words, reseal)))) throw new Error("bad_payload");
            const words = exact.decode(inside.words);
            const photo = await photoOf(data, messageKey, m, ctx, inside.franking);
            return { text: shown(words), words, franking: toB64u(inside.franking), v: 3, granter: await granterOf(data, mine), resealed: reseal,
                photo, stamp: reseal ? null : await stampOf(photo && photo.seed ? fromB64u(photo.seed) : inside.franking) };
        } catch (err) {
            throw new Error("bad_payload");
        }
    }

    async function open(cipher, mine, ctx) {
        return (await opening(cipher, mine, ctx)).text;
    }

    // The device that sealed a v2 or v3 envelope (its id), or null for v1 and anything else.
    async function sealedBy(cipher) {
        try {
            const data = typeof cipher === "string" ? JSON.parse(cipher) : cipher;
            return data && (data.v === 2 || data.v === 3) ? await deviceId(data.spk) : null;
        } catch (err) {
            return null;
        }
    }

    /*
     * A grant (g) for one more device of the same player: `granter` (this device's key or the
     * recovery key: {privateKey, publicKey, device}) opens the message key and seals it again for
     * `target` ({device, key}: as the site lists it, checked against its id). Throws
     * "not_for_device" when the granter can't open it, "bad_key" for a target that doesn't match
     * its id. `ctx` (opening()'s), for a friend's device: "bad_payload" unless it was sealed as
     * that, whatever the site says (v1 names nobody). @return {Promise<{e: string, s: string, k:
     * string}>}
     */
    async function grant(cipher, granter, target, ctx) {
        const data = envelope(cipher);
        if (!reaches(data, granter.device)) throw new Error("not_for_device");
        if (ctx) {
            if (data.v === 1) throw new Error("bad_payload");
            await opening(data, granter, ctx);
        }
        let raw;
        try { raw = fromB64u(target && target.key); } catch (err) { throw new Error("bad_key"); }
        if (raw.length !== 65 || raw[0] !== 4 || (await deviceId(raw)) !== (target && target.device)) throw new Error("bad_key");
        let messageKeyBytes, sure;
        const c = fromB64u(data.c);
        try { ({ bytes: messageKeyBytes, sure } = await messageKeyOf(data, granter, c)); } catch (err) { throw new Error("bad_payload"); }
        const once = await crypto.subtle.generateKey(ECDH, false, ["deriveBits"]);
        const e = new Uint8Array(await crypto.subtle.exportKey("raw", once.publicKey));
        const s = fromB64u(granter.publicKey);
        const keys = await grantKeys(once.privateKey, raw, granter.privateKey, raw, concat(e, s, raw));
        const k = await gcmSeal(keys.wrap, messageKeyBytes, await sha256(c), sure ? await grantIv(keys.bind, data) : null);
        messageKeyBytes.fill(0);
        return { e: toB64u(e), s: toB64u(s), k: toB64u(k) };
    }

    // Digits only, PIN_MIN to PIN_MAX of them.
    function pin(text) {
        const out = String(text === undefined || text === null ? "" : text).replace(/[\s-]/g, "");
        return new RegExp("^[0-9]{" + PIN_MIN + "," + PIN_MAX + "}$").test(out) ? out : null;
    }

    // The auth key the site checks (raw) and the wrap key it never sees.
    async function pinKeys(code, salt, iterations) {
        const typed = pin(code);
        if (!typed) throw new Error("bad_pin");
        // The site's word on iterations is checked: too few would let it guess the PIN cheaply.
        if (!Number.isInteger(iterations) || iterations < RECOVERY_ITERATIONS_MIN || iterations > RECOVERY_ITERATIONS_MAX) throw new Error("bad_iterations");
        const base = await crypto.subtle.importKey("raw", enc.encode(typed), "PBKDF2", false, ["deriveBits"]);
        const master = new Uint8Array(await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256", salt, iterations }, base, 256));
        const hk = await crypto.subtle.importKey("raw", master, "HKDF", false, ["deriveBits"]);
        master.fill(0);
        const auth = new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(RECOVERY_AUTH) }, hk, 256));
        const wrapBits = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(RECOVERY_WRAP) }, hk, 256);
        const wrap = await crypto.subtle.importKey("raw", wrapBits, "AES-GCM", false, ["encrypt", "decrypt"]);
        return { auth, wrap };
    }

    function recoveryAad(publicKey) {
        return enc.encode(RECOVERY_KEY + "\n" + publicKey);
    }

    /*
     * The key ({privateKey, publicKey, device}, to grant history to at once) and what
     * action=recovery_set takes (public_key, salt, iterations, auth, sealed).
     */
    async function newRecovery(code, iterations) {
        const rounds = iterations || RECOVERY_ITERATIONS;
        const salt = random(16);
        const keys = await pinKeys(code, salt, rounds);
        const key = await newDeviceKey(true);
        const jwk = await exportPrivate(key.privateKey);
        const d = fromB64u(jwk.d);
        const sealed = await gcmSeal(keys.wrap, d, recoveryAad(key.publicKey));
        d.fill(0);
        return {
            key,
            request: { public_key: key.publicKey, salt: toB64u(salt), iterations: rounds, auth: toB64u(keys.auth), sealed: toB64u(sealed) },
        };
    }

    // The same recovery key ({publicKey, raw}, openRecovery() with keepRaw) under a new PIN: Change PIN keeps its history, passkeys and iCloud Keychain copy.
    async function rewrapRecovery(recovery, code, iterations) {
        if (!recovery || !recovery.raw) throw new Error("bad_key");
        const rounds = iterations || RECOVERY_ITERATIONS;
        const salt = random(16);
        const keys = await pinKeys(code, salt, rounds);
        const sealed = await gcmSeal(keys.wrap, recovery.raw, recoveryAad(recovery.publicKey));
        return { public_key: recovery.publicKey, salt: toB64u(salt), iterations: rounds, auth: toB64u(keys.auth), sealed: toB64u(sealed) };
    }

    // The auth key action=recovery_open takes, and the wrap key to open its answer with.
    async function recoveryAuth(code, salt, iterations) {
        const keys = await pinKeys(code, fromB64u(salt), iterations);
        return { auth: toB64u(keys.auth), wrap: keys.wrap };
    }

    /*
     * From action=recovery_open's answer ({device, key, sealed}) and the wrap key recoveryAuth()
     * gave. Throws "bad_payload" when it doesn't open or isn't the key it says. keepRaw: also its
     * private half (d), to seal again for a passkey.
     */
    async function openRecovery(answer, wrap, keepRaw) {
        try {
            const raw = fromB64u(answer.key);
            if (raw.length !== 65 || raw[0] !== 4 || (await deviceId(raw)) !== answer.device) throw new Error("bad_payload");
            const d = await gcmOpen(wrap, fromB64u(answer.sealed), recoveryAad(answer.key));
            const jwk = { kty: "EC", crv: "P-256", x: toB64u(raw.subarray(1, 33)), y: toB64u(raw.subarray(33, 65)), d: toB64u(d), ext: true };
            const privateKey = await crypto.subtle.importKey("jwk", jwk, ECDH, false, ["deriveBits"]);
            const out = { privateKey, publicKey: answer.key, device: answer.device };
            if (keepRaw) out.raw = d; else d.fill(0);
            return out;
        } catch (err) {
            throw new Error("bad_payload");
        }
    }

    // SHA-256(PRF_SALT), ready at once: a passkey prompt must start right after the tap, with nothing awaited first.
    const PRF_SALT_BYTES = new Uint8Array("867924498a8ca866f24e35def7401ec0e4969976f93dd5b3065abeff37cb2f89".match(/../g).map((h) => parseInt(h, 16)));

    // The PRF input every passkey is asked for (32 bytes).
    async function prfSalt() {
        return sha256(enc.encode(PRF_SALT));
    }

    // From a passkey's PRF output (32 bytes), or with cloud the iOS app's iCloud Keychain secret: the auth key the site checks (raw) and the wrap key, for one recovery key.
    async function passkeyKeys(prf, device, cloud) {
        if (!prf || prf.length !== 32) throw new Error("bad_prf");
        const hk = await crypto.subtle.importKey("raw", prf, "HKDF", false, ["deriveBits"]);
        const salt = enc.encode(device);
        const label = cloud ? "empanadas-dm/recovery/cloud/" : "empanadas-dm/recovery/passkey/";
        const auth = new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(cloud ? label + "auth" : PASSKEY_AUTH) }, hk, 256));
        const wrapBits = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info: enc.encode(cloud ? label + "wrap" : PASSKEY_WRAP) }, hk, 256);
        const wrap = await crypto.subtle.importKey("raw", wrapBits, "AES-GCM", false, ["encrypt", "decrypt"]);
        return { auth, wrap };
    }

    // What action=recovery_passkey_set takes (device, auth, sealed) for a recovery key opened with keepRaw.
    async function passkeyRequest(recovery, prf) {
        if (!recovery || !recovery.raw) throw new Error("bad_key");
        const keys = await passkeyKeys(prf, recovery.device);
        const sealed = await gcmSeal(keys.wrap, recovery.raw, recoveryAad(recovery.publicKey));
        return { device: recovery.device, auth: toB64u(keys.auth), sealed: toB64u(sealed) };
    }

    // The auth key action=recovery_passkey_open takes, and the wrap key to open its answer with (openRecovery()).
    async function passkeyAuth(prf, device) {
        const keys = await passkeyKeys(prf, device);
        return { auth: toB64u(keys.auth), wrap: keys.wrap };
    }

    // iCloud Keychain (the Mac app reads the iOS app's secret): what recovery_cloud_open takes, and recovery_set's cloud_auth and cloud_sealed.
    async function cloudAuth(secret, device) {
        const keys = await passkeyKeys(secret, device, true);
        return { auth: toB64u(keys.auth), wrap: keys.wrap };
    }

    async function cloudRequest(recovery, secret) {
        if (!recovery || !recovery.raw) throw new Error("bad_key");
        const keys = await passkeyKeys(secret, recovery.device, true);
        const sealed = await gcmSeal(keys.wrap, recovery.raw, recoveryAad(recovery.publicKey));
        return { cloud_auth: toB64u(keys.auth), cloud_sealed: toB64u(sealed) };
    }

    // A one-time key pair the desktop app asks the browser to seal a passkey's answer to.
    async function newHandoffKey() {
        const pair = await crypto.subtle.generateKey(ECDH, false, ["deriveBits"]);
        return { privateKey: pair.privateKey, publicKey: toB64u(new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey))) };
    }

    async function handoffKey(privateKey, otherRaw, ticket) {
        if (!(otherRaw instanceof Uint8Array) || otherRaw.length !== 65 || otherRaw[0] !== 4) throw new Error("bad_key");
        return hkdfKey(await ecdh(privateKey, otherRaw), enc.encode(ticket), HANDOFF);
    }

    // In the browser: {credential, prf} sealed to the app's key for this ticket, as {e, c} for the empanadas-io://passkey link.
    async function handoffSeal(appKey, ticket, credential, prf, synced) {
        const pair = await crypto.subtle.generateKey(ECDH, true, ["deriveBits"]);
        const epk = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
        const key = await handoffKey(pair.privateKey, fromB64u(appKey), ticket);
        const plain = enc.encode(JSON.stringify({ credential, prf: toB64u(prf), synced: synced === true }));
        return { e: toB64u(epk), c: toB64u(await gcmSeal(key, plain, enc.encode(HANDOFF + "\n" + ticket))) };
    }

    // In the app: {credential, prf (32 bytes), synced} from the link, or "bad_handoff".
    async function handoffOpen(privateKey, ticket, e, c) {
        try {
            const key = await handoffKey(privateKey, fromB64u(e), ticket);
            const out = JSON.parse(new TextDecoder().decode(await gcmOpen(key, fromB64u(c), enc.encode(HANDOFF + "\n" + ticket))));
            const prf = fromB64u(out.prf);
            if (typeof out.credential !== "string" || !/^[A-Za-z0-9_-]{16,255}$/.test(out.credential) || prf.length !== 32) throw new Error("bad_handoff");
            return { credential: out.credential, prf, synced: out.synced === true };
        } catch (err) {
            throw new Error("bad_handoff");
        }
    }

    // A passkey that syncs (WebAuthn's backup eligible flag in its authenticator data) can restore on a new device; one kept on a single device can't.
    function passkeySynced(authenticatorData) {
        const bytes = authenticatorData instanceof Uint8Array ? authenticatorData : new Uint8Array(authenticatorData || []);
        return bytes.length > 32 && (bytes[32] & 0x08) !== 0;
    }

    // PAIR_LENGTH characters of PAIR_ALPHABET (50 bits).
    function newPairCode() {
        return Array.from(random(PAIR_LENGTH), (b) => PAIR_ALPHABET[b & 31]).join("");
    }

    // Case, spaces and dashes don't matter; O reads as 0, I and L as 1.
    function pairCode(text) {
        const out = String(text || "").toUpperCase().replace(/[\s-]/g, "").replace(/O/g, "0").replace(/[IL]/g, "1");
        return out.length === PAIR_LENGTH && [...out].every((ch) => PAIR_ALPHABET.includes(ch)) ? out : null;
    }

    // Two groups of five.
    function formatPairCode(code) {
        return String(code).slice(0, 5) + "-" + String(code).slice(5);
    }

    // A device's id as DEVICE_CODE_LENGTH characters of PAIR_ALPHABET (its first 80 bits), for two people to compare; "" for anything else.
    function deviceCode(device) {
        const hex = String(device || "");
        if (!/^[0-9a-f]{32}$/.test(hex)) return "";
        const bits = Array.from(hex.slice(0, 20), (h) => parseInt(h, 16).toString(2).padStart(4, "0")).join("");
        let out = "";
        for (let i = 0; i < DEVICE_CODE_LENGTH; i++) out += PAIR_ALPHABET[parseInt(bits.slice(i * 5, i * 5 + 5), 2)];
        return out;
    }

    // Four groups of four.
    function formatDeviceCode(code) {
        return (String(code || "").match(/.{1,4}/g) || []).join("-");
    }

    /*
     * What two friends compare so neither takes the site's word for the other's devices: a
     * deviceCode() for each player ({player, devices: ids}), over every device messages are sealed
     * for, the lower uuid's first, so both see the same.
     */
    async function verifyCode(a, b) {
        const sides = [a, b].map((s) => ({ player: player(s.player), devices: [...new Set(s.devices || [])].filter((d) => /^[0-9a-f]{32}$/.test(d)).sort() }));
        if (!sides.every((s) => /^[0-9a-f]{32}$/.test(s.player) && s.devices.length)) return "";
        sides.sort((x, y) => (x.player < y.player ? -1 : 1));
        const half = async (s) => deviceCode(toHex((await sha256(enc.encode([VERIFY, s.player, ...s.devices].join("\n")))).subarray(0, 16)));
        return await half(sides[0]) + await half(sides[1]);
    }

    // As pairLink(): after the #, so the site never sees it.
    function verifyLink(code, origin) {
        return (origin || "https://empanadas.io") + "/v2/messages#verify=" + code;
    }

    // From a scanned link, or null.
    function verifyCodeFrom(text) {
        const found = /[#?&]verify=([0-9A-Z]+)/.exec(String(text || ""));
        return found && found[1].length === 2 * DEVICE_CODE_LENGTH ? found[1] : null;
    }

    // What the other player read out is the code of `device`; typed as pairCode() reads it.
    function deviceCodeMatches(text, device) {
        const typed = String(text || "").toUpperCase().replace(/[\s-]/g, "").replace(/O/g, "0").replace(/[IL]/g, "1");
        const code = deviceCode(device);
        return !!code && typed === code;
    }

    // The site's Messages with the code after the #, so opening it never sends the code.
    function pairLink(code, origin) {
        const typed = pairCode(code);
        if (!typed) throw new Error("bad_code");
        return (origin || "https://empanadas.io") + "/v2/messages#pair=" + typed;
    }

    function pairCodeFrom(text) {
        const found = /[#?&]pair=([0-9A-Za-z-]+)/.exec(String(text || ""));
        return pairCode(found ? found[1] : text);
    }

    // The site holds the tag, so a slow one keeps it from trying every code while the ask is open.
    async function pairSlowTag(typed, publicKey) {
        const base = await crypto.subtle.importKey("raw", enc.encode(typed), "PBKDF2", false, ["deriveBits"]);
        return new Uint8Array(await crypto.subtle.deriveBits({ name: "PBKDF2", hash: "SHA-256",
            salt: enc.encode(PAIR_SLOW + "\n" + publicKey), iterations: PAIR_ITERATIONS }, base, 256));
    }

    // HMAC-SHA256 under the code over its key, or pairSlowTag().
    async function pairTag(code, publicKey, slow) {
        const typed = pairCode(code);
        if (!typed) throw new Error("bad_code");
        if (slow === undefined ? Date.now() / 1000 >= PAIR_SLOW_FROM : slow) return toB64u(await pairSlowTag(typed, publicKey));
        const key = await hmacKey(enc.encode(typed));
        return toB64u(new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(PAIR + "\n" + publicKey))));
    }

    // The ask (of those the site lists, [{device, key, tag, ...}]) whose key a typed code matches,
    // with either tag, or null.
    async function pairMatch(code, asks) {
        const typed = pairCode(code);
        if (!typed) return null;
        const key = await hmacKey(enc.encode(typed));
        for (const ask of asks || []) {
            try {
                const raw = fromB64u(ask.key);
                if (raw.length !== 65 || raw[0] !== 4 || (await deviceId(raw)) !== ask.device) continue;
                if (await crypto.subtle.verify("HMAC", key, fromB64u(ask.tag), enc.encode(PAIR + "\n" + ask.key))) return ask;
                if (toB64u(await pairSlowTag(typed, ask.key)) === ask.tag) return ask;
            } catch (err) { /* not one */ }
        }
        return null;
    }

    return {
        supported, deviceId, newDeviceKey, exportPrivate, importPrivate, seal, reseal, open, opening, sealedBy, tidy, visible, length, shown,
        reference, groupContext, takesOld, verifyCode, verifyLink, verifyCodeFrom,
        sealPhoto, openPhoto, photoWords, photoCaption, jpegSize, webpSize, photoType, photoMoves, PHOTO_MAX, PHOTO_SIDE,
        reaches, grant, pin, newRecovery, rewrapRecovery, recoveryAuth, openRecovery, prfSalt, PRF_SALT_BYTES, passkeyRequest, passkeyAuth, newHandoffKey, handoffSeal, handoffOpen, passkeySynced, cloudAuth, cloudRequest, newPairCode, pairCode, formatPairCode, deviceCode, formatDeviceCode, deviceCodeMatches, pairLink, pairCodeFrom, pairTag, pairMatch,
        MAX_CHARS, PAD, PIN_MIN, PIN_SUGGESTED, RECOVERY_ITERATIONS, toB64u, fromB64u,
    };
});

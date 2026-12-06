'use strict';

// A small OpenPGP reader: enough to check a detached signature over a release asset.
// Not the `openpgp` package: the app ships with zero runtime dependencies, and a dependency here would sit inside the trust check itself. An OpenPGP RSA signature is PKCS#1 v1.5 over a hash of (file || the signature's hashed fields || a trailer), so once parsed, node's crypto does the cryptography.
// Not supported: encrypted messages, key expiry and revocation, web of trust, certification signatures. The key is pinned by fingerprint, so trust is the pin, not a keyring.
// RFC 4880 sections 4.2, 5.2, 5.5.2 and 12.2.

const crypto = require('crypto');
const fs = require('fs');

const PUBKEY_ALGO = { RSA_ENCRYPT_SIGN: 1, RSA_SIGN: 3 };

const HASH_ALGO = {
	2: 'sha1',
	8: 'sha256',
	9: 'sha384',
	10: 'sha512'
};

// Only binary-document signatures count; 0x01 is over canonicalised text, not how an installer is signed.
const SIG_TYPE_BINARY = 0x00;

function fail(message) {
	throw new Error('OpenPGP: ' + message);
}

// --- armor ------------------------------------------------------------

function isArmored(buf) {
	return buf.slice(0, 5).toString('latin1') === '-----';
}

function dearmor(buf) {
	const text = buf.toString('utf8');
	const body = /-----BEGIN PGP [^-]+-----\r?\n([\s\S]*?)\r?\n-----END PGP/.exec(text);
	if (!body) fail('input looks armored but has no PGP block');

	const lines = body[1].split(/\r?\n/);
	const out = [];
	let seenBlank = false;

	for (const line of lines) {
		if (!seenBlank) {
			if (line.trim() === '') { seenBlank = true; continue; }
			if (/^[A-Za-z][A-Za-z-]*:\s/.test(line)) continue;
			seenBlank = true;
		}
		// The '=' line is the CRC24 checksum; a corrupt armor shows up as a bad signature anyway.
		if (line.startsWith('=')) break;
		out.push(line.trim());
	}

	return Buffer.from(out.join(''), 'base64');
}

function toPackets(buf) {
	return isArmored(buf) ? dearmor(buf) : buf;
}

// --- packets ----------------------------------------------------------

// gpg emits old-format headers for detached signatures and new-format for exported keys, so both turn up.
function readPackets(buf) {
	const packets = [];
	let i = 0;

	while (i < buf.length) {
		const header = buf[i++];
		if (!(header & 0x80)) fail('not an OpenPGP packet stream');

		let tag;
		let length;

		if (header & 0x40) {
			tag = header & 0x3f;
			const first = buf[i++];
			if (first < 192) {
				length = first;
			} else if (first < 224) {
				length = ((first - 192) << 8) + buf[i++] + 192;
			} else if (first === 255) {
				length = buf.readUInt32BE(i);
				i += 4;
			} else {
				// Partial body lengths only occur in streamed literal data.
				fail('partial packet lengths are not supported');
			}
		} else {
			tag = (header & 0x3c) >> 2;
			const lengthType = header & 0x03;
			if (lengthType === 0) { length = buf[i]; i += 1; }
			else if (lengthType === 1) { length = buf.readUInt16BE(i); i += 2; }
			else if (lengthType === 2) { length = buf.readUInt32BE(i); i += 4; }
			else fail('indeterminate packet lengths are not supported');
		}

		if (i + length > buf.length) fail('packet runs past the end of the input');
		packets.push({ tag, body: buf.slice(i, i + length) });
		i += length;
	}

	return packets;
}

function readMpi(buf, offset) {
	const bits = buf.readUInt16BE(offset);
	const bytes = Math.ceil(bits / 8);
	const start = offset + 2;
	if (start + bytes > buf.length) fail('truncated MPI');
	return { value: buf.slice(start, start + bytes), next: start + bytes };
}

// Used only to find which key made the signature.
function readSubpackets(buf) {
	const found = {};
	let i = 0;

	while (i < buf.length) {
		let length;
		const first = buf[i++];
		if (first < 192) {
			length = first;
		} else if (first < 255) {
			length = ((first - 192) << 8) + buf[i++] + 192;
		} else {
			length = buf.readUInt32BE(i);
			i += 4;
		}
		if (length < 1 || i + length > buf.length) fail('truncated subpacket');

		const type = buf[i] & 0x7f;
		const data = buf.slice(i + 1, i + length);
		i += length;

		if (type === 33 && data.length === 21 && data[0] === 4) {
			found.issuerFingerprint = data.slice(1).toString('hex').toUpperCase();
		}
		// Key ID: the low 8 bytes of the fingerprint; older gpg puts only this.
		if (type === 16 && data.length === 8) {
			found.issuerKeyId = data.toString('hex').toUpperCase();
		}
	}

	return found;
}

// --- signatures -------------------------------------------------------

function parseSignature(input) {
	const packets = readPackets(toPackets(input));
	const packet = packets.find((p) => p.tag === 2);
	if (!packet) fail('no signature packet found');

	const body = packet.body;
	if (body[0] !== 4) fail('unsupported signature version ' + body[0] + ' (only v4)');

	const sigType = body[1];
	const pubKeyAlgo = body[2];
	const hashAlgo = body[3];
	const hashedLength = body.readUInt16BE(4);

	// Fixed fields plus hashed subpackets: fed to the hash after the file.
	const hashedEnd = 6 + hashedLength;
	if (hashedEnd > body.length) fail('hashed subpacket region runs past the packet');
	const hashedRegion = body.slice(0, hashedEnd);

	const unhashedLength = body.readUInt16BE(hashedEnd);
	const unhashedEnd = hashedEnd + 2 + unhashedLength;
	if (unhashedEnd + 2 > body.length) fail('unhashed subpacket region runs past the packet');

	const issuer = Object.assign(
		{},
		readSubpackets(body.slice(hashedEnd + 2, unhashedEnd)),
		readSubpackets(body.slice(6, hashedEnd))
	);

	// Lets a wrong key be rejected cheaply; not a security check.
	const quickCheck = body.slice(unhashedEnd, unhashedEnd + 2);
	const mpi = readMpi(body, unhashedEnd + 2);

	return {
		sigType,
		pubKeyAlgo,
		hashAlgo,
		hashName: HASH_ALGO[hashAlgo],
		hashedRegion,
		quickCheck,
		signature: mpi.value,
		issuerFingerprint: issuer.issuerFingerprint || null,
		issuerKeyId: issuer.issuerKeyId ||
			(issuer.issuerFingerprint ? issuer.issuerFingerprint.slice(-16) : null)
	};
}

function trailerFor(hashedRegion) {
	const trailer = Buffer.alloc(6);
	trailer[0] = 0x04;
	trailer[1] = 0xff;
	trailer.writeUInt32BE(hashedRegion.length, 2);
	return trailer;
}

// --- public keys ------------------------------------------------------

function keyFingerprint(body) {
	const prefix = Buffer.alloc(3);
	prefix[0] = 0x99;
	prefix.writeUInt16BE(body.length, 1);
	return crypto.createHash('sha1').update(prefix).update(body).digest('hex').toUpperCase();
}

// Wraps an RSA modulus and exponent as a SubjectPublicKeyInfo, which node's crypto can load, by hand rather than an ASN.1 library.
function der(tag, payload) {
	let length;
	if (payload.length < 0x80) {
		length = Buffer.from([payload.length]);
	} else {
		const bytes = [];
		let n = payload.length;
		while (n > 0) { bytes.unshift(n & 0xff); n >>= 8; }
		length = Buffer.from([0x80 | bytes.length].concat(bytes));
	}
	return Buffer.concat([Buffer.from([tag]), length, payload]);
}

function derInteger(bytes) {
	let i = 0;
	while (i < bytes.length - 1 && bytes[i] === 0) i++;
	let value = bytes.slice(i);
	// DER integers are signed.
	if (value[0] & 0x80) value = Buffer.concat([Buffer.from([0]), value]);
	return der(0x02, value);
}

const RSA_OID = Buffer.from('300d06092a864886f70d0101010500', 'hex');

function rsaToSpkiPem(modulus, exponent) {
	const rsaKey = der(0x30, Buffer.concat([derInteger(modulus), derInteger(exponent)]));
	const bitString = der(0x03, Buffer.concat([Buffer.from([0]), rsaKey]));
	const spki = der(0x30, Buffer.concat([RSA_OID, bitString]));
	const b64 = spki.toString('base64').replace(/(.{64})/g, '$1\n');
	return '-----BEGIN PUBLIC KEY-----\n' + b64 + '\n-----END PUBLIC KEY-----\n';
}

// Returns every RSA key (primary and subkeys) as {fingerprint, keyId, pem}; the signature's issuer decides which one signed.
function parsePublicKeys(input) {
	const packets = readPackets(toPackets(input));
	const keys = [];

	for (const packet of packets) {
		if (packet.tag !== 6 && packet.tag !== 14) continue;

		const body = packet.body;
		if (body[0] !== 4) continue;

		const algo = body[5];
		if (algo !== PUBKEY_ALGO.RSA_ENCRYPT_SIGN && algo !== PUBKEY_ALGO.RSA_SIGN) continue;

		const modulus = readMpi(body, 6);
		const exponent = readMpi(body, modulus.next);
		const fingerprint = keyFingerprint(body);

		keys.push({
			fingerprint,
			keyId: fingerprint.slice(-16),
			primary: packet.tag === 6,
			pem: rsaToSpkiPem(modulus.value, exponent.value)
		});
	}

	if (!keys.length) fail('no RSA public key found in the input');
	return keys;
}

// --- verification -----------------------------------------------------

// Checks a detached signature over `data`: a Buffer, or a function feed(verifier) (see verifyDetachedFile, which avoids holding a 100 MB installer in memory). `keys` is a list of {fingerprint, pem} from parsePublicKeys, as in release-keys.json. Returns the signing key or throws a specific reason; there is no "unknown" state.
function signatureCandidates(signatureInput, keys) {
	const sig = parseSignature(signatureInput);

	if (sig.sigType !== SIG_TYPE_BINARY) {
		fail('signature is type 0x' + sig.sigType.toString(16) +
			', expected 0x00 (binary document)');
	}
	if (sig.pubKeyAlgo !== PUBKEY_ALGO.RSA_ENCRYPT_SIGN && sig.pubKeyAlgo !== PUBKEY_ALGO.RSA_SIGN) {
		fail('public key algorithm ' + sig.pubKeyAlgo + ' is not supported (RSA only)');
	}
	if (!sig.hashName) {
		fail('hash algorithm ' + sig.hashAlgo + ' is not supported');
	}
	if (sig.hashAlgo === 2) {
		fail('signature uses SHA-1, which is not accepted');
	}

	// Full fingerprint when the signature has one; 8-byte key ID only for old signatures that lack it.
	const candidates = keys.filter((key) => {
		if (sig.issuerFingerprint) return key.fingerprint === sig.issuerFingerprint;
		return sig.issuerKeyId && key.keyId === sig.issuerKeyId;
	});

	if (!candidates.length) {
		fail('signed by ' + (sig.issuerFingerprint || sig.issuerKeyId || 'an unnamed key') +
			', which is not a pinned release key');
	}

	return { sig, candidates };
}

function verifiedBy(sig, key, verifier) {
	verifier.update(sig.hashedRegion);
	verifier.update(trailerFor(sig.hashedRegion));
	return verifier.verify(key.pem, sig.signature);
}

function verifyDetached(data, signatureInput, keys) {
	const { sig, candidates } = signatureCandidates(signatureInput, keys);
	const feed = typeof data === 'function' ? data : (verifier) => verifier.update(data);

	for (const key of candidates) {
		const verifier = crypto.createVerify(sig.hashName);
		feed(verifier);
		if (verifiedBy(sig, key, verifier)) {
			return { key, hash: sig.hashName };
		}
	}

	fail('signature does not verify against the pinned key');
}

// Read in chunks: the installer is over 100 MB and this runs on the main process.
function verifyDetachedFile(filePath, signatureInput, keys, chunkSize = 1024 * 1024) {
	const feed = (verifier) => {
		const fd = fs.openSync(filePath, 'r');
		try {
			const buffer = Buffer.alloc(chunkSize);
			let read;
			while ((read = fs.readSync(fd, buffer, 0, buffer.length, null)) > 0) {
				verifier.update(read === buffer.length ? buffer : buffer.slice(0, read));
			}
		} finally {
			fs.closeSync(fd);
		}
	};
	return verifyDetached(feed, signatureInput, keys);
}

// Stream-read so the app keeps drawing during verification. What the updater uses; verifyDetachedFile is for scripts and tests.
async function verifyDetachedFileAsync(filePath, signatureInput, keys) {
	const { sig, candidates } = signatureCandidates(signatureInput, keys);
	const verifiers = candidates.map(() => crypto.createVerify(sig.hashName));

	for await (const chunk of fs.createReadStream(filePath)) {
		for (const verifier of verifiers) verifier.update(chunk);
	}

	for (let i = 0; i < candidates.length; i++) {
		if (verifiedBy(sig, candidates[i], verifiers[i])) {
			return { key: candidates[i], hash: sig.hashName };
		}
	}

	fail('signature does not verify against the pinned key');
}

module.exports = {
	parseSignature,
	parsePublicKeys,
	verifyDetached,
	verifyDetachedFile,
	verifyDetachedFileAsync,
	rsaToSpkiPem,
	dearmor,
	readPackets
};

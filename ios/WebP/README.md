# WebP encoder

ImageIO opens WebP but can't write it, so the app carries the encoder of
[libwebp](https://chromium.googlesource.com/webm/libwebp) 1.6.0, unmodified, in
`libwebp/`: `src/enc`, `src/dsp`, `src/utils` and `sharpyuv` without the MIPS and
MSA files, and the headers they need. `CWebP.c` is what the app calls
(`Core/PhotoEncoder.swift`). An animation's frames are put together by the app
(`Core/MessagePhoto.swift`), so libwebp's `mux` isn't here.

To update it, copy the same files from a new release.

const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

// Pure-JS PNG encoder for generating a crisp Retina (32x32 @2x) macOS template menu bar icon
const CRC_TABLE = (() => {
    const table = new Uint32Array(256);
    for (let n = 0; n < 256; n++) {
        let c = n;
        for (let k = 0; k < 8; k++) {
            c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
        }
        table[n] = c >>> 0;
    }
    return table;
})();

function crc32(buf) {
    let crc = 0xffffffff;
    for (let i = 0; i < buf.length; i++) {
        crc = CRC_TABLE[(crc ^ buf[i]) & 0xff] ^ (crc >>> 8);
    }
    return (crc ^ 0xffffffff) >>> 0;
}

function makeChunk(type, data) {
    const typeBuf = Buffer.from(type, 'ascii');
    const lenBuf = Buffer.alloc(4);
    lenBuf.writeUInt32BE(data.length, 0);
    const crcBuf = Buffer.alloc(4);
    crcBuf.writeUInt32BE(crc32(Buffer.concat([typeBuf, data])), 0);
    return Buffer.concat([lenBuf, typeBuf, data, crcBuf]);
}

function encodeRGBAtoPNG(width, height, rgba) {
    const signature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);

    const ihdr = Buffer.alloc(13);
    ihdr.writeUInt32BE(width, 0);
    ihdr.writeUInt32BE(height, 4);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace

    const stride = width * 4;
    const raw = Buffer.alloc((stride + 1) * height);
    for (let y = 0; y < height; y++) {
        const rowStart = y * (stride + 1);
        raw[rowStart] = 0; // no filter
        rgba.copy(raw, rowStart + 1, y * stride, (y + 1) * stride);
    }

    const compressed = zlib.deflateSync(raw, { level: 9 });

    return Buffer.concat([
        signature,
        makeChunk('IHDR', ihdr),
        makeChunk('IDAT', compressed),
        makeChunk('IEND', Buffer.alloc(0))
    ]);
}

function blendPixel(rgba, width, height, x, y, alpha) {
    if (x < 0 || y < 0 || x >= width || y >= height || alpha <= 0) return;
    const idx = (y * width + x) * 4;
    const existing = rgba[idx + 3] / 255;
    const next = Math.min(1, existing + alpha * (1 - existing));
    rgba[idx] = 0;
    rgba[idx + 1] = 0;
    rgba[idx + 2] = 0;
    rgba[idx + 3] = Math.round(next * 255);
}

function drawRoundedRectStroke(rgba, size, x0, y0, x1, y1, radius, thickness) {
    const cx0 = x0 + radius;
    const cy0 = y0 + radius;
    const cx1 = x1 - radius;
    const cy1 = y1 - radius;
    const halfT = thickness / 2;

    for (let y = 0; y < size; y++) {
        for (let x = 0; x < size; x++) {
            const px = x + 0.5;
            const py = y + 0.5;

            const dx = px < cx0 ? cx0 - px : (px > cx1 ? px - cx1 : 0);
            const dy = py < cy0 ? cy0 - py : (py > cy1 ? py - cy1 : 0);

            let sdf;
            if (dx > 0 && dy > 0) {
                sdf = Math.hypot(dx, dy) - radius;
            } else {
                const distLeft = x0 - px;
                const distRight = px - x1;
                const distTop = y0 - py;
                const distBottom = py - y1;
                sdf = Math.max(distLeft, distRight, distTop, distBottom);
            }

            const distToEdge = Math.abs(sdf);
            const alpha = Math.max(0, Math.min(1, halfT + 0.65 - distToEdge));
            if (alpha > 0) {
                blendPixel(rgba, size, size, x, y, alpha);
            }
        }
    }
}

function drawFilledCircle(rgba, size, cx, cy, r) {
    for (let y = 0; y < size; y++) {
        for (let x = 0; x < size; x++) {
            const d = Math.hypot(x + 0.5 - cx, y + 0.5 - cy) - r;
            const alpha = Math.max(0, Math.min(1, 0.7 - d));
            if (alpha > 0) {
                blendPixel(rgba, size, size, x, y, alpha);
            }
        }
    }
}

function drawRectFill(rgba, size, x0, y0, x1, y1) {
    for (let y = Math.floor(y0); y <= Math.ceil(y1); y++) {
        for (let x = Math.floor(x0); x <= Math.ceil(x1); x++) {
            const covX = Math.max(0, Math.min(x + 1, x1) - Math.max(x, x0));
            const covY = Math.max(0, Math.min(y + 1, y1) - Math.max(y, y0));
            const alpha = covX * covY;
            if (alpha > 0) {
                blendPixel(rgba, size, size, x, y, alpha);
            }
        }
    }
}

function generateDefaultTrayPngBuffer(paused = false) {
    const size = 32; // 16pt @2x Retina
    const rgba = Buffer.alloc(size * size * 4);

    // Monitor frame
    drawRoundedRectStroke(rgba, size, 3, 5, 29, 23, 3.2, 2.2);

    // Stand neck & base
    drawRectFill(rgba, size, 14.8, 23, 17.2, 26.5);
    drawRectFill(rgba, size, 10.5, 26, 21.5, 28);

    if (paused) {
        // Two crisp pause bars inside monitor
        drawRectFill(rgba, size, 12.2, 10.2, 14.8, 17.8);
        drawRectFill(rgba, size, 17.2, 10.2, 19.8, 17.8);
    } else {
        // Sun dot + minimalist wave/mountain silhouette inside monitor
        drawFilledCircle(rgba, size, 21.5, 10.8, 1.9);

        for (let x = 6; x < 26; x++) {
            const px = x + 0.5;
            // Smooth dual-peak landscape curve
            const peak1 = 19.5 - Math.max(0, 5.6 - Math.abs(px - 12.2) * 0.85);
            const peak2 = 19.5 - Math.max(0, 4.0 - Math.abs(px - 20.5) * 0.75);
            const ridgeY = Math.min(peak1, peak2);

            for (let y = 9; y <= 20; y++) {
                const py = y + 0.5;
                if (py >= ridgeY - 0.6 && py <= 20.2) {
                    const alpha = Math.max(0, Math.min(1, py - (ridgeY - 0.6)));
                    blendPixel(rgba, size, size, x, y, alpha);
                }
            }
        }
    }

    return encodeRGBAtoPNG(size, size, rgba);
}

function createTrayIcon(nativeImage, srcDir, paused = false) {
    const customIconPath = path.join(srcDir, 'tray-icon.png');
    if (fs.existsSync(customIconPath)) {
        const icon = nativeImage.createFromPath(customIconPath).resize({ width: 16, height: 16 });
        icon.setTemplateImage(true);
        return icon;
    }

    const pngBuffer = generateDefaultTrayPngBuffer(paused);
    const icon = nativeImage.createFromBuffer(pngBuffer, {
        width: 16,
        height: 16,
        scaleFactor: 2.0
    });
    icon.setTemplateImage(true);
    return icon;
}

module.exports = {
    createTrayIcon,
    generateDefaultTrayPngBuffer
};

package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"math"
	"math/bits"
	"sort"
)

// encodeWebPSticker converts any standard Go-decodable image (PNG, JPEG, GIF) into a
// spec-compliant 512x512 RGBA lossless WebP (VP8L, RFC 9649) sticker with transparent padding.
func encodeWebPSticker(srcData []byte) ([]byte, uint32, uint32, error) {
	img, _, err := image.Decode(bytes.NewReader(srcData))
	if err != nil {
		return nil, 0, 0, err
	}
	rgba := renderStickerCanvas512(img)
	webp, err := encodeVP8LIndexed(rgba)
	if err != nil {
		return nil, 0, 0, err
	}
	return webp, 512, 512, nil
}

// renderStickerCanvas512 aspect-fits src into a 512x512 transparent RGBA canvas using bilinear sampling.
func renderStickerCanvas512(src image.Image) *image.NRGBA {
	const canvas = 512
	dst := image.NewNRGBA(image.Rect(0, 0, canvas, canvas))
	sb := src.Bounds()
	sw, sh := sb.Dx(), sb.Dy()
	if sw <= 0 || sh <= 0 {
		return dst
	}

	scale := math.Min(float64(canvas)/float64(sw), float64(canvas)/float64(sh))
	dw := int(math.Round(float64(sw) * scale))
	dh := int(math.Round(float64(sh) * scale))
	if dw < 1 {
		dw = 1
	}
	if dh < 1 {
		dh = 1
	}
	if dw > canvas {
		dw = canvas
	}
	if dh > canvas {
		dh = canvas
	}
	ox := (canvas - dw) / 2
	oy := (canvas - dh) / 2

	// Materialize source into NRGBA once for fast bilinear sampling.
	srcNRGBA := image.NewNRGBA(image.Rect(0, 0, sw, sh))
	for y := 0; y < sh; y++ {
		for x := 0; x < sw; x++ {
			r, g, b, a := src.At(sb.Min.X+x, sb.Min.Y+y).RGBA()
			off := y*srcNRGBA.Stride + x*4
			if a == 0 {
				continue
			}
			// Convert premultiplied 16-bit RGBA to straight 8-bit NRGBA.
			srcNRGBA.Pix[off+0] = uint8((r * 255) / a)
			srcNRGBA.Pix[off+1] = uint8((g * 255) / a)
			srcNRGBA.Pix[off+2] = uint8((b * 255) / a)
			srcNRGBA.Pix[off+3] = uint8(a >> 8)
		}
	}

	for y := 0; y < dh; y++ {
		fy := (float64(y)+0.5)*float64(sh)/float64(dh) - 0.5
		if fy < 0 {
			fy = 0
		}
		y0 := int(math.Floor(fy))
		y1 := y0 + 1
		if y1 >= sh {
			y1 = sh - 1
		}
		wy := fy - float64(y0)
		for x := 0; x < dw; x++ {
			fx := (float64(x)+0.5)*float64(sw)/float64(dw) - 0.5
			if fx < 0 {
				fx = 0
			}
			x0 := int(math.Floor(fx))
			x1 := x0 + 1
			if x1 >= sw {
				x1 = sw - 1
			}
			wx := fx - float64(x0)

			o00 := y0*srcNRGBA.Stride + x0*4
			o10 := y0*srcNRGBA.Stride + x1*4
			o01 := y1*srcNRGBA.Stride + x0*4
			o11 := y1*srcNRGBA.Stride + x1*4
			w00 := (1 - wx) * (1 - wy)
			w10 := wx * (1 - wy)
			w01 := (1 - wx) * wy
			w11 := wx * wy

			a00, a10, a01, a11 := float64(srcNRGBA.Pix[o00+3]), float64(srcNRGBA.Pix[o10+3]), float64(srcNRGBA.Pix[o01+3]), float64(srcNRGBA.Pix[o11+3])
			af := a00*w00 + a10*w10 + a01*w01 + a11*w11
			doff := (oy+y)*dst.Stride + (ox+x)*4
			if af < 0.5 {
				continue
			}
			rf := (float64(srcNRGBA.Pix[o00+0])*a00*w00 + float64(srcNRGBA.Pix[o10+0])*a10*w10 + float64(srcNRGBA.Pix[o01+0])*a01*w01 + float64(srcNRGBA.Pix[o11+0])*a11*w11) / af
			gf := (float64(srcNRGBA.Pix[o00+1])*a00*w00 + float64(srcNRGBA.Pix[o10+1])*a10*w10 + float64(srcNRGBA.Pix[o01+1])*a01*w01 + float64(srcNRGBA.Pix[o11+1])*a11*w11) / af
			bf := (float64(srcNRGBA.Pix[o00+2])*a00*w00 + float64(srcNRGBA.Pix[o10+2])*a10*w10 + float64(srcNRGBA.Pix[o01+2])*a01*w01 + float64(srcNRGBA.Pix[o11+2])*a11*w11) / af
			dst.Pix[doff+0] = clampU8(rf)
			dst.Pix[doff+1] = clampU8(gf)
			dst.Pix[doff+2] = clampU8(bf)
			dst.Pix[doff+3] = clampU8(af)
		}
	}
	return dst
}

func clampU8(v float64) uint8 {
	if v <= 0 {
		return 0
	}
	if v >= 255 {
		return 255
	}
	return uint8(math.Round(v))
}

// quantizeNRGBA256 reduces an NRGBA image to at most 256 ARGB colors using median-cut on opaque/translucent
// pixels while reserving index 0 for fully transparent pixels.
func quantizeNRGBA256(img *image.NRGBA) (palette []uint32, indices []uint8, hasAlpha bool) {
	w, h := img.Bounds().Dx(), img.Bounds().Dy()
	n := w * h
	indices = make([]uint8, n)

	// Fast exact check when image already has <= 256 unique colors.
	exactMap := make(map[uint32]uint8, 256)
	exactPal := make([]uint32, 0, 256)
	exactOK := true

	for y := 0; y < h; y++ {
		row := img.Pix[y*img.Stride : y*img.Stride+w*4]
		for x := 0; x < w; x++ {
			r, g, b, a := row[x*4+0], row[x*4+1], row[x*4+2], row[x*4+3]
			if a < 255 {
				hasAlpha = true
			}
			if a == 0 {
				r, g, b = 0, 0, 0
			}
			argb := uint32(a)<<24 | uint32(r)<<16 | uint32(g)<<8 | uint32(b)
			if exactOK {
				if idx, ok := exactMap[argb]; ok {
					indices[y*w+x] = idx
				} else if len(exactPal) < 256 {
					idx = uint8(len(exactPal))
					exactMap[argb] = idx
					exactPal = append(exactPal, argb)
					indices[y*w+x] = idx
				} else {
					exactOK = false
				}
			}
		}
	}
	if exactOK && len(exactPal) > 0 {
		return exactPal, indices, hasAlpha
	}

	// Build a 15-bit RGB (5-5-5) histogram for non-transparent pixels and run median-cut to 255 buckets.
	type histEntry struct {
		r, g, b, a uint64
		count      uint64
		r8, g8, b8 uint8
	}
	bucketsMap := make(map[uint32]*histEntry, 4096)
	for y := 0; y < h; y++ {
		row := img.Pix[y*img.Stride : y*img.Stride+w*4]
		for x := 0; x < w; x++ {
			r, g, b, a := row[x*4+0], row[x*4+1], row[x*4+2], row[x*4+3]
			if a < 16 {
				continue
			}
			key := uint32(r>>3)<<10 | uint32(g>>3)<<5 | uint32(b>>3)
			if a < 240 {
				key |= uint32(a>>5) << 15
			}
			e := bucketsMap[key]
			if e == nil {
				e = &histEntry{r8: r & 0xF8, g8: g & 0xF8, b8: b & 0xF8}
				bucketsMap[key] = e
			}
			e.r += uint64(r)
			e.g += uint64(g)
			e.b += uint64(b)
			e.a += uint64(a)
			e.count++
		}
	}

	entries := make([]*histEntry, 0, len(bucketsMap))
	for _, e := range bucketsMap {
		entries = append(entries, e)
	}

	type box struct {
		items []*histEntry
	}
	boxes := []box{{items: entries}}
	maxColors := 256
	if hasAlpha {
		maxColors = 255 // Reserve slot 0 for transparent (0x00000000).
	}
	for len(boxes) < maxColors {
		bestIdx := -1
		bestRange := 0
		bestChan := 0
		for i, bx := range boxes {
			if len(bx.items) <= 1 {
				continue
			}
			minR, maxR := uint8(255), uint8(0)
			minG, maxG := uint8(255), uint8(0)
			minB, maxB := uint8(255), uint8(0)
			for _, it := range bx.items {
				if it.r8 < minR {
					minR = it.r8
				}
				if it.r8 > maxR {
					maxR = it.r8
				}
				if it.g8 < minG {
					minG = it.g8
				}
				if it.g8 > maxG {
					maxG = it.g8
				}
				if it.b8 < minB {
					minB = it.b8
				}
				if it.b8 > maxB {
					maxB = it.b8
				}
			}
			rr, gr, br := int(maxR-minR), int(maxG-minG), int(maxB-minB)
			span, ch := rr, 0
			if gr > span {
				span, ch = gr, 1
			}
			if br > span {
				span, ch = br, 2
			}
			if span > bestRange {
				bestRange = span
				bestIdx = i
				bestChan = ch
			}
		}
		if bestIdx < 0 || bestRange == 0 {
			break
		}
		items := boxes[bestIdx].items
		sort.Slice(items, func(i, j int) bool {
			switch bestChan {
			case 0:
				return items[i].r8 < items[j].r8
			case 1:
				return items[i].g8 < items[j].g8
			default:
				return items[i].b8 < items[j].b8
			}
		})
		var total uint64
		for _, it := range items {
			total += it.count
		}
		half := total / 2
		var acc uint64
		split := len(items) / 2
		for i, it := range items {
			acc += it.count
			if acc >= half && i+1 < len(items) {
				split = i + 1
				break
			}
		}
		if split < 1 {
			split = 1
		}
		if split >= len(items) {
			split = len(items) - 1
		}
		boxes[bestIdx] = box{items: items[:split]}
		boxes = append(boxes, box{items: items[split:]})
	}

	palette = make([]uint32, 0, 256)
	if hasAlpha {
		palette = append(palette, 0x00000000)
	}
	for _, bx := range boxes {
		if len(bx.items) == 0 {
			continue
		}
		var sr, sg, sb, sa, sc uint64
		for _, it := range bx.items {
			sr += it.r
			sg += it.g
			sb += it.b
			sa += it.a
			sc += it.count
		}
		if sc == 0 {
			continue
		}
		r := uint8(sr / sc)
		g := uint8(sg / sc)
		b := uint8(sb / sc)
		a := uint8(sa / sc)
		if a >= 245 {
			a = 255
		}
		palette = append(palette, uint32(a)<<24|uint32(r)<<16|uint32(g)<<8|uint32(b))
	}
	if len(palette) == 0 {
		palette = append(palette, 0x00000000)
	}

	// Map every pixel to nearest palette entry (cached by quantized key for speed).
	nearestCache := make(map[uint32]uint8, 4096)
	palR := make([]int, len(palette))
	palG := make([]int, len(palette))
	palB := make([]int, len(palette))
	palA := make([]int, len(palette))
	for i, c := range palette {
		palA[i] = int((c >> 24) & 0xFF)
		palR[i] = int((c >> 16) & 0xFF)
		palG[i] = int((c >> 8) & 0xFF)
		palB[i] = int(c & 0xFF)
	}
	startIdx := 0
	if hasAlpha {
		startIdx = 1
	}

	for y := 0; y < h; y++ {
		row := img.Pix[y*img.Stride : y*img.Stride+w*4]
		for x := 0; x < w; x++ {
			r, g, b, a := row[x*4+0], row[x*4+1], row[x*4+2], row[x*4+3]
			if hasAlpha && a < 16 {
				indices[y*w+x] = 0
				continue
			}
			key := uint32(r>>2)<<18 | uint32(g>>2)<<12 | uint32(b>>2)<<6 | uint32(a>>2)
			if idx, ok := nearestCache[key]; ok {
				indices[y*w+x] = idx
				continue
			}
			best := startIdx
			bestDist := math.MaxInt
			ri, gi, bi, ai := int(r), int(g), int(b), int(a)
			for i := startIdx; i < len(palette); i++ {
				dr := ri - palR[i]
				dg := gi - palG[i]
				db := bi - palB[i]
				da := ai - palA[i]
				d := dr*dr + dg*dg + db*db + da*da*2
				if d < bestDist {
					bestDist = d
					best = i
					if d == 0 {
						break
					}
				}
			}
			nearestCache[key] = uint8(best)
			indices[y*w+x] = uint8(best)
		}
	}
	return palette, indices, hasAlpha
}

// LSB-first bitstream writer for VP8L.
type vp8lBitWriter struct {
	buf []byte
	acc uint64
	nb  uint
}

func (w *vp8lBitWriter) writeBits(val uint32, n uint) {
	if n == 0 {
		return
	}
	w.acc |= uint64(val&((uint32(1)<<n)-1)) << w.nb
	w.nb += n
	for w.nb >= 8 {
		w.buf = append(w.buf, byte(w.acc&0xFF))
		w.acc >>= 8
		w.nb -= 8
	}
}

func (w *vp8lBitWriter) finish() []byte {
	if w.nb > 0 {
		w.buf = append(w.buf, byte(w.acc&0xFF))
		w.acc = 0
		w.nb = 0
	}
	return w.buf
}

// Canonical Huffman code lengths bounded to maxBits (<= 15 for symbols, <= 7 for code-length tree).
func buildHuffmanLengths(freqs []uint32, maxBits int) []uint8 {
	n := len(freqs)
	lengths := make([]uint8, n)
	type symFreq struct {
		sym  int
		freq uint32
	}
	active := make([]symFreq, 0, n)
	for i, f := range freqs {
		if f > 0 {
			active = append(active, symFreq{sym: i, freq: f})
		}
	}
	if len(active) == 0 {
		return lengths
	}
	if len(active) == 1 {
		lengths[active[0].sym] = 1
		return lengths
	}

	// Standard Huffman tree construction, retrying with lifted floor frequency if maxBits is exceeded.
	for shift := uint(0); shift < 30; shift++ {
		type node struct {
			freq  uint64
			sym   int
			left  int
			right int
		}
		nodes := make([]node, 0, len(active)*2)
		queue := make([]int, 0, len(active))
		for _, sf := range active {
			f := uint64(sf.freq) >> shift
			if f == 0 {
				f = 1
			}
			nodes = append(nodes, node{freq: f, sym: sf.sym, left: -1, right: -1})
			queue = append(queue, len(nodes)-1)
		}
		for len(queue) > 1 {
			// Pick two smallest frequencies.
			sort.Slice(queue, func(i, j int) bool {
				ni, nj := nodes[queue[i]], nodes[queue[j]]
				if ni.freq != nj.freq {
					return ni.freq < nj.freq
				}
				return ni.sym < nj.sym
			})
			a, b := queue[0], queue[1]
			queue = queue[2:]
			nodes = append(nodes, node{
				freq:  nodes[a].freq + nodes[b].freq,
				sym:   -1,
				left:  a,
				right: b,
			})
			queue = append(queue, len(nodes)-1)
		}

		maxDepth := 0
		for i := range lengths {
			lengths[i] = 0
		}
		var walk func(idx, depth int)
		walk = func(idx, depth int) {
			nd := nodes[idx]
			if nd.sym >= 0 {
				lengths[nd.sym] = uint8(depth)
				if depth > maxDepth {
					maxDepth = depth
				}
				return
			}
			walk(nd.left, depth+1)
			walk(nd.right, depth+1)
		}
		walk(queue[0], 0)
		if maxDepth <= maxBits {
			return lengths
		}
	}
	// Fallback: flat fixed-length code (always fits within maxBits for <= 280 symbols when maxBits >= 9).
	flatLen := uint8(bits.Len(uint(len(active) - 1)))
	if int(flatLen) > maxBits {
		flatLen = uint8(maxBits)
	}
	for _, sf := range active {
		lengths[sf.sym] = flatLen
	}
	return lengths
}

// canonicalCodes returns bit-reversed LSB-first VP8L Huffman codes for each symbol.
func canonicalCodes(lengths []uint8) []uint32 {
	maxLen := 0
	for _, l := range lengths {
		if int(l) > maxLen {
			maxLen = int(l)
		}
	}
	codes := make([]uint32, len(lengths))
	if maxLen == 0 {
		return codes
	}
	blCount := make([]uint32, maxLen+1)
	for _, l := range lengths {
		if l > 0 {
			blCount[l]++
		}
	}
	nextCode := make([]uint32, maxLen+1)
	var code uint32
	for b := 1; b <= maxLen; b++ {
		code = (code + blCount[b-1]) << 1
		nextCode[b] = code
	}
	for sym, l := range lengths {
		if l == 0 {
			continue
		}
		c := nextCode[l]
		nextCode[l]++
		codes[sym] = bits.Reverse32(c) >> (32 - uint(l))
	}
	return codes
}

// RFC 9649 §3.5.2.2 code-length-code order (note: 16 precedes 6).
var vp8lCodeLengthOrder = [19]int{17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

func writeVP8LPrefixCode(bw *vp8lBitWriter, freqs []uint32) ([]uint8, []uint32) {
	activeSyms := make([]int, 0, 4)
	for sym, f := range freqs {
		if f > 0 {
			activeSyms = append(activeSyms, sym)
		}
	}
	lengths := make([]uint8, len(freqs))
	codes := make([]uint32, len(freqs))

	// Simple code path: 0, 1, or 2 symbols with values <= 255.
	if len(activeSyms) == 0 {
		bw.writeBits(1, 1) // simple code
		bw.writeBits(0, 1) // 1 symbol
		bw.writeBits(0, 1) // 1-bit symbol
		bw.writeBits(0, 1) // symbol 0
		return lengths, codes
	}
	if len(activeSyms) == 1 && activeSyms[0] <= 255 {
		sym := activeSyms[0]
		bw.writeBits(1, 1) // simple code
		bw.writeBits(0, 1) // 1 symbol
		if sym <= 1 {
			bw.writeBits(0, 1)
			bw.writeBits(uint32(sym), 1)
		} else {
			bw.writeBits(1, 1)
			bw.writeBits(uint32(sym), 8)
		}
		// 1-symbol tree emits 0 bits per occurrence!
		return lengths, codes
	}
	if len(activeSyms) == 2 && activeSyms[0] <= 255 && activeSyms[1] <= 255 {
		s0, s1 := activeSyms[0], activeSyms[1]
		bw.writeBits(1, 1) // simple code
		bw.writeBits(1, 1) // 2 symbols
		if s0 <= 1 {
			bw.writeBits(0, 1)
			bw.writeBits(uint32(s0), 1)
		} else {
			bw.writeBits(1, 1)
			bw.writeBits(uint32(s0), 8)
		}
		bw.writeBits(uint32(s1), 8)
		lengths[s0], codes[s0] = 1, 0
		lengths[s1], codes[s1] = 1, 1
		return lengths, codes
	}

	// Normal prefix code (RFC 9649 §3.5.2.2).
	lengths = buildHuffmanLengths(freqs, 15)
	codes = canonicalCodes(lengths)

	// Encode code-length sequence with RLE (17: 3..10 zeros, 18: 11..138 zeros).
	type clTok struct {
		sym   int
		extra uint32
		ebits uint
	}
	clFreqs := make([]uint32, 19)
	toks := make([]clTok, 0, len(lengths))
	for i := 0; i < len(lengths); {
		if lengths[i] == 0 {
			run := 0
			for i+run < len(lengths) && lengths[i+run] == 0 {
				run++
			}
			for run > 0 {
				if run >= 11 {
					c := run
					if c > 138 {
						c = 138
					}
					toks = append(toks, clTok{sym: 18, extra: uint32(c - 11), ebits: 7})
					clFreqs[18]++
					run -= c
				} else if run >= 3 {
					toks = append(toks, clTok{sym: 17, extra: uint32(run - 3), ebits: 3})
					clFreqs[17]++
					run = 0
				} else {
					toks = append(toks, clTok{sym: 0})
					clFreqs[0]++
					run--
				}
			}
			i += 0
			// Advance i past the zero run.
			for i < len(lengths) && lengths[i] == 0 {
				i++
			}
		} else {
			s := int(lengths[i])
			toks = append(toks, clTok{sym: s})
			clFreqs[s]++
			i++
		}
	}

	// Ensure the code-length Huffman tree always has >= 2 symbols so its Kraft sum is 1.0
	// and every decoder (libwebp, Apple ImageIO, ffmpeg) agrees on 1-bit codes.
	activeCL := 0
	onlySym := -1
	for sym, f := range clFreqs {
		if f > 0 {
			activeCL++
			onlySym = sym
		}
	}
	if activeCL == 1 {
		other := 0
		if onlySym == 0 {
			other = 1
		}
		clFreqs[other] = 1
	}
	clLens := buildHuffmanLengths(clFreqs, 7)
	clCodes := canonicalCodes(clLens)

	numCL := 19
	for numCL > 4 && clLens[vp8lCodeLengthOrder[numCL-1]] == 0 {
		numCL--
	}

	bw.writeBits(0, 1) // normal prefix code
	bw.writeBits(uint32(numCL-4), 4)
	for i := 0; i < numCL; i++ {
		bw.writeBits(uint32(clLens[vp8lCodeLengthOrder[i]]), 3)
	}
	bw.writeBits(0, 1) // use_max_symbol = 0
	for _, t := range toks {
		bw.writeBits(clCodes[t.sym], uint(clLens[t.sym]))
		if t.ebits > 0 {
			bw.writeBits(t.extra, t.ebits)
		}
	}
	return lengths, codes
}

func vp8lLengthPrefix(length int) (prefix int, extra uint32, extraBits uint) {
	if length <= 4 {
		return length - 1, 0, 0
	}
	v := uint(length - 1)
	hb := bits.Len(v) - 1 // >= 2
	eb := uint(hb - 1)
	secondBit := int((v >> eb) & 1)
	prefix = 2 + 2*(hb-1) + secondBit
	base := ((2 + secondBit) << eb) + 1
	return prefix, uint32(length - base), eb
}

// encodeVP8LIndexed encodes an NRGBA image as a RIFF WEBP VP8L file using Color-Indexing + LZ77 + Huffman.
func encodeVP8LIndexed(img *image.NRGBA) ([]byte, error) {
	w, h := img.Bounds().Dx(), img.Bounds().Dy()
	if w <= 0 || h <= 0 || w > 16384 || h > 16384 {
		return nil, errors.New("invalid webp dimensions")
	}

	palette, indices, hasAlpha := quantizeNRGBA256(img)
	// Pad tiny palettes up to 17 entries so VP8L uses 1 pixel per byte (no sub-byte bit packing needed).
	for len(palette) < 17 {
		palette = append(palette, palette[len(palette)-1])
	}

	bw := &vp8lBitWriter{buf: make([]byte, 0, 16384)}

	// VP8L header (5 bytes): signature 0x2f, (w-1):14, (h-1):14, alpha:1, version:3.
	bw.writeBits(0x2f, 8)
	bw.writeBits(uint32(w-1), 14)
	bw.writeBits(uint32(h-1), 14)
	if hasAlpha {
		bw.writeBits(1, 1)
	} else {
		bw.writeBits(0, 1)
	}
	bw.writeBits(0, 3)

	// Transform 0: Color-Indexing transform (type 3).
	bw.writeBits(1, 1) // transform present
	bw.writeBits(3, 2) // COLOR_INDEXING_TRANSFORM
	bw.writeBits(uint32(len(palette)-1), 8)

	// Encode delta-coded palette sub-image (width = len(palette), height = 1, no color cache, no meta-huffman).
	palCount := len(palette)
	pR := make([]uint8, palCount)
	pG := make([]uint8, palCount)
	pB := make([]uint8, palCount)
	pA := make([]uint8, palCount)
	var prevA, prevR, prevG, prevB uint8
	for i, c := range palette {
		a := uint8((c >> 24) & 0xFF)
		r := uint8((c >> 16) & 0xFF)
		g := uint8((c >> 8) & 0xFF)
		b := uint8(c & 0xFF)
		if i == 0 {
			pA[i], pR[i], pG[i], pB[i] = a, r, g, b
		} else {
			pA[i] = a - prevA
			pR[i] = r - prevR
			pG[i] = g - prevG
			pB[i] = b - prevB
		}
		prevA, prevR, prevG, prevB = a, r, g, b
	}
	bw.writeBits(0, 1) // palette sub-image: no color cache
	pfG := make([]uint32, 280)
	pfR := make([]uint32, 256)
	pfB := make([]uint32, 256)
	pfA := make([]uint32, 256)
	pfD := make([]uint32, 40)
	for i := 0; i < palCount; i++ {
		pfG[pG[i]]++
		pfR[pR[i]]++
		pfB[pB[i]]++
		pfA[pA[i]]++
	}
	plG, pcG := writeVP8LPrefixCode(bw, pfG)
	plR, pcR := writeVP8LPrefixCode(bw, pfR)
	plB, pcB := writeVP8LPrefixCode(bw, pfB)
	plA, pcA := writeVP8LPrefixCode(bw, pfA)
	_, _ = writeVP8LPrefixCode(bw, pfD)
	for i := 0; i < palCount; i++ {
		bw.writeBits(pcG[pG[i]], uint(plG[pG[i]]))
		bw.writeBits(pcR[pR[i]], uint(plR[pR[i]]))
		bw.writeBits(pcB[pB[i]], uint(plB[pB[i]]))
		bw.writeBits(pcA[pA[i]], uint(plA[pA[i]]))
	}

	// End of transforms.
	bw.writeBits(0, 1)

	// Main image: LZ77 tokenize indexed pixels checking 1-left (dist_code=1) and 1-up (dist_code=0).
	type lzTok struct {
		sym       int // 0..255 literal, or 256..279 length prefix
		lenExtra  uint32
		lenEBits  uint
		distSym   int // 0 (up: offset=w) or 1 (left: offset=1)
	}
	totalPx := w * h
	toks := make([]lzTok, 0, totalPx/2)
	fG := make([]uint32, 280)
	fR := make([]uint32, 256)
	fB := make([]uint32, 256)
	fA := make([]uint32, 256)
	fD := make([]uint32, 40)
	fR[0] = 1
	fB[0] = 1
	fA[255] = 1

	for i := 0; i < totalPx; {
		bestLen := 0
		bestDist := 0
		maxMatch := totalPx - i
		if maxMatch > 4096 {
			maxMatch = 4096
		}
		// Match against pixel immediately to the left (VP8L 2D distance code 2 -> prefix 1).
		if i >= 1 && indices[i] == indices[i-1] {
			l := 1
			for l < maxMatch && indices[i+l] == indices[i+l-1] {
				l++
			}
			if l > bestLen {
				bestLen = l
				bestDist = 1
			}
		}
		// Match against pixel directly above (VP8L 2D distance code 1 -> prefix 0).
		if i >= w && indices[i] == indices[i-w] {
			l := 1
			for l < maxMatch && indices[i+l] == indices[i+l-w] {
				l++
			}
			if l > bestLen {
				bestLen = l
				bestDist = 0
			}
		}

		if bestLen >= 3 {
			lp, le, lb := vp8lLengthPrefix(bestLen)
			sym := 256 + lp
			toks = append(toks, lzTok{sym: sym, lenExtra: le, lenEBits: lb, distSym: bestDist})
			fG[sym]++
			fD[bestDist]++
			i += bestLen
		} else {
			sym := int(indices[i])
			toks = append(toks, lzTok{sym: sym})
			fG[sym]++
			i++
		}
	}

	bw.writeBits(0, 1) // no color cache
	bw.writeBits(0, 1) // no meta-huffman (single prefix group)
	lG, cG := writeVP8LPrefixCode(bw, fG)
	_, _ = writeVP8LPrefixCode(bw, fR) // single symbol 0 -> 0 bits
	_, _ = writeVP8LPrefixCode(bw, fB) // single symbol 0 -> 0 bits
	_, _ = writeVP8LPrefixCode(bw, fA) // single symbol 255 -> 0 bits
	lD, cD := writeVP8LPrefixCode(bw, fD)

	for _, t := range toks {
		bw.writeBits(cG[t.sym], uint(lG[t.sym]))
		if t.sym >= 256 {
			if t.lenEBits > 0 {
				bw.writeBits(t.lenExtra, t.lenEBits)
			}
			bw.writeBits(cD[t.distSym], uint(lD[t.distSym]))
		}
	}

	vp8l := bw.finish()
	pad := len(vp8l) & 1
	riffSize := uint32(4 + 8 + len(vp8l) + pad)
	out := make([]byte, 12+8+len(vp8l)+pad)
	copy(out[0:4], "RIFF")
	binary.LittleEndian.PutUint32(out[4:8], riffSize)
	copy(out[8:12], "WEBP")
	copy(out[12:16], "VP8L")
	binary.LittleEndian.PutUint32(out[16:20], uint32(len(vp8l)))
	copy(out[20:20+len(vp8l)], vp8l)
	return out, nil
}

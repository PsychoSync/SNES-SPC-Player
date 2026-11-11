"""Block-local LZSS codec matching asm/lzss.s.

Each block is an independent stream that decodes to exactly BLOCK_SIZE bytes.
Tokens are grouped in 8s behind a flag byte, LSB first; bit 1 is a literal,
bit 0 is a match of two bytes:
    b0 = (distance - 1) & 0xFF
    b1 = (((distance - 1) >> 8) << 4) | (length - 3)
"""

BLOCK_SIZE = 1024
WINDOW = 4096
MIN_MATCH = 3
MAX_MATCH = 18
CHAIN = 32


def lzss_encode_block(data: bytes) -> bytes:
    n = len(data)
    if n > BLOCK_SIZE:
        raise ValueError("LZSS block larger than BLOCK_SIZE")
    out = bytearray()
    group = bytearray()
    flags = 0
    count = 0
    heads: dict[bytes, list[int]] = {}
    pos = 0
    while pos < n:
        best_len = 0
        best_dist = 0
        if pos + MIN_MATCH <= n:
            cands = heads.get(data[pos:pos + MIN_MATCH])
            if cands:
                maxlen = min(MAX_MATCH, n - pos)
                for p in reversed(cands[-CHAIN:]):
                    dist = pos - p
                    if dist > WINDOW:
                        break
                    length = 0
                    while length < maxlen and data[p + length] == data[pos + length]:
                        length += 1
                    if length > best_len:
                        best_len = length
                        best_dist = dist
                        if length == maxlen:
                            break
        if best_len >= MIN_MATCH:
            d = best_dist - 1
            group.append(d & 0xFF)
            group.append(((d >> 8) << 4) | (best_len - 3))
            advance = best_len
        else:
            flags |= 1 << count
            group.append(data[pos])
            advance = 1
        count += 1
        for q in range(pos, pos + advance):
            if q + MIN_MATCH <= n:
                heads.setdefault(data[q:q + MIN_MATCH], []).append(q)
        pos += advance
        if count == 8:
            out.append(flags)
            out += group
            flags = 0
            count = 0
            group = bytearray()
    if count:
        out.append(flags)
        out += group
    return bytes(out)


def lzss_decode_block(stream: bytes, size: int = BLOCK_SIZE) -> tuple[bytes, int]:
    """Mirror of lzss_decode_block. Returns (output, bytes consumed)."""
    out = bytearray()
    i = 0
    while len(out) < size:
        flags = stream[i]
        i += 1
        for bit in range(8):
            if len(out) >= size:
                break
            if flags & (1 << bit):
                out.append(stream[i])
                i += 1
            else:
                b0 = stream[i]
                b1 = stream[i + 1]
                i += 2
                dist = (b0 | ((b1 >> 4) << 8)) + 1
                length = (b1 & 0x0F) + MIN_MATCH
                for _ in range(length):
                    out.append(out[-dist])
    return bytes(out), i

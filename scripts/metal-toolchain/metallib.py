"""Link single-unit .metallib files into one, like `xcrun metallib`.

Layout of an executable metallib (version 2.8, as macOS 15 writes it):
  header (88 bytes): magic, target, version, type, platform, minimum OS,
                     file size, then (offset, size) of the function list,
                     public metadata, private metadata and bitcode
  function list:     u32 count, then per function a u32 entry size (counting
                     itself) and tags (4-byte name, u16 length, value) up to ENDT
  header extension:  tags up to ENDT (RLST: offset and size of the reflection
                     section; UUID)
  public metadata, private metadata: per function, u32 size counting itself
  bitcode:           per function, one AIR module (MDSZ bytes, HASH = sha256)
  reflection:        u32 function count, then per function a u32 size counting itself

Each function owns its blobs, so linking concatenates them and rewrites the
offsets in OFFT and RFLT.
"""
import struct
import uuid

HEADER = struct.Struct("<4sHHHBBHHQ8Q")


def _tags(data, pos):
    tags = []
    while data[pos:pos + 4] != b"ENDT":
        name = data[pos:pos + 4].decode("ascii")
        (length,) = struct.unpack_from("<H", data, pos + 4)
        tags.append((name, data[pos + 6:pos + 6 + length]))
        pos += 6 + length
    return tags, pos + 4


def _pack_tags(tags):
    return b"".join(n.encode() + struct.pack("<H", len(v)) + v for n, v in tags) + b"ENDT"


def read(data):
    """Return (header fields, functions); a function is (tags, public, private, bitcode, reflection)."""
    fields = HEADER.unpack_from(data)
    if fields[0] != b"MTLB" or fields[4] != 0:
        raise ValueError("not an executable metallib")
    fl_off, fl_size, pub_off, _, priv_off, _, bc_off, _ = fields[9:]
    (count,) = struct.unpack_from("<I", data, fl_off)
    pos, entries = fl_off + 4, []
    for _ in range(count):
        (size,) = struct.unpack_from("<I", data, pos)
        entries.append(_tags(data, pos + 4)[0])
        pos += size
    if pos != fl_off + 4 + fl_size:
        raise ValueError("function list size mismatch")
    ext = dict(_tags(data, pos)[0])
    if set(ext) != {"RLST", "UUID"}:
        raise ValueError(f"unsupported header extension tags: {sorted(ext)}")
    rl_off, _ = struct.unpack("<2Q", ext["RLST"])

    def sized(base, off):
        (n,) = struct.unpack_from("<I", data, base + off)
        return data[base + off:base + off + n]

    functions = []
    for tags in entries:
        t = dict(tags)
        pub, priv, bc = struct.unpack("<3Q", t["OFFT"])
        (bc_size,) = struct.unpack("<Q", t["MDSZ"])
        (rf,) = struct.unpack("<Q", t["RFLT"])
        functions.append((tags, sized(pub_off, pub), sized(priv_off, priv),
                          data[bc_off + bc:bc_off + bc + bc_size], sized(rl_off, rf)))
    return fields, functions


def link(inputs):
    """Link the given metallib images; returns the linked image."""
    header, functions, seen = None, [], set()
    for data in inputs:
        fields, fns = read(data)
        header = header or fields
        for fn in fns:
            name = dict(fn[0])["NAME"].rstrip(b"\0").decode()
            if name in seen:
                raise ValueError(f"duplicate function {name}")
            seen.add(name)
            functions.append(fn)

    sections = [bytearray() for _ in range(3)]  # public, private, bitcode
    sections.append(bytearray(struct.pack("<I", len(functions))))  # reflection
    entries = bytearray()
    for tags, *blobs in functions:
        offsets = [len(s) for s in sections]
        for section, blob in zip(sections, blobs):
            section += blob
        new_tags = []
        for name, value in tags:
            if name == "OFFT":
                value = struct.pack("<3Q", *offsets[:3])
            elif name == "RFLT":
                value = struct.pack("<Q", offsets[3])
            new_tags.append((name, value))
        packed = _pack_tags(new_tags)
        entries += struct.pack("<I", len(packed) + 4) + packed

    fl_off = HEADER.size
    ext_off = fl_off + 4 + len(entries)
    ext_len = len(_pack_tags([("RLST", bytes(16)), ("UUID", bytes(16))]))
    pub_off = ext_off + ext_len
    priv_off = pub_off + len(sections[0])
    bc_off = priv_off + len(sections[1])
    rl_off = bc_off + len(sections[2])
    total = rl_off + len(sections[3])
    ext = _pack_tags([("RLST", struct.pack("<2Q", rl_off, len(sections[3]))), ("UUID", uuid.uuid4().bytes)])
    out = HEADER.pack(*header[:8], total, fl_off, len(entries), pub_off, len(sections[0]),
                      priv_off, len(sections[1]), bc_off, len(sections[2]))
    out += struct.pack("<I", len(functions)) + entries + ext + b"".join(sections)
    assert len(out) == total
    return bytes(out)

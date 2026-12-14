#!/usr/bin/env python3
"""DMG 창 배치를 쓴다: 배경 그림, 아이콘 크기와 자리, 도구 막대 숨기기.

Finder를 띄우지 않고 .DS_Store를 직접 만든다 (표준 라이브러리만 쓴다).
배경 그림은 Finder가 별칭(alias) 레코드로 찾으므로, 마운트한 볼륨에서 실제 파일 번호와 날짜를 읽어 만든다.

  dmg_layout.py <마운트 위치> --volume Retouch --window 660x400 --icon-size 128 \
      --background .background/background.tiff --item Retouch.app=170,212 --item Applications=490,212
"""
import argparse
import os
import plistlib
import struct
import sys

HFS_EPOCH = 2082844800  # 1904-01-01부터의 초


def pascal(s, size):
    b = s.encode('mac_roman', 'replace')[:size - 1]
    return bytes([len(b)]) + b + b'\0' * (size - 1 - len(b))


def alias_record(mount, volume, rel_path):
    """별칭 레코드 (버전 2). Finder의 backgroundImageAlias에 들어간다"""
    target = os.path.join(mount, rel_path)
    parent = os.path.dirname(target)
    st_t, st_p, st_v = os.stat(target), os.stat(parent), os.stat(mount)
    name = os.path.basename(target)
    head = (struct.pack('>h', 0)                       # 종류: 파일
            + pascal(volume, 28)
            + struct.pack('>I', int(st_v.st_birthtime) + HFS_EPOCH)
            + b'H+'
            + struct.pack('>hI', 5, st_p.st_ino)         # 꺼낼 수 있는 디스크, 부모 폴더 번호
            + pascal(name, 64)
            + struct.pack('>II', st_t.st_ino, int(st_t.st_birthtime) + HFS_EPOCH)
            + b'\0' * 8                                  # 만든 앱, 파일 종류
            + struct.pack('>hhI', -1, -1, 0)
            + b'\0' * 2 + b'\0' * 10)
    assert len(head) == 142
    tags = bytearray()

    def tag(n, data):
        tags.extend(struct.pack('>hH', n, len(data)) + data + (b'\0' if len(data) % 2 else b''))

    tag(0, os.path.basename(parent).encode('mac_roman', 'replace'))
    tag(1, struct.pack('>I', st_p.st_ino))
    tag(2, (volume + ':' + rel_path.replace('/', ':')).encode('mac_roman', 'replace'))
    tag(14, struct.pack('>H', len(name)) + name.encode('utf-16-be'))
    tag(15, struct.pack('>H', len(volume)) + volume.encode('utf-16-be'))
    tag(18, ('/' + rel_path).encode('utf-8'))
    tag(19, ('/Volumes/' + volume).encode('utf-8'))
    tags.extend(struct.pack('>hH', -1, 0))
    body = head + bytes(tags)
    return b'\0' * 4 + struct.pack('>HH', 8 + len(body), 2) + body


def record(name, code, kind, value):
    n = name.encode('utf-16-be')
    out = struct.pack('>I', len(n) // 2) + n + code + kind
    if kind == b'blob':
        return out + struct.pack('>I', len(value)) + value
    if kind == b'long':
        return out + struct.pack('>I', value)
    raise ValueError(kind)


def ds_store(records):
    """버디 할당자 하나, B-트리 잎 노드 하나짜리 .DS_Store"""
    records = sorted(records, key=lambda r: (r[0].lower(), r[1]))
    node = struct.pack('>II', 0, len(records)) + b''.join(record(*r) for r in records)
    assert len(node) <= 4096, '레코드가 한 쪽(4096바이트)을 넘음'
    # 블록: 0 = 할당 정보 블록 자신 (2048, 폭 11), 1 = DSDB (32, 폭 5), 2 = 잎 노드 (4096, 폭 12).
    # 할당 정보 블록도 목록에 넣어야 한다: 빠지면 2048 자리가 쓰는 블록에도 빈 목록에도 없어
    # Finder가 .DS_Store를 통째로 버린다 (배경, 창 크기, 아이콘 위치가 모두 기본값으로 나옴).
    # 나머지(헤더의 root 크기 2048)는 Finder가 쓴 파일에 맞춘 것
    offsets = [2048 | 11, 32 | 5, 4096 | 12]
    root = struct.pack('>II', len(offsets), 0) + b''.join(struct.pack('>I', o) for o in offsets)
    root += b'\0' * 4 * (256 - len(offsets))
    root += struct.pack('>I', 1) + struct.pack('>B', 4) + b'DSDB' + struct.pack('>I', 1)
    free = {w: [2 ** w] for w in list(range(6, 11)) + list(range(13, 31))}
    for w in range(32):
        lst = free.get(w, [])
        root += struct.pack('>I', len(lst)) + b''.join(struct.pack('>I', o) for o in lst)
    dsdb = struct.pack('>IIIII', 2, 0, len(records), 1, 4096)
    buf = bytearray(4 + 4096 + 4096)
    assert len(root) <= 2048
    header = (struct.pack('>I4sIII', 1, b'Bud1', 2048, 2048, 2048)
              + b'\x00\x00\x10\x0c\x00\x00\x00\x87\x00\x00\x20\x0b\x00\x00\x00\x00')
    buf[0:len(header)] = header
    for off, data in ((32, dsdb), (2048, root), (4096, node)):
        buf[4 + off:4 + off + len(data)] = data
    return bytes(buf)


def read_back(data):
    """쓴 파일을 다시 읽어 레코드 이름과 코드를 돌려준다 (점검용)"""
    assert data[4:8] == b'Bud1'
    root_off, = struct.unpack_from('>I', data, 8)
    count, = struct.unpack_from('>I', data, 4 + root_off)
    offsets = struct.unpack_from('>%dI' % count, data, 4 + root_off + 8)
    p = 4 + root_off + 8 + 4 * ((count + 255) // 256 * 256)
    ntoc, = struct.unpack_from('>I', data, p)
    assert ntoc == 1 and data[p + 5:p + 9] == b'DSDB'
    dsdb_blk, = struct.unpack_from('>I', data, p + 9)
    # 버디 할당자: 쓰는 블록과 빈 블록이 겹치지 않고 머리(0~32) 뒤부터 2^31까지 빈틈없이 채워야 한다.
    # 할당 정보 블록이 목록에서 빠지면 여기서 걸린다 (Finder는 이런 파일을 말없이 버린다)
    spans = [(o & ~31, 1 << (o & 31)) for o in offsets]
    f = p + 13
    for w in range(32):
        k, = struct.unpack_from('>I', data, f)
        spans += [(o, 1 << w) for o in struct.unpack_from('>%dI' % k, data, f + 4)]
        f += 4 + 4 * k
    end = 32
    for o, size in sorted(spans):
        assert o == end, '할당자 빈틈이나 겹침: %d' % end
        end = o + size
    assert end == 1 << 31, '할당자가 2^31을 채우지 않음'
    addr = offsets[dsdb_blk]
    rootnode, levels, nrec, nnodes, page = struct.unpack_from('>IIIII', data, 4 + (addr & ~31))
    naddr = offsets[rootnode] & ~31
    ptr, n = struct.unpack_from('>II', data, 4 + naddr)
    assert ptr == 0 and n == nrec
    q = 4 + naddr + 8
    out = []
    for _ in range(n):
        ln, = struct.unpack_from('>I', data, q)
        name = data[q + 4:q + 4 + 2 * ln].decode('utf-16-be')
        q += 4 + 2 * ln
        code, kind = data[q:q + 4], data[q + 4:q + 8]
        q += 8
        if kind == b'blob':
            bl, = struct.unpack_from('>I', data, q)
            q += 4 + bl
        else:
            q += 4
        out.append((name, code.decode(), kind.decode()))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('mount')
    ap.add_argument('--volume', required=True)
    ap.add_argument('--window', default='660x400')
    ap.add_argument('--origin', default='200,120')
    ap.add_argument('--icon-size', type=float, default=128)
    ap.add_argument('--text-size', type=float, default=13.0)
    ap.add_argument('--background', required=True, help='볼륨 안 경로')
    ap.add_argument('--item', action='append', default=[], help='이름=x,y (위에서 잰 아이콘 가운데)')
    ap.add_argument('--dump-alias', help='점검용으로 별칭 레코드를 이 파일에 쓴다')
    a = ap.parse_args()

    w, h = (int(v) for v in a.window.split('x'))
    x, y = (int(v) for v in a.origin.split(','))
    alias = alias_record(a.mount, a.volume, a.background)
    if a.dump_alias:
        with open(a.dump_alias, 'wb') as f:
            f.write(alias)
    bwsp = {
        'ContainerShowSidebar': False, 'PreviewPaneVisibility': False, 'ShowPathbar': False,
        'ShowSidebar': False, 'ShowStatusBar': False, 'ShowTabView': False, 'ShowToolbar': False,
        'SidebarWidth': 0, 'WindowBounds': '{{%d, %d}, {%d, %d}}' % (x, y, w, h),
    }
    icvp = {
        'viewOptionsVersion': 1, 'arrangeBy': 'none', 'iconSize': a.icon_size, 'textSize': a.text_size,
        'labelOnBottom': True, 'showIconPreview': True, 'showItemInfo': False,
        'gridOffsetX': 0.0, 'gridOffsetY': 0.0, 'gridSpacing': 100.0,
        'scrollPositionX': 0.0, 'scrollPositionY': 0.0,
        'backgroundType': 2, 'backgroundColorRed': 1.0, 'backgroundColorGreen': 1.0, 'backgroundColorBlue': 1.0,
        'backgroundImageAlias': alias,
    }
    recs = [
        ('.', b'bwsp', b'blob', plistlib.dumps(bwsp, fmt=plistlib.FMT_BINARY)),
        ('.', b'icvp', b'blob', plistlib.dumps(icvp, fmt=plistlib.FMT_BINARY)),
        ('.', b'vSrn', b'long', 1),
    ]
    for it in a.item:
        name, pos = it.rsplit('=', 1)
        ix, iy = (int(v) for v in pos.split(','))
        if not os.path.lexists(os.path.join(a.mount, name)):
            sys.exit('볼륨에 없음: %s' % name)
        recs.append((name, b'Iloc', b'blob', struct.pack('>II', ix, iy) + b'\xff' * 6 + b'\0\0'))
    data = ds_store(recs)
    with open(os.path.join(a.mount, '.DS_Store'), 'wb') as f:
        f.write(data)
    for r in read_back(data):
        print('  %-14s %s %s' % r)


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Install OpenPlayX's small external format integration into pinned FFmpeg."""
from pathlib import Path
import sys


def replace_once(path, anchor, replacement):
    text = path.read_text()
    if replacement in text:
        return
    if text.count(anchor) != 1:
        raise RuntimeError(f'Unexpected FFmpeg source anchor: {anchor!r}')
    path.write_text(text.replace(anchor, replacement))


def patch(source):
    root = Path(__file__).resolve().parent
    (source / 'libavformat/libmikmod.c').write_bytes((root / 'extra_formats/libmikmod.c').read_bytes())
    replace_once(source / 'libavformat/Makefile',
                 'OBJS-$(CONFIG_LIBOPENMPT_DEMUXER)',
                 'OBJS-$(CONFIG_LIBMIKMOD_DEMUXER)             += libmikmod.o\nOBJS-$(CONFIG_LIBOPENMPT_DEMUXER)')
    replace_once(source / 'libavformat/allformats.c',
                 'extern const FFInputFormat  ff_libopenmpt_demuxer;',
                 'extern const FFInputFormat  ff_libmikmod_demuxer;\nextern const FFInputFormat  ff_libopenmpt_demuxer;')
    configure = source / 'configure'
    replace_once(configure, '    libopenmpt\n', '    libmikmod\n    libopenmpt\n')
    replace_once(configure, 'libopenmpt_demuxer_deps="libopenmpt"',
                 'libmikmod_demuxer_deps="libmikmod"\nlibopenmpt_demuxer_deps="libopenmpt"')
    text = configure.read_text()
    marker = 'enabled libmikmod'
    if marker not in text:
        anchor = next(line for line in text.splitlines() if line.startswith('enabled libopenmpt '))
        text = text.replace(anchor, 'enabled libmikmod && require_pkg_config libmikmod libmikmod mikmod.h Player_LoadMem\n' + anchor)
        configure.write_text(text)


if __name__ == '__main__':
    patch(Path(sys.argv[1]))

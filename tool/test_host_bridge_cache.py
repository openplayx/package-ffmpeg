"""Host bridge preparation must reuse fingerprint-matched shared FFmpeg."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('build_host_lib.sh')


class HostBridgeCacheTest(unittest.TestCase):
    def check(self, kernel='Darwin', archive='libavformat.dylib', stamp='current', force=False):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            tools = root / 'tool'
            tools.mkdir()
            shutil.copy(SCRIPT, tools)
            (tools / 'build_fingerprint.sh').write_text('echo current\n')
            (tools / 'build_ffmpeg.sh').write_text('echo rebuilt >> "$OPX_TEST_TRACE"\n')
            target = 'macos-arm64' if kernel == 'Darwin' else 'linux-x86_64'
            prefix = root / 'third_party/ffmpeg' / target
            (prefix / 'lib').mkdir(parents=True)
            if archive:
                (prefix / 'lib' / archive).touch()
            (prefix / 'BUILD_FINGERPRINT').write_text(stamp)
            binaries = root / 'bin'
            binaries.mkdir()
            stubs = {'uname': 'if [ "$1" = -s ]; then echo "$OPX_TEST_KERNEL"; else echo "$OPX_TEST_ARCH"; fi\n',
                     'clang': 'echo compiled >> "$OPX_TEST_TRACE"\n',
                     'cc': 'echo compiled >> "$OPX_TEST_TRACE"\n'}
            for name, body in stubs.items():
                path = binaries / name
                path.write_text('#!/bin/sh\n' + body)
                path.chmod(0o755)
            trace = root / 'trace'
            env = dict(os.environ, PATH=str(binaries) + os.pathsep + os.environ['PATH'],
                       OPX_TEST_TRACE=str(trace), OPX_TEST_KERNEL=kernel,
                       OPX_TEST_ARCH='arm64' if kernel == 'Darwin' else 'x86_64',
                       OPX_FFMPEG_FORCE_REBUILD='1' if force else '0')
            proc = subprocess.run(['bash', str(tools / SCRIPT.name)], env=env,
                                  capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            return trace.read_text().splitlines()

    def test_matching_macos_shared_cache_only_compiles_bridge(self):
        self.assertEqual(self.check(), ['compiled'])

    def test_matching_linux_shared_cache_only_compiles_bridge(self):
        self.assertEqual(self.check(kernel='Linux', archive='libavformat.so'), ['compiled'])

    def test_stale_missing_and_forced_caches_rebuild(self):
        for arguments in [dict(stamp='old'), dict(archive=''), dict(force=True)]:
            with self.subTest(arguments=arguments):
                self.assertEqual(self.check(**arguments), ['rebuilt', 'compiled'])


if __name__ == '__main__':
    unittest.main()

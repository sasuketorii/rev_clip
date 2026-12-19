#!/usr/bin/env python3
"""プロジェクト生成時にのみ公式配布物を取得し、署名前の入力を固定する。"""
import hashlib
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / 'src/Revclip'
VENDOR = ROOT / 'OCRVendor'
VERSION = '1.32.0'
ARCHIVE = f'onnxruntime-osx-arm64-{VERSION}'
RUNTIME = 'https://github.com/microsoft/onnxruntime/releases/download'
MODELS = {
    'tiny_det': ('2ba1506c0380b8f0b03dd142459aac66d4421f6c',
                 '193bab7a04fca699a6c82e6abb5b81bdb28177f0abd4062552b04908dafb19f8'),
    'small_rec': ('b8f84f0b80c529de40b4fbb3544b84fa7233a513',
                  '5435fd747c9e0efe15a96d0b378d5bd157e9492ed8fd80edf08f30d02fa24634'),
}
HEADERS = ('c_api', 'ep_c_api', 'cxx_api', 'cxx_inline', 'float16', 'error_code')


def check(path, digest):
    if path.is_symlink() or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f'OCR配布物のハッシュ不一致 {path.name}')


def fetch(name, url, digest):
    folder = VENDOR / 'Downloads'
    folder.mkdir(parents=True, exist_ok=True)
    file = folder / name
    if not file.exists():
        with tempfile.TemporaryDirectory(dir=folder) as temp:
            pending = Path(temp) / name
            subprocess.run(['curl', '-q', '--proto', '=https', '--proto-redir', '=https',
                            '--fail', '--silent', '--show-error', '--location', '--max-time', '180',
                            '--max-filesize', '50000000', '--retry', '2', '-o', str(pending), url], check=True)
            check(pending, digest)
            pending.replace(file)
    check(file, digest)
    return file


def prepare():
    archive = fetch('ort.tgz', f'{RUNTIME}/v{VERSION}/{ARCHIVE}.tgz',
                    '8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043')
    assets = ROOT / 'OCRAssets'
    check(assets / 'characters.json', 'e6948b0b16c8d2c1255403b884fb9b3ecc3e5dea0ddafdfebe7276ef41520a08')
    check(assets / 'PaddleOCR-LICENSE.txt', 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30')
    # アーカイブ内のパスやリンクをそのまま展開しない。
    members = {f'lib/libonnxruntime.{VERSION}.dylib': 'libonnxruntime.1.dylib',
               'LICENSE': 'RevclipOCR/ONNXRuntime-LICENSE.txt',
               'ThirdPartyNotices.txt': 'RevclipOCR/ONNXRuntime-ThirdPartyNotices.txt'}
    for header in HEADERS:
        path = f'include/onnxruntime_{header}.h'
        members[path] = path
    with tempfile.TemporaryDirectory(dir=VENDOR) as temp:
        staging = Path(temp)
        (staging / 'include').mkdir()
        models = staging / 'RevclipOCR'
        models.mkdir()
        for filename in ('characters.json', 'PaddleOCR-LICENSE.txt'):
            shutil.copyfile(assets / filename, models / filename)
        for name, (revision, digest) in MODELS.items():
            url = f'https://huggingface.co/PaddlePaddle/PP-OCRv6_{name}_onnx/resolve/{revision}/inference.onnx'
            source = fetch(name + '.model.onnx', url, digest)
            shutil.copyfile(source, models / (name + '.onnx'))
        with tarfile.open(archive, 'r:gz') as package:
            for name, target in members.items():
                info = package.getmember(f'{ARCHIVE}/{name}')
                if not info.isfile():
                    raise ValueError(name)
                with package.extractfile(info) as src, (staging / target).open('wb') as dst:
                    shutil.copyfileobj(src, dst)
        (staging / 'libonnxruntime.1.dylib').chmod(0o755)
        # 生成物だけを入れ替え、古いモデルや他のファイルを同梱しない。
        for name in ('include', 'RevclipOCR', 'libonnxruntime.1.dylib'):
            target = VENDOR / name
            if target.exists() or target.is_symlink():
                target.replace(staging / ('old-' + name))
            (staging / name).replace(target)


if __name__ == '__main__':
    prepare()

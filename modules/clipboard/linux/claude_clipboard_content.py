"""Clipboard formats of the Xfce session. The bridge owns the display, pipe and selection."""
import base64
import hashlib
from pathlib import Path
from gi.repository import GdkPixbuf, GLib

MAX_FILE_LIST = 4 * 1024 * 1024


def text_key(payload):
    return 'text', hashlib.sha256(payload).digest()


def image_key(image):
    pixels = image.get_pixels()
    stride, w, h, n = image.get_rowstride(), image.get_width(), image.get_height(), image.get_n_channels()
    digest = hashlib.sha256()
    digest.update(f'{w},{h},{n}'.encode())
    for row in range(h):
        digest.update(pixels[row * stride:row * stride + w * n])
    return 'image', digest.digest()


def decode_text(data):
    payload = base64.b64decode(data, validate=True)
    text = payload.decode('utf-8')
    if '\0' in text:
        raise ValueError('Invalid clipboard text')
    return text, text_key(payload)


def decode_image(data):
    payload = base64.b64decode(data, validate=True)
    loader = GdkPixbuf.PixbufLoader.new_with_type('png')
    try:
        loader.write(payload)
    finally:
        loader.close()
    pixbuf = loader.get_pixbuf()
    if pixbuf is None:
        raise ValueError('Empty image')
    image = pixbuf.copy()
    return image, image_key(image)


def encode_image(image):
    success, payload = image.save_to_bufferv('png', [], [])
    return base64.b64encode(payload).decode() if success else None


def relative_files(data, home):
    """Existing files and folders below home, or None if any entry is something else."""
    if not 0 < len(data) <= MAX_FILE_LIST:
        return None
    try:
        action, *uris = data.decode('utf-8').splitlines()
        if action not in ('copy', 'cut') or not 0 < len(uris) <= 4096:
            return None
        paths = []
        for uri in uris:
            if '\0' in uri:
                return None
            name, host = GLib.filename_from_uri(uri)
            path = Path(name)
            relative = path.relative_to(home)
            if (host or not relative.parts or '..' in relative.parts or path.resolve(strict=True) != path
                    or not (path.is_file() or path.is_dir())):
                return None
            paths.append(str(relative))
        return paths
    except (ValueError, OSError, RuntimeError, GLib.Error):
        return None

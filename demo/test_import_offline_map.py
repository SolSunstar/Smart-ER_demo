import struct
import tempfile
from pathlib import Path
import unittest
import zlib
from import_offline_map import parse_bounds, install, validate_image

BOUNDS = (-79.57, 43.69, -79.38, 43.83)


def image(width=980, height=1000):
    def chunk(kind, payload):
        return (struct.pack('>I', len(payload)) + kind + payload +
                struct.pack('>I', zlib.crc32(kind + payload)))
    return (b'\x89PNG\r\n\x1a\n' +
            chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 0, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress((b'\0' + b'\x80' * width) * height)) +
            chunk(b'IEND', b''))


class ImportMapTests(unittest.TestCase):
    def test_bounds_from_render_url(self):
        self.assertEqual(parse_bounds('https://render.openstreetmap.org/cgi-bin/export?'
                                      'bbox=-79.57%2C43.69%2C-79.38%2C43.83&format=png'), BOUNDS)

    def test_bounds_from_website_export_url(self):
        self.assertEqual(parse_bounds('https://www.openstreetmap.org/export?minlon=-79.57&'
                                      'minlat=43.69&maxlon=-79.38&maxlat=43.83'), BOUNDS)

    def test_bounds_from_embed_html(self):
        html = ('<iframe src="https://www.openstreetmap.org/export/embed.html?'
                'bbox=-79.57%2C43.69%2C-79.38%2C43.83&amp;layer=mapnik"></iframe>')
        self.assertEqual(parse_bounds(html), BOUNDS)

    def test_insufficient_bounds_rejected(self):
        with self.assertRaises(ValueError):
            parse_bounds('-79.53,43.72,-79.41,43.80')

    def test_unrelated_or_invalid_link_rejected(self):
        for value in ['https://example.com/?bbox=-79.57,43.69,-79.38,43.83',
                      'https://www.openstreetmap.org/#map=13/43.76/-79.47',
                      '-79.57,nan,-79.38,43.83']:
            with self.subTest(value=value), self.assertRaises(ValueError):
                parse_bounds(value)

    def test_mismatched_image_rejected(self):
        with self.assertRaises(ValueError):
            validate_image(image(width=1600), BOUNDS)

    def test_corrupt_or_wrong_format_rejected(self):
        for data in [b'html', image()[:-12], image()[:50] + b'xxx' + image()[53:]]:
            with self.subTest(length=len(data)), self.assertRaises(ValueError):
                validate_image(data, BOUNDS)

    def test_import_writes_image_and_config(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / 'lib/data').mkdir(parents=True)
            path = root / 'download.png'
            path.write_bytes(image())
            self.assertEqual(install(path, BOUNDS, root), (980, 1000))
            self.assertEqual((root / 'assets/offline_map/map.png').read_bytes(), path.read_bytes())
            self.assertIn('available = true', (root / 'lib/data/offline_basemap_config.dart').read_text())


if __name__ == '__main__':
    unittest.main()

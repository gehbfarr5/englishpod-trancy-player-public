"""The Flutter base URL, not the current player route, owns the Web icons."""
from html.parser import HTMLParser
import json
from pathlib import Path
import struct
import unittest
from urllib.parse import urljoin

WEB = Path(__file__).resolve().parents[1] / 'flutter_app/web'


class Links(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = {}

    def handle_starttag(self, tag, attrs):
        if tag == 'link':
            link = dict(attrs)
            self.links.setdefault(link['rel'], []).append(link)


class WebIconsTest(unittest.TestCase):
    def test_install_and_tab_use_the_light_brand(self):
        html = (WEB / 'index.html').read_text()
        self.assertIn('<base href="$FLUTTER_BASE_HREF">', html)
        parser = Links()
        parser.feed(html)
        for rel, size in [('icon', 32), ('apple-touch-icon', 180)]:
            links = parser.links.get(rel, [])
            self.assertEqual(len(links), 1, rel)
            self.assertNotIn('media', links[0])
            self.assertEqual(links[0]['sizes'], f'{size}x{size}')
            self.check_icon(links[0]['href'], size)

        manifest, = parser.links['manifest']
        data = json.loads((WEB / manifest['href']).read_text())
        mount = '/englishpod/'
        self.assertEqual(data['id'], mount)
        for field in ('scope', 'start_url'):
            self.assertEqual(urljoin(mount + manifest['href'], data[field]), mount)
        self.assertEqual([i['sizes'] for i in data['icons']], ['192x192', '512x512'])
        for icon in data['icons']:
            self.check_icon(icon['src'], int(icon['sizes'].split('x')[0]))

    def check_icon(self, path, size):
        self.assertEqual(path, f'icons/englishpod-light-{size}.png')
        raw = (WEB / path).read_bytes()
        self.assertEqual(raw[:8], b'\x89PNG\r\n\x1a\n')
        self.assertEqual(struct.unpack('>II', raw[16:24]), (size, size))

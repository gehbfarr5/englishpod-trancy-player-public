"""Protect original brand assets/components while Web geometry evolves."""
import hashlib
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
# Shared mobile-v1.0.29-b30 cards (lazy hold animation and audioPulse),
# with one buttonHaptic() call at hold completion on each card.
EXPECTED = {
    'AppPalette': '39ca7f8f0523ec7a23be3a446444e35931b75ebc4df36a52c1f74d4078f4de5e',
    '_HandDrawnSmileyPainter': '26b7ef228ad07f260134f9ef008931a371bf99f987192b14ab6e7df46232b53f',
    '_HoldToReplayCourseCard': '2f398b36342c8916f95c941fd839fe90ca36ab25add48da6b3703f5d17cd1800',
    '_HoldToReplayCourseCardState': '2ddd12739351e498fa1215a7dba6de5bbdc6e06450f78360a77f82bc1ae7dc7d',
    '_HoldToReplayTopLiveCard': '735bcbaafaac44b78e13b2694df94929e17eb529430ecaee259805af05017bb3',
    '_HoldToReplayTopLiveCardState': '1132e8fd26a294f8a54ae014898703cb490825e320c1bfabc0050ece0830ab11',
}

def component(text, name):
    # The contract changes only the Web resume icon's action; retain the original
    # active-audio indicator, shape and all hold/replay animation code.
    text = text.replace('  final bool playActionOnly;\n', '')
    text = text.replace('    this.playActionOnly = false,\n', '')
    text = text.replace('widget.isPlaying && !widget.playActionOnly', 'widget.isPlaying')
    start = re.search(r'^class ' + re.escape(name) + r'\b', text, re.M).start()
    following = re.search(r'^class |^enum ', text[start + 1:], re.M)
    return text[start:start + 1 + following.start()] if following else text[start:]

class OriginalWebDesignTest(unittest.TestCase):
    def test_original_palette_artwork_and_course_cards(self):
        text = (ROOT / 'flutter_app/lib/main.dart').read_text()
        for name, expected in EXPECTED.items():
            with self.subTest(component=name):
                self.assertEqual(hashlib.sha256(component(text, name).encode()).hexdigest(), expected)

    def test_default_original_entry_is_built(self):
        action = (ROOT / '.github/actions/web-build/action.yml').read_text()
        self.assertIn('flutter build web --release --no-web-resources-cdn', action)
        self.assertNotIn('web_main.dart', action)


if __name__ == '__main__':
    unittest.main()

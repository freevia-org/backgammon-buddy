"""Remove only an incomplete engine cache entry owned by this bootstrap."""
import argparse
from pathlib import Path
import re

from prepare_ios_runner_storage import remove_private_tree


def cleanup(cache_root, entry, owner):
    if (not re.fullmatch(r'\d+-\d+', owner) or
            cache_root.is_symlink() or (cache_root / 'master').is_symlink() or entry.is_symlink() or
            entry.parent != cache_root / 'master' or
            not re.fullmatch(r'[0-9a-f]{64}', entry.name)):
        raise ValueError('Refusing to remove an unrecognized cache entry')
    if not entry.exists():
        return
    marker = entry / '.bootstrap-owner'
    if marker.is_symlink() or not marker.is_file() or marker.read_text().strip() != owner:
        raise ValueError('Refusing to remove a differently owned cache entry')
    if (entry / 'complete').exists():
        return
    remove_private_tree(entry)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--entry', required=True, type=Path)
    parser.add_argument('--owner', required=True)
    args = parser.parse_args()
    cleanup(Path('/Volumes/MacMini Work/engine-cache/backgammon-buddy-ios'),
            args.entry, args.owner)
